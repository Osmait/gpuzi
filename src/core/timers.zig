//! Handlers that run later. Nobody here looks at a clock: time passes when the event queue says so
//! (D6), so a run with timers can be repeated from its events alone (ADR 0023).

const std = @import("std");
const stdx = @import("stdx");
const Function = @import("handler.zig").Function;
const Handler = @import("handler.zig").Handler;
const assert = stdx.assert;

/// More timers at the same time than this in one app is a mistake, such as one for each row.
pub const timers_max = 64;

/// Names a timer that may be over. Numbers are not used again, so an old one never stops another.
pub const Timer = enum(u64) { none = 0, _ };

pub const Timers = struct {
    /// In the order in which they were started.
    waiting: [timers_max]Waiting = undefined,
    count: u32 = 0,
    number_last: u64 = 0,
    now_ns: u64 = 0,
    /// Until the first event nobody knows what time it is, and then `due_ns` counts from it.
    has_time: bool = false,
    /// Timers up to this one may run now. What a handler starts waits for the next time.
    number_due_max: u64 = 0,

    pub const Waiting = struct {
        timer: Timer,
        due_ns: u64,
        /// Zero for a timer that runs once.
        period_ns: u64,
        handler: Handler,
    };

    pub const Due = struct { timer: Timer, handler: Handler };

    /// Runs `handler` once, when this much time has passed since the last event.
    pub fn after(timers: *Timers, handler: Handler, delay_ns: u64) error{TimersFull}!Timer {
        return timers.start(handler, delay_ns, 0);
    }

    /// Runs `handler` each time that this much has passed. A run that comes too late is left out,
    /// and the next ones keep their times. No time at all counts as a millisecond, since otherwise
    /// the app would never sleep.
    pub fn every(timers: *Timers, handler: Handler, period_ns: u64) error{TimersFull}!Timer {
        const period = if (period_ns == 0) std.time.ns_per_ms else period_ns;
        return timers.start(handler, period, period);
    }

    fn start(
        timers: *Timers,
        handler: Handler,
        delay_ns: u64,
        period_ns: u64,
    ) error{TimersFull}!Timer {
        if (timers.count == timers_max) return error.TimersFull;
        timers.number_last += 1;
        const timer: Timer = @fromBackingInt(timers.number_last);
        timers.waiting[timers.count] = .{
            .timer = timer,
            .due_ns = timers.now_ns +| delay_ns,
            .period_ns = period_ns,
            .handler = handler,
        };
        timers.count += 1;
        return timer;
    }

    /// False when it was over already.
    pub fn cancel(timers: *Timers, timer: Timer) bool {
        for (timers.waiting[0..timers.count], 0..) |waiting, index| {
            if (waiting.timer != timer) continue;
            timers.remove(@intCast(index));
            return true;
        }
        return false;
    }

    /// The time is another one, and nobody waits more or less for it.
    pub fn move_to(timers: *Timers, now_ns: u64) void {
        for (timers.waiting[0..timers.count]) |*waiting| {
            waiting.due_ns = now_ns +| (waiting.due_ns -| timers.now_ns);
        }
        timers.now_ns = now_ns;
    }

    /// When somebody has to wake up. Null when nothing waits, and before the first event.
    pub fn deadline(timers: *const Timers) ?u64 {
        if (!timers.has_time) return null;
        const index = timers.first() orelse return null;
        return timers.waiting[index].due_ns;
    }

    /// Then `take_due` gives what has to run, until null.
    pub fn advance(timers: *Timers, time_ns: u64) void {
        if (!timers.has_time) {
            for (timers.waiting[0..timers.count]) |*waiting| waiting.due_ns +|= time_ns;
            timers.has_time = true;
        }
        timers.now_ns = @max(timers.now_ns, time_ns);
        timers.number_due_max = timers.number_last;
    }

    /// The earliest one, and of two at the same time the one that was started first. Each timer
    /// comes at most once after each `advance`, so this ends.
    pub fn take_due(timers: *Timers) ?Due {
        const index = timers.first() orelse return null;
        const waiting = &timers.waiting[index];
        if (waiting.due_ns > timers.now_ns) return null;
        if (@backingInt(waiting.timer) > timers.number_due_max) return null;
        const due: Due = .{ .timer = waiting.timer, .handler = waiting.handler };
        if (waiting.period_ns == 0) {
            timers.remove(index);
            return due;
        }
        const late_ns = timers.now_ns - waiting.due_ns;
        const passed_count = late_ns / waiting.period_ns + 1;
        waiting.due_ns +|= passed_count *| waiting.period_ns;
        // Only at the end of time, where there is no next one.
        if (waiting.due_ns <= timers.now_ns) timers.remove(index);
        return due;
    }

    fn first(timers: *const Timers) ?u32 {
        var best: ?u32 = null;
        for (timers.waiting[0..timers.count], 0..) |waiting, index| {
            if (best) |other| if (waiting.due_ns >= timers.waiting[other].due_ns) continue;
            best = @intCast(index);
        }
        return best;
    }

    /// Keeps the order of the rest, which decides who runs first.
    fn remove(timers: *Timers, index: u32) void {
        assert(index < timers.count);
        const rest = timers.waiting[index + 1 .. timers.count];
        @memmove(timers.waiting[index..][0..rest.len], rest);
        timers.count -= 1;
    }
};

