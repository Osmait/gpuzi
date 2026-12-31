//! How much of each pixel a shape covers, worked out only along its edges. It comes out as strips
//! of four rows: where an edge passes, a piece of a sheet with one byte for each pixel, and between
//! two edges, one column of the sheet that stands for all of the strip. A chart as large as a
//! window has some hundreds of strips and a few kilobytes.
//!
//! The sheet goes into the atlas of the letters, and each strip is painted as if it was one.

const std = @import("std");
const stdx = @import("stdx");
const drawing = @import("drawing.zig");
const edges_zig = @import("edges.zig");
const pieces_zig = @import("pieces.zig");
const Piece = pieces_zig.Piece;
const Matrix = @import("svg_path.zig").Matrix;
const Point = @import("svg_path.zig").Point;
const assert = stdx.assert;

pub const rows = pieces_zig.rows;

/// In how many parts a pixel is measured, along each side, as for icons. See `svg_draw.zig`.
const parts = 4;
const part_rows = rows * parts;
/// How far, in pixels, an edge may be from the curve that it stands for.
const tolerance = 0.1;

/// Edges are noticed in groups of this many pixels.
const cell = pieces_zig.cell;

/// A sheet has as many rows of strips as it needs, each one this wide.
pub const sheet_width = 512;
const band_size = sheet_width * rows;

const none = std.math.maxInt(u32);

pub const Rule = enum(u1) { nonzero, evenodd };

pub const Strip = struct {
    /// In pixels, from the corner of what is drawn.
    x: u16,
    y: u16,
    width: u16,
    height: u16,
    /// Where it is in the sheet.
    sheet: [2]u16,
    /// Every column is like the first one, which is the only one in the sheet.
    is_even: bool,
};

pub const Result = struct {
    strips: []const Strip,
    /// Row after row, with `sheet_width` bytes from one to the next.
    pixels: []const u8,
    /// Of what is used in the sheet.
    width: u32,
    height: u32,
};

pub const Limits = struct {
    /// What is drawn is cut here, in pixels.
    width_max: u32 = 4_096,
    height_max: u32 = 4_096,
    /// Edges that are kept at the same time. With more of them the shape is gone through again, for
    /// one part of its height after another.
    edges_max: u32 = 16_384,
    strips_max: u32 = 16_384,
    sheet_size: u32 = 256 * 1_024,
};

/// What each one takes.
pub const limit_rules = .{
    .width_max = side_rule,
    .height_max = side_rule,
    .edges_max = stdx.LimitRule{},
    .strips_max = stdx.LimitRule{},
    .sheet_size = stdx.LimitRule{ .least = band_size },
};
const side_rule: stdx.LimitRule = .{ .most = std.math.maxInt(u16) };

/// An outline, with how its numbers become pixels. `Raster.draw` takes it.
pub const Outline = struct {
    words: []const u32,
    /// Its line, or what is inside of it.
    line: ?edges_zig.Line,
    /// From the numbers of the outline to where its line has its width, and from there to pixels.
    before: Matrix,
    matrix: Matrix,
    /// So that the same shape somewhere else gives the same pixels.
    grid: ?edges_zig.Grid = null,

    /// Farther than any window, and near enough for an `f64` to tell a pixel from the next one.
    const reach_max: f64 = 1 << 40;

    /// The pixels that it may paint, before the corner of its grid is taken away: left, top, right
    /// and bottom. A curve stays between the points that pull it. Null when it has no points.
    pub fn reach(outline: *const Outline) ?[4]f64 {
        const grid = outline.grid.?;
        const far = std.math.inf(f64);
        var box: [4]f64 = .{ far, far, -far, -far };
        var points: Points = .{ .outline = outline };
        while (points.next()) |point| {
            const place = grid.pixel(point);
            for (place, 0..) |at, axis| {
                box[axis] = @min(box[axis], at);
                box[axis + 2] = @max(box[axis + 2], at);
            }
        }
        if (!(box[0] <= box[2])) return null;
        const around: f64 = if (outline.line) |line| around: {
            // As far as its longest tip, or as the corner of a square end.
            const longest = if (line.join == .miter) line.miter else 1;
            const half = @as(f64, line.width) / 2 * outline.matrix.stretch();
            break :around half * @max(longest, std.math.sqrt2) + 1;
        } else 0;
        return .{
            @floor(@max(box[0] - around, -reach_max)),
            @floor(@max(box[1] - around, -reach_max)),
            @ceil(@min(box[2] + around, reach_max)),
            @ceil(@min(box[3] + around, reach_max)),
        };
    }

    /// All that says where its points are, once they are on the grid.
    pub fn hash(outline: *const Outline, hashes: []std.hash.Wyhash) void {
        const grid = outline.grid.?;
        var cursor: edges_zig.Cursor = .{ .words = outline.words };
        while (cursor.verb()) |verb| {
            var numbers: [7]u32 = undefined;
            numbers[0] = @backingInt(verb);
            const count = verb.points();
            for (0..count) |index| {
                const point = grid.apply(outline.before.apply(cursor.point()));
                numbers[1 + 2 * index] = @bitCast(point.x);
                numbers[2 + 2 * index] = @bitCast(point.y);
            }
            for (hashes) |*one| one.update(std.mem.sliceAsBytes(numbers[0 .. 1 + 2 * count]));
        }
    }

    /// Each point, where lines have their width.
    const Points = struct {
        outline: *const Outline,
        cursor: ?edges_zig.Cursor = null,
        left: u32 = 0,

        fn next(points: *Points) ?Point {
            if (points.cursor == null) points.cursor = .{ .words = points.outline.words };
            const cursor = &points.cursor.?;
            while (points.left == 0) points.left = (cursor.verb() orelse return null).points();
            points.left -= 1;
            return points.outline.before.apply(cursor.point());
        }
    };

    pub fn trace(outline: *const Outline, raster: *Raster) void {
        if (outline.line != null) return outline.follow(raster);
        outline.edges_to(raster).fill(outline.words);
    }

    /// Gives the pieces of its line to `sink.piece`.
    pub fn follow(outline: *const Outline, sink: anytype) void {
        outline.edges_to(sink).follow(outline.words, outline.line.?);
    }

    fn edges_to(outline: *const Outline, sink: anytype) edges_zig.Edges(@TypeOf(sink.*)) {
        return .{
            .sink = sink,
            .matrix = outline.matrix,
            .before = outline.before,
            .tolerance = tolerance,
            // All of the picture and not only the strips of now, so that each time is the same.
            .seen = .{ .x = @floatFromInt(sink.width), .y = @floatFromInt(sink.height) },
            .grid = outline.grid,
        };
    }
};

