//! The mouse of a Wayland window, or whatever the compositor makes look like one. It only notes
//! what happened. The queue decides what makes sense.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const Button = @import("input.zig").Button;
const EventQueue = @import("event.zig").EventQueue;
const Input = @import("input.zig").Input;
const Point = @import("input.zig").Point;
const Over = @import("popups.zig").Over;
const Popups = @import("popups.zig").Popups;
const now_ns = @import("clock.zig").now_ns;
const Shows = @import("popups.zig").Shows;
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const zwp = wayland.client.zwp;

/// A compositor says that a step of a wheel is as long as a line, of 10 or 15 units. Everybody
/// expects three lines of it, as the other systems move them. What the user chose for the speed is
/// already in the length, so it is kept.
const wheel_times = 3;

pub const Pointer = struct {
    queue: *EventQueue,
    /// The last thing that the user did. Copying needs to prove that it was asked for.
    serial: *?u32,
    /// Of the press that began it, while any button is held. What is dragged out of the app needs
    /// it, and so does a window that is moved.
    held: *?u32,
    /// One bit for each button that is down.
    down: u32 = 0,
    /// Null in old compositors. Then the pointer keeps the shape that it had outside.
    shapes: ?*wp.CursorShapeManagerV1,
    /// Null in a compositor that tells nothing of the fingers over a touchpad.
    gestures: ?*zwp.PointerGesturesV1 = null,
    pinch: ?*zwp.PointerGesturePinchV1 = null,
    /// How far apart the fingers were, since they came down. The compositor always counts from
    /// there.
    pinch_scale: f64 = 1,
    pointer: ?*wl.Pointer = null,
    shape: ?*wp.CursorShapeDeviceV1 = null,
    /// What the app wants over its window. It is asked for again each time that the pointer enters.
    chosen: stdx.PointerShape = .default,
    /// The serial of the last enter, while the pointer is over the window.
    entered: ?u32 = null,
    /// To tell which surface it enters. Null until the window says so.
    shows: ?*const Shows = null,
    /// The surface under it.
    over: Over = .{},
    /// What the wheel moved since the last `frame`. The two axes arrive one after the other.
    scrolled: Point = .{ .x = 0, .y = 0 },
    /// Whether that was a wheel with steps, and not fingers over a surface.
    is_wheel: bool = false,
    is_finger: bool = false,
    /// The ways that the fingers slide now. They went up when there is none.
    slides: struct { x: bool = false, y: bool = false } = .{},
    has_slid: bool = false,
    /// Set by a callback, which cannot return an error.
    out_of_memory: bool = false,

    /// In place, because Wayland keeps a pointer to it.
    pub fn plug(pointer: *Pointer, seat: *wl.Seat) !void {
        if (pointer.pointer != null) return;
        pointer.pointer = try seat.getPointer();
        pointer.pointer.?.setListener(*Pointer, on_pointer, pointer);
        if (pointer.gestures) |gestures| {
            pointer.pinch = try gestures.getPinchGesture(pointer.pointer.?);
            pointer.pinch.?.setListener(*Pointer, on_pinch, pointer);
        }
        const shapes = pointer.shapes orelse return;
        pointer.shape = try shapes.getPointer(pointer.pointer.?);
    }

    /// The manager of shapes is not its own, and stays.
    pub fn unplug(pointer: *Pointer) void {
        if (pointer.shape) |shape| shape.destroy();
        if (pointer.pinch) |pinch| pinch.destroy();
        if (pointer.pointer) |object| object.release();
        pointer.shape = null;
        pointer.pinch = null;
        pointer.pointer = null;
        pointer.entered = null;
        pointer.let_go();
        _ = pointer.take_scrolled();
    }

    fn on_pointer(_: *wl.Pointer, event: wl.Pointer.Event, pointer: *Pointer) void {
        switch (event) {
            .enter => |enter| {
                // The app closed it while this was on its way.
                if (enter.surface == null and pointer.shows != null) return;
                // Otherwise the shape over the window would be whatever was there.
                pointer.entered = enter.serial;
                const chosen = wayland_shape(pointer.chosen);
                if (chosen) |some| {
                    if (pointer.shape) |shape| shape.setShape(enter.serial, some);
                } else pointer.hide(enter.serial);
                pointer.over = .of(pointer.shows, enter.surface);
                const point = pointer.point_of(enter.surface_x, enter.surface_y);
                const entered: Input = .{ .pointer_entered = point };
                pointer.queue.push_in(now_ns(), pointer.over.window, .{ .input = entered });
            },
            .leave => {
                pointer.entered = null;
                pointer.slides = .{};
                pointer.has_slid = false;
                pointer.let_go();
                pointer.push(.pointer_left);
            },
            .motion => |motion| pointer.push(.{
                .pointer_moved = pointer.point_of(motion.surface_x, motion.surface_y),
            }),
            .button => |button| {
                pointer.serial.* = button.serial;
                pointer.hold(button.button, button.state == .pressed, button.serial);
                const which: Button = @fromBackingInt(button.button);
                switch (button.state) {
                    .pressed => pointer.push(.{ .button_pressed = which }),
                    .released => pointer.push(.{ .button_released = which }),
                    _ => {},
                }
            },
            .axis => |axis| switch (axis.axis) {
                .vertical_scroll => pointer.scrolled.y += length_of(axis.value),
                .horizontal_scroll => pointer.scrolled.x += length_of(axis.value),
                _ => {},
            },
            .frame => pointer.end_frame(),
            .axis_source => |source| {
                pointer.is_wheel = source.axis_source == .wheel;
                pointer.is_finger = source.axis_source == .finger;
            },
            .axis_stop => |stop| switch (stop.axis) {
                .vertical_scroll => pointer.slides.y = false,
                .horizontal_scroll => pointer.slides.x = false,
                _ => {},
            },
            // Only useful to move by whole steps.
            .axis_discrete => {},
        }
    }

    fn on_pinch(
        _: *zwp.PointerGesturePinchV1,
        event: zwp.PointerGesturePinchV1.Event,
        pointer: *Pointer,
    ) void {
        switch (event) {
            .begin => {
                pointer.pinch_scale = 1;
                pointer.push(.{ .pinched = .{ .what = .begin } });
            },
            .update => |update| {
                const scale = update.scale.toDouble();
                // Nothing can be told from fingers that are at no distance.
                if (!(scale > 0)) return;
                const step: f32 = @floatCast(scale / pointer.pinch_scale);
                pointer.pinch_scale = scale;
                if (step != 1) pointer.push(.{ .pinched = .{ .what = .change, .scale = step } });
            },
            .end => |end| pointer.push(.{ .pinched = .{
                .what = if (end.cancelled != 0) .cancel else .end,
            } }),
        }
    }

    /// What came since the last `frame` is one thing. Where the fingers came down is not said, only
    /// what they move and when each way ends.
    fn end_frame(pointer: *Pointer) void {
        const is_finger = pointer.is_finger;
        const scrolled = pointer.take_scrolled();
        const has_moved = scrolled.x != 0 or scrolled.y != 0;
        if (is_finger and scrolled.x != 0) pointer.slides.x = true;
        if (is_finger and scrolled.y != 0) pointer.slides.y = true;
        // Another wheel turns, or both ways ended.
        const is_sliding = (pointer.slides.x or pointer.slides.y) and (is_finger or !has_moved);
        if (is_sliding and !pointer.has_slid) pointer.push(.{ .slid = .begin });
        if (!is_sliding and pointer.has_slid) {
            pointer.slides = .{};
            pointer.push(.{ .slid = .rest });
        }
        pointer.has_slid = is_sliding;
        if (has_moved) pointer.push(.{ .scrolled = scrolled });
    }

    /// What the last `frame` moved, in units of the app. The source may come after the axes.
    fn take_scrolled(pointer: *Pointer) Point {
        const times: f32 = if (pointer.is_wheel) wheel_times else 1;
        const scrolled = pointer.scrolled;
        pointer.scrolled = .{ .x = 0, .y = 0 };
        pointer.is_wheel = false;
        pointer.is_finger = false;
        return .{ .x = scrolled.x * times, .y = scrolled.y * times };
    }

    /// A second button changes nothing: the compositor knows all of it by the first press.
    fn hold(pointer: *Pointer, button: u32, is_down: bool, serial: u32) void {
        // Linux numbers those of a mouse one after another, so each one has its own bit.
        const bit = @as(u32, 1) << @truncate(button);
        if (is_down) {
            if (pointer.down == 0) pointer.held.* = serial;
            pointer.down |= bit;
        } else {
            pointer.down &= ~bit;
            if (pointer.down == 0) pointer.held.* = null;
        }
    }

    /// Whatever is still down goes up somewhere else.
    pub fn let_go(pointer: *Pointer) void {
        if (pointer.down != 0) pointer.held.* = null;
        pointer.down = 0;
    }

    /// Asks the compositor only when the shape changes, and only while the pointer is inside.
    pub fn choose(pointer: *Pointer, wanted: stdx.PointerShape) void {
        if (pointer.chosen == wanted) return;
        pointer.chosen = wanted;
        const serial = pointer.entered orelse return;
        const known = wayland_shape(wanted) orelse return pointer.hide(serial);
        if (pointer.shape) |shape| shape.setShape(serial, known);
    }

    fn hide(pointer: *Pointer, serial: u32) void {
        const object = pointer.pointer orelse return;
        object.setCursor(serial, null, 0, 0);
    }

    /// Of the window that the pointer is in.
    fn push(pointer: *Pointer, input: Input) void {
        const queue = pointer.queue;
        queue.push_in(now_ns(), queue.state.pointer_window, .{ .input = input });
    }

    /// In the coordinates of the window, also over a popup. Wayland speaks in units of the app
    /// already, so the scale does not matter here.
    fn point_of(pointer: *Pointer, x: wl.Fixed, y: wl.Fixed) Point {
        pointer.over.follow(pointer.shows);
        const start = pointer.over.start;
        return .{ .x = start.x + length_of(x), .y = start.y + length_of(y) };
    }
};

