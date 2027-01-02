//! Drives the real loop and its queue with everything a hostile outside may say, and compares what
//! the app is told with a model. The model keeps a plain list of what the app has still to hear,
//! and works out the rules of ADR 0013 from that list alone. It shares no code with the queue.
//!
//! The window also has a keyboard whose keys repeat, with a clock of its own (ADR 0022).

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");

/// What the model expects of the queue, written here again on purpose.
const side_max = 16_384;
const scale_120_max = 3_840;
const coordinate_max = 8_388_608;
const button_first = 0x110;
const button_last = 0x117;
const key_last = 767;
const repeats_per_second_max = 1_000;
/// Lines of other programs get one place in this many.
const lines_share = 4;

/// A place as a trace can write it, with the numbers that are not numbers by name.
const Place = struct {
    x: i32 = 0,
    y: i32 = 0,
    nature: enum { plain, nan, infinite, far, smallest } = .plain,

    fn point(place: Place) platform.Point {
        return .{
            .x = switch (place.nature) {
                .plain => @floatFromInt(place.x),
                .nan => std.math.nan(f32),
                .infinite => -std.math.inf(f32),
                .far => std.math.floatMax(f32),
                .smallest => std.math.floatTrueMin(f32),
            },
            .y = @floatFromInt(place.y),
        };
    }

    /// What the app should hear, or null when it is nowhere.
    fn expected(place: Place) ?platform.Point {
        return switch (place.nature) {
            .nan, .infinite => null,
            .far => .{ .x = coordinate_max, .y = place.point().y },
            .plain, .smallest => place.point(),
        };
    }
};

/// A key that goes down, with what the layout made of it.
const Press = struct {
    key: u32,
    /// Zero for a key that is for no shortcut.
    symbol: u32 = 0,
    modifiers: u8 = 0,
    text_size: u8 = 0,
    repeats: bool = false,

    fn event(press: Press) platform.KeyPress {
        return .{
            .key = @fromBackingInt(press.key),
            .stroke = if (press.symbol == 0) null else .{
                .symbol = @fromBackingInt(press.symbol),
                .modifiers = @bitCast(press.modifiers),
            },
            .text = platform.KeyText.of(letters[0..press.text_size]).?,
        };
    }
};

const letters = "abcdefghijklmnop";

/// What a compositor may say, and what the app hears of it, which is null for what is no scale.
const pinch_scales = [_]struct { f32, ?f32 }{
    .{ 1, 1 },
    .{ 1.25, 1.25 },
    .{ 0.5, 0.5 },
    .{ 1_000_000, 64 },
    .{ 1e-9, 1.0 / 64.0 },
    .{ 0, null },
    .{ -2, null },
    .{ std.math.inf(f32), null },
    .{ std.math.nan(f32), null },
};

/// The same for how hard a trackpad is pressed.
const push_amounts = [_]struct { f32, ?f32 }{
    .{ 0, 0 },
    .{ 0.5, 0.5 },
    .{ 1, 1 },
    .{ 3, 1 },
    .{ -1, 0 },
    .{ std.math.inf(f32), null },
    .{ std.math.nan(f32), null },
};

const Pinch = struct {
    what: platform.Pinch.What,
    scale: u8,

    fn event(pinch: Pinch) platform.Pinch {
        return .{ .what = pinch.what, .scale = pinch_scales[pinch.scale][0] };
    }
};

const Push = struct {
    depth: platform.Push.Depth,
    amount: u8,

    fn event(push: Push) platform.Push {
        return .{ .depth = push.depth, .amount = push_amounts[push.amount][0] };
    }
};

const Offer = union(enum) {
    geometry: platform.Geometry,
    frame_taken,
    close,
    /// The whole app, and not only its window.
    quit,
    /// The compositor placed or closed a popup.
    popups,
    enter: Place,
    move: Place,
    leave,
    scroll: Place,
    button_down: u32,
    button_up: u32,
    finger_down: Place,
    finger_move: Place,
    finger_up,
    finger_cancel,
    focus,
    unfocus,
    key_down: Press,
    key_again: Press,
    key_up: u32,
    /// The four bits of what is held, which may be the same as before.
    modifiers: u8,
    caps_lock: bool,
    /// A step of two fingers over a touchpad, with one of `pinch_scales`.
    pinch: Pinch,
    /// Two fingers that come down or go up.
    slide: stdx.Slide,
    /// With one of `push_amounts`.
    push: Push,
    reset: Place,
    /// The answer to somebody who pasted: a text of this size, or nothing.
    paste: u8,
    /// What an input method is composing, of this size.
    compose: u8,
    /// What it wrote.
    write: u8,
    /// Of this channel.
    line: u8,
    lost: u8,
    closed: u8,
    time_of_day: u32,
    desktop: stdx.ColorScheme,
    /// Of a screen reader, for the thing with this number.
    asked: u8,
    /// Something dragged from another program: over a place, away, let go, or let go nowhere.
    drag_over: Place,
    drag_away,
    let_go: Place,
    time_passed,
};

/// Something the app has still to hear.
const Waiting = struct {
    time_ns: u64,
    /// Of input, the window that the pointer or the focus is in. Of the rest, none.
    window: u8 = 0,
    what: union(enum) {
        geometry: platform.Geometry,
        frame_taken,
        close: enum { window, app },
        popups,
        paste: platform.ClipboardAnswer,
        compose: stdx.Composed,
        input: platform.Input,
        line: u8,
        /// Of a channel, and whether it is over or only lost something.
        end: struct { channel: u8, is_closed: bool },
        time_of_day: u64,
        desktop: stdx.ColorScheme,
        asked: platform.Asked,
        drop: platform.DropNews,
        time_passed,
    },
};

/// What is held, as plain lists of numbers.
const Held = struct {
    pointer: ?platform.Point = null,
    focused: bool = false,
    finger: ?platform.Point = null,
    finger_window: u8 = 0,
    /// Where the pointer and the focus are, or were last.
    pointer_window: u8 = 0,
    focus_window: u8 = 0,
    buttons: std.ArrayList(u32) = .empty,
    keys: std.ArrayList(u32) = .empty,
    /// They are not released one by one: a reset says them again.
    modifiers: stdx.Modifiers = .{},
    caps_lock: bool = false,

    fn count(held: *const Held) u64 {
        const finger = @intFromBool(held.finger != null);
        return held.buttons.items.len + held.keys.items.len + finger;
    }

    fn is_focused_in(held: *const Held, window: u8) bool {
        return held.focused and held.focus_window == window;
    }

    fn release_all(held: *Held) void {
        held.buttons.clearRetainingCapacity();
        held.keys.clearRetainingCapacity();
        held.finger = null;
    }
};

fn position_of(list: []const u32, code: u32) ?usize {
    return std.mem.indexOfScalar(u32, list, code);
}

