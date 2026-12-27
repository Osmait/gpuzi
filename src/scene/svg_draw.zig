//! Draws the shapes that `svg_read.zig` wrote, at any size. It goes down the picture in strips of a
//! few rows, and draws every shape in each one, so that what it needs depends on the width and not
//! on the drawing. Nothing here can fail: whatever could was refused while reading.

const std = @import("std");
const stdx = @import("stdx");
const edges_zig = @import("edges.zig");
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
const Edges = edges_zig.Edges(Pen);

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
                .group => {
                    const group: Group = .{
                        .opacity = cursor.float(),
                        .has_clip = cursor.next() != 0,
                    };
                    const top = cursor.float();
                    const bottom = cursor.float();
                    const size = cursor.next();
                    if (canvas.has(top, bottom)) canvas.begin(group) else cursor.at += size;
                },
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

    /// Whether what goes from one part of the height to another is in this strip.
    fn has(canvas: *const Canvas, top: f32, bottom: f32) bool {
        const tall: f32 = @floatFromInt(canvas.height);
        return bottom * tall > @as(f32, @floatFromInt(canvas.top)) and
            top * tall < @as(f32, @floatFromInt(canvas.top + canvas.row_count));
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
        if (!canvas.has(first.y, last.y)) return;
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
        var pen: Pen = .{
            .sums = canvas.sums,
            .width = canvas.width * parts_per_side,
            .row_count = canvas.row_count * parts_per_side,
        };
        const edges: Edges = .{ .sink = &pen, .matrix = matrix, .tolerance = tolerance };
        const turns = [2]bool{ flags.stroke_is_first, !flags.stroke_is_first };
        for (turns) |is_line| {
            const brush = if (is_line) line else fill;
            if (brush == .none) continue;
            pen.clear(area.left * parts_per_side, area.right * parts_per_side);
            if (is_line) {
                edges.follow(outline, shape_of(cursor));
            } else {
                edges.fill(outline);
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
            var covering: Covering = .{
                .sums = canvas.sums[start..][0 .. parts_per_side * stride],
                .is_evenodd = is_evenodd,
            };
            for (area.left..area.right) |x| {
                const covered = covering.next(x);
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
        const Channels = @Vector(4, f32);
        const alpha = color[3] / 255 * covered;
        const pixel = canvas.layer(canvas.depth)[index * 4 ..][0..4];
        const over: Channels = .{ color[0], color[1], color[2], 255 };
        const under: Channels = @floatFromInt(@as(@Vector(4, u8), pixel.*));
        const part: Channels = @splat(alpha);
        const left: Channels = @splat(1 - alpha);
        const half: Channels = @splat(0.5);
        const most: Channels = @splat(255);
        const mixed = @min(most, over * part + under * left + half);
        pixel.* = @as(@Vector(4, u8), @intFromFloat(mixed));
    }
};

/// How much of each pixel of a row is covered, one after another from the left.
const Covering = struct {
    /// Of the parts of the row, line after line.
    sums: []const f32,
    is_evenodd: bool,
    totals: [parts_per_side]f32 = @splat(0),
    /// Of a pixel where no edge passes, which is as every other one until the next edge. Null when
    /// it is not known yet.
    even: ?f32 = 0,

    fn next(covering: *Covering, x: usize) f32 {
        const Line = @Vector(parts_per_side, u32);
        const stride = covering.sums.len / parts_per_side;
        var lines: [parts_per_side][parts_per_side]f32 = undefined;
        var changes: Line = @splat(0);
        for (&lines, 0..) |*line, part| {
            line.* = covering.sums[part * stride + x * parts_per_side ..][0..parts_per_side].*;
            changes |= @bitCast(line.*);
        }
        const has_edge = @reduce(.Or, changes) != 0;
        if (!has_edge) if (covering.even) |covered| return covered;
        var covered: f32 = 0;
        for (&covering.totals, lines) |*total, line| for (line) |sum| {
            total.* += sum;
            covered += coverage(total.*, covering.is_evenodd);
        };
        covered /= parts_per_side * parts_per_side;
        covering.even = if (has_edge) null else covered;
        return covered;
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
    linear: struct { spread: read_zig.Spread, along: [3]f32, stops: Stops },
    radial: struct {
        spread: read_zig.Spread,
        matrix: Matrix,
        focus: Point,
        inner: f32,
        stops: Stops,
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
                const stops: Stops = .{ .words = cursor.take(2 * count) };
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
                    .stops = .{ .words = cursor.take(2 * count) },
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
                const t = along_circles(point, radial.focus, radial.inner) orelse
                    return @splat(0);
                return color_at(radial.stops, folded(t, radial.spread));
            },
        }
    }
};

/// How far a place is between the inner circle and the one of radius one. When the inner one is not
/// inside of the other they make a cone, and null is what is out of it.
fn along_circles(place: Point, focus: Point, inner: f32) ?f32 {
    const x = place.x - focus.x;
    const y = place.y - focus.y;
    const grown = 1 - inner;
    // Below zero when the inner circle is inside of the other.
    const a = focus.x * focus.x + focus.y * focus.y - grown * grown;
    const b = -(x * focus.x + y * focus.y) + inner * grown;
    const c = x * x + y * y - inner * inner;
    if (a < -1e-6) return (b - @sqrt(@max(0, b * b - a * c))) / a;
    if (a <= 1e-6) {
        if (b == 0) return 1;
        const only = c / (2 * b);
        return if (inner + only * grown >= 0) only else null;
    }
    const square = b * b - a * c;
    if (square < 0) return null;
    // Of the two circles that pass through there, the last one covers the other.
    for ([2]f32{ (b + @sqrt(square)) / a, (b - @sqrt(square)) / a }) |t| {
        if (inner + t * grown >= 0) return t;
    }
    return null;
}

fn folded(t: f32, spread: read_zig.Spread) f32 {
    if (!std.math.isFinite(t)) return 1;
    return switch (spread) {
        .pad => std.math.clamp(t, 0, 1),
        .repeat => t - @floor(t),
        .reflect => 1 - @abs(@mod(t, 2) - 1),
    };
}

/// The stops of a gradient, as the reader wrote them: each one is its place and its color.
const Stops = struct {
    words: []const u32,

    fn count(stops: Stops) usize {
        return stops.words.len / 2;
    }

    fn offset(stops: Stops, index: usize) f32 {
        return @bitCast(stops.words[2 * index]);
    }

    fn color(stops: Stops, index: usize) [4]f32 {
        return color_of(stops.words[2 * index + 1]);
    }
};

/// `stops` are `Stops`, or what counts how many of them are looked at. They are in order.
fn color_at(stops: anytype, t: f32) [4]f32 {
    const last = stops.count() - 1;
    if (t < stops.offset(0)) return stops.color(0);
    if (t >= stops.offset(last)) return stops.color(last);
    // The first one after `t`. There may be thousands of them, and this is for each pixel.
    var low: usize = 1;
    var high = last;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (t < stops.offset(middle)) high = middle else low = middle + 1;
    }
    const before = stops.offset(low - 1);
    const part = (t - before) / (stops.offset(low) - before);
    var color = stops.color(low - 1);
    for (&color, stops.color(low)) |*channel, next| channel.* += (next - channel.*) * part;
    return color;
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

    /// Only what is added up later. An edge may write beside it, and nobody reads that.
    fn clear(pen: *const Pen, left: u32, right: u32) void {
        for (0..pen.row_count) |row| @memset(pen.sums[row * pen.width ..][left..right], 0);
    }

    pub fn line(pen: *const Pen, from: Point, to: Point) void {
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

/// How the line of a shape is, as `svg_read.zig` wrote it.
fn shape_of(words: Cursor) edges_zig.Line {
    var cursor = words;
    const width = cursor.float();
    const cap: edges_zig.Cap = @fromBackingInt(cursor.next());
    const join: edges_zig.Join = @fromBackingInt(cursor.next());
    const miter = cursor.float();
    const offset = cursor.float();
    const count = cursor.next();
    return .{
        .width = width,
        .cap = cap,
        .join = join,
        .miter = miter,
        .offset = offset,
        .dashes = cursor.take(count),
    };
}

test "svg_draw: of thousands of stops only a few are looked at for each color" {
    const Counted = struct {
        stops: Stops,
        looked: *u32,

        fn count(counted: @This()) usize {
            return counted.stops.count();
        }

        fn offset(counted: @This(), index: usize) f32 {
            counted.looked.* += 1;
            return counted.stops.offset(index);
        }

        fn color(counted: @This(), index: usize) [4]f32 {
            return counted.stops.color(index);
        }
    };
    var prng: stdx.Prng = .init(147);
    var words: [2 * 8_000]u32 = undefined;
    for ([_]u32{ 2, 3, 16, 8_000 }) |count| {
        // Some are in the same place, also at both ends.
        var place: f32 = 0;
        for (0..count) |index| {
            if (prng.chance(60)) place += 1.5 / @as(f32, @floatFromInt(count));
            words[2 * index] = @bitCast(@min(place, 1));
            words[2 * index + 1] = @truncate(prng.next());
        }
        const stops: Stops = .{ .words = words[0 .. 2 * count] };
        for (0..300) |step| {
            const t = if (step % 2 == 0)
                @as(f32, @floatFromInt(step)) / 298
            else
                stops.offset(prng.below(count));
            var looked: u32 = 0;
            const color = color_at(Counted{ .stops = stops, .looked = &looked }, t);
            try std.testing.expect(looked <= std.math.log2_int_ceil(u32, count) + 4);
            try std.testing.expectEqual(color_one_by_one(stops, t), color);
        }
    }
}

fn color_one_by_one(stops: Stops, t: f32) [4]f32 {
    if (t < stops.offset(0)) return stops.color(0);
    for (1..stops.count()) |index| {
        const offset = stops.offset(index);
        if (t >= offset) continue;
        const before = stops.offset(index - 1);
        const part = (t - before) / (offset - before);
        var color: [4]f32 = undefined;
        for (&color, stops.color(index - 1), stops.color(index)) |*channel, from, to| {
            channel.* = from + (to - from) * part;
        }
        return color;
    }
    return stops.color(stops.count() - 1);
}

test "svg_draw: what is beside a shape is not cleared for it" {
    const side = 64;
    var words_room: [256]u32 = undefined;
    var words: path.Words = .{ .all = &words_room };
    // The line is drawn after what is inside of it, over the same place.
    const file = "<svg width='64' height='64'><path d='M20 0h8v64h-8z' stroke='red' " ++
        "stroke-linejoin='bevel'/></svg>";
    _ = try read_zig.read(file, &words);
    const mark: f32 = 1_000;
    var room: [room_size(side)]u32 = @splat(@bitCast(mark));
    var pixels: [side * side * 4]u8 = undefined;
    draw(words.all[0..words.used], &room, &pixels, side, side);
    const sums = room[0 .. side * rows * parts_per_side * parts_per_side];
    for (sums, 0..) |sum, index| {
        const x = index % (side * parts_per_side) / parts_per_side;
        // Of the line there is half of a pixel at each side.
        if (x >= 19 and x < 29) continue;
        try std.testing.expectEqual(mark, @as(f32, @bitCast(sum)));
    }
    for (0..side * side) |index| {
        const x = index % side;
        const alpha: u8 = if (x < 19 or x > 28) 0 else if (x == 19 or x == 28) 128 else 255;
        try std.testing.expectEqual(alpha, pixels[index * 4 + 3]);
    }
}

test "svg_draw: only the pixels with an edge, and one after them, are added up" {
    const width = 8;
    var sums: [parts_per_side * parts_per_side * width]f32 = @splat(0);
    for (0..parts_per_side) |part| {
        const line = sums[part * parts_per_side * width ..][0 .. parts_per_side * width];
        line[1 * parts_per_side + 2] = 1;
        line[6 * parts_per_side + 1] = -1;
    }
    var covering: Covering = .{ .sums = &sums, .is_evenodd = false };
    try std.testing.expectEqual(0, covering.next(0));
    try std.testing.expectEqual(0.5, covering.next(1));
    try std.testing.expectEqual(1, covering.next(2));
    try std.testing.expectEqual(1, covering.even);
    // Whatever was found there is what the next ones are, until the edge.
    covering.even = 0.75;
    for (3..6) |x| try std.testing.expectEqual(0.75, covering.next(x));
    try std.testing.expectEqual(0.25, covering.next(6));
    try std.testing.expectEqual(0, covering.next(7));
}

test "svg_draw: a corner has a tip or not by where its curves go, and not their pieces" {
    const side = 64;
    // The angle at the start is a little over the one that is cut, and the one of the first piece
    // of the curve is a little under it.
    for ([_]struct { []const u8, u32, u32, u8 }{
        .{ "M18 58C16 33 8 50 35 49S41 53 7 16z' transform='skewX(4) scale(0.9)", 2, 6, 0 },
        .{ "M46 30C37 35 29 1 1 34S24 60 14 29z", 54, 27, 255 },
    }) |case| {
        var file: [256]u8 = undefined;
        const form = "<svg width='64' height='64'><path fill='none' stroke='red' " ++
            "stroke-width='7' d='{s}'/></svg>";
        const bytes = try std.fmt.bufPrint(&file, form, .{case[0]});
        var words_room: [512]u32 = undefined;
        var words: path.Words = .{ .all = &words_room };
        _ = try read_zig.read(bytes, &words);
        var room: [room_size(side)]u32 = undefined;
        var pixels: [side * side * 4]u8 = undefined;
        draw(words.all[0..words.used], &room, &pixels, side, side);
        try std.testing.expectEqual(case[3], pixels[(case[2] * side + case[1]) * 4 + 3]);
    }
}

test "svg_draw: with its focus out of its circle, a radial gradient is a cone" {
    // From the focus on, the circles grow until the one of radius one.
    const focus: Point = .{ .x = -2, .y = 0 };
    try std.testing.expectEqual(null, along_circles(.{ .x = -3, .y = 0 }, focus, 0));
    try std.testing.expectEqual(null, along_circles(.{ .x = -2, .y = 1 }, focus, 0));
    for ([_]f32{ 0.25, 0.5, 1, 1.5 }) |t| {
        // The far end of the circle of `t`, whose middle is on the way to the one of radius one.
        const place: Point = .{ .x = focus.x * (1 - t) + t, .y = 0 };
        const found = along_circles(place, focus, 0) orelse return error.TestUnexpectedResult;
        try std.testing.expect(found >= t - 1e-5);
    }
    // With the focus on the circle itself there is one circle for each place.
    const on: Point = .{ .x = -1, .y = 0 };
    const middle = along_circles(.{ .x = 0, .y = 0 }, on, 0) orelse 0;
    try std.testing.expectApproxEqAbs(0.5, middle, 1e-6);
}
