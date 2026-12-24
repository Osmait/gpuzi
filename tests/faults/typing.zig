//! An app where somebody writes, copies and pastes while each call fails in turn.

const std = @import("std");
const gpuzi = @import("gpuzi");
const stdx = @import("stdx");
const fake_driver = @import("fake_driver.zig");
const fake_system = @import("fake_system.zig");
const fake_typist = @import("fake_typist.zig");
const WindowIndex = gpuzi.WindowIndex;
const calls = &@import("calls.zig").calls;
const assert = stdx.assert;

/// Enough for the texts of the typist and not for `text_long`.
const clipboard_bytes_max = 16;
const text_copied = "copied here";
const text_selected = "exactly sixteen!";
const text_long = "seventeen letters";
const picture_copied = "\xffdrawn here";

/// Everything that the app should hear, in order: what is written, and what is pasted between < >.
/// A dot is a key that repeats what it wrote. Between [ ] is what an input method composes, with a
/// bar where the caret is, or two around what is being chosen.
/// The plus is a long text.
const story =
    "a..á" ++
    "<copied here>" ++ "a" ++ "<copied here>" ++ "<exactly sixteen!>" ++ "<from outside>" ++
    "<too_slow>" ++ "<nothing>" ++ "<\xffpicture>" ++ "<" ++ picture_copied ++ ">" ++
    "<nothing>" ++ "<nothing>" ++ "{/a b}" ++
    "a" ++ "<more>" ++ "a" ++ "aф." ++
    "[に|ほ|]" ++ "[に|ほ|]" ++ "日本" ++ "[||ご]" ++ "#" ++ "[||]" ++ "+" ++ "[x||]" ++ "[||]";

/// Of the longest one that is taken. One that is longer leaves nothing.
const long_size = 3_071;

