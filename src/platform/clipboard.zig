//! Copying and pasting, as the app sees it and without a word about Wayland. What is written here
//! is for every kind of window.
//!
//! A text that is copied or pasted may be a password. It is never printed, also not in an error.

const std = @import("std");
const stdx = @import("stdx");
const EventQueue = @import("event.zig").EventQueue;
const pack = @import("drop.zig").pack;
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

/// The names of a text between programs of Linux, the best first. The old ones are from X11, and
/// many programs still say only those.
pub const text_names = [_][:0]const u8{
    "text/plain;charset=utf-8",
    "UTF8_STRING",
    "text/plain",
    "TEXT",
    "STRING",
};

/// The two texts that a desktop keeps.
pub const Selection = enum {
    /// What a person copies and pastes.
    clipboard,
    /// What was selected last, which the middle button pastes. Some desktops do not have it.
    primary,
    /// What was looked for last. Only a Mac shares it between programs.
    search,
};

/// Longer than anything that a person looks for.
const search_bytes_max = 4 << 10;

/// What is copied, or asked for.
pub const Kind = enum {
    /// UTF-8.
    text,
    /// The bytes of a PNG file. Only the clipboard has them, and never the primary selection.
    picture,
};

/// What became of a `read`. It arrives in the queue, some time later.
pub const ClipboardAnswer = struct {
    from: Selection,
    /// What was asked for.
    kind: Kind = .text,
    result: Result,

    pub const Result = union(enum) {
        /// UTF-8, and never empty. It stays until the next `read`, so whoever wants it copies it.
        text: []const u8,
        /// What another program says is a PNG, and may not be. It stays as a text does.
        picture: []const u8,
        /// Nobody copied anything, or it is not of the kind that was asked for.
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
        write: *const fn (*anyopaque, Selection, Kind, []const u8) WriteError!void,
        read: *const fn (*anyopaque, Selection, Kind) bool,
        drag: *const fn (*anyopaque, WindowIndex, stdx.Dragging) WriteError!void,
    };

    pub const WriteError = error{
        /// Nothing was copied, and what was there stays.
        TooLong,
        /// It is not UTF-8, or a path that is dragged does not start with `/`.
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
        return clipboard.functions.write(clipboard.context, to, .text, text);
    }

    /// Copies a picture, as the bytes of a PNG file. Other programs get no text until something
    /// else is copied.
    pub fn write_picture(clipboard: Clipboard, png: []const u8) WriteError!void {
        if (png.len == 0) return;
        return clipboard.functions.write(clipboard.context, .clipboard, .picture, png);
    }

    /// Asks for the text. One `ClipboardAnswer` arrives in the queue, always. False when another
    /// answer is still on its way, and then this one was not asked.
    pub fn read(clipboard: Clipboard, from: Selection) bool {
        return clipboard.functions.read(clipboard.context, from, .text);
    }

    /// The same for a picture.
    pub fn read_picture(clipboard: Clipboard) bool {
        return clipboard.functions.read(clipboard.context, .clipboard, .picture);
    }

    /// From here on what is under the pointer is taken to wherever the person lets it go, also to
    /// another program. Only while the button, or the finger, that was pressed in that window is
    /// held. The pointer leaves the window, as if it had gone away.
    pub fn drag(clipboard: Clipboard, window: WindowIndex, what: stdx.Dragging) WriteError!void {
        return clipboard.functions.drag(clipboard.context, window, what);
    }

    /// For a window that has none. Nothing can be copied, and there is never anything to paste.
    pub fn none(queue: *EventQueue) Clipboard {
        const functions: *const Functions = &.{
            .write = &refuse,
            .read = &read_nothing,
            .drag = &refuse_drag,
        };
        return .{ .context = queue, .functions = functions };
    }

    fn refuse_drag(_: *anyopaque, _: WindowIndex, _: stdx.Dragging) WriteError!void {
        return error.NotAvailable;
    }

    fn refuse(_: *anyopaque, _: Selection, _: Kind, _: []const u8) WriteError!void {
        return error.NotAvailable;
    }

    fn read_nothing(context: *anyopaque, from: Selection, kind: Kind) bool {
        const queue: *EventQueue = @ptrCast(@alignCast(context));
        if (queue.has_answer()) return false;
        queue.push(0, .{ .clipboard = .{ .from = from, .kind = kind, .result = .nothing } });
        return true;
    }
};

