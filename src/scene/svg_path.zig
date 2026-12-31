//! The outlines of an SVG: the letters of `d`, and the shapes that have a name, all kept as lines
//! and curves of four points. And the places where they go.

const std = @import("std");
const stdx = @import("stdx");
const text = @import("svg_text.zig");
const assert = stdx.assert;
const Scanner = text.Scanner;

/// Where a drawing is kept: numbers and names in words, one after the other.
pub const Words = struct {
    all: []u32,
    used: u32 = 0,

    pub fn put(words: *Words, value: u32) error{NoRoom}!void {
        if (words.used == words.all.len) return error.NoRoom;
        words.all[words.used] = value;
        words.used += 1;
    }

    pub fn put_float(words: *Words, value: f32) error{NoRoom}!void {
        assert(std.math.isFinite(value));
        try words.put(@bitCast(value));
    }

    pub fn put_floats(words: *Words, values: []const f32) error{NoRoom}!void {
        for (values) |value| try words.put_float(value);
    }
};

pub const Point = struct { x: f32, y: f32 };

/// `x` goes to `a x + c y + e`, and `y` to `b x + d y + f`.
pub const Matrix = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    e: f32 = 0,
    f: f32 = 0,

    pub fn apply(matrix: Matrix, point: Point) Point {
        return .{
            .x = matrix.a * point.x + matrix.c * point.y + matrix.e,
            .y = matrix.b * point.x + matrix.d * point.y + matrix.f,
        };
    }

    /// First `inner` and then this one.
    pub fn over(matrix: Matrix, inner: Matrix) Matrix {
        const origin = matrix.apply(.{ .x = inner.e, .y = inner.f });
        return .{
            .a = matrix.a * inner.a + matrix.c * inner.b,
            .b = matrix.b * inner.a + matrix.d * inner.b,
            .c = matrix.a * inner.c + matrix.c * inner.d,
            .d = matrix.b * inner.c + matrix.d * inner.d,
            .e = origin.x,
            .f = origin.y,
        };
    }

    /// Null when everything falls on one line, or when some number is not finite.
    pub fn inverse(matrix: Matrix) ?Matrix {
        const size = matrix.a * matrix.d - matrix.b * matrix.c;
        if (size == 0 or !std.math.isFinite(1 / size)) return null;
        const back: Matrix = .{
            .a = matrix.d / size,
            .b = -matrix.b / size,
            .c = -matrix.c / size,
            .d = matrix.a / size,
            .e = (matrix.c * matrix.f - matrix.d * matrix.e) / size,
            .f = (matrix.b * matrix.e - matrix.a * matrix.f) / size,
        };
        return if (back.is_finite()) back else null;
    }

    pub fn is_finite(matrix: Matrix) bool {
        for (matrix.numbers()) |number| if (!std.math.isFinite(number)) return false;
        return true;
    }

    pub fn numbers(matrix: Matrix) [6]f32 {
        return .{ matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f };
    }

    /// How much longer a line may become, in the direction where it grows the most. That may be
    /// between the two sides, as in a box that is turned and then flattened.
    pub fn stretch(matrix: Matrix) f32 {
        const turned = std.math.hypot(matrix.a + matrix.d, matrix.b - matrix.c);
        const mirrored = std.math.hypot(matrix.a - matrix.d, matrix.b + matrix.c);
        return (turned + mirrored) / 2;
    }

    /// The same, but only of what it grows across and down.
    pub fn stretches(matrix: Matrix) [2]f32 {
        return .{
            std.math.hypot(matrix.a, matrix.c),
            std.math.hypot(matrix.b, matrix.d),
        };
    }
};

