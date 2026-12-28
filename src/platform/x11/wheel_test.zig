//! The wheel in X11, whose place the server tells when it is asked, with what happened after the
//! steps that are still on their way.

const std = @import("std");
const stdx = @import("stdx");
const pretended = @import("pretended.zig");
const Fixture = @import("window_test.zig").Fixture;
const expect_equal = std.testing.expectEqual;

const moved = 6;
const entered = 7;
const left = 8;
/// What the server counts for each step, and how far the app goes with it.
const step = 120;
const step_length = 45;

const Class = extern struct { kind: u16, size: u16, source: u16, number: u16 };

/// One pointer with one wheel, as the server answers it.
const Device = extern struct {
    /// Its number, what it is, the keyboard that goes with it, its classes and its name.
    head: [6]u16 = .{ 2, 1, 3, 2, 4, 1 },
    name: [4]u8 = "mice".*,
    scroll: Class = .{ .kind = 3, .size = 6, .source = 4, .number = 3 },
    direction: [4]u16 = .{ 1, 0, 0, 0 },
    step: [2]u32 = .{ step, 0 },
    valuator: Class = .{ .kind = 2, .size = 11, .source = 4, .number = 3 },
    before: [5]u32 = @splat(0),
    place: i32 = 0,
    after: [3]u32 = @splat(0),
};

const Mouse = struct {
    fixture: Fixture,
    device: Device = .{},

    fn init(mouse: *Mouse) !void {
        mouse.device = .{};
        try mouse.fixture.init();
        pretended.devices = std.mem.asBytes(&mouse.device);
    }

    fn deinit(mouse: *Mouse) void {
        pretended.devices = "";
        mouse.fixture.deinit();
    }

    fn say(mouse: *Mouse, kind: u16) void {
        var event: [80]u8 align(4) = @splat(0);
        mouse.fill(&event, kind);
        pretended.say(&event);
    }

    fn fill(mouse: *const Mouse, event: []align(4) u8, kind: u16) void {
        event[0] = 35;
        event[1] = pretended.first_major;
        event[4..8].* = @bitCast(@as(u32, @intCast((event.len - 32) / 4)));
        event[8..10].* = @bitCast(kind);
        event[24..28].* = @bitCast(mouse.fixture.id());
    }

    /// Over the window. The place goes on also over other programs, without this.
    fn turn(mouse: *Mouse, steps: i32) void {
        mouse.device.place += steps * step;
        var event: [92]u8 align(4) = @splat(0);
        mouse.fill(&event, moved);
        event[50..52].* = @bitCast(@as(u16, 1));
        event[80] = 1 << 3;
        event[84..88].* = @bitCast(mouse.device.place);
        pretended.say(&event);
    }

    /// Checks how far each one went, in steps, one after the other.
    fn expect_scrolled(mouse: *Mouse, wanted: []const i32) !void {
        try mouse.fixture.hear();
        pretended.forget();
        var count: usize = 0;
        while (mouse.fixture.queue.pop()) |entry| switch (entry.event) {
            .input => |input| if (input == .scrolled) {
                if (count == wanted.len) return error.ScrolledTooMuch;
                const length: f32 = @floatFromInt(wanted[count] * step_length);
                try expect_equal(length, input.scrolled.y);
                count += 1;
            },
            else => {},
        };
        try expect_equal(wanted.len, count);
    }
};

test "x11: a wheel that turns while the pointer enters never scrolls the other way" {
    var mouse: Mouse = undefined;
    try mouse.init();
    defer mouse.deinit();
    mouse.say(entered);
    for (0..3) |_| mouse.turn(1);
    // Nobody knows where it was before the first one.
    try mouse.expect_scrolled(&.{ 1, 1 });
    // From there on it is known, and it is asked again when it enters again.
    mouse.turn(-1);
    try mouse.expect_scrolled(&.{-1});
    mouse.say(left);
    mouse.device.place += 7 * step;
    mouse.say(entered);
    try mouse.expect_scrolled(&.{});
    mouse.turn(1);
    try mouse.expect_scrolled(&.{1});
}

/// The app is busy for some moments, and hears of all that happened meanwhile at once.
fn turn_at_random(prng: *stdx.Prng) !void {
    var mouse: Mouse = undefined;
    try mouse.init();
    defer mouse.deinit();
    var is_over = false;
    for (0..30) |_| {
        var wanted: [12]i32 = undefined;
        var count: usize = 0;
        // Whether it came in and has not turned since, in this same moment.
        var is_new = false;
        for (0..prng.below(12)) |_| {
            const steps: i32 = if (prng.chance(50)) 1 + @as(i32, @intCast(prng.below(2))) else -1;
            if (prng.chance(30)) {
                is_over = !is_over;
                is_new = is_over;
                mouse.say(if (is_over) entered else left);
            } else if (is_over) {
                mouse.turn(steps);
                if (!is_new) {
                    wanted[count] = steps;
                    count += 1;
                }
                is_new = false;
            } else mouse.device.place += steps * step;
        }
        try mouse.expect_scrolled(wanted[0..count]);
    }
}

test "x11: every step of a wheel is heard as it was, but one that came with the pointer" {
    for (0..100) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        try turn_at_random(&prng);
    }
}
