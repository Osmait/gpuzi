//! A window that exists only in memory. Its events are the ones of a script, with their own clock,
//! so a run can be repeated exactly.

const std = @import("std");
const stdx = @import("stdx");
const Event = @import("event.zig").Event;
const EventQueue = @import("event.zig").EventQueue;
const Geometry = @import("event.zig").Geometry;
const Size = @import("event.zig").Size;
const windows_max = @import("event.zig").windows_max;
const Patience = @import("sources.zig").Patience;
const PopupBox = @import("popups.zig").Box;
const PopupShown = @import("popups.zig").Shown;
const PopupState = @import("popups.zig").State(*anyopaque);
const popups_max = @import("popups.zig").popups_max;
const Writing = @import("writing.zig").Writing;
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

/// One return of `wait`. Often it brings nothing, as in a real window. Timers that end before its
/// time run first, each one at its own time, so a script can skip a whole day. Only the first one
/// comes before anybody knows what time it is, so a script with timers starts with an empty one.
pub const Moment = struct {
    time_ns: u64,
    event: ?Event = null,
    /// The next moment arrives in the same return.
    and_next: bool = false,
    /// For entering, getting the focus and what a window hears, such as its size. The rest of the
    /// input is of the window that the pointer or the focus is in.
    window: WindowIndex = .main,
};

pub const HeadlessWindow = struct {
    queue: *EventQueue,
    script: []const Moment,
    position: u32 = 0,
    start: Geometry,
    now_ns: u64 = 0,
    /// Of each window.
    frames_pending: [windows_max]bool = @splat(false),
    commit_counts: [windows_max]u32 = @splat(0),
    /// Of every window.
    commit_count: u32 = 0,
    /// As if the app hid it.
    is_away: bool = false,
    /// What an input method would know now.
    writing: ?Writing = null,
    pointer_shape: stdx.PointerShape = .default,
    /// How many times the shape was asked for, as a compositor would hear it.
    pointer_changes: u32 = 0,
    /// Without them every float stays in the window.
    has_popups: bool,
    /// Of each window.
    popups: [windows_max]Popups = @splat(.{}),
    /// How many were opened in all.
    popups_opened: u32 = 0,
    /// How much later than it was asked a wait ends, as real ones do.
    late_ns: u64 = 0,
    /// Room for an image that the app draws by itself. Without it there is no memory for one.
    room_for_image: []u32 = &.{},
    /// How many of them were shown, and how many frames had been before the last one.
    images_shown: u32 = 0,
    commits_before_image: u32 = 0,
    /// Of the first window. Nobody looks inside of them.
    native_views: stdx.NativeViewsShown = @splat(null),

    /// The ones that are open, and whether the compositor placed each one already.
    const Popups = struct {
        boxes: [popups_max]PopupBox = undefined,
        placed: [popups_max]bool = @splat(false),
        /// The loop said that its image is on its way.
        drawn: [popups_max]bool = @splat(false),
        count: u32 = 0,
    };

    pub const Options = struct {
        geometry: Geometry,
        script: []const Moment,
        /// The compositor places each one by the next return of `wait`.
        has_popups: bool = false,
    };

    pub fn init(window: *HeadlessWindow, queue: *EventQueue, options: Options) !void {
        window.* = .{
            .queue = queue,
            .script = options.script,
            .start = options.geometry,
            .has_popups = options.has_popups,
        };
        queue.push(0, .{ .geometry = options.geometry });
    }

    pub fn deinit(window: *HeadlessWindow) void {
        window.* = undefined;
    }

    pub fn lend_image(window: *HeadlessWindow, _: WindowIndex, size: Size) ?[]u32 {
        const count = @as(u64, size.width) * size.height;
        if (count > window.room_for_image.len) return null;
        return window.room_for_image[0..@intCast(count)];
    }

    pub fn show_image(window: *HeadlessWindow, _: WindowIndex, _: Size) void {
        window.images_shown += 1;
        window.commits_before_image = window.commit_count;
    }

    pub fn drop_image(_: *HeadlessWindow, _: WindowIndex) void {}

    /// The one to start with. Later ones arrive through the queue.
    pub fn geometry(window: *const HeadlessWindow) Geometry {
        return window.start;
    }

    /// Delivers the next moment of the script. After the last one it asks the app to quit, so that
    /// a run ends also for an app that goes on without a window.
    pub fn wait(window: *HeadlessWindow, patience: Patience) !void {
        // Only what the app closed by itself. The script says the rest.
        if (patience.sources) |sources| {
            sources.channels.tell(window.now_ns, window.queue);
            // A check may be the desktop itself, at the other end of a real bus.
            if (sources.desktop) |*desktop| if (!desktop.is_scripted) {
                desktop.pump(window.now_ns, window.queue);
            };
            if (sources.voice) |*voice| voice.pump();
        }
        for (&window.frames_pending, 0..) |*pending, index| {
            if (!pending.*) continue;
            pending.* = false;
            window.queue.push_in(window.now_ns, .of(index), .frame_taken);
        }
        for (&window.popups, 0..) |*popups, index| {
            const placed = popups.placed[0..popups.count];
            if (std.mem.allEqual(bool, placed, true)) continue;
            @memset(placed, true);
            window.queue.push_in(window.now_ns, .of(index), .popups_changed);
        }
        if (window.ends_before_the_next(patience)) |deadline_ns| {
            const next_ns = window.script[window.position].time_ns;
            window.now_ns = @max(window.now_ns, @min(deadline_ns +| window.late_ns, next_ns));
            return window.queue.push(window.now_ns, .time_passed);
        }
        if (window.position == window.script.len) {
            window.queue.push(window.now_ns, .quit_requested);
            return;
        }
        for (window.script[window.position..]) |moment| {
            window.position += 1;
            // Whatever the script says, as the outside would. Order is the business of the queue.
            window.now_ns = moment.time_ns;
            if (moment.event) |event| window.queue.push_in(moment.time_ns, moment.window, event);
            if (!moment.and_next) return;
        }
    }

    fn ends_before_the_next(window: *const HeadlessWindow, patience: Patience) ?u64 {
        const deadline_ns = patience.deadline_ns orelse return null;
        if (window.position == window.script.len) return null;
        if (window.script[window.position].time_ns < deadline_ns) return null;
        return deadline_ns;
    }

    pub fn takes_frames(window: *const HeadlessWindow, _: WindowIndex) bool {
        return !window.is_away;
    }

    pub fn prepare_commit(window: *HeadlessWindow, which: WindowIndex, _: Size) !void {
        window.frames_pending[which.index()] = true;
        window.commit_counts[which.index()] += 1;
        window.commit_count += 1;
    }

    pub fn commit(_: *HeadlessWindow, _: WindowIndex) void {}

    pub fn tell_writing(window: *HeadlessWindow, writing: ?Writing) void {
        window.writing = writing;
    }

    /// Opens or moves one popup for each box, and closes the rest, as `WaylandWindow.show_popups`.
    pub fn show_popups(window: *HeadlessWindow, which: WindowIndex, boxes: []const PopupBox) !void {
        assert(boxes.len <= popups_max);
        if (!window.has_popups) return;
        const popups = &window.popups[which.index()];
        for (boxes, 0..) |box, index| {
            popups.boxes[index] = box;
            if (index < popups.count) continue;
            popups.placed[index] = false;
            popups.drawn[index] = false;
            window.popups_opened += 1;
        }
        popups.count = @intCast(boxes.len);
    }

    pub fn place_native_views(
        window: *HeadlessWindow,
        which: WindowIndex,
        shown: *const stdx.NativeViewsShown,
    ) void {
        if (which == .main) window.native_views = shown.*;
    }

    pub fn popup_state(window: *HeadlessWindow, which: WindowIndex, index: u32) PopupState {
        const popups = &window.popups[which.index()];
        if (index >= popups.count) return .none;
        if (!popups.placed[index]) return .waiting;
        return .{ .ready = &popups.boxes[index] };
    }

    pub fn prepare_popup(
        window: *HeadlessWindow,
        which: WindowIndex,
        index: u32,
        _: PopupShown,
    ) void {
        assert(window.popups[which.index()].placed[index]);
    }

    pub fn popup_drawn(window: *HeadlessWindow, which: WindowIndex, index: u32) void {
        window.popups[which.index()].drawn[index] = true;
    }

    pub fn tell_pointer(window: *HeadlessWindow, shape: stdx.PointerShape) void {
        if (window.pointer_shape == shape) return;
        window.pointer_shape = shape;
        window.pointer_changes += 1;
    }
};

