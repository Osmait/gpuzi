//! What an input method is composing: letters that are not written yet, such as the sounds of a
//! word in Japanese before one is chosen (ADR 0028).

const std = @import("std");
const assert = @import("assert.zig").assert;

pub const Composed = struct {
    /// It comes from another program, so it may not even be text. Never above `size_max`.
    text: []const u8 = "",
    /// Where the caret goes, or the part that is being chosen. Null to hide it.
    caret: ?Range = .{ .start = 0, .end = 0 },

    /// In bytes from the start of the text.
    pub const Range = struct { start: u32, end: u32 };

    pub const size_max = 256;

    /// Cuts what is too long, never in the middle of a letter. Two places below zero hide the
    /// caret, and any other one is brought inside of the text.
    pub fn of(text: []const u8, start: i32, end: i32) Composed {
        const size = fitting(text, size_max);
        const places = [2]u32{ bounded(start, size), bounded(end, size) };
        return .{
            .text = text[0..size],
            .caret = if (start < 0 and end < 0) null else .{
                .start = @min(places[0], places[1]),
                .end = @max(places[0], places[1]),
            },
        };
    }
};

fn bounded(place: i32, size: u32) u32 {
    return @min(@as(u32, @intCast(@max(0, place))), size);
}

/// How many bytes of a text go in this room without cutting a letter. Never zero when there is
/// something, so whoever sends a text piece by piece always ends. What is not UTF-8 may be cut.
pub fn fitting(text: []const u8, room: u32) u32 {
    assert(room >= 4);
    if (text.len <= room) return @intCast(text.len);
    // The first byte of a letter is the only one that does not start with "10".
    for (0..4) |back| {
        const size = room - @as(u32, @intCast(back));
        if (text[size] & 0xc0 != 0x80) return size;
    }
    return room;
}

test "composed: a long text is cut between two letters, and the caret stays inside" {
    const letters: [100][3]u8 = @splat("漢".*);
    const long = "a" ++ @as([300]u8, @bitCast(letters));
    const composed: Composed = .of(long, 500, 2);
    try std.testing.expectEqualStrings(long[0..256], composed.text);
    try std.testing.expectEqual(Composed.Range{ .start = 2, .end = 256 }, composed.caret.?);
    try std.testing.expectEqual(255, Composed.of(long[1..], 0, 0).text.len);
    try std.testing.expectEqual(null, Composed.of("a", -1, -1).caret);
    try std.testing.expectEqual(0, Composed.of("a", -5, 0).caret.?.start);
}

test "composed: bytes that are no text are cut anywhere, and never in pieces of nothing" {
    const broken: [40]u8 = @splat(0x80);
    try std.testing.expectEqual(16, fitting(&broken, 16));
    try std.testing.expectEqual(3, fitting(broken[0..3], 16));
    try std.testing.expectEqual(15, fitting("0123456789abcdeñ", 16));
}
