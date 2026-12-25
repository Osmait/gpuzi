//! A finger on a window: on something that is pressed, on something that scrolls, and on a slider.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const platform = @import("platform");
const scene = @import("scene");
const files = @import("test_fonts");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const list_key = 1;
const bar_key = 3;

/// A slider 20 high over a list of 80, where all of it is one box of 400 that counts its clicks.
const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        slider: core.Entity(elements.Slider),
        clicks: u32 = 0,
        /// What the bar of the bottom heard.
        dragged: [8]core.Dragged = undefined,
        dragged_count: u32 = 0,
        opened: u32 = 0,
    },

    pub fn click(page: *Page, _: *Context) void {
        page.state.clicks += 1;
    }

    pub fn open(page: *Page, _: *Context) void {
        page.state.opened += 1;
    }

    pub fn drag(page: *Page, _: *Context, dragged: core.Dragged) void {
        page.state.dragged[page.state.dragged_count] = dragged;
        page.state.dragged_count += 1;
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .height = .{ .percent = 100 } } });
        try builder.open(.{ .style = .{ .height = .{ .points = 20 }, .shrink = 0 } });
        try builder.leaf(.{ .view = page.state.slider.view() });
        builder.close();
        try builder.open(.{
            .key = list_key,
            .style = .{ .height = .{ .points = 80 } },
            .scroll = &.{},
        });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .height = .{ .points = 400 }, .shrink = 0 },
            .hovered_fill = .{ .red = 255, .green = 0, .blue = 0 },
            .on_click = context.on(.click),
        });
        builder.close();
        // As a slider in a row of a list that opens something.
        try builder.open(.{ .style = .{ .shrink = 0 }, .on_click = context.on(.open) });
        try builder.leaf(.{
            .key = bar_key,
            .style = .{ .height = .{ .points = 20 } },
            .fill = .{ .red = 0, .green = 0, .blue = 255 },
            .keys = &.{ .on_drag = context.on(.drag) },
        });
        builder.close();
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(elements.Slider, 1) },
            .limits = .{ .nodes = 32, .keys = 4, .scrolls = 1 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            .inspector = .{},
        });
        errdefer ui.deinit(allocator);
        const slider = try ui.store.create(elements.Slider, .{
            .state = .{ .value = 0, .min = 0, .max = 100, .step = 1 },
            .data = .{ .name = "Level", .width = 100 },
        });
        const page = try ui.store.create(Page, .{ .state = .{ .slider = slider } });
        ui.show(page);
        const size: platform.Size = .{ .width = 100, .height = 120 };
        return .{ .ui = ui, .app = try .init(allocator, .{ .size = size }), .page = page };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn run(case: *Case, inputs: []const platform.Input) !void {
        var script: [16]platform.Moment = undefined;
        var time_ns = case.app.queue.time_last_ns;
        for (inputs, script[0..inputs.len]) |input, *moment| {
            time_ns += 20 * std.time.ns_per_ms;
            moment.* = .{ .time_ns = time_ns, .event = .{ .input = input } };
        }
        script[inputs.len] = .{ .time_ns = time_ns + 20 * std.time.ns_per_ms };
        try case.app.run(case.ui.view(), script[0 .. inputs.len + 1]);
    }

    fn expect(case: *Case, clicks: u32, down: f64, value: f64) !void {
        const page = case.ui.store.read(case.page).?.state;
        const id: core.ElementId = .{ .view = case.page.handle, .key = list_key };
        try expect_equal(clicks, page.clicks);
        try expect_equal(down, @round(case.ui.frame_of(.main).tree.scrolls.find(id).?.down.offset));
        try expect_equal(value, @round(case.ui.store.read(page.slider).?.state.value));
    }
};

fn pressed(x: f32, y: f32) platform.Input {
    return .{ .finger_pressed = .{ .x = x, .y = y } };
}

fn moved(x: f32, y: f32) platform.Input {
    return .{ .finger_moved = .{ .x = x, .y = y } };
}

test "touch: a finger clicks, scrolls and drags" {
    var case: Case = try .init();
    defer case.deinit();
    // It trembles, and it is still a click. Nothing stays as if the mouse were over it.
    try case.run(&.{ pressed(50, 60), moved(53, 56), .finger_released });
    try case.expect(1, 0, 0);
    try expect_equal(null, case.ui.frame_of(.main).pointer);
    // What is under it goes with it, also from outside of the list, and it is no click.
    try case.run(&.{ pressed(50, 90), moved(50, 70), moved(50, 5), .finger_released });
    try case.expect(1, 85, 0);
    try case.run(&.{ pressed(50, 40), moved(50, 65), .finger_released });
    try case.expect(1, 60, 0);
    // The slider goes with it from the first moment, and past its end.
    try case.run(&.{ pressed(50, 9), moved(52, 60), moved(400, 60), .finger_released });
    try case.expect(1, 60, 100);
    try case.run(&.{ moved(0, 9), pressed(50, 60), .finger_released });
    try case.expect(2, 60, 100);
}