/// The list of an attribute `transform`. Null when it is not right.
pub fn parse_transform(value: []const u8) ?Matrix {
    var matrix: Matrix = .{};
    var scanner: Scanner = .{ .bytes = value };
    while (!scanner.is_done()) {
        const name = scanner.word();
        scanner.skip_space();
        if (!scanner.take('(')) return null;
        var numbers: [6]f32 = @splat(0);
        var count: u32 = 0;
        scanner.skip_space();
        while (!scanner.take(')')) {
            if (count == numbers.len) return null;
            numbers[count] = scanner.number() orelse return null;
            count += 1;
            scanner.skip_comma();
        }
        matrix = matrix.over(one_transform(name, numbers, count) orelse return null);
        scanner.skip_comma();
    }
    return if (matrix.is_finite()) matrix else null;
}

fn one_transform(name: []const u8, numbers: [6]f32, count: u32) ?Matrix {
    const Name = enum { matrix, translate, scale, rotate, skewX, skewY };
    const angle = std.math.degreesToRadians(numbers[0]);
    switch (std.meta.stringToEnum(Name, name) orelse return null) {
        .matrix => {
            if (count != 6) return null;
            return .{
                .a = numbers[0],
                .b = numbers[1],
                .c = numbers[2],
                .d = numbers[3],
                .e = numbers[4],
                .f = numbers[5],
            };
        },
        .translate => {
            if (count != 1 and count != 2) return null;
            return .{ .e = numbers[0], .f = numbers[1] };
        },
        .scale => {
            if (count != 1 and count != 2) return null;
            return .{ .a = numbers[0], .d = if (count == 1) numbers[0] else numbers[1] };
        },
        .rotate => {
            if (count != 1 and count != 3) return null;
            const sin = @sin(angle);
            const cos = @cos(angle);
            const turned: Matrix = .{ .a = cos, .b = sin, .c = -sin, .d = cos };
            const center: Matrix = .{ .e = numbers[1], .f = numbers[2] };
            return center.over(turned).over(.{ .e = -numbers[1], .f = -numbers[2] });
        },
        .skewX => return if (count == 1) .{ .c = @tan(angle) } else null,
        .skewY => return if (count == 1) .{ .b = @tan(angle) } else null,
    }
}

pub const Verb = enum(u32) {
    move,
    line,
    curve,
    close,

    /// How many of them come after it in an outline.
    pub fn points(verb: Verb) u32 {
        return switch (verb) {
            .move, .line => 1,
            .curve => 3,
            .close => 0,
        };
    }
};

pub const Bounds = struct {
    left: f32 = std.math.inf(f32),
    top: f32 = std.math.inf(f32),
    right: f32 = -std.math.inf(f32),
    bottom: f32 = -std.math.inf(f32),

    pub fn add(bounds: *Bounds, point: Point) void {
        bounds.left = @min(bounds.left, point.x);
        bounds.top = @min(bounds.top, point.y);
        bounds.right = @max(bounds.right, point.x);
        bounds.bottom = @max(bounds.bottom, point.y);
    }

    pub fn is_empty(bounds: Bounds) bool {
        return bounds.left > bounds.right;
    }
};

pub const Error = error{ Damaged, TooLarge, NoRoom };

const pieces_max = 256;

/// In how many lines a curve is drawn, from how far its points pull it.
pub fn pieces(a: Point, b: Point, c: Point, d: Point, tolerance: f32) u32 {
    const first = std.math.hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y);
    const second = std.math.hypot(b.x - 2 * c.x + d.x, b.y - 2 * c.y + d.y);
    const count = @sqrt(@max(first, second) * 6 / (8 * tolerance));
    return @intFromFloat(std.math.clamp(@ceil(count), 1, pieces_max));
}

