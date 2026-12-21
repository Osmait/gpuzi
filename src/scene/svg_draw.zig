//! Draws the shapes that `svg_read.zig` wrote, at any size. It goes down the picture in strips of a
//! few rows, and draws every shape in each one, so that what it needs depends on the width and not
//! on the drawing. Nothing here can fail: whatever could was refused while reading.

const std = @import("std");
const stdx = @import("stdx");
const path = @import("svg_path.zig");
const read_zig = @import("svg_read.zig");
const style_zig = @import("svg_style.zig");
const assert = stdx.assert;
const Matrix = path.Matrix;
const Point = path.Point;

pub const rows = 4;

/// In how many parts a pixel is measured, along each side. What one edge covers is exact in any
/// number of them. But of two edges only the sum is known, and in one whole pixel a thin frame that
/// is even inside and odd on its line would look full.
const parts_per_side = 4;

/// For each pixel of a strip: how much of each part is covered, and in each layer its color and how
/// much of it the group lets through.
const words_per_part = parts_per_side * parts_per_side +
    read_zig.layers_max + read_zig.layers_max / 4;

pub fn room_size(width: u32) usize {
    return @as(usize, width) * rows * words_per_part;
}

/// How far, in parts of a pixel, a line may be from the curve that it stands for: a tenth of one.
const tolerance = 0.1 * parts_per_side;
const pieces_max = 256;

/// `pixels` ends up as red, green, blue and alpha, multiplied by their alpha.
pub fn draw(words: []const u32, room: []u32, pixels: []u8, width: u32, height: u32) void {
    assert(width > 0 and height > 0);
    assert(room.len >= room_size(width));
    assert(pixels.len == @as(usize, width) * height * 4);
    @memset(pixels, 0);
    const strip = @as(usize, width) * rows;
    const sums_size = strip * parts_per_side * parts_per_side;
    const layers_size = strip * read_zig.layers_max;
    var canvas: Canvas = .{
        .width = width,
        .height = height,
        .sums = @ptrCast(room[0..sums_size]),
        .layers = std.mem.sliceAsBytes(room[sums_size..][0..layers_size]),
        .masks = std.mem.sliceAsBytes(room[sums_size + layers_size ..][0..strip]),
    };
    var top: u32 = 0;
    while (top < height) : (top += rows) {
        canvas.top = top;
        canvas.row_count = @min(rows, height - top);
        canvas.base = pixels[@as(usize, top) * width * 4 ..][0 .. canvas.row_count * width * 4];
        canvas.draw_strip(words);
    }
}

const Cursor = struct {
    words: []const u32,
    at: u32 = 0,

    fn next(cursor: *Cursor) u32 {
        defer cursor.at += 1;
        return cursor.words[cursor.at];
    }

    fn float(cursor: *Cursor) f32 {
        return @bitCast(cursor.next());
    }

    fn point(cursor: *Cursor) Point {
        const x = cursor.float();
        return .{ .x = x, .y = cursor.float() };
    }

    fn take(cursor: *Cursor, count: u32) []const u32 {
        defer cursor.at += count;
        return cursor.words[cursor.at..][0..count];
    }

    fn matrix(cursor: *Cursor) Matrix {
        var numbers: [6]f32 = undefined;
        for (&numbers) |*number| number.* = cursor.float();
        return .{
            .a = numbers[0],
            .b = numbers[1],
            .c = numbers[2],
            .d = numbers[3],
            .e = numbers[4],
            .f = numbers[5],
        };
    }
};

