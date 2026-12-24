//! Where the pixels of a photo go as they are read: smaller than in the file, or turned to be seen
//! as it was taken.

const std = @import("std");
const stdx = @import("stdx");
const Orientation = @import("exif.zig").Orientation;
const assert = stdx.assert;

/// How much smaller a photo is kept. The pixels of a square become one.
pub const Reduction = enum(u2) {
    none,
    half,
    quarter,
    eighth,

    pub fn side(reduction: Reduction) u32 {
        return @as(u32, 1) << @backingInt(reduction);
    }

    /// What is left of a length. A piece of a square is one too.
    pub fn of(reduction: Reduction, length: u32) u32 {
        return (length + reduction.side() - 1) >> @backingInt(reduction);
    }
};

pub const Target = struct {
    /// Red, green, blue and alpha, row after row.
    pixels: []u8,
    /// Before turning it.
    width: u32,
    height: u32,
    orientation: Orientation = .upright,

    /// A piece of a row of the file.
    pub fn put(target: *const Target, x: u32, y: u32, piece: []const u8) void {
        assert(piece.len % 4 == 0);
        const start = (@as(usize, y) * target.width + x) * 4;
        if (target.orientation == .upright) {
            @memcpy(target.pixels[start..][0..piece.len], piece);
            return;
        }
        const stride: usize = if (target.orientation.swaps_sides()) target.height else target.width;
        for (0..piece.len / 4) |index| {
            const column = x + @as(u32, @intCast(index));
            const place = target.orientation.place(column, y, target.width, target.height);
            const at = (place[1] * stride + place[0]) * 4;
            target.pixels[at..][0..4].* = piece[index * 4 ..][0..4].*;
        }
    }
};

/// The mean of each square of a plane, at the start of the same plane. Returns the new stride.
pub fn shrink_plane(
    plane: []u8,
    stride: u32,
    width: u32,
    height: u32,
    reduction: Reduction,
) u32 {
    const side = reduction.side();
    if (side == 1) return stride;
    const wide = reduction.of(width);
    for (0..reduction.of(height)) |y| for (0..wide) |x| {
        const left: u32 = @intCast(x * side);
        const top: u32 = @intCast(y * side);
        const right = @min(left + side, width);
        const bottom = @min(top + side, height);
        var sum: u32 = 0;
        for (top..bottom) |row| {
            for (plane[row * stride + left .. row * stride + right]) |value| sum += value;
        }
        const count = (right - left) * (bottom - top);
        // It never goes ahead of what is read.
        plane[y * wide + x] = @intCast((sum + count / 2) / count);
    };
    return wide;
}

/// The mean of each square of `whole`, which is upright. What is clear has no color to give.
pub fn shrink(whole: *const Target, target: *const Target, reduction: Reduction) void {
    assert(whole.orientation == .upright);
    assert(target.width == reduction.of(whole.width));
    assert(target.height == reduction.of(whole.height));
    const side = reduction.side();
    const pixels = std.mem.bytesAsSlice([4]u8, whole.pixels);
    for (0..target.height) |y| for (0..target.width) |x| {
        const right = @min((x + 1) * side, whole.width);
        const bottom = @min((y + 1) * side, whole.height);
        var sums: [3]u32 = @splat(0);
        var alphas: u32 = 0;
        for (y * side..bottom) |row| {
            const line = pixels[row * whole.width ..];
            for (line[x * side .. right]) |pixel| {
                for (&sums, pixel[0..3]) |*sum, channel| sum.* += @as(u32, channel) * pixel[3];
                alphas += pixel[3];
            }
        }
        const count: u32 = @intCast((right - x * side) * (bottom - y * side));
        var mean: [4]u8 = @splat(0);
        if (alphas > 0) for (mean[0..3], sums) |*channel, sum| {
            channel.* = @intCast((sum + alphas / 2) / alphas);
        };
        mean[3] = @intCast((alphas + count / 2) / count);
        target.put(@intCast(x), @intCast(y), &mean);
    };
}

test "photo target: what is clear does not stain the pixel that it is a part of" {
    var whole = [_]u8{ 200, 100, 0, 255, 9, 9, 9, 0, 100, 0, 50, 255 };
    var less: [8]u8 = undefined;
    const from: Target = .{ .pixels = &whole, .width = 3, .height = 1 };
    shrink(&from, &.{ .pixels = &less, .width = 2, .height = 1 }, .half);
    try std.testing.expectEqualSlices(u8, &.{ 200, 100, 0, 128, 100, 0, 50, 255 }, &less);
}

test "photo target: a plane shrinks to the mean of its squares, with a piece at the end" {
    var plane = [_]u8{ 10, 20, 30, 0, 30, 40, 50, 0, 7, 9, 200, 0 };
    try std.testing.expectEqual(2, shrink_plane(&plane, 4, 3, 3, .half));
    try std.testing.expectEqualSlices(u8, &.{ 25, 40, 8, 200 }, plane[0..4]);
}

test "photo target: a turned photo is written by columns" {
    var pixels: [6 * 4]u8 = undefined;
    const target: Target = .{ .pixels = &pixels, .width = 3, .height = 2, .orientation = .right };
    for (0..2) |y| {
        var piece: [3 * 4]u8 = undefined;
        for (0..3) |x| piece[x * 4 ..][0..4].* = @splat(@intCast(10 * y + x));
        target.put(0, @intCast(y), &piece);
    }
    var seen: [6]u8 = undefined;
    for (&seen, 0..) |*value, index| value.* = pixels[index * 4];
    // Its first row is the right side.
    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 11, 1, 12, 2 }, &seen);
}