/// Writes an outline as it is said, and measures it.
pub const Outline = struct {
    words: *Words,
    /// To the box of the drawing, whose sides are one.
    matrix: Matrix,
    at: Point = .{ .x = 0, .y = 0 },
    /// Where the part that is open started. Null before the first one, and after each is closed.
    start: ?Point = null,
    /// Exact, in the numbers of the file: gradients are said as parts of it.
    exact: Bounds = .{},
    /// Of every point after `matrix`, also those that only pull a curve.
    reach: Bounds = .{},
    /// Never less than its length.
    length: f32 = 0,
    /// In how many straight edges it is drawn at the size with which work is counted.
    edges: f32 = 0,
    /// Where the line along it may turn, as a half turn each. A curve may turn twice.
    turns: f32 = 0,

    /// How far an edge may be from its curve, when what a drawing takes is counted. It is the
    /// tenth of a pixel of one with this many of them on each side.
    pub const counted_side = 256;
    pub const counted_tolerance = 0.1 / @as(f32, counted_side);

    /// How many times the box of the drawing a point may be away from it. Pixels are counted with
    /// 32 bits, and past here they would not be right.
    pub const far = 10_000;

    fn check(outline: *Outline, point: Point) Error!void {
        const placed = outline.matrix.apply(point);
        // Written so that what is not a number is refused as well.
        if (!(@abs(placed.x) <= far and @abs(placed.y) <= far)) return error.TooLarge;
        if (!(@abs(point.x) <= 1e9 and @abs(point.y) <= 1e9)) return error.TooLarge;
        outline.reach.add(placed);
    }

    fn put(outline: *Outline, verb: Verb, points: []const Point) Error!void {
        for (points) |point| try outline.check(point);
        try outline.words.put(@backingInt(verb));
        var from = outline.at;
        for (points) |point| {
            try outline.words.put_floats(&.{ point.x, point.y });
            if (verb != .move) outline.length += distance(from, point);
            from = point;
        }
        outline.at = from;
        outline.exact.add(from);
        if (verb == .line) outline.edges += 1;
        outline.turns += 1;
    }

    pub fn move(outline: *Outline, to: Point) Error!void {
        try outline.put(.move, &.{to});
        outline.start = to;
    }

    /// After closing, a line starts again where the closed part did.
    fn begin(outline: *Outline) Error!void {
        if (outline.start == null) try outline.move(outline.at);
    }

    pub fn line(outline: *Outline, to: Point) Error!void {
        try outline.begin();
        try outline.put(.line, &.{to});
    }

    pub fn curve(outline: *Outline, first: Point, second: Point, to: Point) Error!void {
        try outline.begin();
        const from = outline.at;
        try outline.put(.curve, &.{ first, second, to });
        outline.turns += 1;
        const place = outline.matrix;
        outline.edges += @floatFromInt(pieces(
            place.apply(from),
            place.apply(first),
            place.apply(second),
            place.apply(to),
            counted_tolerance,
        ));
        for (turns(from.x, first.x, second.x, to.x) ++ turns(from.y, first.y, second.y, to.y)) |t| {
            outline.exact.add(point_of(from, first, second, to, t orelse continue));
        }
    }

    fn quadratic(outline: *Outline, pull: Point, to: Point) Error!void {
        const from = outline.at;
        try outline.curve(between(from, pull, 2.0 / 3.0), between(to, pull, 2.0 / 3.0), to);
    }

    pub fn close(outline: *Outline) Error!void {
        const start = outline.start orelse return;
        try outline.words.put(@backingInt(Verb.close));
        outline.edges += 1;
        outline.length += distance(outline.at, start);
        outline.at = start;
        outline.start = null;
    }

    /// Of an ellipse, as the appendix of SVG on arcs turns it into its center and two angles.
    fn arc(
        outline: *Outline,
        radii: Point,
        turn: f32,
        large: bool,
        sweep: bool,
        to: Point,
    ) Error!void {
        const from = outline.at;
        if (from.x == to.x and from.y == to.y) return;
        var rx = @abs(radii.x);
        var ry = @abs(radii.y);
        if (rx == 0 or ry == 0) return outline.line(to);
        const sin = @sin(std.math.degreesToRadians(turn));
        const cos = @cos(std.math.degreesToRadians(turn));
        const half: Point = .{ .x = (from.x - to.x) / 2, .y = (from.y - to.y) / 2 };
        const x = (cos * half.x + sin * half.y) / rx;
        const y = (cos * half.y - sin * half.x) / ry;
        const apart = x * x + y * y;
        if (!std.math.isFinite(apart)) return error.TooLarge;
        // Radii that do not reach are made as large as needed.
        const grown = @sqrt(@max(1, apart));
        rx *= grown;
        ry *= grown;
        const near = @max(apart, std.math.floatMin(f32));
        const away = @sqrt(@max(0, 1 / near - 1)) * @as(f32, if (large == sweep) -1 else 1);
        const scaled: Point = .{ .x = x / grown, .y = y / grown };
        const middle: Point = if (apart >= 1)
            .{ .x = 0, .y = 0 }
        else
            .{ .x = away * scaled.y, .y = -away * scaled.x };
        const first = std.math.atan2(scaled.y - middle.y, scaled.x - middle.x);
        const last = std.math.atan2(-scaled.y - middle.y, -scaled.x - middle.x);
        var span = last - first;
        if (sweep and span < 0) span += std.math.tau;
        if (!sweep and span > 0) span -= std.math.tau;
        const circle: Matrix = .{
            .a = cos * rx,
            .b = sin * rx,
            .c = -sin * ry,
            .d = cos * ry,
            .e = cos * rx * middle.x - sin * ry * middle.y + (from.x + to.x) / 2,
            .f = sin * rx * middle.x + cos * ry * middle.y + (from.y + to.y) / 2,
        };
        try outline.turn_around(circle, first, span, to);
    }

    /// Part of the circle of radius one after `circle`, in curves of a quarter at most.
    fn turn_around(
        outline: *Outline,
        circle: Matrix,
        first: f32,
        span: f32,
        end: Point,
    ) Error!void {
        const count = std.math.clamp(@ceil(@abs(span) / (std.math.pi / 2.0) - 0.001), 1, 4);
        const step = span / count;
        const pull = 4.0 / 3.0 * @tan(step / 4);
        for (0..@intFromFloat(count)) |index| {
            const start = first + step * @as(f32, @floatFromInt(index));
            const a: Point = .{ .x = @cos(start), .y = @sin(start) };
            const b: Point = .{ .x = @cos(start + step), .y = @sin(start + step) };
            const is_last = index + 1 == @as(usize, @intFromFloat(count));
            try outline.curve(
                circle.apply(.{ .x = a.x - pull * a.y, .y = a.y + pull * a.x }),
                circle.apply(.{ .x = b.x + pull * b.y, .y = b.y - pull * b.x }),
                if (is_last) end else circle.apply(b),
            );
        }
    }

    pub fn ellipse(outline: *Outline, center: Point, rx: f32, ry: f32) Error!void {
        const start: Point = .{ .x = center.x + rx, .y = center.y };
        try outline.move(start);
        const circle: Matrix = .{ .a = rx, .d = ry, .e = center.x, .f = center.y };
        try outline.turn_around(circle, 0, std.math.tau, start);
        try outline.close();
    }

    pub fn rectangle(outline: *Outline, corner: Point, size: Point, rx: f32, ry: f32) Error!void {
        const right = corner.x + size.x;
        const bottom = corner.y + size.y;
        if (rx <= 0 or ry <= 0) {
            try outline.move(corner);
            try outline.line(.{ .x = right, .y = corner.y });
            try outline.line(.{ .x = right, .y = bottom });
            try outline.line(.{ .x = corner.x, .y = bottom });
            return outline.close();
        }
        const radii: Point = .{ .x = @min(rx, size.x / 2), .y = @min(ry, size.y / 2) };
        const x, const y = .{ radii.x, radii.y };
        // Never before the first one, or a side that has no length would go backwards by a bit.
        const far_x = @max(corner.x + x, right - x);
        const far_y = @max(corner.y + y, bottom - y);
        try outline.move(.{ .x = corner.x + x, .y = corner.y });
        try outline.line(.{ .x = far_x, .y = corner.y });
        try outline.arc(radii, 0, false, true, .{ .x = right, .y = corner.y + y });
        try outline.line(.{ .x = right, .y = far_y });
        try outline.arc(radii, 0, false, true, .{ .x = far_x, .y = bottom });
        try outline.line(.{ .x = corner.x + x, .y = bottom });
        try outline.arc(radii, 0, false, true, .{ .x = corner.x, .y = far_y });
        try outline.line(.{ .x = corner.x, .y = corner.y + y });
        try outline.arc(radii, 0, false, true, .{ .x = corner.x + x, .y = corner.y });
        try outline.close();
    }

    /// The attribute `points`. With a mistake in it the browsers draw nothing, unless it is only a
    /// last number without another.
    pub fn polygon(outline: *Outline, value: []const u8, is_closed: bool) Error!void {
        var before: Scanner = .{ .bytes = value };
        while (!before.is_done()) {
            if (before.number() == null) return;
            before.skip_comma();
        }
        var scanner: Scanner = .{ .bytes = value };
        while (!scanner.is_done()) {
            const point = pair(&scanner) catch break;
            if (outline.start == null) try outline.move(point) else try outline.line(point);
        }
        if (is_closed) try outline.close();
    }

    /// The attribute `d`. SVG asks to draw everything before a mistake, and themes rely on it: some
    /// icons of Breeze end in a letter without its numbers.
    pub fn parse(outline: *Outline, value: []const u8) Error!void {
        outline.parse_all(value) catch |failure| switch (failure) {
            error.Damaged => {},
            else => return failure,
        };
    }

    fn parse_all(outline: *Outline, value: []const u8) Error!void {
        var scanner: Scanner = .{ .bytes = value };
        var letters: Letters = .{ .outline = outline };
        var letter: ?u8 = null;
        while (!scanner.is_done()) {
            const byte = scanner.peek().?;
            if (std.ascii.isAlphabetic(byte)) {
                scanner.at += 1;
                letter = byte;
            } else switch (letter orelse return error.Damaged) {
                // What follows a move without another letter is a line.
                'M' => letter = 'L',
                'm' => letter = 'l',
                'Z', 'z' => return error.Damaged,
                else => {},
            }
            if (letters.previous == 0 and letter.? != 'M' and letter.? != 'm') return error.Damaged;
            try letters.draw(letter.?, &scanner);
        }
    }
};