const Canvas = struct {
    width: u32,
    height: u32,
    top: u32 = 0,
    row_count: u32 = 0,
    sums: []f32,
    layers: []u8,
    masks: []u8,
    /// The strip in the picture itself.
    base: []u8 = undefined,
    depth: u32 = 0,
    groups: [read_zig.layers_max]Group = undefined,
    /// The shapes of now cut the last group instead of being seen.
    is_clipping: bool = false,

    const Group = struct { opacity: f32, has_clip: bool };

    fn draw_strip(canvas: *Canvas, words: []const u32) void {
        var cursor: Cursor = .{ .words = words, .at = 2 };
        while (true) {
            const operation: read_zig.Operation = @fromBackingInt(cursor.next());
            switch (operation) {
                .group => canvas.begin(.{
                    .opacity = cursor.float(),
                    .has_clip = cursor.next() != 0,
                }),
                .clipped => canvas.is_clipping = false,
                .close => canvas.close(),
                .shape => {
                    const size = cursor.next();
                    canvas.draw_shape(cursor.take(size));
                },
                .end => break,
            }
        }
        assert(canvas.depth == 0 and !canvas.is_clipping);
    }

    /// The pixels of a layer in this strip. The one with number zero is the picture.
    fn layer(canvas: *Canvas, depth: u32) []u8 {
        if (depth == 0) return canvas.base;
        const strip = @as(usize, canvas.width) * rows * 4;
        return canvas.layers[strip * (depth - 1) ..][0..canvas.base.len];
    }

    fn mask(canvas: *Canvas) []u8 {
        const strip = @as(usize, canvas.width) * rows;
        return canvas.masks[strip * (canvas.depth - 1) ..][0 .. canvas.base.len / 4];
    }

    fn begin(canvas: *Canvas, group: Group) void {
        canvas.groups[canvas.depth] = group;
        canvas.depth += 1;
        @memset(canvas.layer(canvas.depth), 0);
        if (group.has_clip) @memset(canvas.mask(), 0);
        canvas.is_clipping = group.has_clip;
    }

    fn close(canvas: *Canvas) void {
        const group = canvas.groups[canvas.depth - 1];
        const over = canvas.layer(canvas.depth);
        const under = canvas.layer(canvas.depth - 1);
        const cut = canvas.mask();
        for (0..under.len / 4) |index| {
            const pixel = over[index * 4 ..][0..4];
            if (pixel[3] == 0) continue;
            var part = group.opacity;
            if (group.has_clip) part *= to_float(cut[index]) / 255;
            const left = 1 - to_float(pixel[3]) / 255 * part;
            for (under[index * 4 ..][0..4], pixel) |*channel, value| {
                channel.* = to_byte(to_float(value) * part + to_float(channel.*) * left);
            }
        }
        canvas.depth -= 1;
    }

    fn draw_shape(canvas: *Canvas, words: []const u32) void {
        var cursor: Cursor = .{ .words = words };
        const first = cursor.point();
        const last = cursor.point();
        const wide: f32 = @floatFromInt(canvas.width);
        const tall: f32 = @floatFromInt(canvas.height);
        const top: f32 = @floatFromInt(canvas.top);
        const bottom: f32 = @floatFromInt(canvas.top + canvas.row_count);
        if (last.y * tall <= top or first.y * tall >= bottom) return;
        if (last.x <= 0 or first.x >= 1) return;
        const placed: Matrix = .{
            .a = wide * parts_per_side,
            .d = tall * parts_per_side,
            .f = -top * parts_per_side,
        };
        const matrix = placed.over(cursor.matrix());
        const flags: read_zig.Flags = @bitCast(cursor.next());
        const outline_size = cursor.next();
        const outline = cursor.take(outline_size);
        const fill: Brush = .from(&cursor);
        const line: Brush = .from(&cursor);
        const area: Area = .{
            .left = @intFromFloat(std.math.clamp(@floor(first.x * wide), 0, wide)),
            .right = @intFromFloat(std.math.clamp(@ceil(last.x * wide), 0, wide)),
        };
        const pen: Pen = .{
            .sums = canvas.sums,
            .width = canvas.width * parts_per_side,
            .row_count = canvas.row_count * parts_per_side,
            .matrix = matrix,
        };
        const turns = [2]bool{ flags.stroke_is_first, !flags.stroke_is_first };
        for (turns) |is_line| {
            const brush = if (is_line) line else fill;
            if (brush == .none) continue;
            @memset(pen.sums[0 .. @as(usize, pen.width) * pen.row_count], 0);
            if (is_line) {
                var stroke: Stroke = .{ .pen = pen, .shape = .from(cursor) };
                stroke.run(outline);
            } else {
                pen.fill(outline);
            }
            const is_evenodd = !is_line and flags.rule == .evenodd;
            canvas.paint(&brush, area, is_evenodd);
        }
    }

    const Area = struct { left: u32, right: u32 };

    fn paint(canvas: *Canvas, brush: *const Brush, area: Area, is_evenodd: bool) void {
        const stride = @as(usize, canvas.width) * parts_per_side;
        for (0..canvas.row_count) |row| {
            const start = row * parts_per_side * stride;
            const sums = canvas.sums[start..][0 .. parts_per_side * stride];
            var totals: [parts_per_side]f32 = @splat(0);
            for (area.left..area.right) |x| {
                var covered: f32 = 0;
                for (&totals, 0..) |*total, part| {
                    for (sums[part * stride + x * parts_per_side ..][0..parts_per_side]) |sum| {
                        total.* += sum;
                        covered += coverage(total.*, is_evenodd);
                    }
                }
                covered /= parts_per_side * parts_per_side;
                // Less than half of the smallest step of a color.
                if (covered < 1.0 / 512.0) continue;
                canvas.paint_pixel(brush, x, row, covered);
            }
        }
    }

    fn paint_pixel(canvas: *Canvas, brush: *const Brush, x: usize, row: usize, covered: f32) void {
        const index = row * canvas.width + x;
        if (canvas.is_clipping) {
            const cut = &canvas.mask()[index];
            const before = to_float(cut.*);
            cut.* = to_byte(before + (255 - before) * covered);
            return;
        }
        const color = brush.at(.{
            .x = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(canvas.width)),
            .y = (@as(f32, @floatFromInt(canvas.top + row)) + 0.5) /
                @as(f32, @floatFromInt(canvas.height)),
        });
        const alpha = color[3] / 255 * covered;
        const pixel = canvas.layer(canvas.depth)[index * 4 ..][0..4];
        for (pixel[0..3], color[0..3]) |*channel, value| {
            channel.* = to_byte(value * alpha + to_float(channel.*) * (1 - alpha));
        }
        pixel[3] = to_byte(255 * alpha + to_float(pixel[3]) * (1 - alpha));
    }
};