fn length_of(value: wl.Fixed) f32 {
    return @floatCast(value.toDouble());
}

/// Null for none, which is said in another way.
fn wayland_shape(shape: stdx.PointerShape) ?wp.CursorShapeDeviceV1.Shape {
    return switch (shape) {
        .none => null,
        inline else => |each| @field(wp.CursorShapeDeviceV1.Shape, @tagName(each)),
    };
}

test "pointer: a step of a wheel moves three lines, and fingers what they move" {
    const Case = struct { source: ?wl.Pointer.AxisSource, expected: Point };
    for ([_]Case{
        .{ .source = .wheel, .expected = .{ .x = 0, .y = 45 } },
        .{ .source = .finger, .expected = .{ .x = 0, .y = 15 } },
        .{ .source = .continuous, .expected = .{ .x = 0, .y = 15 } },
        // Nobody has to say it.
        .{ .source = null, .expected = .{ .x = 0, .y = 15 } },
    }) |case| for ([_]bool{ true, false }) |is_source_first| {
        var held: ?u32 = null;
        var serial: ?u32 = null;
        var queue: EventQueue = undefined;
        var pointer: Pointer = .{
            .queue = &queue,
            .serial = &serial,
            .held = &held,
            .shapes = null,
        };
        const nobody: *wl.Pointer = @ptrFromInt(0x1000);
        for ([_]bool{ is_source_first, !is_source_first }) |is_source| {
            if (is_source) {
                const source = case.source orelse continue;
                Pointer.on_pointer(nobody, .{
                    .axis_source = .{ .axis_source = source },
                }, &pointer);
            } else Pointer.on_pointer(nobody, .{ .axis = .{
                .time = 0,
                .axis = .vertical_scroll,
                .value = .fromInt(15),
            } }, &pointer);
        }
        try std.testing.expectEqual(case.expected, pointer.take_scrolled());
        // The next ones say their own source.
        try std.testing.expect(!pointer.is_wheel);
        try std.testing.expectEqual(Point{ .x = 0, .y = 0 }, pointer.take_scrolled());
    };
}

