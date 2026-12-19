//! The time of day, told when the minute changes and at no other moment. It also wakes up when
//! somebody sets the clock and when the computer comes back from sleep. A timer of the app would
//! miss both, because it measures how much time passes and not what time it is.

const std = @import("std");
const libraries = @import("libraries");
const stdx = @import("stdx");
const EventQueue = @import("event.zig").EventQueue;
const PollList = @import("poll_list.zig").PollList;
const now_ns = @import("wayland.zig").now_ns;
const linux = std.os.linux;
const assert = stdx.assert;

/// Nobody sets the clock twice in the microseconds of one try. The others are for bad luck.
const tries_max = 4;

pub const WallClock = struct {
    descriptor: std.c.fd_t,
    /// In the list of the wait that goes on.
    place: ?PollList.Place = null,
    /// Not told yet since it was opened, or the alarm may be for a wrong time.
    is_behind: bool = true,

    pub fn init() error{ClockUnavailable}!WallClock {
        const flags: linux.TFD = .{ .NONBLOCK = true, .CLOEXEC = true };
        const descriptor = std.c.timerfd_create(.REALTIME, @bitCast(flags));
        if (descriptor < 0) return error.ClockUnavailable;
        return .{ .descriptor = descriptor };
    }

    pub fn deinit(clock: *WallClock) void {
        _ = std.c.close(clock.descriptor);
        clock.* = undefined;
    }

    pub fn prepare_wait(clock: *WallClock, list: *PollList) void {
        clock.place = list.add(clock.descriptor, .read);
    }

    pub fn after_wait(
        clock: *WallClock,
        list: *const PollList,
        queue: *EventQueue,
    ) error{ClockUnavailable}!void {
        const place = clock.place orelse return;
        clock.place = null;
        if (!clock.is_behind and !list.is_ready(place)) return;
        clock.is_behind = false;
        var expired_count: u64 = 0;
        // Only to stop it from being ready. It fails when the clock was set, and that is news too.
        _ = std.c.read(clock.descriptor, @ptrCast(&expired_count), @sizeOf(u64));
        const seconds = try clock.start();
        queue.push(now_ns(), .{ .time_of_day = local_seconds(seconds) });
    }

    /// Sets the alarm for the next minute, and tells the time. The alarm goes first: if the minute
    /// changes or somebody sets the clock in between, it is ready at once and this runs again.
    ///
    /// Somebody may also set the clock right before the alarm, which is then for a time of the old
    /// clock. After a jump back it would be late by the whole jump, so it is set again.
    fn start(clock: *WallClock) error{ClockUnavailable}!i64 {
        for (0..tries_max) |_| {
            const alarm_seconds = minute_after(unix_seconds());
            const is_undisturbed = try clock.set_alarm(alarm_seconds);
            const seconds = unix_seconds();
            // The kernel says nothing when this is the first alarm, so the time is looked at too.
            if (is_undisturbed and minute_after(seconds) == alarm_seconds) return seconds;
        }
        // Whoever does this all the time must not keep the app here. The alarm may be wrong, so
        // the next wait does not sleep and tries again.
        clock.is_behind = true;
        return unix_seconds();
    }

    /// Returns whether nobody set the clock since the last alarm. The new one is set either way.
    fn set_alarm(clock: *const WallClock, seconds: i64) error{ClockUnavailable}!bool {
        const alarm: linux.itimerspec = .{
            .it_interval = .{ .sec = 0, .nsec = 0 },
            .it_value = .{ .sec = seconds, .nsec = 0 },
        };
        const flags: linux.TFD.TIMER = .{ .ABSTIME = true, .CANCEL_ON_SET = true };
        const result = std.c.timerfd_settime(clock.descriptor, @bitCast(flags), &alarm, null);
        if (result == 0) return true;
        return if (std.c.errno(result) == .CANCELED) false else error.ClockUnavailable;
    }
};

fn unix_seconds() i64 {
    var time: std.c.timespec = undefined;
    const result = std.c.clock_gettime(.REALTIME, &time);
    assert(result == 0);
    return time.sec;
}

fn minute_after(seconds: i64) i64 {
    return seconds - @mod(seconds, std.time.s_per_min) + std.time.s_per_min;
}

/// The offsets of all time zones are whole minutes today, so the minute changes at the same moment.
fn local_seconds(seconds: i64) u64 {
    var parts: libraries.struct_tm = undefined;
    // The user may have travelled. It only looks at one file, once a minute.
    libraries.tzset();
    const offset = if (libraries.localtime_r(&seconds, &parts) == null) 0 else parts.tm_gmtoff;
    // A computer without a battery starts in 1970, and west of Greenwich that is before it.
    return @intCast(@max(0, seconds +| offset));
}

test "wall clock: the alarm is at the next whole minute" {
    try std.testing.expectEqual(60, minute_after(0));
    try std.testing.expectEqual(60, minute_after(59));
    try std.testing.expectEqual(120, minute_after(60));
    try std.testing.expectEqual(0, minute_after(-1));
}

test "wall clock: it tells the time once, and then nothing until the minute changes" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .time_of_day = true });
    var clock: WallClock = try .init();
    defer clock.deinit();
    for (0..3) |_| {
        var list: PollList = .{};
        clock.prepare_wait(&list);
        list.wait(0);
        try clock.after_wait(&list, &queue);
    }
    const told = queue.pop().?.event.time_of_day;
    const day = std.time.s_per_day;
    try std.testing.expect(@abs(@as(i64, @intCast(told)) - unix_seconds()) <= day);
    var alarm: linux.itimerspec = undefined;
    try std.testing.expectEqual(0, std.c.timerfd_gettime(clock.descriptor, &alarm));
    try std.testing.expect(alarm.it_value.sec < 60);
    // Two when the test ran across the minute.
    if (queue.pop() != null) try std.testing.expectEqual(null, queue.pop());
}