fn coverage(sum: f32, is_evenodd: bool) f32 {
    const size = @abs(sum);
    if (!is_evenodd) return @min(size, 1);
    const part = @mod(size, 2);
    return if (part > 1) 2 - part else part;
}

fn to_float(byte: u8) f32 {
    return @floatFromInt(byte);
}

fn to_byte(value: f32) u8 {
    return @intFromFloat(@min(255, value + 0.5));
}

/// What a shape is painted with.
const Brush = union(enum) {
    none,
    color: [4]f32,
    linear: struct { spread: read_zig.Spread, along: [3]f32, stops: []const u32 },
    radial: struct {
        spread: read_zig.Spread,
        matrix: Matrix,
        focus: Point,
        inner: f32,
        stops: []const u32,
    },

    fn from(cursor: *Cursor) Brush {
        const kind: read_zig.PaintKind = @fromBackingInt(cursor.next());
        switch (kind) {
            .none => return .none,
            .color => return .{ .color = color_of(cursor.next()) },
            .linear => {
                const spread: read_zig.Spread = @fromBackingInt(cursor.next());
                const along = [3]f32{ cursor.float(), cursor.float(), cursor.float() };
                const count = cursor.next();
                const stops = cursor.take(2 * count);
                return .{ .linear = .{ .spread = spread, .along = along, .stops = stops } };
            },
            .radial => {
                const spread: read_zig.Spread = @fromBackingInt(cursor.next());
                const matrix = cursor.matrix();
                const focus = cursor.point();
                const inner = cursor.float();
                const count = cursor.next();
                return .{ .radial = .{
                    .spread = spread,
                    .matrix = matrix,
                    .focus = focus,
                    .inner = inner,
                    .stops = cursor.take(2 * count),
                } };
            },
        }
    }

    /// At a place of the drawing, whose sides are one. From 0 to 255, not multiplied.
    fn at(brush: *const Brush, place: Point) [4]f32 {
        switch (brush.*) {
            .none => unreachable,
            .color => |color| return color,
            .linear => |linear| {
                const along = linear.along;
                const t = along[0] * place.x + along[1] * place.y + along[2];
                return color_at(linear.stops, folded(t, linear.spread));
            },
            .radial => |radial| {
                const point = radial.matrix.apply(place);
                const t = along_circles(point, radial.focus, radial.inner);
                return color_at(radial.stops, folded(t, radial.spread));
            },
        }
    }
};

