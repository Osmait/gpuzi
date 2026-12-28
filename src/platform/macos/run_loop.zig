//! Lets the wait of AppKit end when a descriptor of the app has something, such as the one of a
//! thread. AppKit waits for its own events and for what is in its loop, and knows no descriptors.
//!
//! All of them go in one `kqueue`, which is a descriptor too, so the loop has one source that
//! stays.

const std = @import("std");
const stdx = @import("stdx");
const cf = @import("core_foundation.zig");
const PollList = @import("../poll_list.zig").PollList;
const assert = stdx.assert;

/// What is asked of a queue and what it answers, for the call that can be told not to wait. A queue
/// that was asked with one of the calls refuses the others.
const Heard = extern struct {
    descriptor: u64,
    filter: Filter,
    flags: u16,
    more_flags: u32,
    data: i64,
    context: u64 = 0,
    more: [2]u64 = @splat(0),
};
const Filter = @FieldType(std.c.Kevent, "filter");
const at_once: c_uint = 1;
extern "c" fn kevent64(
    queue: c_int,
    changes: ?[*]const Heard,
    changes_count: c_int,
    heard: [*]Heard,
    heard_max: c_int,
    flags: c_uint,
    timeout: ?*const std.c.timespec,
) c_int;

/// What the queue has now, which leaves it.
fn take_all(queue: std.c.fd_t, room: *[PollList.descriptors_max]Heard) []const Heard {
    const count = kevent64(queue, null, 0, room, room.len, at_once, null);
    return room[0..@intCast(@max(0, count))];
}