pub const Typing = struct {
    clipboard: gpuzi.low.Clipboard,
    opener: ?gpuzi.low.Opener = null,
    /// What was said of what is dragged over the window.
    takes_drop: bool = false,
    heard: [512]u8 = undefined,
    heard_size: u32 = 0,
    /// The last thing that could not be copied.
    failure: ?anyerror = null,
    text_last: gpuzi.testing.KeyText = .{},
    long_refused: u32 = 0,
    focus_gained: u32 = 0,
    focus_lost: u32 = 0,
    /// Another field each time that a text of an input method arrives whole.
    session: u32 = 0,
    written_size: u32 = 0,

    fn draw(
        _: *anyopaque,
        _: gpuzi.low.Frame,
        _: *gpuzi.low.Scene,
    ) error{SceneFull}!gpuzi.low.Wish {
        return .rest;
    }

    fn receive(context: *anyopaque, event: gpuzi.low.InputEvent) gpuzi.low.Reaction {
        const typing: *Typing = @ptrCast(@alignCast(context));
        switch (event.input) {
            .key_pressed => |press| {
                typing.text_last = press.text;
                typing.note(press.text.slice());
                const stroke = press.stroke orelse return .same;
                if (!stroke.modifiers.ctrl) return .same;
                switch (@backingInt(stroke.symbol)) {
                    'c' => typing.copy(.clipboard, text_copied),
                    'x' => typing.copy(.primary, text_selected),
                    'v' => _ = typing.clipboard.read(.clipboard),
                    'b' => _ = typing.clipboard.read_picture(),
                    'd' => typing.copy_picture(),
                    else => {},
                }
            },
            .key_repeated => |press| {
                const is_same = std.meta.eql(press.text, typing.text_last);
                typing.text_last = press.text;
                typing.note(if (is_same) "." else press.text.slice());
            },
            .button_pressed => |button| {
                if (button == .middle) _ = typing.clipboard.read(.primary);
                if (button == .left) typing.drag_out();
            },
            .text_written => |text| typing.hear_written(text.slice()),
            .focus_gained => typing.focus_gained += 1,
            .focus_lost => typing.focus_lost += 1,
            else => {},
        }
        return .same;
    }

    /// A long one is only counted.
    fn hear_written(typing: *Typing, text: []const u8) void {
        assert(std.unicode.utf8ValidateSlice(text));
        typing.written_size += @intCast(text.len);
        if (typing.written_size <= 6) typing.note(text);
        if (typing.written_size == 6) typing.session += 1;
        if (typing.written_size == 6 + long_size) typing.note("+");
    }

    fn compose(context: *anyopaque, composed: gpuzi.low.Composed) gpuzi.low.Reaction {
        const typing: *Typing = @ptrCast(@alignCast(context));
        const caret = composed.caret orelse return .same;
        const text = composed.text;
        if (!std.unicode.utf8ValidateSlice(text)) {
            // As much of it as fits, with the caret inside.
            assert(text.len == gpuzi.low.Composed.size_max and caret.end == text.len);
            typing.note("#");
            return .same;
        }
        for ([_][]const u8{
            "[", text[0..caret.start], "|", text[caret.start..caret.end],
            "|", text[caret.end..],    "]",
        }) |part| typing.note(part);
        return .same;
    }

    fn writing(context: *anyopaque, _: gpuzi.WindowIndex) ?gpuzi.low.Writing {
        const typing: *const Typing = @ptrCast(@alignCast(context));
        if (typing.focus_gained == 0) return null;
        return .{
            .session = typing.session,
            .is_private = typing.session == 0,
            .place = .{ .x = -3, .y = 4, .width = 2, .height = @intCast(typing.written_size) },
        };
    }

    fn copy(typing: *Typing, to: gpuzi.low.Selection, text: []const u8) void {
        typing.clipboard.write(to, text) catch |failure| {
            typing.failure = failure;
        };
        // What does not fit leaves the one from before, which is pasted later.
        if (typing.clipboard.write(to, text_long)) unreachable else |failure| {
            typing.long_refused += @intFromBool(failure == error.TooLong);
        }
    }

    fn drag_out(typing: *Typing) void {
        typing.clipboard.drag(.main, .{ .files = &.{"/c d"} }) catch |failure| {
            typing.failure = failure;
        };
    }

    fn take_opener(context: *anyopaque, opener: gpuzi.low.Opener) void {
        const typing: *Typing = @ptrCast(@alignCast(context));
        typing.opener = opener;
    }

    fn drop(context: *anyopaque, window: WindowIndex, news: gpuzi.low.DropNews) gpuzi.low.Reaction {
        const typing: *Typing = @ptrCast(@alignCast(context));
        switch (news) {
            // Only files, and only where the second move is.
            .over => |over| {
                const is_there = over.kinds.files and over.at.x == 5 and over.at.y == 6;
                const opener = typing.opener.?;
                // Said only when it changes, as `Ui` does.
                if (is_there == typing.takes_drop) return .same;
                typing.takes_drop = is_there;
                opener.control(opener.context, window, .{
                    .take_drop = if (is_there) .files else null,
                });
            },
            .left => {
                typing.note("{}");
                typing.takes_drop = false;
            },
            .dropped => |dropped| {
                typing.takes_drop = false;
                assert(dropped.kind == .files and dropped.at.x == 5);
                var paths: stdx.Paths = .{ .rest = dropped.bytes };
                while (paths.next()) |path| {
                    typing.note("{");
                    typing.note(path);
                    typing.note("}");
                }
            },
        }
        return .same;
    }

    fn copy_picture(typing: *Typing) void {
        typing.clipboard.write_picture(picture_copied) catch |failure| {
            typing.failure = failure;
        };
    }

    fn paste(context: *anyopaque, answer: gpuzi.low.ClipboardAnswer) gpuzi.low.Reaction {
        const typing: *Typing = @ptrCast(@alignCast(context));
        typing.note("<");
        typing.note(switch (answer.result) {
            .text, .picture => |bytes| bytes,
            else => |other| @tagName(other),
        });
        typing.note(">");
        return .same;
    }

    fn note(typing: *Typing, text: []const u8) void {
        // Two repetitions say as much as twenty.
        if (std.mem.eql(u8, text, ".") and typing.ends_in("..")) return;
        const room = typing.heard[typing.heard_size..];
        @memcpy(room[0..text.len], text);
        typing.heard_size += @intCast(text.len);
    }

    fn ends_in(typing: *const Typing, text: []const u8) bool {
        return std.mem.endsWith(u8, typing.heard[0..typing.heard_size], text);
    }

    pub fn expect_story(typing: *const Typing) !void {
        try std.testing.expectEqualStrings(story, typing.heard[0..typing.heard_size]);
        try std.testing.expectEqual(fake_typist.turns, fake_typist.typist.turn);
        // Four times in one text, once in the other, and never without a layout.
        try std.testing.expectEqual(5, typing.long_refused);
        try std.testing.expectEqual(.nothing, fake_typist.typist.read_late);
        try std.testing.expect(!fake_typist.typist.asked_for_less);
        try std.testing.expect(!fake_typist.typist.asked_for_another);
        const drag = fake_typist.typist.drag;
        try std.testing.expect(drag.is_accepted);
        const counts = [3]u32{ drag.finished, drag.started, drag.taken };
        try std.testing.expectEqual([3]u32{ 1, 1, 1 }, counts);
        try std.testing.expectEqual(1, fake_typist.typist.pictures_passed);
        try std.testing.expectEqual(1, fake_typist.typist.pictures_whole);
        try std.testing.expect(!fake_typist.typist.asked_in_a_hurry);
        try std.testing.expect(!fake_typist.typist.copied_without_proof);
        // Opening, twice to another window and back, and the keyboard that was unplugged.
        try std.testing.expectEqual(4, typing.focus_gained);
        try std.testing.expectEqual(3, typing.focus_lost);
        try expect_method(&fake_typist.typist.method);
        // The app sleeps when nothing is held, and never when something is.
        try std.testing.expectEqual(0, fake_system.system.endless_held);
        try std.testing.expect(fake_system.system.endless_idle > 0);
    }
};

