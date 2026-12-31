//! What an app draws freely: shapes made of lines and curves, one over the other. They travel as
//! words from the description to whoever paints them, so that any number of points takes one piece
//! of memory.

const std = @import("std");
const stdx = @import("stdx");
const edges = @import("edges.zig");
const path = @import("svg_path.zig");
const scene = @import("scene.zig");
const strips = @import("strips.zig");
pub const Verb = path.Verb;
const assert = stdx.assert;

pub const Cap = edges.Cap;
pub const Join = edges.Join;
pub const Rule = strips.Rule;

/// What is inside of an outline.
pub const Fill = struct {
    color: scene.Color,
    /// To another color, across the whole box of the drawing. All the shapes share that box, so the
    /// same height has the same color in each one.
    gradient: ?scene.Gradient = null,
    /// With `evenodd`, what an outline goes around twice is a hole.
    rule: Rule = .nonzero,
};

/// The line along an outline.
pub const Line = struct {
    color: scene.Color,
    gradient: ?scene.Gradient = null,
    /// In points, however much the drawing is stretched.
    width: f32 = 1,
    cap: Cap = .butt,
    join: Join = .miter,
    /// A corner sharper than this many times the width is cut.
    miter: f32 = 4,
    /// Points drawn, not drawn, and so on, again and again. An odd count is said twice. None is a
    /// line without gaps.
    dashes: []const f32 = &.{},
    /// Where in the dashes it starts.
    dash_offset: f32 = 0,
};

pub const Look = struct {
    fill: ?Fill = null,
    /// Over the fill.
    line: ?Line = null,
};

/// Of a box that is only one color. It is the fast way to draw thousands of them.
pub const BoxLook = struct {
    color: scene.Color,
    /// In points, however much the drawing is stretched.
    radius: f32 = 0,
};

/// A box as it travels.
pub const Box = extern struct {
    corner: [2]f32,
    size: [2]f32,
    radius: f32,
    color: scene.Color,

    const words = @divExact(@sizeOf(Box), @sizeOf(u32));
};

/// More points than this would not be a pattern that anybody sees.
pub const dashes_max = 16;

/// Each one is a quarter of a turn or less. A larger part of a circle is not close to one curve.
const arc_curves_max = 64;

const Flags = packed struct(u32) {
    has_fill: bool,
    has_fill_gradient: bool,
    rule: Rule,
    has_line: bool,
    has_line_gradient: bool,
    cap: u2,
    join: u2,
    _: u23 = 0,
};

/// Before the outline of each shape and its dashes.
const Head = extern struct {
    outline_size: u32,
    dashes_count: u32,
    flags: Flags,
    fill: scene.Color,
    fill_to: scene.Color,
    fill_angle: f32,
    line: scene.Color,
    line_to: scene.Color,
    line_angle: f32,
    width: f32,
    miter: f32,
    dash_offset: f32,

    const size = @divExact(@sizeOf(Head), @sizeOf(u32));
};

/// Before the boxes that go one after the other are this mark and how many they are. No outline is
/// as long as the mark says.
const boxes_head_size = 2;
const boxes_mark = std.math.maxInt(u32);