const Edge = struct { from: Point, to: Point, next: u32 };

/// What is known of one part of a pixel across, for all the rows of a strip.
const Column = @Vector(part_rows, f32);
const Marks = pieces_zig.Marks;
const no_sums: [part_rows]f32 = @splat(0);

pub const Raster = struct {
    edges: []Edge,
    edges_count: u32 = 0,
    /// The edges that start in each strip.
    heads: []u32,
    /// How much each part covers, compared with the one on its left.
    sums: []align(@alignOf(Marks)) [part_rows]f32,
    /// What the pieces of a line leave marked in the strip that is drawn. It is in the memory of
    /// `sums`, because a line has no edges, and clean is the same in both: every bit is zero.
    marks: [][rows]Marks,
    touched: []bool,
    width_max: u32,
    /// How many cells of `marks` and `touched` are clean between one strip and the next.
    /// The ones after them were never used.
    cells_clean: u32 = 0,
    /// The pieces of a line, which has no edges. `heads` is for the ones or for the others.
    pieces: []Piece,
    pieces_count: u32 = 0,
    is_line: bool = false,
    strips: []Strip,
    strips_count: u32 = 0,
    sheet: []u8,
    /// Where the next column goes.
    column: u32 = 0,
    band: u32 = 0,
    /// Where there is a column that is covered from top to bottom.
    whole: ?[2]u16 = null,
    width: u32 = 0,
    height: u32 = 0,
    rule: Rule = .nonzero,
    /// The strips that are drawn now.
    first: u32 = 0,
    end: u32 = 0,
    /// Some edge of these strips did not fit.
    lacks_edges: bool = false,

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Raster {
        assert(limits.width_max > 0 and limits.width_max <= std.math.maxInt(u16));
        assert(limits.height_max > 0 and limits.height_max <= std.math.maxInt(u16));
        assert(limits.edges_max > 0 and limits.strips_max > 0);
        assert(limits.sheet_size >= band_size);
        const edges = try stdx.reserve(allocator, Edge, limits.edges_max);
        errdefer stdx.release(allocator, edges);
        const heads = try stdx.reserve(allocator, u32, strips_in(limits.height_max));
        errdefer stdx.release(allocator, heads);
        const touched = try stdx.reserve(allocator, bool, cells_in(limits.width_max));
        errdefer stdx.release(allocator, touched);
        const wide = cells_in(limits.width_max) * cell * parts;
        const sums = try stdx.reserve_aligned(allocator, [part_rows]f32, .of(Marks), wide);
        errdefer stdx.release(allocator, sums);
        // Each one stands for two edges at least.
        const pieces = try stdx.reserve(allocator, Piece, @max(1, limits.edges_max / 2));
        errdefer stdx.release(allocator, pieces);
        const strips = try stdx.reserve(allocator, Strip, limits.strips_max);
        errdefer stdx.release(allocator, strips);
        const size = limits.sheet_size / band_size * band_size;
        return .{
            .edges = edges,
            .heads = heads,
            .sums = sums,
            .marks = @as([][rows]Marks, @ptrCast(sums))[0..cells_in(limits.width_max)],
            .touched = touched,
            .width_max = limits.width_max,
            .pieces = pieces,
            .strips = strips,
            .sheet = try stdx.reserve(allocator, u8, size),
        };
    }

    pub fn deinit(raster: *Raster, allocator: std.mem.Allocator) void {
        stdx.release(allocator, raster.sheet);
        stdx.release(allocator, raster.strips);
        stdx.release(allocator, raster.pieces);
        stdx.release(allocator, raster.touched);
        stdx.release(allocator, raster.sums);
        stdx.release(allocator, raster.heads);
        stdx.release(allocator, raster.edges);
        raster.* = undefined;
    }

    /// How wide and how tall what is drawn may be, in pixels.
    pub fn sides_max(raster: *const Raster) [2]u32 {
        return .{ raster.width_max, @intCast(raster.heads.len * rows) };
    }

    /// `shape` has a `trace` that gives all of its edges to `raster.line`, and does the same each
    /// time. What comes out lasts until the next one.
    pub fn draw(
        raster: *Raster,
        width: u32,
        height: u32,
        rule: Rule,
        shape: anytype,
    ) error{NoRoom}!Result {
        const most = raster.sides_max();
        raster.width = @min(width, most[0]);
        raster.height = @min(height, most[1]);
        raster.rule = rule;
        raster.strips_count = 0;
        raster.column = 0;
        raster.band = 0;
        raster.whole = null;
        raster.clean_for(raster.width);
        const count = strips_in(raster.height);
        var step = count;
        raster.first = 0;
        while (raster.first < count) {
            raster.end = @min(raster.first + step, count);
            raster.edges_count = 0;
            raster.pieces_count = 0;
            raster.is_line = false;
            raster.lacks_edges = false;
            @memset(raster.heads[raster.first..raster.end], none);
            shape.trace(raster);
            if (raster.lacks_edges) {
                // One strip alone keeps no edges, so this ends.
                step = @divFloor(raster.end - raster.first, 2);
                assert(step > 0);
                continue;
            }
            raster.finish() catch |failure| {
                // Clean for the next one.
                raster.clean_again();
                return failure;
            };
            raster.first = raster.end;
        }
        const is_one = raster.band == 0;
        // What an older shape left there would travel with this one.
        if (!is_one) for (0..rows) |row| {
            const start = raster.band * band_size + row * sheet_width;
            @memset(raster.sheet[start + raster.column .. start + sheet_width], 0);
        };
        const used = if (raster.column > 0) raster.band + 1 else raster.band;
        return .{
            .strips = raster.strips[0..raster.strips_count],
            .pixels = raster.sheet[0 .. used * band_size],
            .width = if (is_one) raster.column else sheet_width,
            .height = used * rows,
        };
    }

    /// Before something so wide is drawn.
    pub fn clean_for(raster: *Raster, width: u32) void {
        raster.clean(@max(raster.cells_clean, cells_in(width)));
    }

    /// Only as much as something needs, so that the memory for wide windows is not used before.
    fn clean(raster: *Raster, cells: u32) void {
        const from = raster.cells_clean;
        assert(from <= cells);
        @memset(raster.sums[from * cell * parts .. cells * cell * parts], no_sums);
        @memset(raster.touched[from..cells], false);
        raster.cells_clean = cells;
    }

    /// After a shape that was given up half way.
    fn clean_again(raster: *Raster) void {
        const cells = raster.cells_clean;
        raster.cells_clean = 0;
        raster.clean(cells);
    }

    /// A part of a line, in pixels, with its corners in order around it. What is under several of
    /// them is covered once.
    pub fn piece(raster: *Raster, corners: *const [4]Point) void {
        assert(raster.edges_count == 0 and raster.rule == .nonzero);
        raster.is_line = true;
        const start: f32 = @floatFromInt(raster.first * rows);
        const last: f32 = @floatFromInt(raster.end * rows);
        var alone: Piece = undefined;
        const is_alone = raster.end - raster.first == 1;
        const is_full = raster.pieces_count == raster.pieces.len;
        const made = if (is_alone or is_full) &alone else &raster.pieces[raster.pieces_count];
        if (!made.set(corners)) return;
        if (!(made.bottom > start and made.top < last)) return;
        if (!(made.right > 0 and made.left < @as(f32, @floatFromInt(raster.width)))) return;
        if (is_alone) return raster.mark(made, raster.first);
        if (is_full) {
            raster.lacks_edges = true;
            return;
        }
        const strip = @as(u32, @intFromFloat(@max(start, made.top))) / rows;
        made.next = raster.heads[strip];
        raster.heads[strip] = raster.pieces_count;
        raster.pieces_count += 1;
    }

    fn mark(raster: *Raster, made: *const Piece, strip: u32) void {
        const cells = cells_in(raster.width);
        made.mark(strip, raster.marks[0..cells], raster.touched[0..cells]);
    }

    fn finish_line(raster: *Raster) error{NoRoom}!void {
        // Those that started above and go on.
        var active: u32 = none;
        for (raster.first..raster.end) |strip| {
            const bottom: f32 = @floatFromInt((strip + 1) * rows);
            var link = &active;
            while (link.* != none) {
                const made = &raster.pieces[link.*];
                raster.mark(made, @intCast(strip));
                if (made.bottom > bottom) link = &made.next else link.* = made.next;
            }
            var index = raster.heads[strip];
            while (index != none) {
                const made = &raster.pieces[index];
                const next = made.next;
                raster.mark(made, @intCast(strip));
                if (made.bottom > bottom) {
                    made.next = active;
                    active = index;
                }
                index = next;
            }
            try raster.write_marks(@intCast(strip));
        }
    }

    /// Writes what is marked in a strip, and leaves it clean.
    fn write_marks(raster: *Raster, strip: u32) error{NoRoom}!void {
        const y = strip * rows;
        const touched = raster.touched[0..cells_in(raster.width)];
        // Where a wide line covers everything since.
        var whole_from: ?u32 = null;
        var index: u32 = 0;
        while (index < touched.len) : (index += 1) {
            const is_touched = &touched[index];
            if (!is_touched.* and whole_from == null) {
                index = next_touched(touched, index);
                continue;
            }
            const x = index * cell;
            const bytes = if (is_touched.*) raster.take_shares(index) else no_shares;
            const all: u128 = @bitCast(bytes);
            is_touched.* = false;
            if (all == std.math.maxInt(u128)) {
                if (whole_from == null) whole_from = x;
                continue;
            }
            if (whole_from) |from| try raster.put_even(from, y, x - from, @splat(255));
            whole_from = null;
            if (all == 0) continue;
            if (raster.put_cell(x, y, &bytes)) continue;
            for (0..@min(cell, raster.width - x)) |column| {
                const one = [rows]u8{
                    bytes[0][column],
                    bytes[1][column],
                    bytes[2][column],
                    bytes[3][column],
                };
                try raster.put(@intCast(x + column), y, one);
            }
        }
        if (whole_from) |from| try raster.put_even(from, y, raster.width - from, @splat(255));
    }

    /// The one before the next that is touched, or a bit sooner.
    inline fn next_touched(touched: []const bool, index: u32) u32 {
        var at = index + 1;
        while (at + 8 <= touched.len) : (at += 8) {
            if (@as(u64, @bitCast(std.mem.sliceAsBytes(touched[at..])[0..8].*)) != 0) break;
        }
        return at - 1;
    }

    /// All of a cell at once, when it only makes the last strip longer. False when it does not.
    inline fn put_cell(raster: *Raster, x: u32, y: u32, bytes: *const Shares) bool {
        const column = raster.column;
        if (raster.strips_count == 0 or column == 0 or column + cell > sheet_width) return false;
        if (x + cell > raster.width) return false;
        const last = &raster.strips[raster.strips_count - 1];
        if (last.is_even or last.y != y or last.x + last.width != x) return false;
        if (last.sheet[0] + last.width != column) return false;
        for (bytes, 0..) |*row, index| {
            const start = raster.band * band_size + index * sheet_width + column;
            raster.sheet[start..][0..cell].* = row.*;
        }
        last.width += cell;
        raster.column = column + cell;
        return true;
    }

    const Shares = [rows][cell]u8;
    const no_shares: Shares = @splat(@splat(0));

    /// How much is marked in a cell, which is left clean.
    inline fn take_shares(raster: *Raster, index: usize) Shares {
        var bytes: Shares = undefined;
        for (&raster.marks[index], &bytes) |*marks, *into| {
            into.* = pieces_zig.shares(marks.*);
            marks.* = @splat(0);
        }
        return bytes;
    }

    /// An edge, in pixels. All of them together close whatever they go around.
    pub fn line(raster: *Raster, from: Point, to: Point) void {
        assert(!raster.is_line);
        if (from.y == to.y) return;
        const top = @min(from.y, to.y);
        const bottom = @max(from.y, to.y);
        const start: f32 = @floatFromInt(raster.first * rows);
        const last: f32 = @floatFromInt(raster.end * rows);
        // Written so that what is not a number is left out too.
        if (!(bottom > start and top < last)) return;
        if (!std.math.isFinite(from.x + to.x + from.y + to.y)) return;
        const edge: Edge = .{ .from = from, .to = to, .next = none };
        if (raster.end - raster.first == 1) return raster.trace(&edge, raster.first);
        if (raster.edges_count == raster.edges.len) {
            raster.lacks_edges = true;
            return;
        }
        const strip = @as(u32, @intFromFloat(@max(start, top))) / rows;
        const index = raster.edges_count;
        raster.edges[index] = edge;
        raster.edges[index].next = raster.heads[strip];
        raster.heads[strip] = index;
        raster.edges_count += 1;
    }

    fn finish(raster: *Raster) error{NoRoom}!void {
        if (raster.is_line) return raster.finish_line();
        // Those that started above and go on.
        var active: u32 = none;
        for (raster.first..raster.end) |strip| {
            var index = raster.heads[strip];
            while (index != none) {
                const next = raster.edges[index].next;
                raster.edges[index].next = active;
                active = index;
                index = next;
            }
            const bottom: f32 = @floatFromInt((strip + 1) * rows);
            var link = &active;
            while (link.* != none) {
                const edge = &raster.edges[link.*];
                raster.trace(edge, @intCast(strip));
                const goes_on = @max(edge.from.y, edge.to.y) > bottom;
                if (goes_on) link = &edge.next else link.* = edge.next;
            }
            try raster.write(@intCast(strip));
        }
    }

    /// What an edge covers in one strip.
    fn trace(raster: *Raster, edge: *const Edge, strip: u32) void {
        const is_down = edge.from.y < edge.to.y;
        const upper, const lower = if (is_down)
            .{ edge.from, edge.to }
        else
            .{ edge.to, edge.from };
        const sign: f32 = if (is_down) 1 else -1;
        const base: f32 = @floatFromInt(strip * rows);
        const a: Point = .{ .x = upper.x * parts, .y = (upper.y - base) * parts };
        const b: Point = .{ .x = lower.x * parts, .y = (lower.y - base) * parts };
        const top = @max(a.y, 0);
        const bottom = @min(b.y, part_rows);
        if (top >= bottom) return;
        const way: Way = .{
            .a = a,
            .top = top,
            .bottom = bottom,
            .slope = (b.x - a.x) / (b.y - a.y),
            .least = @min(a.x, b.x),
            .most = @max(a.x, b.x),
            .sign = sign,
        };
        const wide: f32 = @floatFromInt(raster.width * parts);
        // Most of them: the sides of a line that goes up and down, and of letters.
        const is_steep = @abs(way.slope) <= 1 and way.least >= 0 and way.most < wide - 2;
        if (is_steep) raster.trace_steep(&way) else raster.trace_rows(&way);
    }

    /// An edge in one strip, in parts of a pixel.
    const Way = struct {
        a: Point,
        top: f32,
        bottom: f32,
        slope: f32,
        least: f32,
        most: f32,
        sign: f32,

        inline fn across(way: *const Way, y: Column) Column {
            const x = @as(Column, @splat(way.a.x)) +
                (y - @as(Column, @splat(way.a.y))) * @as(Column, @splat(way.slope));
            return @max(@as(Column, @splat(way.least)), @min(x, @as(Column, @splat(way.most))));
        }
    };

    fn trace_rows(raster: *Raster, way: *const Way) void {
        var y = way.top;
        var x = std.math.clamp(way.a.x + (y - way.a.y) * way.slope, way.least, way.most);
        for (@as(u32, @intFromFloat(way.top))..part_rows) |row| {
            if (y >= way.bottom) break;
            const next = @min(way.bottom, @as(f32, @floatFromInt(row + 1)));
            const along = way.a.x + (next - way.a.y) * way.slope;
            const to = std.math.clamp(along, way.least, way.most);
            raster.in_row(row, @min(x, to), @max(x, to), (next - y) * way.sign);
            y = next;
            x = to;
        }
    }

    /// The same as `trace_rows`, bit by bit, with all the rows at once. In each one the edge is in
    /// one part or in two, because it goes down at least as much as it goes across.
    fn trace_steep(raster: *Raster, way: *const Way) void {
        const one: Column = @splat(1);
        const numbers: Column = comptime numbers: {
            var numbers: [part_rows]f32 = undefined;
            for (&numbers, 0..) |*number, row| number.* = row;
            break :numbers numbers;
        };
        const top: Column = @splat(way.top);
        const bottom: Column = @splat(way.bottom);
        // Rows that it does not reach go down by nothing.
        const y = @min(@max(numbers, top), bottom);
        const next = @min(@max(numbers + one, top), bottom);
        const rest = (next - y) * @as(Column, @splat(way.sign));
        const x = way.across(y);
        const to = way.across(next);
        const left = @min(x, to);
        const right = @max(x, to);
        const first = @floor(left);
        const middle = first + one;
        const crosses = right > middle;
        const none_at_all: Column = @splat(0);

        // In the first part, and in the one after it.
        const end = @select(f32, crosses, middle, right);
        const long = @select(f32, crosses, right - left, one);
        const per_part = rest / long;
        const near = @select(f32, crosses, per_part * (end - left), rest);
        const near_inside = one - ((left + end) / @as(Column, @splat(2)) - first);
        const far = @select(f32, crosses, per_part * (right - middle), none_at_all);
        const far_inside = one - ((middle + right) / @as(Column, @splat(2)) - middle);
        const added = [_]Column{
            near * near_inside,
            near * (one - near_inside),
            far * far_inside,
            far * (one - far_inside),
        };

        const low: u32 = @intFromFloat(@reduce(.Min, first));
        const high = @as(u32, @intFromFloat(@reduce(.Max, first))) + 2;
        for (raster.touched[low / (cell * parts) .. high / (cell * parts) + 1]) |*touched| {
            touched.* = true;
        }
        for (raster.sums[low .. high + 1], low..) |*sum, index| {
            const away = @as(Column, @splat(@floatFromInt(index))) - first;
            const here = away == none_at_all;
            const beside = away == one;
            var total: Column = sum.*;
            total += @select(f32, here, added[0], none_at_all);
            total += @select(f32, beside, added[1], none_at_all);
            total += @select(f32, beside, added[2], none_at_all);
            total += @select(f32, away == one + one, added[3], none_at_all);
            sum.* = total;
        }
    }

    /// An edge that goes from `left` to `right` while it goes down `down` of a row.
    fn in_row(raster: *Raster, row: usize, left: f32, right: f32, down: f32) void {
        const count = raster.width * parts;
        const wide: f32 = @floatFromInt(count);
        const sums = raster.sums[0..count];
        if (left >= wide) return;
        if (right <= 0) {
            sums[0][row] += down;
            raster.touched[0] = true;
            return;
        }
        var from = left;
        var to = right;
        var rest = down;
        if (left < 0) {
            const outside = down * -left / (right - left);
            sums[0][row] += outside;
            rest -= outside;
            from = 0;
        }
        if (right > wide) {
            rest -= down * (right - wide) / (right - left);
            to = wide;
        }
        const first: u32 = @intFromFloat(from);
        if (first >= count) return;
        // The part after the last one also changes.
        const last = @min(@as(u32, @intFromFloat(to)) + 1, count - 1);
        for (raster.touched[first / (cell * parts) .. last / (cell * parts) + 1]) |*touched| {
            touched.* = true;
        }
        const start: f32 = @floatFromInt(first);
        if (to <= start + 1) {
            const inside = 1 - ((from + to) / 2 - start);
            sums[first][row] += rest * inside;
            if (first + 1 < count) sums[first + 1][row] += rest * (1 - inside);
            return;
        }
        // Each part takes its share of the way down, and passes on what it does not cover itself.
        const per_part = rest / (to - from);
        var x = from;
        for (first..count) |index| {
            if (x >= to) break;
            const begin: f32 = @floatFromInt(index);
            const end = @min(to, begin + 1);
            const share = per_part * (end - x);
            const inside = 1 - ((x + end) / 2 - begin);
            sums[index][row] += share * inside;
            if (index + 1 < count) sums[index + 1][row] += share * (1 - inside);
            x = end;
        }
    }

    /// Goes along a strip adding up, and leaves it clean.
    fn write(raster: *Raster, strip: u32) error{NoRoom}!void {
        const cells = cells_in(raster.width);
        const y = strip * rows;
        var total: Column = @splat(0);
        var index: u32 = 0;
        while (index < cells) {
            const x = index * cell;
            if (raster.touched[index]) {
                raster.touched[index] = false;
                const end = @min(x + cell, raster.width);
                for (x..end) |column| {
                    var covered: Column = @splat(0);
                    for (raster.sums[column * parts ..][0..parts]) |*sum| {
                        total += sum.*;
                        sum.* = no_sums;
                        covered += raster.covered_by(total);
                    }
                    try raster.put(@intCast(column), y, bytes_of(covered));
                }
                index += 1;
                continue;
            }
            // Nothing changes until the next edge.
            while (index < cells and !raster.touched[index]) index += 1;
            const end = @min(index * cell, raster.width);
            const bytes = bytes_of(raster.covered_by(total) * @as(Column, @splat(parts)));
            try raster.put_even(x, y, end - x, bytes);
        }
    }

    fn covered_by(raster: *const Raster, sums: Column) Column {
        const size = @abs(sums);
        const one: Column = @splat(1);
        return switch (raster.rule) {
            .nonzero => @min(size, one),
            .evenodd => one - @abs(@mod(size, @as(Column, @splat(2))) - one),
        };
    }

    /// One column of pixels. It goes with the strip on its left when there is one.
    fn put(raster: *Raster, x: u32, y: u32, bytes: [rows]u8) error{NoRoom}!void {
        const place = try raster.next_column();
        raster.write_column(place, bytes);
        if (raster.strips_count > 0 and place[0] > 0) {
            const last = &raster.strips[raster.strips_count - 1];
            const follows = !last.is_even and last.y == y and last.x + last.width == x;
            if (follows and last.sheet[0] + last.width == place[0]) {
                last.width += 1;
                return;
            }
        }
        if (std.mem.allEqual(u8, &bytes, 0)) {
            // A strip does not start with nothing.
            raster.column -= 1;
            return;
        }
        try raster.add(x, y, 1, place, false);
    }

    fn put_even(raster: *Raster, x: u32, y: u32, width: u32, bytes: [rows]u8) error{NoRoom}!void {
        if (std.mem.allEqual(u8, &bytes, 0)) return;
        const is_whole = std.mem.allEqual(u8, &bytes, 255);
        const place = if (is_whole and raster.whole != null) raster.whole.? else place: {
            const place = try raster.next_column();
            raster.write_column(place, bytes);
            if (is_whole) raster.whole = place;
            break :place place;
        };
        try raster.add(x, y, width, place, true);
    }

    fn next_column(raster: *Raster) error{NoRoom}![2]u16 {
        if (raster.column == sheet_width) {
            raster.column = 0;
            raster.band += 1;
        }
        if ((raster.band + 1) * band_size > raster.sheet.len) return error.NoRoom;
        defer raster.column += 1;
        return .{ @intCast(raster.column), @intCast(raster.band * rows) };
    }

    fn write_column(raster: *Raster, place: [2]u16, bytes: [rows]u8) void {
        for (bytes, 0..) |byte, row| {
            raster.sheet[(place[1] + row) * sheet_width + place[0]] = byte;
        }
    }

    pub fn add(
        raster: *Raster,
        x: u32,
        y: u32,
        width: u32,
        place: [2]u16,
        is_even: bool,
    ) error{NoRoom}!void {
        if (raster.strips_count == raster.strips.len) return error.NoRoom;
        raster.strips[raster.strips_count] = .{
            .x = @intCast(x),
            .y = @intCast(y),
            .width = @intCast(width),
            .height = @intCast(@min(rows, raster.height - y)),
            .sheet = place,
            .is_even = is_even,
        };
        raster.strips_count += 1;
    }
};

