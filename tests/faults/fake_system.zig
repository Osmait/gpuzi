//! The few calls of the system that decide when the app wakes up, so that time passes in the same
//! way in every run. Also the pipe between two programs, which may not be there.

const std = @import("std");
const fails = @import("calls.zig").fails;
const linux = std.os.linux;

const step_ns = std.time.ns_per_ms;

pub const System = struct {
    /// Each question moves it, so nobody waits for real.
    now_ns: u64 = 0,
    /// Sleeps that only the outside can end, with a key held and without any.
    endless_held: u32 = 0,
    endless_idle: u32 = 0,
    is_key_held: bool = false,
    /// How long the next sleep lasts, as if the app had not been given the processor.
    stall_ns: u64 = 0,
};

pub var system: System = .{};

export fn clock_gettime(clock: c_int, time: *std.c.timespec) c_int {
    const monotonic = 1;
    if (clock != monotonic) return -1;
    system.now_ns += step_ns;
    time.* = .{
        .sec = @intCast(system.now_ns / std.time.ns_per_s),
        .nsec = @intCast(system.now_ns % std.time.ns_per_s),
    };
    return 0;
}

export fn poll(descriptors: [*]linux.pollfd, count: u64, timeout_ms: c_int) c_int {
    if (timeout_ms < 0) {
        const counter = if (system.is_key_held) &system.endless_held else &system.endless_idle;
        counter.* += 1;
    }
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