/// What a letter of `d` needs to know of those before it.
const Letters = struct {
    outline: *Outline,
    previous: u8 = 0,
    /// The last point that pulled a curve, which `S` and `T` mirror.
    pull: Point = .{ .x = 0, .y = 0 },

    fn draw(letters: *Letters, letter: u8, scanner: *Scanner) Error!void {
        const outline = letters.outline;
        const from = outline.at;
        const origin: Point = if (std.ascii.isLower(letter)) from else .{ .x = 0, .y = 0 };
        const upper = std.ascii.toUpper(letter);
        switch (upper) {
            'M' => try outline.move(try pair_from(scanner, origin)),
            'L' => try outline.line(try pair_from(scanner, origin)),
            'H' => try outline.line(.{ .x = origin.x + try one(scanner), .y = from.y }),
            'V' => try outline.line(.{ .x = from.x, .y = origin.y + try one(scanner) }),
            'C', 'S' => {
                const first = if (upper == 'C')
                    try pair_from(scanner, origin)
                else
                    letters.mirrored("CS");
                const second = try pair_from(scanner, origin);
                try outline.curve(first, second, try pair_from(scanner, origin));
                letters.pull = second;
            },
            'Q', 'T' => {
                const pull = if (upper == 'Q')
                    try pair_from(scanner, origin)
                else
                    letters.mirrored("QT");
                try outline.quadratic(pull, try pair_from(scanner, origin));
                letters.pull = pull;
            },
            'A' => {
                const radii = try pair(scanner);
                const turn = try one(scanner);
                const large = try flag(scanner);
                const sweep = try flag(scanner);
                const to = try pair_from(scanner, origin);
                try outline.arc(radii, turn, large, sweep, to);
            },
            'Z' => try outline.close(),
            else => return error.Damaged,
        }
        letters.previous = upper;
    }

    fn mirrored(letters: *const Letters, after: []const u8) Point {
        const at = letters.outline.at;
        if (std.mem.indexOfScalar(u8, after, letters.previous) == null) return at;
        return .{ .x = 2 * at.x - letters.pull.x, .y = 2 * at.y - letters.pull.y };
    }
};

