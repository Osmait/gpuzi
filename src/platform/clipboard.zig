//! Copying and pasting, as the app sees it and without a word about Wayland. What is written here
//! is for every kind of window.
//!
//! A text that is copied or pasted may be a password. It is never printed, also not in an error.

const std = @import("std");
const stdx = @import("stdx");
const EventQueue = @import("event.zig").EventQueue;
const assert = stdx.assert;

/// The two texts that a desktop keeps.
pub const Selection = enum {
    /// What a person copies and pastes.
    clipboard,
    /// What was selected last, which the middle button pastes. Some desktops do not have it.
    primary,
};

/// What became of a `read`. It arrives in the queue, some time later.
pub const ClipboardAnswer = struct {
    from: Selection,
    result: Result,

    pub const Result = union(enum) {
        /// UTF-8, and never empty. It stays until the next `read`, so whoever wants it copies it.
        text: []const u8,
        /// Nobody copied anything, or it is not a text.
        nothing,
        /// Longer than what was reserved. It is refused whole, because a piece would look right.
        too_long,
        /// The other program said that it was a text.
        not_text,
        /// The other program did not finish in time.
        too_slow,
        /// The system refused something, or the other program is gone.
        failed,
    };
};

/// What an app holds to copy and paste. It belongs to a window and lives as long as it does.
pub const Clipboard = struct {
    context: *anyopaque,
    functions: *const Functions,

    pub const Functions = struct {
        write: *const fn (*anyopaque, Selection, []const u8) WriteError!void,
        read: *const fn (*anyopaque, Selection) bool,
    };

    pub const WriteError = error{
        /// Nothing was copied, and what was there stays.
        TooLong,
        /// It is not UTF-8.
        NotText,
        /// The desktop does not have it, or the user has not touched the app yet.
        NotAvailable,
        OutOfMemory,
    };

    /// Copies the text, which may go away afterwards. An empty one changes nothing: there was
    /// nothing to copy, and the last text is worth more.
    pub fn write(clipboard: Clipboard, to: Selection, text: []const u8) WriteError!void {
        if (text.len == 0) return;
        if (!std.unicode.utf8ValidateSlice(text)) return error.NotText;
        return clipboard.functions.write(clipboard.context, to, text);
    }

    /// Asks for the text. One `ClipboardAnswer` arrives in the queue, always. False when another
    /// answer is still on its way, and then this one was not asked.
    pub fn read(clipboard: Clipboard, from: Selection) bool {
        return clipboard.functions.read(clipboard.context, from);
    }

    /// For a window that has none. Nothing can be copied, and there is never anything to paste.
    pub fn none(queue: *EventQueue) Clipboard {
        return .{ .context = queue, .functions = &.{ .write = &refuse, .read = &read_nothing } };
    }

    fn refuse(_: *anyopaque, _: Selection, _: []const u8) WriteError!void {
        return error.NotAvailable;
    }

    fn read_nothing(context: *anyopaque, from: Selection) bool {
        const queue: *EventQueue = @ptrCast(@alignCast(context));
        if (queue.has_answer()) return false;
        queue.push(0, .{ .clipboard = .{ .from = from, .result = .nothing } });
        return true;
    }
};

/// Everything that copying and pasting may need, reserved at the start.
pub const ClipboardMemory = struct {
    /// One more byte than fits, to see a text that is too long.
    arriving: []u8,
    /// The texts that other programs may ask for, until something else is copied.
    leaving: std.EnumArray(Selection, []u8),

    pub fn init(
        allocator: std.mem.Allocator,
        bytes_max: u32,
    ) std.mem.Allocator.Error!ClipboardMemory {
        const arriving = try allocator.alloc(u8, @as(usize, bytes_max) + 1);
        errdefer allocator.free(arriving);
        const copied = try allocator.alloc(u8, bytes_max);
        errdefer allocator.free(copied);
        const selected = try allocator.alloc(u8, bytes_max);
        return .{
            .arriving = arriving,
            .leaving = .init(.{ .clipboard = copied, .primary = selected }),
        };
    }

    pub fn deinit(memory: *ClipboardMemory, allocator: std.mem.Allocator) void {
        for (memory.leaving.values) |bytes| allocator.free(bytes);
        allocator.free(memory.arriving);
        memory.* = undefined;
    }

    /// Keeps a text that the app copies. What it returns stays until the next one.
    pub fn keep(
        memory: *ClipboardMemory,
        to: Selection,
        text: []const u8,
    ) error{TooLong}![]const u8 {
        const room = memory.leaving.get(to);
        if (text.len > room.len) return error.TooLong;
        // The app may be copying again what it has just pasted, but never what is kept here.
        @memcpy(room[0..text.len], text);
        return room[0..text.len];
    }

    /// A text of this same app, without going through the desktop.
    pub fn arrive(memory: *ClipboardMemory, text: []const u8) []const u8 {
        assert(text.len < memory.arriving.len);
        @memcpy(memory.arriving[0..text.len], text);
        return memory.arriving[0..text.len];
    }
};

