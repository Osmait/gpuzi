//! What a finger means (ADR 0055). It scrolls what it moves over, and taps when it goes up where it
//! came down. Over something that can be dragged, it is as the left button from the start.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const AppKeyboard = @import("app_keyboard.zig").AppKeyboard;
const Gesture = @import("gesture.zig").Gesture;
const InputEvent = @import("loop.zig").InputEvent;
const Ui = @import("ui.zig").Ui;

pub const Finger = struct {
    /// Where it came down, and where it is.
    start: platform.Point = .{ .x = 0, .y = 0 },
    last: platform.Point = .{ .x = 0, .y = 0 },
    does: Does = .nothing,
    /// Of what was under it when it came down.
    held: core.Frame.HeldScroll = .{},

    const Does = enum {
        /// It is up, or it only closed something.
        nothing,
        /// Down, and nobody knows yet for what.
        taps,
        scrolls,
        drags,
    };

    /// A finger is never still. Nearer than this it has not moved.
    pub const slop = 8;

    pub fn hear(finger: *Finger, ui: *Ui, event: InputEvent) void {
        switch (event.input) {
            .finger_pressed => |point| finger.press(ui, event, point),
            .finger_moved => |point| finger.move(ui, point, event.time_ns),
            .finger_released => {
                switch (finger.does) {
                    .nothing, .scrolls => {},
                    .taps => {
                        const state = as_pointer(event.state, finger.start);
                        ui.gesture.press(ui, with_state(event, &state));
                        ui.gesture.let_go(ui, &state);
                    },
                    .drags => ui.gesture.let_go(ui, &as_pointer(event.state, finger.last)),
                }
                finger.does = .nothing;
            },
            .finger_cancelled => {
                if (finger.does == .drags) ui.gesture.hold_nothing(ui);
                finger.does = .nothing;
            },
            else => unreachable,
        }
    }

    /// Whether it has what there is to hold, and the mouse has to wait. Not once the desktop moves
    /// the window with it, because then nobody may say that it went up.
    pub fn is_holding(finger: *const Finger, gesture: *const Gesture) bool {
        return finger.does == .drags and gesture.is_holding();
    }

    fn press(finger: *Finger, ui: *Ui, event: InputEvent, point: platform.Point) void {
        finger.* = .{ .start = point, .last = point };
        // A letter that waits is written before the tap takes the focus somewhere else.
        AppKeyboard.forget_chord(ui);
        // The mouse holds something, and there is only one thing to hold.
        if (event.state.holds_button(.left)) return;
        const state = as_pointer(event.state, point);
        if (ui.close_floats(&state)) return;
        finger.does = if (Gesture.can_hold(ui, point)) .drags else .taps;
        if (finger.does == .drags) ui.gesture.press(ui, with_state(event, &state));
        if (finger.does == .taps) finger.held = ui.here().hold_scroll(point.x, point.y);
    }

    fn move(finger: *Finger, ui: *Ui, point: platform.Point, time_ns: u64) void {
        if (finger.does == .drags) ui.gesture.move(ui, point, time_ns);
        const is_away = @abs(point.x - finger.start.x) > slop or
            @abs(point.y - finger.start.y) > slop;
        if (finger.does == .taps and is_away) finger.does = .scrolls;
        if (finger.does == .taps) return;
        if (finger.does == .scrolls) {
            // What is under the finger stays under it, so it goes the other way than a wheel.
            ui.here().scroll_held(&finger.held, .{
                .x = finger.last.x - point.x,
                .y = finger.last.y - point.y,
            });
        }
        finger.last = point;
    }

    /// As if the mouse were there.
    fn as_pointer(state: *const platform.InputState, point: platform.Point) platform.InputState {
        var result = state.*;
        result.pointer = point;
        return result;
    }

    fn with_state(event: InputEvent, state: *const platform.InputState) InputEvent {
        var result = event;
        result.state = state;
        return result;
    }
};