/// Everything that copying and pasting may need, reserved at the start.
pub const ClipboardMemory = struct {
    limits: Limits,
    /// One more byte than fits, to see what is too long.
    arriving: []u8,
    /// What other programs may ask for, until something else is copied.
    leaving: std.EnumArray(Selection, []u8),
    /// What was let go here, with the byte that is too much.
    dropped: []u8,
    /// What was dragged out of here, until something else is.
    dragged: []u8,

    pub const Limits = struct {
        text_bytes_max: u32,
        /// Of a PNG file. Zero for an app that copies and pastes no pictures.
        picture_bytes_max: u32 = 0,
        /// Of what is dragged between programs, in each way.
        drop_bytes_max: u32 = 0,

        pub fn of(limits: Limits, kind: Kind) u32 {
            return switch (kind) {
                .text => limits.text_bytes_max,
                .picture => limits.picture_bytes_max,
            };
        }
    };

    pub fn init(
        allocator: std.mem.Allocator,
        limits: Limits,
    ) std.mem.Allocator.Error!ClipboardMemory {
        // One thing at a time is copied, so both kinds share their room.
        const bytes_max = @max(limits.text_bytes_max, limits.picture_bytes_max);
        const arriving = try stdx.reserve(allocator, u8, @as(usize, bytes_max) + 1);
        errdefer stdx.release(allocator, arriving);
        const copied = try stdx.reserve(allocator, u8, bytes_max);
        errdefer stdx.release(allocator, copied);
        const selected = try stdx.reserve(allocator, u8, limits.text_bytes_max);
        errdefer stdx.release(allocator, selected);
        const dropped = try stdx.reserve(allocator, u8, @as(usize, limits.drop_bytes_max) + 1);
        errdefer stdx.release(allocator, dropped);
        const dragged = try stdx.reserve(allocator, u8, limits.drop_bytes_max);
        errdefer stdx.release(allocator, dragged);
        const searched = try stdx.reserve(allocator, u8, search_bytes_max);
        return .{
            .limits = limits,
            .arriving = arriving,
            .leaving = .init(.{ .clipboard = copied, .primary = selected, .search = searched }),
            .dropped = dropped,
            .dragged = dragged,
        };
    }

    pub fn deinit(memory: *ClipboardMemory, allocator: std.mem.Allocator) void {
        stdx.release(allocator, memory.dragged);
        stdx.release(allocator, memory.dropped);
        for (memory.leaving.values) |bytes| stdx.release(allocator, bytes);
        stdx.release(allocator, memory.arriving);
        memory.* = undefined;
    }

    /// Keeps what the app copies. What it returns stays until the next one.
    pub fn keep(
        memory: *ClipboardMemory,
        to: Selection,
        kind: Kind,
        bytes: []const u8,
    ) error{TooLong}!Kept {
        assert(kind == .text or to == .clipboard);
        if (bytes.len > memory.limits.of(kind)) return error.TooLong;
        const whole = memory.leaving.get(to);
        if (bytes.len > whole.len) return error.TooLong;
        const room = whole[0..bytes.len];
        // The app may be copying again what it has just pasted, but never what is kept here.
        @memcpy(room, bytes);
        return .{ .kind = kind, .bytes = room };
    }

    /// What this same app copied, without going through the desktop.
    pub fn arrive(memory: *ClipboardMemory, kept: Kept, wanted: Kind) ClipboardAnswer.Result {
        if (kept.bytes.len == 0 or kept.kind != wanted) return .nothing;
        const arrived = memory.arriving[0..kept.bytes.len];
        @memcpy(arrived, kept.bytes);
        return switch (wanted) {
            .text => .{ .text = arrived },
            .picture => .{ .picture = arrived },
        };
    }

    /// Where something of this kind arrives, with the byte that is too much.
    pub fn room_for(memory: *ClipboardMemory, kind: Kind) []u8 {
        return memory.arriving[0 .. @as(usize, memory.limits.of(kind)) + 1];
    }
};