pub const Watcher = struct {
    queue: std.c.fd_t,
    descriptor: cf.Ref,
    source: cf.Ref,
    context: *anyopaque,
    wake: *const fn (*anyopaque) void,
    /// The loop will say when the queue has something. It says it once each time it is asked.
    is_listening: bool = false,
    /// What the last wait could not hear, which was said then.
    refused: Refused = .{},

    const Refused = struct {
        descriptors: [PollList.descriptors_max]usize = undefined,
        count: u32 = 0,

        fn has(refused: *const Refused, descriptor: usize) bool {
            const all = refused.descriptors[0..refused.count];
            return std.mem.findScalar(usize, all, descriptor) != null;
        }
    };

    /// In place, because the loop keeps a pointer to it. `wake` has to end the wait.
    pub fn init(
        watcher: *Watcher,
        context: *anyopaque,
        wake: *const fn (*anyopaque) void,
    ) error{RunLoopUnavailable}!void {
        const queue = std.c.kqueue();
        if (queue < 0) return error.RunLoopUnavailable;
        errdefer _ = std.c.close(queue);
        const about: cf.DescriptorContext = .{ .info = watcher };
        const descriptor = cf.CFFileDescriptorCreate(null, queue, 0, on_ready, &about) orelse
            return error.RunLoopUnavailable;
        errdefer cf.CFRelease(descriptor);
        const source = cf.CFFileDescriptorCreateRunLoopSource(null, descriptor, 0) orelse
            return error.RunLoopUnavailable;
        cf.CFRunLoopAddSource(cf.CFRunLoopGetMain(), source, cf.kCFRunLoopCommonModes);
        watcher.* = .{
            .queue = queue,
            .descriptor = descriptor,
            .source = source,
            .context = context,
            .wake = wake,
        };
    }

    pub fn deinit(watcher: *Watcher) void {
        cf.CFRunLoopRemoveSource(cf.CFRunLoopGetMain(), watcher.source, cf.kCFRunLoopCommonModes);
        cf.CFFileDescriptorInvalidate(watcher.descriptor);
        cf.CFRelease(watcher.source);
        cf.CFRelease(watcher.descriptor);
        _ = std.c.close(watcher.queue);
        watcher.* = undefined;
    }

    /// Once for this wait. What was asked for in the last one and never came is asked for again,
    /// which changes nothing.
    pub fn prepare(watcher: *Watcher, list: *const PollList) void {
        if (list.count == 0) return;
        var changes: [PollList.descriptors_max]Heard = undefined;
        for (list.descriptors[0..list.count], changes[0..list.count]) |wanted, *change| {
            assert(wanted.fd >= 0);
            change.* = .{
                .descriptor = @intCast(wanted.fd),
                .filter = filter_of(&wanted),
                // With an answer for each one, or the first that fails leaves out those after it.
                .flags = std.c.EV.ADD | std.c.EV.ONESHOT | std.c.EV.RECEIPT,
                .more_flags = 0,
                .data = 0,
            };
        }
        var answers: [PollList.descriptors_max]Heard = undefined;
        const count: c_int = @intCast(list.count);
        const answered = kevent64(watcher.queue, &changes, count, &answers, count, at_once, null);
        if (answered < 0) {
            stdx.log.warn("nothing can be watched: {t}", .{std.c.errno(answered)});
        } else watcher.tell_refused(answers[0..@intCast(answered)]);
        // Asking again for what is already asked for wakes up a thread of the system.
        if (watcher.is_listening) return;
        cf.CFFileDescriptorEnableCallBacks(watcher.descriptor, cf.descriptor_read);
        watcher.is_listening = true;
    }

    /// Says in the list who has something, of those of the last `prepare`. It never waits. `poll`
    /// would, and `kevent` too, also when they are told to wait for no time: the system puts the
    /// thread to sleep, and wakes it up with a timer.
    pub fn take_ready(watcher: *Watcher, list: *PollList) void {
        if (list.count == 0) return;
        var room: [PollList.descriptors_max]Heard = undefined;
        const heard = take_all(watcher.queue, &room);
        // The queue knows nothing of those. It is emptied all the same, or it would always have
        // something.
        if (watcher.refused.count > 0) return list.wait(0);
        for (list.descriptors[0..list.count]) |*wanted| {
            wanted.revents = for (heard) |*one| {
                if (one.descriptor != @as(u64, @intCast(wanted.fd))) continue;
                if (one.filter == filter_of(wanted)) break wanted.events;
            } else 0;
        }
    }

    fn filter_of(wanted: *const std.c.pollfd) Filter {
        const is_read = wanted.events == std.c.POLL.IN;
        return if (is_read) std.c.EVFILT.READ else std.c.EVFILT.WRITE;
    }

    /// One that failed is one that nobody hears until the next wait, which tries again. It is said
    /// once and not with every wait.
    fn tell_refused(watcher: *Watcher, answers: []const Heard) void {
        var refused: Refused = .{};
        for (answers) |answer| {
            if (answer.flags & std.c.EV.ERROR == 0 or answer.data == 0) continue;
            refused.descriptors[refused.count] = answer.descriptor;
            refused.count += 1;
            if (watcher.refused.has(answer.descriptor)) continue;
            const failure: std.c.E = @fromBackingInt(@as(u16, @intCast(answer.data)));
            stdx.log.warn("descriptor {d} cannot be watched: {t}", .{ answer.descriptor, failure });
        }
        watcher.refused = refused;
    }

    fn on_ready(_: cf.Ref, _: usize, info: ?*anyopaque) callconv(.c) void {
        const watcher: *Watcher = @ptrCast(@alignCast(info.?));
        // What is in the queue stays there for `take_ready`.
        watcher.is_listening = false;
        watcher.wake(watcher.context);
    }
};