/// Writes shapes one after the other: first an outline and then how it looks.
pub const Writer = struct {
    words: []u32,
    count: u32 = 0,
    /// Where the outline that is being written starts.
    outline: ?u32 = null,
    /// Where the boxes start, when the last thing that was written is one.
    boxes: ?u32 = null,
    /// Where the pen is.
    at: [2]f32 = .{ 0, 0 },
    is_open: bool = false,
    /// Something is not a number, or cannot be drawn.
    is_wrong: bool = false,

    pub const Error = error{NoRoom};

    /// Lifts the pen and starts another part of the outline there.
    pub fn move(writer: *Writer, to: [2]f32) Error!void {
        try writer.put(.move, &.{to});
        writer.is_open = true;
    }

    pub fn line(writer: *Writer, to: [2]f32) Error!void {
        if (!writer.is_open) return writer.move(to);
        try writer.put(.line, &.{to});
    }

    /// Pulled by one point.
    pub fn quadratic(writer: *Writer, by: [2]f32, to: [2]f32) Error!void {
        const from = if (writer.is_open) writer.at else by;
        return writer.cubic(.{
            from[0] + (by[0] - from[0]) * 2 / 3,
            from[1] + (by[1] - from[1]) * 2 / 3,
        }, .{
            to[0] + (by[0] - to[0]) * 2 / 3,
            to[1] + (by[1] - to[1]) * 2 / 3,
        }, to);
    }

    /// Pulled by two points, one as it leaves and one as it arrives.
    pub fn cubic(writer: *Writer, first: [2]f32, second: [2]f32, to: [2]f32) Error!void {
        if (!writer.is_open) try writer.move(first);
        try writer.put(.curve, &.{ first, second, to });
    }

    /// Around a center, from one angle to another, in radians and clockwise on the screen. A line
    /// goes from where the pen was to where it starts.
    pub fn arc(writer: *Writer, center: [2]f32, radius: [2]f32, from: f32, to: f32) Error!void {
        return writer.turn_around(center, radius, .{ from, to }, on_ellipse(center, radius, to));
    }

    /// `end` is where the second angle is. What the steps add up to is beside it by a bit, and what
    /// comes next would go back to it, which is a corner that nobody asked for.
    fn turn_around(
        writer: *Writer,
        center: [2]f32,
        radius: [2]f32,
        angles: [2]f32,
        end: [2]f32,
    ) Error!void {
        const from, const to = angles;
        try writer.line(on_ellipse(center, radius, from));
        const turn = shorter_turn(from, to);
        const count = std.math.clamp(@ceil(@abs(turn) / (std.math.pi / 2.0)), 1, arc_curves_max);
        const step = turn / count;
        const pull = 4.0 / 3.0 * @tan(step / 4);
        if (!std.math.isFinite(pull)) return writer.refuse();
        const curves: u32 = @intFromFloat(count);
        for (0..curves) |index| {
            const a = from + step * @as(f32, @floatFromInt(index));
            const b = a + step;
            const p = on_ellipse(center, radius, a);
            const q = if (index + 1 == curves) end else on_ellipse(center, radius, b);
            try writer.cubic(.{
                p[0] - pull * radius[0] * @sin(a),
                p[1] + pull * radius[1] * @cos(a),
            }, .{
                q[0] + pull * radius[0] * @sin(b),
                q[1] - pull * radius[1] * @cos(b),
            }, q);
        }
    }

    /// A whole one, as another part of the outline.
    pub fn ellipse(writer: *Writer, center: [2]f32, radius: [2]f32) Error!void {
        writer.is_open = false;
        const start = on_ellipse(center, radius, 0);
        try writer.turn_around(center, radius, .{ 0, 2 * std.math.pi }, start);
        try writer.close();
    }

    pub fn rectangle(writer: *Writer, corner: [2]f32, size: [2]f32) Error!void {
        const far = [2]f32{ corner[0] + size[0], corner[1] + size[1] };
        try writer.move(corner);
        try writer.line(.{ far[0], corner[1] });
        try writer.line(far);
        try writer.line(.{ corner[0], far[1] });
        try writer.close();
    }

    /// A whole shape, over what is before it. An outline that nobody painted is left out.
    pub fn box(writer: *Writer, corner: [2]f32, size: [2]f32, look: BoxLook) Error!void {
        writer.finish();
        const head_size: u32 = if (writer.boxes == null) boxes_head_size else 0;
        if (writer.words.len - writer.count < head_size + Box.words) return error.NoRoom;
        const first = writer.boxes orelse writer.count;
        if (writer.boxes == null) {
            writer.words[first..][0..boxes_head_size].* = .{ boxes_mark, 0 };
            writer.boxes = first;
            writer.count += boxes_head_size;
        }
        const drawn: Box = .{
            .corner = corner,
            .size = size,
            .radius = look.radius,
            .color = look.color,
        };
        for ([_]f32{ corner[0], corner[1], size[0], size[1], look.radius }, 0..) |number, index| {
            const is_right = std.math.isFinite(number) and (index < 2 or number >= 0);
            if (!is_right) writer.is_wrong = true;
        }
        const target = writer.words[writer.count..][0..Box.words];
        @memcpy(std.mem.sliceAsBytes(target), std.mem.asBytes(&drawn));
        writer.count += Box.words;
        writer.words[first + 1] += 1;
    }

    /// Back to where this part of the outline started, which ends it. The next one starts wherever
    /// it says.
    pub fn close(writer: *Writer) Error!void {
        if (!writer.is_open) return;
        try writer.put(.close, &.{});
        writer.is_open = false;
    }

    /// Ends the outline and says how it looks. What is written after this is another shape, over
    /// this one.
    pub fn paint(writer: *Writer, look: Look) Error!void {
        const outline = writer.outline orelse return;
        writer.outline = null;
        writer.is_open = false;
        const outline_size = writer.count - outline;
        var dashes_count: u32 = 0;
        if (look.line) |drawn| {
            if (!is_right_line(drawn)) writer.is_wrong = true;
            // What is not drawn or not skipped anywhere is a line like any other.
            const has_dashes = !writer.is_wrong and sum_of(drawn.dashes) > 0;
            const times: u32 = if (!has_dashes) 0 else if (drawn.dashes.len % 2 == 1) 2 else 1;
            for (0..times) |_| for (drawn.dashes) |dash| {
                try writer.word(@bitCast(dash));
                dashes_count += 1;
            };
        }
        for ([_]?scene.Gradient{
            if (look.fill) |fill| fill.gradient else null,
            if (look.line) |drawn| drawn.gradient else null,
        }) |gradient| if (gradient) |some| {
            if (!std.math.isFinite(some.angle)) writer.is_wrong = true;
        };
        const head = head_of(look, outline_size, dashes_count);
        const target = writer.words[outline - Head.size ..][0..Head.size];
        @memcpy(std.mem.sliceAsBytes(target), std.mem.asBytes(&head));
    }

    /// Leaves out an outline that nobody painted.
    pub fn finish(writer: *Writer) void {
        const outline = writer.outline orelse return;
        writer.count = outline - Head.size;
        writer.outline = null;
        writer.is_open = false;
    }

    fn refuse(writer: *Writer) void {
        writer.is_wrong = true;
    }

    fn put(writer: *Writer, verb: Verb, points: []const [2]f32) Error!void {
        if (writer.outline == null) {
            if (writer.words.len - writer.count < Head.size) return error.NoRoom;
            writer.count += Head.size;
            writer.outline = writer.count;
            writer.boxes = null;
        }
        const size: u32 = @intCast(1 + 2 * points.len);
        if (writer.words.len - writer.count < size) return error.NoRoom;
        try writer.word(@backingInt(verb));
        for (points) |point| {
            for (point) |number| {
                if (!std.math.isFinite(number)) writer.is_wrong = true;
                try writer.word(@bitCast(number));
            }
            writer.at = point;
        }
    }

    fn word(writer: *Writer, value: u32) Error!void {
        if (writer.count == writer.words.len) return error.NoRoom;
        writer.words[writer.count] = value;
        writer.count += 1;
    }
};

