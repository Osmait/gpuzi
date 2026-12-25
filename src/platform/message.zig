//! What other programs say. The bytes come in pieces of any size, and leave as whole lines
//! through the event queue, in one order with the rest (D6, ADR 0023).

const std = @import("std");
const stdx = @import("stdx");
const EventQueue = @import("event.zig").EventQueue;
const assert = stdx.assert;

/// More conversations at the same time than this is not what an app of 0.1 needs.
pub const channels_max = 4;

/// Which channel of the app, in the order of `sources.channels`. It is a type of its own so that
/// a window, or anything else that is counted, cannot take its place (ADR 0096).
pub const ChannelIndex = enum(u8) {
    _,

    pub fn of(number: usize) ChannelIndex {
        return @fromBackingInt(@intCast(number));
    }

    pub fn index(channel: ChannelIndex) u8 {
        return @backingInt(channel);
    }
};

pub const ChannelNews = enum(u8) {
    /// Without the end of the line. Any byte may be in it.
    line,
    /// Something is missing. What was learned from this channel may not be true any more.
    lost,
    /// It is over, also when the app closed it or when nobody answered. It can be opened again.
    closed,
};

pub const Message = struct {
    channel: ChannelIndex,
    what: ChannelNews,
    /// Good until the event is handled.
    bytes: []const u8 = "",
};

/// Where a message ends.
pub const Framing = enum {
    lines,
    /// When the other side closes. For an answer that is sent once.
    whole,
};

/// The reserved room of one channel. It never loses a byte that fits: when the queue is full it
/// stops reading, and the rest waits in the other program.
pub const LineBuffer = struct {
    bytes: []u8,
    framing: Framing = .lines,
    /// Where the next line starts, and where the last byte read ends.
    first: u32 = 0,
    last: u32 = 0,
    /// No line ends before this byte, so nobody looks there again.
    seen: u32 = 0,
    /// In the middle of a line that does not fit.
    skips: bool = false,
    stage: Stage = .over,
    /// There is something to tell, and the queue had no room for it.
    is_behind: bool = false,
    /// How many bytes were looked at to find where lines end, for the tests.
    looked_count: u64 = 0,

    pub const size_min = 16;

    const Stage = enum {
        open,
        /// Nothing more will come, and the app has not been told everything yet.
        ended,
        /// The app was told that it is over.
        over,
    };

    pub fn restart(buffer: *LineBuffer, framing: Framing) void {
        assert(buffer.bytes.len >= size_min);
        assert(buffer.stage == .over);
        buffer.* = .{ .bytes = buffer.bytes, .framing = framing, .stage = .open };
    }

    /// Where to read into. Empty when there is nothing to read for now. Lines that still wait in
    /// the queue point here, so the bytes move only when there are none.
    pub fn room(buffer: *LineBuffer, lines_waiting: u32) []u8 {
        if (buffer.stage != .open) return &.{};
        if (lines_waiting == 0 and buffer.first > 0) {
            const rest = buffer.bytes[buffer.first..buffer.last];
            @memmove(buffer.bytes[0..rest.len], rest);
            buffer.seen -|= buffer.first;
            buffer.first = 0;
            buffer.last = @intCast(rest.len);
        }
        return buffer.bytes[buffer.last..];
    }

    /// This many bytes were written in `room`.
    pub fn fill(buffer: *LineBuffer, size: u64) void {
        assert(buffer.stage == .open);
        assert(size <= buffer.bytes.len - buffer.last);
        buffer.last += @intCast(size);
    }

    /// Half an answer is worse than none, so it is told only when the other side finished it.
    pub fn end(buffer: *LineBuffer, how: enum { finished, broken }) void {
        assert(buffer.stage == .open);
        buffer.stage = .ended;
        if (buffer.framing == .whole and how == .broken) buffer.skips = true;
        // So that somebody comes to tell it, also when nothing else happens.
        buffer.is_behind = true;
    }

    /// The app never heard that it is over.
    pub fn end_again(buffer: *LineBuffer) void {
        if (buffer.stage != .over) return;
        buffer.stage = .ended;
        buffer.is_behind = true;
    }

    /// Tells as much as the queue takes.
    pub fn deliver(
        buffer: *LineBuffer,
        channel: ChannelIndex,
        time_ns: u64,
        queue: *EventQueue,
    ) void {
        buffer.is_behind = false;
        if (buffer.stage == .over) return;
        // Ends because each turn gives out a line or stops.
        while (true) {
            const found = buffer.find_end() orelse break;
            if (buffer.skips) {
                buffer.skips = false;
            } else {
                if (!queue.has_room_for_line(channel)) {
                    buffer.is_behind = true;
                    return;
                }
                const bytes = buffer.bytes[buffer.first..found.last];
                queue.push(time_ns, .{ .message = .{
                    .channel = channel,
                    .what = .line,
                    .bytes = bytes,
                } });
            }
            buffer.first = found.next;
        }
        if (buffer.stage == .ended) {
            // Half a line at the end says nothing that can be trusted.
            buffer.stage = .over;
            return queue.push(time_ns, .{ .message = .{ .channel = channel, .what = .closed } });
        }
        if (buffer.last - buffer.first < buffer.bytes.len) return;
        // One line takes all the room. What was read of it is dropped, and so is what is left.
        if (!buffer.skips) {
            if (!queue.has_room_for_line(channel)) {
                buffer.is_behind = true;
                return;
            }
            queue.push(time_ns, .{ .message = .{ .channel = channel, .what = .lost } });
            buffer.skips = true;
        }
        buffer.last = buffer.first;
        buffer.seen = buffer.first;
    }

    const End = struct { last: u32, next: u32 };

    fn find_end(buffer: *LineBuffer) ?End {
        if (buffer.framing == .whole) {
            if (buffer.stage != .ended) return null;
            if (buffer.skips or buffer.first == buffer.last) return null;
            // As long as a line that does not fit, and the same must not depend on who was faster.
            if (buffer.last - buffer.first == buffer.bytes.len) return null;
            return .{ .last = buffer.last, .next = buffer.last };
        }
        const start = @max(buffer.first, buffer.seen);
        const unread = buffer.bytes[start..buffer.last];
        const found = std.mem.indexOfScalar(u8, unread, '\n');
        buffer.looked_count += if (found) |offset| offset + 1 else unread.len;
        // The end that was found is there again when the queue had no room for the line.
        buffer.seen = if (found) |offset| start + @as(u32, @intCast(offset)) else buffer.last;
        if (found == null) return null;
        const last = buffer.seen;
        return .{ .last = last, .next = last + 1 };
    }
};

