//! What a screen reader says although the person is at something else: an `alert`, at once, and a
//! `status`, when it has nothing else to say. The last one of each kind in the window with the
//! focus, each time that it says something new.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const WindowIndex = stdx.WindowIndex;

pub const Alerts = struct {
    /// Null before the window was looked at. What it shows when it opens is read as the rest.
    heard: [platform.windows_max]?[kinds.len]u64 = @splat(null),

    pub const text_max = 1 << 10;
    const kinds = [_]core.Role{ .alert, .status };

    pub const Alert = struct { thing: core.Thing, text: []const u8, is_urgent: bool };

    /// It closed. What the next one there shows when it opens is no news either.
    pub fn forget(alerts: *Alerts, window: WindowIndex) void {
        alerts.heard[window.index()] = null;
    }

    pub fn knows(alerts: *const Alerts, window: WindowIndex) bool {
        return alerts.heard[window.index()] != null;
    }

    /// One of each kind at most, in `found`, with their texts in `rooms`.
    pub fn news(
        alerts: *Alerts,
        reading: *const core.Reading,
        window: WindowIndex,
        rooms: *[kinds.len][text_max]u8,
        found: *[kinds.len]Alert,
    ) []const Alert {
        const heard = &alerts.heard[window.index()];
        const before = heard.*;
        var now: [kinds.len]u64 = @splat(0);
        var count: usize = 0;
        for (kinds, &now, rooms, 0..) |role, *hash, *room, index| {
            const thing = reading.last_of(role) orelse continue;
            const said = reading.name(thing, room);
            if (said.len == 0) continue;
            hash.* = std.hash.Wyhash.hash(0, said) | 1;
            const known = before orelse continue;
            if (known[index] == hash.*) continue;
            found[count] = .{ .thing = thing, .text = said, .is_urgent = role == .alert };
            count += 1;
        }
        heard.* = now;
        return found[0..count];
    }
};
