//! What a line covers of each pixel. A line is made of pieces, boxes and triangles, that lie over
//! each other at each corner, and what two of them cover is covered once. So each pixel has 128
//! samples, one bit for each, and a piece sets the bits that are inside of it.
//!
//! The other way, by how much is covered between edges, is the one of what is filled. For a line
//! with many points it has twice as many edges to go through, and it can not tell what is covered
//! twice from what is covered once. See ADR 0157.

const std = @import("std");
const stdx = @import("stdx");
const Point = @import("svg_path.zig").Point;
const assert = stdx.assert;

/// Of a strip, in pixels, as in `strips.zig`.
pub const rows = 4;
/// Pixels across that are marked at once.
pub const cell = 4;

/// Rows of samples in a pixel, and samples in each one of them.
const depth = 16;
const columns = 8;
const samples = depth * columns;

/// One number for each row of samples of a pixel.
const Many = @Vector(depth, f32);
const Ints = @Vector(depth, i32);

/// For each row of samples, the ones of a cell, from the left: a byte for each pixel.
pub const Marks = @Vector(depth, u32);
pub const no_marks: [rows]Marks = @splat(@splat(0));

/// How far down each row of samples is, in pixels.
const heights: Many = heights: {
    var some: [depth]f32 = undefined;
    for (&some, 0..) |*height, row| height.* = (@as(f32, @floatFromInt(row)) + 0.5) / depth;
    break :heights some;
};

/// Where the first sample of each row is, as a part of the way to the next one. All are different,
/// so that an edge that goes straight down does not pass over sixteen samples at once.
const shifts: Many = shifts: {
    var some: [depth]f32 = undefined;
    const Bits = std.math.IntFittingRange(0, depth - 1);
    for (&some, 0..) |*shift, row| {
        shift.* = (@as(f32, @floatFromInt(@bitReverse(@as(Bits, row)))) + 0.5) / depth;
    }
    break :shifts some;
};

/// An edge, from its upper end.
const Side = struct { x: f32, y: f32, slope: f32 };

/// Something with three or four corners, and none of them points inwards.
pub const Piece = struct {
    top: f32,
    bottom: f32,
    left: f32,
    right: f32,
    /// First the ones on its left, and at the end the ones on its right.
    sides: [4]Side,
    lefts: u8,
    rights: u8,
    next: u32,

    /// The corners go around it, whichever way. Two of them may be the same. False when there is
    /// nothing inside, and then it is not good for anything.
    pub fn set(piece: *Piece, corners: *const [4]Point) bool {
        const a, const b, const c, const d = corners.*;
        const area = (c.x - a.x) * (d.y - b.y) - (c.y - a.y) * (d.x - b.x);
        // Written so that what is not a number is left out too.
        if (!(area < 0 or area > 0) or !std.math.isFinite(area)) return false;
        piece.top = @min(a.y, b.y, c.y, d.y);
        piece.bottom = @max(a.y, b.y, c.y, d.y);
        piece.left = @min(a.x, b.x, c.x, d.x);
        piece.right = @max(a.x, b.x, c.x, d.x);
        var lefts: u32 = 0;
        var rights: u32 = 0;
        for (corners, [4]Point{ b, c, d, a }) |from, to| {
            const down = to.y - from.y;
            if (down == 0) continue;
            const upper = if (down > 0) from else to;
            const side: Side = .{ .x = upper.x, .y = upper.y, .slope = (to.x - from.x) / down };
            if ((down > 0) == (area > 0)) {
                rights += 1;
                piece.sides[4 - rights] = side;
            } else {
                piece.sides[lefts] = side;
                lefts += 1;
            }
        }
        piece.lefts = @intCast(lefts);
        piece.rights = @intCast(rights);
        return lefts > 0 and rights > 0;
    }

    /// Marks the samples of one strip that are inside of it. `cells` has all the ones of the strip,
    /// and `touched` says which of them have some mark.
    pub fn mark(piece: *const Piece, strip: u32, cells: [][rows]Marks, touched: []bool) void {
        assert(cells.len == touched.len);
        // With the count of sides known, all that changes stays in registers.
        switch (piece.lefts) {
            inline 1, 2, 3 => |lefts| switch (piece.rights) {
                inline 1, 2, 3 => |rights| if (lefts + rights <= 4) {
                    return piece.mark_with(lefts, rights, strip, cells, touched);
                },
                else => {},
            },
            else => {},
        }
        unreachable;
    }

    inline fn mark_with(
        piece: *const Piece,
        comptime lefts: u32,
        comptime rights: u32,
        strip: u32,
        all_cells: [][rows]Marks,
        all_touched: []bool,
    ) void {
        const wide: f32 = @floatFromInt(all_cells.len * cell);
        if (!(piece.right > 0 and piece.left < wide)) return;
        const near = @as(u32, @intFromFloat(@max(piece.left, 0))) / cell;
        const far = @as(u32, @intFromFloat(@min(piece.right, wide - 1))) / cell;
        const cells = all_cells[near .. far + 1];
        const touched = all_touched[near .. far + 1];

        const base: f32 = @floatFromInt(strip * rows);
        const top = piece.top - base;
        const bottom = piece.bottom - base;
        if (!(bottom > 0 and top < rows)) return;
        const first: u32 = @intFromFloat(@max(top, 0));
        const end: u32 = @intFromFloat(@ceil(@min(bottom, rows)));

        // Where each side is in the rows of samples of a pixel, counted in samples, and how much it
        // moves until the next pixel.
        const count = lefts + rights;
        const origin: f32 = @floatFromInt(near * cell);
        var at: [count]Many = undefined;
        var step: [count]f32 = undefined;
        inline for (0..count) |index| {
            const side = &piece.sides[if (index < lefts) index else 4 - count + index];
            const slope = side.slope * columns;
            const down = @as(f32, @floatFromInt(first)) + (base - side.y);
            const start = (side.x - origin) * columns + down * slope;
            at[index] = @as(Many, @splat(start)) + (heights * @as(Many, @splat(slope)) - shifts);
            step[index] = slope;
        }

        const zero: Many = @splat(0);
        const most: Many = @splat(@floatFromInt(cells.len * cell * columns));
        for (first..end) |row| {
            var low = zero;
            var high = most;
            inline for (0..count) |index| {
                if (index < lefts) {
                    low = larger(at[index], low);
                } else high = smaller(at[index], high);
                at[index] += @splat(step[index]);
            }
            // The first sample that is not before each one of them.
            const from: Ints = @intFromFloat(@ceil(smaller(low, most)));
            var until: Ints = @intFromFloat(@ceil(larger(high, zero)));
            const row_top: f32 = @floatFromInt(row);
            if (row_top < top or row_top + 1 > bottom) {
                const y = heights + @as(Many, @splat(row_top));
                const is_below = y >= @as(Many, @splat(top));
                const is_above = y < @as(Many, @splat(bottom));
                until = @select(i32, is_below & is_above, until, @as(Ints, @splat(0)));
            }
            mark_row(from, until, row, cells, touched);
        }
    }
};

