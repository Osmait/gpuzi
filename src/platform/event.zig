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
const Message = @import("message.zig").Message;
const channels_max = @import("message.zig").channels_max;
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
    /// The compositor placed or closed a popup, so the next frame draws it, or draws its float in
    /// the window again.
    popups_changed,
    /// A text that the app asked for, or why there is none. Recordings leave it out.
    clipboard: ClipboardAnswer,
    /// What an input method shows now, instead of what it showed before. Its bytes stay until
    /// the next one.
    composed: stdx.Composed,
    input: Input,
    /// From another program.
    message: Message,
    /// Seconds since 1970 where the user is: their time zone is already in it. Only for showing
    /// it, because it may go back.
    time_of_day: u64,
    /// Nothing happened but the time, which may be what a timer waits for.
    time_passed,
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
const Single = enum {
    geometry,
    frame_taken,
    close_requested,
    popups_changed,
    clipboard,
    composed,
    reset,
    /// The rest have a room only when the app asks for them.
    time_of_day,
    end_0,
    end_1,
    end_2,
    end_3,

    /// What tells the app that a channel lost something or is over.
    fn end_of(channel: u8) Single {
        assert(channel < channels_max);
        return @fromBackingInt(@intCast(@backingInt(Single.end_0) + channel));
    }
};
const single_count = 6;

/// What an app wants to hear besides its window. Anything else is dropped.
pub const Wanted = struct { time_of_day: bool = false, channels: u8 = 0 };

/// Messages may fill one part in this many, so that another program does not leave the user
/// without room.
const messages_share = 4;

