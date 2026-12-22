//! From how much of each wave a block of a JPEG has to its pixels.

const std = @import("std");

const Row = @Vector(8, f32);

/// Half of the cosine of each wave in the middle of each pixel, for blocks of one side or another.
/// A smaller block only takes the waves that it can show.
fn waves(comptime side: u32) [side][side]f32 {
    comptime {
        var table: [side][side]f32 = undefined;
        for (0..side) |wave| for (0..side) |pixel| {
            const angle = std.math.pi * @as(f64, (2 * pixel + 1) * wave) / (2 * side);
            const size = if (wave == 0) @sqrt(0.5) else 1.0;
            table[wave][pixel] = @floatCast(size * @cos(angle) / 2);
        };
        return table;
    }
}

const waves_whole = waves(8);

/// `side` pixels of each of `side` rows, 8 or less.
pub fn inverse(
    block: *const [64]i16,
    quantization: *const [64]u16,
    target: []u8,
    stride: usize,
    side: u32,
) void {
    if (is_flat(block)) return fill(block, quantization, target, stride, side);
    switch (side) {
        8 => inverse_whole(block, quantization, target, stride),
        4 => inverse_small(4, block, quantization, target, stride),
        2 => inverse_small(2, block, quantization, target, stride),
        1 => fill(block, quantization, target, stride, side),
        else => unreachable,
    }
}

/// Only its average.
fn is_flat(block: *const [64]i16) bool {
    const all: @Vector(64, i16) = block.*;
    const rest = @reduce(.Or, all) == 0;
    if (rest) return true;
    var others = block.*;
    others[0] = 0;
    return @reduce(.Or, @as(@Vector(64, i16), others)) == 0;
}

fn fill(
    block: *const [64]i16,
    quantization: *const [64]u16,
    target: []u8,
    stride: usize,
    side: u32,
) void {
    const average = @as(f32, @floatFromInt(@as(i32, block[0]) * quantization[0])) / 8;
    const pixel = to_pixel(average);
    for (0..side) |y| @memset(target[y * stride ..][0..side], pixel);
}

fn to_pixel(value: f32) u8 {
    return @intFromFloat(std.math.clamp(value + 128.5, 0, 255));
}

/// All the rows at once, and then all the columns. The waves with an even number are the same on
/// both halves of a block, and the others only change their sign, so half of the work is enough.
fn inverse_whole(
    block: *const [64]i16,
    quantization: *const [64]u16,
    target: []u8,
    stride: usize,
) void {
    var rows: [8]Row = @splat(@splat(0));
    // Most blocks have only a few slow waves.
    var used: u32 = 0;
    for (&rows, 0..) |*row, y| {
        const few: @Vector(8, i16) = block[y * 8 ..][0..8].*;
        if (@reduce(.Or, few) == 0) continue;
        used = @intCast(y + 1);
        const values: @Vector(8, i32) = few;
        const steps: @Vector(8, i32) = @as(@Vector(8, u16), quantization[y * 8 ..][0..8].*);
        row.* = @floatFromInt(values *% steps);
    }
    // Down first, where each row of the block is a wave. Then the same with the sides changed.
    rows = turned(if (used <= 4) add_waves(4, rows) else add_waves(8, rows));
    rows = turned(add_waves(8, rows));
    // Cut to a whole number after adding a half, which is much faster than rounding it.
    const middle: Row = @splat(128.5);
    const low: Row = @splat(0);
    const high: Row = @splat(255);
    for (rows, 0..) |row, y| {
        const whole: @Vector(8, i32) = @intFromFloat(@min(high, @max(low, row + middle)));
        const pixels: @Vector(8, u8) = @intCast(whole);
        target[y * stride ..][0..8].* = pixels;
    }
}

/// `count` is how many of the waves there may be.
fn add_waves(comptime count: u32, rows: [8]Row) [8]Row {
    var result: [8]Row = undefined;
    inline for (0..4) |pixel| {
        var even: Row = rows[0] * @as(Row, @splat(waves_whole[0][pixel]));
        var odd: Row = rows[1] * @as(Row, @splat(waves_whole[1][pixel]));
        inline for (.{ 2, 4, 6 }) |wave| if (wave < count) {
            even += rows[wave] * @as(Row, @splat(waves_whole[wave][pixel]));
            odd += rows[wave + 1] * @as(Row, @splat(waves_whole[wave + 1][pixel]));
        };
        result[pixel] = even + odd;
        result[7 - pixel] = even - odd;
    }
    return result;
}

/// Rows become columns. Mixing each row with the one that is four further, three times, puts every
/// number in its place.
fn turned(rows: [8]Row) [8]Row {
    const low = @Vector(8, i32){ 0, -1, 1, -2, 2, -3, 3, -4 };
    const high = @Vector(8, i32){ 4, -5, 5, -6, 6, -7, 7, -8 };
    var result = rows;
    inline for (0..3) |_| {
        const before = result;
        inline for (0..4) |index| {
            result[2 * index] = @shuffle(f32, before[index], before[index + 4], low);
            result[2 * index + 1] = @shuffle(f32, before[index], before[index + 4], high);
        }
    }
    return result;
}

fn inverse_small(
    comptime side: u32,
    block: *const [64]i16,
    quantization: *const [64]u16,
    target: []u8,
    stride: usize,
) void {
    const table = comptime waves(side);
    var middle: [side][side]f32 = @splat(@splat(0));
    for (0..side) |down| for (0..side) |across| {
        const at = down * 8 + across;
        const value: f32 = @floatFromInt(@as(i32, block[at]) * quantization[at]);
        for (0..side) |x| middle[down][x] += value * table[across][x];
    };
    for (0..side) |y| for (0..side) |x| {
        var sum: f32 = 0;
        for (0..side) |down| sum += middle[down][x] * table[down][y];
        target[y * stride + x] = to_pixel(sum);
    };
}

test "jpeg transform: one wave alone is a cosine, at any size" {
    var block: [64]i16 = @splat(0);
    block[0] = 80;
    block[1] = 200;
    const steps: [64]u16 = @splat(2);
    inline for (.{ 8, 4, 2 }) |side| {
        var pixels: [64]u8 = undefined;
        inverse(&block, &steps, &pixels, side, side);
        for (0..side) |y| for (0..side) |x| {
            const angle = std.math.pi * @as(f64, @floatFromInt(2 * x + 1)) / (2 * side);
            const expected = 128 + 160.0 / 8.0 + 400.0 / 8.0 * @sqrt(2.0) * @cos(angle);
            const actual: f64 = @floatFromInt(pixels[y * side + x]);
            try std.testing.expect(@abs(actual - expected) <= 0.51);
        };
    }
}
