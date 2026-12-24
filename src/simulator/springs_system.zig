//! Springs that are sent to one place after another, also while they move. The model is a weight
//! that is pulled step by step, and does not know the formula.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");

const ms = std.time.ns_per_ms;
/// How many steps of the model there are in the duration of a spring.
const steps = 200;

/// One axis of it, where time is counted in durations.
const Weight = struct {
    place: f64 = 0,
    speed: f64 = 0,

    fn pull(weight: Weight, to: f64, feel: core.SpringFeel) f64 {
        const around = std.math.tau;
        return around * around * (to - weight.place) -
            2 * (1 - @as(f64, feel.bounce)) * around * weight.speed;
    }

    fn after(weight: Weight, way: Weight, time: f64) Weight {
        return .{
            .place = weight.place + way.place * time,
            .speed = weight.speed + way.speed * time,
        };
    }

    fn change(weight: Weight, to: f64, feel: core.SpringFeel) Weight {
        return .{ .place = weight.speed, .speed = weight.pull(to, feel) };
    }

    /// The fourth order rule of Runge and Kutta.
    fn step(weight: *Weight, to: f64, feel: core.SpringFeel, time: f64) void {
        const one = weight.change(to, feel);
        const two = weight.after(one, time / 2).change(to, feel);
        const three = weight.after(two, time / 2).change(to, feel);
        const four = weight.after(three, time).change(to, feel);
        weight.place += time / 6 * (one.place + 2 * two.place + 2 * three.place + four.place);
        weight.speed += time / 6 * (one.speed + 2 * two.speed + 2 * three.speed + four.speed);
    }
};

pub const SpringsSystem = struct {
    pub const name = "springs";
    pub const checks = [_][]const u8{"ends_in_its_place"};
    /// The model takes many steps for each one.
    pub const events_divisor = 4;
    pub const Event = union(enum) {
        go: struct { x: i16, y: i16, duration_ms: u16, bounce_percent: u8 },
        wait_ms: u16,
    };
    pub const Options = struct {};
    pub const Situation = enum { sent_halfway, went_over, ended, without_bounce, without_time };
    const Situations = std.EnumArray(Situation, u64);

    spring: core.Spring([2]f32) = .at_rest(.{ 0, 0 }),
    weights: [2]Weight = @splat(.{}),
    to: [2]f32 = .{ 0, 0 },
    feel: core.SpringFeel = .{ .duration_ns = 0 },
    /// Of each axis, which side of its place it came from, and how much it had to go at the start.
    since: [2]f64 = .{ 0, 0 },
    way: [2]f64 = .{ 0, 0 },
    sent_ns: u64 = 0,
    now_ns: u64 = 0,
    is_moving: bool = false,
    situations: *Situations,

    pub fn random_options(_: *stdx.Prng) Options {
        return .{};
    }

    pub fn init(_: std.mem.Allocator, _: Options, situations: *Situations) !SpringsSystem {
        return .{ .situations = situations };
    }

    pub fn random_event(_: *const SpringsSystem, prng: *stdx.Prng) Event {
        if (prng.chance(30)) return .{ .go = .{
            .x = @as(i16, @intCast(prng.below(2001))) - 1000,
            .y = @as(i16, @intCast(prng.below(2001))) - 1000,
            .duration_ms = if (prng.chance(5)) 0 else @intCast(prng.between(50, 800)),
            .bounce_percent = if (prng.chance(30)) 0 else @intCast(prng.between(1, 90)),
        } };
        const longest: u32 = if (prng.chance(70)) 60 else 3000;
        return .{ .wait_ms = @intCast(prng.between(0, longest)) };
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .go => |go| {
                var result = go;
                if (go.bounce_percent > 0) {
                    result.bounce_percent = 0;
                } else if (go.y != 0) {
                    result.y = 0;
                } else return null;
                return .{ .go = result };
            },
            .wait_ms => |wait| return if (wait == 0) null else .{ .wait_ms = wait / 2 },
        }
    }

    pub fn apply(system: *SpringsSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .go => |go| system.send(.{ @floatFromInt(go.x), @floatFromInt(go.y) }, .{
                .duration_ns = go.duration_ms * @as(u64, ms),
                .bounce = @as(f32, @floatFromInt(@min(go.bounce_percent, 90))) / 100,
            }),
            .wait_ms => |wait| {
                system.now_ns += wait * @as(u64, ms);
                if (system.is_moving) system.turn(wait);
            },
        }
        try system.compare();
        const value = system.spring.value(system.now_ns);
        return @as(u64, @as(u32, @bitCast(value[0]))) << 32 | @as(u32, @bitCast(value[1]));
    }

    fn send(system: *SpringsSystem, to: [2]f32, feel: core.SpringFeel) void {
        if (system.is_moving) system.note(.sent_halfway);
        if (feel.bounce == 0) system.note(.without_bounce);
        // The speed of the model is for each duration, which changes.
        const before: f64 = @floatFromInt(system.feel.duration_ns);
        const after: f64 = @floatFromInt(feel.duration_ns);
        for (&system.weights, &system.since, &system.way, to) |*weight, *since, *way, goal| {
            weight.speed = if (before == 0) 0 else weight.speed * after / before;
            since.* = weight.place - goal;
            way.* = 2 * @abs(since.*) + @abs(weight.speed) / std.math.tau;
            if (after == 0) weight.* = .{ .place = goal };
        }
        if (after == 0) system.note(.without_time);
        system.spring.go(to, system.now_ns, feel);
        system.to = to;
        system.feel = feel;
        system.sent_ns = system.now_ns;
        system.is_moving = after > 0;
    }

    fn turn(system: *SpringsSystem, wait: u16) void {
        const duration: f64 = @floatFromInt(system.feel.duration_ns);
        const time = @as(f64, @floatFromInt(wait)) * ms / duration;
        const count: u32 = @intFromFloat(@ceil(time * steps));
        for (&system.weights, system.to, system.since, system.way) |*weight, to, since, way| {
            for (0..count) |_| {
                // It has been still for a long time.
                if (@abs(weight.place - to) + @abs(weight.speed) < way * 1e-6) break;
                weight.step(to, system.feel, time / @as(f64, @floatFromInt(count)));
                const away = weight.place - to;
                if (@abs(away) > 1 and away * since < 0) system.note(.went_over);
            }
        }
    }

    fn compare(system: *SpringsSystem) !void {
        const value = system.spring.value(system.now_ns);
        if (system.spring.is_moving(system.now_ns)) {
            if (!system.is_moving) return error.MovesWithoutReason;
            // Far more than any of them needs.
            const damping = 1 - @as(f64, system.feel.bounce);
            const passed: f64 = @floatFromInt(system.now_ns - system.sent_ns);
            const duration: f64 = @floatFromInt(system.feel.duration_ns);
            if (passed / duration * damping > 3) return error.DoesNotEnd;
            for (value, system.weights, system.way) |place, weight, way| {
                const wrong = @abs(place - weight.place);
                if (wrong > 0.001 + way * 0.0001) return error.AnotherPlace;
            }
            return;
        }
        for (value, system.to, &system.weights, system.way) |place, to, *weight, way| {
            if (place != to) return error.NotInItsPlace;
            // What nobody sees may be left of it, and no more.
            if (@abs(weight.place - to) > 0.001 + way * 0.0011) return error.EndsWithAJump;
            weight.* = .{ .place = to };
        }
        if (system.is_moving) system.note(.ended);
        system.is_moving = false;
    }

    fn note(system: *SpringsSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }
};
