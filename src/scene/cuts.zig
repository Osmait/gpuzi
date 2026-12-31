//! A line for the graphics card to work out. Each piece of it is cut where a strip ends, and moved
//! to where that strip is in the sheet. The card marks the samples that are inside of each cut, the
//! same ones as `pieces.zig`, and counts them (ADR 0161). So here nothing is painted: only where
//! the strips go is worked out, which is a third of the work.
//!
//! It takes the memory of a `Raster`, which draws the lines that do not come here.

const std = @import("std");
const stdx = @import("stdx");
const strips = @import("strips.zig");
const pieces_zig = @import("pieces.zig");
const Point = @import("svg_path.zig").Point;
const Marks = pieces_zig.Marks;
const Raster = strips.Raster;
const Strip = strips.Strip;
const rows = strips.rows;
const cell = pieces_zig.cell;
const sheet_width = strips.sheet_width;
const assert = stdx.assert;

/// How tall a sheet may be, in texels.
pub const height_most = 512;
const bands_most = height_most / rows;
const cells_per_band = sheet_width / cell;
const none = std.math.maxInt(u32);

/// A part of a line, in texels of its sheet, as the graphics card reads it.
pub const Cut = extern struct {
    /// In order around it. They may be out of the bounds.
    corners: [4][2]f32,
    /// Left, top, right and bottom. Nothing is painted out of them.
    bounds: [4]u16,

    comptime {
        assert(@sizeOf(Cut) == 40);
    }
};

/// Where the cuts of a frame go. Several threads may take from it.
pub const Room = struct {
    cuts: []Cut,
    /// How many were asked for, also when there was no room for them.
    asked: std.atomic.Value(u32) = .init(0),

    fn take(room: *Room, count: u32) ?struct { u32, []Cut } {
        const start = room.asked.fetchAdd(count, .monotonic);
        if (start > room.cuts.len or count > room.cuts.len - start) return null;
        return .{ start, room.cuts[start..][0..count] };
    }
};

pub const Sheet = struct {
    strips: []const Strip,
    /// Of what is used in it.
    width: u32,
    height: u32,
    /// The first of its cuts in the room.
    start: u32,
    count: u32,
};

pub const Failure = error{
    /// There was no room for the cuts in this frame.
    RoomFull,
    /// It has more pieces than the raster keeps, or more strips than a sheet has.
    NoRoom,
};

/// Its strips last until the next thing that the raster draws.
pub fn cut(
    raster: *Raster,
    width: u32,
    height: u32,
    outline: *const strips.Outline,
    room: *Room,
) Failure!Sheet {
    assert(outline.line != null);
    const most = raster.sides_max();
    assert(width <= most[0] and height <= most[1]);
    raster.width = width;
    raster.height = height;
    raster.strips_count = 0;
    raster.clean_for(width);
    const heads = raster.heads[0..strips.strips_in(height)];
    @memset(heads, none);
    var cutter: Cutter = .{
        .raster = raster,
        .width = width,
        .height = height,
        .right = @floatFromInt(width),
        .bottom = @floatFromInt(height),
        .kept = Cutter.kept_in(raster),
        .places = Cutter.places_in(raster),
    };
    outline.follow(&cutter);
    if (cutter.lacks_room) return error.NoRoom;
    // A strip that is wider than the sheet is cut again.
    const more = if (width > sheet_width) cutter.cuts_count / 4 + 16 else 0;
    const start, const cuts = room.take(cutter.cuts_count + more) orelse return error.RoomFull;
    cutter.cuts = cuts;
    cutter.cuts_count = 0;
    const cells = strips.cells_in(width);
    defer @memset(std.mem.sliceAsBytes(cutter.places[0..cells]), 0);
    cutter.finish() catch |failure| {
        @memset(raster.touched[0..cells], false);
        return failure;
    };
    const is_one = cutter.at < cells_per_band;
    const bands = std.math.divCeil(u32, cutter.at, cells_per_band) catch unreachable;
    return .{
        .strips = raster.strips[0..raster.strips_count],
        .width = if (is_one) cutter.at * cell else sheet_width,
        .height = bands * rows,
        .start = start,
        .count = cutter.cuts_count,
    };
}

