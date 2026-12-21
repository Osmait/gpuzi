//! The mouse of a Wayland window, or whatever the compositor makes look like one. It only notes
//! what happened. The queue decides what makes sense.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const Button = @import("input.zig").Button;
const EventQueue = @import("event.zig").EventQueue;
const Input = @import("input.zig").Input;
const Point = @import("input.zig").Point;
const Popups = @import("popups.zig").Popups;
const now_ns = @import("wayland.zig").now_ns;
const wl = wayland.client.wl;
const wp = wayland.client.wp;

pub const Pointer = struct {
    queue: *EventQueue,
    /// The last thing that the user did. Copying needs to prove that it was asked for.
    serial: *?u32,
    /// Null in old compositors. Then the pointer keeps the shape that it had outside.
    shapes: ?*wp.CursorShapeManagerV1,
    pointer: ?*wl.Pointer = null,
    shape: ?*wp.CursorShapeDeviceV1 = null,
    /// What the app wants over its window. It is asked for again each time that the pointer enters.
    chosen: stdx.PointerShape = .default,
    /// The serial of the last enter, while the pointer is over the window.
    entered: ?u32 = null,
    /// Whose surfaces are part of the window too. Null until the window says so.
    popups: ?*const Popups = null,
    /// Where the surface under the pointer starts in the window.
    offset: Point = .{ .x = 0, .y = 0 },
    /// What the wheel moved since the last `frame`. The two axes arrive one after the other.
    scrolled: Point = .{ .x = 0, .y = 0 },
    /// Set by a callback, which cannot return an error.
    out_of_memory: bool = false,

    /// In place, because Wayland keeps a pointer to it.
    pub fn plug(pointer: *Pointer, seat: *wl.Seat) !void {
        if (pointer.pointer != null) return;
        pointer.pointer = try seat.getPointer();
        pointer.pointer.?.setListener(*Pointer, on_pointer, pointer);
        const shapes = pointer.shapes orelse return;
        pointer.shape = try shapes.getPointer(pointer.pointer.?);
    }

    /// The manager of shapes is not its own, and stays.
    pub fn unplug(pointer: *Pointer) void {
        if (pointer.shape) |shape| shape.destroy();
        if (pointer.pointer) |object| object.release();
        pointer.shape = null;
        pointer.pointer = null;
        pointer.entered = null;
        pointer.scrolled = .{ .x = 0, .y = 0 };
    }

    fn on_pointer(_: *wl.Pointer, event: wl.Pointer.Event, pointer: *Pointer) void {
        switch (event) {
            .enter => |enter| {
                // Otherwise the shape over the window would be whatever was there.
                pointer.entered = enter.serial;
                const chosen = wayland_shape(pointer.chosen);
                if (pointer.shape) |shape| shape.setShape(enter.serial, chosen);
                pointer.offset = .{ .x = 0, .y = 0 };
                const popups = pointer.popups;
                if (enter.surface) |surface| if (popups) |some| if (some.corner_of(surface)) |at| {
                    pointer.offset = .{ .x = @floatFromInt(at[0]), .y = @floatFromInt(at[1]) };
                };
                const point = pointer.point_of(enter.surface_x, enter.surface_y);
                pointer.push(.{ .pointer_entered = point });
            },
            .leave => {
                pointer.entered = null;
                pointer.push(.pointer_left);
            },
            .motion => |motion| pointer.push(.{
                .pointer_moved = pointer.point_of(motion.surface_x, motion.surface_y),
            }),
            .button => |button| {
                pointer.serial.* = button.serial;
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
            .frame => {
                const scrolled = pointer.scrolled;
                pointer.scrolled = .{ .x = 0, .y = 0 };
                if (scrolled.x != 0 or scrolled.y != 0) pointer.push(.{ .scrolled = scrolled });
            },
            // Only useful to scroll by whole lines or with inertia, which arrive in phase 4.
            .axis_source, .axis_stop, .axis_discrete => {},
        }
    }

    /// Asks the compositor only when the shape changes, and only while the pointer is inside.
    pub fn choose(pointer: *Pointer, wanted: stdx.PointerShape) void {
        if (pointer.chosen == wanted) return;
        pointer.chosen = wanted;
        const serial = pointer.entered orelse return;
        if (pointer.shape) |shape| shape.setShape(serial, wayland_shape(wanted));
    }

    fn push(pointer: *Pointer, input: Input) void {
        pointer.queue.push(now_ns(), .{ .input = input });
    }

    /// In the coordinates of the window, also over a popup. Wayland speaks in units of the app
    /// already, so the scale does not matter here.
    fn point_of(pointer: *const Pointer, x: wl.Fixed, y: wl.Fixed) Point {
        return .{ .x = pointer.offset.x + length_of(x), .y = pointer.offset.y + length_of(y) };
    }
};

fn length_of(value: wl.Fixed) f32 {
    return @floatCast(value.toDouble());
}

fn wayland_shape(shape: stdx.PointerShape) wp.CursorShapeDeviceV1.Shape {
    return switch (shape) {
        inline else => |each| @field(wp.CursorShapeDeviceV1.Shape, @tagName(each)),
    };
}