test "headless: the script arrives in order and the run ends" {
    const size: Geometry = .{ .size = .{ .width = 4, .height = 4 }, .scale_120 = 120 };
    const script = [_]Moment{.{ .time_ns = 7, .event = .{ .geometry = size } }};
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    var window: HeadlessWindow = undefined;
    try window.init(&queue, .{ .geometry = size, .script = &script });
    defer window.deinit();
    try std.testing.expectEqual(0, queue.pop().?.time_ns);
    try window.prepare_commit(.main, size.size);
    try window.wait(.{});
    try std.testing.expectEqual(.frame_taken, std.meta.activeTag(queue.pop().?.event));
    try std.testing.expectEqual(7, queue.pop().?.time_ns);
    try window.wait(.{});
    try std.testing.expectEqual(.quit_requested, std.meta.activeTag(queue.pop().?.event));
}

test "headless: input arrives like the rest, several at once if the script says so" {
    const size: Geometry = .{ .size = .{ .width = 4, .height = 4 }, .scale_120 = 120 };
    const press: Event = .{ .input = .{ .key_pressed = .{ .key = @fromBackingInt(30) } } };
    const script = [_]Moment{
        .{ .time_ns = 3, .event = .{ .input = .focus_gained }, .and_next = true },
        .{ .time_ns = 4, .event = press },
        .{ .time_ns = 5 },
    };
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    var window: HeadlessWindow = undefined;
    try window.init(&queue, .{ .geometry = size, .script = &script });
    defer window.deinit();
    _ = queue.pop();
    try window.wait(.{});
    try std.testing.expect(queue.pop().?.event.input == .focus_gained);
    try std.testing.expectEqual(4, queue.pop().?.time_ns);
    try std.testing.expectEqual(null, queue.pop());
}

test "headless: the time of a timer comes before the next moment" {
    const size: Geometry = .{ .size = .{ .width = 4, .height = 4 }, .scale_120 = 120 };
    const script = [_]Moment{.{ .time_ns = 10, .event = .{ .geometry = size } }};
    var queue: EventQueue = try .init(std.testing.allocator, 16);
    defer queue.deinit(std.testing.allocator);
    var window: HeadlessWindow = undefined;
    try window.init(&queue, .{ .geometry = size, .script = &script });
    defer window.deinit();
    _ = queue.pop();
    for ([_]u64{ 4, 10 }) |deadline_ns| {
        try window.wait(.{ .deadline_ns = deadline_ns });
        const entry = queue.pop().?;
        try std.testing.expectEqual(.time_passed, std.meta.activeTag(entry.event));
        try std.testing.expectEqual(deadline_ns, entry.time_ns);
    }
    try window.wait(.{ .deadline_ns = 11 });
    try std.testing.expectEqual(.geometry, std.meta.activeTag(queue.pop().?.event));
}