/// A window that only lives in the trace, which speaks for it.
const SimulatedWindow = struct {
    queue: *platform.EventQueue,
    slept_with_work: bool = false,
    /// The input method heard of a field, and what waits may give the focus to another one.
    told_too_soon: bool = false,
    repeat: platform.KeyRepeat = .{},
    /// What the key that repeats says.
    pressed: Press = .{ .key = 0 },
    clock_ns: u64 = 0,

    /// As `Keyboard` does it: what is not for this window, or is down already, is not heard.
    fn press(window: *SimulatedWindow, pressed: Press) void {
        const state = &window.queue.state;
        const key: platform.Key = @fromBackingInt(pressed.key);
        if (!state.focused or state.holds_key(key)) return;
        window.repeat.pressed(key, pressed.repeats, window.clock_ns);
        window.pressed = pressed;
    }

    fn tell_again(window: *SimulatedWindow) void {
        const state = &window.queue.state;
        const key = window.repeat.take(state, window.clock_ns) orelse return;
        if (@backingInt(key) != window.pressed.key) return;
        const again: platform.Input = .{ .key_repeated = window.pressed.event() };
        window.queue.push(window.clock_ns, .{ .input = again });
    }

    pub fn wait(window: *SimulatedWindow, patience: platform.Patience) !void {
        if (window.queue.count > 0 and patience.timeout_ms != 0) window.slept_with_work = true;
    }

    /// It is always seen.
    pub fn takes_frames(_: *const SimulatedWindow, _: stdx.WindowIndex) bool {
        return true;
    }

    pub fn prepare_commit(_: *SimulatedWindow, _: stdx.WindowIndex, _: platform.Size) !void {}

    pub fn commit(_: *SimulatedWindow, _: stdx.WindowIndex) void {}

    pub fn tell_writing(window: *SimulatedWindow, _: ?platform.Writing) void {
        if (window.queue.count > 0) window.told_too_soon = true;
    }

    pub fn tell_pointer(window: *SimulatedWindow, _: stdx.PointerShape) void {
        if (window.queue.count > 0) window.told_too_soon = true;
    }
};

const SimulatedLoop = runtime.Loop(SimulatedWindow, gpu.Recorder);

/// The app and everything under it. In one place, because the parts point to each other.
const App = struct {
    queue: platform.EventQueue,
    window: SimulatedWindow,
    target: gpu.Recorder,
    content: gpu.ShownScene,
    loop: SimulatedLoop,
    /// Only so that the loop has a desktop to ask.
    sources: platform.Sources,
    /// What it heard in this turn. The list has room for one turn.
    heard: std.ArrayList(Waiting) = .empty,
    /// In all the turns before this one.
    heard_before: u32 = 0,
    drawn_value: u32 = 0,
    is_still: bool = false,
    draw_count: u32 = 0,
    drawn: platform.Geometry = first_geometry,
    reacts: bool = false,
    /// What it was told about its frames in this turn.
    taken_count: u32 = 0,
    replaced_count: u32 = 0,
    holds_after_reset: bool = false,

    fn receive(context: *anyopaque, event: runtime.InputEvent) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = event.time_ns,
            .window = event.window.index(),
            .what = .{ .input = event.input },
        });
        if (event.input == .reset and holds_something(event.state)) app.holds_after_reset = true;
        return if (app.reacts) .changed else .same;
    }

    fn paste(context: *anyopaque, answer: platform.ClipboardAnswer) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = .{ .paste = answer },
        });
        return if (app.reacts) .changed else .same;
    }

    /// It says nothing against it, so it closes.
    fn hear_close(context: *anyopaque, _: stdx.WindowIndex) ?runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = .{ .close = .window },
        });
        return null;
    }

    fn hear_quit(context: *anyopaque) ?runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = .{ .close = .app },
        });
        return null;
    }

    fn compose(context: *anyopaque, composed: stdx.Composed) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = .{ .compose = composed },
        });
        return if (app.reacts) .changed else .same;
    }

    fn hear_message(context: *anyopaque, message: platform.Message) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = switch (message.what) {
                .line => .{ .line = message.channel.index() },
                .lost, .closed => .{ .end = .{
                    .channel = message.channel.index(),
                    .is_closed = message.what == .closed,
                } },
            },
        });
        return if (app.reacts) .changed else .same;
    }

    fn hear_time(context: *anyopaque, seconds: u64) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = .{ .time_of_day = seconds },
        });
        return if (app.reacts) .changed else .same;
    }

    fn hear_desktop(context: *anyopaque, news: platform.DesktopNews) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = .{ .desktop = news.color_scheme },
        });
        return if (app.reacts) .changed else .same;
    }

    fn hear_asked(context: *anyopaque, asked: platform.Asked) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .what = .{ .asked = asked },
        });
        return if (app.reacts) .changed else .same;
    }

    fn hear_drop(
        context: *anyopaque,
        window: stdx.WindowIndex,
        news: platform.DropNews,
    ) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        app.heard.appendAssumeCapacity(.{
            .time_ns = app.loop.now_ns,
            .window = window.index(),
            .what = .{ .drop = news },
        });
        return if (app.reacts) .changed else .same;
    }

    fn hear_outcome(
        context: *anyopaque,
        _: stdx.WindowIndex,
        outcome: runtime.Outcome,
    ) runtime.Reaction {
        const app: *App = @ptrCast(@alignCast(context));
        switch (outcome) {
            .taken => app.taken_count += 1,
            .replaced => app.replaced_count += 1,
            // Nothing goes wrong with the target of this system.
            .lost => unreachable,
        }
        return .same;
    }

    fn draw(
        context: *anyopaque,
        frame: runtime.Frame,
        target: *scene.Scene,
    ) error{SceneFull}!runtime.Wish {
        const app: *App = @ptrCast(@alignCast(context));
        app.draw_count += 1;
        app.drawn = frame.geometry;
        // Most of what it hears changes nothing that is seen.
        const in_this_turn: u32 = @intCast(app.heard.items.len);
        const heard_count = if (app.is_still) 0 else app.heard_before + in_this_turn;
        app.drawn_value = heard_count / 3 % 16;
        try target.add_rectangle(.{
            .bounds = .{ .x = @floatFromInt(app.drawn_value), .y = 0, .width = 1, .height = 1 },
            .color = .{ .red = 1, .green = 2, .blue = 3 },
        });
        return .rest;
    }
};

/// Asks one by one, because a count could be wrong.
fn holds_something(state: *const platform.InputState) bool {
    for (0..key_last + 1) |code| {
        if (state.holds_key(@fromBackingInt(@as(u32, @intCast(code))))) return true;
    }
    for (button_first..button_last + 1) |code| {
        if (state.holds_button(@fromBackingInt(@as(u32, @intCast(code))))) return true;
    }
    return false;
}

const first_geometry: platform.Geometry = .{
    .size = .{ .width = 4, .height = 4 },
    .scale_120 = 120,
};