pub const EventQueue = struct {
    entries: []Entry,
    first: u32 = 0,
    count: u32 = 0,
    /// Where each single event waits.
    singles: std.EnumArray(Single, ?u32) = .initFill(null),
    /// What is held once the app has seen everything that waits here.
    state: InputState = .{},
    time_last_ns: u64 = 0,
    wanted: Wanted = .{},
    /// How many lines of each channel wait here.
    lines_waiting: [channels_max]u32 = @splat(0),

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

    /// Before anything that is wanted arrives. Asking for the same again changes nothing.
    pub fn want(queue: *EventQueue, wanted: Wanted) void {
        assert(wanted.channels <= channels_max);
        const rooms = wanted.channels + @as(u32, @intFromBool(wanted.time_of_day));
        assert(queue.entries.len >= events_min + rooms);
        // An end that waits in a room that is no longer kept would break every count.
        assert(wanted.channels >= queue.wanted.channels);
        queue.wanted = .{
            .time_of_day = wanted.time_of_day or queue.wanted.time_of_day,
            .channels = wanted.channels,
        };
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
            .popups_changed => queue.push_single(.popups_changed, .popups_changed),
            // With a place of its own: whoever asked waits for it, also after an overload.
            .clipboard => |answer| queue.push_single(.clipboard, .{ .clipboard = answer }),
            // Only the last one counts, wherever it waits: it says nothing of what is written.
            .composed => |composed| queue.push_single(.composed, .{ .composed = composed }),
            .input => |offered| {
                const input = queue.state.accept(offered) orelse return;
                queue.push_input(input);
            },
            .message => |message| queue.push_message(message),
            .time_of_day => |seconds| if (queue.wanted.time_of_day) {
                queue.push_single(.time_of_day, .{ .time_of_day = seconds });
            },
            // Whoever has a timer asks again, so this one does not need a room of its own.
            .time_passed => if (queue.count + 1 + queue.room_reserved() <= queue.entries.len) {
                _ = queue.append(.time_passed);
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
        if (entry.event == .message and entry.event.message.what == .line) {
            queue.lines_waiting[entry.event.message.channel] -= 1;
        }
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

    /// Whether a line of this channel would arrive. Who reads from outside asks first, and leaves
    /// there what does not fit yet.
    pub fn has_room_for_line(queue: *const EventQueue, channel: u8) bool {
        if (channel >= queue.wanted.channels) return false;
        // Until the app knows that it lost something, the rest would only confuse it.
        if (queue.singles.get(.end_of(channel)) != null) return false;
        var lines: u32 = 0;
        for (queue.lines_waiting) |count| lines += count;
        if (lines >= queue.entries.len / messages_share) return false;
        return queue.count + 1 + queue.room_reserved() <= queue.entries.len;
    }

    /// A line that does not fit is lost, and the app hears that instead.
    fn push_message(queue: *EventQueue, message: Message) void {
        if (message.channel >= queue.wanted.channels) return;
        const end: Single = .end_of(message.channel);
        if (message.what == .line) {
            if (queue.has_room_for_line(message.channel)) {
                queue.lines_waiting[message.channel] += 1;
                _ = queue.append(.{ .message = message });
                return;
            }
        }
        const is_over = if (queue.singles.get(end)) |index|
            queue.entries[index].event.message.what == .closed
        else
            false;
        queue.push_single(end, .{ .message = .{
            .channel = message.channel,
            .what = if (is_over or message.what == .closed) .closed else .lost,
        } });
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
        for (std.enums.values(Single)) |single| {
            if (!queue.keeps_room(single)) continue;
            room += @intFromBool(queue.singles.get(single) == null);
        }
        return room;
    }

    fn keeps_room(queue: *const EventQueue, single: Single) bool {
        return switch (single) {
            .geometry, .frame_taken, .close_requested, .popups_changed => true,
            .clipboard, .composed, .reset => true,
            .time_of_day => queue.wanted.time_of_day,
            else => @backingInt(single) - @backingInt(Single.end_0) < queue.wanted.channels,
        };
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
    var queue: EventQueue = try .init(std.testing.allocator, EventQueue.events_min);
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
    var queue: EventQueue = try .init(std.testing.allocator, EventQueue.events_min);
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
    var queue: EventQueue = try .init(std.testing.allocator, 14);
    defer queue.deinit(std.testing.allocator);
    queue.push(0, .{ .input = .focus_gained });
    // 14 = 6 single events + 1 for the focus + 3 keys that go down and up, and one place left.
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
    for ([_][]const u8{ "に", "にほ" }) |text| queue.push(0, .{ .composed = .{ .text = text } });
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
    // In the place that was kept for it, and only the last one.
    try std.testing.expectEqualStrings("にほ", queue.pop().?.event.composed.text);
    try std.testing.expect(queue.pop().?.event.input == .key_pressed);
    try std.testing.expectEqual(null, queue.pop());
}

test "event queue: a release always fits" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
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
    var queue: EventQueue = try .init(std.testing.allocator, EventQueue.events_min);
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

fn line(channel: u8, bytes: []const u8) Event {
    return .{ .message = .{ .channel = channel, .what = .line, .bytes = bytes } };
}

test "event queue: lines keep their order, and what nobody asked for is dropped" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.push(1, line(0, "early"));
    queue.push(1, .{ .time_of_day = 5 });
    try std.testing.expectEqual(null, queue.pop());
    queue.want(.{ .time_of_day = true, .channels = 2 });
    queue.push(1, line(0, "a"));
    queue.push(2, .{ .time_of_day = 6 });
    queue.push(3, line(1, "b"));
    queue.push(3, line(2, "nobody"));
    queue.push(4, .{ .time_of_day = 7 });
    try std.testing.expectEqualStrings("a", queue.pop().?.event.message.bytes);
    try std.testing.expectEqual(7, queue.pop().?.event.time_of_day);
    try std.testing.expectEqualStrings("b", queue.pop().?.event.message.bytes);
    try std.testing.expectEqual(null, queue.pop());
}

test "event queue: lines have a share, and one too many is told once" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .channels = 2 });
    for (0..4) |_| {
        try std.testing.expect(queue.has_room_for_line(0));
        queue.push(0, line(0, "x"));
    }
    try std.testing.expect(!queue.has_room_for_line(0));
    try std.testing.expect(!queue.has_room_for_line(1));
    queue.push(0, line(0, "x"));
    queue.push(0, line(0, "x"));
    for (0..4) |_| try std.testing.expectEqual(.line, queue.pop().?.event.message.what);
    // There is room again, and the app does not know yet that something is missing.
    try std.testing.expect(!queue.has_room_for_line(0));
    try std.testing.expect(queue.has_room_for_line(1));
    try std.testing.expectEqual(.lost, queue.pop().?.event.message.what);
    try std.testing.expectEqual(null, queue.pop());
    try std.testing.expect(queue.has_room_for_line(0));
}

test "event queue: the end of a channel always fits, and nothing undoes it" {
    var queue: EventQueue = try .init(std.testing.allocator, 17);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .channels = 1 });
    queue.push(0, .{ .input = .focus_gained });
    // Places for a press and its release, until only the eight that are kept are left.
    for (1..5) |code| queue.push(0, key_event(@intCast(code), .down));
    try std.testing.expectEqual(null, queue.singles.get(.reset));
    try std.testing.expect(!queue.has_room_for_line(0));
    queue.push(0, line(0, "x"));
    queue.push(0, .{ .message = .{ .channel = 0, .what = .closed } });
    queue.push(0, .{ .message = .{ .channel = 0, .what = .lost } });
    queue.push(0, line(0, "x"));
    var ends: u32 = 0;
    while (queue.pop()) |entry| {
        if (entry.event != .message) continue;
        try std.testing.expectEqual(.closed, entry.event.message.what);
        ends += 1;
    }
    try std.testing.expectEqual(1, ends);
}
