//! The time of day on Windows, told when the minute changes. As on a Mac, the wait ends at the next
//! whole minute, so a clock that somebody sets is told one minute late at most.

const std = @import("std");
const stdx = @import("stdx");
const win32 = @import("win32.zig");
const EventQueue = @import("../event.zig").EventQueue;
const PollList = @import("../poll_list.zig").PollList;
const now_ns = @import("../clock.zig").now_ns;

/// Windows counts from 1601, in steps of 100 ns.
const steps_per_second = 10_000_000;
const seconds_before_1970 = 11_644_473_600;

pub const WallClock = struct {
    /// The last minute that was told, since 1601.
    told: ?u64 = null,
    /// Not told yet since it was opened.
    is_behind: bool = true,

    pub fn init() error{ClockUnavailable}!WallClock {
        return .{};
    }

    pub fn deinit(clock: *WallClock) void {
        clock.* = undefined;
    }

    pub fn prepare_wait(_: *WallClock, list: *PollList) void {
        list.wake_by(now_ns() + until_next_minute(steps_now()));
    }

    pub fn after_wait(
        clock: *WallClock,
        _: *const PollList,
        queue: *EventQueue,
    ) error{ClockUnavailable}!void {
        const steps = steps_now();
        const minute = steps / (steps_per_second * std.time.s_per_min);
        if (clock.told == minute) return;
        clock.told = minute;
        clock.is_behind = false;
        queue.push(now_ns(), .{ .time_of_day = local_seconds(steps) });
    }
};

fn steps_now() u64 {
    var steps: u64 = 0;
    win32.GetSystemTimeAsFileTime(&steps);
    return steps;
}

fn until_next_minute(steps: u64) u64 {
    const whole = steps_per_second * std.time.s_per_min;
    return (whole - steps % whole) * 100;
}

fn local_seconds(steps: u64) u64 {
    var local: u64 = 0;
    if (win32.FileTimeToLocalFileTime(&steps, &local) == 0) local = steps;
    return local / steps_per_second -| seconds_before_1970;
}

test "windows clock: it waits for the end of the minute, and says the time once" {
    const whole = steps_per_second * std.time.s_per_min;
    try std.testing.expectEqual(std.time.ns_per_min, until_next_minute(whole * 7));
    try std.testing.expectEqual(100, until_next_minute(whole * 7 - 1));
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, 16);
    defer queue.deinit(allocator);
    queue.want(.{ .time_of_day = true });
    var clock: WallClock = try .init();
    defer clock.deinit();
    var list: PollList = .{};
    clock.prepare_wait(&list);
    try std.testing.expect(list.due_ns.? <= now_ns() + std.time.ns_per_min);
    try clock.after_wait(&list, &queue);
    // After 2020 and before 2100.
    const said = queue.pop().?.event.time_of_day;
    try std.testing.expect(said > 1_577_836_800 and said < 4_102_444_800);
    try std.testing.expect(!clock.is_behind);
}
