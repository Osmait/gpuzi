//! The fingers on a Wayland window. One of them is told to the app, the first one that came down
//! (ADR 0055). It only notes what happened. The queue decides what makes sense.

const std = @import("std");
const wayland = @import("wayland");
const EventQueue = @import("event.zig").EventQueue;
const Input = @import("input.zig").Input;
const Point = @import("input.zig").Point;
const Over = @import("popups.zig").Over;
const Shows = @import("popups.zig").Shows;
const now_ns = @import("clock.zig").now_ns;
const wl = wayland.client.wl;

pub const Touch = struct {
    queue: *EventQueue,
    /// The last thing that the user did, as `Pointer` keeps it.
    serial: *?u32,
    held: *?u32,
    touch: ?*wl.Touch = null,
    /// The finger that the app knows of, as the compositor numbers it.
    followed: ?i32 = null,
    /// The serial that it came down with.
    began: u32 = 0,
    /// Null until the window says so, as in `Pointer`.
    shows: ?*const Shows = null,
    /// The surface under the finger. It is of that surface until it goes up, wherever it moves.
    over: Over = .{},
    /// Set by a callback, which cannot return an error.
    out_of_memory: bool = false,

    /// In place, because Wayland keeps a pointer to it.
    pub fn plug(touch: *Touch, seat: *wl.Seat) !void {
        if (touch.touch != null) return;
        touch.touch = try seat.getTouch();
        touch.touch.?.setListener(*Touch, on_touch, touch);
    }

    pub fn unplug(touch: *Touch) void {
        if (touch.touch) |object| object.release();
        touch.touch = null;
        touch.end(.finger_cancelled);
    }

    /// The desktop was asked for something with this press: to move the window, or to take what is
    /// dragged. If it was the one of the finger, the desktop has it now, and does not have to say
    /// when it goes up.
    pub fn give(touch: *Touch, serial: u32) void {
        if (touch.began == serial) touch.end(.finger_cancelled);
    }

    fn on_touch(_: *wl.Touch, event: wl.Touch.Event, touch: *Touch) void {
        switch (event) {
            .down => |down| {
                touch.serial.* = down.serial;
                // The app closed it while this was on its way.
                if (down.surface == null and touch.shows != null) return;
                // A number is only free again once its finger is gone.
                if (touch.followed == down.id) touch.end(.finger_cancelled);
                if (touch.followed != null) return;
                touch.followed = down.id;
                touch.began = down.serial;
                touch.held.* = down.serial;
                touch.over = .of(touch.shows, down.surface);
                const pressed: Input = .{ .finger_pressed = touch.point_of(down.x, down.y) };
                touch.queue.push_in(now_ns(), touch.over.window, .{ .input = pressed });
            },
            .motion => |motion| if (touch.followed == motion.id) {
                touch.push(.{ .finger_moved = touch.point_of(motion.x, motion.y) });
            },
            .up => |up| {
                touch.serial.* = up.serial;
                if (touch.followed == up.id) touch.end(.finger_released);
            },
            // The compositor took all the fingers for a gesture of its own.
            .cancel => touch.end(.finger_cancelled),
            // Each finger is news by itself.
            .frame => {},
        }
    }

    pub fn end(touch: *Touch, input: Input) void {
        if (touch.followed == null) return;
        touch.followed = null;
        // A button that went down later may be what is held.
        if (touch.held.* == touch.began) touch.held.* = null;
        touch.push(input);
    }

    fn push(touch: *Touch, input: Input) void {
        const queue = touch.queue;
        queue.push_in(now_ns(), queue.state.finger_window, .{ .input = input });
    }

    fn point_of(touch: *Touch, x: wl.Fixed, y: wl.Fixed) Point {
        touch.over.follow(touch.shows);
        return .{
            .x = touch.over.start.x + @as(f32, @floatCast(x.toDouble())),
            .y = touch.over.start.y + @as(f32, @floatCast(y.toDouble())),
        };
    }
};

test "touch: the first finger is told, but not one on a window that closed meanwhile" {
    var queue: EventQueue = try .init(std.testing.allocator, 32);
    defer queue.deinit(std.testing.allocator);
    // Nobody looks inside of them.
    const nobody: *wl.Touch = @ptrFromInt(0x1000);
    const surface: *wl.Surface = @ptrFromInt(0x2000);
    var shows: Shows = .{};
    shows.windows[0] = surface;
    const Case = struct { shows: ?*const Shows, surface: ?*wl.Surface, is_told: bool };
    for ([_]Case{
        .{ .shows = &shows, .surface = surface, .is_told = true },
        // Before the app says what it shows.
        .{ .shows = null, .surface = surface, .is_told = true },
        .{ .shows = &shows, .surface = null, .is_told = false },
    }) |case| {
        var serial: ?u32 = null;
        var held: ?u32 = null;
        var touch: Touch = .{
            .queue = &queue,
            .serial = &serial,
            .held = &held,
            .shows = case.shows,
        };
        Touch.on_touch(nobody, .{ .down = .{
            .serial = 7,
            .time = 0,
            .surface = case.surface,
            .id = 3,
            .x = .fromInt(4),
            .y = .fromInt(5),
        } }, &touch);
        try std.testing.expectEqual(7, serial);
        try std.testing.expectEqual(case.is_told, touch.followed != null);
        if (!case.is_told) continue;
        const pressed = queue.pop().?.event.input.finger_pressed;
        try std.testing.expectEqual(Point{ .x = 4, .y = 5 }, pressed);
        Touch.on_touch(nobody, .{ .up = .{ .serial = 8, .time = 0, .id = 3 } }, &touch);
        try std.testing.expectEqual(.finger_released, queue.pop().?.event.input);
    }
    try std.testing.expectEqual(null, queue.pop());
}