/// The clipboard of an app without a screen. Nobody else has it, and its answers come at once.
pub const MemoryClipboard = struct {
    queue: *EventQueue,
    memory: *ClipboardMemory,
    kept: std.EnumArray(Selection, []const u8) = .initFill(""),

    pub fn access(clipboard: *MemoryClipboard) Clipboard {
        return .{ .context = clipboard, .functions = &.{ .write = &write, .read = &read } };
    }

    fn write(context: *anyopaque, to: Selection, text: []const u8) Clipboard.WriteError!void {
        const clipboard: *MemoryClipboard = @ptrCast(@alignCast(context));
        clipboard.kept.set(to, try clipboard.memory.keep(to, text));
    }

    fn read(context: *anyopaque, from: Selection) bool {
        const clipboard: *MemoryClipboard = @ptrCast(@alignCast(context));
        if (clipboard.queue.has_answer()) return false;
        const kept = clipboard.kept.get(from);
        clipboard.queue.push(0, .{ .clipboard = .{
            .from = from,
            .result = if (kept.len == 0) .nothing else .{ .text = clipboard.memory.arrive(kept) },
        } });
        return true;
    }
};

test "clipboard: empty, exactly full, one too many, and what is not a text" {
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, EventQueue.events_min);
    defer queue.deinit(allocator);
    var memory: ClipboardMemory = try .init(allocator, 4);
    defer memory.deinit(allocator);
    var kept: MemoryClipboard = .{ .queue = &queue, .memory = &memory };
    const clipboard = kept.access();
    try std.testing.expect(clipboard.read(.clipboard));
    try std.testing.expect(queue.pop().?.event.clipboard.result == .nothing);
    try clipboard.write(.clipboard, "full");
    try clipboard.write(.primary, "ñ");
    try clipboard.write(.clipboard, "");
    try std.testing.expectError(error.TooLong, clipboard.write(.clipboard, "fuller"));
    try std.testing.expectError(error.NotText, clipboard.write(.clipboard, "\xff"));
    try std.testing.expect(clipboard.read(.clipboard));
    // The first one is still waiting, and its text must not change under it.
    try std.testing.expect(!clipboard.read(.primary));
    const answer = queue.pop().?.event.clipboard;
    try std.testing.expectEqual(.clipboard, answer.from);
    try std.testing.expectEqualStrings("full", answer.result.text);
    try std.testing.expect(clipboard.read(.primary));
    try std.testing.expectEqualStrings("ñ", queue.pop().?.event.clipboard.result.text);
}

test "clipboard: a window without one still answers" {
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, EventQueue.events_min);
    defer queue.deinit(allocator);
    const clipboard: Clipboard = .none(&queue);
    try std.testing.expectError(error.NotAvailable, clipboard.write(.clipboard, "text"));
    try std.testing.expect(clipboard.read(.primary));
    try std.testing.expect(!clipboard.read(.primary));
    try std.testing.expect(queue.pop().?.event.clipboard.result == .nothing);
}

test "clipboard: every reservation of its memory may fail" {
    const allocator = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(allocator, struct {
        fn reserve(failing: std.mem.Allocator) !void {
            var memory: ClipboardMemory = try .init(failing, 8);
            memory.deinit(failing);
        }
    }.reserve, .{});
}
