//! Draws random shapes and compares every pixel that is easy to know with what it should be.
//!
//! What is inside of an outline is worked out by cutting each polygon to a piece of a pixel, which
//! shares nothing with how `strips.zig` adds up edges. Along a line, a pixel well inside of it is
//! painted and one far from it is not, for every kind of end and corner.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const drawing = scene.drawing;
const strips = scene.strips;

const width_max = 88;
const height_max = 44;
const polygons_max = 3;
const corners_max = 4;
const points_max = 8;
const more_max = 24;
const parts = 4;
/// How many pixels of a shape are worked out, because each one takes long.
const samples = 8;
/// Of a line. Some have more.
const cuts_max = 3_000;

const Point = [2]f32;

pub const StripsSystem = struct {
    pub const name = "strips";
    pub const checks = [_][]const u8{
        "covers_what_is_inside",
        "follows_its_line",
        "same_in_pieces",
        "same_somewhere_else",
        "strips_apart",
    };
    /// The numbers of a shape come from a seed, so an event is small and still says all of it.
    pub const Event = union(enum) {
        fill: struct {
            seed: u32,
            count: u32,
            rule: strips.Rule,
            /// Its corners are on the edges of the pieces of a pixel, where it is exact.
            is_square: bool,
        },
        line: struct {
            seed: u32,
            count: u32,
            cap: drawing.Cap,
            join: drawing.Join,
            is_dashed: bool,
            is_closed: bool,
            /// How many points there are between one corner and the next, nearly in line.
            more: u32 = 0,
        },
    };
    pub const Options = struct {
        width: u32,
        height: u32,
        /// Of the one that has to go through a shape again.
        edges_max: u32,
        /// Of the one that refuses what is too much.
        strips_max: u32,
    };
    pub const Situation = enum {
        came_back,
        out_of_every_side,
        turned_around_twice,
        turned_back,
        went_through_again,
        refused,
        right_after_refusing,
        long_even_strip,
        two_bands,
        sampled_inside_a_line,
        sampled_between_dashes,
        points_nearly_in_line,
        moved,
        cut,
        cut_without_room,
        drawn_around,
    };

    const Canvas = [height_max][width_max]u8;

    whole: strips.Raster,
    /// The same with room for few edges, and with room for few strips.
    pieces: strips.Raster,
    small: strips.Raster,
    cuts: []scene.cuts.Cut,
    has_refused: bool = false,
    way: enum { pieces, small, moved } = .moved,
    options: Options,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{
            .width = prng.between(1, width_max),
            .height = prng.between(1, height_max),
            .edges_max = prng.between(1, 24),
            .strips_max = prng.between(1, 40),
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !StripsSystem {
        const limits: strips.Limits = .{
            .width_max = width_max,
            .height_max = height_max,
            .edges_max = 4_096,
            .strips_max = 1_024,
            .sheet_size = 16 * 1_024,
        };
        var few_edges = limits;
        few_edges.edges_max = options.edges_max;
        var few_strips = limits;
        few_strips.strips_max = options.strips_max;
        return .{
            .whole = try .init(arena, limits),
            .pieces = try .init(arena, few_edges),
            .small = try .init(arena, few_strips),
            .cuts = try arena.alloc(scene.cuts.Cut, cuts_max),
            .options = options,
            .situations = situations,
        };
    }

    pub fn random_event(_: *const StripsSystem, prng: *stdx.Prng) Event {
        const seed: u32 = @truncate(prng.next());
        if (prng.chance(50)) return .{ .fill = .{
            .seed = seed,
            .count = prng.between(1, polygons_max),
            .rule = if (prng.chance(50)) .nonzero else .evenodd,
            .is_square = prng.chance(30),
        } };
        return .{ .line = .{
            .seed = seed,
            .count = prng.between(1, points_max),
            .cap = @fromBackingInt(prng.below(3)),
            .join = @fromBackingInt(prng.below(3)),
            .is_dashed = prng.chance(40),
            .is_closed = prng.chance(30),
            .more = if (prng.chance(40)) prng.between(1, more_max) else 0,
        } };
    }

    pub fn simpler(event: Event) ?Event {
        var less = event;
        switch (less) {
            .fill => |*fill| if (fill.count == 1) return null else {
                fill.count -= 1;
            },
            .line => |*line| if (line.more > 0) {
                line.more /= 2;
            } else if (line.count == 1) return null else {
                line.count -= 1;
            },
        }
        return less;
    }

    pub fn apply(system: *StripsSystem, _: std.mem.Allocator, event: Event) !u64 {
        var prng: stdx.Prng = .init(switch (event) {
            inline else => |some| some.seed,
        });
        return switch (event) {
            .fill => |fill| system.apply_fill(&prng, fill),
            .line => |line| system.apply_line(&prng, line),
        };
    }

    fn apply_fill(system: *StripsSystem, prng: *stdx.Prng, fill: anytype) !u64 {
        var polygons: [polygons_max]Polygon = undefined;
        var words: [400]u32 = undefined;
        var writer: drawing.Writer = .{ .words = &words };
        for (polygons[0..fill.count]) |*polygon| {
            polygon.* = system.random_polygon(prng, fill.is_square);
            for (polygon.slice()) |corner| try writer.line(corner);
            try writer.close();
        }
        try writer.paint(.{ .fill = .{ .color = .transparent, .rule = fill.rule } });
        var canvas: Canvas = undefined;
        const observed = try system.draw(&writer, fill.rule, &canvas);
        const found = polygons[0..fill.count];
        for (0..samples) |_| {
            const x = prng.below(system.options.width);
            const y = prng.below(system.options.height);
            const expected = system.covered(found, fill.rule, x, y);
            const actual: f32 = @floatFromInt(canvas[y][x]);
            if (@abs(actual - 255 * expected) > 2) return error.CoversSomethingElse;
        }
        return observed;
    }

    /// Often larger than the drawing, on any side.
    fn random_polygon(system: *StripsSystem, prng: *stdx.Prng, is_square: bool) Polygon {
        const wide: f32 = @floatFromInt(system.options.width);
        const high: f32 = @floatFromInt(system.options.height);
        var polygon: Polygon = .{ .count = 4 };
        if (is_square) {
            const x = snapped(random_between(prng, -8, wide + 8));
            const y = snapped(random_between(prng, -8, high + 8));
            const right = snapped(random_between(prng, -8, wide + 8));
            const bottom = snapped(random_between(prng, -8, high + 8));
            polygon.corners = .{ .{ x, y }, .{ right, y }, .{ right, bottom }, .{ x, bottom } };
        } else {
            polygon.count = 3;
            for (polygon.corners[0..3]) |*corner| corner.* = .{
                random_between(prng, -0.5 * wide, 1.5 * wide),
                random_between(prng, -0.5 * high, 1.5 * high),
            };
        }
        var low: Point = @splat(std.math.inf(f32));
        var far: Point = @splat(-std.math.inf(f32));
        for (polygon.slice()) |corner| for (0..2) |axis| {
            low[axis] = @min(low[axis], corner[axis]);
            far[axis] = @max(far[axis], corner[axis]);
        };
        if (low[0] < 0 and low[1] < 0 and far[0] > wide and far[1] > high) {
            system.situations.getPtr(.out_of_every_side).* += 1;
        }
        return polygon;
    }

    fn snapped(value: f32) f32 {
        return @round(value * parts) / parts;
    }

    /// How much of a pixel should be painted, from 0 to 1.
    fn covered(
        system: *StripsSystem,
        polygons: []const Polygon,
        rule: strips.Rule,
        x: u32,
        y: u32,
    ) f32 {
        const side = 1.0 / @as(f32, parts);
        var sum: f32 = 0;
        for (0..parts * parts) |index| {
            const corner: Point = .{
                @as(f32, @floatFromInt(x)) + side * @as(f32, @floatFromInt(index % parts)),
                @as(f32, @floatFromInt(y)) + side * @as(f32, @floatFromInt(index / parts)),
            };
            var turns: f32 = 0;
            for (polygons) |*polygon| turns += polygon.area_inside(corner, side) / (side * side);
            if (@abs(turns) > 1.5) system.situations.getPtr(.turned_around_twice).* += 1;
            if (turns < -0.5) system.situations.getPtr(.turned_back).* += 1;
            const size = @abs(turns);
            sum += switch (rule) {
                .nonzero => @min(1, size),
                .evenodd => 1 - @abs(@mod(size, 2) - 1),
            };
        }
        return sum / (parts * parts);
    }

    fn apply_line(system: *StripsSystem, prng: *stdx.Prng, line: anytype) !u64 {
        const wide: f32 = @floatFromInt(system.options.width);
        const high: f32 = @floatFromInt(system.options.height);
        var points: [points_max + 1]Point = undefined;
        for (points[0..line.count]) |*point| point.* = .{
            random_between(prng, -4, wide + 4),
            random_between(prng, -4, high + 4),
        };
        // Some go to a point and come back to the one before, as the spikes of a chart do.
        if (line.seed % 4 == 0 and line.count > 2) {
            for (2..line.count) |index| {
                if (line.seed >> @intCast(index % 32) & 1 == 0) continue;
                points[index] = points[index - 2];
                system.situations.getPtr(.came_back).* += 1;
            }
        }
        var count = line.count;
        var words: [points_max * (more_max + 1) * 3 + 100]u32 = undefined;
        var writer: drawing.Writer = .{ .words = &words };
        // What a dash measures would change with them.
        const jitter: f32 = if (line.is_dashed) 0 else 0.02;
        for (points[0..count], 0..) |point, index| {
            if (index > 0) for (1..line.more + 1) |step| {
                const part = @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(line.more + 1));
                const on_it = between(points[index - 1], point, part);
                try writer.line(.{
                    on_it[0] + random_between(prng, -jitter, jitter),
                    on_it[1] + random_between(prng, -jitter, jitter),
                });
                system.situations.getPtr(.points_nearly_in_line).* += 1;
            };
            try writer.line(point);
        }
        const is_closed = line.is_closed and count > 2;
        if (is_closed) {
            try writer.close();
            points[count] = points[0];
            count += 1;
        }
        const look: drawing.Line = .{
            .color = .transparent,
            .width = random_between(prng, 0.5, 14),
            .cap = line.cap,
            .join = line.join,
            .dashes = &.{ random_between(prng, 0, 12), random_between(prng, 1, 20) },
            .dash_offset = random_between(prng, -20, 20),
        };
        var drawn = look;
        if (!line.is_dashed) drawn.dashes = &.{};
        try writer.paint(.{ .line = drawn });
        var canvas: Canvas = undefined;
        const observed = try system.draw(&writer, .nonzero, &canvas);
        const looked = points[0..count];
        try system.expect_line(prng, looked, drawn, &canvas);
        try system.draw_around(&writer, &canvas);
        try system.expect_line(prng, looked, drawn, &canvas);
        return observed;
    }

    /// Some pixels are painted where the line is, and not where it is not.
    fn expect_line(
        system: *StripsSystem,
        prng: *stdx.Prng,
        points: []const Point,
        line: drawing.Line,
        canvas: *const Canvas,
    ) !void {
        for (0..samples) |_| {
            const x = prng.below(system.options.width);
            const y = prng.below(system.options.height);
            const middle: Point = .{
                @as(f32, @floatFromInt(x)) + 0.5,
                @as(f32, @floatFromInt(y)) + 0.5,
            };
            const place = place_by(points, line, middle);
            switch (place) {
                .inside => if (canvas[y][x] < 253) return error.LineHasAHole,
                .outside, .between => if (canvas[y][x] > 2) return error.LineTooWide,
                .near => {},
            }
            if (place == .inside) system.note(.sampled_inside_a_line);
            if (place == .between) system.note(.sampled_between_dashes);
        }
    }

    /// The line of `writer` by the edges around it and not by its pieces, as the drawings of files
    /// have it.
    fn draw_around(
        system: *StripsSystem,
        writer: *const drawing.Writer,
        canvas: *Canvas,
    ) !void {
        var shapes: drawing.Shapes = .{ .words = writer.words[0..writer.count] };
        const shape = shapes.next().?.shape;
        const outline: strips.Outline = .{
            .words = shape.outline,
            .line = shape.line_of(),
            .before = .{},
            .matrix = .{},
        };
        const width = system.options.width;
        const height = system.options.height;
        const around: Around = .{ .outline = &outline };
        const result = try system.whole.draw(width, height, .nonzero, &around);
        try system.put_together(&result, canvas);
        system.note(.drawn_around);
    }

    /// Draws the only shape of `writer` in the three ways, and puts the strips together.
    fn draw(
        system: *StripsSystem,
        writer: *const drawing.Writer,
        rule: strips.Rule,
        canvas: *Canvas,
    ) !u64 {
        if (writer.is_wrong) return error.TakenForWrong;
        var shapes: drawing.Shapes = .{ .words = writer.words[0..writer.count] };
        const next = shapes.next() orelse return error.ShapeLost;
        const shape = next.shape;
        if (shapes.next() != null) return error.TwoShapes;
        const outline: strips.Outline = .{
            .words = shape.outline,
            .line = if (shape.line != null) shape.line_of() else null,
            .before = .{},
            .matrix = .{},
        };
        const width = system.options.width;
        const height = system.options.height;
        const result = try system.whole.draw(width, height, rule, &outline);
        try system.put_together(&result, canvas);
        if (outline.line != null) try system.expect_same_cut(&outline, canvas);
        var hash: std.hash.Wyhash = .init(result.strips.len);
        for (canvas[0..height]) |*row| hash.update(row[0..width]);
        // One of the other ways each time, because each one takes as long as the first.
        system.way = switch (system.way) {
            .pieces => .small,
            .small => .moved,
            .moved => .pieces,
        };
        if (system.way == .moved) {
            try system.expect_same_elsewhere(&outline, rule, @truncate(hash.final()));
        } else if (system.way == .pieces) {
            var count: u32 = 0;
            const counted: Counted = .{ .outline = &outline, .count = &count };
            const again = try system.pieces.draw(width, height, rule, &counted);
            if (count > 1) system.situations.getPtr(.went_through_again).* += 1;
            try system.expect_same(canvas, &again);
        } else if (system.small.draw(width, height, rule, &outline)) |third| {
            try system.expect_same(canvas, &third);
            if (system.has_refused) system.situations.getPtr(.right_after_refusing).* += 1;
            system.has_refused = false;
        } else |_| {
            // One strip more or less, because of the same rounding.
            if (result.strips.len + 1 < system.options.strips_max) return error.RefusedWithRoom;
            system.situations.getPtr(.refused).* += 1;
            system.has_refused = true;
        }
        return hash.final();
    }

    /// The cuts of a line, as the graphics card takes them, paint what the line does.
    fn expect_same_cut(
        system: *StripsSystem,
        outline: *const strips.Outline,
        canvas: *const Canvas,
    ) !void {
        const width = system.options.width;
        const height = system.options.height;
        var room: scene.cuts.Room = .{ .cuts = system.cuts };
        const raster = &system.whole;
        const sheet = scene.cuts.cut(raster, width, height, outline, &room) catch |failure| {
            const had_room = room.asked.raw <= cuts_max;
            if (failure == error.RoomFull and had_room) return error.RefusedWithRoom;
            return system.note(.cut_without_room);
        };
        if (sheet.count > room.asked.raw) return error.MoreCutsThanAsked;
        for (raster.touched) |is_touched| if (is_touched) return error.LeftSomething;
        var pixels: [scene.cuts.height_most * strips.sheet_width]u8 = undefined;
        const used = pixels[0 .. sheet.height * strips.sheet_width];
        scene.cuts.fill(system.cuts[sheet.start..][0..sheet.count], used);
        var again: Canvas = undefined;
        try system.put_together(&.{
            .strips = sheet.strips,
            .pixels = used,
            .width = sheet.width,
            .height = sheet.height,
        }, &again);
        var painted: u32 = 0;
        var changed: u32 = 0;
        for (canvas[0..height], again[0..height]) |*row, *other_row| {
            for (row[0..width], other_row[0..width]) |one, two| {
                const difference = @max(one, two) - @min(one, two);
                // An edge that lies along a row of samples may leave all of it on one side or on
                // the other, because the cuts are somewhere else.
                if (difference > 40) return error.CutsDiffer;
                painted += @intFromBool(one > 0);
                changed += @intFromBool(difference > 4);
            }
        }
        if (changed > 4 + painted / 50) return error.CutsDiffer;
        system.note(.cut);
    }

    fn note(system: *StripsSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    /// On its grid, a shape that moved by whole pixels has the same key and the same pixels, and
    /// none of them is out of what it says that it may reach.
    fn expect_same_elsewhere(
        system: *StripsSystem,
        outline: *const strips.Outline,
        rule: strips.Rule,
        seed: u32,
    ) !void {
        const width = system.options.width;
        const height = system.options.height;
        const by = [2]f32{
            @floatFromInt(@as(i32, @intCast(seed % 16_384)) - 8_192),
            @floatFromInt(@as(i32, @intCast(seed >> 16 & 0x3fff)) - 8_192),
        };
        // Far away a number has fewer bits, so these are places that it can say there too.
        var words: [points_max * (more_max + 1) * 3 + 100]u32 = undefined;
        @memcpy(words[0..outline.words.len], outline.words);
        var at: u32 = 0;
        while (at < outline.words.len) {
            const verb: drawing.Verb = @fromBackingInt(words[at]);
            for (words[at + 1 ..][0 .. 2 * verb.points()]) |*word| {
                word.* = @bitCast(@round(@as(f32, @bitCast(word.*)) * 64) / 64);
            }
            at += 1 + 2 * verb.points();
        }
        var canvases: [2]Canvas = undefined;
        var hashes: [2]std.hash.Wyhash = @splat(.init(0));
        var reaches: [2]?[4]f64 = undefined;
        const places = [_][2]f32{ .{ 0, 0 }, by };
        for (&canvases, &hashes, &reaches, places) |*canvas, *hash, *reach, to| {
            var moved = outline.*;
            moved.words = words[0..outline.words.len];
            moved.before.e = to[0];
            moved.before.f = to[1];
            moved.grid = .{ .scale = 1, .corner = .{ to[0], to[1] } };
            const result = try system.whole.draw(width, height, rule, &moved);
            try system.put_together(&result, canvas);
            moved.hash(hash[0..1]);
            reach.* = moved.reach();
        }
        system.situations.getPtr(.moved).* += 1;
        if (hashes[0].final() != hashes[1].final()) return error.MovedIsAnother;
        if (!std.meta.eql(canvases[0], canvases[1])) return error.MovedIsAnother;
        const reach = reaches[0] orelse return error.ReachesNothing;
        for (reach, reaches[1].?, [_]f32{ by[0], by[1], by[0], by[1] }) |one, other, step| {
            if (one + step != other) return error.ReachesAnotherPlace;
        }
        for (canvases[0][0..height], 0..) |*row, y| for (row[0..width], 0..) |byte, x| {
            if (byte == 0) continue;
            const is_inside = @as(f64, @floatFromInt(x)) >= reach[0] and
                @as(f64, @floatFromInt(y)) >= reach[1] and
                @as(f64, @floatFromInt(x + 1)) <= reach[2] and
                @as(f64, @floatFromInt(y + 1)) <= reach[3];
            if (!is_inside) return error.OutOfReach;
        };
    }

    /// Edges that are added in another order may round a byte in another way.
    fn expect_same(
        system: *StripsSystem,
        canvas: *const Canvas,
        other: *const strips.Result,
    ) !void {
        var again: Canvas = undefined;
        try system.put_together(other, &again);
        for (canvas, &again) |*row, *other_row| for (row, other_row) |one, two| {
            if (@max(one, two) - @min(one, two) > 1) return error.PiecesDiffer;
        };
    }

    fn put_together(system: *StripsSystem, result: *const strips.Result, canvas: *Canvas) !void {
        var taken: [height_max][width_max]bool = @splat(@splat(false));
        canvas.* = @splat(@splat(0));
        if (result.height > strips.rows) system.situations.getPtr(.two_bands).* += 1;
        for (result.strips) |strip| {
            if (strip.width == 0 or strip.height == 0) return error.EmptyStrip;
            if (strip.x + strip.width > system.options.width) return error.StripOutside;
            if (strip.y + strip.height > system.options.height) return error.StripOutside;
            const source_width = if (strip.is_even) 1 else strip.width;
            if (strip.sheet[0] + source_width > result.width) return error.StripOutOfTheSheet;
            if (strip.sheet[1] + strip.height > result.height) return error.StripOutOfTheSheet;
            if (strip.is_even and strip.width > 16) {
                system.situations.getPtr(.long_even_strip).* += 1;
            }
            for (0..strip.height) |row| for (0..strip.width) |column| {
                const cell = &taken[strip.y + row][strip.x + column];
                // Painted twice, what is half covered would be darker.
                if (cell.*) return error.StripsOverlap;
                cell.* = true;
                const source = strip.sheet[0] + if (strip.is_even) 0 else column;
                const start = (strip.sheet[1] + row) * strips.sheet_width;
                canvas[strip.y + row][strip.x + column] = result.pixels[start + source];
            };
        }
    }
};

/// A line as somebody sees it who takes no pieces.
const Around = struct {
    outline: *const strips.Outline,

    const Sink = struct {
        raster: *strips.Raster,
        width: u32,
        height: u32,

        pub fn line(sink: *Sink, from: anytype, to: @TypeOf(from)) void {
            sink.raster.line(from, to);
        }
    };

    pub fn trace(around: *const Around, raster: *strips.Raster) void {
        var sink: Sink = .{ .raster = raster, .width = raster.width, .height = raster.height };
        around.outline.follow(&sink);
    }
};

/// Knows how many times it was gone through.
const Counted = struct {
    outline: *const strips.Outline,
    count: *u32,

    pub fn trace(counted: *const Counted, raster: *strips.Raster) void {
        counted.count.* += 1;
        counted.outline.trace(raster);
    }
};

fn random_between(prng: *stdx.Prng, low: f32, high: f32) f32 {
    const part = @as(f32, @floatFromInt(prng.below(1 << 20))) / (1 << 20);
    return low + part * (high - low);
}

const Polygon = struct {
    corners: [corners_max]Point = undefined,
    count: u32,

    fn slice(polygon: *const Polygon) []const Point {
        return polygon.corners[0..polygon.count];
    }

    /// Of what is left after cutting it to a square, with its sign: one that goes around the other
    /// way counts against the others.
    fn area_inside(polygon: *const Polygon, corner: Point, side: f32) f32 {
        var points: [corners_max + 4]Point = undefined;
        @memcpy(points[0..polygon.count], polygon.slice());
        var count = polygon.count;
        for (0..2) |axis| for ([_]f32{ 1, -1 }) |sign| {
            const limit = if (sign > 0) corner[axis] else corner[axis] + side;
            var kept: [corners_max + 4]Point = undefined;
            var kept_count: u32 = 0;
            for (points[0..count], 0..) |point, index| {
                const next = points[(index + 1) % count];
                const from = sign * (point[axis] - limit);
                const to = sign * (next[axis] - limit);
                if (from >= 0) {
                    kept[kept_count] = point;
                    kept_count += 1;
                }
                if ((from >= 0) == (to >= 0)) continue;
                const part = from / (from - to);
                kept[kept_count] = .{
                    point[0] + part * (next[0] - point[0]),
                    point[1] + part * (next[1] - point[1]),
                };
                kept_count += 1;
            }
            points = kept;
            count = kept_count;
            if (count == 0) return 0;
        };
        var area: f32 = 0;
        for (points[0..count], 0..) |point, index| {
            const next = points[(index + 1) % count];
            // From the corner, or the sum would lose what matters far from zero.
            area += (point[0] - corner[0]) * (next[1] - corner[1]) -
                (next[0] - corner[0]) * (point[1] - corner[1]);
        }
        return area / 2;
    }
};

const Place = enum {
    /// Painted for sure.
    inside,
    /// Not painted for sure.
    outside,
    /// The same, and it would be painted if there were no dashes.
    between,
    /// Close to an edge, to an end or to a corner.
    near,
};

/// Goes along the line, one dash after the other.
fn place_by(points: []const Point, line: drawing.Line, at: Point) Place {
    const half = line.width / 2;
    // What an end and a corner may add to it.
    const cap_reach: f32 = if (line.cap == .square) half * std.math.sqrt2 else half;
    const join_reach: f32 = if (line.join == .miter) half * line.miter else half;
    const reach = @max(cap_reach, join_reach) + 1;
    var is_inside = false;
    var is_near = false;
    var is_beside = false;
    var phase: f32 = 0;
    var index: u32 = 0;
    if (line.dashes.len > 0) {
        phase = @mod(line.dash_offset, line.dashes[0] + line.dashes[1]);
        if (phase >= line.dashes[0]) {
            phase -= line.dashes[0];
            index = 1;
        }
    }
    if (points.len == 1) return if (distance(points[0], at) > reach) .outside else .near;
    for (points[0 .. points.len - 1], points[1..]) |from, to| {
        const length = distance(from, to);
        if (length == 0) continue;
        if (is_in_box(from, to, half - 1, at)) is_beside = true;
        var done: f32 = 0;
        while (done < length) {
            const left = if (line.dashes.len > 0) line.dashes[index] - phase else length;
            const step = @min(left, length - done);
            if (index == 0) {
                const a = between(from, to, done / length);
                const b = between(from, to, (done + step) / length);
                if (is_in_box(a, b, half - 1, at)) is_inside = true;
                if (distance_to_piece(a, b, at) <= reach) is_near = true;
            }
            done += step;
            if (step < left) {
                phase += step;
            } else if (line.dashes.len > 0) {
                phase = 0;
                index = 1 - index;
                // A dash without length is a dot, also where the line ends.
                const dot = between(from, to, done / length);
                if (distance(dot, at) <= reach) is_near = true;
            }
        }
    }
    if (is_inside) return .inside;
    if (is_near) return .near;
    return if (is_beside) .between else .outside;
}

fn distance(a: Point, b: Point) f32 {
    return std.math.hypot(a[0] - b[0], a[1] - b[1]);
}

fn between(from: Point, to: Point, part: f32) Point {
    return .{ from[0] + part * (to[0] - from[0]), from[1] + part * (to[1] - from[1]) };
}

fn part_along(from: Point, to: Point, at: Point) f32 {
    const along: Point = .{ to[0] - from[0], to[1] - from[1] };
    const size = along[0] * along[0] + along[1] * along[1];
    if (size == 0) return 0;
    return ((at[0] - from[0]) * along[0] + (at[1] - from[1]) * along[1]) / size;
}

fn distance_to_piece(from: Point, to: Point, at: Point) f32 {
    const part = std.math.clamp(part_along(from, to, at), 0, 1);
    return distance(between(from, to, part), at);
}

/// Beside a piece, closer than `half`, and a pixel away from both of its ends.
fn is_in_box(from: Point, to: Point, half: f32, at: Point) bool {
    const length = distance(from, to);
    if (length <= 2 or half <= 0) return false;
    const part = part_along(from, to, at);
    if (part * length < 1 or part * length > length - 1) return false;
    return distance(between(from, to, part), at) <= half;
}
