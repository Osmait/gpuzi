//! What `Ui` does with what a person does in its windows: the mouse, the fingers, the keys that are
//! held, and what comes dragged from another program. Each window sends it to the view that hears
//! it.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const platform = @import("platform");
const answering = @import("answering.zig");
const AppKeyboard = @import("app_keyboard.zig").AppKeyboard;
const loop_zig = @import("loop.zig");
const WindowIndex = stdx.WindowIndex;
const InputEvent = loop_zig.InputEvent;
const Reaction = loop_zig.Reaction;
const Ui = @import("ui.zig").Ui;
const MaybePointer = @FieldType(core.Frame, "pointer");
const whole = @import("ui.zig").whole;

/// Something from another program is over a window, or was let go in it.
pub fn hear_drop(context: *anyopaque, window: WindowIndex, news: platform.DropNews) Reaction {
    const ui: *Ui = @ptrCast(@alignCast(context));
    if (!ui.window_at(window).now.is_shown or ui.is_stopped()) return .same;
    ui.turn_to(window);
    switch (news) {
        .over => |over| {
            aim(ui, ui.here().drop_target(over.at.x, over.at.y, over.kinds));
        },
        .left => aim(ui, null),
        .dropped => |dropped| {
            const kinds: stdx.DropKinds = switch (dropped.kind) {
                .files => .{ .files = true },
                .text => .{ .text = true },
            };
            const target = ui.here().drop_target(dropped.at.x, dropped.at.y, kinds);
            aim(ui, null);
            // It took a while to arrive, and there may be something else there now.
            if (target) |some| _ = ui.store.dispatch_told(some.handler, dropped.bytes);
        },
    }
    return ui.look();
}

/// Who would take what is being dragged. The other program is told only when that changes.
pub fn aim(ui: *Ui, target: ?core.DropTarget) void {
    const before = ui.aimed;
    const window_before = ui.aimed_window;
    // Two windows may show the same view.
    const is_same = if (before) |old| if (target) |new|
        std.meta.eql(old.id, new.id) and old.kind == new.kind and window_before == ui.at
    else
        false else target == null;
    ui.aimed = target;
    ui.aimed_window = ui.at;
    if (is_same) return;
    if (before) |old| if (old.told(false)) |handler| {
        answering.run_in(ui, window_before, handler, "");
    };
    if (target) |new| if (new.told(true)) |handler| {
        _ = ui.store.dispatch(handler);
    };
    ui.control(ui.at, .{ .take_drop = if (target) |new| new.kind else null });
}

/// The window under what is dragged closed. The other program has nobody to hear it from, and
/// would say it late or never.
pub fn lose_aim(ui: *Ui) void {
    if (!ui.is_aim_lost) return;
    ui.is_aim_lost = false;
    const old = ui.aimed orelse return;
    ui.aimed = null;
    if (old.told(false)) |handler| answering.run_in(ui, .main, handler, "");
}

/// The views that read whether their window is the active one are described again.
pub fn make_active(ui: *Ui, active: ?WindowIndex) void {
    if (ui.active == active) return;
    ui.active = active;
    ui.is_news();
    for (ui.windows, 0..) |*window, index| {
        window.now.state.is_active = active == WindowIndex.of(index);
    }
    ui.store.wake_window_readers();
}

fn hear_caps_lock(ui: *Ui, is_on: bool) void {
    if (ui.store.has_caps_lock == is_on) return;
    ui.store.has_caps_lock = is_on;
    ui.store.wake_desktop_readers();
}

/// Nobody will say how anything that is held goes on: the inspector takes the input, another
/// app starts, or something was lost. `modifiers` are held all the same. Who only loses the
/// focus lets go of the keys, and not of the mouse.
pub fn let_go(ui: *Ui, modifiers: stdx.Modifiers) void {
    ui.keyboard.let_go(ui, modifiers);
    push_nothing(ui, null);
    ui.gesture.hold_nothing(ui);
    cancel_fingers(ui);
    ui.finger = .{};
}

/// Who heard two fingers begin hears that nothing else comes, because the pointer left or something
/// was lost.
pub fn cancel_fingers(ui: *Ui) void {
    ui.are_fingers_lost = false;
    for (ui.windows, 0..) |*some, window| {
        for ([_]?core.Handler{ some.frame.cancel_pinch(), some.frame.cancel_swipe() }) |handler| {
            answering.run_in(ui, .of(window), handler orelse continue, "");
        }
    }
}

