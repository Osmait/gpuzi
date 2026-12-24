//! Copying and pasting on a Mac. The system keeps what is copied, also after the app ends, and
//! gives it at once, so there is nothing to wait for. The answer still comes in the queue.
//!
//! macOS may ask the person before it gives what another program copied. It says that it does not
//! when the person has just asked to paste. If they refuse, it is as if there was nothing.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const Clipboard = @import("../clipboard.zig").Clipboard;
const ClipboardAnswer = @import("../clipboard.zig").ClipboardAnswer;
const ClipboardMemory = @import("../clipboard.zig").ClipboardMemory;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const Kind = @import("../clipboard.zig").Kind;
const Selection = @import("../clipboard.zig").Selection;
const now_ns = @import("../clock.zig").now_ns;
const WindowIndex = stdx.WindowIndex;
const objc = stdx.objc;
const send = objc.send;
const assert = stdx.assert;

extern const NSPasteboardTypeString: Id;
extern const NSPasteboardTypePNG: Id;
extern const NSPasteboardNameFind: Id;

const encoding_utf8: usize = 4;

pub const MacClipboard = struct {
    queue: *EventQueue,
    memory: *ClipboardMemory,
    /// Null for the one of the person, which is looked for only when it is used. Tests always give
    /// one of their own.
    pasteboard: Id = null,
    /// The same for what was looked for.
    search_board: Id = null,
    /// The window starts a drag, because only it knows what was pressed. Null where there is none.
    dragger: ?Dragger = null,

    pub const Dragger = struct {
        context: *anyopaque,
        start: *const fn (*anyopaque, WindowIndex, stdx.Dragging) Clipboard.WriteError!void,
    };

    pub fn access(clipboard: *MacClipboard) Clipboard {
        const functions: *const Clipboard.Functions = &.{
            .write = &write,
            .read = &read,
            .drag = &start_drag,
        };
        return .{ .context = clipboard, .functions = functions };
    }

    fn start_drag(
        context: *anyopaque,
        window: WindowIndex,
        what: stdx.Dragging,
    ) Clipboard.WriteError!void {
        const clipboard: *MacClipboard = @ptrCast(@alignCast(context));
        const dragger = clipboard.dragger orelse return error.NotAvailable;
        return dragger.start(dragger.context, window, what);
    }

    fn board(clipboard: *const MacClipboard, which: Selection) Id {
        if (which == .search) {
            if (clipboard.search_board) |given| return given;
        } else if (clipboard.pasteboard) |given| return given;
        // What the person copied is not for a test to read, nor to replace.
        assert(!builtin.is_test);
        const boards = objc.class("NSPasteboard");
        if (which != .search) return send(Id, boards, "generalPasteboard", .{});
        return send(Id, boards, "pasteboardWithName:", .{NSPasteboardNameFind});
    }

    fn write(
        context: *anyopaque,
        to: Selection,
        kind: Kind,
        bytes: []const u8,
    ) Clipboard.WriteError!void {
        const clipboard: *MacClipboard = @ptrCast(@alignCast(context));
        // A Mac does not keep what is only selected.
        if (to == .primary) return error.NotAvailable;
        if (bytes.len > clipboard.memory.limits.of(kind)) return error.TooLong;
        const pool: objc.Pool = .start();
        defer pool.end();
        const copied = switch (kind) {
            .text => text_of(bytes),
            .picture => send(Id, objc.class("NSData"), "dataWithBytes:length:", .{
                bytes.ptr, bytes.len,
            }),
        } orelse return error.OutOfMemory;
        const pasteboard = clipboard.board(to);
        _ = send(isize, pasteboard, "clearContents", .{});
        const is_there = switch (kind) {
            .text => send(objc.Bool, pasteboard, "setString:forType:", .{
                copied, NSPasteboardTypeString,
            }),
            .picture => send(objc.Bool, pasteboard, "setData:forType:", .{
                copied, NSPasteboardTypePNG,
            }),
        };
        if (!objc.is_yes(is_there)) return error.NotAvailable;
    }

    /// With its size, because a zero may be in the middle.
    fn text_of(bytes: []const u8) Id {
        const text = send(Id, objc.class("NSString"), "alloc", .{});
        const made = send(Id, text, "initWithBytes:length:encoding:", .{
            bytes.ptr, bytes.len, encoding_utf8,
        });
        return send(Id, made, "autorelease", .{});
    }

    fn read(context: *anyopaque, from: Selection, kind: Kind) bool {
        const clipboard: *MacClipboard = @ptrCast(@alignCast(context));
        // Its text is in the memory that this one would need.
        if (clipboard.queue.has_answer()) return false;
        const answer: ClipboardAnswer = .{
            .from = from,
            .kind = kind,
            .result = if (from == .primary) .nothing else clipboard.take(from, kind),
        };
        clipboard.queue.push(now_ns(), .{ .clipboard = answer });
        return true;
    }

    fn take(clipboard: *MacClipboard, from: Selection, kind: Kind) ClipboardAnswer.Result {
        const pool: objc.Pool = .start();
        defer pool.end();
        const pasteboard = clipboard.board(from);
        const found = switch (kind) {
            .text => send(Id, pasteboard, "stringForType:", .{NSPasteboardTypeString}),
            .picture => send(Id, pasteboard, "dataForType:", .{NSPasteboardTypePNG}),
        } orelse return if (kind == .text and has_bytes(pasteboard)) .not_text else .nothing;
        if (send(usize, found, "length", .{}) == 0) return .nothing;
        const bytes = switch (kind) {
            .text => bytes_of_text(found) orelse return .not_text,
            .picture => bytes_of_data(found) orelse return .failed,
        };
        // The byte that is too much in this room is for whoever does not know the size before.
        const room = clipboard.memory.room_for(kind);
        if (bytes.len >= room.len) return .too_long;
        @memcpy(room[0..bytes.len], bytes);
        return switch (kind) {
            .text => .{ .text = room[0..bytes.len] },
            .picture => .{ .picture = room[0..bytes.len] },
        };
    }
};

