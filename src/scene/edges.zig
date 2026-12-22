//! Turns an outline, or the line along it, into straight edges. What they close is what has to be
//! painted. Whoever takes them works out how much of each pixel that is: `svg_draw.zig` for icons
//! and `strips.zig` for what an app draws.

const std = @import("std");
const path = @import("svg_path.zig");
const Matrix = path.Matrix;
const Point = path.Point;
const Straight = @import("straight.zig").Straight;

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

const pieces_max = 256;
/// A line that asks for more dashes than this goes on without them, or a tiny one along a huge line
/// would never end.
const cuts_max = 16_384;

/// Reads the words of an outline: a verb, and then two floats for each of its points.
const Cursor = struct {
    words: []const u32,
    at: u32 = 0,

    fn next(cursor: *Cursor) u32 {
        defer cursor.at += 1;
        return cursor.words[cursor.at];
    }

    fn point(cursor: *Cursor) Point {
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

        const Self = @This();

        /// Along the outline. A part that was left open is closed.
        pub fn fill(edges: Self, outline: []const u32) void {
            var cursor: Cursor = .{ .words = outline };
            const place = edges.matrix.over(edges.before);
            var start: Point = undefined;
            var at: Point = undefined;
            while (cursor.at < outline.len) {
                const verb: path.Verb = @fromBackingInt(cursor.next());
                switch (verb) {
                    .move => {
                        // One that was left open is closed for this.
                        if (cursor.at > 1) edges.sink.line(at, start);
                        start = place.apply(cursor.point());
                        at = start;
                    },
                    .line => {
                        const to = place.apply(cursor.point());
                        edges.sink.line(at, to);
                        at = to;
                    },
                    .curve => {
                        const b = place.apply(cursor.point());
                        const c = place.apply(cursor.point());
                        const d = place.apply(cursor.point());
                        const from = at;
                        const count = pieces(from, b, c, d, edges.tolerance);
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
                            start = stroke.edges.before.apply(cursor.point());
                            stroke.at = start;
                            stroke.has_moved = false;
                            stroke.is_fresh = true;
                            stroke.begin_dashes();
                        },
                        .line => stroke.go_on(stroke.edges.before.apply(cursor.point())),
                        .curve => {
                            const b = stroke.edges.before.apply(cursor.point());
                            const c = stroke.edges.before.apply(cursor.point());
                            stroke.curve(b, c, stroke.edges.before.apply(cursor.point()));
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
                if (stroke.opening) |opening| stroke.finish(opening.at, minus(opening.side));
                stroke.opening = null;
                // A line without any length is only its two ends.
                if (!stroke.has_moved) stroke.dot(start, .{ .x = 0, .y = stroke.half });
            }

            fn close(stroke: *Stroke, start: Point) void {
                const last = stroke.first orelse return;
                const first = if (last.is_opening) last else stroke.opening orelse return;
                const shortest = @min(stroke.length, first.length);
                stroke.joint(start, stroke.side, first.side, shortest, stroke.shape.join);
                if (!last.is_opening) stroke.finish(last.at, minus(last.side));
                stroke.opening = null;
                stroke.first = null;
            }

            fn curve(stroke: *Stroke, b: Point, c: Point, d: Point) void {
                const a = stroke.at;
                const place = stroke.edges.matrix;
                const count = pieces(
                    place.apply(a),
                    place.apply(b),
                    place.apply(c),
                    place.apply(d),
                    stroke.edges.tolerance,
                );
                for (1..count + 1) |index| {
                    const t = ratio(index, count);
                    const to = if (index == count) d else path.point_of(a, b, c, d, t);
                    stroke.piece(to, if (index == 1) stroke.shape.join else .round);
                }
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
                if (stroke.shape.dashes.len == 0) return stroke.box(to, side, length, join);
                var left = length;
                while (left > 0) {
                    while (stroke.dash_left <= 0 and stroke.cuts_left > 0) stroke.next_dash(side);
                    if (stroke.cuts_left == 0) return stroke.box(to, side, left, join);
                    const step = @min(left, stroke.dash_left);
                    left -= step;
                    stroke.dash_left -= step;
                    const next = if (left == 0) to else path.between(to, from, left / length);
                    if (stroke.dash % 2 == 0) {
                        stroke.box(next, side, step, join);
                    } else stroke.at = next;
                }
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
                stroke.edge(plus(at, side), plus(to, side));
                stroke.edge(plus(to, minus(side)), plus(at, minus(side)));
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
                    stroke.finish(first.at, minus(first.side));
                }
                stroke.first = null;
            }

            fn dot(stroke: *const Stroke, at: Point, side: Point) void {
                if (stroke.shape.cap == .butt) return;
                stroke.finish(at, side);
                stroke.finish(at, minus(side));
            }

            /// From one side to the other, around the end.
            fn finish(stroke: *const Stroke, at: Point, side: Point) void {
                const last = plus(at, minus(side));
                switch (stroke.shape.cap) {
                    .butt => stroke.edge(plus(at, side), last),
                    .round => stroke.arc(at, side, minus(side), std.math.pi),
                    .square => {
                        const ahead: Point = .{ .x = side.y, .y = -side.x };
                        const a = plus(plus(at, side), ahead);
                        const b = plus(last, ahead);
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
                // Straight from one to the other takes away a triangle that both pieces cover. When
                // one is too short to cover it, that would leave a hole.
                const is_covered = @abs(across) <= stroke.half * shortest and
                    a.x * b.x + a.y * b.y >= 0;
                if (across >= 0) {
                    stroke.inside(plus(at, a), at, plus(at, b), is_covered);
                    stroke.corner(at, minus(b), minus(a), join);
                } else {
                    stroke.inside(plus(at, minus(b)), at, plus(at, minus(a)), is_covered);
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
                        if (inner >= 0) return stroke.edge(plus(at, a), plus(at, b));
                    }
                    return stroke.arc(at, a, b, @abs(std.math.atan2(outer, inner)));
                }
                const limit = stroke.shape.miter;
                if (join == .miter and 2 <= limit * limit * grown) {
                    const tip = plus(at, .{ .x = (a.x + b.x) / grown, .y = (a.y + b.y) / grown });
                    stroke.edge(plus(at, a), tip);
                    stroke.edge(tip, plus(at, b));
                } else {
                    stroke.edge(plus(at, a), plus(at, b));
                }
            }

            fn arc(stroke: *const Stroke, at: Point, a: Point, b: Point, angle: f32) void {
                const radius = stroke.half * stroke.stretch;
                const step = 2 * std.math.acos(1 - @min(1, stroke.edges.tolerance / radius));
                const count = std.math.clamp(@ceil(angle / step), 1, 64);
                const sin = -@sin(angle / count);
                const cos = @cos(angle / count);
                var side = a;
                for (1..@intFromFloat(count)) |_| {
                    const next: Point = .{
                        .x = side.x * cos - side.y * sin,
                        .y = side.x * sin + side.y * cos,
                    };
                    stroke.edge(plus(at, side), plus(at, next));
                    side = next;
                }
                stroke.edge(plus(at, side), plus(at, b));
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

/// In how many lines a curve is drawn, from how far its points pull it.
fn pieces(a: Point, b: Point, c: Point, d: Point, tolerance: f32) u32 {
    const first = std.math.hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y);
    const second = std.math.hypot(b.x - 2 * c.x + d.x, b.y - 2 * c.y + d.y);
    const count = @sqrt(@max(first, second) * 6 / (8 * tolerance));
    return @intFromFloat(std.math.clamp(@ceil(count), 1, pieces_max));
}

fn plus(a: Point, b: Point) Point {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

fn minus(a: Point) Point {
    return .{ .x = -a.x, .y = -a.y };
}