inline fn mark_row(
    from: Ints,
    until: Ints,
    row: usize,
    cells: [][rows]Marks,
    touched: []bool,
) void {
    if (cells.len == 1) {
        cells[0][row] |= ahead_inside(from) & ~ahead_inside(until);
        touched[0] = true;
        return;
    }
    var near: u32 = 0;
    var end: u32 = @intCast(cells.len);
    // A long one that is almost flat is only in some of them in each row.
    if (cells.len > 2) {
        near = @as(u32, @intCast(@reduce(.Min, from))) / (cell * columns);
        const last: u32 = @intCast(@reduce(.Max, until));
        end = std.math.divCeil(u32, last, cell * columns) catch unreachable;
        if (near >= end) return;
    }
    var place: Ints = @splat(@intCast(near * cell * columns));
    for (cells[near..end], touched[near..end]) |*some, *is_touched| {
        some[row] |= ahead(from - place) & ~ahead(until - place);
        is_touched.* = true;
        place += @splat(cell * columns);
    }
}

/// The samples of a cell from this one on.
inline fn ahead(place: Ints) Marks {
    const zero: Ints = @splat(0);
    const by: Marks = @intCast(@select(i32, place > zero, place, zero));
    const is_inside = by < @as(Marks, @splat(cell * columns));
    const all: Marks = @splat(std.math.maxInt(u32));
    return @select(u32, is_inside, all << @truncate(by), @as(Marks, @splat(0)));
}

/// The same when it is not before the cell, nor after its end. All of them at once is more than
/// one shift can do.
inline fn ahead_inside(place: Ints) Marks {
    const by: Marks = @bitCast(place);
    const half: Marks = by >> @splat(1);
    const all: Marks = @splat(std.math.maxInt(u32));
    return (all << @truncate(half)) << @truncate(by - half);
}

/// How much of each pixel of a cell is marked, in one of its rows: from 0 to 255.
pub inline fn shares(marks: Marks) [cell]u8 {
    const ones: Marks = @splat(0x5555_5555);
    const twos: Marks = @splat(0x3333_3333);
    const fours: Marks = @splat(0x0f0f_0f0f);
    var counts = marks - ((marks >> @splat(1)) & ones);
    counts = (counts & twos) + ((counts >> @splat(2)) & twos);
    counts = (counts + (counts >> @splat(4))) & fours;
    // A pixel has 128 at most, so no sum goes over its byte.
    const word = std.mem.nativeToLittle(u32, @reduce(.Add, counts));
    const sums: @Vector(cell, u16) = @as([cell]u8, @bitCast(word));
    const most: @Vector(cell, u16) = @splat(255);
    const half: @Vector(cell, u16) = @splat(samples / 2);
    const divisor: @Vector(cell, u16) = @splat(samples);
    return @as(@Vector(cell, u8), @intCast((sums * most + half) / divisor));
}

