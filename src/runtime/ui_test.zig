//! An app made of entities, driven by the same loop as a real one, with a window and a screen that
//! exist only in memory.

const std = @import("std");
const core = @import("core");
const files = @import("test_fonts");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const loop_zig = @import("loop.zig");
const InputEvent = loop_zig.InputEvent;
const Loop = loop_zig.Loop;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const ShownScene = @import("gpu").ShownScene;
const to_pixels = @import("loop.zig").to_pixels;
const WindowIndex = stdx.WindowIndex;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const off: scene.Color = .{ .red = 10, .green = 10, .blue = 10 };
const on: scene.Color = .{ .red = 200, .green = 200, .blue = 10 };
const hovered: scene.Color = .{ .red = 60, .green = 60, .blue = 60 };
const held: scene.Color = .{ .red = 90, .green = 90, .blue = 90 };

/// A square of 10 units that changes color when clicked.
const Switch = struct {
    const Context = core.Context(Switch);

    state: struct {
        is_on: bool = false,
        hears: bool = false,
        shows_press: bool = false,
        has_border: bool = false,
        shape: stdx.PointerShape = .default,
        /// Whether ctrl was held at the last click.
        with_ctrl: bool = false,
        takes_presses: bool = false,
        takes_focus: bool = false,
        pressed: ?core.Pressed = null,
    } = .{},

    pub fn flip(it: *Switch, context: *Context) void {
        it.state.is_on = !it.state.is_on;
        it.state.with_ctrl = context.modifiers().ctrl;
        context.notify();
    }

    pub fn note(it: *Switch, _: *Context, pressed: core.Pressed) void {
        it.state.pressed = pressed;
    }

    pub fn describe(it: *const Switch, context: *const Context, builder: *core.Builder) !void {
        const takes = it.state.takes_presses;
        const keys: core.Keys = .{
            .takes_focus = it.state.takes_focus,
            .on_other_press = if (takes) context.on(.note) else null,
        };
        const has_keys = takes or it.state.takes_focus;
        try builder.leaf(.{
            .key = if (has_keys) 1 else 0,
            .keys = if (has_keys) &keys else null,
            .style = .{ .width = .{ .points = 10 }, .height = .{ .points = 10 } },
            .fill = if (it.state.is_on) on else off,
            .hovered_fill = if (it.state.hears) hovered else .transparent,
            .border_width = if (it.state.has_border) 1 else 0,
            .border_color = off,
            .paint = &.{
                .pressed_fill = if (it.state.shows_press) held else .transparent,
                .hovered_border = if (it.state.has_border) hovered else .transparent,
            },
            .pointer = it.state.shape,
            .on_click = context.on(.flip),
        });
    }
};

/// Two switches side by side. It can be asked for more than fits.
const Panel = struct {
    const Context = core.Context(Panel);

    state: struct {
        switches: [2]core.Entity(Switch),
        extra: u32 = 0,
        takes_presses: bool = false,
        pressed: ?core.Pressed = null,
    },

    pub fn note(panel: *Panel, _: *Context, pressed: core.Pressed) void {
        panel.state.pressed = pressed;
    }

    pub fn describe(panel: *const Panel, context: *const Context, builder: *core.Builder) !void {
        const takes = panel.state.takes_presses;
        try builder.open(.{
            .key = if (takes) 1 else 0,
            .keys = if (takes) &.{ .on_other_press = context.on(.note) } else null,
            .style = .{ .direction = .row, .align_items = .start },
        });
        for (panel.state.switches) |each| try builder.leaf(.{ .view = each.view() });
        for (0..panel.state.extra) |_| try builder.leaf(.{});
        builder.close();
    }
};

var refused_count: u32 = 0;

fn count_refusal(_: core.FrameRefusal) void {
    refused_count += 1;
}

const Desk = struct {
    /// Stops the program if the interface asks for memory once it runs.
    memory: *stdx.PhasedAllocator,
    ui: Ui,
    panel: core.Entity(Panel),
    switches: [2]core.Entity(Switch),
    queue: platform.EventQueue,
    content: ShownScene,
    target: gpu.Recorder,
    window: platform.HeadlessWindow = undefined,
    scale_120: u32 = 120,

    fn init() !Desk {
        const allocator = std.testing.allocator;
        refused_count = 0;
        const memory = try allocator.create(stdx.PhasedAllocator);
        errdefer allocator.destroy(memory);
        memory.* = .{ .parent = allocator };
        var ui: Ui = try .init(memory.allocator(), .{
            .entities = &.{ .of(Switch, 2), .of(Panel, 1) },
            .limits = .{ .nodes = 16 },
            .fonts = null,
            .on_refusal = &count_refusal,
        });
        memory.start_running();
        errdefer close_ui(&ui, memory);
        const switches = [_]core.Entity(Switch){
            try ui.store.create(Switch, .{}), try ui.store.create(Switch, .{}),
        };
        const panel = try ui.store.create(Panel, .{ .state = .{ .switches = switches } });
        ui.show(panel);
        var queue: platform.EventQueue = try .init(allocator, 64);
        errdefer queue.deinit(allocator);
        var content: ShownScene = try .init(allocator, 16);
        errdefer content.deinit(allocator);
        const target: gpu.Recorder = try .init(
            allocator,
            .{ .width = 60, .height = 30 },
            16,
            .smallest,
        );
        return .{
            .memory = memory,
            .ui = ui,
            .panel = panel,
            .switches = switches,
            .queue = queue,
            .content = content,
            .target = target,
        };
    }

    fn deinit(desk: *Desk) void {
        const allocator = std.testing.allocator;
        desk.target.deinit(allocator);
        desk.content.deinit(allocator);
        desk.queue.deinit(allocator);
        close_ui(&desk.ui, desk.memory);
        allocator.destroy(desk.memory);
    }

    fn close_ui(ui: *Ui, memory: *stdx.PhasedAllocator) void {
        memory.start_deinit();
        ui.deinit(memory.allocator());
    }

    fn run(desk: *Desk, script: []const platform.Moment) !void {
        const geometry: platform.Geometry = .{
            .size = .{ .width = 60, .height = 30 },
            .scale_120 = desk.scale_120,
        };
        try desk.window.init(&desk.queue, .{ .geometry = geometry, .script = script });
        var loop: Loop(platform.HeadlessWindow, gpu.Recorder) = .init(.{
            .window = &desk.window,
            .queue = &desk.queue,
            .target = &desk.target,
            .content = &desk.content,
            .background = .transparent,
            .geometry = geometry,
            .pace = .{},
        });
        try loop.run(desk.ui.view());
    }

    fn expect_lights(desk: *const Desk, expected: [2]bool) !void {
        for (desk.target.items(), expected) |primitive, is_on| {
            try expect_equal(if (is_on) on else off, primitive.color);
        }
    }
};

fn input(value: platform.Input) platform.Moment {
    return .{ .time_ns = 5, .event = .{ .input = value } };
}

const quiet: [4]platform.Moment = @splat(.{ .time_ns = 5 });

fn at(x: f32, y: f32) platform.Moment {
    return input(.{ .pointer_moved = .{ .x = x, .y = y } });
}

const enter = input(.{ .pointer_entered = .{ .x = 0, .y = 0 } });
const press = input(.{ .button_pressed = .left });
const release = input(.{ .button_released = .left });

test "ui: a click changes one view, and draws one frame" {
    var desk: Desk = try .init();
    defer desk.deinit();
    try desk.run(&(quiet ++ .{ enter, at(15, 5), press, release } ++ quiet));
    try desk.expect_lights(.{ false, true });
    try expect_equal(2, desk.window.commit_count);
    try expect_equal(0, refused_count);
}