pub fn strips_in(height: u32) u32 {
    return std.math.divCeil(u32, height, rows) catch unreachable;
}

pub fn cells_in(width: u32) u32 {
    return std.math.divCeil(u32, width, cell) catch unreachable;
}

/// `covered` has the sum of the parts of a pixel across.
fn bytes_of(covered: Column) [rows]u8 {
    const all: [part_rows]f32 = covered;
    var bytes: [rows]u8 = undefined;
    for (&bytes, 0..) |*byte, row| {
        var sum: f32 = 0;
        for (all[row * parts ..][0..parts]) |part| sum += part;
        byte.* = @intFromFloat(@min(255, sum * 255 / (parts * parts) + 0.5));
    }
    return bytes;
}

const Triangle = struct {
    corners: [3]Point,

    pub fn trace(triangle: *const Triangle, raster: *Raster) void {
        const corners = triangle.corners;
        for (corners, 0..) |corner, index| raster.line(corner, corners[(index + 1) % 3]);
    }
};

test "strips: a square is even between its edges, and half a pixel is half covered" {
    const allocator = std.testing.allocator;
    var raster: Raster = try .init(allocator, .{ .width_max = 100, .height_max = 100 });
    defer raster.deinit(allocator);
    const Square = struct {
        pub fn trace(_: *const @This(), target: *Raster) void {
            const corners = [_]Point{
                .{ .x = 10, .y = 0.5 },
                .{ .x = 90, .y = 0.5 },
                .{ .x = 90, .y = 8 },
                .{ .x = 10, .y = 8 },
            };
            for (corners, 0..) |corner, index| target.line(corner, corners[(index + 1) % 4]);
        }
    };
    const square: Square = .{};
    const result = try raster.draw(100, 100, .nonzero, &square);
    try std.testing.expectEqual(6, result.strips.len);
    const even = result.strips[1];
    try std.testing.expect(even.is_even);
    try std.testing.expectEqual(12, even.x);
    try std.testing.expectEqual(76, even.width);
    const column = [_]u8{ 128, 255, 255, 255 };
    for (column, 0..) |byte, row| {
        const at = (even.sheet[1] + row) * sheet_width + even.sheet[0];
        try std.testing.expectEqual(byte, result.pixels[at]);
    }
}

