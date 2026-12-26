//! Copying and pasting on Windows. The system keeps what is copied, also after the app ends, and
//! gives it at once, so there is nothing to wait for. The answer still comes in the queue.

const std = @import("std");
const stdx = @import("stdx");
const win32 = @import("win32.zig");
const Clipboard = @import("../clipboard.zig").Clipboard;
const ClipboardAnswer = @import("../clipboard.zig").ClipboardAnswer;
const ClipboardMemory = @import("../clipboard.zig").ClipboardMemory;
const EventQueue = @import("../event.zig").EventQueue;
const Kind = @import("../clipboard.zig").Kind;
const Selection = @import("../clipboard.zig").Selection;
const now_ns = @import("../clock.zig").now_ns;

const format_text = 13;
const name_png = std.unicode.utf8ToUtf16LeStringLiteral("PNG");
const movable = 2;
/// Another program has it for a moment, as those that keep a list of what was copied.
const tries_max = 10;
const between_tries_ms = 5;

pub const WinClipboard = struct {
    queue: *EventQueue,
    memory: *ClipboardMemory,
    /// Whoever copies owns it, and Windows refuses to keep it without one.
    window: win32.Window,

    pub fn access(clipboard: *WinClipboard) Clipboard {
        const functions: *const Clipboard.Functions = &.{
            .write = &write,
            .read = &read,
            .drag = &refuse_drag,
        };
        return .{ .context = clipboard, .functions = functions };
    }

    /// Not to other programs yet (ADR 0141).
    fn refuse_drag(_: *anyopaque, _: stdx.WindowIndex, _: stdx.Dragging) Clipboard.WriteError!void {
        return error.NotAvailable;
    }

    fn open(clipboard: *const WinClipboard) bool {
        for (0..tries_max) |_| {
            if (win32.OpenClipboard(clipboard.window) != 0) return true;
            win32.Sleep(between_tries_ms);
        }
        return false;
    }

    /// The name that browsers and editors give to a PNG.
    fn format_of(kind: Kind) u32 {
        return switch (kind) {
            .text => format_text,
            .picture => win32.RegisterClipboardFormatW(name_png),
        };
    }

    fn write(
        context: *anyopaque,
        to: Selection,
        kind: Kind,
        bytes: []const u8,
    ) Clipboard.WriteError!void {
        const clipboard: *WinClipboard = @ptrCast(@alignCast(context));
        // Only what is copied is shared here.
        if (to != .clipboard) return error.NotAvailable;
        if (bytes.len > clipboard.memory.limits.of(kind)) return error.TooLong;
        const copied = switch (kind) {
            .text => try copy_text(bytes),
            .picture => try copy_bytes(bytes),
        };
        // Once it is there Windows owns it.
        errdefer _ = win32.GlobalFree(copied);
        if (!clipboard.open()) return error.NotAvailable;
        defer _ = win32.CloseClipboard();
        _ = win32.EmptyClipboard();
        if (win32.SetClipboardData(format_of(kind), copied) == null) return error.NotAvailable;
    }

    fn read(context: *anyopaque, from: Selection, kind: Kind) bool {
        const clipboard: *WinClipboard = @ptrCast(@alignCast(context));
        // Its text is in the memory that this one would need.
        if (clipboard.queue.has_answer()) return false;
        clipboard.queue.push(now_ns(), .{ .clipboard = .{
            .from = from,
            .kind = kind,
            .result = if (from == .clipboard) clipboard.take(kind) else .nothing,
        } });
        return true;
    }

    fn take(clipboard: *WinClipboard, kind: Kind) ClipboardAnswer.Result {
        if (!clipboard.open()) return .failed;
        defer _ = win32.CloseClipboard();
        const found = win32.GetClipboardData(format_of(kind)) orelse return .nothing;
        const bytes = win32.GlobalLock(found) orelse return .failed;
        defer _ = win32.GlobalUnlock(found);
        const size = win32.GlobalSize(found);
        const room = clipboard.memory.room_for(kind);
        if (kind == .text) {
            const units: [*]align(1) const u16 = @ptrCast(bytes);
            return read_text(units[0 .. size / 2], room);
        }
        if (size == 0) return .nothing;
        if (size >= room.len) return .too_long;
        @memcpy(room[0..size], bytes[0..size]);
        return .{ .picture = room[0..size] };
    }
};

/// Until the first zero, which is how a text ends there.
fn read_text(units: []align(1) const u16, room: []u8) ClipboardAnswer.Result {
    var size: usize = 0;
    var at: usize = 0;
    while (at < units.len and units[at] != 0) {
        var code: u21 = units[at];
        at += 1;
        if (std.unicode.utf16IsHighSurrogate(@intCast(code))) {
            if (at == units.len) return .not_text;
            const pair = [2]u16{ @intCast(code), units[at] };
            code = std.unicode.utf16DecodeSurrogatePair(&pair) catch return .not_text;
            at += 1;
        }
        const wanted = std.unicode.utf8CodepointSequenceLength(code) catch return .not_text;
        // The byte that is too much in this room is for whoever does not know the size before.
        if (size + wanted >= room.len) return .too_long;
        size += std.unicode.utf8Encode(code, room[size..]) catch return .not_text;
    }
    return if (size == 0) .nothing else .{ .text = room[0..size] };
}

fn copy_text(text: []const u8) Clipboard.WriteError!win32.Handle {
    const count = std.unicode.calcUtf16LeLen(text) catch return error.NotText;
    const copied = win32.GlobalAlloc(movable, (count + 1) * 2) orelse return error.OutOfMemory;
    errdefer _ = win32.GlobalFree(copied);
    const bytes = win32.GlobalLock(copied) orelse return error.OutOfMemory;
    defer _ = win32.GlobalUnlock(copied);
    const units: [*]u16 = @ptrCast(@alignCast(bytes));
    const size = std.unicode.utf8ToUtf16Le(units[0..count], text) catch return error.NotText;
    units[size] = 0;
    return copied;
}

fn copy_bytes(whole: []const u8) Clipboard.WriteError!win32.Handle {
    const copied = win32.GlobalAlloc(movable, whole.len) orelse return error.OutOfMemory;
    errdefer _ = win32.GlobalFree(copied);
    const bytes = win32.GlobalLock(copied) orelse return error.OutOfMemory;
    defer _ = win32.GlobalUnlock(copied);
    @memcpy(bytes[0..whole.len], whole);
    return copied;
}

test "windows clipboard: a text is read as it was, and what is wrong or too long is refused" {
    const text = std.unicode.utf8ToUtf16LeStringLiteral("año 😀");
    var room: [16]u8 = undefined;
    try std.testing.expectEqualStrings("año 😀", read_text(text, &room).text);
    try std.testing.expect(read_text(text, room[0..9]) == .too_long);
    try std.testing.expectEqualStrings("año 😀", read_text(text, room[0..10]).text);
    try std.testing.expect(read_text(&.{0xd83d}, &room) == .not_text);
    try std.testing.expect(read_text(&.{ 0xd83d, 'a' }, &room) == .not_text);
    try std.testing.expect(read_text(&.{0xde00}, &room) == .not_text);
    try std.testing.expect(read_text(&.{ 0, 'a' }, &room) == .nothing);
}
