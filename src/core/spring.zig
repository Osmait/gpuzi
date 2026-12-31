//! A value that goes to its place as a spring does (ADR 0126). Unlike a `Transition`, it keeps its
//! speed when it is sent somewhere else halfway, so what a hand moves goes on without a kink. As
//! there, whoever asks says what time it is.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const SpringFeel = struct {
    /// About how long it takes to get there. What it bounces comes after.
    duration_ns: u64 = 350 * std.time.ns_per_ms,
    /// 0 comes to its place without going over it, and `bounce_max` hardly stops. One outside of
    /// that is the nearest of both.
    bounce: f32 = 0.15,

    pub const bounce_max = 0.9;

    /// How fast it swings, in radians for each second.
    fn frequency(feel: SpringFeel) f64 {
        const duration: f64 = @floatFromInt(feel.duration_ns);
        return std.math.tau * std.time.ns_per_s / duration;
    }

    /// Of 1 it never goes over its place.
    fn damping(feel: SpringFeel) f64 {
        return 1 - @as(f64, feel.bounce);
    }
};

/// Of a number (`f32`), a point (`[2]f32`) or a color (`scene.Color`). A number may go over its
/// place, also when that is less than zero, so a width needs a `@max`. A color stays a color.
pub fn Spring(comptime T: type) type {
    comptime assert(T == f32 or T == [2]f32 or T == scene.Color);
    const Parts = [
        switch (T) {
            f32 => 1,
            [2]f32 => 2,
            else => 4,
        }
    ]f64;
    return struct {
        const Self = @This();

        from: [parts_count]f32,
        /// How much of each part it changed in a second when it was sent.
        speed: [parts_count]f32 = @splat(0),
        to: T,
        start_ns: u64 = 0,
        feel: SpringFeel = .{ .duration_ns = 0 },

        const parts_count = @typeInfo(Parts).array.len;

        /// Already where it goes, and still.
        pub fn at_rest(still: T) Self {
            return .{ .from = narrow(parts_of(still)), .to = still };
        }

        /// Goes to `to` from where it is now and as fast as it is going now.
        pub fn go(spring: *Self, to: T, now_ns: u64, feel: SpringFeel) void {
            const now = spring.state(now_ns);
            spring.* = .{
                .from = narrow(now.place),
                .speed = narrow(now.speed),
                .to = to,
                .start_ns = now_ns,
                .feel = .{
                    .duration_ns = feel.duration_ns,
                    // What is no number does not bounce.
                    .bounce = if (feel.bounce > 0) @min(feel.bounce, SpringFeel.bounce_max) else 0,
                },
            };
        }

        pub fn value(spring: Self, now_ns: u64) T {
            if (!spring.is_moving(now_ns)) return spring.to;
            const place = spring.state(now_ns).place;
            return switch (T) {
                f32 => @floatCast(place[0]),
                [2]f32 => narrow(place),
                scene.Color => .{
                    .red = byte(place[0]),
                    .green = byte(place[1]),
                    .blue = byte(place[2]),
                    .alpha = byte(place[3]),
                },
                else => comptime unreachable,
            };
        }

        /// While it moves, whoever shows it asks for the next frame.
        pub fn is_moving(spring: Self, now_ns: u64) bool {
            if (spring.feel.duration_ns == 0) return false;
            // It was sent to where it already was, and nothing pushes it away from there.
            const is_still = std.mem.allEqual(f32, &spring.speed, 0);
            const is_there = std.meta.eql(spring.from, narrow(parts_of(spring.to)));
            if (is_still and is_there) return false;
            return spring.swung(now_ns) < rest_after(spring.feel.damping());
        }

        const State = struct { place: Parts, speed: Parts };

        /// The exact answer for a weight in a spring, so it is the same at any number of frames.
        fn state(spring: Self, now_ns: u64) State {
            const goal = parts_of(spring.to);
            if (!spring.is_moving(now_ns)) return .{ .place = goal, .speed = @splat(0) };
            const frequency = spring.feel.frequency();
            const damping = spring.feel.damping();
            const angle = spring.swung(now_ns);
            const fading = @exp(-damping * angle);
            const swing = @sqrt(1 - damping * damping);
            const cosine = @cos(swing * angle);
            // It does not swing at all without bounce, and this is where it goes to.
            const sine = if (swing < 1e-4) angle else @sin(swing * angle) / swing;
            var result: State = undefined;
            for (&result.place, &result.speed, goal, spring.from, spring.speed) |
                *place,
                *speed,
                to,
                from,
                speed_first,
            | {
                const away = from - to;
                const push = speed_first / frequency;
                place.* = to + fading * (away * (cosine + damping * sine) + push * sine);
                speed.* = frequency * fading * (push * (cosine - damping * sine) - away * sine);
            }
            return result;
        }

        /// How far around it is, as time in radians.
        fn swung(spring: Self, now_ns: u64) f64 {
            const passed: f64 = @floatFromInt(now_ns -| spring.start_ns);
            return spring.feel.frequency() * passed / std.time.ns_per_s;
        }

        fn parts_of(whole: T) Parts {
            return switch (T) {
                f32 => .{whole},
                [2]f32 => .{ whole[0], whole[1] },
                scene.Color => .{
                    @floatFromInt(whole.red),
                    @floatFromInt(whole.green),
                    @floatFromInt(whole.blue),
                    @floatFromInt(whole.alpha),
                },
                else => comptime unreachable,
            };
        }

        fn narrow(parts: Parts) [parts_count]f32 {
            var result: [parts_count]f32 = undefined;
            for (&result, parts) |*small, part| small.* = @floatCast(part);
            return result;
        }
    };
}

