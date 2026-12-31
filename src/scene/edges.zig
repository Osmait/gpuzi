//! Turns an outline, or the line along it, into straight edges. What they close is what has to be
//! painted. Whoever takes them works out how much of each pixel that is: `svg_draw.zig` for icons
//! and `strips.zig` for what an app draws.

const std = @import("std");
const stdx = @import("stdx");
const path = @import("svg_path.zig");
const Matrix = path.Matrix;
const Point = path.Point;
const Straight = @import("straight.zig").Straight;
const assert = stdx.assert;

/// How an open line ends.
pub const Cap = enum(u32) { butt, round, square };
/// What fills the outside of a corner.
pub const Join = enum(u32) { miter, round, bevel };

pub const Line = struct {
    width: f32,
    cap: Cap = .butt,
    join: Join = .miter,
    /// A corner sharper than this many times the width is cut.
    miter: f32 = 4,
    /// Where in the dashes it starts.
    offset: f32 = 0,
    /// The length of each one, as the bits of a float: drawn, not drawn, and so on.
    dashes: []const u32 = &.{},
};

/// A line that asks for more dashes than this goes on without them, or a tiny one along a huge line
/// would never end.
const cuts_max = 16_384;

/// Puts each point on the nearest of 256 places across and down a pixel, and counts from a corner
/// on a whole pixel. A shape that moved by whole pixels then has the same points, and not almost.
pub const Grid = struct {
    /// How many pixels a unit has, where lines have their width.
    scale: f32,
    /// In pixels.
    corner: [2]f64 = .{ 0, 0 },

    const steps = 256;

    /// In pixels, before the corner is taken away.
    pub fn pixel(grid: Grid, point: Point) [2]f64 {
        // Not `@round`, which goes the other way on the other side of zero.
        return .{
            @floor(@as(f64, point.x) * grid.scale * steps + 0.5) / steps,
            @floor(@as(f64, point.y) * grid.scale * steps + 0.5) / steps,
        };
    }

    pub fn apply(grid: Grid, point: Point) Point {
        const place = grid.pixel(point);
        return .{
            .x = @floatCast((place[0] - grid.corner[0]) / grid.scale),
            .y = @floatCast((place[1] - grid.corner[1]) / grid.scale),
        };
    }
};

/// Reads the words of an outline: a verb, and then two floats for each of its points.
pub const Cursor = struct {
    words: []const u32,
    at: u32 = 0,

    pub fn verb(cursor: *Cursor) ?path.Verb {
        if (cursor.at == cursor.words.len) return null;
        return @fromBackingInt(cursor.next());
    }

    fn next(cursor: *Cursor) u32 {
        defer cursor.at += 1;
        return cursor.words[cursor.at];
    }

    pub fn point(cursor: *Cursor) Point {
        const x: f32 = @bitCast(cursor.next());
        return .{ .x = x, .y = @bitCast(cursor.next()) };
    }
};