/// The state says where the pointer is in the whole app, and each window only cares when it is
/// in that one: a key goes to where one writes, and the mouse may be over another window.
fn place_pointer(ui: *Ui, event: InputEvent) void {
    const state = event.state;
    switch (event.input) {
        .pointer_entered, .pointer_moved, .button_pressed, .button_released => {
            ui.lost_pointers.unset(event.window.index());
        },
        .scrolled, .pinched, .slid, .pushed => ui.lost_pointers.unset(event.window.index()),
        // What was lost may be that it left another window, or that a button went up there.
        .reset => return for (ui.windows, 0..) |*window, index| {
            window.frame.hover(pointer_in(ui, .of(index), state));
            window.frame.hold(false);
        },
        else => {},
    }
    ui.here().hover(pointer_in(ui, event.window, state));
}

fn pointer_in(
    ui: *const Ui,
    window: WindowIndex,
    state: *const platform.InputState,
) MaybePointer {
    const at = state.pointer orelse return null;
    if (state.pointer_window != window) return null;
    if (ui.lost_pointers.isSet(window.index())) return null;
    return .{ .x = at.x, .y = at.y };
}

pub fn receive(context: *anyopaque, event: InputEvent) Reaction {
    const ui: *Ui = @ptrCast(@alignCast(context));
    ui.focus_window = event.state.focus_window;
    make_active(ui, if (event.state.focused) event.state.focus_window else null);
    hear_caps_lock(ui, event.state.caps_lock);
    ui.turn_to(event.window);
    ui.store.modifiers = event.state.modifiers;
    defer ui.store.modifiers = .{};
    if (ui.inspector_hears(event)) |reaction| return reaction;
    place_pointer(ui, event);
    ui.keyboard.held_keys.hear(ui, event);
    // The inspector has the keys of the window that it looks at.
    const has_keys = !ui.is_inspected(ui.focus_window);
    const modifiers: stdx.Modifiers = if (has_keys) event.state.modifiers else .{};
    // There is only one thing to hold, and it is of who came first.
    const is_of_finger = ui.finger.is_holding(&ui.gesture);
    switch (event.input) {
        .button_pressed => |button| if (hear_button(ui, button, event, is_of_finger)) {
            AppKeyboard.tell_first_key(ui);
            return ui.look();
        },
        .button_released => |button| {
            if (button == .left) ui.here().hold(false);
            if (button == .left and !is_of_finger) ui.gesture.let_go(ui, event.state);
        },
        .pointer_entered => |point| move_over(ui, point),
        .pointer_moved => |point| {
            if (!is_of_finger) ui.gesture.move(ui, point, event.time_ns);
            move_over(ui, point);
        },
        .pointer_left => {
            ui.here().hold(false);
            cancel_fingers(ui);
            if (ui.pushed_window == event.window) push_nothing(ui, null);
            if (!is_of_finger) ui.gesture.hold_nothing(ui);
        },
        .reset => {
            let_go(ui, modifiers);
            for (ui.windows) |*window| window.frame.end_composition();
        },
        .finger_pressed, .finger_moved => ui.finger.hear(ui, event),
        .finger_released, .finger_cancelled => ui.finger.hear(ui, event),
        .focus_lost => {
            ui.keyboard.let_go(ui, modifiers);
            ui.here().end_composition();
            // As a press in another app: what floats closes.
            const every = ui.here().every_float();
            for (every.handlers[0..every.count]) |handler| _ = ui.store.dispatch(handler);
        },
        .text_written => |piece| ui.keyboard.write_piece(ui, &piece),
        .key_pressed => |press| AppKeyboard.press_in_chord(ui, press, event.time_ns),
        // The first key of a shortcut of two is held while the second one is looked for.
        .key_repeated => |press| AppKeyboard.repeat_key(ui, press),
        .scrolled => |distance| scroll(ui, distance, event),
        .slid => |what| slide(ui, what, event),
        .pinched => |change| if (event.state.pointer) |point| pinch(ui, point, change),
        .pushed => |force| hear_push(ui, force, event.state.pointer),
        else => {},
    }
    if (ui.hides_pointer) AppKeyboard.hide_pointer(ui, event.input);
    AppKeyboard.tell_first_key(ui);
    ui.keyboard.tell_modifiers(ui, modifiers);
    return ui.look();
}

/// Whether something that floats took it, which a press outside only closes.
fn hear_button(
    ui: *Ui,
    button: platform.Button,
    event: InputEvent,
    is_of_finger: bool,
) bool {
    AppKeyboard.forget_chord(ui);
    if (button == .left) ui.here().hold(true);
    if (ui.here().hush_hover()) |handler| _ = ui.store.dispatch(handler);
    if (ui.close_floats(event.state)) return true;
    if (button != .left) {
        press_other(ui, button, event.state);
    } else if (!is_of_finger) {
        // From here on it is of the mouse, whatever the finger was about to do.
        ui.finger = .{};
        ui.gesture.press(ui, event);
    }
    return false;
}