fn handler_of(number: u64) Handler {
    const function: Function = @fromBackingInt(number);
    return .{ .function = function, .entity = .{ .index = 0, .generation = 1 } };
}

fn expect_due(timers: *Timers, time_ns: u64, expected: []const u64) !void {
    timers.advance(time_ns);
    for (expected) |number| {
        const due = timers.take_due() orelse return error.NothingIsDue;
        try std.testing.expectEqual(number, @backingInt(due.handler.function));
    }
    try std.testing.expectEqual(null, timers.take_due());
}

test "timers: none, exactly full and one too many" {
    var timers: Timers = .{};
    try expect_due(&timers, 1, &.{});
    try std.testing.expectEqual(null, timers.deadline());
    try std.testing.expect(!timers.cancel(.none));
    var last: Timer = .none;
    for (0..timers_max) |_| last = try timers.after(handler_of(1), 5);
    try std.testing.expectError(error.TimersFull, timers.after(handler_of(1), 5));
    try std.testing.expect(timers.cancel(last));
    try std.testing.expect(!timers.cancel(last));
    _ = try timers.every(handler_of(2), 5);
    try std.testing.expectEqual(6, timers.deadline());
}

test "timers: the earliest first, and then the one that was started first" {
    var timers: Timers = .{};
    timers.advance(100);
    _ = try timers.after(handler_of(1), 20);
    _ = try timers.after(handler_of(2), 10);
    _ = try timers.after(handler_of(3), 20);
    _ = try timers.after(handler_of(4), 10);
    try expect_due(&timers, 109, &.{});
    try expect_due(&timers, 120, &.{ 2, 4, 1, 3 });
    try expect_due(&timers, 500, &.{});
}

test "timers: a late one runs once, and keeps its times" {
    var timers: Timers = .{};
    timers.advance(0);
    _ = try timers.every(handler_of(1), 10);
    try expect_due(&timers, 10, &.{1});
    try expect_due(&timers, 57, &.{1});
    try std.testing.expectEqual(60, timers.deadline());
    try expect_due(&timers, 59, &.{});
    try expect_due(&timers, 60, &.{1});
}

test "timers: what starts before the first event counts from it" {
    var timers: Timers = .{};
    _ = try timers.after(handler_of(1), 10);
    try std.testing.expectEqual(null, timers.deadline());
    try expect_due(&timers, 1_000, &.{});
    try std.testing.expectEqual(1_010, timers.deadline());
    try expect_due(&timers, 1_010, &.{1});
}

test "timers: without a delay it waits for the next event, also at the end of time" {
    const end = std.math.maxInt(u64);
    var timers: Timers = .{};
    _ = try timers.every(handler_of(1), 7);
    for ([_]u64{ 5, end - 1, end }) |time_ns| {
        timers.advance(time_ns);
        for (0..3) |_| {
            _ = timers.take_due() orelse break;
            _ = try timers.after(handler_of(2), 0);
        } else return error.NeverEnds;
    }
}

test "timers: one that runs each time that no time passed lets the app sleep" {
    var timers: Timers = .{};
    timers.advance(5);
    _ = try timers.every(handler_of(1), 0);
    try std.testing.expectEqual(5 + std.time.ns_per_ms, timers.deadline().?);
    try expect_due(&timers, 6, &.{});
    try expect_due(&timers, 5 + std.time.ns_per_ms, &.{1});
    try std.testing.expectEqual(5 + 2 * std.time.ns_per_ms, timers.deadline().?);
}
