//! One script for the windows of every system. Each one says it in its own way to its own window,
//! and the app has to hear the same.
//!
//! A `Side` is what a test of a system has: a window with its queue, and somebody who speaks as the
//! system does. It has `queue`, `open`, `close`, `hide`, `raise`, `takes_frames`, `geometry_of` and
//! `say`. What a system says of a window that is gone, it says too: `close` ends with it.
//!
//! `hidden_takes_none` is whether a window that nobody sees takes no frames, `moves_focus` whether
//! the system gives the focus to somebody by itself, and `can_hide` whether the test can hide one.
//! `has_fingers` is whether the test can touch a window.

const std = @import("std");
const stdx = @import("stdx");
const Event = @import("event.zig").Event;
const EventQueue = @import("event.zig").EventQueue;
const Size = @import("event.zig").Size;
const WindowIndex = stdx.WindowIndex;

/// The first one, and those that come and go.
pub const windows = 3;

/// What happens to a window that is on the screen.
pub const Said = union(enum) {
    focus_gained,
    focus_lost,
    pointer_entered,
    pointer_left,
    pressed,
    released,
    finger_pressed,
    finger_released,
    close_asked,
    resized: Size,
};

/// What is true of the windows, as a person would tell it.
const Model = struct {
    places: [windows]enum { closed, shown, hidden } = @splat(.closed),
    sizes: [windows]Size = @splat(.{ .width = 0, .height = 0 }),
    focus: ?WindowIndex = null,
    pointer: ?WindowIndex = null,
    is_held: bool = false,
    finger: ?WindowIndex = null,

    fn is_shown(model: *const Model, which: WindowIndex) bool {
        return model.places[which.index()] == .shown;
    }

    /// Nobody is in a window that is not on the screen.
    fn leave(model: *Model, which: WindowIndex) void {
        if (model.focus == which) model.focus = null;
        if (model.finger == which) model.finger = null;
        if (model.pointer != which) return;
        model.pointer = null;
        model.is_held = false;
    }

    fn hear(model: *Model, which: WindowIndex, said: Said) void {
        switch (said) {
            .focus_gained => model.focus = which,
            .focus_lost => model.focus = null,
            .pointer_entered => {
                if (model.pointer != which) model.is_held = false;
                model.pointer = which;
            },
            .pointer_left => {
                model.pointer = null;
                model.is_held = false;
            },
            .pressed => model.is_held = true,
            .released => model.is_held = false,
            .finger_pressed => model.finger = which,
            .finger_released => model.finger = null,
            .resized => |size| model.sizes[which.index()] = size,
            .close_asked => {},
        }
    }
};

const Heard = std.EnumArray(std.meta.Tag(Event), u32);

/// Everything that waits, by its kind. Nothing is of a window that is closed.
fn drain(queue: *EventQueue, model: *const Model) !Heard {
    var heard: Heard = .initFill(0);
    while (queue.pop()) |entry| {
        if (model.places[entry.window.index()] == .closed) return error.HeardOfAClosedWindow;
        heard.getPtr(entry.event).* += 1;
    }
    return heard;
}

/// The queue and the windows say what the model says.
fn compare(side: anytype, model: *const Model) !void {
    const state = &side.queue.state;
    if (state.focused != (model.focus != null)) return error.FocusDiffers;
    if (model.focus) |which| if (state.focus_window != which) return error.FocusInAnother;
    if ((state.pointer != null) != (model.pointer != null)) return error.PointerDiffers;
    if (model.pointer) |which| if (state.pointer_window != which) return error.PointerInAnother;
    if (state.holds_button(.left) != model.is_held) return error.ButtonDiffers;
    if ((state.finger != null) != (model.finger != null)) return error.FingerDiffers;
    if (model.finger) |which| if (state.finger_window != which) return error.FingerInAnother;
    const held = @as(u32, @intFromBool(model.is_held)) + @intFromBool(model.finger != null);
    if (state.held_count != held) return error.SomethingElseIsHeld;
    for (model.places, model.sizes, 0..) |place, size, index| {
        const which: WindowIndex = .of(index);
        // A Mac takes the frames of a window that nobody sees.
        if (place != .shown) {
            if (@TypeOf(side.*).hidden_takes_none and side.takes_frames(which)) {
                return error.FramesOfNobody;
            }
            continue;
        }
        if (!side.takes_frames(which)) return error.FramesNotTaken;
        if (!std.meta.eql(size, side.geometry_of(which).size)) return error.SizeDiffers;
    }
}