/// How far a place is between the inner circle and the one of radius one.
fn along_circles(place: Point, focus: Point, inner: f32) f32 {
    const x = place.x - focus.x;
    const y = place.y - focus.y;
    const grown = 1 - inner;
    // Below zero, because the inner circle is inside of the other.
    const a = focus.x * focus.x + focus.y * focus.y - grown * grown;
    const b = -(x * focus.x + y * focus.y) + inner * grown;
    const c = x * x + y * y - inner * inner;
    if (a >= 0) return 1;
    return (b - @sqrt(@max(0, b * b - a * c))) / a;
}

fn folded(t: f32, spread: read_zig.Spread) f32 {
    if (!std.math.isFinite(t)) return 1;
    return switch (spread) {
        .pad => std.math.clamp(t, 0, 1),
        .repeat => t - @floor(t),
        .reflect => 1 - @abs(@mod(t, 2) - 1),
    };
}

fn color_at(stops: []const u32, t: f32) [4]f32 {
    var before: f32 = @bitCast(stops[0]);
    if (t < before) return color_of(stops[1]);
    var index: usize = 2;
    while (index < stops.len) : (index += 2) {
        const offset: f32 = @bitCast(stops[index]);
        if (t < offset) {
            const from = color_of(stops[index - 1]);
            const to = color_of(stops[index + 1]);
            const part = (t - before) / (offset - before);
            var color: [4]f32 = undefined;
            for (&color, from, to) |*channel, a, b| channel.* = a + (b - a) * part;
            return color;
        }
        before = offset;
    }
    return color_of(stops[stops.len - 1]);
}

fn color_of(word: u32) [4]f32 {
    const color: style_zig.Color = @bitCast(word);
    return .{ to_float(color[0]), to_float(color[1]), to_float(color[2]), to_float(color[3]) };
}

/// Adds up how much each line covers of the parts to its right. Once an outline is closed, the sum
/// along a row says how much of each one is inside.
const Pen = struct {
    sums: []f32,
    width: u32,
    row_count: u32,
    /// From the numbers of the outline to the parts of the strip.
    matrix: Matrix,

    fn fill(pen: *const Pen, outline: []const u32) void {
        var cursor: Cursor = .{ .words = outline };
        var start: Point = undefined;
        var at: Point = undefined;
        while (cursor.at < outline.len) {
            const verb: path.Verb = @fromBackingInt(cursor.next());
            switch (verb) {
                .move => {
                    // One that was left open is closed for this.
                    if (cursor.at > 1) pen.line(at, start);
                    start = pen.matrix.apply(cursor.point());
                    at = start;
                },
                .line => {
                    const to = pen.matrix.apply(cursor.point());
                    pen.line(at, to);
                    at = to;
                },
                .curve => {
                    const b = pen.matrix.apply(cursor.point());
                    const c = pen.matrix.apply(cursor.point());
                    const d = pen.matrix.apply(cursor.point());
                    const from = at;
                    const count = pieces(from, b, c, d);
                    for (1..count + 1) |index| {
                        const t = ratio(index, count);
                        const to = if (index == count) d else path.point_of(from, b, c, d, t);
                        pen.line(at, to);
                        at = to;
                    }
                },
                .close => {
                    pen.line(at, start);
                    at = start;
                },
            }
        }
        pen.line(at, start);
    }

    fn line(pen: *const Pen, from: Point, to: Point) void {
        if (from.y == to.y) return;
        const is_down = from.y < to.y;
        const a, const b = if (is_down) .{ from, to } else .{ to, from };
        const sign: f32 = if (is_down) 1 else -1;
        const low: f32 = @floatFromInt(pen.row_count);
        if (b.y <= 0 or a.y >= low) return;
        const slope = (b.x - a.x) / (b.y - a.y);
        const top = @max(a.y, 0);
        const bottom = @min(b.y, low);
        var y = top;
        var row: u32 = @intFromFloat(top);
        while (row < pen.row_count and y < bottom) : (row += 1) {
            const next = @min(bottom, @as(f32, @floatFromInt(row + 1)));
            // From the nearer end, so that a long line is where it should be when it ends.
            const first = std.math.clamp(a.x + (y - a.y) * slope, @min(a.x, b.x), @max(a.x, b.x));
            const last = std.math.clamp(a.x + (next - a.y) * slope, @min(a.x, b.x), @max(a.x, b.x));
            pen.in_row(row, @min(first, last), @max(first, last), (next - y) * sign);
            y = next;
        }
    }

    /// A line that goes from `left` to `right` while it goes down `down` of a row.
    fn in_row(pen: *const Pen, row: u32, left: f32, right: f32, down: f32) void {
        const wide: f32 = @floatFromInt(pen.width);
        const sums = pen.sums[@as(usize, row) * pen.width ..][0..pen.width];
        if (left >= wide) return;
        if (right <= 0) {
            sums[0] += down;
            return;
        }
        var from = left;
        var to = right;
        var rest = down;
        if (left < 0) {
            const outside = down * -left / (right - left);
            sums[0] += outside;
            rest -= outside;
            from = 0;
        }
        if (right > wide) {
            rest -= down * (right - wide) / (right - left);
            to = wide;
        }
        const first: u32 = @intFromFloat(from);
        if (first >= pen.width) return;
        const cell: f32 = @floatFromInt(first);
        if (to <= cell + 1) {
            const inside = 1 - ((from + to) / 2 - cell);
            sums[first] += rest * inside;
            if (first + 1 < pen.width) sums[first + 1] += rest * (1 - inside);
            return;
        }
        // Through several parts: each one takes its part of the way down, and passes on to the
        // next what it does not cover itself.
        const per_part = rest / (to - from);
        var x = from;
        var index = first;
        while (index < pen.width and x < to) : (index += 1) {
            const start: f32 = @floatFromInt(index);
            const end = @min(to, start + 1);
            const share = per_part * (end - x);
            const inside = 1 - ((x + end) / 2 - start);
            sums[index] += share * inside;
            if (index + 1 < pen.width) sums[index + 1] += share * (1 - inside);
            x = end;
        }
    }
};