test "strips: a steep edge gives the same with all the rows at once as one by one" {
    const allocator = std.testing.allocator;
    const limits: Limits = .{ .width_max = 32, .height_max = 32 };
    var one: Raster = try .init(allocator, limits);
    defer one.deinit(allocator);
    var other: Raster = try .init(allocator, limits);
    defer other.deinit(allocator);
    one.width = 32;
    other.width = 32;
    var prng: stdx.Prng = .init(155);
    var crossed: u32 = 0;
    for (0..20_000) |round| {
        var numbers: [4]f32 = undefined;
        // Some are on whole parts, where one part ends and the next one starts.
        const is_whole = round % 4 == 0;
        for (&numbers) |*number| {
            const value: f32 = @floatFromInt(prng.below(1 << 16));
            number.* = if (is_whole) @floor(value / 4_096) else value / 4_096;
        }
        const top = numbers[0];
        const bottom = @min(part_rows, top + numbers[1]);
        if (top >= bottom) continue;
        const slope = (numbers[2] - 8) / 8;
        const a: Point = .{ .x = 40 + numbers[3], .y = top - 3 };
        const b = a.x + slope * (bottom + 2 - a.y);
        const way: Raster.Way = .{
            .a = a,
            .top = top,
            .bottom = bottom,
            .slope = slope,
            .least = @min(a.x, b),
            .most = @max(a.x, b),
            .sign = if (round % 2 == 0) 1 else -1,
        };
        one.trace_steep(&way);
        other.trace_rows(&way);
        for (one.sums, other.sums) |mine, theirs| {
            const same = @as(Column, mine) == @as(Column, theirs);
            try std.testing.expect(@reduce(.And, same));
        }
        for (one.touched, other.touched) |mine, theirs| try std.testing.expect(mine or !theirs);
        crossed += @intFromBool(@abs(slope) > 0.5);
        if (round % 8 == 7) for ([_]*Raster{ &one, &other }) |raster| {
            @memset(raster.sums, no_sums);
            @memset(raster.touched, false);
        };
    }
    try std.testing.expect(crossed > 1_000);
}