const Cutter = struct {
    raster: *Raster,
    /// For who follows the outline.
    width: u32,
    height: u32,
    right: f32,
    bottom: f32,
    kept: []Kept,
    kept_count: u32 = 0,
    /// Where each cell of the strip of now goes: which cell of the sheet, one band after another.
    places: []u32,
    /// The next cell of the sheet.
    at: u32 = 0,
    cuts: []Cut = &.{},
    cuts_count: u32 = 0,
    lacks_room: bool = false,

    const Kept = struct {
        /// Across and down, one corner after another.
        corners: [8]f32,
        top: f32,
        bottom: f32,
        left: f32,
        right: f32,
        /// Its cells in the strip of now.
        near: u16,
        far: u16,
        next: u32,

        comptime {
            // They are where the pieces of a raster are.
            assert(@sizeOf(Kept) <= @sizeOf(pieces_zig.Piece));
            assert(@alignOf(Kept) <= @alignOf(pieces_zig.Piece));
        }
    };

    fn kept_in(raster: *Raster) []Kept {
        const all: [*]Kept = @ptrCast(raster.pieces.ptr);
        return all[0..raster.pieces.len];
    }

    fn places_in(raster: *Raster) []u32 {
        const all: [*]u32 = @ptrCast(raster.marks.ptr);
        return all[0..raster.marks.len];
    }

    pub fn piece(cutter: *Cutter, corners: *const [4]Point) void {
        const a, const b, const c, const d = corners.*;
        const area = (c.x - a.x) * (d.y - b.y) - (c.y - a.y) * (d.x - b.x);
        // As in `Piece.set`: what is not a number is left out too.
        if (!(area < 0 or area > 0) or !std.math.isFinite(area)) return;
        const top = @min(a.y, b.y, c.y, d.y);
        const bottom = @max(a.y, b.y, c.y, d.y);
        const left = @min(a.x, b.x, c.x, d.x);
        const right = @max(a.x, b.x, c.x, d.x);
        if (!(bottom > 0 and top < cutter.bottom and right > 0 and left < cutter.right)) return;
        if (cutter.kept_count == cutter.kept.len) {
            cutter.lacks_room = true;
            return;
        }
        const first = @as(u32, @intFromFloat(@max(top, 0))) / rows;
        const end = strips.strips_in(@intFromFloat(@ceil(@min(bottom, cutter.bottom))));
        const heads = cutter.raster.heads;
        cutter.kept[cutter.kept_count] = .{
            .corners = .{ a.x, a.y, b.x, b.y, c.x, c.y, d.x, d.y },
            .top = top,
            .bottom = bottom,
            .left = left,
            .right = right,
            .near = 0,
            .far = 0,
            .next = heads[first],
        };
        heads[first] = cutter.kept_count;
        cutter.kept_count += 1;
        cutter.cuts_count += end - first;
    }

    fn finish(cutter: *Cutter) error{NoRoom}!void {
        // Those that started above and go on.
        var active: u32 = none;
        for (0..strips.strips_in(cutter.height)) |strip| {
            var link = &cutter.raster.heads[strip];
            while (link.* != none) link = &cutter.kept[link.*].next;
            link.* = active;
            active = cutter.raster.heads[strip];
            if (active == none) continue;
            try cutter.place_cells(@intCast(strip), active);
            const bottom: f32 = @floatFromInt((strip + 1) * rows);
            link = &active;
            while (link.* != none) {
                const kept = &cutter.kept[link.*];
                try cutter.add_cuts(kept, @intCast(strip));
                if (kept.bottom > bottom) link = &kept.next else link.* = kept.next;
            }
        }
    }

    /// Gives a place in the sheet to each cell that something of the strip may touch.
    fn place_cells(cutter: *Cutter, strip: u32, active: u32) error{NoRoom}!void {
        const last_cell: f32 = @floatFromInt(strips.cells_in(cutter.width) - 1);
        const touched = cutter.raster.touched;
        var first: u32 = none;
        var last: u32 = 0;
        var index = active;
        while (index != none) {
            const kept = &cutter.kept[index];
            index = kept.next;
            var left = kept.left;
            var right = kept.right;
            // A long one is not in all of its cells in each strip.
            if (right - left > 2 * cell) left, right = sides_in(kept, @floatFromInt(strip * rows));
            const near: u32 = @intFromFloat(@min(@max(left, 0) / cell, last_cell));
            const far: u32 = @intFromFloat(@min(@max(right, 0) / cell, last_cell));
            kept.near = @intCast(near);
            kept.far = @intCast(far);
            for (touched[near .. far + 1]) |*is_touched| is_touched.* = true;
            first = @min(first, near);
            last = @max(last, far);
        }
        index = first;
        while (index <= last) {
            if (!touched[index]) {
                index += 1;
                continue;
            }
            const from = index;
            while (index <= last and touched[index]) index += 1;
            @memset(touched[from..index], false);
            try cutter.add_strips(strip, from, index);
        }
    }

    /// One strip, or several when it is wider than the sheet.
    fn add_strips(cutter: *Cutter, strip: u32, from: u32, end: u32) error{NoRoom}!void {
        var near = from;
        while (near < end) {
            const left = cells_per_band - cutter.at % cells_per_band;
            // What fits in the next band is not cut in this one.
            if (left < end - near and left < cells_per_band) cutter.at += left;
            const count: u32 = @min(end - near, cells_per_band);
            if (cutter.at + count > bands_most * cells_per_band) return error.NoRoom;
            for (cutter.places[near..][0..count], cutter.at..) |*place, at| place.* = @intCast(at);
            const x = near * cell;
            try cutter.raster.add(x, strip * rows, @min(count * cell, cutter.width - x), .{
                @intCast(cutter.at % cells_per_band * cell),
                @intCast(cutter.at / cells_per_band * rows),
            }, false);
            cutter.at += count;
            near += count;
        }
    }

    fn add_cuts(cutter: *Cutter, kept: *const Kept, strip: u32) error{NoRoom}!void {
        var near: u32 = kept.near;
        while (true) {
            const place = cutter.places[near];
            const left = place % cells_per_band;
            // Only a strip that is wider than the sheet goes on in another band.
            const far: u32 = @min(kept.far, near + cells_per_band - 1 - left);
            assert(cutter.places[far] == place + (far - near));
            if (cutter.cuts_count == cutter.cuts.len) return error.NoRoom;
            const top = place / cells_per_band * rows;
            const across: f32 = @floatFromInt(@as(i32, @intCast(left)) - @as(i32, @intCast(near)));
            const down: f32 = @floatFromInt(@as(i32, @intCast(top)) -
                @as(i32, @intCast(strip * rows)));
            const Corners = @Vector(8, f32);
            const by: Corners = .{
                across * cell, down, across * cell, down, across * cell, down, across * cell, down,
            };
            const corners: [8]f32 = @as(Corners, kept.corners) + by;
            cutter.cuts[cutter.cuts_count] = .{
                .corners = @bitCast(corners),
                .bounds = .{
                    @intCast(left * cell),
                    @intCast(top),
                    @intCast((left + far - near + 1) * cell),
                    @intCast(top + rows),
                },
            };
            cutter.cuts_count += 1;
            if (far == kept.far) return;
            near = far + 1;
        }
    }

    /// Between which sides it is in the strip that starts at `top`.
    fn sides_in(kept: *const Kept, top: f32) [2]f32 {
        const bottom = top + rows;
        var left = kept.right;
        var right = kept.left;
        const corners: [4][2]f32 = @bitCast(kept.corners);
        for (corners, 0..) |one, index| {
            const other = corners[(index + 1) % 4];
            const from: Point = .{ .x = one[0], .y = one[1] };
            const to: Point = .{ .x = other[0], .y = other[1] };
            const upper, const lower = if (from.y < to.y) .{ from, to } else .{ to, from };
            if (lower.y < top or upper.y > bottom) continue;
            for ([_]f32{ top, bottom }, [_]Point{ upper, lower }) |edge, end| {
                const is_inside = end.y >= top and end.y <= bottom;
                const x = if (is_inside) end.x else at: {
                    const part = (edge - upper.y) / (lower.y - upper.y);
                    break :at upper.x + part * (lower.x - upper.x);
                };
                left = @min(left, x);
                right = @max(right, x);
            }
        }
        // None of it, by the last bit of a number.
        if (left > right) return .{ kept.left, kept.right };
        return .{ @max(left, kept.left), @min(right, kept.right) };
    }
};

