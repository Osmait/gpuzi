//! The time of day on a Mac, told when the minute changes. There is no alarm of the system that a
//! descriptor could bring, so the wait ends at the next whole minute.
//!
//! When somebody sets the clock, or the computer wakes up, this says it at the end of the minute
//! that it was waiting for, which is one minute late at most. The one of Linux says it at once.

const std = @import("std");
const stdx = @import("stdx");
const EventQueue = @import("../event.zig").EventQueue;
const PollList = @import("../poll_list.zig").PollList;
const now_ns = @import("../wayland.zig").now_ns;
const assert = stdx.assert;

/// `struct tm` of the C library, of which only the last but one is read.
const Parts = extern struct {
    fields: [9]c_int,
    offset_seconds: c_long,
    zone: ?[*:0]const u8,
};
extern "c" fn localtime_r(*const i64, *Parts) callconv(.c) ?*Parts;
extern "c" fn tzset() callconv(.c) void;

pub const WallClock = struct {
    /// The last minute that was told, since 1970.
    told: ?i64 = null,
    /// Not told yet since it was opened.
    is_behind: bool = true,

    pub fn init() error{ClockUnavailable}!WallClock {
        return .{};
    }

    pub fn deinit(clock: *WallClock) void {
        clock.* = undefined;
    }

    pub fn prepare_wait(_: *WallClock, list: *PollList) void {
        list.wake_by(now_ns() + until_next_minute(unix_time()));
    }

    pub fn after_wait(
        clock: *WallClock,
        _: *const PollList,
        queue: *EventQueue,
    ) error{ClockUnavailable}!void {
        const seconds = unix_time().sec;
        const minute = @divFloor(seconds, std.time.s_per_min);
        if (clock.told == minute) return;
        clock.told = minute;
        clock.is_behind = false;
        queue.push(now_ns(), .{ .time_of_day = local_seconds(seconds) });
    }
};

fn unix_time() std.c.timespec {
    var time: std.c.timespec = undefined;
    assert(std.c.clock_gettime(.REALTIME, &time) == 0);
    return time;
}

fn until_next_minute(time: std.c.timespec) u64 {
    const second: u64 = @intCast(@mod(time.sec, std.time.s_per_min));
    const passed = second * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
    assert(passed < std.time.ns_per_min);
    return std.time.ns_per_min - passed;
}

fn local_seconds(seconds: i64) u64 {
    var parts: Parts = undefined;
    // The user may have travelled.
    tzset();
    const offset = if (localtime_r(&seconds, &parts) == null) 0 else parts.offset_seconds;
    return @intCast(@max(0, seconds +| offset));
}

test "wall clock: the wait is until the next whole minute" {
    const half: u64 = std.time.ns_per_s / 2;
    try std.testing.expectEqual(std.time.ns_per_min, until_next_minute(.{ .sec = 60, .nsec = 0 }));
    const late: std.c.timespec = .{ .sec = 119, .nsec = half };
    try std.testing.expectEqual(half, until_next_minute(late));
}

test "wall clock: it tells the time once, and then nothing until the minute changes" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .time_of_day = true });
    var clock: WallClock = try .init();
    defer clock.deinit();
    const before = unix_time().sec;
    for (0..3) |_| {
        var list: PollList = .{};
        clock.prepare_wait(&list);
        try std.testing.expect(list.due_ns != null);
        try clock.after_wait(&list, &queue);
    }
    const told: i64 = @intCast(queue.pop().?.event.time_of_day);
    try std.testing.expect(@abs(told - before) <= std.time.s_per_day);
    // Two when the test ran across the minute.
    if (queue.pop() != null) try std.testing.expectEqual(null, queue.pop());
}
