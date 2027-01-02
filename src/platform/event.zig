//! What reaches the app from outside, in one queue and in one order (D6). The clock is part of it:
//! nobody above this layer asks what time it is.
//!
//! The queue has a fixed size and never refuses an event: it merges, or it loses input and says so
//! (A14). Nothing offered to it can cause a panic (T20). ADR 0013 explains the rules.

const std = @import("std");
const stdx = @import("stdx");
const ClipboardAnswer = @import("clipboard.zig").ClipboardAnswer;
const DropNews = @import("drop.zig").DropNews;
const DesktopNews = @import("desktop.zig").DesktopNews;
const Input = @import("input.zig").Input;
const InputState = @import("input.zig").InputState;
const Message = @import("message.zig").Message;
const channels_max = @import("message.zig").channels_max;
const WindowIndex = stdx.WindowIndex;
const ChannelIndex = @import("message.zig").ChannelIndex;
const assert = stdx.assert;

pub const Size = stdx.Size;

pub const Geometry = struct {
    /// In pixels of the screen.
    size: Size,
    /// How many 120ths of a pixel a unit of the app takes: 120 is 1x and 180 is 1.5x.
    scale_120: u32,
    /// How the desktop shows it, which it says with the size.
    state: stdx.WindowState = .{},

    /// Larger than any screen. The graphics card may allow less.
    pub const side_max = 16_384;
    pub const scale_120_max = 120 * 32;
    /// How many parts of a scale are a whole one.
    const scale_unit = 120;

    /// Whether `next` is the same window in the same place, except that nobody sees it any more.
    pub fn is_only_hidden_in(geometry: Geometry, next: Geometry) bool {
        if (geometry.state.is_hidden or !next.state.is_hidden) return false;
        var hidden = geometry;
        hidden.state.is_hidden = true;
        return std.meta.eql(hidden, next);
    }

    /// How many pixels some units of the app take, to the closest one, for a window and for what
    /// floats over it. In whole numbers: 180 units at 1.2 are 216, and as a float somewhat more.
    /// Others choose both numbers, so their product may not fit in 32 bits.
    pub fn pixels_of(length: u32, scale_120: u32) u32 {
        const exact = (@as(u64, length) * scale_120 + scale_unit / 2) / scale_unit;
        return @intCast(std.math.clamp(exact, 1, side_max));
    }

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
            .state = geometry.state,
        };
    }
};

pub const Event = union(enum) {
    geometry: Geometry,
    /// The compositor took the last frame and it is a good moment for another.
    frame_taken,
    close_requested,
    /// The same for the first window, when who asks wants all of the app to end.
    quit_requested,
    /// The compositor placed or closed a popup, so the next frame draws it, or draws its float in
    /// the window again.
    popups_changed,
    /// A text that the app asked for, or why there is none. Recordings leave it out.
    clipboard: ClipboardAnswer,
    /// What is dragged over a window, or let go in it. Recordings leave it out too.
    drop: DropNews,
    /// What an input method shows now, instead of what it showed before. Its bytes stay until
    /// the next one.
    composed: stdx.Composed,
    input: Input,
    /// From another program.
    message: Message,
    /// Seconds since 1970 where the user is: their time zone is already in it. Only for showing
    /// it, because it may go back.
    time_of_day: u64,
    /// Of what the app asked the desktop for, or of what the person prefers in all of it.
    desktop: DesktopNews,
    /// What somebody who does not see the window asked to do in it.
    asked: Asked,
    /// Nothing happened but the time, which may be what a timer waits for.
    time_passed,
};

/// Something that a screen reader does in place of the person (ADR 0054).
pub const Asked = struct {
    window: WindowIndex,
    what: What,
    /// What it is done to, as `core.Thing` names it.
    node: u32,
    made: u64,
    /// Of a text, in bytes. A caret has only the first.
    start: u32 = 0,
    end: u32 = 0,
    /// The one that is put, in a control that has one.
    value: f32 = 0,

    pub const What = enum(u8) { click, focus, caret, select, value };
};