/// `b` when `a` is not a number.
inline fn smaller(a: Many, b: Many) Many {
    return @select(f32, a < b, a, b);
}

/// `b` when `a` is not a number.
inline fn larger(a: Many, b: Many) Many {
    return @select(f32, a > b, a, b);
}

/// One sample after another, as the words above say it.
fn is_inside_of(corners: [4]Point, x: f32, y: f32) bool {
    var has_left = false;
    var has_right = false;
    for (corners, 0..) |from, index| {
        const to = corners[(index + 1) % 4];
        const side = (to.x - from.x) * (y - from.y) - (to.y - from.y) * (x - from.x);
        if (side < 0) has_left = true;
        if (side > 0) has_right = true;
    }
    return !(has_left and has_right);
}

test "pieces: the samples that are marked are the ones inside" {
    const width = 10;
    const shift_of: [depth]f32 = shifts;
    const height_of: [depth]f32 = heights;
    var random: std.Random.DefaultPrng = .init(157);
    const prng = random.random();
    var wrong: u32 = 0;
    var marked: u32 = 0;
    for (0..3_000) |_| {
        // A box that is turned, as the ones of a line, also out of every side.
        const angle = prng.float(f32) * std.math.tau;
        const long = prng.float(f32) * 30;
        const half = 0.2 + prng.float(f32) * 6;
        const x = prng.float(f32) * 60 - 10;
        const y = prng.float(f32) * 30 - 10;
        const way: Point = .{ .x = @cos(angle) * long, .y = @sin(angle) * long };
        const side: Point = .{ .x = -@sin(angle) * half, .y = @cos(angle) * half };
        const corners = [4]Point{
            .{ .x = x + side.x, .y = y + side.y },
            .{ .x = x + way.x + side.x, .y = y + way.y + side.y },
            .{ .x = x + way.x - side.x, .y = y + way.y - side.y },
            .{ .x = x - side.x, .y = y - side.y },
        };
        var piece: Piece = undefined;
        if (!piece.set(&corners)) continue;
        for (0..3) |strip| {
            var cells: [width][rows]Marks = @splat(no_marks);
            var touched: [width]bool = @splat(false);
            piece.mark(@intCast(strip), &cells, &touched);
            for (&cells, touched, 0..) |*some, is_touched, column| for (some, 0..) |all, row| {
                if (!is_touched) try std.testing.expect(@reduce(.Or, all) == 0);
                const marks: [depth]u32 = all;
                for (0..depth) |line| for (0..cell * columns) |index| {
                    const at_x = @as(f32, @floatFromInt(column * cell * columns + index)) +
                        shift_of[line];
                    const at_y = @as(f32, @floatFromInt(strip * rows + row)) + height_of[line];
                    const is_in = is_inside_of(corners, at_x / columns, at_y);
                    const is_marked = marks[line] >> @intCast(index) & 1 == 1;
                    marked += @intFromBool(is_marked);
                    wrong += @intFromBool(is_in != is_marked);
                };
            };
        }
    }
    // Some lie so near of an edge that both ways may round them to another side of it.
    try std.testing.expect(marked > 1_000_000);
    try std.testing.expect(wrong * 100_000 < marked);
}

test "pieces: a share is how many samples there are" {
    var random: std.Random.DefaultPrng = .init(1);
    const prng = random.random();
    for (0..200) |_| {
        var marks: [depth]u32 = undefined;
        for (&marks) |*some| some.* = prng.int(u32) & prng.int(u32);
        for (shares(marks), 0..) |share, pixel| {
            var count: u32 = 0;
            for (marks) |some| count += @popCount(@as(u8, @truncate(some >> @intCast(8 * pixel))));
            const expected = (count * 255 + samples / 2) / samples;
            try std.testing.expectEqual(expected, share);
        }
    }
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, shares(@splat(0xffff_ffff)));
    try std.testing.expectEqual([4]u8{ 255, 0, 255, 0 }, shares(@splat(0x00ff_00ff)));
}

test "pieces: numbers that lead nowhere mark nothing or stay inside" {
    const far = std.math.floatMax(f32);
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    const tiny = std.math.floatTrueMin(f32);
    const numbers = [_]f32{ 0, 1, -1, 3.5, 4, 1e9, -1e9, 1e18, far, -far, nan, inf, -inf, tiny };
    var random: std.Random.DefaultPrng = .init(3);
    const prng = random.random();
    var cells: [3][rows]Marks = @splat(no_marks);
    var touched: [3]bool = @splat(false);
    for (0..100_000) |_| {
        var corners: [4]Point = undefined;
        for (&corners) |*corner| corner.* = .{
            .x = numbers[prng.uintLessThan(usize, numbers.len)],
            .y = numbers[prng.uintLessThan(usize, numbers.len)],
        };
        var piece: Piece = undefined;
        if (!piece.set(&corners)) continue;
        for (0..3) |strip| piece.mark(@intCast(strip), &cells, &touched);
    }
}