test "ui: a click sees the modifiers held with it, and none after the focus left" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const focus = input(.focus_gained);
    const ctrl = input(.{ .modifiers_changed = .{ .ctrl = true } });
    const ctrl_click = [_]platform.Moment{ focus, ctrl, enter, at(15, 5), press, release };
    try desk.run(&(quiet ++ ctrl_click ++ quiet));
    const switch_state = &desk.ui.store.read(desk.switches[1]).?.state;
    try expect(switch_state.with_ctrl);
    try expect(switch_state.is_on);
    // The window lost the focus while ctrl was held, and never heard it go up.
    const away = [_]platform.Moment{ input(.focus_lost), press, release };
    var desk_again: Desk = try .init();
    defer desk_again.deinit();
    try desk_again.run(&(quiet ++ ctrl_click ++ away ++ quiet));
    const again = &desk_again.ui.store.read(desk_again.switches[1]).?.state;
    try expect(!again.is_on);
    try expect(!again.with_ctrl);
    // Outside of input, nothing is held.
    try expect_equal(stdx.Modifiers{}, desk.ui.store.modifiers);
}

test "ui: the other buttons reach the closest element that hears them, and say where" {
    const Case = struct {
        x: f32,
        y: f32,
        button: platform.Button = .right,
        /// Which of the two switches hears them, besides the panel around both.
        switches: [2]bool = .{ false, false },
        /// The switches have the keyboard, and do not hear the buttons for it.
        takes_focus: bool = false,
        /// Who heard it: the panel is 2, and nobody is null.
        who: ?u32,
        where: [2]f32 = .{ 0, 0 },
        what: core.Pressed.Button = .right,
    };
    const cases = [_]Case{
        // Nobody closer hears it, so it goes outwards to the panel, which paints nothing.
        .{ .x = 15, .y = 5, .who = 2, .where = .{ 15, 5 } },
        .{ .x = 15, .y = 5, .takes_focus = true, .who = 2, .where = .{ 15, 5 } },
        .{ .x = 50.25, .y = 25.5, .who = 2, .where = .{ 50.25, 25.5 } },
        // The place is the one in who hears it.
        .{ .x = 15, .y = 5, .switches = .{ true, true }, .who = 1, .where = .{ 5, 5 } },
        .{ .x = 15, .y = 5, .switches = .{ true, false }, .who = 2, .where = .{ 15, 5 } },
        .{ .x = 3, .y = 4, .button = .middle, .who = 2, .where = .{ 3, 4 }, .what = .middle },
        .{ .x = 3, .y = 4, .button = .side, .who = 2, .where = .{ 3, 4 }, .what = .back },
        .{ .x = 3, .y = 4, .button = .extra, .who = 2, .where = .{ 3, 4 }, .what = .forward },
        // The left one is a click, and says so elsewhere.
        .{ .x = 3, .y = 4, .button = .left, .who = null },
    };
    for (cases) |case| {
        var desk: Desk = try .init();
        defer desk.deinit();
        var panel = desk.ui.store.lease(desk.panel).?;
        panel.value.state.takes_presses = true;
        panel.release();
        for (desk.switches, case.switches) |each, takes| {
            var lease = desk.ui.store.lease(each).?;
            defer lease.release();
            lease.value.state.takes_presses = takes;
            lease.value.state.takes_focus = case.takes_focus;
        }
        const pressed = input(.{ .button_pressed = case.button });
        const released = input(.{ .button_released = case.button });
        try desk.run(&(quiet ++ .{ enter, at(case.x, case.y), pressed, released } ++ quiet));
        const heard = [_]?core.Pressed{
            desk.ui.store.read(desk.switches[0]).?.state.pressed,
            desk.ui.store.read(desk.switches[1]).?.state.pressed,
            desk.ui.store.read(desk.panel).?.state.pressed,
        };
        for (heard, 0..) |maybe, who| {
            try expect_equal(case.who == @as(u32, @intCast(who)), maybe != null);
            const it = maybe orelse continue;
            try expect_equal(case.where, .{ it.x_points(), it.y_points() });
            try expect_equal(case.what, it.button);
        }
        // Only the left button clicks.
        try expect_equal(case.button == .left, desk.ui.store.read(desk.switches[0]).?.state.is_on);
    }
}

test "ui: letting the button go somewhere else is not a click, and draws nothing" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const away = [_]platform.Moment{ press, at(5, 5), release, at(15, 5), press, at(50, 5) };
    try desk.run(&(quiet ++ .{ enter, at(15, 5) } ++ away ++ .{release} ++ quiet));
    try desk.expect_lights(.{ false, false });
    try expect_equal(1, desk.window.commit_count);
}

test "ui: a click that the window cancels does nothing" {
    const left = input(.pointer_left);
    var desk: Desk = try .init();
    defer desk.deinit();
    const back = [_]platform.Moment{ enter, at(5, 5), release };
    try desk.run(&(quiet ++ .{ enter, at(5, 5), press, left } ++ back ++ quiet));
    try desk.expect_lights(.{ false, false });
    try expect_equal(1, desk.window.commit_count);
}

test "ui: with another scale the shapes grow and the places of the clicks do not" {
    var desk: Desk = try .init();
    defer desk.deinit();
    desk.scale_120 = 180;
    try desk.run(&(quiet ++ .{ enter, at(19, 9), press, release } ++ quiet));
    try desk.expect_lights(.{ false, true });
    try expect_equal([4]f32{ 15, 0, 15, 15 }, desk.target.items()[1].bounds);
}

test "ui: a change that does not fit is told once, and the window stays as it was" {
    var desk: Desk = try .init();
    defer desk.deinit();
    try desk.run(&quiet);
    var panel = desk.ui.store.lease(desk.panel).?;
    panel.value.state.extra = 100;
    panel.context.notify();
    panel.release();
    try desk.run(&quiet);
    try expect_equal(1, refused_count);
    try desk.expect_lights(.{ false, false });
    // It works again as soon as it fits.
    panel = desk.ui.store.lease(desk.panel).?;
    panel.value.state.extra = 0;
    panel.context.notify();
    panel.release();
    try desk.run(&(quiet ++ .{ enter, at(5, 5), press, release } ++ quiet));
    try desk.expect_lights(.{ true, false });
    try expect_equal(1, refused_count);
}

test "ui: a lost frame and a lost device show the last change anyway" {
    for (std.enums.values(gpu.Recorder.Trouble)) |trouble| {
        var desk: Desk = try .init();
        defer desk.deinit();
        desk.target.trouble = trouble;
        desk.target.trouble_count = 1;
        try desk.run(&(quiet ++ .{ enter, at(15, 5), press, release } ++ quiet ++ quiet));
        try desk.expect_lights(.{ false, true });
    }
}

test "ui: a click is for what the user sees, not for what comes next" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const view = desk.ui.view();
    const hear = view.outcome.?;
    var state: platform.InputState = .{};
    _ = try draw_once(&desk);
    _ = hear(view.context, .main, .taken);
    var panel = desk.ui.store.lease(desk.panel).?;
    panel.value.state.switches = .{ desk.switches[1], desk.switches[0] };
    panel.context.notify();
    panel.release();
    _ = try draw_once(&desk);
    // The other order was drawn and nobody has seen it yet.
    for ([_]platform.Input{
        .{ .pointer_entered = .{ .x = 5, .y = 5 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    }) |value| {
        state.apply(value);
        _ = view.input.?(view.context, .{ .time_ns = 0, .input = value, .state = &state });
    }
    try expect(desk.ui.store.read(desk.switches[0]).?.state.is_on);
    try expect(!desk.ui.store.read(desk.switches[1]).?.state.is_on);
    _ = hear(view.context, .main, .taken);
}

test "ui: a window that closes before its last frame is seen works when it opens again" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Switch, 2)},
        .limits = .{ .nodes = 16 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const first = try ui.store.create(Switch, .{});
    const second = try ui.store.create(Switch, .{});
    ui.show(first);
    ui.show_in(.of(1), second);
    const view = ui.view();
    // The first one ends with its app, and the same interface goes to another.
    for ([_]core.Entity(Switch){ first, second }, 0..) |shown, window| {
        for (0..10) |_| {
            var lease = ui.store.lease(shown).?;
            lease.value.state.is_on = !lease.value.state.is_on;
            lease.context.notify();
            lease.release();
            try draw_in(&ui, &app, .of(window));
            if (window == 0) {
                view.start.?(view.context, app.clipboard());
            } else _ = view.closed.?(view.context, .of(1));
        }
        try draw_in(&ui, &app, .of(window));
        _ = view.outcome.?(view.context, .of(window), .taken);
        const was_on = ui.store.read(shown).?.state.is_on;
        var state: platform.InputState = .{};
        for ([_]platform.Input{
            .{ .pointer_entered = .{ .x = 5, .y = 5 } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        }) |value| {
            state.apply(value);
            _ = view.input.?(view.context, .{
                .time_ns = 0,
                .input = value,
                .state = &state,
                .window = .of(window),
            });
        }
        try expect_equal(!was_on, ui.store.read(shown).?.state.is_on);
    }
}

/// Lit while its window is maximized.
const Lamp = struct {
    const Context = core.Context(Lamp);

    state: struct {} = .{},

    pub fn describe(_: *const Lamp, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .key = 1,
            .keys = &.{ .takes_focus = true },
            .style = .{ .width = .{ .points = 10 }, .height = .{ .points = 10 } },
            .fill = if (context.window_state().is_maximized) on else off,
        });
    }
};

