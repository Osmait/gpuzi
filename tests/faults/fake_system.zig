//! The few calls of the system that decide when the app wakes up, so that time passes in the same
//! way in every run. Also the pipe between two programs, which may not be there, and the sockets
//! and the timer for other programs and the time of day. The linker prefers these to those of the
//! library.
//!
//! The timer is a real one. Behind every socket there is the same small program: it greets, waits
//! for an answer, says goodbye and hangs up.

const std = @import("std");
const blame = @import("calls.zig").blame;
const fails = @import("calls.zig").fails;
const linux = std.os.linux;

const step_ns = std.time.ns_per_ms;
const open_max = 16;

pub const System = struct {
    /// Each question moves it, so nobody waits for real.
    now_ns: u64 = 0,
    /// Sleeps that only the outside can end, with a key held and without any.
    endless_held: u32 = 0,
    endless_idle: u32 = 0,
    is_key_held: bool = false,
    /// In the last sleep, somebody waited until this one could be written.
    written_to: ?std.c.fd_t = null,
    /// How long the next sleep lasts, as if the app had not been given the processor.
    stall_ns: u64 = 0,
    /// The sockets and the timers that the app has to close.
    open: [open_max]std.c.fd_t = @splat(-1),
    /// The end of the other program.
    other: std.c.fd_t = -1,
    /// Somebody sets the clock right before each of the next alarms, this many times.
    clock_sets: u32 = 0,
    /// By how much each time.
    clock_step_s: i64 = 0,
    /// The kernel only says it of an alarm that replaces another.
    is_clock_set_told: bool = true,
    /// All the steps together.
    clock_moved_s: i64 = 0,
    /// The last alarm, as the app asked for it.
    alarm_s: i64 = 0,
    /// Bytes that should be in small pages, and those that nobody needs any more.
    small_bytes: u64 = 0,
    returned_bytes: u64 = 0,
};

pub var system: System = .{};

pub fn start_again() void {
    hang_up();
    system = .{};
}

export fn clock_gettime(clock: c_int, time: *std.c.timespec) c_int {
    const real = 0;
    const monotonic = 1;
    // The alarm of the time of day is a real one, so it needs the real time.
    if (clock == real) {
        const result = answer(linux.clock_gettime(.REALTIME, time));
        time.sec += system.clock_moved_s;
        return @intCast(result);
    }
    if (clock != monotonic) return -1;
    system.now_ns += step_ns;
    time.* = .{
        .sec = @intCast(system.now_ns / std.time.ns_per_s),
        .nsec = @intCast(system.now_ns % std.time.ns_per_s),
    };
    return 0;
}

export fn madvise(bytes: [*]align(std.heap.page_size_min) u8, size: usize, advice: u32) c_int {
    switch (advice) {
        linux.MADV.NOHUGEPAGE => system.small_bytes += size,
        linux.MADV.DONTNEED => system.returned_bytes += size,
        else => {},
    }
    return @intCast(answer(linux.madvise(bytes, size, advice)));
}

export fn poll(descriptors: [*]linux.pollfd, count: u64, timeout_ms: c_int) c_int {
    if (timeout_ms < 0) {
        const counter = if (system.is_key_held) &system.endless_held else &system.endless_idle;
        counter.* += 1;
    }
    system.written_to = for (descriptors[0..@intCast(count)]) |descriptor| {
        if (descriptor.events & linux.POLL.OUT != 0) break descriptor.fd;
    } else null;
    system.now_ns += system.stall_ns;
    system.stall_ns = 0;
    // The compositor always has something to say, so nobody really sleeps.
    return @intCast(@as(isize, @bitCast(linux.poll(descriptors, @intCast(count), 0))));
}

export fn pipe2(ends: *[2]std.c.fd_t, flags: linux.O) c_int {
    if (!fails("pipe2") and linux.pipe2(ends, flags) == 0) return 0;
    std.c._errno().* = @backingInt(std.c.E.MFILE);
    return -1;
}

/// Of the first ones, which is where a lost one would be.
pub fn open_descriptors() u32 {
    var count: u32 = 0;
    for (0..256) |descriptor| {
        const result = std.c.fcntl(@intCast(descriptor), std.c.F.GETFD);
        count += @intFromBool(result >= 0);
    }
    return count;
}