/// Whether there are bytes that say to be text. The pasteboard gives no text for wrong ones.
fn has_bytes(pasteboard: Id) bool {
    const data = send(Id, pasteboard, "dataForType:", .{NSPasteboardTypeString});
    return send(usize, data, "length", .{}) > 0;
}

/// One that no other program has. The unique names of the system are made of the time, and two
/// programs that start together get the same ones.
pub fn pasteboard_of_test() Id {
    comptime assert(builtin.is_test);
    const count = struct {
        var made: u32 = 0;
    };
    count.made += 1;
    var room: [64]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&room, "dev.gpuzi.test.{d}.{d}", .{
        std.c.getpid(), count.made,
    }, 0) catch unreachable;
    return send(Id, objc.class("NSPasteboard"), "pasteboardWithName:", .{objc.string(name)});
}

/// Until the pool of the moment ends. Null for halves of letters, which are no UTF-8.
pub fn bytes_of_text(text: Id) ?[]const u8 {
    const bytes = send(?[*]const u8, text, "UTF8String", .{}) orelse return null;
    const size = send(usize, text, "lengthOfBytesUsingEncoding:", .{encoding_utf8});
    return if (size == 0) null else bytes[0..size];
}

fn bytes_of_data(data: Id) ?[]const u8 {
    const bytes = send(?[*]const u8, data, "bytes", .{}) orelse return null;
    return bytes[0..send(usize, data, "length", .{})];
}

const expect = std.testing.expect;
const expect_error = std.testing.expectError;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

/// A pasteboard that only this test knows, and that goes away with it.
const Case = struct {
    queue: EventQueue,
    memory: ClipboardMemory,
    clipboard: MacClipboard,

    fn init(case: *Case, limits: ClipboardMemory.Limits) !void {
        const allocator = std.testing.allocator;
        case.queue = try .init(allocator, EventQueue.events_min);
        errdefer case.queue.deinit(allocator);
        case.memory = try .init(allocator, limits);
        const own = pasteboard_of_test();
        case.clipboard = .{
            .queue = &case.queue,
            .memory = &case.memory,
            .pasteboard = objc.retain(own),
        };
    }

    fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        send(void, case.clipboard.pasteboard, "releaseGlobally", .{});
        objc.release(case.clipboard.pasteboard);
        case.memory.deinit(allocator);
        case.queue.deinit(allocator);
    }

    fn answer(case: *Case) !ClipboardAnswer {
        const entry = case.queue.pop() orelse return error.NoAnswer;
        return entry.event.clipboard;
    }

    fn change_count(case: *const Case) isize {
        return send(isize, case.clipboard.pasteboard, "changeCount", .{});
    }
};

