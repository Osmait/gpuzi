//! What reaches the app from outside, in one queue and in one order (D6). The clock is part of it:
//! nobody above this layer asks what time it is.
//!
//! The queue has a fixed size and never refuses an event: it merges, or it loses input and says so
//! (A14). Nothing offered to it can cause a panic (T20). ADR 0013 explains the rules.

const std = @import("std");
const stdx = @import("stdx");
const ClipboardAnswer = @import("clipboard.zig").ClipboardAnswer;
const Input = @import("input.zig").Input;
const InputState = @import("input.zig").InputState;
const assert = stdx.assert;

pub const Size = struct { width: u32, height: u32 };

pub const Geometry = struct {
    /// In pixels of the screen.
    size: Size,
    /// How many 120ths of a pixel a unit of the app takes: 120 is 1x and 180 is 1.5x.
    scale_120: u32,

    /// Larger than any screen. The graphics card may allow less.
    pub const side_max = 16_384;
    pub const scale_120_max = 120 * 32;

    /// Null for a scale of zero, with which no length means anything. Without size is fine: there
    /// is nothing to draw on.
    pub fn bounded(geometry: Geometry) ?Geometry {
        if (geometry.scale_120 == 0) return null;
        return .{
            .size = .{
                .width = @min(geometry.size.width, side_max),
                .height = @min(geometry.size.height, side_max),
            },
            .scale_120 = @min(geometry.scale_120, scale_120_max),
        };
    }
};

pub const Event = union(enum) {
    geometry: Geometry,
    /// The compositor took the last frame and it is a good moment for another.
    frame_taken,
    close_requested,
    /// A text that the app asked for, or why there is none. Recordings leave it out.
    clipboard: ClipboardAnswer,
    input: Input,
};

pub const Entry = struct {
    /// Never before the one of the previous entry.
    time_ns: u64,
    event: Event,
};

comptime {
    // What docs/budgets/phase-2.md counts for each one.
    assert(@sizeOf(Entry) <= 64);
}

/// Of these at most one waits in the queue, so each one always has its room.
const Single = enum { geometry, frame_taken, close_requested, clipboard, reset };
const single_count = @typeInfo(Single).@"enum".field_names.len;