pub const QueueSystem = struct {
    pub const name = "queue";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "bounded_turn",
        "overload_resets_input",
        "ends_always_arrive",
        "hostile_input",
        "prompt_answer",
        "input_of_its_window",
    };
    pub const Event = union(enum) {
        /// Input for a window, which may be one that the app does not have. The rest is of the
        /// first one.
        offer: struct { time_ns: u64, what: Offer, window: u8 = 0 },
        /// Keys that go down one after another, more than fit.
        flood: struct { key_first: u32, count: u32 },
        /// What the desktop says about keys that repeat. It may say anything.
        speed: struct { per_second: i32, delay_ms: i32 },
        /// Time that passes in the window, after which a key may repeat.
        pass: u32,
        /// Whether the app wants a frame after each input.
        reacts: bool,
        turn,
        /// As many turns as it takes to hear everything.
        settle,
        /// What the screen had goes with it, and the app notices when it draws again.
        lose_device,
        /// Another app, since the last one was closed.
        restart,
    };
    pub const Options = struct {
        events_max: u32,
        events_per_turn: u32,
        time_of_day: bool,
        desktop: bool,
        channels: u8,
        /// Whether a frame may take the place of another.
        replaces: bool,
        /// Of the app. Only the first one draws: the others hear input.
        windows: u8,
        /// Of what happens, how much comes from other programs. A few of them never stop talking.
        messages_percent: u8,
        /// The app hears, says that it changed, and always shows the same.
        is_still: bool,
    };
    pub const Situation = enum {
        move_merged,
        move_not_merged,
        geometry_replaced,
        overloaded,
        lost_after_overload,
        released_by_reset,
        released_when_full,
        closed_when_full,
        closed_while_quitting,
        turn_left_events,
        frame_with_events_left,
        time_went_back,
        nowhere,
        unknown_code,
        release_without_press,
        double_press,
        closed_with_events_left,
        frame_taken_for_nothing,
        frame_changed_nothing,
        same_frame_of_a_new_device,
        frame_waits_after_many_alike,
        zero_scale,
        key_repeated,
        repeated_late,
        repetition_ended_by_key,
        repetition_ended_by_loss,
        pasted_when_full,
        paste_replaced,
        composed_when_full,
        composed_replaced,
        written,
        line_lost,
        line_lost_by_its_share,
        line_after_the_end,
        closed_after_lost,
        closed_when_channel_full,
        nobody_asked,
        time_of_day_replaced,
        desktop_replaced,
        asked_replaced,
        asked_when_full,
        drag_replaced,
        drag_when_full,
        /// Nothing takes the place of what was let go.
        drag_after_letting_go,
        time_passed_without_room,
        frame_replaced,
        replaced_once_already,
        entered_another_window,
        focused_another_window,
        late_leave,
        window_not_open,
        second_finger,
        finger_merged,
        finger_lost,
        /// The keyboard said again what was held already, which is no news.
        modifiers_same,
        /// A pinch that says no size.
        no_scale,
        /// The same of a press.
        no_force,
    };

    app: *App,
    options: Options,
    waiting: std.ArrayList(Waiting) = .empty,
    /// Once the app has heard everything that waits.
    held: Held = .{},
    /// As the app knows it now.
    known: Held = .{},
    time_last_ns: u64 = 0,
    /// How long until a key repeats, and from one time to the next. Null when none does.
    speed: ?struct { delay_ns: u64, interval_ns: u64 } = null,
    repeating: ?struct { press: Press, due_ns: u64 } = null,
    geometry: platform.Geometry = first_geometry,
    needs_frame: bool = true,
    frame_pending: bool = false,
    pending_replaced: bool = false,
    /// What the screen shows. Null when the next frame has to be shown whatever it has.
    shown_value: ?u32 = null,
    is_device_lost: bool = false,
    /// Frames that changed nothing, since then.
    same_count: u32 = 0,
    same_since_ns: u64 = 0,
    /// The app changed because of a key or a button, and no frame was drawn since.
    owes_answer: bool = false,
    /// How many frames the screen took in this turn.
    taken_count: u32 = 0,
    closed: bool = false,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        const channels: u8 = @intCast(prng.between(0, platform.channels_max));
        const many: u8 = @intCast(prng.between(2, platform.windows_max));
        const windows: u8 = if (prng.chance(50)) 1 else many;
        const events_min = platform.EventQueue.events_min_for(windows);
        return .{
            // Every channel, the clock, the desktop and each window keep a room.
            .events_max = prng.between(events_min + channels + 2, 48 + 4 * windows),
            .events_per_turn = prng.between(1, 12),
            .is_still = prng.chance(25),
            .time_of_day = prng.chance(50),
            .desktop = channels % 2 == 0,
            .channels = channels,
            .replaces = prng.chance(75),
            .windows = windows,
            .messages_percent = if (prng.chance(10)) 80 else 25,
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !QueueSystem {
        const app = try arena.create(App);
        app.* = .{
            .queue = try .init(arena, options.events_max),
            .window = .{ .queue = &app.queue },
            .target = try .init(arena, .{ .width = 4, .height = 4 }, 1, .smallest),
            .content = try .init(arena, 1),
            .sources = try .init(arena, .{ .desktop = .{ .name = "a" }, .is_scripted = true }),
            .loop = .init(.{
                .window = &app.window,
                .queue = &app.queue,
                .target = &app.target,
                .content = &app.content,
                .background = .transparent,
                .geometry = first_geometry,
                .events_per_turn = options.events_per_turn,
                .pace = .{},
            }),
        };
        app.target.replaces = options.replaces;
        app.is_still = options.is_still;
        app.queue.want(.{
            .time_of_day = options.time_of_day,
            .desktop = options.desktop,
            .channels = options.channels,
            .windows = options.windows,
        });
        // Far more than one turn, so that a turn without a limit is seen and not only a crash.
        try app.heard.ensureTotalCapacity(arena, options.events_max);
        return .{ .app = app, .options = options, .situations = situations };
    }

    pub fn random_event(system: *const QueueSystem, prng: *stdx.Prng) Event {
        if (system.closed and prng.chance(50)) return .restart;
        return switch (prng.below(108)) {
            100 => .{ .speed = .{
                .per_second = random_number(prng, 60),
                .delay_ms = random_number(prng, 20),
            } },
            101...107 => .{ .pass = prng.below(40 * std.time.ns_per_ms) },
            0...69 => offer: {
                const what = system.random_offer(prng);
                break :offer .{ .offer = .{
                    .time_ns = random_time(system.time_last_ns, prng),
                    .what = what,
                    .window = random_window(prng, what, system.options.windows),
                } };
            },
            70...73 => .{ .flood = .{ .key_first = prng.below(800), .count = prng.below(60) } },
            74...75 => .{ .reacts = prng.chance(50) },
            76...95 => .turn,
            96 => .lose_device,
            else => .settle,
        };
    }

    /// Any window of the app for input, and now and then one that it does not have, for what
    /// enters, leaves or resets. The rest is of the first one, which is the one that draws.
    fn random_window(prng: *stdx.Prng, what: Offer, windows: u8) u8 {
        const is_input = switch (what) {
            .geometry, .frame_taken, .close, .quit => false,
            .popups, .paste, .compose, .asked => false,
            .line, .lost, .closed, .time_of_day, .desktop, .time_passed => false,
            else => true,
        };
        if (!is_input) return 0;
        const may_be_closed = switch (what) {
            .enter, .leave, .focus, .unfocus, .reset => true,
            else => false,
        };
        if (may_be_closed and prng.chance(5)) return windows;
        return @intCast(prng.below(windows));
    }

    fn random_time(last_ns: u64, prng: *stdx.Prng) u64 {
        if (prng.chance(5)) return prng.below(100);
        // Not the largest number, after which time would stand still for the rest of the run.
        return last_ns + prng.below(1_000);
    }

    /// Nearly always one that makes sense.
    fn random_number(prng: *stdx.Prng, limit: u32) i32 {
        const extremes = [_]i32{ 0, -1, std.math.minInt(i32), std.math.maxInt(i32) };
        if (prng.chance(10)) return extremes[prng.below(extremes.len)];
        return @intCast(prng.between(1, limit));
    }

    fn random_press(prng: *stdx.Prng) Press {
        return .{
            .key = random_key(prng),
            .symbol = if (prng.chance(70)) prng.between('a', 'f') else 0,
            .modifiers = @intCast(prng.below(16)),
            .text_size = @intCast(prng.below(letters.len + 1)),
            .repeats = prng.chance(80),
        };
    }

    fn random_offer(system: *const QueueSystem, prng: *stdx.Prng) Offer {
        if (prng.chance(system.options.messages_percent)) return random_message(prng);
        return switch (prng.below(150)) {
            146 => .quit,
            147...149 => .{ .slide = @fromBackingInt(@intCast(prng.below(4))) },
            134...137 => .{ .pinch = .{
                .what = @fromBackingInt(@intCast(prng.below(4))),
                .scale = @intCast(prng.below(pinch_scales.len)),
            } },
            142...145 => .{ .push = .{
                .depth = @fromBackingInt(@intCast(prng.below(3))),
                .amount = @intCast(prng.below(push_amounts.len)),
            } },
            138...141 => .{ .caps_lock = prng.chance(50) },
            125...129 => .{ .drag_over = random_place(prng) },
            130...131 => .drag_away,
            132...133 => .{ .let_go = random_place(prng) },
            113...115 => .{ .finger_down = random_place(prng) },
            116...121 => .{ .finger_move = random_place(prng) },
            122...123 => .finger_up,
            124 => .finger_cancel,
            110...112 => .{ .modifiers = @intCast(prng.below(1 << 4)) },
            108...109 => .popups,
            102...104 => .{ .compose = @intCast(prng.below(letters.len + 1)) },
            105...107 => .{ .write = @intCast(prng.below(letters.len + 1)) },
            100...101 => .{ .paste = @intCast(prng.below(letters.len + 1)) },
            0...9 => .{ .geometry = random_geometry(prng) },
            10...19 => .frame_taken,
            20 => .close,
            21...29 => .{ .enter = random_place(prng) },
            30...49 => .{ .move = random_place(prng) },
            50...51 => .leave,
            52...56 => .{ .scroll = random_place(prng) },
            57...65 => .{ .button_down = random_button(prng) },
            66...73 => .{ .button_up = random_button(prng) },
            74...79 => .focus,
            80 => .unfocus,
            81...88 => .{ .key_down = random_press(prng) },
            89...90 => .{ .key_again = random_press(prng) },
            91...98 => .{ .key_up = random_key(prng) },
            else => .{ .reset = random_place(prng) },
        };
    }

    fn random_message(prng: *stdx.Prng) Offer {
        const channel: u8 = @intCast(prng.between(0, platform.channels_max));
        return switch (prng.below(104)) {
            0...69 => .{ .line = channel },
            70...74 => .{ .lost = channel },
            75...82 => .{ .closed = channel },
            83...90 => .{ .time_of_day = prng.below(100) },
            100...103 => .{ .asked = @intCast(prng.below(4)) },
            95...99 => .{ .desktop = @fromBackingInt(@intCast(channel % 3)) },
            else => .time_passed,
        };
    }

    fn random_geometry(prng: *stdx.Prng) platform.Geometry {
        return .{
            .size = .{ .width = random_length(prng), .height = random_length(prng) },
            .scale_120 = if (prng.chance(80)) 120 else random_length(prng),
        };
    }

    fn random_length(prng: *stdx.Prng) u32 {
        return switch (prng.below(10)) {
            0 => 0,
            1 => std.math.maxInt(u32),
            2 => side_max + prng.below(3) - 1,
            3 => scale_120_max + prng.below(3) - 1,
            else => prng.between(1, 4),
        };
    }

    fn random_place(prng: *stdx.Prng) Place {
        const natures = std.enums.values(@FieldType(Place, "nature"));
        return .{
            .x = @as(i32, @intCast(prng.below(9))) - 4,
            .y = @as(i32, @intCast(prng.below(9))) - 4,
            .nature = if (prng.chance(90)) .plain else natures[prng.below(natures.len)],
        };
    }

    fn random_button(prng: *stdx.Prng) u32 {
        if (prng.chance(5)) return @truncate(prng.next());
        return prng.between(button_first - 1, button_last + 1);
    }

    fn random_key(prng: *stdx.Prng) u32 {
        if (prng.chance(5)) return @truncate(prng.next());
        if (prng.chance(5)) return prng.between(key_last - 1, key_last + 1);
        return prng.below(6);
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .flood => |flood| if (flood.count == 0) null else .{ .flood = .{
                .key_first = flood.key_first,
                .count = flood.count - 1,
            } },
            else => null,
        };
    }

    pub fn apply(system: *QueueSystem, arena: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .offer => |offer| try system.offer_one(arena, offer.time_ns, offer.window, offer.what),
            .flood => |flood| for (0..flood.count) |offset| {
                const key = flood.key_first +% @as(u32, @intCast(offset));
                const down: Offer = .{ .key_down = .{ .key = key } };
                try system.offer_one(arena, system.time_last_ns, 0, down);
            },
            .speed => |speed| system.set_speed(speed.per_second, speed.delay_ms),
            .pass => |duration_ns| try system.pass(arena, duration_ns),
            .reacts => |reacts| system.app.reacts = reacts,
            .turn => try system.turn(arena),
            // Once until it draws again: more in a row and the app gives up, as it should.
            .lose_device => if (!system.frame_pending and !system.is_device_lost) {
                system.app.target.schedule.device_lost();
                system.is_device_lost = true;
            },
            .settle => for (0..system.options.events_max) |_| {
                if (system.waiting.items.len == 0) break;
                try system.turn(arena);
            } else if (system.waiting.items.len > 0 and !system.closed) return error.NeverSettles,
            .restart => {
                system.* = try .init(arena, system.options, system.situations);
            },
        }
        return system.waiting.items.len << 32 | system.known.count() << 16 | system.app.draw_count;
    }

    /// The real queue and the model hear the same.
    fn offer_one(
        system: *QueueSystem,
        arena: std.mem.Allocator,
        time_ns: u64,
        window: u8,
        offer: Offer,
    ) !void {
        system.time_last_ns = @max(system.time_last_ns, time_ns);
        if (window >= system.options.windows) {
            // A window that the platform closed already: nothing of it arrives.
            system.app.queue.push_in(time_ns, .of(window), to_event(offer, window));
            system.note(.window_not_open);
            if (system.waiting.items.len != system.app.queue.count) return error.QueueCountDiffers;
            return;
        }
        if (offer == .key_down) system.start_repeating(offer.key_down);
        system.app.queue.push_in(time_ns, .of(window), to_event(offer, window));
        if (time_ns < system.time_last_ns) system.note(.time_went_back);
        switch (offer) {
            .geometry => |geometry| {
                if (geometry.scale_120 == 0) return system.note(.zero_scale);
                try system.expect_single(arena, .{ .geometry = .{
                    .size = .{
                        .width = @min(geometry.size.width, side_max),
                        .height = @min(geometry.size.height, side_max),
                    },
                    .scale_120 = @min(geometry.scale_120, scale_120_max),
                } });
            },
            .frame_taken => try system.expect_single(arena, .frame_taken),
            .popups => try system.expect_single(arena, .popups),
            .close => {
                if (system.room_left() == 0) system.note(.closed_when_full);
                for (system.waiting.items) |other| {
                    if (other.what != .close or other.what.close == .window) continue;
                    system.note(.closed_while_quitting);
                    break;
                } else try system.expect_single(arena, .{ .close = .window });
            },
            .quit => {
                if (system.room_left() == 0) system.note(.closed_when_full);
                try system.expect_single(arena, .{ .close = .app });
            },
            .paste => {
                if (system.room_left() == 0) system.note(.pasted_when_full);
                try system.expect_single(arena, .{ .paste = to_event(offer, 0).clipboard });
            },
            .compose => {
                if (system.room_left() == 0) system.note(.composed_when_full);
                try system.expect_single(arena, .{ .compose = to_event(offer, 0).composed });
            },
            .asked => {
                if (system.room_left() == 0) system.note(.asked_when_full);
                try system.expect_single(arena, .{ .asked = to_event(offer, 0).asked });
            },
            .drag_over, .drag_away, .let_go => try system.expect_drag(arena, window, offer),
            .line, .lost, .closed, .time_of_day, .desktop, .time_passed => {
                try system.expect_message(arena, offer);
            },
            else => try system.expect_offered(arena, window, offer),
        }
        if (system.waiting.items.len != system.app.queue.count) return error.QueueCountDiffers;
    }

    /// Entering a window, or getting the focus in one, leaves the window that had it before. A
    /// leave from a window that does not have it is late, and says nothing.
    fn expect_offered(
        system: *QueueSystem,
        arena: std.mem.Allocator,
        window: u8,
        offer: Offer,
    ) !void {
        const held = &system.held;
        switch (offer) {
            .enter => if (held.pointer != null and held.pointer_window != window) {
                system.note(.entered_another_window);
                try system.expect_input(arena, .pointer_left);
            },
            .focus => if (held.focused and held.focus_window != window) {
                system.note(.focused_another_window);
                try system.expect_input(arena, .focus_lost);
            },
            .leave => if (held.pointer != null and held.pointer_window != window) {
                return system.note(.late_leave);
            },
            .unfocus => if (held.focused and held.focus_window != window) {
                return system.note(.late_leave);
            },
            else => {},
        }
        const input = system.understand(offer, window) orelse return;
        switch (input) {
            .pointer_entered => held.pointer_window = window,
            .focus_gained => held.focus_window = window,
            .finger_pressed => held.finger_window = window,
            else => {},
        }
        try system.expect_input(arena, input);
    }

    fn set_speed(system: *QueueSystem, per_second: i32, delay_ms: i32) void {
        system.app.window.repeat.configure(per_second, delay_ms);
        system.repeating = if (per_second > 0 and delay_ms >= 0) system.repeating else null;
        if (per_second <= 0 or delay_ms < 0) {
            system.speed = null;
            return;
        }
        const count: u64 = @intCast(@min(per_second, repeats_per_second_max));
        system.speed = .{
            .delay_ns = @as(u64, @intCast(delay_ms)) * std.time.ns_per_ms,
            .interval_ns = std.time.ns_per_s / count,
        };
    }

    /// The last key that goes down is the one that repeats. One that does not only ends the rest.
    fn start_repeating(system: *QueueSystem, press: Press) void {
        system.app.window.press(press);
        if (!system.held.focused) return;
        if (position_of(system.held.keys.items, press.key) != null) return;
        if (system.repeats_now()) system.note(.repetition_ended_by_key);
        system.repeating = null;
        const speed = system.speed orelse return;
        if (!press.repeats) return;
        const due_ns = system.app.window.clock_ns + speed.delay_ns;
        system.repeating = .{ .press = press, .due_ns = due_ns };
    }

    fn repeats_now(system: *const QueueSystem) bool {
        const repeating = system.repeating orelse return false;
        return position_of(system.held.keys.items, repeating.press.key) != null;
    }

    fn pass(system: *QueueSystem, arena: std.mem.Allocator, duration_ns: u32) !void {
        const window = &system.app.window;
        if (system.repeating != null and !system.repeats_now()) {
            system.note(.repetition_ended_by_loss);
            system.repeating = null;
        }
        const due_ns = if (system.repeating) |repeating| repeating.due_ns else null;
        const asked_ns = window.repeat.due_ns(&window.queue.state);
        if (due_ns == null and asked_ns != null) return error.WakesForNothing;
        if (due_ns != asked_ns) return error.WakesAtAnotherTime;
        window.clock_ns += duration_ns;
        window.tell_again();
        const now_ns = window.clock_ns;
        if (due_ns == null or now_ns < due_ns.?) {
            if (system.waiting.items.len != window.queue.count) return error.RepeatedTooSoon;
            return;
        }
        system.note(.key_repeated);
        const repeating = &system.repeating.?;
        repeating.due_ns += system.speed.?.interval_ns;
        if (repeating.due_ns <= now_ns) {
            system.note(.repeated_late);
            repeating.due_ns = now_ns + system.speed.?.interval_ns;
        }
        system.time_last_ns = @max(system.time_last_ns, now_ns);
        try system.expect_input(arena, .{ .key_repeated = repeating.press.event() });
        if (system.waiting.items.len != window.queue.count) return error.QueueCountDiffers;
    }

    fn note(system: *QueueSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    fn message_of(channel: u8, what: platform.ChannelNews) platform.Event {
        return .{ .message = .{ .channel = .of(channel), .what = what } };
    }

    fn to_event(offer: Offer, window: u8) platform.Event {
        return .{ .input = switch (offer) {
            .geometry => |geometry| return .{ .geometry = geometry },
            .frame_taken => return .frame_taken,
            .popups => return .popups_changed,
            .close => return .close_requested,
            .quit => return .quit_requested,
            .paste => |size| return .{ .clipboard = .{
                .from = if (size % 2 == 0) .clipboard else .primary,
                .result = if (size == 0) .nothing else .{ .text = letters[0..size] },
            } },
            .compose => |size| return .{ .composed = .{
                .text = letters[0..size],
                .caret = if (size % 2 == 0) null else .{ .start = 0, .end = size },
            } },
            .write => |size| .{ .text_written = platform.KeyText.of(letters[0..size]).? },
            .line => |channel| return message_of(channel, .line),
            .lost => |channel| return message_of(channel, .lost),
            .closed => |channel| return message_of(channel, .closed),
            .time_of_day => |seconds| return .{ .time_of_day = seconds },
            .desktop => |scheme| return .{ .desktop = .{ .color_scheme = scheme } },
            .asked => |number| return .{ .asked = .{
                .window = .main,
                .what = @fromBackingInt(@intCast(number % 4)),
                .node = number,
                .made = number,
            } },
            .time_passed => return .time_passed,
            .drag_away => return .{ .drop = .left },
            .drag_over => |place| return .{ .drop = .{ .over = .{
                .at = place.point(),
                .kinds = .{ .text = true },
            } } },
            .let_go => |place| return .{ .drop = .{ .dropped = .{
                .at = place.point(),
                .kind = .text,
                .bytes = letters,
            } } },
            .enter => |place| .{ .pointer_entered = place.point() },
            .move => |place| .{ .pointer_moved = place.point() },
            .leave => .pointer_left,
            .finger_down => |place| .{ .finger_pressed = place.point() },
            .finger_move => |place| .{ .finger_moved = place.point() },
            .finger_up => .finger_released,
            .finger_cancel => .finger_cancelled,
            .scroll => |place| .{ .scrolled = place.point() },
            .button_down => |code| .{ .button_pressed = @fromBackingInt(code) },
            .button_up => |code| .{ .button_released = @fromBackingInt(code) },
            .focus => .focus_gained,
            .unfocus => .focus_lost,
            .key_down => |press| .{ .key_pressed = press.event() },
            .key_again => |press| .{ .key_repeated = press.event() },
            .key_up => |code| .{ .key_released = @fromBackingInt(code) },
            .modifiers => |bits| .{ .modifiers_changed = @bitCast(bits) },
            .caps_lock => |is_on| .{ .caps_lock_changed = is_on },
            .pinch => |pinch| .{ .pinched = pinch.event() },
            .slide => |what| .{ .slid = what },
            .push => |push| .{ .pushed = push.event() },
            .reset => |place| .{ .reset = .{
                .lost_count = 1,
                .pointer = place.point(),
                .focused = true,
                .pointer_window = .of(window),
                .focus_window = .of(window),
            } },
        } };
    }

    /// What the offer means after everything that waits. Null when it means nothing.
    fn understand(system: *QueueSystem, offer: Offer, window: u8) ?platform.Input {
        const held = &system.held;
        const inside = held.pointer != null;
        switch (offer) {
            .enter, .move, .scroll => |place| {
                const point = place.expected() orelse {
                    system.note(.nowhere);
                    return null;
                };
                if (offer == .enter and !inside) return .{ .pointer_entered = point };
                if (!inside) return null;
                if (offer == .scroll) return .{ .scrolled = point };
                return .{ .pointer_moved = point };
            },
            .finger_down, .finger_move, .finger_up, .finger_cancel => {
                return system.understand_finger(offer);
            },
            .leave => return if (inside and held.pointer_window == window) .pointer_left else null,
            .focus => return if (held.focused) null else .focus_gained,
            .unfocus => return if (held.is_focused_in(window)) .focus_lost else null,
            .write => |size| {
                if (!held.focused or size == 0) return null;
                system.note(.written);
                return to_event(offer, 0).input;
            },
            .modifiers => |bits| return system.understand_modifiers(@bitCast(bits)),
            .caps_lock => |is_on| {
                if (!held.focused or held.caps_lock == is_on) return null;
                return .{ .caps_lock_changed = is_on };
            },
            .pinch => |pinch| return if (inside) system.understand_pinch(pinch) else null,
            .slide => return if (inside) to_event(offer, 0).input else null,
            .push => |push| return if (inside) system.understand_push(push) else null,
            .button_down, .key_down => {
                const is_key = offer == .key_down;
                const code = if (is_key) offer.key_down.key else offer.button_down;
                const last: u32 = if (is_key) key_last else button_last;
                if (code > last or (!is_key and code < button_first)) {
                    system.note(.unknown_code);
                    return null;
                }
                if (!(if (is_key) held.focused else inside)) return null;
                const list = if (is_key) held.keys.items else held.buttons.items;
                if (position_of(list, code) != null) {
                    system.note(.double_press);
                    return null;
                }
                return to_event(offer, 0).input;
            },
            .button_up, .key_up, .key_again => {
                const code = switch (offer) {
                    .key_again => |press| press.key,
                    .button_up, .key_up => |code| code,
                    else => unreachable,
                };
                const is_button = offer == .button_up;
                const list = if (is_button) held.buttons.items else held.keys.items;
                if (position_of(list, code) != null) return to_event(offer, 0).input;
                system.note(.release_without_press);
                return null;
            },
            .reset => |place| return system.understand_reset(place, window),
            .geometry, .frame_taken, .close, .quit => unreachable,
            .popups, .paste, .compose, .asked => unreachable,
            .drag_over, .drag_away, .let_go => unreachable,
            .line, .lost, .closed, .time_of_day, .desktop, .time_passed => unreachable,
        }
    }

    fn understand_pinch(
        system: *QueueSystem,
        pinch: Pinch,
    ) ?platform.Input {
        const scale = pinch_scales[pinch.scale][1] orelse {
            system.note(.no_scale);
            return null;
        };
        return .{ .pinched = .{ .what = pinch.what, .scale = scale } };
    }

    fn understand_push(system: *QueueSystem, push: Push) ?platform.Input {
        const amount = push_amounts[push.amount][1] orelse {
            system.note(.no_force);
            return null;
        };
        return .{ .pushed = .{ .depth = push.depth, .amount = amount } };
    }

    /// What it says of windows that the app does not have is not true.
    fn understand_reset(system: *const QueueSystem, place: Place, window: u8) platform.Input {
        const is_open = window < system.options.windows;
        const pointer = if (is_open) place.expected() else null;
        return .{ .reset = .{
            .lost_count = 1,
            .pointer = pointer,
            .focused = is_open,
            .pointer_window = .of(if (pointer != null) window else 0),
            .focus_window = .of(if (is_open) window else 0),
        } };
    }

    fn understand_finger(system: *QueueSystem, offer: Offer) ?platform.Input {
        const is_down = offer == .finger_down;
        if (is_down and system.held.finger != null) system.note(.second_finger);
        if (is_down != (system.held.finger == null)) return null;
        const place = switch (offer) {
            .finger_down, .finger_move => |place| place,
            .finger_up => return .finger_released,
            .finger_cancel => return .finger_cancelled,
            else => unreachable,
        };
        const point = place.expected() orelse {
            system.note(.nowhere);
            return null;
        };
        return if (is_down) .{ .finger_pressed = point } else .{ .finger_moved = point };
    }

    /// Only news, and only with the focus.
    fn understand_modifiers(system: *QueueSystem, now: stdx.Modifiers) ?platform.Input {
        if (!system.held.focused) return null;
        if (std.meta.eql(now, system.held.modifiers)) {
            system.note(.modifiers_same);
            return null;
        }
        return .{ .modifiers_changed = now };
    }

    fn expect_drag(
        system: *QueueSystem,
        arena: std.mem.Allocator,
        window: u8,
        offer: Offer,
    ) !void {
        var news = to_event(offer, window).drop;
        switch (offer) {
            .drag_over => |place| news.over.at = place.expected() orelse {
                return system.note(.nowhere);
            },
            .let_go => |place| news.dropped.at = place.expected() orelse {
                return system.note(.nowhere);
            },
            else => {},
        }
        for (system.waiting.items) |*other| {
            if (other.what != .drop) continue;
            if (other.what.drop == .dropped) return system.note(.drag_after_letting_go);
            system.note(.drag_replaced);
            other.what = .{ .drop = news };
            other.window = window;
            return;
        }
        if (system.room_left() == 0) system.note(.drag_when_full);
        try system.waiting.append(arena, .{
            .time_ns = system.time_last_ns,
            .window = window,
            .what = .{ .drop = news },
        });
    }

    fn expect_message(system: *QueueSystem, arena: std.mem.Allocator, offer: Offer) !void {
        switch (offer) {
            .time_of_day => |seconds| {
                if (!system.options.time_of_day) return system.note(.nobody_asked);
                try system.expect_single(arena, .{ .time_of_day = seconds });
            },
            .desktop => |scheme| {
                if (!system.options.desktop) return system.note(.nobody_asked);
                try system.expect_single(arena, .{ .desktop = scheme });
            },
            .time_passed => {
                if (system.room_left() <= 0) return system.note(.time_passed_without_room);
                const entry: Waiting = .{ .time_ns = system.time_last_ns, .what = .time_passed };
                try system.waiting.append(arena, entry);
            },
            .line, .lost, .closed => |channel| {
                if (channel >= system.options.channels) return system.note(.nobody_asked);
                try system.expect_from(arena, channel, offer);
            },
            else => unreachable,
        }
    }

    fn expect_from(
        system: *QueueSystem,
        arena: std.mem.Allocator,
        channel: u8,
        offer: Offer,
    ) !void {
        var lines: u32 = 0;
        for (system.waiting.items) |*other| switch (other.what) {
            .line => lines += 1,
            .end => |*end| if (end.channel == channel) {
                // Nothing else comes until the app hears it. Only the end is worse than a loss.
                if (offer == .line) system.note(.line_after_the_end);
                if (offer == .closed and !end.is_closed) system.note(.closed_after_lost);
                if (offer == .closed) end.is_closed = true;
                return;
            },
            else => {},
        };
        var entry: Waiting = .{ .time_ns = system.time_last_ns, .what = .{ .line = channel } };
        const has_share = (lines + 1) * lines_share <= system.options.events_max;
        const has_room = system.room_left() > 0;
        if (offer != .line or !has_share or !has_room) {
            if (offer == .closed and !has_room) system.note(.closed_when_channel_full);
            if (offer == .line) {
                system.note(if (has_room) .line_lost_by_its_share else .line_lost);
            }
            entry.what = .{ .end = .{ .channel = channel, .is_closed = offer == .closed } };
        }
        try system.waiting.append(arena, entry);
    }

    fn expect_single(
        system: *QueueSystem,
        arena: std.mem.Allocator,
        what: @FieldType(Waiting, "what"),
    ) !void {
        for (system.waiting.items) |*other| {
            if (std.meta.activeTag(other.what) != std.meta.activeTag(what)) continue;
            if (what == .geometry) system.note(.geometry_replaced);
            if (what == .time_of_day) system.note(.time_of_day_replaced);
            if (what == .desktop) system.note(.desktop_replaced);
            if (what == .asked) system.note(.asked_replaced);
            if (what == .paste) system.note(.paste_replaced);
            if (what == .compose) system.note(.composed_replaced);
            other.what = what;
            return;
        }
        try system.waiting.append(arena, .{ .time_ns = system.time_last_ns, .what = what });
    }

    fn expect_input(
        system: *QueueSystem,
        arena: std.mem.Allocator,
        input: platform.Input,
    ) !void {
        const waiting = &system.waiting;
        for (waiting.items) |*other| {
            if (other.what != .input or other.what.input != .reset) continue;
            system.note(.lost_after_overload);
            try change(&system.held, arena, input);
            system.held.release_all();
            const reset = &other.what.input.reset;
            reset.lost_count += 1;
            reset.pointer = system.held.pointer;
            reset.focused = system.held.focused;
            reset.pointer_window = .of(system.held.pointer_window);
            reset.focus_window = .of(system.held.focus_window);
            reset.modifiers = system.held.modifiers;
            reset.caps_lock = system.held.caps_lock;
            other.window = reset.focus_window.index();
            return;
        }
        if (system.merges(input)) return change(&system.held, arena, input);
        const is_release = switch (input) {
            .key_released, .button_released, .finger_released, .finger_cancelled => true,
            else => false,
        };
        if (is_release and system.room_left() == 0) system.note(.released_when_full);
        const held_before = system.held.count();
        try change(&system.held, arena, input);
        const entry: Waiting = .{
            .time_ns = system.time_last_ns,
            .window = window_of(&system.held, input),
            .what = .{ .input = input },
        };
        try waiting.append(arena, entry);
        if (input == .reset or system.room_left() >= 0) return;
        // It does not fit. What the app gets in its place is the truth after it.
        if (is_release) return error.NoRoomForRelease;
        system.note(.overloaded);
        if (held_before > 0) system.note(.released_by_reset);
        if (system.held.finger != null) system.note(.finger_lost);
        system.held.release_all();
        const held = &system.held;
        waiting.items[waiting.items.len - 1] = .{
            .time_ns = system.time_last_ns,
            .window = held.focus_window,
            .what = .{ .input = .{ .reset = .{
                .lost_count = 1,
                .pointer = held.pointer,
                .focused = held.focused,
                .pointer_window = .of(held.pointer_window),
                .focus_window = .of(held.focus_window),
                .modifiers = held.modifiers,
                .caps_lock = held.caps_lock,
            } } },
        };
    }

    /// Two moves of the same with nothing between them are one.
    fn merges(system: *QueueSystem, input: platform.Input) bool {
        const waiting = system.waiting.items;
        if (input != .pointer_moved and input != .finger_moved) return false;
        if (waiting.len == 0) return false;
        const last = &waiting[waiting.len - 1];
        const is_same = last.what == .input and
            std.meta.activeTag(last.what.input) == std.meta.activeTag(input);
        if (!is_same) {
            system.note(.move_not_merged);
            return false;
        }
        system.note(if (input == .finger_moved) .finger_merged else .move_merged);
        last.time_ns = system.time_last_ns;
        last.what = .{ .input = input };
        return true;
    }

    /// The window that the queue gives input: the one of the pointer or of the focus.
    fn window_of(held: *const Held, input: platform.Input) u8 {
        return switch (input) {
            .pointer_entered, .pointer_moved, .pointer_left => held.pointer_window,
            .button_pressed, .button_released, .scrolled, .pinched => held.pointer_window,
            .slid, .pushed => held.pointer_window,
            .finger_pressed, .finger_moved => held.finger_window,
            .finger_released, .finger_cancelled => held.finger_window,
            .reset => |reset| reset.focus_window.index(),
            else => held.focus_window,
        };
    }

    /// Places that nobody took and that are not kept for a release, the size, the frame, the
    /// close, the popups, the paste, what is composed, what is asked, what is dragged and the
    /// reset, nor for the end of a channel, the time of day and the desktop. Below zero when one of
    /// those would have to give up its place.
    fn room_left(system: *const QueueSystem) i64 {
        // The four of each window after the first one, which only the first one ever uses here.
        const windows_kept = 4 * @as(u64, system.options.windows - 1);
        var kept: u64 = system.held.count() + 9 + system.options.channels + windows_kept;
        kept += @intFromBool(system.options.time_of_day);
        kept += @intFromBool(system.options.desktop);
        for (system.waiting.items) |other| {
            const is_single = switch (other.what) {
                .geometry, .frame_taken, .close, .popups, .paste, .compose, .asked, .drop => true,
                .end, .time_of_day, .desktop => true,
                .input => |input| input == .reset,
                .line, .time_passed => false,
            };
            kept -= @intFromBool(is_single);
        }
        const places: i64 = system.options.events_max;
        return places - @as(i64, @intCast(system.waiting.items.len + kept));
    }

    fn change(held: *Held, arena: std.mem.Allocator, input: platform.Input) !void {
        switch (input) {
            .pointer_entered, .pointer_moved => |point| held.pointer = point,
            .pointer_left => {
                held.pointer = null;
                held.buttons.clearRetainingCapacity();
            },
            .button_pressed => |button| try held.buttons.append(arena, @backingInt(button)),
            .button_released => |button| {
                const index = position_of(held.buttons.items, @backingInt(button));
                _ = held.buttons.swapRemove(index orelse return error.ReleasedWithoutPress);
            },
            .scrolled, .pinched, .slid, .pushed => {},
            .finger_pressed => |point| {
                if (held.finger != null) return error.PressedTwice;
                held.finger = point;
            },
            .finger_moved => |point| {
                if (held.finger == null) return error.MovedWithoutPress;
                held.finger = point;
            },
            .finger_released, .finger_cancelled => {
                if (held.finger == null) return error.ReleasedWithoutPress;
                held.finger = null;
            },
            .text_written => if (!held.focused) return error.WrittenWithoutFocus,
            .focus_gained => held.focused = true,
            .focus_lost => {
                held.focused = false;
                held.keys.clearRetainingCapacity();
                held.modifiers = .{};
                held.caps_lock = false;
            },
            .modifiers_changed => |now| {
                if (!held.focused) return error.ModifiersWithoutFocus;
                held.modifiers = now;
            },
            .caps_lock_changed => |is_on| {
                if (!held.focused) return error.ModifiersWithoutFocus;
                held.caps_lock = is_on;
            },
            .key_pressed => |press| try held.keys.append(arena, @backingInt(press.key)),
            .key_repeated => |press| {
                const index = position_of(held.keys.items, @backingInt(press.key));
                if (index == null) return error.RepeatedWithoutPress;
            },
            .key_released => |key| {
                const index = position_of(held.keys.items, @backingInt(key));
                _ = held.keys.swapRemove(index orelse return error.ReleasedWithoutPress);
            },
            .reset => |reset| {
                held.release_all();
                held.pointer = reset.pointer;
                held.focused = reset.focused;
                held.pointer_window = reset.pointer_window.index();
                held.focus_window = reset.focus_window.index();
                held.modifiers = reset.modifiers;
                held.caps_lock = reset.caps_lock;
            },
        }
    }

    fn turn(system: *QueueSystem, arena: std.mem.Allocator) !void {
        if (system.closed) return;
        const app = system.app;
        const count_before = app.queue.count;
        const draws_before = app.draw_count;
        app.heard_before += @intCast(app.heard.items.len);
        app.heard.clearRetainingCapacity();
        app.taken_count = 0;
        app.replaced_count = 0;
        system.taken_count = 0;
        try app.loop.step(.{
            .context = app,
            .draw = &App.draw,
            .input = &App.receive,
            .clipboard = &App.paste,
            .composed = &App.compose,
            .message = &App.hear_message,
            .time_of_day = &App.hear_time,
            .desktop = &App.hear_desktop,
            .asked = &App.hear_asked,
            .drop = &App.hear_drop,
            .asks_to_close = &App.hear_close,
            .asks_to_quit = &App.hear_quit,
            .sources = &app.sources,
            .outcome = &App.hear_outcome,
        });
        if (app.window.slept_with_work) return error.SleptWithEventsWaiting;
        if (app.holds_after_reset) return error.HeldAfterReset;
        if (app.window.told_too_soon) return error.ToldTooSoon;
        if (count_before - app.queue.count > system.options.events_per_turn) {
            return error.TurnWithoutEnd;
        }
        try system.hear(arena);
        try system.check_frame(app.draw_count - draws_before);
        try system.check_state();
        if (system.waiting.items.len == 0) return;
        system.note(if (system.closed) .closed_with_events_left else .turn_left_events);
    }

    /// Goes through what one turn should have handled, next to what the app heard.
    fn hear(system: *QueueSystem, arena: std.mem.Allocator) !void {
        const heard = system.app.heard.items;
        var heard_count: u32 = 0;
        for (0..system.options.events_per_turn) |_| {
            if (system.waiting.items.len == 0 or system.closed) break;
            const expected = system.waiting.orderedRemove(0);
            switch (expected.what) {
                .geometry => |geometry| {
                    system.geometry = geometry;
                    system.needs_frame = true;
                    system.shown_value = null;
                },
                .frame_taken => {
                    if (!system.frame_pending) system.note(.frame_taken_for_nothing);
                    system.taken_count += @intFromBool(system.frame_pending);
                    system.frame_pending = false;
                    system.pending_replaced = false;
                },
                .popups => {
                    system.needs_frame = true;
                    system.shown_value = null;
                },
                .time_passed => {},
                .close => |wanted| {
                    system.closed = true;
                    if (heard_count == heard.len) return error.CloseNotTold;
                    const told = heard[heard_count].what;
                    if (told != .close or told.close != wanted) return error.ClosedOtherwise;
                    heard_count += 1;
                },
                .input, .paste, .compose, .line, .end, .time_of_day, .desktop, .asked, .drop => {
                    if (heard_count == heard.len) return error.InputNotTold;
                    if (!std.meta.eql(expected, heard[heard_count])) return error.ToldWrong;
                    heard_count += 1;
                    if (expected.what == .input) {
                        const input = expected.what.input;
                        try change(&system.known, arena, input);
                        const known = &system.known;
                        if (input == .pointer_entered) known.pointer_window = expected.window;
                        if (input == .focus_gained) known.focus_window = expected.window;
                        if (input == .finger_pressed) known.finger_window = expected.window;
                    }
                    if (!system.app.reacts) continue;
                    system.needs_frame = true;
                    if (expected.what != .input) continue;
                    if (is_pressing(expected.what.input)) system.owes_answer = true;
                },
            }
        }
        if (heard_count != heard.len) return error.ToldTooMuch;
    }

    fn is_pressing(input: platform.Input) bool {
        return switch (input) {
            .button_pressed, .button_released, .key_pressed, .key_released, .text_written => true,
            .finger_pressed, .finger_released => true,
            .finger_moved, .finger_cancelled => false,
            .pointer_entered, .pointer_moved, .pointer_left, .scrolled, .pinched => false,
            .focus_gained, .focus_lost, .key_repeated, .modifiers_changed, .reset => false,
            .caps_lock_changed, .slid, .pushed => false,
        };
    }

    /// Whether the frame that waits for the screen may give its place to one with an answer.
    fn replaces(system: *QueueSystem) bool {
        if (!system.options.replaces or !system.owes_answer) return false;
        if (system.pending_replaced) system.note(.replaced_once_already);
        return !system.pending_replaced and system.waiting.items.len == 0;
    }

    /// Events that are left never hold back a frame, and a frame never comes without a reason.
    fn check_frame(system: *QueueSystem, draw_count: u32) !void {
        const size = system.geometry.size;
        const has_size = size.width > 0 and size.height > 0;
        const may_draw = !system.frame_pending or system.replaces();
        const now_ns = system.app.loop.now_ns;
        const waits = system.shown_value != null and system.same_count == runtime.same_max and
            now_ns < system.same_since_ns + runtime.same_interval_ns;
        if (waits and system.needs_frame) system.note(.frame_waits_after_many_alike);
        const wants = has_size and system.needs_frame and may_draw and !system.closed;
        const draws = wants and !waits;
        if (draw_count > @intFromBool(draws)) return error.DrewWithoutReason;
        if (draw_count < @intFromBool(draws)) return error.FrameHeldBack;
        const gives_way = draws and system.frame_pending;
        // The app hears at once that the screen has what it shows already.
        const looks_same = draws and !gives_way and system.shown_value == system.app.drawn_value;
        // A new device shows nothing yet.
        const is_same = looks_same and !system.is_device_lost;
        if (looks_same and !is_same) system.note(.same_frame_of_a_new_device);
        const taken_count = system.taken_count + @intFromBool(is_same);
        if (system.app.taken_count != taken_count) return error.WrongOutcome;
        if (system.app.replaced_count != @intFromBool(gives_way)) return error.WrongOutcome;
        if (!draws) return;
        if (gives_way) system.note(.frame_replaced);
        if (!std.meta.eql(system.app.drawn, system.geometry)) return error.DrewWithWrongGeometry;
        system.needs_frame = false;
        system.owes_answer = false;
        system.is_device_lost = false;
        if (is_same) return system.leave_as_is(now_ns);
        system.shown_value = system.app.drawn_value;
        system.pending_replaced = gives_way;
        system.frame_pending = true;
        if (system.waiting.items.len > 0) system.note(.frame_with_events_left);
    }

    fn leave_as_is(system: *QueueSystem, now_ns: u64) void {
        system.note(.frame_changed_nothing);
        if (now_ns - system.same_since_ns >= runtime.same_interval_ns) {
            system.same_since_ns = now_ns;
            system.same_count = 0;
        }
        system.same_count += 1;
    }

    fn check_state(system: *const QueueSystem) !void {
        const state = &system.app.loop.input;
        const known = &system.known;
        if (!std.meta.eql(state.pointer, known.pointer)) return error.PointerDiffers;
        if (!std.meta.eql(state.finger, known.finger)) return error.FingerDiffers;
        if (state.finger != null and state.finger_window.index() != known.finger_window) {
            return error.FingerDiffers;
        }
        if (state.focused != known.focused) return error.FocusDiffers;
        if (state.pointer_window.index() != known.pointer_window) return error.PointerDiffers;
        if (state.focus_window.index() != known.focus_window) return error.FocusDiffers;
        if (!std.meta.eql(state.modifiers, known.modifiers)) return error.ModifiersDiffer;
        if (state.caps_lock != known.caps_lock) return error.ModifiersDiffer;
        if (state.held_count != known.count()) return error.HeldDiffers;
        for (known.keys.items) |code| {
            if (!state.holds_key(@fromBackingInt(code))) return error.HeldDiffers;
        }
        for (known.buttons.items) |code| {
            if (!state.holds_button(@fromBackingInt(code))) return error.HeldDiffers;
        }
    }
};