/// Lit while its window is the active one, and as wide as half of it.
const Mirror = struct {
    const Context = core.Context(Mirror);

    state: struct {} = .{},

    pub fn describe(_: *const Mirror, context: *const Context, builder: *core.Builder) !void {
        const window = context.window_state();
        // The first element is always as wide as the window.
        try builder.open(.{ .style = .{ .direction = .row } });
        try builder.leaf(.{
            .key = 1,
            .style = .{
                .width = .{ .points = window.size[0] / 2 },
                .height = .{ .points = 10 },
            },
            .fill = if (window.is_active) on else off,
        });
        builder.close();
    }
};

test "ui: a view knows the size of its window, and whether the person writes in it" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Mirror, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Mirror, .{}));
    const view = ui.view();
    const Seen = struct { input: platform.Input, window: u8, is_lit: bool };
    for ([_]Seen{
        .{ .input = .focus_gained, .window = 0, .is_lit = true },
        .{ .input = .focus_lost, .window = 0, .is_lit = false },
        // Of another window, so nothing changes in this one.
        .{ .input = .focus_gained, .window = 1, .is_lit = false },
        .{ .input = .focus_gained, .window = 0, .is_lit = true },
    }) |seen| {
        var state: platform.InputState = .{ .focus_window = .of(seen.window) };
        state.apply(seen.input);
        _ = view.input.?(view.context, .{
            .time_ns = 0,
            .input = seen.input,
            .state = &state,
            .window = .of(seen.window),
        });
        try draw_in(&ui, &app, .main);
        _ = view.outcome.?(view.context, .main, .taken);
        const quad = app.content.now().primitives[0];
        try expect_equal(if (seen.is_lit) on else off, quad.color);
        try expect_equal(30, quad.bounds[2]);
    }
}

test "ui: with one view in two windows, each wish and each state is of the right one" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Lamp, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const lamp = try ui.store.create(Lamp, .{});
    ui.show(lamp);
    ui.show_in(.of(1), lamp);
    const view = ui.view();
    const state: platform.InputState = .{};
    // The second one is drawn first, so the last state that was drawn is the one of the first.
    for ([_]u8{ 1, 0 }) |window| {
        try draw_as(&ui, &app, .of(window), .{ .is_maximized = window == 0 });
        _ = view.outcome.?(view.context, .of(window), .taken);
    }
    const others = [_]*core.Frame{ ui.frame_of(.main), ui.frame_of(.of(1)) };
    for ([_]u8{ 0, 1, 0 }) |window| {
        for (others) |frame| frame.focus.current = null;
        ui.store.ask_focus(lamp, 1);
        _ = view.input.?(view.context, .{
            .time_ns = 0,
            .input = .{ .pointer_entered = .{ .x = 30, .y = 20 } },
            .state = &state,
            .window = .of(window),
        });
        for (others, 0..) |frame, index| {
            try expect_equal(index == window, frame.focus.current != null);
        }
    }

    // Laid out before it is drawn, as for a screen reader, and nothing changes after that.
    ui.store.notify(lamp);
    try expect(ui.lay_out(.of(1)));
    try expect_equal(true, ui.store.window_state.is_maximized);
    try draw_as(&ui, &app, .of(1), .{});
    try expect_equal(off, app.content.items()[0].color);
    _ = view.outcome.?(view.context, .of(1), .taken);

    // Used last, and closed: what was in it is looked for where it is now.
    _ = view.input.?(view.context, .{
        .time_ns = 0,
        .input = .{ .button_pressed = .left },
        .state = &state,
        .window = .of(1),
    });
    _ = view.closed.?(view.context, .of(1));
    try expect_equal(WindowIndex.main, ui.at);
    for (others) |frame| frame.focus.current = null;
    ui.store.ask_focus(lamp, 1);
    _ = view.closed.?(view.context, .of(1));
    try expect(ui.frame_of(.main).focus.current != null);
    try expect(ui.frame_of(.of(1)).focus.current == null);
}

/// Lit while somebody inside of it has the focus.
const Shade = struct {
    const Context = core.Context(Shade);

    state: struct { lamp: core.Entity(Lamp) },

    pub fn describe(shade: *const Shade, context: *const Context, builder: *core.Builder) !void {
        const focused = context.focus();
        const has_it = focused != null and std.meta.eql(focused.?.view, shade.state.lamp.view());
        try builder.open(.{ .fill = if (has_it) on else off });
        try builder.leaf(.{ .view = shade.state.lamp.view() });
        builder.close();
    }
};

test "ui: a view that reads the focus is described again when it moves inside of another" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Lamp, 1), .of(Shade, 1) },
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
    });
    defer ui.deinit(allocator);
    const lamp = try ui.store.create(Lamp, .{});
    ui.show(try ui.store.create(Shade, .{ .state = .{ .lamp = lamp } }));
    const view = ui.view();
    view.start.?(view.context, app.clipboard());
    const state: platform.InputState = .{};
    try draw_as(&ui, &app, .main, .{});
    _ = view.outcome.?(view.context, .main, .taken);
    try expect_equal(off, app.content.items()[0].color);
    // Asked by somebody else, and lost again. The lamp says nothing to who is around it.
    for ([_]bool{ true, false, true }) |has_focus| {
        if (has_focus) ui.store.ask_focus(lamp, 1) else ui.frame_of(.main).focus.current = null;
        const reaction = view.input.?(view.context, .{
            .time_ns = 0,
            .input = .{ .pointer_entered = .{ .x = 30, .y = 20 } },
            .state = &state,
            .window = .main,
        });
        try expect_equal(.changed, reaction);
        try draw_as(&ui, &app, .main, .{});
        _ = view.outcome.?(view.context, .main, .taken);
        try expect_equal(if (has_focus) on else off, app.content.items()[0].color);
    }
}

test "ui: a view reads the focus of the window that is drawn, and not of the one that is used" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Lamp, 2), .of(Shade, 1) },
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const lamp = try ui.store.create(Lamp, .{});
    const shade = try ui.store.create(Shade, .{ .state = .{ .lamp = lamp } });
    ui.show(shade);
    ui.show_in(.of(1), try ui.store.create(Lamp, .{}));
    const view = ui.view();
    view.start.?(view.context, app.clipboard());
    for ([_]WindowIndex{ .main, .of(1) }) |window| {
        try draw_as(&ui, &app, window, .{});
        _ = view.outcome.?(view.context, window, .taken);
    }
    ui.store.ask_focus(lamp, 1);
    // The mouse goes to the other window, where nobody has the focus.
    const state: platform.InputState = .{};
    for ([_]WindowIndex{ .main, .of(1) }) |window| _ = view.input.?(view.context, .{
        .time_ns = 0,
        .input = .{ .pointer_entered = .{ .x = 30, .y = 20 } },
        .state = &state,
        .window = window,
    });
    try expect(ui.frame_of(.main).focus.current != null);
    ui.store.notify(shade);
    try draw_as(&ui, &app, .main, .{});
    try expect_equal(on, app.content.items()[0].color);
}

