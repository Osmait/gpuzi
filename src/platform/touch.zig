//! The fingers on a Wayland window. One of them is told to the app, the first one that came down
//! (ADR 0055). It only notes what happened. The queue decides what makes sense.

const std = @import("std");
const wayland = @import("wayland");
const EventQueue = @import("event.zig").EventQueue;
const Input = @import("input.zig").Input;
const Point = @import("input.zig").Point;
const Popups = @import("popups.zig").Popups;
const now_ns = @import("wayland.zig").now_ns;
const window_of = @import("pointer.zig").window_of;
const windows_max = @import("event.zig").windows_max;
const wl = wayland.client.wl;

pub const Touch = struct {
    queue: *EventQueue,
    /// The last thing that the user did, as `Pointer` keeps it.
    serial: *?u32,
    held: *?u32,
    touch: ?*wl.Touch = null,
    /// The finger that the app knows of, as the compositor numbers it.
    followed: ?i32 = null,
    /// Null until the window says so, as in `Pointer`.
    popups: ?*const Popups = null,
    windows: ?*const [windows_max]?*wl.Surface = null,
    /// Where the surface under the finger starts in the window. It is of that surface until the
    /// finger goes up, wherever it moves.
    offset: Point = .{ .x = 0, .y = 0 },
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

    fn on_touch(_: *wl.Touch, event: wl.Touch.Event, touch: *Touch) void {
        switch (event) {
            .down => |down| {
                touch.serial.* = down.serial;
                if (touch.followed != null) return;
                touch.followed = down.id;
                touch.held.* = down.serial;
                touch.offset = .{ .x = 0, .y = 0 };
                if (down.surface) |surface| if (touch.popups) |popups| {
                    if (popups.corner_of(surface)) |at| {
                        touch.offset = .{ .x = @floatFromInt(at[0]), .y = @floatFromInt(at[1]) };
                    }
                };
                const window = window_of(touch.windows, down.surface);
                const pressed: Input = .{ .finger_pressed = touch.point_of(down.x, down.y) };
                touch.queue.push_in(now_ns(), window, .{ .input = pressed });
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

    fn end(touch: *Touch, input: Input) void {
        if (touch.followed == null) return;
        touch.followed = null;
        touch.held.* = null;
        touch.push(input);
    }

    fn push(touch: *Touch, input: Input) void {
        const queue = touch.queue;
        queue.push_in(now_ns(), queue.state.finger_window, .{ .input = input });
    }

    fn point_of(touch: *const Touch, x: wl.Fixed, y: wl.Fixed) Point {
        return .{
            .x = touch.offset.x + @as(f32, @floatCast(x.toDouble())),
            .y = touch.offset.y + @as(f32, @floatCast(y.toDouble())),
        };
    }
};