/// Says what is wrong when a window is asked for with a size that none can have. Every kind of
/// window asks here, so that the tests of an app see it too. A layer says its own size, where a
/// side of zero is from edge to edge.
pub fn require_size(size: Size, layer: ?stdx.Layer) void {
    if (layer != null) return;
    const least = @min(size.width, size.height);
    if (least > 0 and @max(size.width, size.height) <= Geometry.side_max) return;
    std.debug.panic("a window cannot open as {d} by {d}: each side is from 1 to {d}", .{
        size.width, size.height, Geometry.side_max,
    });
}

/// How many windows an app may have (ADR 0124).
pub const windows_max = 16;

pub const Entry = struct {
    /// Never before the one of the previous entry.
    time_ns: u64,
    event: Event,
    /// The window that it is for. Input is of the window that the pointer or the focus is in.
    /// What is of no window, such as the clipboard, a line or the time, says the first one, and
    /// the app hears it once.
    window: WindowIndex = .main,
};

comptime {
    // What docs/budgets/phase-2.md counts for each one.
    assert(@sizeOf(Entry) <= 64);
}

/// Of these at most one of each window waits in the queue, so each one always has its room.
const WindowSingle = enum { geometry, frame_taken, close_requested, popups_changed };

/// Of these at most one waits in the queue, so each one always has its room.
const Single = enum {
    clipboard,
    composed,
    reset,
    asked,
    drop,
    /// The rest have a room only when the app asks for them.
    time_of_day,
    desktop,
    end_0,
    end_1,
    end_2,
    end_3,

    /// What tells the app that a channel lost something or is over.
    fn end_of(channel: ChannelIndex) Single {
        assert(channel.index() < channels_max);
        return @fromBackingInt(@intCast(@backingInt(Single.end_0) + channel.index()));
    }

    /// Whether it has its room in every app. A new one has to say it here.
    fn is_always_kept(single: Single) bool {
        return switch (single) {
            .clipboard, .composed, .reset, .asked, .drop => true,
            .time_of_day, .desktop, .end_0, .end_1, .end_2, .end_3 => false,
        };
    }
};

/// Those of a window.
const window_single_count: u32 = @typeInfo(WindowSingle).@"enum".field_names.len;
/// Those that an app with one window always has room for.
const single_count = count: {
    var count = window_single_count;
    for (std.enums.values(Single)) |single| count += @intFromBool(single.is_always_kept());
    break :count count;
};

/// What an app wants to hear besides its first window. Anything else is dropped.
pub const Wanted = struct {
    time_of_day: bool = false,
    desktop: bool = false,
    channels: u8 = 0,
    windows: u8 = 1,
};

/// Messages may fill one part in this many, so that another program does not leave the user
/// without room.
const messages_share = 4;