test "mac clipboard: another program gets the text, and the app gets the one of another" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(.{ .text_bytes_max = 16 });
    defer case.deinit();
    const clipboard = case.clipboard.access();
    const pasteboard = case.clipboard.pasteboard;
    try expect(clipboard.read(.clipboard));
    try expect((try case.answer()).result == .nothing);
    try clipboard.write(.clipboard, "año 漢 👍");
    const seen = send(Id, pasteboard, "stringForType:", .{NSPasteboardTypeString});
    try expect_text("año 漢 👍", objc.bytes_of(seen));

    _ = send(isize, pasteboard, "clearContents", .{});
    try expect(objc.is_yes(send(objc.Bool, pasteboard, "setString:forType:", .{
        objc.string("from other"), NSPasteboardTypeString,
    })));
    try expect(clipboard.read(.clipboard));
    // The first one is still waiting, and its text must not change under it.
    try expect(!clipboard.read(.clipboard));
    const answer = try case.answer();
    try expect_equal(.text, answer.kind);
    try expect_text("from other", answer.result.text);
}

test "mac clipboard: exactly full, one too many, and what stays when nothing is copied" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(.{ .text_bytes_max = 4 });
    defer case.deinit();
    const clipboard = case.clipboard.access();
    try clipboard.write(.clipboard, "a\x00bc");
    const count = case.change_count();
    try clipboard.write(.clipboard, "");
    try expect_error(error.TooLong, clipboard.write(.clipboard, "fuller"));
    try expect_error(error.NotText, clipboard.write(.clipboard, "\xff"));
    try expect_error(error.NotAvailable, clipboard.write(.primary, "a"));
    try expect_error(error.TooLong, clipboard.write_picture("p"));
    try expect_equal(count, case.change_count());
    try expect(clipboard.read(.clipboard));
    try expect_text("a\x00bc", (try case.answer()).result.text);
    try expect(clipboard.read(.primary));
    try expect((try case.answer()).result == .nothing);
    // Another program may copy more than the app can take, and then it gets none of it.
    _ = send(isize, case.clipboard.pasteboard, "clearContents", .{});
    _ = send(objc.Bool, case.clipboard.pasteboard, "setString:forType:", .{
        objc.string("fuller"), NSPasteboardTypeString,
    });
    try expect(clipboard.read(.clipboard));
    try expect((try case.answer()).result == .too_long);
    // It says that it is text, and it is not.
    _ = send(isize, case.clipboard.pasteboard, "clearContents", .{});
    const broken = send(Id, objc.class("NSData"), "dataWithBytes:length:", .{
        @as([*]const u8, "\xff"), @as(usize, 1),
    });
    _ = send(objc.Bool, case.clipboard.pasteboard, "setData:forType:", .{
        broken, NSPasteboardTypeString,
    });
    try expect(clipboard.read(.clipboard));
    try expect((try case.answer()).result == .not_text);
}

test "mac clipboard: a picture and a text take the place of each other" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var case: Case = undefined;
    try case.init(.{ .text_bytes_max = 4, .picture_bytes_max = 8 });
    defer case.deinit();
    const clipboard = case.clipboard.access();
    try clipboard.write(.clipboard, "text");
    try expect(clipboard.read_picture());
    try expect((try case.answer()).result == .nothing);
    try expect_error(error.TooLong, clipboard.write_picture("nine byte"));
    // It is no text, and it does not have to look like one.
    try clipboard.write_picture("\x89PNG\x00\xff");
    const data = send(Id, case.clipboard.pasteboard, "dataForType:", .{NSPasteboardTypePNG});
    try expect_text("\x89PNG\x00\xff", bytes_of_data(data).?);
    try expect(clipboard.read_picture());
    const answer = try case.answer();
    try expect_equal(.picture, answer.kind);
    try expect_text("\x89PNG\x00\xff", answer.result.picture);
    try expect(clipboard.read(.clipboard));
    try expect((try case.answer()).result == .nothing);
}