test "strips: with room for few edges it comes out the same" {
    const allocator = std.testing.allocator;
    const triangle: Triangle = .{ .corners = .{
        .{ .x = 3.2, .y = -5 }, .{ .x = 61, .y = 30.7 }, .{ .x = -9, .y = 47 },
    } };
    var usual: Raster = try .init(allocator, .{ .width_max = 64, .height_max = 64 });
    defer usual.deinit(allocator);
    var small: Raster = try .init(allocator, .{
        .width_max = 64,
        .height_max = 64,
        .edges_max = 1,
    });
    defer small.deinit(allocator);
    const a = try usual.draw(64, 64, .nonzero, &triangle);
    const b = try small.draw(64, 64, .nonzero, &triangle);
    try std.testing.expectEqualSlices(Strip, a.strips, b.strips);
    for (a.strips) |strip| {
        const width = if (strip.is_even) 1 else strip.width;
        for (0..rows) |row| {
            const at = (strip.sheet[1] + row) * sheet_width + strip.sheet[0];
            const expected = a.pixels[at..][0..width];
            try std.testing.expectEqualSlices(u8, expected, b.pixels[at..][0..width]);
        }
    }
}

test "strips: a shape that needs too much is refused, and the next one is right" {
    const allocator = std.testing.allocator;
    var raster: Raster = try .init(allocator, .{
        .width_max = 64,
        .height_max = 64,
        .strips_max = 3,
    });
    defer raster.deinit(allocator);
    const large: Triangle = .{ .corners = .{
        .{ .x = 0, .y = 0 }, .{ .x = 60, .y = 30 }, .{ .x = 0, .y = 60 },
    } };
    try std.testing.expectError(error.NoRoom, raster.draw(64, 64, .nonzero, &large));
    const small: Triangle = .{ .corners = .{
        .{ .x = 40, .y = 0 }, .{ .x = 44, .y = 0 }, .{ .x = 40, .y = 4 },
    } };
    const result = try raster.draw(64, 64, .nonzero, &small);
    try std.testing.expectEqual(1, result.strips.len);
    try std.testing.expectEqual(40, result.strips[0].x);
}