test "touch: a finger that is taken away, and one with a mouse that holds something" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ pressed(50, 60), .finger_cancelled, .finger_released });
    try case.expect(0, 0, 0);
    try case.run(&.{ pressed(50, 9), .finger_cancelled, moved(100, 9) });
    try std.testing.expect(case.ui.gesture.dragging == null);
    // The mouse has the slider. The finger changes nothing, and the mouse goes on.
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 50, .y = 9 } },
        .{ .button_pressed = .left },
        pressed(50, 90),
        moved(50, 40),
        .finger_released,
        .{ .pointer_moved = .{ .x = 300, .y = 9 } },
        .{ .button_released = .left },
    });
    try case.expect(0, 0, 100);
}

test "touch: the mouse changes nothing of what a finger holds" {
    const press: platform.Input = .{ .button_pressed = .left };
    const release: platform.Input = .{ .button_released = .left };
    for ([_][]const platform.Input{
        &.{},
        &.{.pointer_left},
        &.{.{ .pointer_moved = .{ .x = 10, .y = 9 } }},
        // On the list, which would count a click.
        &.{ .{ .pointer_moved = .{ .x = 50, .y = 60 } }, press, release },
        // On the slider itself.
        &.{ .{ .pointer_moved = .{ .x = 10, .y = 9 } }, press, release },
    }) |inputs| {
        for ([_]bool{ false, true }) |goes_on| {
            var case: Case = try .init();
            defer case.deinit();
            var all: [8]platform.Input = undefined;
            all[0] = .{ .pointer_entered = .{ .x = 50, .y = 90 } };
            all[1] = pressed(50, 9);
            @memcpy(all[2..][0..inputs.len], inputs);
            all[2 + inputs.len] = moved(100, 9);
            try case.run(all[0 .. 2 + inputs.len + @intFromBool(goes_on)]);
            try case.expect(0, 0, if (goes_on) 100 else 50);
        }
    }
    // Once it is up, the mouse has everything again.
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{
        pressed(50, 9), .finger_released, .{ .pointer_entered = .{ .x = 90, .y = 9 } }, press,
        release,
    });
    try case.expect(0, 0, 99);
}

test "touch: the mouse does not wait for a finger that pulls an edge of the window" {
    var case: Case = try .init();
    defer case.deinit();
    case.app.geometry.state.has_own_edges = true;
    try case.run(&.{.{ .pointer_entered = .{ .x = 50, .y = 90 } }});
    // The desktop goes on with the finger, and the app may never hear that it went up.
    try case.run(&.{
        pressed(2, 60),
        .{ .pointer_entered = .{ .x = 50, .y = 60 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    });
    try expect_equal(1, case.app.command_count);
    try expect_equal(.left, case.app.commands[0].what.pull);
    try case.expect(1, 0, 0);
}

test "touch: a finger that was about to tap takes nothing from the mouse" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{
        pressed(50, 60),
        .{ .pointer_entered = .{ .x = 50, .y = 9 } },
        .{ .button_pressed = .left },
        .finger_released,
        .{ .pointer_moved = .{ .x = 100, .y = 9 } },
        .{ .button_released = .left },
    });
    try case.expect(0, 0, 100);
}

fn key(comptime stroke: []const u8) platform.Input {
    return .{ .key_pressed = .{ .key = @fromBackingInt(31), .stroke = core.stroke(stroke) } };
}

test "touch: what was held is let go when the inspector takes the input" {
    var case: Case = try .init();
    defer case.deinit();
    // All in one, because each run starts with nothing held.
    try case.run(&.{
        .focus_gained,
        .{ .pointer_entered = .{ .x = 50, .y = 9 } },
        .{ .button_pressed = .left },
        key("ctrl+shift+i"),
        .{ .key_released = @fromBackingInt(31) },
        .{ .button_released = .left },
        key("escape"),
        .{ .key_released = @fromBackingInt(31) },
        .{ .pointer_moved = .{ .x = 300, .y = 9 } },
    });
    try std.testing.expect(case.ui.inspector.?.window == null);
    try case.expect(0, 0, 50);
}

test "touch: a finger that goes up in the past holds nothing after it" {
    var case: Case = try .init();
    defer case.deinit();
    // The app hears a finger while the inspector is on, but not from another moment.
    try case.run(&.{
        .focus_gained,
        key("ctrl+shift+i"),
        .{ .key_released = @fromBackingInt(31) },
        pressed(50, 9),
        key("t"),
        .{ .key_released = @fromBackingInt(31) },
        .finger_released,
        key("escape"),
        .{ .key_released = @fromBackingInt(31) },
        .{ .pointer_entered = .{ .x = 300, .y = 9 } },
        .{ .pointer_moved = .{ .x = 300, .y = 9 } },
    });
    try std.testing.expect(case.ui.inspector.?.window == null);
    try case.expect(0, 0, 50);
}