fn ratio(index: usize, count: u32) f32 {
    return @as(f32, @floatFromInt(index)) / @as(f32, @floatFromInt(count));
}

/// In how many lines a curve is drawn, from how far its points pull it.
fn pieces(a: Point, b: Point, c: Point, d: Point) u32 {
    const first = std.math.hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y);
    const second = std.math.hypot(b.x - 2 * c.x + d.x, b.y - 2 * c.y + d.y);
    const count = @sqrt(@max(first, second) * 6 / (8 * tolerance));
    return @intFromFloat(std.math.clamp(@ceil(count), 1, pieces_max));
}

/// Draws the line around an outline: a box along each piece, what joins it to the next, and what
/// ends it. Each edge goes to the pen as it is found, and all together they are closed.
const Stroke = struct {
    pen: Pen,
    shape: Shape,
    at: Point = undefined,
    /// What is being drawn. Null between dashes.
    first: ?Start = null,
    /// The first dash, after its end: how it starts is not known until the outline ends, because
    /// one that is closed joins it with the last.
    opening: ?Start = null,
    is_fresh: bool = true,
    /// The same of the last piece.
    side: Point = undefined,
    has_moved: bool = false,
    dash: u32 = 0,
    dash_left: f32 = 0,

    const Start = struct { at: Point, side: Point, is_opening: bool };

    const Shape = struct {
        half: f32,
        cap: style_zig.Cap,
        join: style_zig.Join,
        miter: f32,
        offset: f32,
        dashes: []const u32,

        fn from(words: Cursor) Shape {
            var cursor = words;
            const half = cursor.float() / 2;
            const cap: style_zig.Cap = @fromBackingInt(cursor.next());
            const join: style_zig.Join = @fromBackingInt(cursor.next());
            const miter = cursor.float();
            const offset = cursor.float();
            const count = cursor.next();
            return .{
                .half = half,
                .cap = cap,
                .join = join,
                .miter = miter,
                .offset = offset,
                .dashes = cursor.take(count),
            };
        }
    };

    fn run(stroke: *Stroke, outline: []const u32) void {
        var cursor: Cursor = .{ .words = outline };
        var start: Point = undefined;
        var is_drawn = false;
        const join = stroke.shape.join;
        while (cursor.at < outline.len) {
            const verb: path.Verb = @fromBackingInt(cursor.next());
            switch (verb) {
                .move => {
                    if (is_drawn) stroke.end_part(start);
                    start = cursor.point();
                    stroke.at = start;
                    stroke.has_moved = false;
                    stroke.is_fresh = true;
                    stroke.begin_dashes();
                },
                .line => stroke.piece(cursor.point(), join),
                .curve => {
                    const b = cursor.point();
                    const c = cursor.point();
                    stroke.curve(b, c, cursor.point());
                },
                .close => {
                    stroke.piece(start, join);
                    stroke.close(start);
                },
            }
            is_drawn = verb != .move;
        }
        if (is_drawn) stroke.end_part(start);
    }

    fn end_part(stroke: *Stroke, start: Point) void {
        stroke.end();
        if (stroke.opening) |opening| stroke.finish(opening.at, minus(opening.side));
        stroke.opening = null;
        // A line without any length is only its two ends.
        if (!stroke.has_moved) stroke.dot(start, .{ .x = 0, .y = stroke.shape.half });
    }

    fn close(stroke: *Stroke, start: Point) void {
        const last = stroke.first orelse return;
        const first = if (last.is_opening) last else stroke.opening orelse return;
        stroke.joint(start, stroke.side, first.side, stroke.shape.join);
        if (!last.is_opening) stroke.finish(last.at, minus(last.side));
        stroke.opening = null;
        stroke.first = null;
    }

    fn curve(stroke: *Stroke, b: Point, c: Point, d: Point) void {
        const a = stroke.at;
        const place = stroke.pen.matrix;
        const count = pieces(place.apply(a), place.apply(b), place.apply(c), place.apply(d));
        for (1..count + 1) |index| {
            const to = if (index == count) d else path.point_of(a, b, c, d, ratio(index, count));
            stroke.piece(to, if (index == 1) stroke.shape.join else .round);
        }
    }

    fn piece(stroke: *Stroke, to: Point, join: style_zig.Join) void {
        const from = stroke.at;
        const length = path.distance(from, to);
        if (length == 0) return;
        stroke.has_moved = true;
        const half = stroke.shape.half;
        const side: Point = .{
            .x = (from.y - to.y) / length * half,
            .y = (to.x - from.x) / length * half,
        };
        if (stroke.shape.dashes.len == 0) return stroke.box(to, side, join);
        var left = length;
        while (left > 0) {
            while (stroke.dash_left <= 0) stroke.next_dash(side);
            const step = @min(left, stroke.dash_left);
            left -= step;
            stroke.dash_left -= step;
            const next = if (left == 0) to else path.between(to, from, left / length);
            if (stroke.dash % 2 == 0) stroke.box(next, side, join) else stroke.at = next;
        }
    }

    /// The dashes with even numbers are drawn, and the others are the room between them.
    fn next_dash(stroke: *Stroke, side: Point) void {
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

    fn box(stroke: *Stroke, to: Point, side: Point, join: style_zig.Join) void {
        const at = stroke.at;
        if (stroke.first == null) {
            stroke.first = .{ .at = at, .side = side, .is_opening = stroke.is_fresh };
            stroke.is_fresh = false;
        } else {
            stroke.joint(at, stroke.side, side, join);
        }
        stroke.edge(plus(at, side), plus(to, side));
        stroke.edge(plus(to, minus(side)), plus(at, minus(side)));
        stroke.side = side;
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

    /// Where a piece ends and the next one starts: straight on the inside of the turn, and on the
    /// outside as it was asked.
    fn joint(stroke: *const Stroke, at: Point, a: Point, b: Point, join: style_zig.Join) void {
        if (a.x * b.y - a.y * b.x >= 0) {
            stroke.edge(plus(at, a), plus(at, b));
            stroke.corner(at, minus(b), minus(a), join);
        } else {
            stroke.edge(plus(at, minus(b)), plus(at, minus(a)));
            stroke.corner(at, a, b, join);
        }
    }

    fn corner(stroke: *const Stroke, at: Point, a: Point, b: Point, join: style_zig.Join) void {
        const inner = a.x * b.x + a.y * b.y;
        const outer = a.x * b.y - a.y * b.x;
        if (join == .round) return stroke.arc(at, a, b, @abs(std.math.atan2(outer, inner)));
        const half = stroke.shape.half;
        const grown = 1 + inner / (half * half);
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
        const radius = stroke.shape.half * stroke.pen.matrix.stretch();
        const step = 2 * std.math.acos(1 - @min(1, tolerance / radius));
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
        const matrix = stroke.pen.matrix;
        stroke.pen.line(matrix.apply(from), matrix.apply(to));
    }
};

fn plus(a: Point, b: Point) Point {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

fn minus(a: Point) Point {
    return .{ .x = -a.x, .y = -a.y };
}