/// When less than a thousandth of the way is left, which nobody sees. The way left is never more
/// than `(1 + angle) * exp(-damping * angle)` of it, and this is where that is a thousandth.
fn rest_after(damping: f64) f64 {
    var angle: f64 = 10;
    // Each time it is at least twice as near, also with the least damping.
    for (0..8) |_| angle = (@log(1000.0) + @log(1 + angle)) / damping;
    return angle;
}

fn byte(part: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(part, 0, 255)));
}

const ms = std.time.ns_per_ms;

test "spring: it starts where it was, and ends exactly in its place" {
    var width: Spring(f32) = .at_rest(10);
    try std.testing.expect(!width.is_moving(3 * ms));
    width.go(110, 5 * ms, .{ .duration_ns = 100 * ms, .bounce = 0 });
    try std.testing.expectEqual(10, width.value(5 * ms));
    // A time before the start is the start.
    try std.testing.expectEqual(10, width.value(0));
    var last: f32 = 10;
    var time: u64 = 6 * ms;
    while (width.is_moving(time)) : (time += ms) {
        const now = width.value(time);
        try std.testing.expect(now >= last and now <= 110);
        last = now;
    }
    try std.testing.expect(last > 109.8);
    try std.testing.expect(time < 200 * ms);
    try std.testing.expectEqual(110, width.value(time));
}

test "spring: sent to where it is, it moves only if it was passing by" {
    const Point = Spring([2]f32);
    for ([_]f32{ 0, 0.15, SpringFeel.bounce_max }) |bounce| {
        const feel: SpringFeel = .{ .bounce = bounce };
        // A tenth is not the same in 32 bits and in 64.
        var place: Point = .at_rest(.{ 40.1, 0 });
        place.go(.{ 40.1, 0 }, 5 * ms, feel);
        try std.testing.expect(!place.is_moving(5 * ms));
        try std.testing.expectEqual([2]f32{ 40.1, 0 }, place.value(6 * ms));
        // One part of two has somewhere to go.
        place.go(.{ 40.1, 1 }, 10 * ms, feel);
        try std.testing.expect(place.is_moving(10 * ms));
        const now = place.value(60 * ms);
        place.go(now, 60 * ms, feel);
        try std.testing.expect(place.is_moving(60 * ms));
        try std.testing.expect(place.value(80 * ms)[1] > now[1]);
        try std.testing.expect(!place.is_moving(60_000 * ms));
    }
    var fill: Spring(scene.Color) = .at_rest(.{ .red = 1, .green = 2, .blue = 3 });
    fill.go(fill.to, 0, .{});
    try std.testing.expect(!fill.is_moving(0));
}

