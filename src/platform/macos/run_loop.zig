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

pub const Watcher = struct {
    queue: std.c.fd_t,
    descriptor: cf.Ref,
    source: cf.Ref,
    context: *anyopaque,
    wake: *const fn (*anyopaque) void,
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
        var changes: [PollList.descriptors_max]std.c.Kevent = undefined;
        for (list.descriptors[0..list.count], changes[0..list.count]) |wanted, *change| {
            assert(wanted.fd >= 0);
            const is_read = wanted.events == std.c.POLL.IN;
            change.* = .{
                .ident = @intCast(wanted.fd),
                .filter = if (is_read) std.c.EVFILT.READ else std.c.EVFILT.WRITE,
                // With an answer for each one, or the first that fails leaves out those after it.
                .flags = std.c.EV.ADD | std.c.EV.ONESHOT | std.c.EV.RECEIPT,
                .fflags = 0,
                .data = 0,
                .udata = 0,
            };
        }
        var answers: [PollList.descriptors_max]std.c.Kevent = undefined;
        const count: c_int = @intCast(list.count);
        const now: std.c.timespec = .{ .sec = 0, .nsec = 0 };
        const answered = std.c.kevent(watcher.queue, &changes, count, &answers, count, &now);
        if (answered < 0) {
            stdx.log.warn("nothing can be watched: {t}", .{std.c.errno(answered)});
        } else watcher.tell_refused(answers[0..@intCast(answered)]);
        cf.CFFileDescriptorEnableCallBacks(watcher.descriptor, cf.descriptor_read);
    }

    /// One that failed is one that nobody hears until the next wait, which tries again. It is said
    /// once and not with every wait.
    fn tell_refused(watcher: *Watcher, answers: []const std.c.Kevent) void {
        var refused: Refused = .{};
        for (answers) |answer| {
            if (answer.flags & std.c.EV.ERROR == 0 or answer.data == 0) continue;
            refused.descriptors[refused.count] = answer.ident;
            refused.count += 1;
            if (watcher.refused.has(answer.ident)) continue;
            const failure: std.c.E = @fromBackingInt(@as(u16, @intCast(answer.data)));
            stdx.log.warn("descriptor {d} cannot be watched: {t}", .{ answer.ident, failure });
        }
        watcher.refused = refused;
    }

    fn on_ready(_: cf.Ref, _: usize, info: ?*anyopaque) callconv(.c) void {
        const watcher: *Watcher = @ptrCast(@alignCast(info.?));
        // Emptied, or it would be ready for ever. Who is ready is asked with `PollList`.
        var heard: [PollList.descriptors_max]std.c.Kevent = undefined;
        const now: std.c.timespec = .{ .sec = 0, .nsec = 0 };
        _ = std.c.kevent(watcher.queue, &heard, 0, &heard, heard.len, &now);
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
        _ = list.add(pipe[0], .read);
        _ = list.add(pipe[1], .write);
        watcher.prepare(&list);
        var heard: [PollList.descriptors_max]std.c.Kevent = undefined;
        const now: std.c.timespec = .{ .sec = 0, .nsec = 0 };
        const count = std.c.kevent(watcher.queue, &heard, 0, &heard, heard.len, &now);
        try std.testing.expectEqual(2, count);
        for (heard[0..2]) |one| try std.testing.expect(one.ident != closed);
        try std.testing.expectEqual(1, watcher.refused.count);
        try std.testing.expect(watcher.refused.has(closed));
    }
}
