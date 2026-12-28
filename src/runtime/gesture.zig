//! What the left button does while it is down: a click, or something that follows the mouse until
//! it goes up. A finger over something that can be dragged is the same (`finger.zig`).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const InputEvent = @import("loop.zig").InputEvent;
const Ui = @import("ui.zig").Ui;
const answering = @import("answering.zig");
const WindowIndex = stdx.WindowIndex;

/// How far something is pulled before it is no click, and before a window moves with its title bar.
const pull_min = 4;

pub const Gesture = struct {
    /// Where the button went down last. Null before that, and when nothing is held any more.
    window: ?WindowIndex = null,
    /// That window closed, and who holds something there has not heard of it yet.
    is_lost: bool = false,
    /// What the button went down on. Letting it go somewhere else is not a click.
    pressed: ?core.Clicked = null,
    /// The text where the button went down, while it is held.
    pointing: ?core.ElementId = null,
    /// While the pointer is where that text goes on, out of what shows it.
    turning: ?Turning = null,
    /// What hears the pointer while the button is held, such as a slider.
    dragging: ?core.ElementId = null,
    /// What that one was told last. It may go away while it is held, as the row of a list that
    /// scrolls does.
    dragged: ?core.Heard(core.Dragged) = null,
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

    /// The text scrolls by itself, also when the pointer is still.
    const Turning = struct {
        due_ns: u64,
        window: WindowIndex,
        point: platform.Point,

        const every_ns = 50 * std.time.ns_per_ms;

        /// Faster the further it is, and no more than there is.
        fn step(out: f32, hidden: f32) f32 {
            if (out == 0) return 0;
            const size = @min(@max(@abs(out) / 2, 2), @abs(hidden));
            return std.math.copysign(size, out);
        }

        /// The last place that is seen, where what is selected ends meanwhile.
        fn edge(at: f32, out: f32) f32 {
            return if (out == 0) at else at - out - std.math.copysign(@as(f32, 0.5), out);
        }
    };

    /// To tell two presses that are one gesture.
    const LastPress = struct {
        window: WindowIndex = .main,
        time_ns: u64 = 0,
        x: f32 = 0,
        y: f32 = 0,
        count: u32 = 0,
    };

    pub fn press(gesture: *Gesture, ui: *Ui, event: InputEvent) void {
        gesture.window = ui.at;
        gesture.pressed = null;
        const point = event.state.pointer orelse return;
        // Over whatever is painted there, or the window could not be pulled from that side.
        if (ui.window_here().edge_at(point.x, point.y)) |edge| {
            return ui.control(ui.at, .{ .pull = edge });
        }
        gesture.pressed = ui.clicked_at(event.state);
        // It is of the window, so the focus stays where it was.
        gesture.thumb = ui.here().thumb_at(point.x, point.y);
        if (gesture.thumb != null) return;
        ui.here().press_focus(point.x, point.y);
        gesture.press_text(ui, point, event);
        // Text that is pointed at is not dragged as well.
        gesture.dragging = null;
        gesture.dragged = null;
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
            ui.press_title_bar_twice(ui.at);
        } else {
            // Not yet: a window that starts to move takes the second press of a double one.
            gesture.grip = point;
        }
    }

    /// Two presses in the same place are a double one, and a third one a triple one.
    fn press_text(gesture: *Gesture, ui: *Ui, point: platform.Point, event: InputEvent) void {
        const between_ns = 400 * std.time.ns_per_ms;
        const last = &gesture.last_press;
        const is_same = last.window == ui.at and event.time_ns - last.time_ns <= between_ns and
            @abs(point.x - last.x) <= 4 and @abs(point.y - last.y) <= 4;
        const count = if (is_same) last.count % 3 + 1 else 1;
        last.* = .{
            .window = ui.at,
            .time_ns = event.time_ns,
            .x = point.x,
            .y = point.y,
            .count = count,
        };
        gesture.turning = null;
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
    pub fn move(gesture: *Gesture, ui: *Ui, point: platform.Point, time_ns: u64) void {
        if (gesture.thumb) |thumb| ui.here().drag_thumb(thumb, point.x, point.y);
        if (gesture.grip) |grip| {
            if (is_pulled(grip, point)) {
                gesture.grip = null;
                ui.control(ui.at, .move);
            }
        }
        if (gesture.pointing) |id| gesture.drag_text(ui, id, point, time_ns);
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

    /// Whether it did something. The window is the one of `turning`.
    pub fn pass_time(gesture: *Gesture, ui: *Ui, time_ns: u64) bool {
        const turning = gesture.turning orelse return false;
        if (turning.due_ns > time_ns) return false;
        gesture.turning = null;
        const id = gesture.pointing orelse return false;
        const point = turning.point;
        const past = ui.here().past_text(id, point.x, point.y);
        const has_moved = if (past) |some| ui.here().scroll_text(&some, .{
            .x = Turning.step(some.out.x, some.hidden.x),
            .y = Turning.step(some.out.y, some.hidden.y),
        }) else false;
        gesture.drag_text(ui, id, point, time_ns);
        // Where the text is now is only known after the next frame, also at its end.
        gesture.turning = if (has_moved) .{
            .due_ns = time_ns + Turning.every_ns,
            .window = turning.window,
            .point = point,
        } else null;
        return true;
    }

    pub fn let_go(gesture: *Gesture, ui: *Ui, state: *const platform.InputState) void {
        gesture.pointing = null;
        gesture.turning = null;
        gesture.thumb = null;
        gesture.grip = null;
        gesture.pulling = null;
        if (state.pointer) |point| gesture.drag(ui, point, .release);
        gesture.dragging = null;
        gesture.release(ui, state);
    }

    /// What was held is cancelled, not finished. It is not held any more when somebody hears it.
    pub fn hold_nothing(gesture: *Gesture, ui: *Ui) void {
        const held = gesture.*;
        gesture.* = .{ .last_press = held.last_press };
        const to = held.dragged_to;
        const window = held.window orelse ui.at;
        const id = held.dragging orelse return;
        const heard = ui.frame_of(window).drag(id, to.x, to.y, .cancel) orelse
            held.cancelled() orelse return;
        answering.run_in(ui, window, heard.ready(), "");
    }

    /// Its window closed. Who holds something there hears it when no handler runs.
    pub fn lose(gesture: *Gesture) void {
        if (gesture.is_holding()) {
            gesture.is_lost = true;
        } else {
            gesture.* = .{ .last_press = gesture.last_press };
        }
    }

    /// That window closed. A press in the next one that opens in its place is the first one there.
    pub fn forget_presses(gesture: *Gesture, window: WindowIndex) void {
        if (gesture.last_press.window == window) gesture.last_press = .{};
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
        gesture: *Gesture,
        ui: *Ui,
        id: core.ElementId,
        pointer: platform.Point,
        time_ns: u64,
    ) void {
        var point = pointer;
        if (ui.here().past_text(id, point.x, point.y)) |past| {
            point.x = Turning.edge(point.x, past.out.x);
            point.y = Turning.edge(point.y, past.out.y);
            // A hand that moves makes it neither wait nor hurry.
            const due_ns = if (gesture.turning) |turning| turning.due_ns else null;
            gesture.turning = .{
                .due_ns = due_ns orelse time_ns + Turning.every_ns,
                .window = ui.at,
                .point = pointer,
            };
        } else gesture.turning = null;
        // After a double press it goes by words, and then what counts is the letter.
        const near: core.Near = if (gesture.last_press.count > 1) .letter else .caret;
        const found = ui.here().point(id, point.x, point.y, near) orelse return;
        const dragged: core.Pointed = .{ .offset = found.offset, .what = .drag, .extends = true };
        _ = ui.store.dispatch(dragged.told_to(found.handler));
    }

    fn drag(gesture: *Gesture, ui: *Ui, point: platform.Point, what: core.Dragged.What) void {
        const id = gesture.dragging orelse return;
        gesture.dragged_to = point;
        const heard = ui.here().drag(id, point.x, point.y, what) orelse gone: {
            // It may come back while the button is down.
            if (what != .release) return;
            break :gone gesture.cancelled() orelse return;
        };
        gesture.dragged = heard;
        _ = ui.store.dispatch(heard.ready());
    }

    /// For who was dragged and is gone, where it was told last. Without its box nobody knows where
    /// the pointer is in it.
    fn cancelled(gesture: *const Gesture) ?core.Heard(core.Dragged) {
        var heard = gesture.dragged orelse return null;
        heard.given.what = .cancel;
        return heard;
    }

    fn release(gesture: *Gesture, ui: *Ui, state: *const platform.InputState) void {
        const pressed = gesture.pressed orelse return;
        gesture.pressed = null;
        const under = ui.clicked_at(state) orelse return;
        if (!ui.here().is_same_click(&pressed, &under)) return;
        // What cannot run is counted there, and the window will show why soon.
        _ = ui.store.dispatch(pressed.handler);
    }
};