pub const EventQueue = struct {
    entries: []Entry,
    first: u32 = 0,
    count: u32 = 0,
    /// Where each single event waits.
    singles: std.EnumArray(Single, ?u32) = .initFill(null),
    /// The same for each window.
    window_singles: [windows_max]std.EnumArray(WindowSingle, ?u32) = @splat(.initFill(null)),
    /// What is held once the app has seen everything that waits here.
    state: InputState = .{},
    time_last_ns: u64 = 0,
    wanted: Wanted = .{},
    /// How many lines of each channel wait here.
    lines_waiting: [channels_max]u32 = @splat(0),

    /// Enough for the single events and for a pointer that enters, and presses and releases.
    pub const events_min = single_count + 3;

    /// The same for an app with more windows, each with its own single events.
    pub fn events_min_for(windows: u8) u32 {
        assert(windows >= 1);
        assert(windows <= windows_max);
        return events_min + (windows - 1) * window_single_count;
    }

    pub fn init(allocator: std.mem.Allocator, events_max: u32) std.mem.Allocator.Error!EventQueue {
        assert(events_max >= events_min);
        return .{ .entries = try stdx.reserve(allocator, Entry, events_max) };
    }

    pub fn deinit(queue: *EventQueue, allocator: std.mem.Allocator) void {
        stdx.release(allocator, queue.entries);
        queue.* = undefined;
    }

    /// Before anything that is wanted arrives. Asking for the same again changes nothing.
    pub fn want(queue: *EventQueue, wanted: Wanted) void {
        assert(wanted.channels <= channels_max);
        assert(wanted.windows >= 1);
        assert(wanted.windows <= windows_max);
        const rooms = wanted.channels + @as(u32, @intFromBool(wanted.time_of_day)) +
            @intFromBool(wanted.desktop);
        assert(queue.entries.len >= events_min_for(wanted.windows) + rooms);
        // An end that waits in a room that is no longer kept would break every count.
        assert(wanted.channels >= queue.wanted.channels);
        assert(wanted.windows >= queue.wanted.windows);
        queue.wanted = .{
            .time_of_day = wanted.time_of_day or queue.wanted.time_of_day,
            .desktop = wanted.desktop or queue.wanted.desktop,
            .channels = wanted.channels,
            .windows = wanted.windows,
        };
    }

    /// Takes anything from anybody, for the first window. What makes no sense is dropped here, and
    /// nowhere else.
    pub fn push(queue: *EventQueue, time_ns: u64, event: Event) void {
        queue.push_in(time_ns, .main, event);
    }

    /// The same for a window. Of input only entering and getting the focus need it: the rest is of
    /// the window that the pointer or the focus is in.
    pub fn push_in(queue: *EventQueue, time_ns: u64, window: WindowIndex, event: Event) void {
        // A clock that goes back would make the app see negative durations.
        queue.time_last_ns = @max(queue.time_last_ns, time_ns);
        // A window that the app does not have is one that the platform closed already.
        if (window.index() >= queue.wanted.windows) return;
        switch (event) {
            .geometry => |offered| {
                const geometry = offered.bounded() orelse return;
                queue.push_window_single(window, .geometry, .{ .geometry = geometry });
            },
            .frame_taken => queue.push_window_single(window, .frame_taken, .frame_taken),
            .close_requested => {
                // Who wants more than that is not forgotten for it.
                if (queue.has_quit(window)) return;
                queue.push_window_single(window, .close_requested, .close_requested);
            },
            .quit_requested => {
                queue.push_window_single(.main, .close_requested, .quit_requested);
            },
            .popups_changed => queue.push_window_single(window, .popups_changed, .popups_changed),
            // With a place of its own: whoever asked waits for it, also after an overload.
            .clipboard => |answer| queue.push_single(.clipboard, .{ .clipboard = answer }),
            .drop => |offered| {
                const news = offered.sane() orelse return;
                // Nothing takes the place of what was let go, which whoever says it asked before.
                if (queue.has_dropped()) return;
                queue.push_single_in(window, .drop, .{ .drop = news });
            },
            // Only the last one counts, wherever it waits: it says nothing of what is written.
            .composed => |composed| queue.push_single(.composed, .{ .composed = composed }),
            .input => |offered| queue.push_offered(window, offered),
            .message => |message| queue.push_message(message),
            .time_of_day => |seconds| if (queue.wanted.time_of_day) {
                queue.push_single(.time_of_day, .{ .time_of_day = seconds });
            },
            .desktop => |news| if (queue.wanted.desktop) {
                queue.push_single(.desktop, .{ .desktop = news });
            },
            .asked => |asked| if (asked.window.index() < queue.wanted.windows) {
                queue.push_single(.asked, .{ .asked = asked });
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
        for (&queue.window_singles) |*singles| for (&singles.values) |*single| {
            if (single.* == queue.first) single.* = null;
        };
        const entry = queue.entries[queue.first];
        if (entry.event == .message and entry.event.message.what == .line) {
            queue.lines_waiting[entry.event.message.channel.index()] -= 1;
        }
        queue.first = (queue.first + 1) % queue.capacity();
        queue.count -= 1;
        return entry;
    }

    /// The window is not on the screen any more, so neither the pointer nor the focus is in it. A
    /// system may say so too, or never. What it says later of that window is late.
    pub fn leave_window(queue: *EventQueue, window: WindowIndex) void {
        const state = &queue.state;
        if (window.index() >= queue.wanted.windows) return;
        // The focus first: without it no key is held, for whoever hears the rest.
        queue.push_offered(window, .focus_lost);
        queue.push_offered(window, .pointer_left);
        if (state.finger_window == window) queue.push_offered(window, .finger_cancelled);
        assert(queue.count + queue.room_reserved() <= queue.entries.len);
    }

    /// The window closed. What waits here about it is not about the next one with its number. Only
    /// its input stays, because what comes after it counts on it.
    pub fn forget_window(queue: *EventQueue, window: WindowIndex) void {
        assert(window != .main);
        queue.leave_window(window);
        const singles = &queue.window_singles[window.index()];
        for (&singles.values) |*single| {
            const index = single.* orelse continue;
            single.* = null;
            queue.remove(index);
        }
        const dropped = queue.singles.get(.drop) orelse return;
        if (queue.entries[dropped].window != window) return;
        queue.singles.set(.drop, null);
        queue.remove(dropped);
    }

    /// What came after it moves one place, wherever it is written down.
    fn remove(queue: *EventQueue, index: u32) void {
        const capacity_now = queue.capacity();
        const removed = (index + capacity_now - queue.first) % capacity_now;
        assert(removed < queue.count);
        for (removed + 1..queue.count) |offset| {
            const from = queue.index_of(@intCast(offset));
            queue.entries[queue.index_of(@intCast(offset - 1))] = queue.entries[from];
        }
        queue.count -= 1;
        for (&queue.singles.values) |*single| queue.follow(single, removed);
        for (&queue.window_singles) |*singles| {
            for (&singles.values) |*single| queue.follow(single, removed);
        }
    }

    fn follow(queue: *const EventQueue, single: *?u32, removed: u32) void {
        const index = single.* orelse return;
        const offset = (index + queue.capacity() - queue.first) % queue.capacity();
        if (offset > removed) single.* = queue.index_of(offset - 1);
    }

    /// Whether a text from the clipboard is in here. Until the app takes it, it must not change.
    pub fn has_answer(queue: *const EventQueue) bool {
        return queue.singles.get(.clipboard) != null;
    }

    /// Whether news of the desktop wait in here. Others would take their place.
    pub fn has_desktop(queue: *const EventQueue) bool {
        return queue.singles.get(.desktop) != null;
    }

    fn has_quit(queue: *const EventQueue, window: WindowIndex) bool {
        const singles = &queue.window_singles[window.index()];
        const index = singles.get(.close_requested) orelse return false;
        return queue.entries[index].event == .quit_requested;
    }

    /// Whether something that was let go waits in here. Until the app takes it, it must not change.
    pub fn has_dropped(queue: *const EventQueue) bool {
        const index = queue.singles.get(.drop) orelse return false;
        return queue.entries[index].event.drop == .dropped;
    }

    /// Whether something that a screen reader asked for waits in here. Another would replace it.
    pub fn has_asked(queue: *const EventQueue) bool {
        return queue.singles.get(.asked) != null;
    }

    /// Replaces the one that waits. It keeps its place, as nobody saw what came after it.
    fn push_single(queue: *EventQueue, single: Single, event: Event) void {
        queue.push_single_in(queue.window_of(event), single, event);
    }

    fn push_single_in(queue: *EventQueue, window: WindowIndex, single: Single, event: Event) void {
        if (queue.singles.get(single)) |index| {
            queue.entries[index].event = event;
            queue.entries[index].window = window;
        } else {
            queue.singles.set(single, queue.append_in(window, event));
        }
    }

    fn push_window_single(
        queue: *EventQueue,
        window: WindowIndex,
        single: WindowSingle,
        event: Event,
    ) void {
        const singles = &queue.window_singles[window.index()];
        if (singles.get(single)) |index| {
            queue.entries[index].event = event;
        } else {
            singles.set(single, queue.append_in(window, event));
        }
    }

    /// Entering a window, or getting the focus in one, leaves the window that had it before. A
    /// leave from a window that does not have it is late, and says nothing.
    fn push_offered(queue: *EventQueue, window: WindowIndex, offered: Input) void {
        const state = &queue.state;
        switch (offered) {
            .pointer_entered => if (state.pointer != null and state.pointer_window != window) {
                queue.push_input(.pointer_left);
            },
            .focus_gained => if (state.focused and state.focus_window != window) {
                queue.push_input(.focus_lost);
            },
            .pointer_left => if (state.pointer_window != window) return,
            .focus_lost => if (state.focus_window != window) return,
            else => {},
        }
        var input = state.accept(offered) orelse return;
        // What it says of windows that the app does not have is not true.
        if (input == .reset) {
            const reset = &input.reset;
            if (reset.pointer_window.index() >= queue.wanted.windows) reset.pointer = null;
            if (reset.focus_window.index() >= queue.wanted.windows) reset.focused = false;
            if (reset.pointer == null) reset.pointer_window = .main;
            if (!reset.focused) {
                reset.focus_window = .main;
                reset.modifiers = .{};
            }
        }
        switch (input) {
            .pointer_entered => state.pointer_window = window,
            .focus_gained => state.focus_window = window,
            .finger_pressed => state.finger_window = window,
            else => {},
        }
        queue.push_input(input);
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
    pub fn has_room_for_line(queue: *const EventQueue, channel: ChannelIndex) bool {
        if (channel.index() >= queue.wanted.channels) return false;
        // Until the app knows that it lost something, the rest would only confuse it.
        if (queue.singles.get(.end_of(channel)) != null) return false;
        var lines: u32 = 0;
        for (queue.lines_waiting) |count| lines += count;
        if (lines >= queue.entries.len / messages_share) return false;
        return queue.count + 1 + queue.room_reserved() <= queue.entries.len;
    }

    /// A line that does not fit is lost, and the app hears that instead.
    fn push_message(queue: *EventQueue, message: Message) void {
        if (message.channel.index() >= queue.wanted.channels) return;
        const end: Single = .end_of(message.channel);
        if (message.what == .line) {
            if (queue.has_room_for_line(message.channel)) {
                queue.lines_waiting[message.channel.index()] += 1;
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
        if (input != .pointer_moved and input != .finger_moved) return false;
        if (queue.count == 0) return false;
        const last = &queue.entries[queue.index_of(queue.count - 1)];
        if (last.event != .input) return false;
        if (std.meta.activeTag(last.event.input) != std.meta.activeTag(input)) return false;
        // In the same window: moving to another one leaves this one first.
        last.* = .{
            .time_ns = queue.time_last_ns,
            .event = .{ .input = input },
            .window = last.window,
        };
        return true;
    }

    /// The reset takes the place of the event and tells what is true after it.
    fn lose(queue: *EventQueue, input: Input, count: u32) void {
        const lost_before = if (queue.singles.get(.reset)) |index|
            queue.entries[index].event.input.reset.lost_count
        else
            0;
        queue.state.apply(input);
        const state = queue.state;
        queue.state = .{
            .pointer = state.pointer,
            .focused = state.focused,
            .pointer_window = state.pointer_window,
            .focus_window = state.focus_window,
            .finger_window = state.finger_window,
            .modifiers = state.modifiers,
            .caps_lock = state.caps_lock,
        };
        queue.push_single(.reset, .{ .input = .{ .reset = .{
            .lost_count = lost_before +| count,
            .pointer = state.pointer,
            .focused = state.focused,
            .pointer_window = state.pointer_window,
            .focus_window = state.focus_window,
            .modifiers = state.modifiers,
            .caps_lock = state.caps_lock,
        } } });
    }

    /// For the single events that are not here yet, and to release everything that is held.
    fn room_reserved(queue: *const EventQueue) u32 {
        var room: u32 = queue.state.held_count;
        for (std.enums.values(Single)) |single| {
            if (!queue.keeps_room(single)) continue;
            room += @intFromBool(queue.singles.get(single) == null);
        }
        for (queue.window_singles[0..queue.wanted.windows]) |singles| {
            for (singles.values) |single| room += @intFromBool(single == null);
        }
        return room;
    }

    fn keeps_room(queue: *const EventQueue, single: Single) bool {
        if (single.is_always_kept()) return true;
        return switch (single) {
            .time_of_day => queue.wanted.time_of_day,
            .desktop => queue.wanted.desktop,
            else => @backingInt(single) - @backingInt(Single.end_0) < queue.wanted.channels,
        };
    }

    fn append(queue: *EventQueue, event: Event) u32 {
        return queue.append_in(queue.window_of(event), event);
    }

    fn append_in(queue: *EventQueue, window: WindowIndex, event: Event) u32 {
        assert(queue.count < queue.entries.len);
        assert(window.index() < queue.wanted.windows);
        const index = queue.index_of(queue.count);
        queue.entries[index] = .{ .time_ns = queue.time_last_ns, .event = event, .window = window };
        queue.count += 1;
        return index;
    }

    /// Input is of the window that the pointer or the focus is in, and what an input method
    /// composes too. The rest is of no window.
    fn window_of(queue: *const EventQueue, event: Event) WindowIndex {
        const state = &queue.state;
        return switch (event) {
            .input => |input| switch (input) {
                .pointer_entered, .pointer_moved, .pointer_left => state.pointer_window,
                .button_pressed, .button_released, .scrolled, .pinched => state.pointer_window,
                .slid, .pushed => state.pointer_window,
                .finger_pressed, .finger_moved => state.finger_window,
                .finger_released, .finger_cancelled => state.finger_window,
                .reset => |reset| reset.focus_window,
                else => state.focus_window,
            },
            .composed => state.focus_window,
            .asked => |asked| asked.window,
            else => .main,
        };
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

test "event queue: who wants the app to end is heard, whoever closes its window too" {
    var queue: EventQueue = try .init(std.testing.allocator, EventQueue.events_min);
    defer queue.deinit(std.testing.allocator);
    queue.push(1, .close_requested);
    queue.push(2, .quit_requested);
    queue.push(3, .close_requested);
    try std.testing.expectEqual(.quit_requested, std.meta.activeTag(queue.pop().?.event));
    try std.testing.expectEqual(null, queue.pop());
    queue.push(4, .close_requested);
    try std.testing.expectEqual(.close_requested, std.meta.activeTag(queue.pop().?.event));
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
    var queue: EventQueue = try .init(std.testing.allocator, single_count + 8);
    defer queue.deinit(std.testing.allocator);
    queue.push(0, .{ .input = .focus_gained });
    // 1 for the focus, 3 keys that go down and up, and one place left.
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

test "event queue: the smallest one has room for a click after nothing else" {
    var queue: EventQueue = try .init(std.testing.allocator, EventQueue.events_min);
    defer queue.deinit(std.testing.allocator);
    queue.push(1, .{ .input = .{ .pointer_entered = .{ .x = 0, .y = 0 } } });
    queue.push(2, .{ .input = .{ .button_pressed = .left } });
    queue.push(3, .{ .input = .{ .button_released = .left } });
    try std.testing.expectEqual(null, queue.singles.get(.reset));
    // Nothing more than that is kept.
    var nothing: EventQueue = .{ .entries = &.{} };
    try std.testing.expectEqual(EventQueue.events_min, nothing.room_reserved() + 3);
}

test "event queue: a release always fits" {
    var queue: EventQueue = try .init(std.testing.allocator, single_count + 10);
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

test "geometry: lengths are rounded as the protocol says and never reach zero" {
    const pixels_of = Geometry.pixels_of;
    try std.testing.expectEqual(100, pixels_of(100, 120));
    try std.testing.expectEqual(150, pixels_of(100, 180));
    try std.testing.expectEqual(126, pixels_of(101, 150));
    try std.testing.expectEqual(216, pixels_of(180, 144));
    try std.testing.expectEqual(1, pixels_of(1, 1));
    const most = std.math.maxInt(u32);
    try std.testing.expectEqual(Geometry.side_max, pixels_of(most, most));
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

fn line(channel: ChannelIndex, bytes: []const u8) Event {
    return .{ .message = .{ .channel = channel, .what = .line, .bytes = bytes } };
}

test "event queue: lines keep their order, and what nobody asked for is dropped" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.push(1, line(.of(0), "early"));
    queue.push(1, .{ .time_of_day = 5 });
    try std.testing.expectEqual(null, queue.pop());
    queue.want(.{ .time_of_day = true, .channels = 2 });
    queue.push(1, line(.of(0), "a"));
    queue.push(2, .{ .time_of_day = 6 });
    queue.push(3, line(.of(1), "b"));
    queue.push(3, line(.of(2), "nobody"));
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
        try std.testing.expect(queue.has_room_for_line(.of(0)));
        queue.push(0, line(.of(0), "x"));
    }
    try std.testing.expect(!queue.has_room_for_line(.of(0)));
    try std.testing.expect(!queue.has_room_for_line(.of(1)));
    queue.push(0, line(.of(0), "x"));
    queue.push(0, line(.of(0), "x"));
    for (0..4) |_| try std.testing.expectEqual(.line, queue.pop().?.event.message.what);
    // There is room again, and the app does not know yet that something is missing.
    try std.testing.expect(!queue.has_room_for_line(.of(0)));
    try std.testing.expect(queue.has_room_for_line(.of(1)));
    try std.testing.expectEqual(.lost, queue.pop().?.event.message.what);
    try std.testing.expectEqual(null, queue.pop());
    try std.testing.expect(queue.has_room_for_line(.of(0)));
}

test "event queue: the end of a channel always fits, and nothing undoes it" {
    var queue: EventQueue = try .init(std.testing.allocator, single_count + 10);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .channels = 1 });
    queue.push(0, .{ .input = .focus_gained });
    // Places for a press and its release, until only those that are kept are left.
    for (1..5) |code| queue.push(0, key_event(@intCast(code), .down));
    try std.testing.expectEqual(null, queue.singles.get(.reset));
    try std.testing.expect(!queue.has_room_for_line(.of(0)));
    queue.push(0, line(.of(0), "x"));
    queue.push(0, .{ .message = .{ .channel = .of(0), .what = .closed } });
    queue.push(0, .{ .message = .{ .channel = .of(0), .what = .lost } });
    queue.push(0, line(.of(0), "x"));
    var ends: u32 = 0;
    while (queue.pop()) |entry| {
        if (entry.event != .message) continue;
        try std.testing.expectEqual(.closed, entry.event.message.what);
        ends += 1;
    }
    try std.testing.expectEqual(1, ends);
}

test "event queue: each window keeps its own single events, and only those of the app have room" {
    const windows = 3;
    var queue: EventQueue = try .init(std.testing.allocator, EventQueue.events_min_for(windows));
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .windows = windows });
    queue.push_in(1, .main, geometry_of(10));
    queue.push_in(2, .of(2), geometry_of(30));
    queue.push_in(3, .main, geometry_of(11));
    queue.push_in(4, .of(1), .frame_taken);
    queue.push_in(5, .of(2), .close_requested);
    queue.push_in(6, .of(1), .frame_taken);
    const expected = [_]struct { u8, Event }{
        .{ 0, geometry_of(11) },
        .{ 2, geometry_of(30) },
        .{ 1, .frame_taken },
        .{ 2, .close_requested },
    };
    for (expected) |pair| {
        const entry = queue.pop().?;
        try std.testing.expectEqual(WindowIndex.of(pair[0]), entry.window);
        try std.testing.expectEqual(pair[1], entry.event);
    }
    try std.testing.expectEqual(null, queue.pop());
    // Every window that may get one keeps its room, so the frame of each one always fits.
    for (0..100) |code| queue.push_in(0, .main, key_event(@intCast(code), .down));
    for (0..windows) |window| queue.push_in(0, .of(window), .frame_taken);
    var frames: u32 = 0;
    while (queue.pop()) |entry| frames += @intFromBool(entry.event == .frame_taken);
    try std.testing.expectEqual(windows, frames);
}

test "event queue: input is of the window of the pointer or the focus, which leave before going" {
    var queue: EventQueue = try .init(std.testing.allocator, 32);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .windows = 2 });
    queue.push_in(0, .of(1), .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } });
    queue.push_in(0, .main, .{ .input = .{ .button_pressed = .left } });
    queue.push_in(0, .main, .{ .input = .focus_gained });
    queue.push_in(0, .of(1), key_event(30, .down));
    // Into the other window, while the button and the key are held.
    queue.push_in(0, .main, .{ .input = .{ .pointer_entered = .{ .x = 1, .y = 1 } } });
    queue.push_in(0, .of(1), .{ .input = .focus_gained });
    // A leave of a window that the pointer is not in any more says nothing.
    queue.push_in(0, .of(1), .{ .input = .pointer_left });
    queue.push_in(0, .main, move_to(2));
    const expected = [_]struct { u8, std.meta.Tag(Input) }{
        .{ 1, .pointer_entered },
        .{ 1, .button_pressed },
        .{ 0, .focus_gained },
        .{ 0, .key_pressed },
        .{ 1, .pointer_left },
        .{ 0, .pointer_entered },
        .{ 0, .focus_lost },
        .{ 1, .focus_gained },
        .{ 0, .pointer_moved },
    };
    for (expected) |pair| {
        const entry = queue.pop().?;
        try std.testing.expectEqual(WindowIndex.of(pair[0]), entry.window);
        try std.testing.expectEqual(pair[1], std.meta.activeTag(entry.event.input));
    }
    try std.testing.expectEqual(null, queue.pop());
    try std.testing.expectEqual(0, queue.state.held_count);
}

