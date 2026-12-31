//! A value that goes from one place to another in some time (ADR 0039). Nobody here looks at a
//! clock: whoever asks says what time it is, from the queue.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const Easing = enum {
    linear,
    /// Fast at the start and slow at the end, for what answers the user.
    ease_out,
    /// Slow at both ends, for what moves by itself.
    ease_in_out,

    /// From 0 to 1, for a part of the time from 0 to 1. One outside of that is the nearest of both.
    pub fn apply(easing: Easing, time: f32) f32 {
        const part = std.math.clamp(time, 0, 1);
        return switch (easing) {
            .linear => part,
            .ease_out => 1 - (1 - part) * (1 - part) * (1 - part),
            .ease_in_out => if (part < 0.5)
                4 * part * part * part
            else
                1 - 4 * (1 - part) * (1 - part) * (1 - part),
        };
    }
};

/// Of a number (`f32`), a point (`[2]f32`) or a color (`scene.Color`).
pub fn Transition(comptime T: type) type {
    comptime assert(T == f32 or T == [2]f32 or T == scene.Color);
    return struct {
        const Self = @This();

        from: T,
        to: T,
        start_ns: u64 = 0,
        duration_ns: u64 = 0,
        easing: Easing = .ease_out,

        /// Already where it goes, and still.
        pub fn at_rest(still: T) Self {
            return .{ .from = still, .to = still };
        }

        /// Goes to `to` from where it is now, so a change halfway does not jump.
        pub fn go(transition: *Self, to: T, now_ns: u64, duration_ns: u64) void {
            transition.from = transition.value(now_ns);
            transition.to = to;
            transition.start_ns = now_ns;
            transition.duration_ns = duration_ns;
        }

        pub fn value(transition: Self, now_ns: u64) T {
            const eased = transition.easing.apply(transition.part(now_ns));
            return mix(T, transition.from, transition.to, eased);
        }

        /// While it moves, whoever shows it asks for the next frame.
        pub fn is_moving(transition: Self, now_ns: u64) bool {
            // It was sent to where it already was.
            if (std.meta.eql(transition.from, transition.to)) return false;
            return transition.part(now_ns) < 1;
        }

        fn part(transition: Self, now_ns: u64) f32 {
            if (now_ns <= transition.start_ns) return if (transition.duration_ns == 0) 1 else 0;
            const passed = now_ns - transition.start_ns;
            if (passed >= transition.duration_ns) return 1;
            const duration: f64 = @floatFromInt(transition.duration_ns);
            return @floatCast(@as(f64, @floatFromInt(passed)) / duration);
        }
    };
}

fn mix(comptime T: type, from: T, to: T, part: f32) T {
    if (part == 1) return to;
    return switch (T) {
        f32 => mix_number(from, to, part),
        [2]f32 => .{ mix_number(from[0], to[0], part), mix_number(from[1], to[1], part) },
        scene.Color => .{
            .red = mix_byte(from.red, to.red, part),
            .green = mix_byte(from.green, to.green, part),
            .blue = mix_byte(from.blue, to.blue, part),
            .alpha = mix_byte(from.alpha, to.alpha, part),
        },
        else => comptime unreachable,
    };
}

fn mix_number(from: f32, to: f32, part: f32) f32 {
    return from + (to - from) * part;
}

fn mix_byte(from: u8, to: u8, part: f32) u8 {
    const value = mix_number(@floatFromInt(from), @floatFromInt(to), part);
    return @intFromFloat(@round(std.math.clamp(value, 0, 255)));
}

const ms = 1_000_000;

test "transition: from where it is to where it goes, in its time, and then still" {
    var opacity: Transition(f32) = .at_rest(0);
    opacity.easing = .linear;
    try std.testing.expect(!opacity.is_moving(5 * ms));
    opacity.go(1, 10 * ms, 100 * ms);
    try std.testing.expectEqual(0, opacity.value(10 * ms));
    try std.testing.expectEqual(0.25, opacity.value(35 * ms));
    try std.testing.expect(opacity.is_moving(109 * ms));
    try std.testing.expectEqual(1, opacity.value(110 * ms));
    try std.testing.expect(!opacity.is_moving(110 * ms));
    // A time before the start is the start.
    try std.testing.expectEqual(0, opacity.value(0));
}

test "transition: a change halfway goes on from where it was" {
    var place: Transition([2]f32) = .at_rest(.{ 0, 0 });
    place.easing = .linear;
    place.go(.{ 100, 40 }, 0, 100 * ms);
    place.go(.{ 0, 0 }, 50 * ms, 100 * ms);
    try std.testing.expectEqual([2]f32{ 50, 20 }, place.value(50 * ms));
    try std.testing.expectEqual([2]f32{ 25, 10 }, place.value(100 * ms));
    try std.testing.expectEqual([2]f32{ 0, 0 }, place.value(150 * ms));
}

test "transition: sent to where it is, it does not move" {
    var place: Transition([2]f32) = .at_rest(.{ 7, 40.1 });
    place.go(.{ 7, 40.1 }, 10 * ms, 100 * ms);
    try std.testing.expect(!place.is_moving(10 * ms));
    try std.testing.expect(!place.is_moving(50 * ms));
    try std.testing.expectEqual([2]f32{ 7, 40.1 }, place.value(50 * ms));
    place.go(.{ 7, 41 }, 60 * ms, 100 * ms);
    try std.testing.expect(place.is_moving(60 * ms));
}

test "transition: colors mix channel by channel, and no time is no transition" {
    const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255, .alpha = 255 };
    var fill: Transition(scene.Color) = .at_rest(black);
    fill.easing = .linear;
    fill.go(white, 0, 10 * ms);
    const gray: scene.Color = .{ .red = 128, .green = 128, .blue = 128 };
    try std.testing.expectEqual(gray, fill.value(5 * ms));
    fill.go(black, 20 * ms, 0);
    try std.testing.expectEqual(black, fill.value(20 * ms));
    try std.testing.expect(!fill.is_moving(20 * ms));
}

test "transition: every easing starts at 0, ends at 1 and never goes back" {
    for (std.enums.values(Easing)) |easing| {
        try std.testing.expectEqual(0, easing.apply(0));
        try std.testing.expectEqual(1, easing.apply(1));
        var last: f32 = 0;
        for (1..101) |step| {
            const now = easing.apply(@as(f32, @floatFromInt(step)) / 100);
            try std.testing.expect(now >= last and now <= 1);
            last = now;
        }
    }
}

test "transition: a part of the time before its start or after its end is the nearest one" {
    for (std.enums.values(Easing)) |easing| {
        try std.testing.expectEqual(0, easing.apply(-0.5));
        try std.testing.expectEqual(1, easing.apply(1.0001));
        try std.testing.expectEqual(1, easing.apply(std.math.inf(f32)));
    }
}