/// What the graphics card does, for who has none and to compare with it. `sheet` has
/// `sheet_width` bytes in each row.
pub fn fill(cuts: []const Cut, sheet: []u8) void {
    var cells: [cells_per_band][rows]Marks = undefined;
    var touched: [cells_per_band]bool = undefined;
    // Only what is in the same band can be over each other.
    for (0..sheet.len / (sheet_width * rows)) |band| {
        var marked: [cells_per_band][rows]Marks = @splat(pieces_zig.no_marks);
        for (cuts) |*one| {
            if (one.bounds[1] != band * rows) continue;
            var piece: pieces_zig.Piece = undefined;
            var corners: [4]Point = undefined;
            for (&corners, one.corners) |*corner, from| corner.* = .{ .x = from[0], .y = from[1] };
            if (!piece.set(&corners)) continue;
            cells = @splat(pieces_zig.no_marks);
            piece.mark(@intCast(band), &cells, &touched);
            const near = one.bounds[0] / cell;
            const far = one.bounds[2] / cell;
            for (marked[near..far], cells[near..far]) |*all, own| {
                for (all, own) |*row, added| row.* |= added;
            }
        }
        for (marked, 0..) |all, column| for (all, 0..) |marks, row| {
            const start = (band * rows + row) * sheet_width + column * cell;
            sheet[start..][0..cell].* = pieces_zig.shares(marks);
        };
    }
}

