//! A window that exists only in memory. Its events are the ones of a script, with their own clock,
//! so a run can be repeated exactly.

const std = @import("std");
const stdx = @import("stdx");
const Event = @import("event.zig").Event;
const EventQueue = @import("event.zig").EventQueue;
const Geometry = @import("event.zig").Geometry;
const assert = stdx.assert;

/// One return of `wait`. Often it brings nothing, as in a real window.
pub const Moment = struct { time_ns: u64, event: ?Event = null };

pub const HeadlessWindow = struct {
    queue: *EventQueue,
    script: []const Moment,
    position: u32 = 0,
    last: Geometry,
    now_ns: u64 = 0,
    frame_pending: bool = false,
    commit_count: u32 = 0,

    pub const Options = struct { geometry: Geometry, script: []const Moment };

    pub fn init(window: *HeadlessWindow, queue: *EventQueue, options: Options) !void {
        window.* = .{ .queue = queue, .script = options.script, .last = options.geometry };
        queue.push(0, .{ .geometry = options.geometry });
    }

    pub fn deinit(window: *HeadlessWindow) void {
        window.* = undefined;
    }

    pub fn geometry(window: *const HeadlessWindow) Geometry {
        return window.last;
    }

    /// Delivers the next moment of the script. After the last one it asks to close, so that a run
    /// always ends.
    pub fn wait(window: *HeadlessWindow, _: ?u31) !void {
        if (window.frame_pending) {
            window.frame_pending = false;
            window.queue.push(window.now_ns, .frame_taken);
        }
        if (window.position == window.script.len) {
            window.queue.push(window.now_ns, .close_requested);
            return;
        }
        const moment = window.script[window.position];
        window.position += 1;
        assert(moment.time_ns >= window.now_ns);
        window.now_ns = moment.time_ns;
        const event = moment.event orelse return;
        if (event == .geometry) window.last = event.geometry;
        window.queue.push(moment.time_ns, event);
    }

    pub fn prepare_commit(window: *HeadlessWindow) !void {
        assert(!window.frame_pending);
        window.frame_pending = true;
        window.commit_count += 1;
    }

    pub fn commit(_: *HeadlessWindow) void {}
};

test "headless: the script arrives in order and the run ends" {
    const size: Geometry = .{ .size = .{ .width = 4, .height = 4 }, .scale_120 = 120 };
    const script = [_]Moment{.{ .time_ns = 7, .event = .{ .geometry = size } }};
    var queue: EventQueue = .{};
    var window: HeadlessWindow = undefined;
    try window.init(&queue, .{ .geometry = size, .script = &script });
    defer window.deinit();
    try std.testing.expectEqual(0, queue.pop().?.time_ns);
    try window.prepare_commit();
    try window.wait(null);
    try std.testing.expectEqual(.frame_taken, std.meta.activeTag(queue.pop().?.event));
    try std.testing.expectEqual(7, queue.pop().?.time_ns);
    try window.wait(null);
    try std.testing.expectEqual(.close_requested, std.meta.activeTag(queue.pop().?.event));
}
