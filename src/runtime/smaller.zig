//! Copies of a large image at a quarter and a sixteenth of its size, made once when it is loaded.
//! A thumbnail starts from the smallest one that is still larger than it, so that it never goes
//! through all of a photo in the middle of a frame (ADR 0091).

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// How many times shorter each side of a copy is.
pub const sides = [_]u32{ 4, 16 };
/// One with a shorter side is gone through whole in no time.
pub const side_min = 256;
/// All the copies together take less than this part of the images that they are of.
pub const share = 14;

pub fn is_worth_it(width: u32, height: u32) bool {
    return @min(width, height) >= side_min;
}

fn shorter(length: u32, side: u32) u32 {
    return (length + side - 1) / side;
}

/// In bytes, of all of them.
pub fn size_of(width: u32, height: u32) u32 {
    if (!is_worth_it(width, height)) return 0;
    var size: u32 = 0;
    for (sides) |side| size += shorter(width, side) * shorter(height, side) * 4;
    assert(size <= width * height * 4 / share);
    return size;
}

pub const Copy = struct {
    pixels: []const u8,
    width: u32,
    height: u32,
    /// The last row and column may be of less than a whole pixel.
    reach: [2]f32,
};

/// The smallest copy that is not smaller than `wanted`. Null for the image itself.
pub fn choose(copies: []const u8, width: u32, height: u32, wanted: [2]u32) ?Copy {
    if (copies.len == 0) return null;
    var found: ?Copy = null;
    var offset: u32 = 0;
    for (sides) |side| {
        if (wanted[0] * side > width or wanted[1] * side > height) break;
        const columns = shorter(width, side);
        const rows = shorter(height, side);
        const size = columns * rows * 4;
        const times: f32 = @floatFromInt(side);
        found = .{
            .pixels = copies[offset..][0..size],
            .width = columns,
            .height = rows,
            .reach = .{
                @as(f32, @floatFromInt(width)) / times,
                @as(f32, @floatFromInt(height)) / times,
            },
        };
        offset += size;
    }
    return found;
}

/// `pixels` have their colors multiplied by their alpha, and `copies` is of `size_of`.
pub fn make(pixels: []const u8, width: u32, height: u32, copies: []u8) void {
    assert(pixels.len == width * height * 4);
    assert(copies.len == size_of(width, height));
    if (copies.len == 0) return;
    const columns = shorter(width, 4);
    const rows = shorter(height, 4);
    const first = copies[0 .. columns * rows * 4];
    quarter(pixels, width, height, first);
    // The last ones of the first copy count as much as the others here, which nobody sees at a
    // sixteenth.
    quarter(first, columns, rows, copies[first.len..]);
}

const Sum = @Vector(16, u16);

/// Each pixel is the average of the ones of a square of four by four, or of those that there are.
fn quarter(from: []const u8, width: u32, height: u32, to: []u8) void {
    const columns = shorter(width, 4);
    const stride = width * 4;
    assert(to.len == columns * shorter(height, 4) * 4);
    for (0..shorter(height, 4)) |row| {
        const first = from[row * 4 * stride ..];
        const target = to[row * columns * 4 ..][0 .. columns * 4];
        const is_whole_row = row * 4 + 4 <= height;
        const whole = if (is_whole_row) width / 4 else 0;
        for (0..whole) |column| {
            // A half of the sixteen, between the four that are added at the end.
            var sum: Sum = @splat(2);
            for (0..4) |down| {
                const four: @Vector(16, u8) = first[down * stride + column * 16 ..][0..16].*;
                sum += four;
            }
            const all: [4]@Vector(4, u16) = @bitCast(sum);
            const total = all[0] + all[1] + all[2] + all[3];
            const color: @Vector(4, u8) = @intCast(total >> @splat(4));
            target[column * 4 ..][0..4].* = color;
        }
        for (whole..columns) |column| {
            const high: usize = @min(4, height - row * 4);
            const wide: usize = @min(4, width - column * 4);
            for (target[column * 4 ..][0..4], 0..) |*byte, channel| {
                var sum: u32 = 0;
                for (0..high) |down| for (0..wide) |across| {
                    sum += first[down * stride + (column * 4 + across) * 4 + channel];
                };
                const count: u32 = @intCast(high * wide);
                byte.* = @intCast((sum + count / 2) / count);
            }
        }
    }
}

test "smaller: each pixel of a copy is the average of its square, also at the edges" {
    const allocator = std.testing.allocator;
    const width = 259;
    const height = 258;
    const pixels = try allocator.alloc(u8, width * height * 4);
    defer allocator.free(pixels);
    var prng: stdx.Prng = .init(26);
    for (pixels) |*byte| byte.* = @truncate(prng.next());
    const copies = try allocator.alloc(u8, size_of(width, height));
    defer allocator.free(copies);
    make(pixels, width, height, copies);
    try std.testing.expectEqual(null, choose(copies, width, height, .{ 65, 10 }));
    const copy = choose(copies, width, height, .{ 17, 17 }).?;
    try std.testing.expectEqual([2]u32{ 65, 65 }, .{ copy.width, copy.height });
    try std.testing.expectEqual([2]f32{ 64.75, 64.5 }, copy.reach);
    for ([_][2]u32{ .{ 0, 0 }, .{ 31, 7 }, .{ 64, 3 }, .{ 9, 64 }, .{ 64, 64 } }) |place| {
        var sum: u32 = 0;
        var count: u32 = 0;
        for (place[1] * 4..@min(place[1] * 4 + 4, height)) |y| {
            for (place[0] * 4..@min(place[0] * 4 + 4, width)) |x| {
                sum += pixels[(y * width + x) * 4 + 2];
                count += 1;
            }
        }
        const seen = copy.pixels[(place[1] * copy.width + place[0]) * 4 + 2];
        try std.testing.expectEqual((sum + count / 2) / count, seen);
    }
    const least = choose(copies, width, height, .{ 16, 16 }).?;
    try std.testing.expectEqual([2]u32{ 17, 17 }, .{ least.width, least.height });
}