fn on_ellipse(center: [2]f32, radius: [2]f32, angle: f32) [2]f32 {
    return .{ center[0] + radius[0] * @cos(angle), center[1] + radius[1] * @sin(angle) };
}

/// From one angle to the other, without the turns that would need too many curves. They only go
/// again over the same circle. An even number of them is left out, because with `evenodd` one turn
/// is painted and two are a hole.
fn shorter_turn(from: f32, to: f32) f32 {
    const pair = 4 * std.math.pi;
    const most = arc_curves_max * std.math.pi / 2.0;
    comptime assert(most > pair);
    // With fewer bits, what is left of a large angle would end somewhere else.
    const turn = @as(f64, to) - from;
    if (!(@abs(turn) > most)) return @floatCast(turn);
    return @floatCast(@rem(turn, pair) + std.math.copysign(@as(f64, most - pair), turn));
}

fn sum_of(dashes: []const f32) f32 {
    var sum: f32 = 0;
    for (dashes) |dash| sum += dash;
    return sum;
}

fn is_right_line(line: Line) bool {
    if (line.dashes.len > dashes_max) return false;
    for (line.dashes) |dash| if (!std.math.isFinite(dash) or dash < 0) return false;
    if (!std.math.isFinite(sum_of(line.dashes))) return false;
    for ([_]f32{ line.width, line.miter }) |amount| {
        if (!std.math.isFinite(amount) or amount < 0) return false;
    }
    return std.math.isFinite(line.dash_offset);
}