/// How much is painted of each pixel, with the strips put where they go.
fn put_together(all: []const Strip, sheet: []const u8, canvas: []u8, width: u32) !void {
    @memset(canvas, 0);
    for (all) |strip| for (0..strip.height) |row| for (0..strip.width) |column| {
        const source = strip.sheet[0] + if (strip.is_even) 0 else column;
        const place = &canvas[(strip.y + row) * width + strip.x + column];
        // Painted twice, what is half covered would be darker.
        if (place.* != 0) return error.StripsOverlap;
        place.* = sheet[(strip.sheet[1] + row) * sheet_width + source];
    };
}

test "cuts: a line comes out as the processor draws it" {
    const allocator = std.testing.allocator;
    const side = 1_100;
    const limits: strips.Limits = .{ .width_max = side, .height_max = side };
    var raster: Raster = try .init(allocator, limits);
    defer raster.deinit(allocator);
    const room_for = try allocator.alloc(Cut, 40_000);
    defer allocator.free(room_for);
    const sheet = try allocator.alloc(u8, sheet_width * height_most);
    defer allocator.free(sheet);
    const canvases = try allocator.alloc(u8, 2 * side * side);
    defer allocator.free(canvases);
    var prng: stdx.Prng = .init(161);
    var painted: u32 = 0;
    var wrong: u32 = 0;
    var wide: u32 = 0;
    for (0..160) |round| {
        const width = prng.between(1, if (prng.chance(20)) side else 200);
        const height = prng.between(1, if (prng.chance(20)) side else 120);
        const count = prng.between(2, 60);
        var words: [3 * 60]u32 = undefined;
        for (0..count) |index| {
            words[3 * index] = @intFromBool(index > 0);
            for (words[3 * index + 1 ..][0..2], [2]u32{ width, height }) |*word, long| {
                // Also out of every side.
                const place = @as(f32, @floatFromInt(prng.between(0, 8 * (long + 40)))) / 8;
                word.* = @bitCast(place - 20);
            }
        }
        const outline: strips.Outline = .{
            .words = words[0 .. 3 * count],
            .line = .{
                .width = @as(f32, @floatFromInt(prng.between(2, 24))) / 4,
                .cap = @fromBackingInt(prng.below(3)),
                .join = @fromBackingInt(prng.below(3)),
            },
            .before = .{},
            .matrix = .{},
        };
        errdefer std.debug.print("round {d}: {d} x {d}\n", .{ round, width, height });
        const size = width * height;
        const drawn = canvases[0..size];
        const usual = raster.draw(width, height, .nonzero, &outline) catch continue;
        try put_together(usual.strips, usual.pixels, drawn, width);
        var room: Room = .{ .cuts = room_for };
        const own = cut(&raster, width, height, &outline, &room) catch |failure| {
            // Many long ones are more than what a sheet holds.
            if (failure == error.NoRoom and size > 200_000) continue;
            return failure;
        };
        const used = sheet[0 .. own.height * sheet_width];
        fill(room_for[own.start..][0..own.count], used);
        const other = canvases[size..][0..size];
        try put_together(own.strips, used, other, width);
        for (drawn, other) |one, two| {
            // Two samples: a corner that was moved is rounded in another way.
            wrong += @intFromBool(@max(one, two) - @min(one, two) > 4);
            painted += @intFromBool(one > 0);
        }
        wide += @intFromBool(width > sheet_width);
        // What it leaves is clean for the next one.
        for (raster.touched[0..strips.cells_in(width)]) |is| try std.testing.expect(!is);
        for (raster.sums[0..width]) |sums| {
            try std.testing.expect(std.mem.allEqual(f32, &sums, 0));
        }
    }
    try std.testing.expect(painted > 200_000 and wide > 5);
    try std.testing.expect(wrong * 10_000 < painted);
}