fn one(scanner: *Scanner) Error!f32 {
    scanner.skip_comma();
    return scanner.number() orelse error.Damaged;
}

fn pair(scanner: *Scanner) Error!Point {
    return .{ .x = try one(scanner), .y = try one(scanner) };
}

fn pair_from(scanner: *Scanner, origin: Point) Error!Point {
    const point = try pair(scanner);
    return .{ .x = origin.x + point.x, .y = origin.y + point.y };
}

/// One digit, which needs nothing after it: `a1 1 0 011 1` has two and then a number.
fn flag(scanner: *Scanner) Error!bool {
    scanner.skip_comma();
    if (scanner.take('0')) return false;
    if (scanner.take('1')) return true;
    return error.Damaged;
}

pub fn distance(a: Point, b: Point) f32 {
    return std.math.hypot(a.x - b.x, a.y - b.y);
}

pub fn between(a: Point, b: Point, t: f32) Point {
    return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
}

pub fn point_of(a: Point, b: Point, c: Point, d: Point, t: f32) Point {
    const s = 1 - t;
    const w = [4]f32{ s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t };
    return .{
        .x = w[0] * a.x + w[1] * b.x + w[2] * c.x + w[3] * d.x,
        .y = w[0] * a.y + w[1] * b.y + w[2] * c.y + w[3] * d.y,
    };
}

