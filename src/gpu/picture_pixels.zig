//! What is done with the pixels of a picture outside of the GPU.

const std = @import("std");
const stdx = @import("stdx");
const Size = @import("frame_schedule.zig").Size;
const assert = stdx.assert;

const bytes_per_pixel = 4;

/// Null for one that is larger than any buffer here.
pub fn picture_bytes(size: Size) ?u32 {
    const pixels = @as(u64, size.width) * size.height;
    return std.math.cast(u32, std.math.mul(u64, pixels, bytes_per_pixel) catch return null);
}

/// Windows have blue first, and pictures have red first.
pub fn swap_red_and_blue(pixels: []u8) void {
    assert(pixels.len % bytes_per_pixel == 0);
    var at: usize = 0;
    while (at < pixels.len) : (at += bytes_per_pixel) {
        std.mem.swap(u8, &pixels[at], &pixels[at + 2]);
    }
}

test "picture: red and blue change places, and green and the alpha stay" {
    var pixels = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    swap_red_and_blue(&pixels);
    try std.testing.expectEqualSlices(u8, &.{ 3, 2, 1, 4, 7, 6, 5, 8 }, &pixels);
}

test "picture: one that does not fit in a buffer says so" {
    try std.testing.expectEqual(24, picture_bytes(.{ .width = 2, .height = 3 }));
    try std.testing.expectEqual(1 << 30, picture_bytes(.{ .width = 1 << 14, .height = 1 << 14 }));
    try std.testing.expectEqual(null, picture_bytes(.{ .width = 1 << 15, .height = 1 << 15 }));
    const most = std.math.maxInt(u32);
    try std.testing.expectEqual(null, picture_bytes(.{ .width = most, .height = most }));
}