test "cuts: a line without room is refused, and the next one is right" {
    const allocator = std.testing.allocator;
    var raster: Raster = try .init(allocator, .{
        .width_max = 64,
        .height_max = 64,
        .edges_max = 8,
    });
    defer raster.deinit(allocator);
    const zigzag = [_][2]f32{ .{ 2, 2 }, .{ 60, 9 }, .{ 3, 20 }, .{ 50, 30 }, .{ 5, 44 } };
    var words: [3 * zigzag.len]u32 = undefined;
    for (zigzag, 0..) |point, index| {
        words[3 * index ..][0..3].* = .{
            @intFromBool(index > 0), @bitCast(point[0]), @bitCast(point[1]),
        };
    }
    var outline: strips.Outline = .{
        .words = &words,
        .line = .{ .width = 2 },
        .before = .{},
        .matrix = .{},
    };
    var cuts: [64]Cut = undefined;
    var room: Room = .{ .cuts = &cuts };
    // Four pieces are all that it keeps.
    try std.testing.expectError(error.NoRoom, cut(&raster, 64, 64, &outline, &room));
    try std.testing.expectEqual(0, room.asked.raw);
    outline.words = words[0..6];
    const one = try cut(&raster, 64, 64, &outline, &room);
    try std.testing.expect(one.count > 0 and one.strips.len > 0);
    // What did not fit is known, so that the next frame has room for it.
    var small: Room = .{ .cuts = cuts[0..1] };
    try std.testing.expectError(error.RoomFull, cut(&raster, 64, 64, &outline, &small));
    try std.testing.expectEqual(one.count, small.asked.raw);
}