/// What may happen now to this window. Null for something that does not make sense.
fn choose(
    random: std.Random,
    model: *const Model,
    which: WindowIndex,
    has_fingers: bool,
) ?Said {
    if (!model.is_shown(which)) return null;
    const is_in = model.pointer == which;
    const is_own = model.is_held and !is_in;
    return switch (random.enumValue(std.meta.Tag(Said))) {
        .focus_gained => if (model.focus == which) null else .focus_gained,
        .focus_lost => if (model.focus == which) .focus_lost else null,
        // While a button is held the pointer is of the window where it was pressed.
        .pointer_entered => if (is_in or is_own) null else .pointer_entered,
        .pointer_left => if (is_in and !model.is_held) .pointer_left else null,
        .pressed => if (is_in and !model.is_held) .pressed else null,
        .released => if (is_in and model.is_held) .released else null,
        .finger_pressed => if (has_fingers and model.finger == null) .finger_pressed else null,
        .finger_released => if (model.finger == which) .finger_released else null,
        .close_asked => .close_asked,
        .resized => .{ .resized = .{
            .width = random.intRangeAtMost(u32, 200, 500),
            .height = random.intRangeAtMost(u32, 150, 400),
        } },
    };
}

/// Of the ones that the app has to hear once and at once.
fn expect_heard(heard: *const Heard, said: Said, is_new_size: bool) !void {
    const closes = heard.get(.close_requested);
    if (closes != @intFromBool(said == .close_asked)) return error.CloseDiffers;
    if (said == .resized and is_new_size and heard.get(.geometry) != 1) return error.SizeNotTold;
}

/// The windows of `side` go through `steps` things of this seed. The first one is open already,
/// without the pointer, and without the focus unless the system gives it.
pub fn run(side: anytype, seed: u64, steps: u32) !void {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var model: Model = .{};
    model.places[0] = .shown;
    model.sizes[0] = side.geometry_of(.main).size;
    _ = try drain(side.queue, &model);
    try learn(side, &model);
    for (0..steps) |step| {
        errdefer std.debug.print("seed {d}, step {d}\n", .{ seed, step });
        try take_step(side, random, &model);
        errdefer std.debug.print("the model has {any}\nand the queue {any}\n", .{
            model, side.queue.state,
        });
        try compare(side, &model);
    }
}

fn take_step(side: anytype, random: std.Random, model: *Model) !void {
    const which: WindowIndex = .of(random.uintLessThan(usize, windows));
    const place = &model.places[which.index()];
    errdefer std.debug.print("window {d}, {t}\n", .{ which.index(), place.* });
    if (place.* == .closed) {
        const size: Size = .{ .width = 300, .height = 200 };
        place.* = .shown;
        try side.open(which, size);
        // A window that opens may take the focus at once, or another one may lose it.
        _ = try drain(side.queue, model);
        model.sizes[which.index()] = side.geometry_of(which).size;
        return learn(side, model);
    }
    switch (random.uintLessThan(u32, 10)) {
        0 => if (which != .main) {
            if (place.* == .shown) {
                // The app has not heard it yet when it closes the window.
                try side.say(which, .{ .resized = .{ .width = 321, .height = 123 } });
                try side.say(which, .close_asked);
            }
            model.leave(which);
            place.* = .closed;
            // As the runtime does.
            side.queue.forget_window(which);
            const waiting = side.queue.count;
            try side.close(which);
            const is_more = side.queue.count > waiting;
            if (is_more and !@TypeOf(side.*).moves_focus) return error.LateIsHeard;
            while (side.queue.pop()) |entry| {
                // Its last input says that it is over.
                const is_input = entry.event == .input;
                if (entry.window == which and !is_input) return error.HeardOfAClosedWindow;
            }
            return learn(side, model);
        },
        1 => if (place.* == .shown and @TypeOf(side.*).can_hide) {
            model.leave(which);
            place.* = .hidden;
            try side.hide(which);
            side.queue.leave_window(which);
            _ = try drain(side.queue, model);
            return learn(side, model);
        },
        2, 3 => if (@TypeOf(side.*).can_hide) {
            const was_hidden = place.* == .hidden;
            place.* = .shown;
            try side.raise(which);
            const heard = try drain(side.queue, model);
            if (was_hidden and heard.get(.geometry) == 0) return error.NotToldThatItIsBack;
            return learn(side, model);
        },
        else => {
            const has_fingers = @TypeOf(side.*).has_fingers;
            const said = choose(random, model, which, has_fingers) orelse return;
            errdefer std.debug.print("it said {t}\n", .{said});
            const before = model.sizes[which.index()];
            model.hear(which, said);
            try side.say(which, said);
            const heard = try drain(side.queue, model);
            const is_new = said == .resized and !std.meta.eql(before, said.resized);
            try expect_heard(&heard, said, is_new);
        },
    }
}

/// Some systems move the focus by themselves when windows come and go. It may be in any that is on
/// the screen, and never in another.
fn learn(side: anytype, model: *Model) !void {
    if (!@TypeOf(side.*).moves_focus) return;
    const state = &side.queue.state;
    if (state.focused and !model.is_shown(state.focus_window)) return error.FocusInNoWindow;
    model.focus = if (state.focused) state.focus_window else null;
}