/// A box of 100 by 20 that hears a drag, with three things in it: one that hears the mouse, one
/// that takes the focus and one that hears a drag of its own.
const Board = struct {
    const Context = core.Context(Board);

    state: struct { outer: u32 = 0, inner: u32 = 0 } = .{},

    pub fn drag_outer(board: *Board, _: *Context, _: core.Dragged) void {
        board.state.outer += 1;
    }

    pub fn drag_inner(board: *Board, _: *Context, _: core.Dragged) void {
        board.state.inner += 1;
    }

    pub fn hover(_: *Board, _: *Context, _: core.Hovered) void {}

    pub fn describe(_: *const Board, context: *const Context, builder: *core.Builder) !void {
        const fill: scene.Color = .{ .red = 9, .green = 9, .blue = 9 };
        try builder.open(.{
            .key = 1,
            .style = .{
                .direction = .row,
                .width = .{ .points = 100 },
                .height = .{ .points = 20 },
            },
            .fill = fill,
            .keys = &.{ .on_drag = context.on(.drag_outer) },
        });
        for ([_]core.Keys{
            .{ .on_hover = context.on(.hover) },
            .{ .takes_focus = true },
            .{ .on_drag = context.on(.drag_inner) },
        }, 2..) |keys, key_| try builder.leaf(.{
            .key = key_,
            .style = .{ .width = .{ .points = 30 }, .height = .{ .points = 20 } },
            .fill = fill,
            .keys = &keys,
        });
        builder.close();
    }
};

test "touch: a drag is heard over what is inside, unless that hears the press by itself" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Board, 1)},
        .limits = .{ .nodes = 16, .keys = 8 },
        .fonts = null,
    });
    defer ui.deinit(allocator);
    const board = try ui.store.create(Board, .{});
    ui.show(board);
    const size: platform.Size = .{ .width = 100, .height = 40 };
    var app: HeadlessApp = try .init(allocator, .{ .size = size });
    defer app.deinit(allocator);
    // The press, one move and letting it go, each time.
    for ([_]struct { f32, u32, u32 }{
        .{ 10, 3, 0 },
        .{ 40, 0, 0 },
        .{ 70, 0, 3 },
        .{ 95, 3, 0 },
    }) |case| for ([_]bool{ false, true }) |with_finger| {
        const x, const outer, const inner = case;
        const inputs: [4]platform.Input = if (with_finger) .{
            .{ .pointer_left = {} }, pressed(x, 10), moved(x, 30), .finger_released,
        } else .{
            .{ .pointer_entered = .{ .x = x, .y = 10 } },
            .{ .button_pressed = .left },
            .{ .pointer_moved = .{ .x = x, .y = 30 } },
            .{ .button_released = .left },
        };
        var script: [6]platform.Moment = undefined;
        for (&script, 1..) |*moment, number| moment.* = .{
            .time_ns = app.queue.time_last_ns + number * 20 * std.time.ns_per_ms,
        };
        for (inputs, script[1..5]) |input, *moment| moment.event = .{ .input = input };
        const before = ui.store.read(board).?.state;
        try app.run(ui.view(), &script);
        const after = ui.store.read(board).?.state;
        try expect_equal(outer, after.outer - before.outer);
        try expect_equal(inner, after.inner - before.inner);
    };
}

test "touch: what one app held is not held in the next one, whose clock may start again" {
    const allocator = std.testing.allocator;
    var case: Case = try .init();
    defer case.deinit();
    const size: platform.Size = .{ .width = 100, .height = 100 };
    const enter: platform.Input = .{ .pointer_entered = .{ .x = 50, .y = 9 } };
    const press: platform.Input = .{ .button_pressed = .left };
    const far: platform.Input = .{ .pointer_moved = .{ .x = 100, .y = 9 } };
    for ([_][]const platform.Input{ &.{ enter, press }, &.{pressed(50, 9)} }) |inputs| {
        try case.run(inputs);
        try case.expect(0, 0, 50);
        const next: HeadlessApp = try .init(allocator, .{ .size = size });
        case.app.deinit(allocator);
        case.app = next;
        try case.run(&.{ enter, far });
        try case.expect(0, 0, 50);
    }
    // The first press of an app is never the second one of a double press.
    try case.run(&.{ enter, press, .{ .button_released = .left } });
    try expect_equal(1, case.ui.gesture.last_press.count);
    const next: HeadlessApp = try .init(allocator, .{ .size = size });
    case.app.deinit(allocator);
    case.app = next;
    try case.run(&.{ enter, press });
    try expect_equal(1, case.ui.gesture.last_press.count);
}