/// Reads `text` in pieces of `piece` bytes, taking everything from the queue each time, and writes
/// what the app heard into `heard`.
fn expect_heard(framing: Framing, text: []const u8, piece: u32, expected: []const u8) !void {
    var storage: [LineBuffer.size_min]u8 = undefined;
    var heard: [256]u8 = undefined;
    var heard_count: u32 = 0;
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .channels = 1 });
    var buffer: LineBuffer = .{ .bytes = &storage };
    buffer.restart(framing);
    var rest = text;
    for (0..1_000) |_| {
        const room = buffer.room(queue.lines_waiting[0]);
        const size = @min(room.len, piece, rest.len);
        @memcpy(room[0..size], rest[0..size]);
        rest = rest[size..];
        if (size > 0) buffer.fill(size) else if (buffer.stage == .open and rest.len == 0) {
            buffer.end(.finished);
        }
        buffer.deliver(.of(0), 0, &queue);
        while (queue.pop()) |entry| {
            const message = entry.event.message;
            const bytes = switch (message.what) {
                .line => message.bytes,
                .lost => "LOST",
                .closed => "END",
            };
            for ([_][]const u8{ bytes, "|" }) |part| {
                @memcpy(heard[heard_count..][0..part.len], part);
                heard_count += @intCast(part.len);
            }
            if (message.what != .closed) continue;
            return std.testing.expectEqualStrings(expected, heard[0..heard_count]);
        }
    }
    return error.NeverEnds;
}

test "message: lines come out whole, however the bytes arrive" {
    for (1..20) |piece| {
        const size: u32 = @intCast(piece);
        try expect_heard(.lines, "", size, "END|");
        try expect_heard(.lines, "one\n\ntwo\xff\x00\nhalf", size, "one||two\xff\x00|END|");
        try expect_heard(.whole, "one\ntwo", size, "one\ntwo|END|");
    }
}