/// `Sink` has a `line` that takes two points.
pub fn Edges(comptime Sink: type) type {
    return struct {
        sink: *Sink,
        /// From where lines have their width to what the sink wants.
        matrix: Matrix,
        /// From the numbers of the outline to where lines have their width.
        before: Matrix = .{},
        /// How far an edge may be from the curve that it stands for, as the sink measures.
        tolerance: f32,
        /// The sink shows nothing before zero nor after this, so dashes out of there are passed
        /// over. Null when all of them are wanted.
        seen: ?Point = null,
        /// Between `before` and `matrix`, for who wants the same shape wherever it is.
        grid: ?Grid = null,

        const Self = @This();

        /// To where lines have their width.
        fn placed(edges: *const Self, point: Point) Point {
            const place = edges.before.apply(point);
            return if (edges.grid) |grid| grid.apply(place) else place;
        }

        /// Along the outline. A part that was left open is closed.
        pub fn fill(edges: Self, outline: []const u32) void {
            var cursor: Cursor = .{ .words = outline };
            const both = edges.matrix.over(edges.before);
            var start: Point = undefined;
            var at: Point = undefined;
            while (cursor.at < outline.len) {
                const verb: path.Verb = @fromBackingInt(cursor.next());
                switch (verb) {
                    .move => {
                        // One that was left open is closed for this.
                        if (cursor.at > 1) edges.sink.line(at, start);
                        start = edges.in_sink(both, cursor.point());
                        at = start;
                    },
                    .line => {
                        const to = edges.in_sink(both, cursor.point());
                        edges.sink.line(at, to);
                        at = to;
                    },
                    .curve => {
                        const b = edges.in_sink(both, cursor.point());
                        const c = edges.in_sink(both, cursor.point());
                        const d = edges.in_sink(both, cursor.point());
                        const from = at;
                        const count = path.pieces(from, b, c, d, edges.tolerance);
                        for (1..count + 1) |index| {
                            const t = ratio(index, count);
                            const to = if (index == count) d else path.point_of(from, b, c, d, t);
                            edges.sink.line(at, to);
                            at = to;
                        }
                    },
                    .close => {
                        edges.sink.line(at, start);
                        at = start;
                    },
                }
            }
            edges.sink.line(at, start);
        }

        /// `both` is one matrix over the other, for when there is no grid between them.
        fn in_sink(edges: *const Self, both: Matrix, point: Point) Point {
            if (edges.grid == null) return both.apply(point);
            return edges.matrix.apply(edges.placed(point));
        }

        /// Along both sides of the outline.
        pub fn follow(edges: Self, outline: []const u32, line: Line) void {
            const stretch = edges.matrix.stretch();
            const half = line.width / 2;
            const tolerance = edges.tolerance / 2;
            var drawn: Stroke = .{
                .edges = edges,
                .shape = line,
                .half = half,
                .stretch = stretch,
                .straight = .{
                    .tolerance = tolerance / stretch,
                    .bend = @min(1, tolerance / (half * stretch)),
                },
            };
            drawn.run(outline);
        }

        /// The line around an outline: a box along each piece, what joins it to the next, and what
        /// ends it. Each edge goes to the pen as it is found, and all together they are closed.
        const Stroke = struct {
            edges: Self,
            shape: Line,
            /// Half of its width.
            half: f32,
            /// How much larger the sink sees it.
            stretch: f32,
            /// The points that are not drawn yet, because they may be one line with the next ones.
            straight: Straight,
            at: Point = undefined,
            /// What is being drawn. Null between dashes.
            first: ?Start = null,
            /// The first dash, after its end: how it starts is only known when the outline ends, as
            /// one that is closed joins it with the last.
            opening: ?Start = null,
            is_fresh: bool = true,
            /// The same of the last piece, and how long it is.
            side: Point = undefined,
            length: f32 = undefined,
            has_moved: bool = false,
            dash: u32 = 0,
            dash_left: f32 = 0,
            /// How many times the line may still be cut.
            cuts_left: u32 = cuts_max,

            const Start = struct { at: Point, side: Point, length: f32, is_opening: bool };

            /// A straight piece that is cut into dashes. A long one needs more bits than a point
            /// has, or its dashes would be somewhere else.
            const Way = struct {
                from: Point,
                to: Point,
                length: f64,
                /// How much is left of it where it comes into sight, and where it goes out.
                left_near: f64,
                left_far: f64,

                fn of(stroke: *const Stroke, from: Point, to: Point) Way {
                    const length = std.math.hypot(@as(f64, to.x) - from.x, @as(f64, to.y) - from.y);
                    const part = stroke.seen_part(from, to);
                    return .{
                        .from = from,
                        .to = to,
                        .length = length,
                        .left_near = length * (1 - part[0]),
                        .left_far = length * (1 - part[1]),
                    };
                }

                fn point(way: *const Way, left: f64) Point {
                    if (left == 0) return way.to;
                    const part = left / way.length;
                    return .{
                        .x = @floatCast(way.to.x + (@as(f64, way.from.x) - way.to.x) * part),
                        .y = @floatCast(way.to.y + (@as(f64, way.from.y) - way.to.y) * part),
                    };
                }
            };

            /// From where to where something of a piece may be seen, from 0 to 1. Both are 1 when
            /// nothing is.
            fn seen_part(stroke: *const Stroke, from: Point, to: Point) [2]f64 {
                const seen = stroke.edges.seen orelse return .{ 0, 1 };
                // As far as the corner of a square end, and a pixel for what is rounded.
                const reach = stroke.half * stroke.stretch * std.math.sqrt2 + 1;
                const a = stroke.edges.matrix.apply(from);
                const b = stroke.edges.matrix.apply(to);
                var part = [2]f64{ 0, 1 };
                for ([_][3]f64{ .{ a.x, b.x, seen.x }, .{ a.y, b.y, seen.y } }) |axis| {
                    const first, const last, const size = axis;
                    const low = -reach - first;
                    const high = size + reach - first;
                    if (first == last) {
                        if (low > 0 or high < 0) return .{ 1, 1 };
                        continue;
                    }
                    const one = low / (last - first);
                    const other = high / (last - first);
                    part[0] = @max(part[0], @min(one, other));
                    part[1] = @min(part[1], @max(one, other));
                }
                return if (part[0] < part[1]) part else .{ 1, 1 };
            }

            /// The sink takes a line as the pieces that it is made of, and not as the edges around
            /// it. Each one is closed by itself, and they lie over each other.
            const has_pieces = @hasDecl(Sink, "piece");

            fn run(stroke: *Stroke, outline: []const u32) void {
                var cursor: Cursor = .{ .words = outline };
                var start: Point = undefined;
                var is_drawn = false;
                const join = stroke.shape.join;
                while (cursor.at < outline.len) {
                    const verb: path.Verb = @fromBackingInt(cursor.next());
                    if (verb != .line) stroke.finish_straight();
                    switch (verb) {
                        .move => {
                            if (is_drawn) stroke.end_part(start);
                            start = stroke.edges.placed(cursor.point());
                            stroke.at = start;
                            stroke.has_moved = false;
                            stroke.is_fresh = true;
                            stroke.begin_dashes();
                        },
                        .line => stroke.go_on(stroke.edges.placed(cursor.point())),
                        .curve => {
                            const b = stroke.edges.placed(cursor.point());
                            const c = stroke.edges.placed(cursor.point());
                            stroke.curve(b, c, stroke.edges.placed(cursor.point()));
                        },
                        .close => {
                            stroke.piece(start, join);
                            stroke.close(start);
                        },
                    }
                    is_drawn = verb != .move;
                }
                stroke.finish_straight();
                if (is_drawn) stroke.end_part(start);
            }

            fn go_on(stroke: *Stroke, to: Point) void {
                const join = stroke.shape.join;
                // Each dash is somewhere because of how long everything before it is.
                if (stroke.shape.dashes.len > 0) return stroke.piece(to, join);
                const straight = &stroke.straight;
                if (straight.is_empty) straight.start(stroke.at);
                if (straight.add(to)) return;
                stroke.piece(straight.to, join);
                straight.start(stroke.at);
                if (!straight.add(to)) stroke.piece(to, join);
            }

            fn finish_straight(stroke: *Stroke) void {
                if (stroke.straight.is_empty) return;
                stroke.piece(stroke.straight.to, stroke.shape.join);
                stroke.straight.is_empty = true;
            }

            fn end_part(stroke: *Stroke, start: Point) void {
                stroke.end();
                if (stroke.opening) |opening| stroke.finish(opening.at, opposite(opening.side));
                stroke.opening = null;
                // A line without any length is only its two ends.
                if (!stroke.has_moved) stroke.dot(start, .{ .x = 0, .y = stroke.half });
            }

            fn close(stroke: *Stroke, start: Point) void {
                const last = stroke.first orelse return;
                const first = if (last.is_opening) last else stroke.opening orelse return;
                const shortest = @min(stroke.length, first.length);
                stroke.joint(start, stroke.side, first.side, shortest, stroke.shape.join);
                if (!last.is_opening) stroke.finish(last.at, opposite(last.side));
                stroke.opening = null;
                stroke.first = null;
            }

            fn curve(stroke: *Stroke, b: Point, c: Point, d: Point) void {
                const a = stroke.at;
                const place = stroke.edges.matrix;
                const count = path.pieces(
                    place.apply(a),
                    place.apply(b),
                    place.apply(c),
                    place.apply(d),
                    stroke.edges.tolerance,
                );
                const join = stroke.shape.join;
                _ = stroke.turn(&.{ toward(a, b), toward(a, c), toward(a, d) }, join);
                for (1..count + 1) |index| {
                    const t = ratio(index, count);
                    const to = if (index == count) d else path.point_of(a, b, c, d, t);
                    stroke.piece(to, .round);
                }
                _ = stroke.turn(&.{ toward(c, d), toward(b, d), toward(a, d) }, .round);
            }

            /// To where a curve goes at one of its ends, which is not where its first or last
            /// piece does: how a corner is depends on it. It is the first of these that is long
            /// enough to say it. False when nothing is drawn here.
            fn turn(stroke: *Stroke, ways: []const Point, join: Join) bool {
                if (stroke.shape.dashes.len > 0) {
                    if (stroke.dash % 2 == 1 or stroke.dash_left <= 0) return false;
                }
                const half = stroke.half;
                for (ways) |long| {
                    const length = std.math.hypot(long.x, long.y);
                    if (!(length > half * 1e-3)) continue;
                    const side: Point = .{
                        .x = -long.y / length * half,
                        .y = long.x / length * half,
                    };
                    stroke.box(stroke.at, side, 0, join);
                    return true;
                }
                return false;
            }

            fn piece(stroke: *Stroke, to: Point, join: Join) void {
                const from = stroke.at;
                const length = path.distance(from, to);
                if (length == 0) return;
                stroke.has_moved = true;
                const half = stroke.half;
                const side: Point = .{
                    .x = (from.y - to.y) / length * half,
                    .y = (to.x - from.x) / length * half,
                };
                // The next piece starts from here, so nothing is lost.
                if (length < noise_between(from, to) and stroke.turns_to(side)) return;
                if (stroke.shape.dashes.len == 0) return stroke.box(to, side, length, join);
                stroke.dashed(.of(stroke, from, to), side, join);
            }

            /// Whether this is not more or less the way of what is before it.
            fn turns_to(stroke: *const Stroke, side: Point) bool {
                if (stroke.first == null) return false;
                const ahead = side.x * stroke.side.x + side.y * stroke.side.y;
                return ahead < 0.7 * stroke.half * stroke.half;
            }

            fn dashed(stroke: *Stroke, way: Way, side: Point, join: Join) void {
                // One of its ends left the numbers when it was placed, so none of it is seen.
                if (!std.math.isFinite(way.length)) {
                    stroke.at = way.to;
                    return;
                }
                var left = stroke.pass_over(&way, way.length);
                while (left > 0) {
                    while (stroke.dash_left <= 0 and stroke.cuts_left > 0) {
                        stroke.next_dash(side);
                        left = stroke.pass_over(&way, left);
                    }
                    if (stroke.cuts_left == 0) {
                        return stroke.box(way.to, side, @floatCast(left), join);
                    }
                    const step: f32 = @floatCast(@min(left, @as(f64, stroke.dash_left)));
                    left = if (left <= stroke.dash_left) 0 else left - step;
                    stroke.dash_left -= step;
                    const next = way.point(left);
                    if (stroke.dash % 2 == 0) {
                        stroke.box(next, side, step, join);
                    } else stroke.at = next;
                }
            }

            /// Goes on by whole rounds of dashes where nobody sees them, which leaves the dashes
            /// as they were. Only between two of them, so what is left out is closed by itself.
            /// Returns how much is left of the piece, which is never nothing.
            fn pass_over(stroke: *Stroke, way: *const Way, left: f64) f64 {
                assert(left > 0);
                // Without more cuts it is one line until its end.
                if (stroke.cuts_left == 0 or stroke.dash % 2 == 0) return left;
                assert(stroke.first == null);
                const goal = if (left > way.left_near)
                    way.left_near
                else if (left <= way.left_far) 0 else return left;
                var round: f64 = 0;
                for (stroke.shape.dashes) |dash| round += @as(f32, @bitCast(dash));
                // So long that its numbers do not tell one dash from the next.
                if (way.length * std.math.floatEps(f64) * 1_024 > round) return left;
                const rounds = @ceil((left - goal) / round) - 1;
                if (rounds < 1) return left;
                const rest = left - rounds * round;
                if (rest <= 0) return left;
                stroke.at = way.point(rest);
                return rest;
            }

            /// The dashes with even numbers are drawn, and the others are the room between them.
            fn next_dash(stroke: *Stroke, side: Point) void {
                stroke.cuts_left -= 1;
                stroke.is_fresh = stroke.is_fresh and stroke.first != null;
                if (stroke.first != null) {
                    stroke.end();
                } else if (stroke.dash % 2 == 0) {
                    stroke.dot(stroke.at, side);
                }
                const dashes = stroke.shape.dashes;
                stroke.dash = (stroke.dash + 1) % @as(u32, @intCast(dashes.len));
                stroke.dash_left = @bitCast(dashes[stroke.dash]);
            }

            fn begin_dashes(stroke: *Stroke) void {
                const dashes = stroke.shape.dashes;
                if (dashes.len == 0) return;
                var sum: f32 = 0;
                for (dashes) |dash| sum += @bitCast(dash);
                var offset = @mod(stroke.shape.offset, sum);
                stroke.dash = 0;
                for (dashes, 0..) |word, index| {
                    const dash: f32 = @bitCast(word);
                    stroke.dash = @intCast(index);
                    stroke.dash_left = @max(0, dash - offset);
                    // One without length is a dot, also when it is the first.
                    if (offset < dash or offset == 0) break;
                    offset -= dash;
                }
            }

            fn box(stroke: *Stroke, to: Point, side: Point, length: f32, join: Join) void {
                const at = stroke.at;
                if (stroke.first == null) {
                    stroke.first = .{
                        .at = at,
                        .side = side,
                        .length = length,
                        .is_opening = stroke.is_fresh,
                    };
                    stroke.is_fresh = false;
                } else {
                    stroke.joint(at, stroke.side, side, @min(stroke.length, length), join);
                }
                const other = opposite(side);
                if (has_pieces) {
                    stroke.fill(.{
                        plus(at, side),
                        plus(to, side),
                        plus(to, other),
                        plus(at, other),
                    });
                } else {
                    stroke.edge(plus(at, side), plus(to, side));
                    stroke.edge(plus(to, other), plus(at, other));
                }
                stroke.side = side;
                stroke.length = length;
                stroke.at = to;
            }

            fn end(stroke: *Stroke) void {
                const first = stroke.first orelse return;
                stroke.finish(stroke.at, stroke.side);
                if (first.is_opening) {
                    stroke.opening = first;
                } else {
                    stroke.finish(first.at, opposite(first.side));
                }
                stroke.first = null;
            }

            fn dot(stroke: *const Stroke, at: Point, side: Point) void {
                if (stroke.shape.cap == .butt) return;
                stroke.finish(at, side);
                stroke.finish(at, opposite(side));
            }

            /// From one side to the other, around the end.
            fn finish(stroke: *const Stroke, at: Point, side: Point) void {
                const last = plus(at, opposite(side));
                switch (stroke.shape.cap) {
                    // A piece is closed by itself.
                    .butt => if (!has_pieces) stroke.edge(plus(at, side), last),
                    .round => stroke.arc(at, side, opposite(side), std.math.pi),
                    .square => {
                        const ahead: Point = .{ .x = side.y, .y = -side.x };
                        const a = plus(plus(at, side), ahead);
                        const b = plus(last, ahead);
                        if (has_pieces) return stroke.fill(.{ plus(at, side), a, b, last });
                        stroke.edge(plus(at, side), a);
                        stroke.edge(a, b);
                        stroke.edge(b, last);
                    },
                }
            }

            /// Where a piece ends and the next one starts: on the outside of the turn as it was
            /// asked. `shortest` is the length of the shorter one of both pieces.
            fn joint(
                stroke: *const Stroke,
                at: Point,
                a: Point,
                b: Point,
                shortest: f32,
                join: Join,
            ) void {
                const across = a.x * b.y - a.y * b.x;
                // Both pieces are whole there, and only what is between them outside is missing.
                if (has_pieces) {
                    if (across >= 0) return stroke.corner(at, opposite(b), opposite(a), join);
                    return stroke.corner(at, a, b, join);
                }
                // Straight from one to the other takes away a triangle that both pieces cover. When
                // one is too short to cover it, that would leave a hole.
                const is_covered = @abs(across) <= stroke.half * shortest and
                    a.x * b.x + a.y * b.y >= 0;
                if (across >= 0) {
                    stroke.inside(plus(at, a), at, plus(at, b), is_covered);
                    stroke.corner(at, opposite(b), opposite(a), join);
                } else {
                    stroke.inside(plus(at, opposite(b)), at, plus(at, opposite(a)), is_covered);
                    stroke.corner(at, a, b, join);
                }
            }

            fn inside(stroke: *const Stroke, a: Point, at: Point, b: Point, is_short: bool) void {
                if (is_short) return stroke.edge(a, b);
                stroke.edge(a, at);
                stroke.edge(at, b);
            }

            fn corner(stroke: *const Stroke, at: Point, a: Point, b: Point, join: Join) void {
                const inner = a.x * b.x + a.y * b.y;
                const outer = a.x * b.y - a.y * b.x;
                const half = stroke.half;
                const grown = 1 + inner / (half * half);
                if (join == .round) {
                    // A line with many points hardly turns at each one. There a straight edge is
                    // as close to the arc as any edge is to its curve.
                    const least = 1 - stroke.edges.tolerance / (half * stroke.stretch);
                    if (least <= 0 or grown >= 2 * least * least) {
                        if (inner >= 0) return stroke.wedge(at, a, b);
                    }
                    return stroke.arc(at, a, b, @abs(std.math.atan2(outer, inner)));
                }
                const limit = stroke.shape.miter;
                if (join == .miter and 2 <= limit * limit * grown) {
                    const tip = plus(at, .{ .x = (a.x + b.x) / grown, .y = (a.y + b.y) / grown });
                    if (has_pieces) return stroke.fill(.{ at, plus(at, a), tip, plus(at, b) });
                    stroke.edge(plus(at, a), tip);
                    stroke.edge(tip, plus(at, b));
                } else stroke.wedge(at, a, b);
            }

            fn arc(stroke: *const Stroke, at: Point, a: Point, b: Point, angle: f32) void {
                const radius = stroke.half * stroke.stretch;
                const count = arc_edges(radius, stroke.edges.tolerance, angle);
                const sin = -@sin(angle / count);
                const cos = @cos(angle / count);
                var side = a;
                for (1..@intFromFloat(count)) |_| {
                    const next: Point = .{
                        .x = side.x * cos - side.y * sin,
                        .y = side.x * sin + side.y * cos,
                    };
                    stroke.wedge(at, side, next);
                    side = next;
                }
                stroke.wedge(at, side, b);
            }

            /// What is between two sides of the same place.
            fn wedge(stroke: *const Stroke, at: Point, a: Point, b: Point) void {
                if (has_pieces) return stroke.fill(.{ at, plus(at, a), plus(at, b), at });
                stroke.edge(plus(at, a), plus(at, b));
            }

            fn fill(stroke: *const Stroke, corners: [4]Point) void {
                const matrix = stroke.edges.matrix;
                var placed_corners: [4]Point = undefined;
                for (&placed_corners, corners) |*to, from| to.* = matrix.apply(from);
                stroke.edges.sink.piece(&placed_corners);
            }

            fn edge(stroke: *const Stroke, from: Point, to: Point) void {
                const matrix = stroke.edges.matrix;
                stroke.edges.sink.line(matrix.apply(from), matrix.apply(to));
            }
        };
    };
}

fn ratio(index: usize, count: u32) f32 {
    return @as(f32, @floatFromInt(index)) / @as(f32, @floatFromInt(count));
}

/// In how many edges a part of a circle is drawn.
pub fn arc_edges(radius: f32, tolerance: f32, angle: f32) f32 {
    const step = 2 * std.math.acos(1 - @min(1, tolerance / radius));
    return std.math.clamp(@ceil(angle / step), 1, 64);
}

fn plus(a: Point, b: Point) Point {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

/// What the last bits of two sums may leave between two points that are the same one, such as the
/// end of an arc of a whole turn and its start. It has a direction too, which nobody asked for.
fn noise_between(a: Point, b: Point) f32 {
    const far = @max(@abs(a.x), @abs(a.y), @abs(b.x), @abs(b.y));
    return far * 4 * std.math.floatEps(f32);
}

fn opposite(a: Point) Point {
    return .{ .x = -a.x, .y = -a.y };
}

/// From one to the other.
fn toward(from: Point, to: Point) Point {
    return .{ .x = to.x - from.x, .y = to.y - from.y };
}
