//! A person in front of a Wayland window: their mouse, their fingers and their keyboard, which come
//! and go.

const stdx = @import("stdx");
const wayland = @import("wayland");
const EventQueue = @import("event.zig").EventQueue;
const Input = @import("input.zig").Input;
const Keyboard = @import("keyboard.zig").Keyboard;
const Pointer = @import("pointer.zig").Pointer;
const Touch = @import("touch.zig").Touch;
const WindowIndex = stdx.WindowIndex;
const now_ns = @import("clock.zig").now_ns;
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const zwp = wayland.client.zwp;

pub const Seat = struct {
    seat: *wl.Seat,
    /// Of the last key or button. Null until the user does something.
    serial: ?u32 = null,
    /// Of the press that began it, while a button or a finger is held.
    held: ?u32 = null,
    pointer: Pointer,
    touch: Touch,
    keyboard: Keyboard,

    /// In place, because Wayland keeps a pointer to each part. Takes the seat, but not `shapes`
    /// nor `gestures`, which are null in old compositors.
    pub fn init(
        seat: *Seat,
        queue: *EventQueue,
        object: *wl.Seat,
        shapes: ?*wp.CursorShapeManagerV1,
        gestures: ?*zwp.PointerGesturesV1,
    ) void {
        seat.* = .{
            .seat = object,
            .pointer = .{
                .queue = queue,
                .shapes = shapes,
                .gestures = gestures,
                .serial = &seat.serial,
                .held = &seat.held,
            },
            .touch = .{ .queue = queue, .serial = &seat.serial, .held = &seat.held },
            .keyboard = .{ .queue = queue, .serial = &seat.serial },
        };
        object.setListener(*Seat, on_seat, seat);
    }

    pub fn deinit(seat: *Seat) void {
        seat.pointer.unplug();
        seat.touch.unplug();
        seat.keyboard.deinit();
        seat.seat.release();
        seat.* = undefined;
    }

    /// That window closes or hides, and then nobody may say that what is held in it goes up. The
    /// queue tells the app that it ended there.
    pub fn forget(seat: *Seat, window: WindowIndex) void {
        if (seat.pointer.over.window == window) seat.pointer.let_go();
        if (seat.touch.over.window == window) seat.touch.end(.finger_cancelled);
    }

    /// Callbacks cannot return an error, so whoever called them asks afterwards.
    pub fn is_out_of_memory(seat: *const Seat) bool {
        return seat.pointer.out_of_memory or seat.touch.out_of_memory or
            seat.keyboard.out_of_memory;
    }

    fn on_seat(object: *wl.Seat, event: wl.Seat.Event, seat: *Seat) void {
        const capabilities = switch (event) {
            .capabilities => |value| value.capabilities,
            .name => return,
        };
        if (capabilities.pointer) {
            seat.pointer.plug(object) catch {
                seat.pointer.unplug();
                seat.pointer.out_of_memory = true;
            };
        } else {
            seat.pointer.unplug();
            seat.push(.pointer_left);
        }
        if (capabilities.touch) {
            seat.touch.plug(object) catch {
                seat.touch.out_of_memory = true;
            };
        } else seat.touch.unplug();
        if (capabilities.keyboard) {
            seat.keyboard.plug(object) catch {
                seat.keyboard.unplug();
                seat.keyboard.out_of_memory = true;
            };
        } else {
            seat.keyboard.unplug();
            seat.push(.focus_lost);
        }
    }

    /// What leaves is of the window that the pointer or the focus is in.
    fn push(seat: *Seat, input: Input) void {
        const queue = seat.pointer.queue;
        const state = &queue.state;
        const window = if (input == .pointer_left) state.pointer_window else state.focus_window;
        queue.push_in(now_ns(), window, .{ .input = input });
    }
};