test "spring: with bounce it goes over its place and comes back" {
    var place: Spring([2]f32) = .at_rest(.{ 0, 100 });
    place.go(.{ 100, 0 }, 0, .{ .duration_ns = 100 * ms, .bounce = 0.5 });
    var most: f32 = 0;
    var least: f32 = 100;
    for (0..400) |time| {
        const now = place.value(time * ms);
        most = @max(most, now[0]);
        least = @min(least, now[1]);
    }
    // exp(-pi * 0.5 / sqrt(0.75)) of the way.
    try std.testing.expectApproxEqAbs(116.3, most, 0.2);
    try std.testing.expectApproxEqAbs(-16.3, least, 0.2);
    try std.testing.expectEqual([2]f32{ 100, 0 }, place.value(400 * ms));
}

test "spring: sent back halfway it goes on a little first" {
    var width: Spring(f32) = .at_rest(0);
    width.go(100, 0, .{ .duration_ns = 200 * ms, .bounce = 0 });
    const before = width.value(40 * ms);
    width.go(0, 40 * ms, .{ .duration_ns = 200 * ms, .bounce = 0 });
    try std.testing.expectApproxEqAbs(before, width.value(40 * ms), 0.001);
    try std.testing.expect(width.value(45 * ms) > before);
    try std.testing.expectEqual(0, width.value(1000 * ms));
}

test "spring: a color stays a color, and no time is no spring" {
    const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
    var fill: Spring(scene.Color) = .at_rest(black);
    fill.go(white, 0, .{ .duration_ns = 100 * ms, .bounce = SpringFeel.bounce_max });
    // Where it would be over white.
    try std.testing.expectEqual(white, fill.value(55 * ms));
    try std.testing.expect(fill.is_moving(55 * ms));
    fill.go(black, 60 * ms, .{ .duration_ns = 0 });
    try std.testing.expect(!fill.is_moving(60 * ms));
    try std.testing.expectEqual(black, fill.value(60 * ms));
}

test "spring: a color fades with one that goes over its place" {
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255, .alpha = 200 };
    var seen: Spring(f32) = .at_rest(0);
    for ([_]f32{ 1, 0 }, 0..) |to, index| {
        const start = index * std.time.ns_per_s;
        seen.go(to, start, .{ .bounce = 0.5 });
        var goes_over = false;
        var time = start;
        while (seen.is_moving(time)) : (time += 4 * ms) {
            const now = seen.value(time);
            if (now >= 0 and now <= 1) continue;
            goes_over = true;
            const alpha: u8 = if (now > 1) 200 else 0;
            try std.testing.expectEqual(alpha, white.faded(now).alpha);
        }
        try std.testing.expect(goes_over);
    }
    try std.testing.expectEqual(white, white.faded(std.math.nan(f32)));
}

test "spring: a bounce that there is not is the nearest one that there is" {
    const cases = [_][2]f32{
        .{ -1, 0 },                    .{ std.math.nan(f32), 0 },
        .{ 1, SpringFeel.bounce_max }, .{ std.math.inf(f32), SpringFeel.bounce_max },
        .{ -std.math.inf(f32), 0 },    .{ 0.3, 0.3 },
    };
    for (cases) |case| {
        var one: Spring(f32) = .at_rest(0);
        one.go(100, 0, .{ .bounce = case[0] });
        var other: Spring(f32) = .at_rest(0);
        other.go(100, 0, .{ .bounce = case[1] });
        for (0..40) |step| {
            try std.testing.expectEqual(other.value(step * 20 * ms), one.value(step * 20 * ms));
        }
    }
}