/// Lit when it is wide, as it was laid out the last time.
const Wide = struct {
    const Context = core.Context(Wide);

    state: struct {} = .{},

    pub fn describe(_: *const Wide, context: *const Context, builder: *core.Builder) !void {
        const size = context.size_of(1) orelse [2]f32{ 0, 0 };
        try builder.leaf(.{
            .key = 1,
            .style = .{ .grow = 1, .height = .{ .points = 10 } },
            .on_click = context.on(.press),
            .fill = if (size[0] > 80) on else off,
        });
    }

    pub fn press(_: *Wide, _: *Context) void {}
};

test "ui: a view in two windows reads how large it is in the one that is drawn" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Wide, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const wide = try ui.store.create(Wide, .{});
    ui.show(wide);
    ui.show_in(.of(1), wide);
    const view = ui.view();
    view.start.?(view.context, app.clipboard());
    // The first one is the one that is handled all the time.
    for ([_]bool{ false, true }) |was_seen| {
        ui.store.notify(wide);
        for ([_]WindowIndex{ .main, .of(1) }, [_]u32{ 60, 120 }) |window, width| {
            app.content.now().clear();
            _ = try view.draw(view.context, .{
                .time_ns = 0,
                .geometry = .{ .size = .{ .width = width, .height = 30 }, .scale_120 = 120 },
                .glyphs = &app.target.glyphs,
                .window = window,
            }, app.content.now());
            _ = view.outcome.?(view.context, window, .taken);
            const is_lit = was_seen and width > 80;
            try expect_equal(if (is_lit) on else off, app.content.items()[0].color);
        }
    }
}

test "ui: a window that closes leaves nothing for the next one, apart from who hears of it" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Lamp, 1), .of(Switch, 1) },
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const lamp = try ui.store.create(Lamp, .{});
    const heard = try ui.store.create(Switch, .{});
    ui.show(heard);
    ui.show_in(.of(1), lamp);
    ui.hear_closed(.of(1), heard.on(.flip));
    const view = ui.view();
    try draw_as(&ui, &app, .of(1), .{ .is_maximized = true, .has_own_edges = true });
    const window = &ui.windows[1];
    window.now.title = .of("Colors");
    window.now.images_due_ns = 5;
    window.now.leaves_out = true;
    window.now.draws_too_much = true;
    window.now.float_count = 1;
    const state: platform.InputState = .{};
    _ = view.input.?(view.context, .{
        .time_ns = 0,
        .input = .focus_gained,
        .state = &state,
        .window = .of(1),
    });
    ui.gesture.grip = .{ .x = 1, .y = 1 };
    for (1..3) |times| {
        _ = view.closed.?(view.context, .of(1));
        const fresh: @TypeOf(window.now) = .{};
        inline for (comptime std.meta.fieldNames(@TypeOf(fresh))) |name| {
            // Nobody reads those that `float_count` does not count.
            if (comptime std.mem.eql(u8, name, "floats")) continue;
            try std.testing.expectEqualDeep(@field(fresh, name), @field(window.now, name));
        }
        try expect_equal(null, ui.gesture.grip);
        try expect_equal(null, view.timers.?.deadline(view.context));
        // Each time that one closes there.
        try expect_equal(times % 2 == 1, ui.store.read(heard).?.state.is_on);
    }
}

fn draw_in(ui: *Ui, app: *HeadlessApp, window: WindowIndex) !void {
    return draw_as(ui, app, window, .{});
}

fn draw_as(ui: *Ui, app: *HeadlessApp, window: WindowIndex, state: stdx.WindowState) !void {
    const view = ui.view();
    app.content.now().clear();
    _ = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = 60, .height = 30 },
            .scale_120 = 120,
            .state = state,
        },
        .glyphs = &app.target.glyphs,
        .window = window,
    }, app.content.now());
}

fn draw_once(desk: *Desk) !void {
    const view = desk.ui.view();
    desk.content.now().clear();
    _ = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{ .size = .{ .width = 60, .height = 30 }, .scale_120 = 120 },
        .glyphs = &desk.target.glyphs,
    }, desk.content.now());
}

test "ui: what is under the mouse has another fill, until the mouse goes away" {
    const Case = struct { last: [2]platform.Moment, colors: [2]scene.Color, frames: u32 };
    const cases = [_]Case{
        // The second move stays over the same one.
        .{ .last = .{ at(5, 5), at(6, 5) }, .colors = .{ hovered, off }, .frames = 2 },
        .{ .last = .{ at(15, 5), at(15, 6) }, .colors = .{ off, hovered }, .frames = 2 },
        .{ .last = .{ at(15, 5), input(.pointer_left) }, .colors = .{ off, off }, .frames = 3 },
    };
    for (cases) |case| {
        var desk: Desk = try .init();
        defer desk.deinit();
        for (desk.switches) |each| {
            var lease = desk.ui.store.lease(each).?;
            defer lease.release();
            lease.value.state.hears = true;
        }
        // The mouse enters where there is nothing.
        const far = input(.{ .pointer_entered = .{ .x = 50, .y = 25 } });
        try desk.run(&(quiet ++ .{far} ++ quiet ++ case.last ++ quiet));
        for (desk.target.items(), case.colors) |primitive, color| {
            try expect_equal(color, primitive.color);
        }
        try expect_equal(case.frames, desk.window.commit_count);
    }
}

test "ui: what is held has another fill, only while the mouse is over it" {
    const Case = struct { last: []const platform.Moment, colors: [2]scene.Color };
    const cases = [_]Case{
        .{ .last = &.{ at(5, 5), press }, .colors = .{ held, off } },
        .{ .last = &.{ at(5, 5), press, at(6, 6) }, .colors = .{ held, off } },
        // Away from it, over another one, and back.
        .{ .last = &.{ at(5, 5), press, at(50, 25) }, .colors = .{ off, off } },
        .{ .last = &.{ at(5, 5), press, at(15, 5) }, .colors = .{ off, hovered } },
        .{ .last = &.{ at(5, 5), press, at(15, 5), at(5, 5) }, .colors = .{ held, off } },
        // Let go somewhere else, which is no click, and then over it again.
        .{
            .last = &.{ at(5, 5), press, at(50, 25), release, at(5, 5) },
            .colors = .{ hovered, off },
        },
        .{ .last = &.{ at(5, 5), press, release }, .colors = .{ hovered, off } },
        .{ .last = &.{ at(5, 5), press, input(.pointer_left) }, .colors = .{ off, off } },
        // It went down where there is nothing.
        .{ .last = &.{ at(50, 25), press, at(5, 5) }, .colors = .{ hovered, off } },
    };
    for (cases) |case| {
        var desk: Desk = try .init();
        defer desk.deinit();
        for (desk.switches) |each| {
            var lease = desk.ui.store.lease(each).?;
            defer lease.release();
            lease.value.state.hears = true;
            lease.value.state.shows_press = true;
        }
        const far = input(.{ .pointer_entered = .{ .x = 50, .y = 25 } });
        var script: std.ArrayList(platform.Moment) = .empty;
        defer script.deinit(std.testing.allocator);
        const allocator = std.testing.allocator;
        try script.appendSlice(allocator, &(quiet ++ .{far} ++ quiet));
        for (case.last) |moment| try script.appendSlice(allocator, &(.{moment} ++ quiet));
        try desk.run(script.items);
        for (desk.target.items(), case.colors) |primitive, color| {
            try expect_equal(color, primitive.color);
        }
    }
}

