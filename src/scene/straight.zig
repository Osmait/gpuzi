//! Points that follow one another so close to a straight line that nobody sees the difference
//! become that line. A chart has thousands of them, and most are less than a pixel apart.
//!
//! It remembers nothing of the points that it leaves out: only between which two directions the
//! line has to go to pass close to all of them.

const std = @import("std");
const Point = @import("svg_path.zig").Point;

pub const Straight = struct {
    /// How far a point that is left out may be from the line.
    tolerance: f32,
    /// How much, in radians, a piece that is left out may turn from the line. The sides of a wide
    /// line are far from its middle, and there a small turn is seen.
    bend: f32,
    from: Point = .{ .x = 0, .y = 0 },
    to: Point = .{ .x = 0, .y = 0 },
    /// The line goes between both, from the first one against the clock.
    low: Point = undefined,
    high: Point = undefined,
    is_empty: bool = true,

    pub fn start(straight: *Straight, at: Point) void {
        straight.from = at;
        straight.to = at;
        straight.is_empty = true;
    }

    /// Goes on to another point. False when the line cannot, and then it is still as it was: it
    /// has to be drawn, and another one starts where it ends.
    pub fn add(straight: *Straight, next: Point) bool {
        const piece = between(straight.to, next);
        if (piece.x == 0 and piece.y == 0) return true;
        const whole = between(straight.from, next);
        if (!straight.is_empty) {
            // Written so that what is not a number ends the line too.
            const is_close = cross(straight.low, whole) >= 0 and cross(whole, straight.high) >= 0;
            const turned = @abs(cross(piece, whole));
            // Back at the start there is no direction any more, and all of these are zero.
            const ahead = dot(piece, whole);
            if (!(is_close and ahead > 0 and turned <= straight.bend * ahead)) return false;
        }
        straight.narrow(piece, straight.bend);
        const distance = @sqrt(dot(whole, whole));
        // One that is closer than that to the start says nothing of where the line goes.
        if (distance > straight.tolerance) {
            straight.narrow(whole, straight.tolerance / distance);
        }
        straight.to = next;
        return true;
    }

    /// The line has to go within this many radians of a direction, and they are few.
    fn narrow(straight: *Straight, way: Point, radians: f32) void {
        const low: Point = .{ .x = way.x + radians * way.y, .y = way.y - radians * way.x };
        const high: Point = .{ .x = way.x - radians * way.y, .y = way.y + radians * way.x };
        if (straight.is_empty) {
            straight.low = low;
            straight.high = high;
            straight.is_empty = false;
            return;
        }
        if (cross(straight.low, low) > 0) straight.low = low;
        if (cross(high, straight.high) > 0) straight.high = high;
    }
};

fn between(a: Point, b: Point) Point {
    return .{ .x = b.x - a.x, .y = b.y - a.y };
}

fn cross(a: Point, b: Point) f32 {
    return a.x * b.y - a.y * b.x;
}

fn dot(a: Point, b: Point) f32 {
    return a.x * b.x + a.y * b.y;
}

test "straight: no point is left out that is further than it may be" {
    var prng: std.Random.DefaultPrng = .init(3);
    const random = prng.random();
    var left_out: u32 = 0;
    for (0..400) |_| {
        const tolerance = 0.02 + random.float(f32) * 0.2;
        const noise = random.float(f32) * 0.3;
        const step = 0.1 + random.float(f32) * 2;
        var straight: Straight = .{ .tolerance = tolerance, .bend = 0.02 + random.float(f32) };
        var points: [60]Point = undefined;
        for (&points, 0..) |*point, index| {
            const x = @as(f32, @floatFromInt(index)) * step;
            point.* = .{ .x = x, .y = 9 * @sin(x / 9) + (random.float(f32) - 0.5) * noise };
        }
        straight.start(points[0]);
        var first: usize = 0;
        for (points[1..], 1..) |point, index| {
            if (straight.add(point)) continue;
            try expect_close(points[first..index], tolerance);
            left_out += @intCast(index - first - 2 + 1);
            first = index - 1;
            straight.start(points[first]);
            try std.testing.expect(straight.add(point));
        }
        try expect_close(points[first..], tolerance);
    }
    try std.testing.expect(left_out > 1_000);
}

fn expect_close(points: []const Point, tolerance: f32) !void {
    const whole = between(points[0], points[points.len - 1]);
    const length = @sqrt(dot(whole, whole));
    var done: f32 = 0;
    for (points) |point| {
        const place = between(points[0], point);
        try std.testing.expect(@abs(cross(whole, place)) / length <= tolerance * 1.05 + 1e-4);
        // They are in their order, so nothing goes back and forth.
        const along = dot(whole, place) / length;
        try std.testing.expect(along >= done - 1e-4);
        done = along;
    }
}

test "straight: a corner and a way back are never lost" {
    var straight: Straight = .{ .tolerance = 0.05, .bend = 0.5 };
    straight.start(.{ .x = 0, .y = 0 });
    try std.testing.expect(straight.add(.{ .x = 10, .y = 0 }));
    try std.testing.expect(straight.add(.{ .x = 20, .y = 0.01 }));
    try std.testing.expect(!straight.add(.{ .x = 19, .y = 0.01 }));
    try std.testing.expect(!straight.add(.{ .x = 20, .y = 5 }));
    try std.testing.expect(!straight.add(.{ .x = std.math.nan(f32), .y = 0 }));
    try std.testing.expectEqual(20, straight.to.x);
    // Also when it goes back to where it started.
    straight.start(.{ .x = 20, .y = 60 });
    try std.testing.expect(straight.add(.{ .x = 20, .y = 10 }));
    try std.testing.expect(!straight.add(.{ .x = 20, .y = 60 }));
    try std.testing.expectEqual(10, straight.to.y);
}
