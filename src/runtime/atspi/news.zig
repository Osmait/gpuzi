//! What a screen reader is told without asking: where the person is, and what changes there. The
//! window is compared after each frame with what was told last. Of the rest nothing is told, and
//! the state `transient` says so.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const Alerts = @import("../alerts.zig").Alerts;
const answers_zig = @import("answers.zig");
const names = @import("names.zig");
const WindowIndex = stdx.WindowIndex;
const Answers = answers_zig.Answers;
const Seen = answers_zig.Seen;
const text_max = answers_zig.text_max;
const Letters = stdx.Letters;
const assert = stdx.assert;
const windows_max = platform.windows_max;

pub const News = struct {
    /// The text that was told last, to find out which letters changed.
    text: []u8,
    /// Null when it was too long to be kept. Then only the caret is told.
    text_size: ?u32 = 0,
    /// Something was told since it was made or forgot everything.
    has_told: bool = false,
    open: [windows_max]bool = @splat(false),
    active: ?WindowIndex = null,
    at: ?At = null,
    alerts: Alerts = .{},

    /// Longer texts are not compared. Each letter would cost as much as all of them.
    pub const kept_max = 16 << 10;
    /// Of the letters that came or went at once.
    const piece_max = 4 << 10;

    const At = struct {
        window: WindowIndex,
        thing: core.Thing,
        states: names.States,
        value: ?f32,
        name: u64,
        /// What a combo box shows.
        shown: u64,
        caret: ?u32,
        selection: ?[2]u32,
        is_field: bool,
    };

    pub fn init(allocator: std.mem.Allocator) error{OutOfMemory}!News {
        return .{ .text = try stdx.reserve(allocator, u8, kept_max) };
    }

    pub fn deinit(news: *News, allocator: std.mem.Allocator) void {
        stdx.release(allocator, news.text);
        news.* = undefined;
    }

    /// Nobody knows anything of the app any more. Without a screen reader it is so in every turn.
    pub fn forget(news: *News) void {
        if (!news.has_told) return;
        news.* = .{ .text = news.text };
    }

    pub fn tell(news: *News, answers: *const Answers) void {
        news.has_told = true;
        for (answers.windows, &news.open, 0..) |*slot, *was_open, index| {
            const is_open = slot.* != null;
            defer was_open.* = is_open;
            if (is_open == was_open.*) continue;
            if (!is_open) news.alerts.forget(.of(index));
            const window: names.Object = .{ .window = .of(index) };
            send(answers, .app, .Object, "ChildrenChanged", .{
                .detail = if (is_open) "add" else "remove",
                .first = @intCast(index),
                .about = .{ .object = window },
            });
        }
        if (news.active != answers.active) {
            if (news.active) |window| if (answers.windows[window.index()] != null) {
                tell_active(answers, window, false);
            };
            if (answers.active) |window| tell_active(answers, window, true);
            news.active = answers.active;
        }
        const window = answers.active orelse return;
        const seen = &(answers.windows[window.index()] orelse return);
        const reading = &seen.reading;
        news.tell_alerts(answers, window, reading);
        const thing = reading.attention() orelse {
            news.at = null;
            return;
        };
        news.tell_thing(answers, window, seen, thing);
    }

    fn tell_alerts(
        news: *News,
        answers: *const Answers,
        window: WindowIndex,
        reading: *const core.Reading,
    ) void {
        const polite = 1;
        const assertive = 2;
        var room: [Alerts.text_max]u8 = undefined;
        var found: [Alerts.things_max]Alerts.Alert = undefined;
        for (news.alerts.news(reading, window, &found)) |*alert| {
            const object: names.Object = .{ .thing = .{ .window = window, .thing = alert.thing } };
            send(answers, object, .Object, "Announcement", .{
                .first = if (alert.is_urgent) assertive else polite,
                .about = .{ .text = alert.text(reading, &room) },
            });
        }
    }

    fn tell_active(answers: *const Answers, window: WindowIndex, is_active: bool) void {
        const object: names.Object = .{ .window = window };
        send(answers, object, .Window, if (is_active) "Activate" else "Deactivate", .{});
        tell_state(answers, object, "active", is_active);
    }

    fn tell_state(
        answers: *const Answers,
        object: names.Object,
        name: []const u8,
        is_set: bool,
    ) void {
        send(answers, object, .Object, "StateChanged", .{
            .detail = name,
            .first = @intFromBool(is_set),
        });
    }

    fn tell_thing(
        news: *News,
        answers: *const Answers,
        window: WindowIndex,
        seen: *const Seen,
        thing: core.Thing,
    ) void {
        const reading = &seen.reading;
        const object: names.Object = if (std.meta.eql(thing, reading.window()))
            .{ .window = window }
        else
            .{ .thing = .{ .window = window, .thing = thing } };
        const access = reading.access(thing);
        var room: [text_max]u8 = undefined;
        const of: Answers.Of = .{ .window = window, .seen = seen, .thing = thing };
        const name = answers_zig.name_of(of, &room);
        const written = reading.written(thing);
        var now: At = .{
            .window = window,
            .thing = thing,
            .states = names.states_of(&access, true),
            .value = if (access.value) |value| value.now else null,
            .name = std.hash.Wyhash.hash(0, name),
            .shown = 0,
            .caret = null,
            .selection = null,
            .is_field = written != null,
        };
        if (access.role == .combo_box) {
            var shown: [text_max]u8 = undefined;
            now.shown = std.hash.Wyhash.hash(0, reading.texts(thing, &shown));
        }
        if (written) |some| {
            now.caret = some.caret;
            if (some.selection) |selection| now.selection = .{ selection.start, selection.end };
        }
        const before = news.at;
        news.at = now;
        // What was written in another thing, or before it was a field, is not compared.
        if (written == null) news.text_size = null;
        const is_same = if (before) |last|
            last.window == window and std.meta.eql(last.thing, thing)
        else
            false;
        if (!is_same) {
            if (written) |some| news.keep(some.bytes);
            return tell_state(answers, object, "focused", true);
        }
        tell_changes(answers, object, &before.?, &now, name);
        if (written) |some| news.tell_text(answers, object, &before.?, some);
    }

    /// Of the same thing, but for what is written in it.
    fn tell_changes(
        answers: *const Answers,
        object: names.Object,
        before: *const At,
        now: *const At,
        name: []const u8,
    ) void {
        for ([_]names.State{
            .checked,       .expanded, .selected, .sensitive,
            .indeterminate, .busy,     .required, .invalid_entry,
        }) |state| {
            const is_set = now.states.has(state);
            if (is_set == before.states.has(state)) continue;
            tell_state(answers, object, @tagName(state), is_set);
        }
        if (now.name != before.name) send(answers, object, .Object, "PropertyChange", .{
            .detail = "accessible-name",
            .about = .{ .text = name },
        });
        if (now.value != before.value or now.shown != before.shown) {
            send(answers, object, .Object, "PropertyChange", .{
                .detail = "accessible-value",
                .about = .{ .number = now.value orelse 0 },
            });
        }
    }

    fn tell_text(
        news: *News,
        answers: *const Answers,
        object: names.Object,
        before: *const At,
        written: core.Written,
    ) void {
        const now = &news.at.?;
        var has_changed = !before.is_field;
        if (news.text_size) |size| {
            const old = news.text[0..size];
            if (!std.mem.eql(u8, old, written.bytes)) {
                has_changed = true;
                tell_letters(answers, object, old, written.bytes);
                news.keep(written.bytes);
            }
        } else news.keep(written.bytes);
        if (!std.meta.eql(before.selection, now.selection)) {
            send(answers, object, .Object, "TextSelectionChanged", .{});
        }
        if (!has_changed and before.caret == now.caret) return;
        send(answers, object, .Object, "TextCaretMoved", .{
            .first = answers_zig.caret_of(written),
        });
    }

    fn keep(news: *News, bytes: []const u8) void {
        news.text_size = null;
        if (bytes.len > news.text.len) return;
        @memcpy(news.text[0..bytes.len], bytes);
        news.text_size = @intCast(bytes.len);
    }

    /// The letters between what both have at the start and what both have at the end.
    fn tell_letters(
        answers: *const Answers,
        object: names.Object,
        old: []const u8,
        new: []const u8,
    ) void {
        const change = changed(old, new);
        const index = Letters.index_of(new, change.start);
        for ([_][]const u8{
            old[change.start..change.old_end],
            new[change.start..change.new_end],
        }, [_][]const u8{ "delete", "insert" }) |piece, detail| {
            if (piece.len == 0) continue;
            send(answers, object, .Object, "TextChanged", .{
                .detail = detail,
                .first = @intCast(index),
                .second = @intCast(Letters.count(piece)),
                .about = .{ .text = piece[0..stdx.fitting(piece, piece_max)] },
            });
        }
    }

    const Change = struct { start: u32, old_end: u32, new_end: u32 };

    fn changed(old: []const u8, new: []const u8) Change {
        const shorter = @min(old.len, new.len);
        var start: u32 = 0;
        while (start < shorter and old[start] == new[start]) start += 1;
        while (is_inside(old, start) or is_inside(new, start)) start -= 1;
        var end: u32 = 0;
        while (end < shorter - start and old[old.len - 1 - end] == new[new.len - 1 - end]) {
            end += 1;
        }
        // Both have the same bytes from there on, so it is a place between letters in both.
        while (end > 0 and is_inside(old, @intCast(old.len - end))) end -= 1;
        return .{
            .start = start,
            .old_end = @intCast(old.len - end),
            .new_end = @intCast(new.len - end),
        };
    }

    /// Between two bytes of the same letter.
    fn is_inside(bytes: []const u8, offset: u32) bool {
        return offset > 0 and offset < bytes.len and bytes[offset] & 0xc0 == 0x80;
    }

    const Said = struct {
        detail: []const u8 = "",
        first: i32 = 0,
        second: i32 = 0,
        about: union(enum) { nothing, object: names.Object, text: []const u8, number: f64 } =
            .nothing,
    };

    /// What does not fit because the reader is slow is not told. It finds out when it asks.
    fn send(
        answers: *const Answers,
        object: names.Object,
        kind: enum { Object, Window },
        member: []const u8,
        said: Said,
    ) void {
        var room: names.Room = undefined;
        var draft = answers.bus.start(.{
            .kind = .signal,
            .path = names.path_of(&room, object),
            .interface = switch (kind) {
                .Object => "org.a11y.atspi.Event.Object",
                .Window => "org.a11y.atspi.Event.Window",
            },
            .member = member,
            .signature = "siiva{sv}",
        });
        const values = &draft.values;
        values.string(said.detail);
        values.number(i32, said.first);
        values.number(i32, said.second);
        switch (said.about) {
            .nothing => {
                values.variant("i");
                values.number(i32, 0);
            },
            .object => |about| {
                var other: names.Room = undefined;
                values.variant("(so)");
                values.structure();
                values.string(answers.bus.name());
                values.path(names.path_of(&other, about));
            },
            .text => |bytes| {
                values.variant("s");
                values.text(bytes);
            },
            .number => |number| {
                values.variant("d");
                values.number(f64, number);
            },
        }
        values.close_array(values.open_array("{sv}"));
        _ = draft.send() catch return;
    }
};

test "atspi news: the letters that changed, whole" {
    const expect = struct {
        fn expect(old: []const u8, new: []const u8, gone: []const u8, come: []const u8) !void {
            const change = News.changed(old, new);
            try std.testing.expectEqualStrings(gone, old[change.start..change.old_end]);
            try std.testing.expectEqualStrings(come, new[change.start..change.new_end]);
        }
    }.expect;
    try expect("", "a", "", "a");
    try expect("one", "one two", "", " two");
    try expect("one two", "two", "one ", "");
    try expect("aaa", "aa", "a", "");
    try expect("abc", "axc", "b", "x");
    try expect("same", "same", "", "");
    // They share their first byte, and in the second case the last one.
    try expect("ñ", "ó", "ñ", "ó");
    try expect("é", "ĩ", "é", "ĩ");
}