test "strips: a line that asks for endless dashes ends" {
    const allocator = std.testing.allocator;
    var raster: Raster = try .init(allocator, .{ .width_max = 64, .height_max = 64 });
    defer raster.deinit(allocator);
    const far: f32 = 1e30;
    const words = [_]u32{
        0, @bitCast(-far), @bitCast(@as(f32, 30)),
        1, @bitCast(far),  @bitCast(@as(f32, 30)),
        // After the last dash that is allowed it goes on, also around a corner.
        1, @bitCast(far),  @bitCast(@as(f32, 50)),
        1, @bitCast(-far), @bitCast(@as(f32, 50)),
    };
    const some = [_][2]f32{ .{ 1e-20, 1e-20 }, .{ 1, 1 }, .{ 0, 1e-30 }, .{ 1e-3, 1e-3 } };
    // It may start in a dash or between two, and stops being cut in the same one.
    for (some) |dashes| for ([_]f32{ 0, dashes[0] }) |offset| {
        const outline: Outline = .{
            .words = &words,
            .line = .{
                .width = 4,
                .offset = offset,
                .dashes = &@as([2]u32, @bitCast(dashes)),
            },
            .before = .{},
            .matrix = .{},
        };
        _ = try raster.draw(64, 64, .nonzero, &outline);
    };
}

