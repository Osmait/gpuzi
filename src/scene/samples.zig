//! Numbers of a few bits, as image files pack them.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// One of 1, 2, 4 or 8 bits. The first one of a byte is in its high bits.
pub fn packed_at(line: []const u8, index: usize, bits: u8) u8 {
    if (bits == 8) return line[index];
    assert(bits == 1 or bits == 2 or bits == 4);
    const in_byte = 8 / bits;
    const shift: u3 = @intCast(8 - bits - (index % in_byte) * bits);
    return line[index / in_byte] >> shift & ((@as(u8, 1) << @intCast(bits)) - 1);
}

/// Of `most` made of 255, rounded. More than the most is the most.
pub fn scaled(value: u32, most: u32) u8 {
    assert(most > 0);
    const wide: u64 = @min(value, most);
    // This is for each number of a picture, and a division takes longer than all the rest. With a
    // number that is known while compiling there is none.
    return switch (most) {
        255 => @intCast(wide),
        65_535 => @intCast((wide * 255 + 65_535 / 2) / 65_535),
        else => @intCast((wide * 255 + most / 2) / most),
    };
}

/// Opaque pixels, from the first bytes of each one: a gray, or a red, a green and a blue. From one
/// pixel to the next there are `each`.
pub fn put_colors(piece: [][4]u8, bytes: []const u8, each: usize, is_gray: bool) void {
    assert(each >= @as(usize, if (is_gray) 1 else 3));
    if (is_gray) {
        for (piece, 0..) |*pixel, index| {
            const level = bytes[index * each];
            pixel.* = .{ level, level, level, 255 };
        }
        return;
    }
    for (piece, 0..) |*pixel, index| pixel.* = bytes[index * each ..][0..3].* ++ [1]u8{255};
}

test "samples: the first one is in the high bits, and the most is 255" {
    const line = [_]u8{ 0b1011_0001, 0b0110_1100 };
    try std.testing.expectEqual(1, packed_at(&line, 0, 1));
    try std.testing.expectEqual(0, packed_at(&line, 8, 1));
    try std.testing.expectEqual(0b11, packed_at(&line, 1, 2));
    try std.testing.expectEqual(0b1100, packed_at(&line, 3, 4));
    try std.testing.expectEqual(0b0110_1100, packed_at(&line, 1, 8));
    try std.testing.expectEqual(255, scaled(1, 1));
    try std.testing.expectEqual(132, scaled(16, 31));
    try std.testing.expectEqual(255, scaled(9, 7));
    try std.testing.expectEqual(255, scaled(std.math.maxInt(u32), std.math.maxInt(u32)));
}

test "samples: what needs no division is what the division gives" {
    for ([_]u32{ 255, 65_535 }) |most| {
        for (0..most + 2) |value| {
            const wide: u64 = @min(value, most);
            const expected = (wide * 255 + most / 2) / most;
            try std.testing.expectEqual(expected, scaled(@intCast(value), most));
        }
    }
}