test "ui: a border may change alone under the mouse" {
    for ([_]bool{ true, false }) |is_over| {
        var desk: Desk = try .init();
        defer desk.deinit();
        var lease = desk.ui.store.lease(desk.switches[0]).?;
        lease.value.state.has_border = true;
        lease.release();
        const far = input(.{ .pointer_entered = .{ .x = 50, .y = 25 } });
        const last = if (is_over) at(6, 5) else at(15, 5);
        try desk.run(&(quiet ++ .{far} ++ quiet ++ .{ at(5, 5), last } ++ quiet));
        const primitive = desk.target.items()[0];
        try expect_equal(off, primitive.color);
        try expect_equal(if (is_over) hovered else off, primitive.border_color);
    }
}

test "ui: the pointer takes the shape of what is under it, and nothing is drawn for it" {
    const Case = struct { last: [2]platform.Moment, shape: stdx.PointerShape, changes: u32 };
    const cases = [_]Case{
        // The second move stays over the same one, so the shape is asked for once.
        .{ .last = .{ at(5, 5), at(6, 5) }, .shape = .pointer, .changes = 1 },
        .{ .last = .{ at(5, 5), at(15, 5) }, .shape = .text, .changes = 2 },
        .{ .last = .{ at(15, 5), at(50, 25) }, .shape = .default, .changes = 2 },
        .{ .last = .{ at(5, 5), input(.pointer_left) }, .shape = .default, .changes = 2 },
    };
    for (cases) |case| {
        var desk: Desk = try .init();
        defer desk.deinit();
        const shapes = [_]stdx.PointerShape{ .pointer, .text };
        for (desk.switches, shapes) |each, shape| {
            var lease = desk.ui.store.lease(each).?;
            defer lease.release();
            lease.value.state.shape = shape;
        }
        const far = input(.{ .pointer_entered = .{ .x = 50, .y = 25 } });
        try desk.run(&(quiet ++ .{far} ++ quiet ++ case.last ++ quiet));
        try expect_equal(case.shape, desk.window.pointer_shape);
        try expect_equal(case.changes, desk.window.pointer_changes);
        // A shape is not a fill: only the first frame was drawn.
        try expect_equal(1, desk.window.commit_count);
    }
}

test "ui: what nobody uses yet is reserved and not written" {
    // Only with the checks of Zig what is reserved and not written holds a byte that says so.
    if (!std.debug.runtime_safety) return;
    // The system gives a page when somebody writes in it, so this is what large limits cost.
    const gpa = std.testing.allocator;
    const memory = try gpa.alloc(u8, 512 << 20);
    defer gpa.free(memory);
    var fixed: std.heap.FixedBufferAllocator = .init(memory);
    var ui: Ui = try .init(fixed.allocator(), .{
        .entities = &.{.of(Switch, 1)},
        .limits = .{
            .nodes = 100_000,
            .views = 10_000,
            .descriptions = 100_000,
            .texts = 50_000,
            .glyphs = 1_600_000,
            .blocks = 50_000,
        },
    });
    defer ui.deinit(fixed.allocator());
    var written: usize = 0;
    for (memory[0..fixed.end_index]) |byte| written += @intFromBool(byte != 0xaa);
    try expect(fixed.end_index > 100 << 20);
    try expect(written < 2 << 20);
}

test "ui: every failed allocation of init is reported and leaks nothing" {
    const attempt = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var ui: Ui = try .init(allocator, .{
                .entities = &.{.of(Switch, 1)},
                .limits = .{ .nodes = 32, .texts = 8, .glyphs = 256, .text_size = 256 },
                .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
                .inspector = .{},
            });
            ui.deinit(allocator);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, attempt.run, .{});
}

test "ui: closing the window that the inspector stopped in the past lets the app go on" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{ .windows = 2 });
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Lamp, 1), .of(Counter, 1) },
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .windows = 2,
        .inspector = .{},
    });
    defer ui.deinit(allocator);
    const counter = try ui.store.create(Counter, .{});
    ui.show(counter);
    ui.show_in(.of(1), try ui.store.create(Lamp, .{}));
    _ = try ui.store.timers.every(counter.on(.tick), 10);
    // Each half ends at a time that the timers reach only if the app is not stopped.
    try app.run(ui.view(), &.{
        .{ .time_ns = 1, .window = .of(1), .event = .{ .input = .focus_gained } },
        .{ .time_ns = 2, .event = .{ .input = key("ctrl+shift+i") } },
        .{ .time_ns = 3, .event = .{ .input = .{ .key_released = @fromBackingInt(31) } } },
        .{ .time_ns = 4, .event = .{ .input = key("t") } },
        .{ .time_ns = 5, .event = .{ .input = .{ .key_released = @fromBackingInt(31) } } },
        .{ .time_ns = 60 },
    });
    try expect(ui.inspector.?.is_in_the_past());
    try expect_equal(WindowIndex.of(1), ui.inspector.?.window);
    try expect_equal(0, ui.store.read(counter).?.state.count);
    try app.run(ui.view(), &.{
        .{ .time_ns = 61, .window = .of(1), .event = .close_requested },
        .{ .time_ns = 62 },
        .{ .time_ns = 150 },
        .{ .time_ns = 151 },
    });
    try expect(!ui.inspector.?.is_in_the_past());
    try expect_equal(null, ui.inspector.?.window);
    try expect(ui.store.read(counter).?.state.count > 0);
}

test "ui: the inspector goes back in every window, and leaves each one as it was" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{ .windows = 2 });
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Counter, 2)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .windows = 2,
        .inspector = .{},
    });
    defer ui.deinit(allocator);
    const counter = try ui.store.create(Counter, .{});
    ui.show(try ui.store.create(Counter, .{}));
    ui.show_in(.of(1), counter);
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
    const hears = struct {
        /// Which windows have to be painted, or null when it was for the app. Then they are.
        fn hears(
            seen: *HeadlessApp,
            asked: *Ui,
            window: WindowIndex,
            said: platform.Input,
        ) !?loop_zig.WindowSet {
            const state: platform.InputState = .{ .pointer = .{ .x = 5, .y = 5 } };
            asked.turn_to(window);
            const event: InputEvent = .{
                .time_ns = 3,
                .input = said,
                .state = &state,
                .window = window,
            };
            _ = asked.inspector_hears(event) orelse return null;
            const windows = asked.changed_windows;
            const start_ns = seen.queue.time_last_ns;
            try seen.run(asked.view(), &.{
                .{ .time_ns = start_ns + 1 }, .{ .time_ns = start_ns + 2 },
            });
            return windows;
        }
    }.hears;
    _ = ui.store.dispatch(counter.on(.tick));
    try app.run(ui.view(), &.{ .{ .time_ns = 3 }, .{ .time_ns = 4 } });
    const click: platform.Input = .{ .button_pressed = .left };
    try expect_equal(0b01, (try hears(&app, &ui, .main, key("ctrl+shift+i"))).?);
    try expect_equal(null, (try hears(&app, &ui, .of(1), click)));
    try expect((try hears(&app, &ui, .main, key("t"))) != null);
    try expect(ui.is_stopped());
    // What changed is in the other one, and it shows the moment before that.
    try expect_equal(0b11, (try hears(&app, &ui, .main, key("left"))).?);
    // The other window is of the same moment, so what is pressed there is not for the app.
    try expect((try hears(&app, &ui, .of(1), click)) != null);
    try expect_equal(0b11, (try hears(&app, &ui, .main, key("ctrl+shift+i"))).?);
    // It is turned off from another window, and the one that had it is painted without it.
    try expect_equal(0b01, (try hears(&app, &ui, .main, key("ctrl+shift+i"))).?);
    try expect_equal(0b11, (try hears(&app, &ui, .of(1), key("ctrl+shift+i"))).?);
    try expect_equal(null, (try hears(&app, &ui, .of(1), click)));
}