/// What the bar heard since the last time.
fn heard_by_bar(case: *Case) ![]const core.Dragged {
    var lease = case.ui.store.lease(case.page).?;
    defer lease.release();
    const state = &lease.value.state;
    defer state.dragged_count = 0;
    return state.dragged[0..state.dragged_count];
}

test "touch: each press on something that is dragged ends once, with a release or a cancel" {
    var case: Case = try .init();
    defer case.deinit();
    // What is pressed has to be on the screen.
    try case.run(&.{});
    const enter: platform.Input = .{ .pointer_entered = .{ .x = 10, .y = 110 } };
    const down: platform.Input = .{ .button_pressed = .left };
    const move: platform.Input = .{ .pointer_moved = .{ .x = 50, .y = 60 } };
    const up: platform.Input = .{ .button_released = .left };
    const open = key("ctrl+shift+i");
    for ([_]struct { core.Dragged.What, []const platform.Input }{
        .{ .release, &.{ pressed(10, 110), moved(50, 60), .finger_released } },
        .{ .cancel, &.{ pressed(10, 110), moved(50, 60), .finger_cancelled } },
        .{ .cancel, &.{ pressed(10, 110), moved(50, 60), .{ .reset = .{} } } },
        .{ .release, &.{ enter, down, move, up } },
        .{ .cancel, &.{ enter, down, move, .pointer_left } },
        .{ .cancel, &.{ enter, down, move, .{ .reset = .{} } } },
        .{ .cancel, &.{ .focus_gained, enter, down, move, open, up } },
    }) |each| {
        try case.run(each[1]);
        const heard = try heard_by_bar(&case);
        try expect_equal(3, heard.len);
        try expect_equal(.press, heard[0].what);
        try expect_equal(.drag, heard[1].what);
        try expect_equal(each[0], heard[2].what);
        // Where it was last.
        try expect_equal(heard[1].x, heard[2].x);
        try expect_equal(heard[1].y, heard[2].y);
    }
}

test "touch: another app that shows the same says that a drag of the last one is over" {
    var case: Case = try .init();
    defer case.deinit();
    // What is pressed has to be on the screen.
    try case.run(&.{});
    try case.run(&.{ pressed(10, 110), moved(50, 60) });
    try expect_equal(2, (try heard_by_bar(&case)).len);
    var next: HeadlessApp = try .init(std.testing.allocator, .{
        .size = .{ .width = 100, .height = 120 },
    });
    defer next.deinit(std.testing.allocator);
    try next.run(case.ui.view(), &.{.{ .time_ns = 20_000_000 }});
    const heard = try heard_by_bar(&case);
    try expect_equal(1, heard.len);
    try expect_equal(.cancel, heard[0].what);
}

test "touch: a slider stays where it was when its finger is taken away" {
    var case: Case = try .init();
    defer case.deinit();
    // What is pressed has to be on the screen.
    try case.run(&.{});
    try case.run(&.{ pressed(50, 9), moved(60, 9), .finger_released });
    const slider = case.ui.store.read(case.page).?.state.slider;
    const before = case.ui.store.read(slider).?.state.value;
    // On the knob, and a press alone does not move it.
    try case.run(&.{ pressed(62, 9), .finger_cancelled });
    try expect_equal(before, case.ui.store.read(slider).?.state.value);
}

test "touch: what was dragged does not click what is around it" {
    var case: Case = try .init();
    defer case.deinit();
    // What is pressed has to be on the screen.
    try case.run(&.{});
    const enter: platform.Input = .{ .pointer_entered = .{ .x = 10, .y = 110 } };
    const down: platform.Input = .{ .button_pressed = .left };
    const up: platform.Input = .{ .button_released = .left };
    const near: platform.Input = .{ .pointer_moved = .{ .x = 13, .y = 107 } };
    const far: platform.Input = .{ .pointer_moved = .{ .x = 50, .y = 110 } };
    for ([_]struct { u32, []const platform.Input }{
        .{ 0, &.{ enter, down, far, up } },
        // Coming back does not make it a click again.
        .{ 0, &.{ enter, down, far, near, up } },
        .{ 0, &.{ pressed(10, 110), moved(50, 110), .finger_released } },
        // A hand that clicks is not still.
        .{ 1, &.{ enter, down, near, up } },
        .{ 2, &.{ enter, down, up } },
        .{ 3, &.{ pressed(10, 110), moved(13, 107), .finger_released } },
    }) |each| {
        try case.run(each[1]);
        _ = try heard_by_bar(&case);
        try expect_equal(each[0], case.ui.store.read(case.page).?.state.opened);
    }
}