pub const EventQueue = struct {
    entries: []Entry,
    first: u32 = 0,
    count: u32 = 0,
    /// Where each single event waits.
    singles: std.EnumArray(Single, ?u32) = .initFill(null),
    /// What is held once the app has seen everything that waits here.
    state: InputState = .{},
    time_last_ns: u64 = 0,

    /// Enough for the single events and for a pointer that enters, and presses and releases.
    pub const events_min = single_count + 3;

    pub fn init(allocator: std.mem.Allocator, events_max: u32) std.mem.Allocator.Error!EventQueue {
        assert(events_max >= events_min);
        return .{ .entries = try allocator.alloc(Entry, events_max) };
    }

    pub fn deinit(queue: *EventQueue, allocator: std.mem.Allocator) void {
        allocator.free(queue.entries);
        queue.* = undefined;
    }

    /// Takes anything from anybody. What makes no sense is dropped here, and nowhere else.
    pub fn push(queue: *EventQueue, time_ns: u64, event: Event) void {
        // A clock that goes back would make the app see negative durations.
        queue.time_last_ns = @max(queue.time_last_ns, time_ns);
        switch (event) {
            .geometry => |offered| {
                const geometry = offered.bounded() orelse return;
                queue.push_single(.geometry, .{ .geometry = geometry });
            },
            .frame_taken => queue.push_single(.frame_taken, .frame_taken),
            .close_requested => queue.push_single(.close_requested, .close_requested),
            // With a place of its own: whoever asked waits for it, also after an overload.
            .clipboard => |answer| queue.push_single(.clipboard, .{ .clipboard = answer }),
            .input => |offered| {
                const input = queue.state.accept(offered) orelse return;
                queue.push_input(input);
            },
        }
        assert(queue.count + queue.room_reserved() <= queue.entries.len);
    }

    pub fn pop(queue: *EventQueue) ?Entry {
        if (queue.count == 0) return null;
        for (&queue.singles.values) |*single| {
            if (single.* == queue.first) single.* = null;
        }
        const entry = queue.entries[queue.first];
        queue.first = (queue.first + 1) % queue.capacity();
        queue.count -= 1;
        return entry;
    }

    /// Whether a text from the clipboard is in here. Until the app takes it, it must not change.
    pub fn has_answer(queue: *const EventQueue) bool {
        return queue.singles.get(.clipboard) != null;
    }

    /// Replaces the one that waits. It keeps its place, as nobody saw what came after it.
    fn push_single(queue: *EventQueue, single: Single, event: Event) void {
        if (queue.singles.get(single)) |index| {
            queue.entries[index].event = event;
        } else {
            queue.singles.set(single, queue.append(event));
        }
    }

    fn push_input(queue: *EventQueue, input: Input) void {
        if (input == .reset) return queue.lose(input, input.reset.lost_count);
        // Until the app knows that it lost something, the rest would only confuse it.
        if (queue.singles.get(.reset) != null) return queue.lose(input, 1);
        if (queue.merge_move(input)) return queue.state.apply(input);
        const before = queue.state;
        queue.state.apply(input);
        if (queue.count + 1 + queue.room_reserved() > queue.entries.len) {
            queue.state = before;
            return queue.lose(input, 1);
        }
        _ = queue.append(.{ .input = input });
    }

    /// Only two moves with nothing between them. Across a button, a key or the wheel the order
    /// would change, and a click would land somewhere else.
    fn merge_move(queue: *EventQueue, input: Input) bool {
        if (input != .pointer_moved) return false;
        if (queue.count == 0) return false;
        const last = &queue.entries[queue.index_of(queue.count - 1)];
        if (last.event != .input) return false;
        if (last.event.input != .pointer_moved) return false;
        last.* = .{ .time_ns = queue.time_last_ns, .event = .{ .input = input } };
        return true;
    }

    /// The reset takes the place of the event and tells what is true after it.
    fn lose(queue: *EventQueue, input: Input, count: u32) void {
        const lost_before = if (queue.singles.get(.reset)) |index|
            queue.entries[index].event.input.reset.lost_count
        else
            0;
        queue.state.apply(input);
        queue.state = .{ .pointer = queue.state.pointer, .focused = queue.state.focused };
        queue.push_single(.reset, .{ .input = .{ .reset = .{
            .lost_count = lost_before +| count,
            .pointer = queue.state.pointer,
            .focused = queue.state.focused,
        } } });
    }

    /// For the single events that are not here yet, and to release everything that is held.
    fn room_reserved(queue: *const EventQueue) u32 {
        var room: u32 = queue.state.held_count;
        for (queue.singles.values) |single| room += @intFromBool(single == null);
        return room;
    }

    fn append(queue: *EventQueue, event: Event) u32 {
        assert(queue.count < queue.entries.len);
        const index = queue.index_of(queue.count);
        queue.entries[index] = .{ .time_ns = queue.time_last_ns, .event = event };
        queue.count += 1;
        return index;
    }

    fn index_of(queue: *const EventQueue, offset: u32) u32 {
        return (queue.first + offset) % queue.capacity();
    }

    fn capacity(queue: *const EventQueue) u32 {
        return @intCast(queue.entries.len);
    }
};

fn geometry_of(width: u32) Event {
    return .{ .geometry = .{ .size = .{ .width = width, .height = 1 }, .scale_120 = 120 } };
}

const nothing_copied: Event = .{ .clipboard = .{ .from = .clipboard, .result = .nothing } };

fn move_to(x: f32) Event {
    return .{ .input = .{ .pointer_moved = .{ .x = x, .y = 0 } } };
}

fn key_event(code: u32, way: enum { down, up }) Event {
    return .{ .input = switch (way) {
        .down => .{ .key_pressed = .{ .key = @fromBackingInt(code) } },
        .up => .{ .key_released = @fromBackingInt(code) },
    } };
}

test "event queue: keeps the order and only the last geometry" {
    var queue: EventQueue = try .init(std.testing.allocator, 8);
    defer queue.deinit(std.testing.allocator);
    try std.testing.expectEqual(null, queue.pop());
    queue.push(1, geometry_of(10));
    queue.push(2, .frame_taken);
    queue.push(3, geometry_of(20));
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
    var queue: EventQueue = try .init(std.testing.allocator, 8);
    defer queue.deinit(std.testing.allocator);
    for (0..1_000) |index| {
        queue.push(index, geometry_of(@intCast(index + 1)));
        if (index % 100 == 0) queue.push(index, .frame_taken);
        if (index % 200 == 0) while (queue.pop()) |_| {};
    }
    try std.testing.expect(queue.count <= 3);
}

