//! What the left button does while it is down: a click, or something that follows the mouse until
//! it goes up. A finger over something that can be dragged is the same (`finger.zig`).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const InputEvent = @import("loop.zig").InputEvent;
const Ui = @import("ui.zig").Ui;

/// How far something is pulled before it is no click, and before a window moves with its title bar.
const pull_min = 4;

pub const Gesture = struct {
    /// What the button went down on. Letting it go somewhere else is not a click.
    pressed: ?core.Handler = null,
    /// The text where the button went down, while it is held.
    pointing: ?core.ElementId = null,
    /// What hears the pointer while the button is held, such as a slider.
    dragging: ?core.ElementId = null,
    dragged_from: platform.Point = .{ .x = 0, .y = 0 },
    /// Where it was told last that the pointer is.
    dragged_to: platform.Point = .{ .x = 0, .y = 0 },
    /// The bar of something that scrolls, while the button holds it.
    thumb: ?core.GrabbedThumb = null,
    /// Where the button went down on a title bar, until the pointer moves enough to pull it.
    grip: ?platform.Point = null,
    /// Where it went down over something that can be dragged out, and who hears it.
    pulling: ?struct { from: platform.Point, handler: core.Handler } = null,
    last_press: LastPress = .{},

    /// To tell two presses that are one gesture.
    const LastPress = struct {
        time_ns: u64 = 0,
        x: f32 = 0,
        y: f32 = 0,
        count: u32 = 0,
    };

    pub fn press(gesture: *Gesture, ui: *Ui, event: InputEvent) void {
        gesture.pressed = null;
        const point = event.state.pointer orelse return;
        // Over whatever is painted there, or the window could not be pulled from that side.
        if (ui.window_here().edge_at(point.x, point.y)) |edge| {
            return ui.control(ui.at, .{ .pull = edge });
        }
        gesture.pressed = ui.handler_at(event.state);
        // It is of the window, so the focus stays where it was.
        gesture.thumb = ui.here().thumb_at(point.x, point.y);
        if (gesture.thumb != null) return;
        ui.here().press_focus(point.x, point.y);
        gesture.press_text(ui, point, event);
        // Text that is pointed at is not dragged as well.
        gesture.dragging = null;
        if (gesture.pointing == null) gesture.dragging = ui.here().dragged_at(point.x, point.y);
        gesture.dragged_from = point;
        gesture.drag(ui, point, .press);
        gesture.pulling = null;
        if (gesture.pointing == null and gesture.dragging == null) {
            const handler = ui.here().drag_out_at(point.x, point.y);
            if (handler) |some| gesture.pulling = .{ .from = point, .handler = some };
        }
        const is_held = gesture.pointing != null or gesture.dragging != null or
            gesture.pulling != null;
        const is_taken = is_held or gesture.pressed != null;
        gesture.grip = null;
        if (is_taken or !ui.here().moves_window(point.x, point.y)) return;
        if (gesture.last_press.count == 2) {
            ui.control(ui.at, .{ .maximize = !ui.window_here().now.state.is_maximized });
        } else {
            // Not yet: a window that starts to move takes the second press of a double one.
            gesture.grip = point;
        }
    }

    /// Two presses in the same place are a double one, and a third one a triple one.
    fn press_text(gesture: *Gesture, ui: *Ui, point: platform.Point, event: InputEvent) void {
        const between_ns = 400 * std.time.ns_per_ms;
        const last = &gesture.last_press;
        const is_same = event.time_ns - last.time_ns <= between_ns and
            @abs(point.x - last.x) <= 4 and @abs(point.y - last.y) <= 4;
        const count = if (is_same) last.count % 3 + 1 else 1;
        last.* = .{ .time_ns = event.time_ns, .x = point.x, .y = point.y, .count = count };
        gesture.pointing = ui.here().pointed_at(point.x, point.y);
        const id = gesture.pointing orelse return;
        const near: core.Near = if (count == 1) .caret else .letter;
        const found = ui.here().point(id, point.x, point.y, near) orelse {
            return ui.here().end_composition();
        };
        // The caret goes somewhere else.
        const pointed: core.Pointed = .{
            .offset = without_composition(ui, id, found.offset),
            .what = switch (count) {
                1 => .press,
                2 => .double_press,
                else => .triple_press,
            },
            .extends = event.state.holds_shift(),
        };
        _ = ui.store.dispatch(pointed.told_to(found.handler));
    }

    /// Ends what an input method composes. A place in the text with it becomes the same place in
    /// the text without it, where what was selected is back.
    fn without_composition(ui: *Ui, id: core.ElementId, offset: u32) u32 {
        const frame = ui.here();
        const before = frame.laid_text(id);
        frame.end_composition();
        const with = before orelse return offset;
        if (with.start == with.end) return offset;
        if (!ui.lay_out(ui.at)) return @min(offset, with.start);
        const after = frame.laid_text(id) orelse return offset;
        const composed = with.end - with.start;
        const returned = (after.size + composed) -| with.size;
        if (offset >= with.end) return offset - composed + returned;
        return @min(offset, with.start);
    }

    /// The left button, or a finger, moved while it is down.
    pub fn move(gesture: *Gesture, ui: *Ui, point: platform.Point) void {
        if (gesture.thumb) |thumb| ui.here().drag_thumb(thumb, point.x, point.y);
        if (gesture.grip) |grip| {
            if (is_pulled(grip, point)) {
                gesture.grip = null;
                ui.control(ui.at, .move);
            }
        }
        if (gesture.pointing) |id| gesture.drag_text(ui, id, point);
        if (gesture.pulling) |pulling| {
            if (is_pulled(pulling.from, point)) {
                gesture.pulling = null;
                gesture.pressed = null;
                _ = ui.store.dispatch(pulling.handler);
            }
        }
        gesture.drag(ui, point, .drag);
        // As with what is dragged out: from here on it is no click of what is around.
        if (gesture.dragging != null and is_pulled(gesture.dragged_from, point)) {
            gesture.pressed = null;
        }
    }

    /// A hand that clicks is never quite still.
    fn is_pulled(from: platform.Point, to: platform.Point) bool {
        return @abs(to.x - from.x) > pull_min or @abs(to.y - from.y) > pull_min;
    }

    pub fn let_go(gesture: *Gesture, ui: *Ui, state: *const platform.InputState) void {
        gesture.pointing = null;
        gesture.thumb = null;
        gesture.grip = null;
        gesture.pulling = null;
        if (state.pointer) |point| gesture.drag(ui, point, .release);
        gesture.dragging = null;
        gesture.release(ui, state);
    }

    /// What was held is cancelled, not finished.
    pub fn hold_nothing(gesture: *Gesture, ui: *Ui) void {
        gesture.drag(ui, gesture.dragged_to, .cancel);
        gesture.* = .{ .last_press = gesture.last_press };
    }

    /// Whether something waits for the button, or the finger, to move or to go up.
    pub fn is_holding(gesture: *const Gesture) bool {
        return gesture.pressed != null or gesture.pointing != null or gesture.dragging != null or
            gesture.thumb != null or gesture.grip != null or gesture.pulling != null;
    }

    /// Whether a finger there takes hold of something at once, and does not scroll.
    pub fn can_hold(ui: *Ui, point: platform.Point) bool {
        if (ui.window_here().edge_at(point.x, point.y) != null) return true;
        const frame = ui.here();
        return frame.thumb_at(point.x, point.y) != null or
            frame.dragged_at(point.x, point.y) != null or frame.moves_window(point.x, point.y);
    }

    fn drag_text(
        gesture: *const Gesture,
        ui: *Ui,
        id: core.ElementId,
        point: platform.Point,
    ) void {
        // After a double press it goes by words, and then what counts is the letter.
        const near: core.Near = if (gesture.last_press.count > 1) .letter else .caret;
        const found = ui.here().point(id, point.x, point.y, near) orelse return;
        const dragged: core.Pointed = .{ .offset = found.offset, .what = .drag, .extends = true };
        _ = ui.store.dispatch(dragged.told_to(found.handler));
    }

    fn drag(gesture: *Gesture, ui: *Ui, point: platform.Point, what: core.Dragged.What) void {
        const id = gesture.dragging orelse return;
        gesture.dragged_to = point;
        const handler = ui.here().drag(id, point.x, point.y, what) orelse return;
        _ = ui.store.dispatch(handler);
    }

    fn release(gesture: *Gesture, ui: *Ui, state: *const platform.InputState) void {
        const pressed = gesture.pressed orelse return;
        gesture.pressed = null;
        const under = ui.handler_at(state) orelse return;
        if (!std.meta.eql(pressed, under)) return;
        // What cannot run is counted there, and the window will show why soon.
        _ = ui.store.dispatch(pressed);
    }
};