/// The other program goes away. It is ours, so nobody else closes its end.
pub fn hang_up() void {
    if (system.other >= 0) _ = linux.close(system.other);
    system.other = -1;
}

fn say(text: []const u8) void {
    _ = linux.write(system.other, text.ptr, text.len);
}

fn check(descriptor: std.c.fd_t, name: []const u8) void {
    if (std.mem.indexOfScalar(std.c.fd_t, &system.open, descriptor) == null) blame(name);
}

fn note(descriptor: std.c.fd_t) std.c.fd_t {
    const free = std.mem.indexOfScalar(std.c.fd_t, &system.open, -1).?;
    if (descriptor >= 0) system.open[free] = descriptor;
    return descriptor;
}

/// As the functions of C answer: the reason is in `errno`.
fn answer(result: usize) isize {
    const signed: isize = @bitCast(result);
    if (signed >= 0) return signed;
    std.c._errno().* = @intCast(-signed);
    return -1;
}

fn refuse(reason: linux.E) c_int {
    std.c._errno().* = @backingInt(reason);
    return -1;
}

export fn timerfd_create(clock: linux.timerfd_clockid_t, flags: u32) c_int {
    if (fails("timerfd_create")) return refuse(.MFILE);
    return note(@intCast(answer(linux.timerfd_create(clock, @bitCast(flags)))));
}

export fn timerfd_settime(
    descriptor: c_int,
    flags: u32,
    wanted: *const linux.itimerspec,
    old: ?*linux.itimerspec,
) c_int {
    check(descriptor, "timerfd_settime");
    // At a time of day, and also awake when somebody sets the clock.
    const expected: linux.TFD.TIMER = .{ .ABSTIME = true, .CANCEL_ON_SET = true };
    if (flags != @as(u32, @bitCast(expected))) blame("timerfd_settime");
    if (fails("timerfd_settime")) return refuse(.INVAL);
    const is_clock_set = system.clock_sets > 0;
    if (is_clock_set) {
        system.clock_sets -= 1;
        system.clock_moved_s += system.clock_step_s;
    }
    system.alarm_s = wanted.it_value.sec;
    // No test can set the clock of the computer, so the alarm moves instead.
    var moved = wanted.*;
    moved.it_value.sec -= system.clock_moved_s;
    const result = answer(linux.timerfd_settime(descriptor, @bitCast(flags), &moved, old));
    // It says so after setting the alarm.
    if (result == 0 and is_clock_set and system.is_clock_set_told) return refuse(.CANCELED);
    return @intCast(result);
}

export fn socket(domain: c_uint, kind: c_uint, protocol: c_uint) c_int {
    if (fails("socket")) return refuse(.MFILE);
    var pair: [2]std.c.fd_t = undefined;
    if (answer(linux.socketpair(domain, kind, protocol, &pair)) < 0) return -1;
    hang_up();
    system.other = pair[1];
    return note(pair[0]);
}

export fn connect(
    descriptor: std.c.fd_t,
    _: *const std.c.sockaddr,
    _: std.c.socklen_t,
) c_int {
    check(descriptor, "connect");
    if (fails("connect")) return refuse(.CONNREFUSED);
    say("hello\n");
    return 0;
}

export fn send(descriptor: std.c.fd_t, bytes: [*]const u8, size: usize, flags: u32) isize {
    check(descriptor, "send");
    if (fails("send")) return refuse(.PIPE);
    const sent = answer(linux.sendto(descriptor, bytes, size, flags, null, 0));
    say("goodbye\nhalf");
    hang_up();
    return sent;
}

export fn recv(descriptor: std.c.fd_t, bytes: [*]u8, size: usize, flags: u32) isize {
    check(descriptor, "recv");
    if (fails("recv")) return refuse(.CONNRESET);
    return answer(linux.recvfrom(descriptor, bytes, size, flags, null, null));
}

export fn close(descriptor: std.c.fd_t) c_int {
    if (std.mem.indexOfScalar(std.c.fd_t, &system.open, descriptor)) |index| {
        system.open[index] = -1;
    }
    return @intCast(answer(linux.close(descriptor)));
}