test "ui: an app with something to say about it closes its windows itself" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{ .windows = 2 });
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Careful, 2), .of(Counter, 1) },
        .limits = .{ .nodes = 16 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const first = try ui.store.create(Careful, .{ .state = .{ .window = .main } });
    const other = try ui.store.create(Careful, .{ .state = .{ .window = .of(1) } });
    const counter = try ui.store.create(Counter, .{});
    ui.show(first);
    ui.show_in(.of(1), other);
    // Only the first window may keep the session of the person from ending.
    const view = ui.view();
    ui.hear_close(.of(1), other.on(.decide));
    try std.testing.expect(!view.hears_close.?(view.context));
    ui.hear_close(.main, first.on(.decide));
    try std.testing.expect(view.hears_close.?(view.context));
    ui.hear_closed(.of(1), counter.on(.tick));
    _ = try ui.store.timers.every(counter.on(.tick), 100);
    // The first time each one says no.
    try app.run(ui.view(), &.{
        .{ .time_ns = 1, .window = .of(1), .event = .close_requested },
        .{ .time_ns = 2, .event = .close_requested },
        .{ .time_ns = 3, .window = .of(1), .event = .close_requested },
        .{ .time_ns = 150 },
        .{ .time_ns = 151, .event = .close_requested },
        .{ .time_ns = 250 },
        .{ .time_ns = 251 },
    });
    try expect_equal(2, ui.store.read(first).?.state.asked_count);
    try expect_equal(2, ui.store.read(other).?.state.asked_count);
    // The one that the app closed is not told as closed, and nothing ran after the first one.
    try expect_equal(1, ui.store.read(counter).?.state.count);
    // Each one said once that it stays, and not when it closed.
    try expect_equal([2]u32{ 1, 1 }, app.kept_windows[0..2].*);
}

/// It closes only when it is asked for the second time.
const Careful = struct {
    const Context = core.Context(Careful);

    state: struct { window: WindowIndex, asked_count: u32 = 0 },

    pub fn decide(careful: *Careful, context: *Context) void {
        careful.state.asked_count += 1;
        const window = careful.state.window;
        if (careful.state.asked_count == 2) context.close_window(window) else {
            context.keep_window(window);
        }
    }

    pub fn describe(_: *const Careful, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

const Counter = struct {
    const Context = core.Context(Counter);

    state: struct { count: u32 = 0 } = .{},

    pub fn tick(counter: *Counter, _: *Context) void {
        counter.state.count += 1;
    }

    pub fn describe(_: *const Counter, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

/// Two lists side by side, as two versions of a file.
const Two = struct {
    const Context = core.Context(Two);

    state: struct { row: u32 = 500 } = .{},

    pub fn show_both(two: *Two, context: *Context) void {
        two.state.row -= 100;
        context.reveal_row(1, 7);
        for ([_]u32{ 1, 2 }) |list| context.reveal_row(list, two.state.row * list);
    }

    pub fn describe(_: *const Two, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .row, .height = .{ .points = 100 } } });
        for ([_]u64{ 1, 2 }) |list| {
            const rows = try builder.open_rows(.{
                .key = list,
                .style = .{ .grow = 1, .basis = .{ .points = 0 }, .min_height = .{ .points = 0 } },
                .scroll = &.{},
            }, .{ .count = 1_000, .row_height = 20 });
            for (rows.first..rows.end) |row| try builder.leaf(.{
                .key = list * 10_000 + row,
                .style = .{ .height = .{ .points = 20 } },
            });
            builder.close();
        }
        builder.close();
    }
};

test "ui: two lists show their rows when both are asked at once, also before they are there" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 200, .height = 100 } });
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Two, 1)},
        .limits = .{ .nodes = 64, .keys = 32, .scrolls = 2 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    const two = try ui.store.create(Two, .{});
    ui.show(two);
    ui.store.reveal_row(two, 1, 300);
    ui.store.reveal_row(two, 2, 600);
    _ = try ui.store.timers.after(two.on(.show_both), 50);
    // The last row that is seen ends at the bottom of its list, which is 100 points tall. Going
    // back, the row is at the top.
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
    try expect_offsets(&ui, two, .{ 301 * 20 - 100, 601 * 20 - 100 });
    const ms = std.time.ns_per_ms;
    try app.run(ui.view(), &.{ .{ .time_ns = 60 * ms }, .{ .time_ns = 80 * ms } });
    try expect_offsets(&ui, two, .{ 401 * 20 - 100, 801 * 20 - 100 });
}

fn expect_offsets(ui: *Ui, two: core.Entity(Two), wanted: [2]f64) !void {
    for (wanted, [_]u64{ 1, 2 }) |offset, list| {
        const id: core.ElementId = .{ .view = two.handle, .key = list };
        try expect_equal(offset, ui.frame_of(.main).tree.scrolls.find(id).?.down.offset);
    }
}

/// A chat that loads older messages and goes to one of them, all in one function.
const History = struct {
    const Context = core.Context(History);
    const list_key = 1;
    const height = 25;

    state: struct { first: i64 = 0, count: u32 = 100, row: u32 },

    pub fn go(history: *History, context: *Context) void {
        // In any order: what counts is what there is when the function ends.
        context.reveal_row(list_key, history.state.row);
        history.state.first -= 50;
        history.state.count += 50;
        context.notify();
    }

    pub fn describe(history: *const History, _: *const Context, builder: *core.Builder) !void {
        const state = &history.state;
        const rows = try builder.open_measured_rows(.{
            .key = list_key,
            .style = .{ .height = .{ .points = 100 } },
            .scroll = &.{},
        }, .{ .count = state.count, .least_height = height, .numbered_from = state.first });
        for (rows.first..rows.end) |_| {
            try builder.leaf(.{ .style = .{ .height = .{ .points = height } } });
        }
        builder.close();
    }
};

test "ui: a function loads older rows and shows the one that it asks for" {
    const allocator = std.testing.allocator;
    // The first row that is seen after it, among the ones that there are then.
    for ([_][2]u32{ .{ 0, 0 }, .{ 10, 10 }, .{ 49, 49 }, .{ 109, 107 }, .{ 120, 117 } }) |case| {
        var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 200, .height = 100 } });
        defer app.deinit(allocator);
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(History, 1)},
            .limits = .{ .nodes = 64, .keys = 8, .scrolls = 1 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        defer ui.deinit(allocator);
        const history = try ui.store.create(History, .{ .state = .{ .row = case[0] } });
        ui.show(history);
        const id: core.ElementId = .{ .view = history.handle, .key = History.list_key };
        // Also before the list is there.
        ui.store.reveal_row(history, History.list_key, 60);
        _ = try ui.store.timers.after(history.on(.go), 50);
        const ms = std.time.ns_per_ms;
        try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 }, .{ .time_ns = 3 } });
        try expect_equal(57, ui.frame_of(.main).row_place(id).?.number);
        try app.run(ui.view(), &.{ .{ .time_ns = 60 * ms }, .{ .time_ns = 80 * ms } });
        const place = ui.frame_of(.main).row_place(id).?;
        try expect_equal(@as(i64, case[1]) - 50, place.number);
        try expect_equal(0, place.hidden);
    }
}

