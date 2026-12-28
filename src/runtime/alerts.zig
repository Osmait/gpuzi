//! What a screen reader says although the person is at something else: an `alert`, at once, and a
//! `status`, when it has nothing else to say. Each one in the window with the focus, whenever it
//! says something new.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const WindowIndex = stdx.WindowIndex;

pub const Alerts = struct {
    windows: [platform.windows_max]Window = @splat(.{}),

    pub const text_max = 1 << 10;
    /// Of each window. The ones after these in the tree are not said.
    pub const things_max = 32;
    const roles = [_]core.Role{ .alert, .status };

    pub const Alert = struct {
        thing: core.Thing,
        is_urgent: bool,

        pub fn text(alert: *const Alert, reading: *const core.Reading, room: []u8) []const u8 {
            return reading.name(alert.thing, room);
        }
    };

    const Window = struct {
        /// False before it was looked at. What it shows when it opens is read as the rest.
        is_known: bool = false,
        count: u8 = 0,
        heard: [things_max]Heard = undefined,
    };

    /// What one of them said the last time.
    const Heard = struct {
        thing: core.Thing,
        /// `silence` when it said nothing.
        words: u64,
        /// Something in the window still says it.
        is_there: bool = false,

        const silence = 0;
    };

    /// It closed. What the next one there shows when it opens is no news either.
    pub fn forget(alerts: *Alerts, window: WindowIndex) void {
        alerts.windows[window.index()] = .{};
    }

    pub fn knows(alerts: *const Alerts, window: WindowIndex) bool {
        return alerts.windows[window.index()].is_known;
    }

    /// The urgent ones first, in `found`.
    pub fn news(
        alerts: *Alerts,
        reading: *const core.Reading,
        window: WindowIndex,
        found: *[things_max]Alert,
    ) []const Alert {
        const kept = &alerts.windows[window.index()];
        var before = kept.*;
        kept.* = .{ .is_known = true };
        var all: [things_max]core.Reading.WithRoles.One = undefined;
        var words: [things_max]u64 = undefined;
        const count = read_all(reading, &all, &words);
        for (all[0..count], words[0..count]) |*one, said| {
            const old = find(&before, one.thing) orelse continue;
            old.is_there = old.words == said;
        }
        var is_news: [things_max]bool = @splat(false);
        for (all[0..count], words[0..count], is_news[0..count]) |*one, said, *is_new| {
            const old = find(&before, one.thing);
            // Out of sight it says nothing, and what changes there is heard when it is seen.
            const is_heard = one.is_seen or !before.is_known or said == Heard.silence;
            if (is_heard) is_new.* = before.is_known and is_new_there(&before, old, said);
            const now = if (is_heard) said else if (old) |some| some.words else continue;
            kept.heard[kept.count] = .{ .thing = one.thing, .words = now };
            kept.count += 1;
        }
        var size: usize = 0;
        for (roles) |role| for (all[0..count], is_news[0..count]) |*one, is_new| {
            if (!is_new or one.role != role) continue;
            found[size] = .{ .thing = one.thing, .is_urgent = role == .alert };
            size += 1;
        };
        return found[0..size];
    }

    fn read_all(
        reading: *const core.Reading,
        all: *[things_max]core.Reading.WithRoles.One,
        words: *[things_max]u64,
    ) usize {
        var room: [text_max]u8 = undefined;
        var count: usize = 0;
        var ones = reading.with_roles(&roles);
        while (count < things_max) : (count += 1) {
            all[count] = ones.next() orelse break;
            const said = reading.name(all[count].thing, &room);
            // The same words are something else when they become urgent.
            const seed = @backingInt(all[count].role);
            const hash = std.hash.Wyhash.hash(seed, said) | 1;
            words[count] = if (said.len == 0) Heard.silence else hash;
        }
        return count;
    }

    fn find(kept: *Window, thing: core.Thing) ?*Heard {
        for (kept.heard[0..kept.count]) |*heard| {
            if (std.meta.eql(heard.thing, thing)) return heard;
        }
        return null;
    }

    fn is_new_there(before: *Window, old: ?*const Heard, said: u64) bool {
        if (said == Heard.silence) return false;
        if (old) |some| {
            if (some.words == said) return false;
            // Its place was there, waiting for something to say.
            if (some.words == Heard.silence) return true;
        }
        // Without keys, when one comes or goes the others move to the place of their neighbors.
        for (before.heard[0..before.count]) |*heard| {
            if (heard.is_there or heard.words != said) continue;
            heard.is_there = true;
            return false;
        }
        return true;
    }
};
