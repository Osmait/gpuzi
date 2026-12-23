//! What `wait` sleeps on, besides the compositor: descriptors, and the closest moment at which
//! somebody has something to do. It is filled again for each wait, so nobody has to leave it.

const std = @import("std");
const stdx = @import("stdx");
const now_ns = @import("wayland.zig").now_ns;
const open_socket_pair = @import("system.zig").open_socket_pair;
const assert = stdx.assert;

pub const PollList = struct {
    descriptors: [descriptors_max]std.c.pollfd = undefined,
    count: u32 = 0,
    /// Null when only a descriptor can bring something new.
    due_ns: ?u64 = null,

    /// The compositor, the clipboard, and a few for whoever comes next.
    pub const descriptors_max = 32;

    pub const Way = enum { read, write };
    /// Where a descriptor is in the list. Only for the list that gave it.
    pub const Place = enum(u32) { _ };

    pub fn add(list: *PollList, descriptor: std.c.fd_t, way: Way) Place {
        assert(descriptor >= 0);
        assert(list.count < descriptors_max);
        list.descriptors[list.count] = .{
            .fd = descriptor,
            .events = switch (way) {
                .read => std.c.POLL.IN,
                .write => std.c.POLL.OUT,
            },
            .revents = 0,
        };
        defer list.count += 1;
        return @fromBackingInt(list.count);
    }

    /// The sleep ends at this moment or before it. The closest one wins.
    pub fn wake_by(list: *PollList, time_ns: u64) void {
        list.due_ns = if (list.due_ns) |due_ns| @min(due_ns, time_ns) else time_ns;
    }

    /// Returns once something is ready, at the moment that was asked for, or after the timeout.
    /// Null waits for as long as it takes. A signal may also end it, and then nothing is ready.
    pub fn wait(list: *PollList, timeout_ms: ?u31) void {
        const now = if (list.due_ns == null) 0 else now_ns();
        const limit_ms = list.timeout(now, timeout_ms);
        const ready = std.c.poll(&list.descriptors, list.count, if (limit_ms) |ms| ms else -1);
        if (ready > 0) return;
        // After an error the kernel may have left anything here.
        for (list.descriptors[0..list.count]) |*descriptor| descriptor.revents = 0;
    }

    /// Also true when the other side is gone, because then reading or writing says so at once.
    pub fn is_ready(list: *const PollList, place: Place) bool {
        const index = @backingInt(place);
        assert(index < list.count);
        return list.descriptors[index].revents != 0;
    }

    pub fn timeout(list: *const PollList, now: u64, timeout_ms: ?u31) ?u31 {
        const due_ns = list.due_ns orelse return timeout_ms;
        // Rounded up, or the last wait would end too early and repeat itself.
        const left_ms = std.math.divCeil(u64, due_ns -| now, std.time.ns_per_ms) catch unreachable;
        const due_ms: u31 = @intCast(@min(left_ms, std.math.maxInt(u31)));
        return if (timeout_ms) |ms| @min(ms, due_ms) else due_ms;
    }
};

test "poll list: the closest moment wins, rounded up, and nothing means no limit" {
    const ms = std.time.ns_per_ms;
    var list: PollList = .{};
    try std.testing.expectEqual(null, list.timeout(0, null));
    try std.testing.expectEqual(7, list.timeout(0, 7));
    list.wake_by(30 * ms);
    list.wake_by(20 * ms + 1);
    list.wake_by(40 * ms);
    try std.testing.expectEqual(21, list.timeout(0, null));
    try std.testing.expectEqual(7, list.timeout(0, 7));
    try std.testing.expectEqual(1, list.timeout(20 * ms, null));
    try std.testing.expectEqual(0, list.timeout(20 * ms + 1, null));
    try std.testing.expectEqual(0, list.timeout(std.math.maxInt(u64), null));
    var far: PollList = .{};
    far.wake_by(std.math.maxInt(u64));
    try std.testing.expectEqual(std.math.maxInt(u31), far.timeout(0, null));
}

test "poll list: says which one is ready, and full is still fine" {
    var pipe: [2]std.c.fd_t = undefined;
    try std.testing.expect(open_socket_pair(&pipe, .wait));
    defer for (pipe) |descriptor| {
        _ = std.c.close(descriptor);
    };
    var list: PollList = .{};
    const reading = list.add(pipe[0], .read);
    const writing = list.add(pipe[1], .write);
    for (2..PollList.descriptors_max) |_| _ = list.add(pipe[0], .read);
    list.wait(null);
    try std.testing.expect(!list.is_ready(reading));
    try std.testing.expect(list.is_ready(writing));
}