/// Opens the second window, and may try again each time that it hears that there is none.
const Door = struct {
    const Context = core.Context(Door);

    state: struct {
        lamp: core.Entity(Lamp),
        is_open: bool = false,
        insists: bool = false,
        told_count: u32 = 0,
    },

    fn asked(title: [:0]const u8) core.WindowAsked {
        return .{ .title = title, .size = .{ .width = 60, .height = 30 } };
    }

    pub fn open(door: *Door, context: *Context) void {
        door.state.is_open = true;
        context.open_window(.of(1), door.state.lamp, asked("Lamp"));
    }

    pub fn open_itself(_: *Door, context: *Context) void {
        context.open_window(.of(1), context.entity, asked("Door"));
    }

    pub fn closed(door: *Door, context: *Context) void {
        door.state.is_open = false;
        door.state.told_count += 1;
        if (door.state.insists) door.open(context);
    }

    pub fn describe(_: *const Door, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

/// A desktop that opens a window, or says why not.
const Opening = struct {
    failure: ?loop_zig.OpenError = null,
    count: u32 = 0,
    asked: ?loop_zig.WindowOptions = null,

    fn opener(opening: *Opening) loop_zig.Opener {
        return .{
            .context = opening,
            .open = &open,
            .close = &close,
            .control = &control,
            .raise = &raise,
            .name = &name,
        };
    }

    fn open(
        context: *anyopaque,
        _: WindowIndex,
        options: loop_zig.WindowOptions,
    ) loop_zig.OpenError!void {
        const opening: *Opening = @ptrCast(@alignCast(context));
        opening.count += 1;
        opening.asked = options;
        if (opening.failure) |failure| return failure;
    }

    fn close(_: *anyopaque, _: WindowIndex) void {}
    fn control(_: *anyopaque, _: WindowIndex, _: stdx.WindowCommand) void {}
    fn raise(_: *anyopaque, _: WindowIndex, _: [:0]const u8) void {}
    fn name(_: *anyopaque, _: WindowIndex) []const u8 {
        return "";
    }
};

test "ui: the app hears that a window did not open, and one that is open keeps its content" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Lamp, 1), .of(Door, 1) },
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const lamp = try ui.store.create(Lamp, .{});
    const door = try ui.store.create(Door, .{ .state = .{ .lamp = lamp } });
    ui.show(door);
    ui.hear_closed(.of(1), door.on(.closed));
    const view = ui.view();
    var opening: Opening = .{ .failure = error.OpenFailed };
    view.windows.?(view.context, opening.opener());
    const state: platform.InputState = .{};
    const still: InputEvent = .{ .time_ns = 0, .input = .pointer_left, .state = &state };
    const window = &ui.windows[1];

    _ = ui.store.dispatch(door.on(.open));
    _ = view.input.?(view.context, still);
    try expect_equal(1, opening.count);
    try expect_equal(false, ui.store.read(door).?.state.is_open);
    try expect_equal(1, ui.store.read(door).?.state.told_count);
    try expect_equal(null, window.frame.root);
    try std.testing.expectEqualStrings("", window.now.title.slice());

    // One that asks again at once does not keep the app from going on.
    {
        var lease = ui.store.lease(door).?;
        defer lease.release();
        lease.value.state.insists = true;
    }
    _ = ui.store.dispatch(door.on(.open));
    _ = view.input.?(view.context, still);
    try expect(opening.count > 2 and opening.count < 20);

    // Now it opens, which is what the last one asked for.
    opening = .{};
    _ = view.input.?(view.context, still);
    try expect_equal(1, opening.count);
    try expect_equal(true, ui.store.read(door).?.state.is_open);
    try expect_equal(lamp.handle, window.frame.root.?);
    const told_count = ui.store.read(door).?.state.told_count;

    // It is open already: nobody closed it, and it shows what it did.
    opening.failure = error.WindowOpen;
    _ = ui.store.dispatch(door.on(.open_itself));
    _ = view.input.?(view.context, still);
    try expect_equal(2, opening.count);
    try expect_equal(lamp.handle, window.frame.root.?);
    try std.testing.expectEqualStrings("Lamp", window.now.title.slice());
    try expect_equal(told_count, ui.store.read(door).?.state.told_count);
}

/// Opens a panel that has nothing as it is by itself.
const Tray = struct {
    const Context = core.Context(Tray);

    state: struct {} = .{},

    const wanted: core.WindowAsked = .{
        .title = "Panel",
        .size = .{ .width = 60, .height = 30 },
        .is_dialog = true,
        .title_bar = .app,
        .size_min = .{ .width = 20, .height = 10 },
        .takes_input = false,
        .background = .transparent,
        .backdrop = .clear,
        .display = 2,
        .linux = .{ .layer = .{ .size = .{ .width = 0, .height = 40 } } },
    };

    pub fn open(_: *Tray, context: *Context) void {
        context.open_window(.of(1), context.entity, wanted);
    }

    pub fn describe(_: *const Tray, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

test "ui: all that is asked of a window arrives, also a panel that is clear by itself" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Tray, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const tray = try ui.store.create(Tray, .{});
    ui.show(tray);
    const view = ui.view();
    var opening: Opening = .{};
    view.windows.?(view.context, opening.opener());
    const state: platform.InputState = .{};
    _ = ui.store.dispatch(tray.on(.open));
    _ = view.input.?(view.context, .{ .time_ns = 0, .input = .pointer_left, .state = &state });
    const asked = opening.asked.?;
    const wanted = Tray.wanted;
    try expect_equal(wanted.size, asked.size);
    try expect_equal(true, asked.dialog);
    try expect_equal(.app, asked.title_bar);
    try expect_equal(wanted.size_min, asked.size_min);
    try expect_equal(false, asked.takes_input);
    try std.testing.expectEqualDeep(wanted.linux.layer, asked.layer);
    try expect_equal(wanted.background, asked.background);
    try expect_equal(.clear, asked.backdrop.?);
    try expect_equal(2, asked.display.?);
}

test "ui: a window of the app before is not on the screen of the next one" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Lamp, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const lamp = try ui.store.create(Lamp, .{});
    ui.show(lamp);
    ui.show_in(.of(1), lamp);
    for ([_]u8{ 1, 0 }) |open_count| {
        var app: HeadlessApp = try .init(allocator, .{ .windows = 2, .open_at_start = open_count });
        defer app.deinit(allocator);
        try app.run(ui.view(), &.{
            .{ .time_ns = 1 },
            .{ .time_ns = 2, .event = .{ .input = .focus_gained } },
            .{ .time_ns = 3 },
        });
        try expect_equal(true, ui.windows[0].now.is_shown);
        try expect_equal(open_count == 1, ui.windows[1].now.is_shown);
        // It is described from the start for the next app, and the first one has the focus.
        try expect_equal(WindowIndex.main, ui.active.?);
    }
}

/// A window with a field and a list, which is opened by something that wants one of both at once.
const Form = struct {
    const Context = core.Context(Form);
    const field_key = 7;
    const list_key = 8;

    state: struct {} = .{},

    fn open(_: *Form, context: *Context) void {
        context.open_window(.of(1), context.entity, Door.asked("Form"));
    }

    fn want(_: *Form, context: *Context) void {
        context.ask_focus(field_key);
        context.scroll_to(list_key, .{ 0, 40 });
    }

    pub fn open_first(form: *Form, context: *Context) void {
        form.open(context);
        form.want(context);
    }

    pub fn open_last(form: *Form, context: *Context) void {
        form.want(context);
        form.open(context);
    }

    pub fn describe(_: *const Form, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column } });
        try builder.leaf(.{
            .key = field_key,
            .style = .{ .height = .{ .points = 10 } },
            .on_click = context.on(.open_first),
            .keys = &.{ .takes_focus = true },
        });
        try builder.open(.{
            .key = list_key,
            .style = .{ .direction = .column, .height = .{ .points = 10 } },
            .scroll = &.{},
        });
        try builder.leaf(.{ .style = .{ .height = .{ .points = 100 }, .shrink = 0 } });
        builder.close();
        builder.close();
    }
};

test "ui: a window that opens has the focus and the place that were asked for with it" {
    const allocator = std.testing.allocator;
    for ([_]std.meta.DeclEnum(Form){ .open_first, .open_last }) |order| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Form, 1), .of(Lamp, 1) },
            .limits = .{ .nodes = 16, .keys = 4, .scrolls = 2 },
            .fonts = null,
            .windows = 2,
        });
        defer ui.deinit(allocator);
        const form = try ui.store.create(Form, .{});
        ui.show(try ui.store.create(Lamp, .{}));
        var app: HeadlessApp = try .init(allocator, .{ .windows = 2, .open_at_start = 0 });
        defer app.deinit(allocator);
        _ = try ui.store.timers.after(switch (order) {
            .open_first => form.on(.open_first),
            else => form.on(.open_last),
        }, 5);
        const ms = std.time.ns_per_ms;
        try app.run(ui.view(), &.{
            .{ .time_ns = 1 },        .{ .time_ns = 10 },
            .{ .time_ns = 40 * ms },  .{ .time_ns = 80 * ms },
            .{ .time_ns = 120 * ms }, .{ .time_ns = 160 * ms },
        });
        const frame = ui.frame_of(.of(1));
        const field: core.ElementId = .{ .view = form.handle, .key = Form.field_key };
        try expect_equal(field, frame.focus.current.?);
        const list: core.ElementId = .{ .view = form.handle, .key = Form.list_key };
        try expect_equal(40, frame.tree.scrolls.find(list).?.distance().?[1]);
        try expect_equal(null, ui.frame_of(.main).focus.current);
    }
}