fn head_of(look: Look, outline_size: u32, dashes_count: u32) Head {
    const fill: Fill = look.fill orelse .{ .color = .transparent };
    const line: Line = look.line orelse .{ .color = .transparent };
    return .{
        .outline_size = outline_size,
        .dashes_count = dashes_count,
        .flags = .{
            .has_fill = look.fill != null,
            .has_fill_gradient = fill.gradient != null,
            .rule = fill.rule,
            .has_line = look.line != null and line.width > 0,
            .has_line_gradient = line.gradient != null,
            .cap = @intCast(@backingInt(line.cap)),
            .join = @intCast(@backingInt(line.join)),
        },
        .fill = fill.color,
        .fill_to = if (fill.gradient) |gradient| gradient.to else fill.color,
        .fill_angle = if (fill.gradient) |gradient| gradient.angle else 0,
        .line = line.color,
        .line_to = if (line.gradient) |gradient| gradient.to else line.color,
        .line_angle = if (line.gradient) |gradient| gradient.angle else 0,
        .width = line.width,
        .miter = line.miter,
        .dash_offset = line.dash_offset,
    };
}

/// One shape of the words that a `Writer` wrote.
pub const Shape = struct {
    outline: []const u32,
    fill: ?Fill,
    line: ?Line,
    /// Of the line, as the bits of a float each.
    dashes: []const u32,

    /// What `strips.zig` and `edges.zig` need of its line.
    pub fn line_of(shape: *const Shape) edges.Line {
        const line = shape.line.?;
        return .{
            .width = line.width,
            .cap = line.cap,
            .join = line.join,
            .miter = line.miter,
            .offset = line.dash_offset,
            .dashes = shape.dashes,
        };
    }
};

/// What a `Writer` wrote, in its order.
pub const Shapes = struct {
    words: []const u32,
    at: u32 = 0,

    pub const Next = union(enum) { shape: Shape, boxes: []const Box };

    pub fn next(shapes: *Shapes) ?Next {
        if (shapes.at == shapes.words.len) return null;
        const words = shapes.words[shapes.at..];
        if (words[0] == boxes_mark) {
            const size = words[1] * Box.words;
            shapes.at += boxes_head_size + size;
            return .{ .boxes = @ptrCast(words[boxes_head_size..][0..size]) };
        }
        return .{ .shape = shapes.next_shape(words) };
    }

    fn next_shape(shapes: *Shapes, words: []const u32) Shape {
        const head = std.mem.bytesToValue(Head, std.mem.sliceAsBytes(words[0..Head.size]));
        const size = Head.size + head.outline_size + head.dashes_count;
        assert(size <= words.len);
        shapes.at += size;
        const flags = head.flags;
        return .{
            .outline = words[Head.size..][0..head.outline_size],
            .fill = if (!flags.has_fill) null else .{
                .color = head.fill,
                .gradient = if (!flags.has_fill_gradient) null else .{
                    .to = head.fill_to,
                    .angle = head.fill_angle,
                },
                .rule = flags.rule,
            },
            .line = if (!flags.has_line) null else .{
                .color = head.line,
                .gradient = if (!flags.has_line_gradient) null else .{
                    .to = head.line_to,
                    .angle = head.line_angle,
                },
                .width = head.width,
                .cap = @fromBackingInt(@as(u32, flags.cap)),
                .join = @fromBackingInt(@as(u32, flags.join)),
                .miter = head.miter,
                .dash_offset = head.dash_offset,
            },
            .dashes = words[Head.size + head.outline_size ..][0..head.dashes_count],
        };
    }
};