test "event queue: a reset that names a window that the app does not have says nothing of it" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .windows = 2 });
    queue.push_in(0, .main, .{ .input = .{ .reset = .{
        .pointer = .{ .x = 1, .y = 1 },
        .pointer_window = .of(3),
        .focused = true,
        .focus_window = .of(1),
    } } });
    const reset = queue.pop().?.event.input.reset;
    try std.testing.expectEqual(null, reset.pointer);
    try std.testing.expectEqual(WindowIndex.main, reset.pointer_window);
    try std.testing.expect(reset.focused);
    try std.testing.expectEqual(WindowIndex.of(1), reset.focus_window);
}

test "event queue: moves that merge stay in their window" {
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    queue.want(.{ .windows = 2 });
    queue.push_in(0, .of(1), .{ .input = .{ .pointer_entered = .{ .x = 0, .y = 0 } } });
    queue.push_in(1, .main, move_to(1));
    queue.push_in(2, .main, move_to(2));
    _ = queue.pop();
    const moved = queue.pop().?;
    try std.testing.expectEqual(WindowIndex.of(1), moved.window);
    try std.testing.expectEqual(2, moved.event.input.pointer_moved.x);
}

test "event queue: nobody is in a window that closed, and what waited of it is not of the next" {
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, EventQueue.events_min_for(3) + 8);
    defer queue.deinit(allocator);
    queue.want(.{ .windows = 3 });
    const second: WindowIndex = .of(1);
    // So that the places go around the end of the memory.
    for (0..queue.entries.len - 2) |_| {
        queue.push(0, .frame_taken);
        _ = queue.pop();
    }
    queue.push_in(0, second, .{ .input = .focus_gained });
    queue.push_in(0, second, .{ .input = .{ .pointer_entered = .{ .x = 1, .y = 1 } } });
    queue.push_in(0, second, geometry_of(10));
    queue.push_in(0, second, .{ .input = .{ .button_pressed = .left } });
    queue.push_in(0, second, .close_requested);
    queue.push_in(0, .of(2), geometry_of(20));
    queue.push_in(0, .main, .close_requested);
    queue.forget_window(second);
    try std.testing.expectEqual(0, queue.state.held_count);
    // The next one with its number is told everything again.
    queue.push_in(0, second, .{ .input = .focus_gained });
    queue.push_in(0, .of(2), geometry_of(30));
    const Tag = std.meta.Tag(Event);
    const Heard = struct { u32, Tag };
    var heard: [16]Heard = undefined;
    var count: usize = 0;
    while (queue.pop()) |entry| : (count += 1) {
        heard[count] = .{ @intCast(entry.window.index()), entry.event };
        if (entry.event == .geometry) {
            try std.testing.expectEqual(30, entry.event.geometry.size.width);
        }
    }
    try std.testing.expectEqualSlices(Heard, &.{
        .{ 1, .input },           .{ 1, .input }, .{ 1, .input }, .{ 2, .geometry },
        .{ 0, .close_requested }, .{ 1, .input }, .{ 1, .input }, .{ 1, .input },
    }, heard[0..count]);
    try std.testing.expect(queue.state.focused and queue.state.pointer == null);
}

test "event queue: what was let go in a window that closed is not of the next one" {
    var queue: EventQueue = try .init(std.testing.allocator, 32);
    defer queue.deinit(std.testing.allocator);
    queue.wanted.windows = 3;
    const card: Event = .{ .drop = .{ .dropped = .{
        .at = .{ .x = 1, .y = 1 },
        .kind = .text,
        .bytes = "a card",
    } } };
    for ([_]WindowIndex{ .of(1), .of(2) }) |over| {
        queue.push_in(1, over, card);
        queue.forget_window(.of(1));
        const is_there = over != WindowIndex.of(1);
        try std.testing.expectEqual(is_there, queue.has_dropped());
        try std.testing.expectEqual(is_there, queue.pop() != null);
    }
}