test "pointer: fingers that slide begin and end, and a wheel does neither" {
    var held: ?u32 = null;
    var serial: ?u32 = null;
    var queue: EventQueue = try .init(std.testing.allocator, 32);
    defer queue.deinit(std.testing.allocator);
    var pointer: Pointer = .{ .queue = &queue, .serial = &serial, .held = &held, .shapes = null };
    pointer.push(.{ .pointer_entered = .{ .x = 1, .y = 1 } });
    _ = queue.pop().?;
    const nobody: *wl.Pointer = @ptrFromInt(0x1000);
    const Step = struct {
        source: wl.Pointer.AxisSource,
        x: i24 = 0,
        y: i24 = 0,
        stops: []const u8 = "",
    };
    for ([_]Step{
        .{ .source = .wheel, .y = 1 },
        .{ .source = .finger, .x = 2, .y = 1 },
        .{ .source = .finger, .x = 3, .stops = "y" },
        .{ .source = .finger, .x = 4 },
        .{ .source = .finger, .stops = "x" },
        // A wheel that turns while the fingers are down is not of them.
        .{ .source = .finger, .y = 5 },
        .{ .source = .wheel, .y = 1 },
        .{ .source = .finger, .stops = "y" },
    }) |step| {
        Pointer.on_pointer(nobody, .{
            .axis_source = .{ .axis_source = step.source },
        }, &pointer);
        for ([_]i24{ step.x, step.y }, [_]wl.Pointer.Axis{
            .horizontal_scroll, .vertical_scroll,
        }) |far, axis| if (far != 0) Pointer.on_pointer(nobody, .{
            .axis = .{ .time = 0, .axis = axis, .value = .fromInt(far) },
        }, &pointer);
        for (step.stops) |way| Pointer.on_pointer(nobody, .{ .axis_stop = .{
            .time = 0,
            .axis = if (way == 'x') .horizontal_scroll else .vertical_scroll,
        } }, &pointer);
        Pointer.on_pointer(nobody, .frame, &pointer);
    }
    for ([_]@import("input.zig").Input{
        .{ .scrolled = .{ .x = 0, .y = 3 } },
        .{ .slid = .begin },
        .{ .scrolled = .{ .x = 2, .y = 1 } },
        .{ .scrolled = .{ .x = 3, .y = 0 } },
        .{ .scrolled = .{ .x = 4, .y = 0 } },
        .{ .slid = .rest },
        .{ .slid = .begin },
        .{ .scrolled = .{ .x = 0, .y = 5 } },
        .{ .slid = .rest },
        .{ .scrolled = .{ .x = 0, .y = 3 } },
    }) |expected| try std.testing.expectEqual(expected, queue.pop().?.event.input);
    try std.testing.expectEqual(null, queue.pop());
}

