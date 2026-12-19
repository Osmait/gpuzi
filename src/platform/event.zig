//! What reaches the app from outside, in one queue and in one order (D6). The clock is part of it:
//! nobody above this layer asks what time it is.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const Size = struct { width: u32, height: u32 };

pub const Geometry = struct {
    /// In pixels of the screen.
    size: Size,
    /// How many 120ths of a pixel a unit of the app takes: 120 is 1x and 180 is 1.5x.
    scale_120: u32,
};

pub const Event = union(enum) {
    geometry: Geometry,
    /// The compositor took the last frame and it is a good moment for another.
    frame_taken,
    close_requested,
};

pub const Entry = struct { time_ns: u64, event: Event };

/// Only the last geometry matters and closing happens once, so this cannot fill up. Input will
/// need the rules of A14.
const capacity = 8;

pub const EventQueue = struct {
    entries: [capacity]Entry = undefined,
    first: u32 = 0,
    count: u32 = 0,

    pub fn push(queue: *EventQueue, time_ns: u64, event: Event) void {
        for (0..queue.count) |offset| {
            const entry = &queue.entries[(queue.first + offset) % capacity];
            if (event == .frame_taken) break;
            if (std.meta.activeTag(entry.event) != std.meta.activeTag(event)) continue;
            // It keeps its place: what came after it has not been seen yet.
            entry.event = event;
            return;
        }
        assert(queue.count < capacity);
        const last = (queue.first + queue.count) % capacity;
        queue.entries[last] = .{ .time_ns = time_ns, .event = event };
        queue.count += 1;
    }

    pub fn pop(queue: *EventQueue) ?Entry {
        if (queue.count == 0) return null;
        const entry = queue.entries[queue.first];
        queue.first = (queue.first + 1) % capacity;
        queue.count -= 1;
        return entry;
    }
};

fn geometry(width: u32) Event {
    return .{ .geometry = .{ .size = .{ .width = width, .height = 1 }, .scale_120 = 120 } };
}

test "event queue: keeps the order and only the last geometry" {
    var queue: EventQueue = .{};
    try std.testing.expectEqual(null, queue.pop());
    queue.push(1, geometry(10));
    queue.push(2, .frame_taken);
    queue.push(3, geometry(20));
    queue.push(4, .close_requested);
    queue.push(5, .close_requested);
    const first = queue.pop().?;
    try std.testing.expectEqual(1, first.time_ns);
    try std.testing.expectEqual(20, first.event.geometry.size.width);
    try std.testing.expectEqual(.frame_taken, std.meta.activeTag(queue.pop().?.event));
    try std.testing.expectEqual(.close_requested, std.meta.activeTag(queue.pop().?.event));
    try std.testing.expectEqual(null, queue.pop());
}

test "event queue: a long resize never fills it" {
    var queue: EventQueue = .{};
    for (0..1_000) |index| {
        queue.push(index, geometry(@intCast(index + 1)));
        if (index % 100 == 0) queue.push(index, .frame_taken);
        if (index % 200 == 0) while (queue.pop()) |_| {};
    }
    try std.testing.expect(queue.count <= 3);
}