/// Gives its window an icon that is gone when the function returns.
const Dressed = struct {
    const Context = core.Context(Dressed);

    state: struct { pixels: [64]u8 = @splat(0), name: [8:0]u8 = @splat(0) } = .{},

    pub fn wear_pixels(dressed: *Dressed, context: *Context) void {
        const pixels = &dressed.state.pixels;
        @memset(pixels, 200);
        context.ask_window(.{ .icon = .{ .pixels = .{ .side = 4, .bytes = pixels } } });
        @memset(pixels, 7);
    }

    pub fn wear_name(dressed: *Dressed, context: *Context) void {
        const name = &dressed.state.name;
        name[0..6].* = "folder".*;
        context.ask_window(.{ .icon = .{ .name = name[0..6 :0] } });
        @memset(name, 'x');
    }

    /// The window that is being answered cannot close while its function runs.
    pub fn leave(dressed: *Dressed, context: *Context) void {
        context.close_window(.main);
        dressed.wear_pixels(context);
    }

    pub fn describe(_: *const Dressed, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

/// Copies the icon when it hears of it, as every desktop does.
const Wardrobe = struct {
    pixel: u8 = 0,
    name: stdx.WindowTitle = .{},
    count: u32 = 0,

    fn opener(wardrobe: *Wardrobe) loop_zig.Opener {
        var result = Opening.opener(undefined);
        result.context = wardrobe;
        result.control = &control;
        return result;
    }

    fn control(context: *anyopaque, _: WindowIndex, command: stdx.WindowCommand) void {
        const wardrobe: *Wardrobe = @ptrCast(@alignCast(context));
        wardrobe.count += 1;
        switch (command.icon) {
            .pixels => |pixels| wardrobe.pixel = pixels.bytes[0],
            .name => |name| wardrobe.name = .of(name),
            .app => {},
        }
    }
};

test "ui: an icon arrives whole although the function that made it ended" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Dressed, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
    });
    defer ui.deinit(allocator);
    const dressed = try ui.store.create(Dressed, .{});
    ui.show(dressed);
    const view = ui.view();
    var wardrobe: Wardrobe = .{};
    view.windows.?(view.context, wardrobe.opener());
    const state: platform.InputState = .{};
    const still: InputEvent = .{ .time_ns = 0, .input = .pointer_left, .state = &state };
    _ = ui.store.dispatch(dressed.on(.wear_pixels));
    _ = ui.store.dispatch(dressed.on(.wear_name));
    _ = view.input.?(view.context, still);
    try expect_equal(2, wardrobe.count);
    try expect_equal(200, wardrobe.pixel);
    try std.testing.expectEqualStrings("folder", wardrobe.name.slice());
    // It has no icon, and nobody reads what is gone.
    _ = ui.store.dispatch(dressed.on(.leave));
    _ = view.input.?(view.context, still);
    try expect_equal(2, wardrobe.count);
}

test "ui: an app that ended with a frame on its way can be painted into an image" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Lamp, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = null,
    });
    defer ui.deinit(allocator);
    const lamp = try ui.store.create(Lamp, .{});
    ui.show(lamp);
    const view = ui.view();
    view.start.?(view.context, app.clipboard());
    view.runs.?(view.context, true);
    try draw_as(&ui, &app, .main, .{});
    // It closes, and nobody says what became of that frame.
    view.runs.?(view.context, false);
    ui.store.notify(lamp);
    try std.testing.expect(!view.is_in_window.?(view.context));
    try draw_as(&ui, &app, .main, .{});
    _ = view.outcome.?(view.context, .main, .taken);
    try expect_equal(null, ui.window_at(.main).now.on_its_way);
    try std.testing.expect(ui.opener == null);
}

const Red = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Red, _: *const core.Context(Red), builder: *core.Builder) !void {
        try builder.leaf(.{
            .style = .{ .grow = 1, .height = .{ .points = 50 } },
            .fill = on,
        });
    }
};

test "ui: the inspector appears over a window that is still, and goes away" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Red, 1)},
        .limits = .{ .nodes = 16, .keys = 4 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .inspector = .{},
    });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Red, .{}));
    try app.run(ui.view(), &.{
        .{ .time_ns = 3, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 4 },
        .{ .time_ns = 5, .event = .{ .input = key("ctrl+shift+i") } },
        .{ .time_ns = 6 },
        .{ .time_ns = 7 },
        .{ .time_ns = 8 },
    });
    try expect(ui.inspector.?.window != null);
    try expect(app.target.items().len > 1);
    try app.run(ui.view(), &.{
        .{ .time_ns = 13, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 14 },
        .{ .time_ns = 15, .event = .{ .input = key("ctrl+shift+i") } },
        .{ .time_ns = 16 },
        .{ .time_ns = 17 },
    });
    try expect(ui.inspector.?.window == null);
    try expect_equal(1, app.target.items().len);
}

/// Its second click does something else, and nothing on the screen says so.
const Steps = struct {
    const Context = core.Context(Steps);

    state: struct { firsts: u32 = 0, seconds: u32 = 0 } = .{},

    pub fn first(steps: *Steps, context: *Context) void {
        steps.state.firsts += 1;
        context.notify();
    }

    pub fn second(steps: *Steps, context: *Context) void {
        steps.state.seconds += 1;
        context.notify();
    }

    pub fn describe(steps: *const Steps, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 10 }, .height = .{ .points = 10 } },
            .fill = on,
            .on_click = if (steps.state.firsts == 0) context.on(.first) else context.on(.second),
        });
    }
};

test "ui: a recording is done again as it was, also when a frame changed nothing" {
    const allocator = std.testing.allocator;
    const Recording = @import("recording.zig").Recording;
    const Loaded = @import("recording.zig").Loaded;
    var recording: Recording = try .init(allocator, 4_096);
    defer recording.deinit(allocator);
    var said: [2][2]u32 = undefined;
    for (&said, 0..) |*counts, round| {
        var app: HeadlessApp = try .init(allocator, .{});
        defer app.deinit(allocator);
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Steps, 1)},
            .limits = .{ .nodes = 16 },
            .fonts = null,
        });
        defer ui.deinit(allocator);
        const steps = try ui.store.create(Steps, .{});
        ui.show(steps);
        if (round == 0) {
            app.recording = &recording;
            try app.run(ui.view(), &.{
                .{ .time_ns = 1 },
                .{ .time_ns = 2, .event = .{
                    .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } },
                } },
                .{ .time_ns = 3, .event = .{ .input = .{ .button_pressed = .left } } },
                .{ .time_ns = 4, .event = .{ .input = .{ .button_released = .left } } },
                .{ .time_ns = 5 },
                .{ .time_ns = 6, .event = .{ .input = .{ .button_pressed = .left } } },
                .{ .time_ns = 7, .event = .{ .input = .{ .button_released = .left } } },
                .{ .time_ns = 8 },
            });
        } else try app.replay(ui.view(), try Loaded.load(recording.contents()));
        const state = ui.store.read(steps).?.state;
        counts.* = .{ state.firsts, state.seconds };
    }
    try expect_equal([2]u32{ 1, 1 }, said[0]);
    try expect_equal(said[0], said[1]);
}