test "drawing: what was written comes out, one shape after the other" {
    var words: [200]u32 = undefined;
    var writer: Writer = .{ .words = &words };
    const red: scene.Color = .{ .red = 255, .green = 0, .blue = 0 };
    try writer.move(.{ 1, 2 });
    try writer.line(.{ 3, 4 });
    try writer.paint(.{ .line = .{ .color = red, .width = 3, .dashes = &.{5}, .cap = .round } });
    try writer.rectangle(.{ 0, 0 }, .{ 1, 1 });
    try writer.paint(.{ .fill = .{ .color = red, .rule = .evenodd } });
    // Nobody painted this one.
    try writer.move(.{ 9, 9 });
    writer.finish();
    try std.testing.expect(!writer.is_wrong);
    var shapes: Shapes = .{ .words = words[0..writer.count] };
    const first = shapes.next().?.shape;
    try std.testing.expectEqual(null, first.fill);
    try std.testing.expectEqual(3, first.line.?.width);
    try std.testing.expectEqual(.round, first.line.?.cap);
    try std.testing.expectEqual(2, first.dashes.len);
    try std.testing.expectEqual(6, first.outline.len);
    const second = shapes.next().?.shape;
    try std.testing.expectEqual(.evenodd, second.fill.?.rule);
    try std.testing.expectEqual(null, second.line);
    try std.testing.expectEqual(null, shapes.next());
}

test "drawing: boxes that follow each other travel together, and in their order" {
    var words: [100]u32 = undefined;
    var writer: Writer = .{ .words = &words };
    const red: scene.Color = .{ .red = 255, .green = 0, .blue = 0 };
    try writer.box(.{ 1, 2 }, .{ 3, 4 }, .{ .color = red, .radius = 5 });
    // Nobody painted this one, so it does not come between them.
    try writer.line(.{ 9, 9 });
    try writer.box(.{ 6, 7 }, .{ 8, 0 }, .{ .color = red });
    try writer.rectangle(.{ 0, 0 }, .{ 1, 1 });
    try writer.paint(.{ .fill = .{ .color = red } });
    try writer.box(.{ -1, 0 }, .{ 1, 1 }, .{ .color = red });
    try std.testing.expect(!writer.is_wrong);
    var shapes: Shapes = .{ .words = words[0..writer.count] };
    var boxes = shapes.next().?.boxes;
    // The outline that was left out ended the first ones.
    try std.testing.expectEqual(1, boxes.len);
    try std.testing.expectEqual([2]f32{ 1, 2 }, boxes[0].corner);
    try std.testing.expectEqual([2]f32{ 3, 4 }, boxes[0].size);
    try std.testing.expectEqual(5, boxes[0].radius);
    try std.testing.expectEqual(red, boxes[0].color);
    boxes = shapes.next().?.boxes;
    try std.testing.expectEqual(1, boxes.len);
    try std.testing.expectEqual([2]f32{ 6, 7 }, boxes[0].corner);
    try std.testing.expect(shapes.next().? == .shape);
    try std.testing.expectEqual(1, shapes.next().?.boxes.len);
    try std.testing.expectEqual(null, shapes.next());
}

test "drawing: many boxes take one head, and one that makes no sense is noticed" {
    var words: [boxes_head_size + 3 * Box.words]u32 = undefined;
    var writer: Writer = .{ .words = &words };
    const look: BoxLook = .{ .color = .transparent };
    for (0..3) |_| try writer.box(.{ 0, 0 }, .{ 1, 1 }, look);
    try std.testing.expectError(error.NoRoom, writer.box(.{ 0, 0 }, .{ 1, 1 }, look));
    var shapes: Shapes = .{ .words = &words };
    try std.testing.expectEqual(3, shapes.next().?.boxes.len);
    try std.testing.expectEqual(null, shapes.next());
    const nan = std.math.nan(f32);
    for ([_][5]f32{ .{ nan, 0, 1, 1, 0 }, .{ 0, 0, -1, 1, 0 }, .{ 0, 0, 1, 1, -1 } }) |wrong| {
        writer = .{ .words = &words };
        const size = wrong[2..4].*;
        try writer.box(wrong[0..2].*, size, .{ .color = .transparent, .radius = wrong[4] });
        try std.testing.expect(writer.is_wrong);
    }
}