test "event queue: moves merge, but never across a button" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.push(1, .{ .input = .{ .pointer_entered = .{ .x = 0, .y = 0 } } });
    queue.push(2, move_to(1));
    queue.push(3, move_to(2));
    queue.push(4, .{ .input = .{ .button_pressed = .left } });
    queue.push(5, move_to(3));
    queue.push(6, move_to(4));
    _ = queue.pop();
    const before = queue.pop().?;
    try std.testing.expectEqual(3, before.time_ns);
    try std.testing.expectEqual(2, before.event.input.pointer_moved.x);
    try std.testing.expectEqual(.left, queue.pop().?.event.input.button_pressed);
    try std.testing.expectEqual(4, queue.pop().?.event.input.pointer_moved.x);
    try std.testing.expectEqual(null, queue.pop());
}

test "event queue: exactly full, one too many, and the room that was kept" {
    var queue: EventQueue = try .init(std.testing.allocator, 13);
    defer queue.deinit(std.testing.allocator);
    queue.push(0, .{ .input = .focus_gained });
    // 13 = 5 single events + 1 for the focus + 3 keys that go down and up, and one place left.
    for (1..4) |code| queue.push(0, key_event(@intCast(code), .down));
    try std.testing.expectEqual(4, queue.count);
    queue.push(0, key_event(4, .down));
    try std.testing.expect(queue.singles.get(.reset) != null);
    // Lost as well: the app has not heard yet that something is missing.
    queue.push(0, key_event(1, .up));
    queue.push(0, key_event(5, .down));
    queue.push(0, .close_requested);
    queue.push(0, geometry_of(1));
    queue.push(0, .frame_taken);
    queue.push(0, nothing_copied);
    try std.testing.expect(queue.has_answer());
    for (0..4) |_| try std.testing.expect(queue.pop().?.event.input != .reset);
    const reset = queue.pop().?.event.input.reset;
    // The release means nothing once the key is no longer held.
    try std.testing.expectEqual(2, reset.lost_count);
    try std.testing.expect(reset.focused);
    try std.testing.expectEqual(0, queue.state.held_count);
    queue.push(0, key_event(1, .down));
    for (0..4) |_| _ = queue.pop();
    try std.testing.expect(!queue.has_answer());
    try std.testing.expect(queue.pop().?.event.input == .key_pressed);
    try std.testing.expectEqual(null, queue.pop());
}

test "event queue: a release always fits" {
    var queue: EventQueue = try .init(std.testing.allocator, 14);
    defer queue.deinit(std.testing.allocator);
    queue.push(0, .{ .input = .focus_gained });
    for (1..5) |code| queue.push(0, key_event(@intCast(code), .down));
    for ([_]Event{ geometry_of(1), .frame_taken, .close_requested, nothing_copied }) |event| {
        queue.push(0, event);
    }
    for (1..5) |code| queue.push(0, key_event(@intCast(code), .up));
    try std.testing.expectEqual(null, queue.singles.get(.reset));
    try std.testing.expectEqual(13, queue.count);
}

test "event queue: no size, no scale and no clock can break it" {
    const most = std.math.maxInt(u32);
    var queue: EventQueue = try .init(std.testing.allocator, 8);
    defer queue.deinit(std.testing.allocator);
    const huge: Size = .{ .width = most, .height = 0 };
    queue.push(9, .{ .geometry = .{ .size = huge, .scale_120 = most } });
    queue.push(std.math.maxInt(u64), .{ .geometry = .{ .size = huge, .scale_120 = 0 } });
    queue.push(0, .close_requested);
    const geometry = queue.pop().?.event.geometry;
    try std.testing.expectEqual(Geometry.side_max, geometry.size.width);
    try std.testing.expectEqual(0, geometry.size.height);
    try std.testing.expectEqual(Geometry.scale_120_max, geometry.scale_120);
    try std.testing.expectEqual(std.math.maxInt(u64), queue.pop().?.time_ns);
}