test "mac watcher: one that cannot be watched does not leave the others unheard" {
    const Count = struct {
        fn wake(_: *anyopaque) void {}
    };
    var nobody: u8 = 0;
    var watcher: Watcher = undefined;
    try watcher.init(&nobody, &Count.wake);
    defer watcher.deinit();
    var pipe: [2]std.c.fd_t = undefined;
    try std.testing.expectEqual(0, std.c.pipe(&pipe));
    defer for (pipe) |end| {
        _ = std.c.close(end);
    };
    try std.testing.expectEqual(1, std.c.write(pipe[1], "x", 1));
    // More than a program may have, so it is never one that is open.
    const closed = std.math.maxInt(std.c.fd_t);
    // The second time is as the first one: nobody left the list.
    for (0..2) |_| {
        var list: PollList = .{};
        _ = list.add(closed, .read);
        const read = list.add(pipe[0], .read);
        const write = list.add(pipe[1], .write);
        watcher.prepare(&list);
        watcher.take_ready(&list);
        try std.testing.expect(list.is_ready(read));
        try std.testing.expect(list.is_ready(write));
        // Or the queue would wake up the thread for ever.
        var room: [PollList.descriptors_max]Heard = undefined;
        try std.testing.expectEqual(0, take_all(watcher.queue, &room).len);
        try std.testing.expectEqual(1, watcher.refused.count);
        try std.testing.expect(watcher.refused.has(closed));
    }
}

/// The first numbers that the system keeps of a program.
const Usage = extern struct {
    id: [16]u8,
    user_time: u64,
    system_time: u64,
    idle_wakeups: u64,
    interrupt_wakeups: u64,
    page_ins: u64,
    wired_size: u64,
    resident_size: u64,
    footprint: u64,
    start_time: u64,
    exit_time: u64,
};
extern "c" fn proc_pid_rusage(c_int, version: c_int, *Usage) c_int;

/// How many times a timer or a device woke up this program.
fn wakeups_count() !u64 {
    var usage: Usage = undefined;
    try std.testing.expectEqual(0, proc_pid_rusage(std.c.getpid(), 0, &usage));
    return usage.interrupt_wakeups;
}

test "mac watcher: asking who has something never puts the thread to sleep" {
    const Nobody = struct {
        fn wake(_: *anyopaque) void {}
    };
    var nobody: u8 = 0;
    var watcher: Watcher = undefined;
    try watcher.init(&nobody, &Nobody.wake);
    defer watcher.deinit();
    var pipe: [2]std.c.fd_t = undefined;
    try std.testing.expectEqual(0, std.c.pipe(&pipe));
    defer for (pipe) |end| {
        _ = std.c.close(end);
    };
    const turns_count = 400;
    const before = try wakeups_count();
    for (0..turns_count) |_| {
        var list: PollList = .{};
        const read = list.add(pipe[0], .read);
        watcher.prepare(&list);
        watcher.take_ready(&list);
        try std.testing.expect(!list.is_ready(read));
    }
    // Another thread of the test may wake up meanwhile. With `poll` it is one for each turn.
    try std.testing.expect(try wakeups_count() - before < turns_count / 4);
}

test "mac watcher: another descriptor with the number of one that was closed is heard" {
    const Nobody = struct {
        fn wake(_: *anyopaque) void {}
    };
    var nobody: u8 = 0;
    var watcher: Watcher = undefined;
    try watcher.init(&nobody, &Nobody.wake);
    defer watcher.deinit();
    var first: std.c.fd_t = -1;
    for (0..2) |round| {
        var pipe: [2]std.c.fd_t = undefined;
        try std.testing.expectEqual(0, std.c.pipe(&pipe));
        defer for (pipe) |end| {
            _ = std.c.close(end);
        };
        if (round == 0) first = pipe[0];
        try std.testing.expectEqual(first, pipe[0]);
        // The first turn only asks, and the second one finds it asked for already.
        for (0..2) |turn| {
            if (turn == 1) try std.testing.expectEqual(1, std.c.write(pipe[1], "x", 1));
            var list: PollList = .{};
            const read = list.add(pipe[0], .read);
            watcher.prepare(&list);
            watcher.take_ready(&list);
            try std.testing.expectEqual(turn == 1, list.is_ready(read));
        }
    }
}