/// The last thing that the app copied.
pub const Kept = struct { kind: Kind = .text, bytes: []const u8 = "" };

/// The clipboard of an app without a screen. Nobody else has it, and its answers come at once.
pub const MemoryClipboard = struct {
    queue: *EventQueue,
    memory: *ClipboardMemory,
    kept: std.EnumArray(Selection, Kept) = .initFill(.{}),
    /// The last thing that was dragged out of the app, as another program would get it.
    dragged: ?struct { kind: stdx.DropKind, bytes: []const u8 } = null,

    pub fn access(clipboard: *MemoryClipboard) Clipboard {
        const functions: *const Clipboard.Functions = &.{
            .write = &write,
            .read = &read,
            .drag = &drag,
        };
        return .{ .context = clipboard, .functions = functions };
    }

    fn drag(context: *anyopaque, _: WindowIndex, what: stdx.Dragging) Clipboard.WriteError!void {
        const clipboard: *MemoryClipboard = @ptrCast(@alignCast(context));
        const bytes = try pack(what, clipboard.memory.dragged);
        clipboard.dragged = .{ .kind = what, .bytes = bytes };
    }

    fn write(
        context: *anyopaque,
        to: Selection,
        kind: Kind,
        bytes: []const u8,
    ) Clipboard.WriteError!void {
        const clipboard: *MemoryClipboard = @ptrCast(@alignCast(context));
        clipboard.kept.set(to, try clipboard.memory.keep(to, kind, bytes));
    }

    fn read(context: *anyopaque, from: Selection, kind: Kind) bool {
        const clipboard: *MemoryClipboard = @ptrCast(@alignCast(context));
        if (clipboard.queue.has_answer()) return false;
        clipboard.queue.push(0, .{ .clipboard = .{
            .from = from,
            .kind = kind,
            .result = clipboard.memory.arrive(clipboard.kept.get(from), kind),
        } });
        return true;
    }
};

test "clipboard: empty, exactly full, one too many, and what is not a text" {
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, EventQueue.events_min);
    defer queue.deinit(allocator);
    var memory: ClipboardMemory = try .init(allocator, .{ .text_bytes_max = 4 });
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

test "clipboard: a picture and a text take the place of each other, each with its limit" {
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, EventQueue.events_min);
    defer queue.deinit(allocator);
    const limits: ClipboardMemory.Limits = .{ .text_bytes_max = 4, .picture_bytes_max = 6 };
    var memory: ClipboardMemory = try .init(allocator, limits);
    defer memory.deinit(allocator);
    var kept: MemoryClipboard = .{ .queue = &queue, .memory = &memory };
    const clipboard = kept.access();
    try clipboard.write(.clipboard, "text");
    try std.testing.expectError(error.TooLong, clipboard.write(.clipboard, "texts"));
    try std.testing.expectError(error.TooLong, clipboard.write_picture("picture"));
    try std.testing.expect(clipboard.read_picture());
    const refused = queue.pop().?.event.clipboard;
    try std.testing.expectEqual(.picture, refused.kind);
    try std.testing.expect(refused.result == .nothing);
    // It is no text, and it does not have to look like one.
    try clipboard.write_picture("\xffimage");
    try std.testing.expect(clipboard.read_picture());
    try std.testing.expectEqualStrings("\xffimage", queue.pop().?.event.clipboard.result.picture);
    try std.testing.expect(clipboard.read(.clipboard));
    try std.testing.expect(queue.pop().?.event.clipboard.result == .nothing);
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
            var memory: ClipboardMemory = try .init(failing, .{
                .text_bytes_max = 8,
                .drop_bytes_max = 8,
            });
            memory.deinit(failing);
        }
    }.reserve, .{});
}