/// Two fingers that slide may be of who hears `on_swipe`, and the rest is of the wheel.
fn scroll(ui: *Ui, distance: platform.Point, event: InputEvent) void {
    const point = event.state.pointer orelse return;
    const moved: core.Distance = .{ .x = distance.x, .y = distance.y };
    hear_fingers(ui, ui.here().slid(point.x, point.y, moved, event.time_ns), event.state);
}

fn slide(ui: *Ui, what: stdx.Slide, event: InputEvent) void {
    const point = event.state.pointer orelse return;
    const held = event.state.modifiers;
    const slid = ui.here().slide(point.x, point.y, what, held, event.time_ns);
    hear_fingers(ui, slid, event.state);
}

fn hear_fingers(ui: *Ui, slid: core.Slid, state: *const platform.InputState) void {
    if (slid.handler) |handler| _ = ui.store.dispatch(handler);
    if (slid.rest.x == 0 and slid.rest.y == 0) return;
    wheel(ui, .{ .x = slid.rest.x, .y = slid.rest.y }, state);
}

fn wheel(ui: *Ui, distance: platform.Point, state: *const platform.InputState) void {
    const point = state.pointer orelse return;
    const held = state.modifiers;
    // As everywhere: a wheel that only goes up and down goes sideways with shift.
    const is_turned = held.shift and distance.x == 0;
    const handler = ui.here().wheel(point.x, point.y, if (is_turned)
        .{ .x = distance.y }
    else
        .{ .x = distance.x, .y = distance.y }, held) orelse return;
    _ = ui.store.dispatch(handler);
}

fn move_over(ui: *Ui, point: platform.Point) void {
    if (ui.here().move_over(point.x, point.y)) |handler| _ = ui.store.dispatch(handler);
}

fn pinch(ui: *Ui, point: platform.Point, pinched: platform.Pinch) void {
    const what: core.Pinched.What = switch (pinched.what) {
        inline else => |what| @field(core.Pinched.What, @tagName(what)),
    };
    const handler = ui.here().pinch(point.x, point.y, what, pinched.scale) orelse return;
    _ = ui.store.dispatch(handler);
}

fn hear_push(ui: *Ui, force: platform.Push, pointer: ?platform.Point) void {
    if (force.depth == .none) return push_nothing(ui, pointer);
    if (pointer) |point| push(ui, point, force);
}

fn push(ui: *Ui, point: platform.Point, pushed: platform.Push) void {
    const depth: core.Pushed.Depth = switch (pushed.depth) {
        inline else => |depth| @field(core.Pushed.Depth, @tagName(depth)),
    };
    const under = ui.here().pushed_at(point.x, point.y) orelse return;
    // It goes on with who heard it start, and only there.
    const id = ui.pushed orelse under;
    if (!std.meta.eql(id, under)) return;
    if (ui.pushed == null) ui.push_heard = null;
    ui.pushed = id;
    ui.pushed_window = ui.at;
    const at: [2]f32 = .{ point.x, point.y };
    const heard = ui.here().push(id, at, depth, pushed.amount) orelse return;
    ui.push_heard = heard;
    // It was the second click that somebody heard, so letting go is not also the first one.
    if (depth == .deep) ui.gesture.pressed = null;
    _ = ui.store.dispatch(heard.ready());
}

/// Who heard that it is pressed hears that it is not, wherever the pointer is now.
pub fn push_nothing(ui: *Ui, pointer: ?platform.Point) void {
    ui.is_push_lost = false;
    const id = ui.pushed orelse return;
    ui.pushed = null;
    const point: platform.Point = pointer orelse .{ .x = 0, .y = 0 };
    const at: [2]f32 = .{ point.x, point.y };
    const heard = ui.frame_of(ui.pushed_window).push(id, at, .none, 0) orelse gone: {
        // Where it was told last.
        var last = ui.push_heard orelse return;
        last.given.depth = .none;
        last.given.amount = 0;
        break :gone last;
    };
    answering.run_in(ui, ui.pushed_window, heard.ready(), "");
}

fn press_other(ui: *Ui, button: platform.Button, state: *const platform.InputState) void {
    const point = state.pointer orelse return;
    // The kernel calls `side` what every desktop uses to go back.
    const what: core.Pressed.Button = switch (button) {
        .right => .right,
        .middle => .middle,
        .side, .back => .back,
        .extra, .forward => .forward,
        else => .other,
    };
    const handler = ui.here().press(point.x, point.y, what) orelse {
        if (what != .right or !ui.here().moves_window(point.x, point.y)) return;
        return ui.control(ui.at, .{ .show_menu = .{ whole(point.x), whole(point.y) } });
    };
    _ = ui.store.dispatch(handler);
}