/// The first field is private and the second one is not. The place moves with each letter.
fn expect_method(method: anytype) !void {
    try std.testing.expect(!method.spoke_to_nobody);
    try std.testing.expectEqual(2, method.enabled_count);
    try std.testing.expectEqual(3, method.place_count);
    try std.testing.expectEqual([4]i32{ -3, 4, 2, 6 + long_size }, method.place);
    try std.testing.expect(method.is_first_private);
    try std.testing.expectEqual(0, method.hint);
    try std.testing.expectEqual(0, method.purpose);
    // Enabled, not and enabled again, and one more for the last place.
    try std.testing.expectEqual(4, method.commits);
}

/// From opening to closing. The compositor must already have its typist.
pub fn run(allocator: std.mem.Allocator) anyerror!void {
    var app: gpuzi.App = undefined;
    // `init` only keeps where it is.
    var typing: Typing = undefined;
    try app.init(allocator, .{
        .title = "typing",
        .app_id = "dev.gpuzi.faults",
        .limits = .{
            .clipboard_bytes_max = clipboard_bytes_max,
            .clipboard_picture_bytes_max = picture_copied.len,
            .drop_bytes_max = 80,
        },
        .vulkan = .{ .loader = &fake_driver.loader },
        .in_threads = false,
    }, .{
        .context = &typing,
        .draw = &Typing.draw,
        .input = &Typing.receive,
        .clipboard = &Typing.paste,
        .drop = &Typing.drop,
        .windows = &Typing.take_opener,
        .composed = &Typing.compose,
        .writing = &Typing.writing,
        .primitives_max = 1,
    });
    typing = .{ .clipboard = app.clipboard() };
    const result = app.run();
    calls.closing = true;
    app.deinit();
    try result;
    if (typing.failure) |failure| return failure;
    const failed = calls.failed orelse return typing.expect_story();
    // These are not errors of the app: it goes on with less, and says so where it matters.
    if (!is_tolerated(failed)) return;
    try std.testing.expectEqual(fake_typist.turns, fake_typist.typist.turn);
    if (std.mem.eql(u8, failed, "pipe2")) try std.testing.expect(
        std.mem.indexOf(u8, typing.heard[0..typing.heard_size], "<failed>") != null,
    );
}

/// A missing layout or table of dead keys leaves a keyboard that can do less, and a missing pipe
/// is an answer to whoever wanted to paste.
pub fn is_tolerated(name: []const u8) bool {
    for ([_][]const u8{
        "pipe2",
        "xkb_keymap_new_from_buffer",
        "xkb_compose_table_new_from_locale",
    }) |each| if (std.mem.eql(u8, each, name)) return true;
    return false;
}
