//! The mouse of a Wayland window, or whatever the compositor makes look like one. It only notes
//! what happened. The queue decides what makes sense.
//!
//! The keyboard is missing on purpose: without a layout a key means nothing to an app, and the
//! layouts arrive in phase 4.

const std = @import("std");
const wayland = @import("wayland");
const Event = @import("event.zig").Event;
const EventQueue = @import("event.zig").EventQueue;
const Input = @import("input.zig").Input;
const Point = @import("input.zig").Point;
const now_ns = @import("wayland.zig").now_ns;
const wl = wayland.client.wl;
const wp = wayland.client.wp;

pub const Pointer = struct {
    queue: *EventQueue,
    seat: *wl.Seat,
    /// Null in old compositors. Then the pointer keeps the shape that it had outside.
    shapes: ?*wp.CursorShapeManagerV1,
    pointer: ?*wl.Pointer = null,
    shape: ?*wp.CursorShapeDeviceV1 = null,
    /// What the wheel moved since the last `frame`. The two axes arrive one after the other.
    scrolled: Point = .{ .x = 0, .y = 0 },
    /// Set by a callback, which cannot return an error.
    out_of_memory: bool = false,

    /// In place, because Wayland keeps a pointer to it.
    pub fn listen(pointer: *Pointer) void {
        pointer.seat.setListener(*Pointer, on_seat, pointer);
    }

    /// Takes the seat with it, but not the manager of shapes.
    pub fn deinit(pointer: *Pointer) void {
        pointer.unplug();
        pointer.seat.release();
        pointer.* = undefined;
    }

    fn on_seat(seat: *wl.Seat, event: wl.Seat.Event, pointer: *Pointer) void {
        const capabilities = switch (event) {
            .capabilities => |value| value.capabilities,
            .name => return,
        };
        if (!capabilities.pointer) {
            pointer.unplug();
            return pointer.push(.pointer_left);
        }
        if (pointer.pointer != null) return;
        pointer.plug(seat) catch {
            pointer.unplug();
            pointer.out_of_memory = true;
        };
    }

    fn plug(pointer: *Pointer, seat: *wl.Seat) !void {
        pointer.pointer = try seat.getPointer();
        pointer.pointer.?.setListener(*Pointer, on_pointer, pointer);
        const shapes = pointer.shapes orelse return;
        pointer.shape = try shapes.getPointer(pointer.pointer.?);
    }

    fn unplug(pointer: *Pointer) void {
        if (pointer.shape) |shape| shape.destroy();
        if (pointer.pointer) |object| object.release();
        pointer.shape = null;
        pointer.pointer = null;
        pointer.scrolled = .{ .x = 0, .y = 0 };
    }

    fn on_pointer(_: *wl.Pointer, event: wl.Pointer.Event, pointer: *Pointer) void {
        switch (event) {
            .enter => |enter| {
                // Until an app chooses one, the shape over its window is whatever was there.
                if (pointer.shape) |shape| shape.setShape(enter.serial, .default);
                pointer.push(.{ .pointer_entered = point_of(enter.surface_x, enter.surface_y) });
            },
            .leave => pointer.push(.pointer_left),
            .motion => |motion| pointer.push(.{
                .pointer_moved = point_of(motion.surface_x, motion.surface_y),
            }),
            .button => |button| switch (button.state) {
                .pressed => pointer.push(.{ .button_pressed = @fromBackingInt(button.button) }),
                .released => pointer.push(.{ .button_released = @fromBackingInt(button.button) }),
                _ => {},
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

    fn push(pointer: *Pointer, input: Input) void {
        pointer.queue.push(now_ns(), .{ .input = input });
    }
};

/// Wayland speaks in units of the app already, so the scale does not matter here.
fn point_of(x: wl.Fixed, y: wl.Fixed) Point {
    return .{ .x = length_of(x), .y = length_of(y) };
}

fn length_of(value: wl.Fixed) f32 {
    return @floatCast(value.toDouble());
}