test "pointer: a pinch says each step, and the compositor counts from the start" {
    var held: ?u32 = null;
    var serial: ?u32 = null;
    var queue: EventQueue = try .init(std.testing.allocator, 32);
    defer queue.deinit(std.testing.allocator);
    var pointer: Pointer = .{ .queue = &queue, .serial = &serial, .held = &held, .shapes = null };
    pointer.push(.{ .pointer_entered = .{ .x = 1, .y = 1 } });
    const nobody: *zwp.PointerGesturePinchV1 = @ptrFromInt(0x1000);
    Pointer.on_pinch(nobody, .{ .begin = .{
        .serial = 1,
        .time = 0,
        .surface = null,
        .fingers = 2,
    } }, &pointer);
    // Twice as far, the same, nonsense, and back to where they began.
    for ([_]f64{ 2, 2, 0, 1 }) |scale| Pointer.on_pinch(nobody, .{ .update = .{
        .time = 0,
        .dx = .fromInt(0),
        .dy = .fromInt(0),
        .scale = .fromDouble(scale),
        .rotation = .fromInt(0),
    } }, &pointer);
    const end = zwp.PointerGesturePinchV1.Event{ .end = .{
        .serial = 2,
        .time = 0,
        .cancelled = 1,
    } };
    Pointer.on_pinch(nobody, end, &pointer);
    _ = queue.pop().?;
    const Pinch = @import("input.zig").Pinch;
    for ([_]Pinch{
        .{ .what = .begin },
        .{ .what = .change, .scale = 2 },
        .{ .what = .change, .scale = 0.5 },
        .{ .what = .cancel },
    }) |expected| try std.testing.expectEqual(expected, queue.pop().?.event.input.pinched);
    try std.testing.expectEqual(null, queue.pop());
}

test "pointer: over a popup it counts from where the popup starts in the window" {
    // Nobody looks inside of them.
    const surfaces: [3]*wl.Surface = .{
        @ptrFromInt(0x1000), @ptrFromInt(0x2000), @ptrFromInt(0x3000),
    };
    var popups: Popups = .{};
    popups.slots[0].surface = surfaces[0];
    popups.slots[0].role = .{
        .xdg_surface = @ptrFromInt(0x3000),
        .popup = @ptrFromInt(0x4000),
    };
    popups.slots[0].box = .{ .x = 10.5, .y = -3, .width = 20, .height = 9 };
    // Closed, and its surface stays for the next one.
    popups.slots[1].surface = surfaces[1];
    popups.slots[1].box = popups.slots[0].box;
    const start: Point = .{ .x = 0, .y = 0 };
    popups.slots[0].opening = 7;
    // Of a window that is not the first one.
    var shows: Shows = .{};
    shows.popups[3] = &popups;
    shows.windows[3] = surfaces[2];
    var over: Over = .of(&shows, surfaces[0]);
    try std.testing.expectEqual(stdx.WindowIndex.of(3), over.window);
    try std.testing.expectEqual(Point{ .x = 10, .y = -3 }, over.start);
    // It moves with the pointer over it.
    popups.slots[0].box.y = 40;
    over.follow(&shows);
    try std.testing.expectEqual(Point{ .x = 10, .y = 40 }, over.start);
    // Another one opens in its surface, and what is still on the way is of the first one.
    popups.slots[0].box.y = 90;
    popups.slots[0].opening += 1;
    over.follow(&shows);
    try std.testing.expectEqual(Point{ .x = 10, .y = 40 }, over.start);
    try std.testing.expectEqual(start, Over.of(&shows, surfaces[1]).start);
    const over_window: Over = .{ .window = .of(3) };
    try std.testing.expectEqual(over_window, Over.of(&shows, surfaces[2]));
    try std.testing.expectEqual(Over{}, Over.of(&shows, null));
    // The window closes under the pointer.
    shows = .{};
    over.follow(&shows);
    try std.testing.expectEqual(Point{ .x = 10, .y = 40 }, over.start);
    try std.testing.expectEqual(start, Over.of(null, surfaces[0]).start);
}