test "drawing: a number that is not one is noticed, and so is the end of the room" {
    var words: [30]u32 = undefined;
    const wrong = [_]Line{
        .{ .color = .transparent, .width = -1 },
        .{ .color = .transparent, .width = std.math.nan(f32) },
        .{ .color = .transparent, .dashes = &.{ 1, -1 } },
        .{ .color = .transparent, .dash_offset = std.math.inf(f32) },
    };
    for (wrong) |line| {
        var writer: Writer = .{ .words = &words };
        try writer.move(.{ 0, 0 });
        try writer.paint(.{ .line = line });
        try std.testing.expect(writer.is_wrong);
    }
    var writer: Writer = .{ .words = &words };
    try writer.move(.{ 0, std.math.nan(f32) });
    try std.testing.expect(writer.is_wrong);
    for (0..5) |_| try writer.line(.{ 1, 1 });
    try std.testing.expectError(error.NoRoom, writer.line(.{ 1, 1 }));
}

test "drawing: an arc of any number of turns stays on its circle and ends where it says" {
    const radius = 100;
    for ([_][2]f32{ .{ 0, 200 }, .{ 0, 500 }, .{ 1, -500 }, .{ 0.5, 101 }, .{ 0, 1e6 } }) |angles| {
        var words: [1_000]u32 = undefined;
        var writer: Writer = .{ .words = &words };
        try writer.arc(.{ 0, 0 }, .{ radius, radius }, angles[0], angles[1]);
        try writer.paint(.{ .fill = .{ .color = .transparent } });
        try std.testing.expect(!writer.is_wrong);
        var shapes: Shapes = .{ .words = words[0..writer.count] };
        const outline = shapes.next().?.shape.outline;
        // A move, and then only curves.
        var at: path.Point = .{ .x = @bitCast(outline[1]), .y = @bitCast(outline[2]) };
        var turned: f64 = 0;
        var index: u32 = 3;
        while (index < outline.len) : (index += 7) {
            const p: [6]f32 = @bitCast(outline[index + 1 ..][0..6].*);
            const b: path.Point = .{ .x = p[0], .y = p[1] };
            const c: path.Point = .{ .x = p[2], .y = p[3] };
            const d: path.Point = .{ .x = p[4], .y = p[5] };
            var last = at;
            for (1..9) |step| {
                const next = path.point_of(at, b, c, d, @as(f32, @floatFromInt(step)) / 8);
                const away = std.math.hypot(next.x, next.y);
                try std.testing.expectApproxEqAbs(radius, away, 0.05);
                const across = last.x * next.y - last.y * next.x;
                turned += std.math.atan2(across, last.x * next.x + last.y * next.y);
                last = next;
            }
            at = d;
        }
        const wanted = on_ellipse(.{ 0, 0 }, .{ radius, radius }, angles[1]);
        try std.testing.expectApproxEqAbs(wanted[0], at.x, 0.05);
        try std.testing.expectApproxEqAbs(wanted[1], at.y, 0.05);
        // An even number of turns less, or `evenodd` would paint the opposite.
        const pairs = (@as(f64, angles[1]) - angles[0] - turned) / (4 * std.math.pi);
        try std.testing.expectApproxEqAbs(@round(pairs), pairs, 0.001);
    }
}

test "drawing: an arc ends where the next one starts, and a whole circle where it started" {
    // A piece between both, however short, turns round where nothing does. A line with dashes shows
    // what joins it.
    var prng: stdx.Prng = .init(1);
    const part = struct {
        fn of(random: *stdx.Prng, first: u32, last: u32) f32 {
            return @as(f32, @floatFromInt(random.between(first, last))) / 100;
        }
    }.of;
    for (0..1_000) |_| {
        const center = [2]f32{ part(&prng, 0, 9_000), part(&prng, 0, 9_000) };
        const radius = [2]f32{ part(&prng, 100, 9_000), part(&prng, 100, 9_000) };
        const from = part(&prng, 0, 628);
        const to = from + part(&prng, 0, 700) - 3.5;
        var words: [200]u32 = undefined;
        var writer: Writer = .{ .words = &words };
        try writer.arc(center, radius, from, to);
        try std.testing.expectEqual(on_ellipse(center, radius, to), writer.at);
        writer = .{ .words = &words };
        try writer.ellipse(center, radius);
        // Where the pen came to before it was closed.
        const last: [2]f32 = @bitCast(words[writer.count - 3 ..][0..2].*);
        try std.testing.expectEqual(on_ellipse(center, radius, 0), last);
    }
}