/// How much of a pixel is painted.
fn byte_at(result: *const Result, x: u32, y: u32) u8 {
    for (result.strips) |strip| {
        if (x < strip.x or x >= strip.x + strip.width) continue;
        if (y < strip.y or y >= strip.y + strip.height) continue;
        const column = strip.sheet[0] + if (strip.is_even) 0 else x - strip.x;
        return result.pixels[(strip.sheet[1] + y - strip.y) * sheet_width + column];
    }
    return 0;
}

test "strips: a line that is much longer than the picture has its dashes" {
    const allocator = std.testing.allocator;
    var raster: Raster = try .init(allocator, .{ .width_max = 1_280, .height_max = 800 });
    defer raster.deinit(allocator);
    // There and back, so that the way back needs all that was passed over.
    const far: f32 = 1_000_000;
    const points = [_][2]f32{ .{ -far, 30 }, .{ far, 30 }, .{ far, 50 }, .{ -far, 50 } };
    for ([_]bool{ false, true }) |is_down| for ([_]edges_zig.Cap{ .butt, .round }) |cap| {
        var words: [3 * points.len]u32 = undefined;
        for (points, 0..) |point, index| {
            words[3 * index] = @intFromBool(index > 0);
            words[3 * index + 1] = @bitCast(point[@intFromBool(is_down)]);
            words[3 * index + 2] = @bitCast(point[@intFromBool(!is_down)]);
        }
        const outline: Outline = .{
            .words = &words,
            .line = .{ .width = 4, .cap = cap, .dashes = &@as([2]u32, @bitCast([2]f32{ 12, 8 })) },
            .before = .{},
            .matrix = .{},
        };
        const result = try raster.draw(1_280, 800, .nonzero, &outline);
        for (0..800) |index| {
            const along: u32 = @intCast(index);
            for ([_]u32{ 30, 50 }) |across| {
                // Both ways count from a multiple of 20.
                const there = along % 20;
                const phase = if (across == 30) there else 19 - there;
                const byte = if (is_down)
                    byte_at(&result, across, along)
                else
                    byte_at(&result, along, across);
                if (phase >= 1 and phase < 11) try std.testing.expect(byte >= 253);
                // A round end takes two pixels of the gap.
                if (phase >= 15 and phase < 17) try std.testing.expect(byte <= 2);
            }
        }
    };
}

/// An outline whose dashes are all cut, also where nobody sees them.
const Slow = struct {
    outline: Outline,

    pub fn trace(slow: *const Slow, raster: *Raster) void {
        const edges: edges_zig.Edges(Raster) = .{
            .sink = raster,
            .matrix = slow.outline.matrix,
            .before = slow.outline.before,
            .tolerance = tolerance,
        };
        edges.follow(slow.outline.words, slow.outline.line.?);
    }
};

test "strips: passing over the dashes that nobody sees changes nothing" {
    const allocator = std.testing.allocator;
    const limits: Limits = .{ .width_max = 64, .height_max = 64 };
    var raster: Raster = try .init(allocator, limits);
    defer raster.deinit(allocator);
    var other: Raster = try .init(allocator, limits);
    defer other.deinit(allocator);
    var prng: stdx.Prng = .init(68);
    var painted: u32 = 0;
    for (0..400) |round| {
        const count = prng.between(2, 5);
        var words: [3 * 5 + 1]u32 = undefined;
        for (0..count) |index| {
            words[3 * index] = @intFromBool(index > 0);
            for (words[3 * index + 1 ..][0..2]) |*word| {
                word.* = @bitCast(@as(f32, @floatFromInt(prng.between(0, 500))) - 230);
            }
        }
        // Half of them are closed, where the last dash joins the first one.
        const is_closed = prng.chance(50);
        if (is_closed) words[3 * count] = 3;
        var dashes: [4]u32 = undefined;
        for (&dashes, 0..) |*dash, index| {
            // Some have no length: a dot, or no room between two.
            const least: u32 = if (index == 0) 1 else 0;
            dash.* = @bitCast(@as(f32, @floatFromInt(prng.between(least, 40))) / 2);
        }
        const outline: Outline = .{
            .words = words[0 .. 3 * count + @intFromBool(is_closed)],
            .line = .{
                .width = @floatFromInt(prng.between(1, 20)),
                .cap = @fromBackingInt(prng.below(3)),
                .join = @fromBackingInt(prng.below(3)),
                .offset = @floatFromInt(prng.below(50)),
                .dashes = dashes[0 .. 2 + 2 * prng.below(2)],
            },
            .before = .{ .e = @floatFromInt(prng.below(30)) },
            .matrix = .{ .a = 1.5, .d = 1.5 },
        };
        const slow: Slow = .{ .outline = outline };
        const fast = try raster.draw(64, 64, .nonzero, &outline);
        const all = try other.draw(64, 64, .nonzero, &slow);
        errdefer std.debug.print("round {d}\n", .{round});
        for (0..64 * 64) |index| {
            const x: u32 = @intCast(index % 64);
            const y: u32 = @intCast(index / 64);
            const one = byte_at(&fast, x, y);
            const two = byte_at(&all, x, y);
            try std.testing.expect(@max(one, two) - @min(one, two) <= 3);
        }
        painted += @intFromBool(all.strips.len > 0);
    }
    try std.testing.expect(painted > 100);
}