test "message: a line that fits exactly arrives, and one byte more is lost" {
    const fits = "123456789012345";
    try std.testing.expectEqual(LineBuffer.size_min, fits.len + 1);
    for (1..20) |piece| {
        const size: u32 = @intCast(piece);
        try expect_heard(.lines, fits ++ "\na\n", size, fits ++ "|a|END|");
        try expect_heard(.lines, fits ++ "6\na\n", size, "LOST|a|END|");
        const longer = fits ++ fits ++ fits ++ "\na\n" ++ fits ++ fits;
        try expect_heard(.lines, longer, size, "LOST|a|LOST|END|");
        try expect_heard(.whole, fits ++ "67", size, "LOST|END|");
        try expect_heard(.whole, fits, size, fits ++ "|END|");
    }
}

test "message: an answer that breaks is not told, and the lines before the break are" {
    var storage: [LineBuffer.size_min]u8 = undefined;
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .channels = 1 });
    var buffer: LineBuffer = .{ .bytes = &storage };
    for ([_]Framing{ .whole, .lines }) |framing| {
        buffer.restart(framing);
        @memcpy(buffer.room(0)[0..3], "a\nb");
        buffer.fill(3);
        buffer.end(.broken);
        buffer.deliver(.of(0), 0, &queue);
        if (framing == .lines) {
            try std.testing.expectEqualStrings("a", queue.pop().?.event.message.bytes);
        }
        try std.testing.expectEqual(.closed, queue.pop().?.event.message.what);
        try std.testing.expectEqual(null, queue.pop());
    }
}

/// How many bytes are looked at while one line of `size` arrives in pieces of 8, with something
/// else that happens after each one.
fn looked_for_line(size: u32) !u64 {
    var storage: [1 << 10]u8 = @splat('a');
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .channels = 1 });
    var buffer: LineBuffer = .{ .bytes = &storage };
    buffer.restart(.lines);
    // One before it, so that it moves to the start of the room while it arrives.
    @memcpy(buffer.room(0)[0..2], "a\n");
    buffer.fill(2);
    var left = size;
    while (left > 0) {
        for (0..2) |_| buffer.deliver(.of(0), 0, &queue);
        while (queue.pop()) |entry| {
            try std.testing.expectEqualStrings("a", entry.event.message.bytes);
        }
        const piece = @min(left, 8);
        left -= piece;
        const room = buffer.room(0);
        @memset(room[0..piece], 'b');
        if (left == 0) room[piece - 1] = '\n';
        buffer.fill(piece);
    }
    // The queue has no room for it at first.
    while (queue.has_room_for_line(.of(0))) queue.push(0, .{ .message = .{
        .channel = .of(0),
        .what = .line,
    } });
    for (0..4) |_| buffer.deliver(.of(0), 0, &queue);
    try std.testing.expect(buffer.is_behind);
    while (queue.pop()) |_| {}
    buffer.deliver(.of(0), 0, &queue);
    const line = queue.pop().?.event.message.bytes;
    try std.testing.expectEqual(size - 1, line.len);
    try std.testing.expect(std.mem.allEqual(u8, line, 'b'));
    return buffer.looked_count;
}

test "message: each byte of a line that arrives in pieces is looked at once" {
    // The one before it, and the end that is found again while there is no room.
    const few = 2 + 5;
    for ([_]u32{ 64, 128, 256, 512, 1000 }) |size| {
        try std.testing.expect(try looked_for_line(size) <= size + few);
    }
}

test "message: what does not fit in the queue waits, and nothing is lost" {
    var storage: [64]u8 = undefined;
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .channels = 1 });
    var buffer: LineBuffer = .{ .bytes = &storage };
    buffer.restart(.lines);
    const text = "0\n1\n2\n3\n4\n5\n6\n7\n8\n9\n";
    @memcpy(buffer.room(0)[0..text.len], text);
    buffer.fill(text.len);
    buffer.end(.finished);
    for (0..10) |number| {
        buffer.deliver(.of(0), 0, &queue);
        const message = queue.pop().?.event.message;
        try std.testing.expectEqual(.line, message.what);
        try std.testing.expectEqual('0' + number, message.bytes[0]);
    }
    buffer.deliver(.of(0), 0, &queue);
    try std.testing.expectEqual(.closed, queue.pop().?.event.message.what);
    try std.testing.expectEqual(null, queue.pop());
}
