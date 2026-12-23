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
                .flags = std.c.EV.ADD | std.c.EV.ONESHOT,
                .fflags = 0,
                .data = 0,
                .udata = 0,
            };
        }
        var none: [1]std.c.Kevent = undefined;
        const count: c_int = @intCast(list.count);
        // One that failed is one that nobody hears until the next wait. It closes by itself.
        _ = std.c.kevent(watcher.queue, &changes, count, &none, 0, null);
        cf.CFFileDescriptorEnableCallBacks(watcher.descriptor, cf.descriptor_read);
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
