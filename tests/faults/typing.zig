//! An app where somebody writes, copies and pastes while each call fails in turn.

const std = @import("std");
const gpuzi = @import("gpuzi");
const fake_driver = @import("fake_driver.zig");
const fake_system = @import("fake_system.zig");
const fake_typist = @import("fake_typist.zig");
const calls = &@import("calls.zig").calls;

/// Enough for the texts of the typist and not for `text_long`.
const clipboard_bytes_max = 16;
const text_copied = "copied here";
const text_selected = "exactly sixteen!";
const text_long = "seventeen letters";

/// Everything that the app should hear, in order: what is written, and what is pasted between < >.
/// A dot is a key that repeats what it wrote.
const story =
    "a..á" ++
    "<copied here>" ++ "a" ++ "<copied here>" ++ "<exactly sixteen!>" ++ "<from outside>" ++
    "<too_slow>" ++ "<nothing>" ++ "<nothing>" ++
    "a" ++ "<more>" ++ "a" ++ "aф.";

pub const Typing = struct {
    clipboard: gpuzi.Clipboard,
    heard: [256]u8 = undefined,
    heard_size: u32 = 0,
    /// The last thing that could not be copied.
    failure: ?anyerror = null,
    text_last: gpuzi.KeyText = .{},
    long_refused: u32 = 0,
    focus_gained: u32 = 0,
    focus_lost: u32 = 0,

    fn draw(_: *anyopaque, _: gpuzi.Frame, _: *gpuzi.Scene) error{SceneFull}!gpuzi.Wish {
        return .rest;
    }

    fn receive(context: *anyopaque, event: gpuzi.InputEvent) gpuzi.Reaction {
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
            },
            .focus_gained => typing.focus_gained += 1,
            .focus_lost => typing.focus_lost += 1,
            else => {},
        }
        return .same;
    }

    fn copy(typing: *Typing, to: gpuzi.Selection, text: []const u8) void {
        typing.clipboard.write(to, text) catch |failure| {
            typing.failure = failure;
        };
        // What does not fit leaves the one from before, which is pasted later.
        if (typing.clipboard.write(to, text_long)) unreachable else |failure| {
            typing.long_refused += @intFromBool(failure == error.TooLong);
        }
    }

    fn paste(context: *anyopaque, answer: gpuzi.ClipboardAnswer) gpuzi.Reaction {
        const typing: *Typing = @ptrCast(@alignCast(context));
        typing.note("<");
        typing.note(switch (answer.result) {
            .text => |text| text,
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
        try std.testing.expect(!fake_typist.typist.asked_in_a_hurry);
        try std.testing.expect(!fake_typist.typist.copied_without_proof);
        // Opening, twice to another window and back, and the keyboard that was unplugged.
        try std.testing.expectEqual(4, typing.focus_gained);
        try std.testing.expectEqual(3, typing.focus_lost);
        // The app sleeps when nothing is held, and never when something is.
        try std.testing.expectEqual(0, fake_system.system.endless_held);
        try std.testing.expect(fake_system.system.endless_idle > 0);
    }
};

/// From opening to closing. The compositor must already have its typist.
pub fn run(allocator: std.mem.Allocator) anyerror!void {
    var app: gpuzi.App = undefined;
    try app.init(allocator, .{
        .title = "typing",
        .app_id = "dev.gpuzi.faults",
        .limits = .{ .primitives_max = 1, .clipboard_bytes_max = clipboard_bytes_max },
        .loader = &fake_driver.loader,
    });
    var typing: Typing = .{ .clipboard = app.clipboard() };
    const result = app.run(.{
        .context = &typing,
        .draw = &Typing.draw,
        .input = &Typing.receive,
        .clipboard = &Typing.paste,
    });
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