/// Where a curve turns back along one axis: at most twice.
fn turns(a: f32, b: f32, c: f32, d: f32) [2]?f32 {
    const p = d - a + 3 * (b - c);
    const q = 2 * (a - 2 * b + c);
    const r = b - a;
    const root = @sqrt(@max(0, q * q - 4 * p * r));
    // The two forms of the same solution: together they never divide by almost nothing.
    const k = -(q + std.math.copysign(root, q)) / 2;
    return .{ inside(k / p), inside(r / k) };
}

fn inside(t: f32) ?f32 {
    return if (t > 0 and t < 1) t else null;
}

fn test_outline(words: *Words, value: []const u8) Error!Outline {
    var outline: Outline = .{ .words = words, .matrix = .{} };
    try outline.parse(value);
    return outline;
}

fn expect_bounds(wanted: [4]f32, value: []const u8) !void {
    var room: [256]u32 = undefined;
    var words: Words = .{ .all = &room };
    const exact = (try test_outline(&words, value)).exact;
    const found = [4]f32{ exact.left, exact.top, exact.right, exact.bottom };
    for (wanted, found) |a, b| try std.testing.expectApproxEqAbs(a, b, 0.002);
}

test "svg_path: every letter goes where it says" {
    try expect_bounds(.{ 1, 2, 11, 12 }, "M1 2h10v10H1z");
    try expect_bounds(.{ 1, 2, 5, 9 }, "m1,2 4 0 0 7-4 0Z");
    // The points that pull reach 8, and the curve only 6.
    try expect_bounds(.{ 0, 0, 8, 6 }, "M0 0C0 8 8 8 8 0");
    try expect_bounds(.{ 0, 0, 16, 6 + 0 }, "M0 0C0 8 8 8 8 0c0 -0 8 0 8 0");
    try expect_bounds(.{ 0, -6, 16, 6 }, "M0 0C0 8 8 8 8 0S16-8 16 0");
    try expect_bounds(.{ 0, 0, 8, 4 }, "M0 0Q4 8 8 0");
    try expect_bounds(.{ 0, -4, 16, 4 }, "M0 0q4 8 8 0t8 0");
    try expect_bounds(.{ 0, -5, 10, 0 }, "M0 0a5 5 0 0110 0");
    try expect_bounds(.{ 0, 0, 10, 5 }, "M0 0A5 5 0 0 0 10 0");
    // Radii that do not reach.
    try expect_bounds(.{ 0, -5, 10, 0 }, "M0 0A1 1 0 0 1 10 0");
    // Three quarters of a circle around (5, 0).
    try expect_bounds(.{ 0, -5, 10, 5 }, "M0 0A5 5 0 1 1 5 5");
    // After closing, the next line starts where the part started.
    try expect_bounds(.{ 1, 1, 3, 3 }, "M1 1L2 3zl2 0");
}