test "strips: lines so far that their places are no numbers, with every end, corner and dash" {
    const allocator = std.testing.allocator;
    var raster: Raster = try .init(allocator, .{ .width_max = 64, .height_max = 64 });
    defer raster.deinit(allocator);
    const sizes = [_]f32{ 0, 1, 5, 30, 64, 1e-38, 1e-20, 1e10, 1e19, 1e20, 1e30, 3e38 };
    const scales = [_]f32{ 1, 1, 2, 1e-30, 1e30, 3e38 };
    const all_dashes = [_][2]f32{
        .{ 2, 3 }, .{ 0, 1e-30 }, .{ 1e30, 1 }, .{ 3e38, 1e-3 }, .{ 0, 5 }, .{ 3e38, 3e38 },
    };
    var prng: stdx.Prng = .init(7);
    for (0..500) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        var words: [64]u32 = undefined;
        var count: u32 = 0;
        for (0..2 + prng.below(5)) |index| {
            // To begin somewhere, a line, a curve, and back to the start.
            const verb: u32 = if (index == 0) 0 else prng.below(4);
            words[count] = verb;
            count += 1;
            const numbers: u32 = switch (verb) {
                2 => 6,
                3 => 0,
                else => 2,
            };
            for (words[count..][0..numbers]) |*word| {
                const size = sizes[prng.below(sizes.len)];
                word.* = @bitCast(if (prng.below(2) == 0) -size else size);
            }
            count += numbers;
        }
        const dashes: [2]u32 = @bitCast(all_dashes[prng.below(all_dashes.len)]);
        const outline: Outline = .{
            .words = words[0..count],
            .line = .{
                .width = sizes[prng.below(sizes.len)],
                .cap = @fromBackingInt(prng.below(3)),
                .join = @fromBackingInt(prng.below(3)),
                .offset = sizes[prng.below(sizes.len)],
                .dashes = if (prng.below(4) == 0) &.{} else &dashes,
            },
            .before = .{
                .a = scales[prng.below(scales.len)],
                .d = scales[prng.below(scales.len)],
            },
            .matrix = .{ .a = 2, .d = 2 },
        };
        _ = raster.draw(64, 64, .nonzero, &outline) catch |failure| switch (failure) {
            error.NoRoom => {},
        };
    }
}

/// How dark each pixel of a line is, for a picture of `side` by `side`.
fn see_line(
    raster: *Raster,
    written: []const u32,
    line: edges_zig.Line,
    pixels: []u8,
    side: u32,
) !void {
    const outline: Outline = .{ .words = written, .line = line, .before = .{}, .matrix = .{} };
    const result = try raster.draw(side, side, .nonzero, &outline);
    for (pixels, 0..) |*pixel, index| {
        pixel.* = byte_at(&result, @intCast(index % side), @intCast(index / side));
    }
}

test "strips: how lines are joined changes nothing in a circle, however an app closes it" {
    // It has no corner. What the last bits of two sums leave between two pieces is not one.
    const allocator = std.testing.allocator;
    const side = 100;
    var raster: Raster = try .init(allocator, .{ .width_max = side, .height_max = side });
    defer raster.deinit(allocator);
    const part = struct {
        fn of(random: *stdx.Prng, first: u32, last: u32) f32 {
            return @as(f32, @floatFromInt(random.between(first, last))) / 100;
        }
    }.of;
    var prng: stdx.Prng = .init(1);
    const pi = std.math.pi;
    for (0..1_000) |round| {
        const center = [2]f32{ part(&prng, 3_000, 7_000), part(&prng, 3_000, 7_000) };
        const radius: [2]f32 = @splat(part(&prng, 800, 2_500));
        const dashes = [2]f32{ part(&prng, 100, 1_500), part(&prng, 100, 1_500) };
        const width = part(&prng, 100, 1_400);
        var words: [400]u32 = undefined;
        var writer: drawing.Writer = .{ .words = &words };
        if (round % 2 == 0) {
            try writer.arc(center, radius, 0, 2 * pi);
        } else for ([_]f32{ -0.5, 0, 0.5, 1 }) |first| {
            // As who draws a round box: each quarter says its two angles.
            try writer.arc(center, radius, first * pi, (first + 0.5) * pi);
        }
        try writer.close();
        try writer.paint(.{ .fill = .{ .color = .transparent } });
        var shapes: drawing.Shapes = .{ .words = words[0..writer.count] };
        const written = shapes.next().?.shape.outline;
        var seen: [2][side * side]u8 = undefined;
        for ([_]edges_zig.Join{ .round, .bevel }, &seen) |join, *pixels| try see_line(
            &raster,
            written,
            .{ .width = width, .join = join, .dashes = &@as([2]u32, @bitCast(dashes)) },
            pixels,
            side,
        );
        for (seen[0], seen[1]) |one, other| {
            try std.testing.expect(@max(one, other) - @min(one, other) <= 64);
        }
    }
}

test "strips: a wide line around a circle that is nearly a point is a disc" {
    // Each piece is much shorter than the line is wide, and all of them turn.
    const allocator = std.testing.allocator;
    const side = 100;
    var raster: Raster = try .init(allocator, .{ .width_max = side, .height_max = side });
    defer raster.deinit(allocator);
    for ([_]f32{ 1, 0.1, 0.01, 0.001 }) |radius| {
        var words: [400]u32 = undefined;
        var writer: drawing.Writer = .{ .words = &words };
        try writer.ellipse(.{ 50, 50 }, @splat(radius));
        try writer.paint(.{ .fill = .{ .color = .transparent } });
        var shapes: drawing.Shapes = .{ .words = words[0..writer.count] };
        const written = shapes.next().?.shape.outline;
        var pixels: [side * side]u8 = undefined;
        try see_line(&raster, written, .{ .width = 80, .join = .round }, &pixels, side);
        errdefer std.debug.print("radius {d}\n", .{radius});
        for ([_][2]u32{ .{ 50, 12 }, .{ 50, 87 }, .{ 12, 50 }, .{ 87, 50 }, .{ 24, 24 } }) |at| {
            try std.testing.expectEqual(255, pixels[at[1] * side + at[0]]);
        }
    }
}