test "svg_path: an outline is drawn up to a mistake, and refused when it goes too far" {
    var room: [16]u32 = undefined;
    var words: Words = .{ .all = &room };
    for ([_][]const u8{ "", "L1 1", "1 1", "M1", "M,,1 1", "x" }) |value| {
        words.used = 0;
        try std.testing.expect((try test_outline(&words, value)).exact.is_empty());
    }
    for ([_][]const u8{
        "M1 1L2 3x9 9", "M1 1L2 3 9", "M1 1L2 3a9 9 0 2 0 9 9", "M1 1L2 3,,9 9", "M1 1L2 3l",
    }) |value| {
        words.used = 0;
        const exact = (try test_outline(&words, value)).exact;
        try std.testing.expectEqual(Bounds{ .left = 1, .top = 1, .right = 2, .bottom = 3 }, exact);
    }
    for ([_][]const u8{ "M1e9 0", "M1e999 0", "M0 0L1-1e30" }) |value| {
        words.used = 0;
        try std.testing.expectError(error.TooLarge, test_outline(&words, value));
    }
    words.used = 0;
    try std.testing.expectError(error.NoRoom, test_outline(&words, "M0 0h1h1h1h1h1h1h1"));
}

test "svg_path: no line grows more than a transform says, and some line grows that much" {
    for ([_][]const u8{
        "scale(1 .05) rotate(45)", "rotate(30) scale(3 .2)", "skewX(60)", "scale(-2 5)",
        "matrix(1 2 3 4 5 6)",     "rotate(20) scale(4)",    "scale(0)",
    }) |value| {
        const matrix = parse_transform(value).?;
        var most: [3]f32 = @splat(0);
        for (0..720) |half_degree| {
            const angle = std.math.degreesToRadians(@as(f32, @floatFromInt(half_degree)) / 2);
            const point = matrix.apply(.{ .x = @cos(angle), .y = @sin(angle) });
            const x = point.x - matrix.e;
            const y = point.y - matrix.f;
            for (&most, [3]f32{ std.math.hypot(x, y), @abs(x), @abs(y) }) |*largest, now| {
                largest.* = @max(largest.*, now);
            }
        }
        const told = [1]f32{matrix.stretch()} ++ matrix.stretches();
        for (told, most) |wanted, found| {
            try std.testing.expectApproxEqRel(wanted, found, 1e-4);
        }
    }
}

test "svg_path: transforms are applied from the last to the first" {
    const point = parse_transform("translate(10) scale(2,3)").?.apply(.{ .x = 1, .y = 1 });
    try std.testing.expectEqual(Point{ .x = 12, .y = 3 }, point);
    const turned = parse_transform("rotate(90 1 1)").?.apply(.{ .x = 2, .y = 1 });
    try std.testing.expectApproxEqAbs(1, turned.x, 1e-6);
    try std.testing.expectApproxEqAbs(2, turned.y, 1e-6);
    const matrix = parse_transform("matrix(1 2 3 4 5 6),skewX(45)skewY(0)").?;
    const back = matrix.over(matrix.inverse().?).numbers();
    for (back, (Matrix{}).numbers()) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-5);
    const wrong = [_][]const u8{
        "scale", "scale(", "scale()", "turn(1)", "matrix(1)", "scale(1 2 3)",
    };
    for (wrong) |value|
        try std.testing.expectEqual(null, parse_transform(value));
    try std.testing.expectEqual(null, parse_transform("scale(0)").?.inverse());
}
