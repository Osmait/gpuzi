//! Two windows of one app: what happens in one of them, or after one closes, stays out of the
//! other.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const loop_zig = @import("loop.zig");
const WindowIndex = stdx.WindowIndex;
const expect_equal = std.testing.expectEqual;

const Verb = enum { save, print };

/// A box as large as its window that hears what is over it, shows a notice and answers a menu.
const Spot = struct {
    const Context = core.Context(Spot);

    state: struct {
        came: u32 = 0,
        went: u32 = 0,
        is_dropping: bool = false,
        ticket: u32 = 0,
        prints: bool = false,
        saved: u32 = 0,
        pushes: u32 = 0,
        is_pushed: bool = false,
        writes: bool = false,
    } = .{},

    pub fn push(spot: *Spot, _: *Context, pushed: core.Pushed) void {
        spot.state.pushes += 1;
        spot.state.is_pushed = pushed.depth != .none;
    }

    pub fn write(_: *Spot, _: *Context, _: core.Typed) void {}

    pub fn answer(spot: *Spot, context: *Context, verb: Verb) void {
        if (verb == .save) spot.state.saved += 1;
        context.ask_window(.{ .maximize = true });
    }

    pub fn hover(spot: *Spot, _: *Context, hovered: core.Hovered) void {
        if (hovered.is_over) spot.state.came += 1 else spot.state.went += 1;
    }

    pub fn drop_over(spot: *Spot, _: *Context, hovered: core.Hovered) void {
        spot.state.is_dropping = hovered.is_over;
    }

    pub fn dropped(_: *Spot, _: *Context) void {}

    pub fn ask(spot: *Spot, context: *Context) void {
        spot.state.ticket = context.show_notice(.{ .title = "News" }, context.on(.noticed));
    }

    pub fn noticed(_: *Spot, context: *Context, _: stdx.NoticeNews) void {
        context.ask_window(.{ .maximize = true });
    }

    pub fn describe(spot: *const Spot, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 100 } },
            .keys = &.{
                .takes_focus = true,
                .moves_window = true,
                .on_text = if (spot.state.writes) context.on(.write) else null,
                .on_hover = context.on_hover(.hover, 0),
                .on_drop = context.on(.dropped),
                .on_push = context.on(.push),
                .on_drop_over = context.on_hover(.drop_over, 0),
                .answers = if (spot.state.prints)
                    context.answers(Verb, &.{ .save, .print }, .answer)
                else
                    context.answers(Verb, &.{.save}, .answer),
            },
        });
    }
};

/// What the desktop was asked.
const Desktop = struct {
    raised: ?WindowIndex = null,
    maximized: ?WindowIndex = null,
    titles_pressed: u32 = 0,
    menus: ?stdx.AppMenusAsked = null,
    /// What is taken of what is dragged, as of the last time that it was said.
    taken: struct { window: WindowIndex = .main, kind: ?stdx.DropKind = null } = .{},

    fn opener(desktop: *Desktop) loop_zig.Opener {
        return .{
            .context = desktop,
            .open = &open,
            .close = &close,
            .control = &control,
            .raise = &raise,
            .name = &name,
            .set_menus = &set_menus,
            .press_title_bar_twice = &press_title_bar_twice,
        };
    }

    fn press_title_bar_twice(context: *anyopaque, _: WindowIndex) void {
        const desktop: *Desktop = @ptrCast(@alignCast(context));
        desktop.titles_pressed += 1;
    }

    fn open(_: *anyopaque, _: WindowIndex, _: loop_zig.WindowOptions) loop_zig.OpenError!void {}
    fn close(_: *anyopaque, _: WindowIndex) void {}

    fn control(context: *anyopaque, window: WindowIndex, command: stdx.WindowCommand) void {
        const desktop: *Desktop = @ptrCast(@alignCast(context));
        if (command == .maximize) desktop.maximized = window;
        if (command == .take_drop) desktop.taken = .{ .window = window, .kind = command.take_drop };
    }

    fn raise(context: *anyopaque, window: WindowIndex, _: [:0]const u8) void {
        const desktop: *Desktop = @ptrCast(@alignCast(context));
        desktop.raised = window;
    }

    fn name(_: *anyopaque, _: WindowIndex) []const u8 {
        return "";
    }

    fn set_menus(context: *anyopaque, asked: stdx.AppMenusAsked) void {
        const desktop: *Desktop = @ptrCast(@alignCast(context));
        desktop.menus = asked;
    }
};

const Case = struct {
    app: HeadlessApp,
    ui: Ui,
    spots: [2]core.Entity(Spot) = undefined,
    desktop: Desktop = .{},

    /// In place, because the interface keeps pointers to what the desktop is.
    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.* = .{
            .app = try .init(allocator, .{}),
            .ui = undefined,
        };
        errdefer case.app.deinit(allocator);
        case.ui = try .init(allocator, .{
            .entities = &.{.of(Spot, 2)},
            .limits = .{ .nodes = 8, .keys = 4 },
            .fonts = null,
            .windows = 2,
            .sources = .{ .desktop = .{ .name = "Spots" }, .is_scripted = true },
        });
        errdefer case.ui.deinit(allocator);
        for (&case.spots, 0..) |*spot, index| {
            spot.* = try case.ui.store.create(Spot, .{ .state = .{ .prints = index == 0 } });
        }
        const view = case.ui.view();
        view.start.?(view.context, case.app.clipboard());
        view.windows.?(view.context, case.desktop.opener());
        case.ui.show(case.spots[0]);
        try case.show(.main);
        try case.open();
    }

    fn deinit(case: *Case) void {
        case.ui.deinit(std.testing.allocator);
        case.app.deinit(std.testing.allocator);
    }

    fn open(case: *Case) !void {
        case.ui.show_in(.of(1), case.spots[1]);
        try case.show(.of(1));
    }

    /// Draws the window, and it is seen.
    fn show(case: *Case, window: WindowIndex) !void {
        const view = case.ui.view();
        case.app.content.now().clear();
        _ = try view.draw(view.context, .{
            .time_ns = 0,
            .geometry = .{ .size = .{ .width = 100, .height = 100 }, .scale_120 = 120 },
            .glyphs = &case.app.target.glyphs,
            .window = window,
        }, case.app.content.now());
        _ = view.outcome.?(view.context, window, .taken);
    }

    fn send(
        case: *Case,
        window: WindowIndex,
        input: platform.Input,
        state: platform.InputState,
    ) void {
        const view = case.ui.view();
        const event: loop_zig.InputEvent = .{
            .time_ns = 0,
            .input = input,
            .state = &state,
            .window = window,
        };
        _ = view.input.?(view.context, event);
    }

    fn close(case: *Case) void {
        const view = case.ui.view();
        _ = view.closed.?(view.context, .of(1));
    }

    /// As a menu does it: it asks whether the item is gray, and tells what was chosen.
    fn choose(case: *Case, verb: Verb) bool {
        const asked = case.desktop.menus.?;
        if (!asked.can_do(asked.context, .of(verb))) return false;
        const view = case.ui.view();
        _ = view.desktop.?(view.context, .{ .menu = .of(verb) });
        return true;
    }

    fn drag(case: *Case, news: platform.DropNews) void {
        const view = case.ui.view();
        _ = view.drop.?(view.context, .of(1), news);
    }

    fn state_of(case: *const Case, index: u32) @FieldType(Spot, "state") {
        return case.ui.store.read(case.spots[index]).?.state;
    }
};

const middle: platform.Point = .{ .x = 50, .y = 50 };
/// The mouse is in the second window, and the focus in the first one.
const apart: platform.InputState = .{
    .pointer = middle,
    .pointer_window = .of(1),
    .focused = true,
};
const press: platform.Input = .{ .key_pressed = .{ .key = @fromBackingInt(30) } };

test "windows: a key does not take the mouse from the window that it is in" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.send(.of(1), .{ .pointer_entered = middle }, apart);
    for (0..5) |_| case.send(.main, press, apart);
    try expect_equal(0, case.state_of(0).came);
    try expect_equal(1, case.state_of(1).came);
    try expect_equal(0, case.state_of(1).went);
    case.send(.of(1), .pointer_left, .{ .focused = true });
    try expect_equal(1, case.state_of(1).went);
}

test "windows: a finger in one window leaves the mouse of the other where it is" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.send(.of(1), .{ .pointer_entered = middle }, apart);
    var touched = apart;
    touched.finger = middle;
    case.send(.main, .{ .finger_pressed = middle }, touched);
    try expect_equal(0, case.state_of(0).came);
    try expect_equal(0, case.state_of(1).went);
}

test "windows: what was lost may be that the mouse went to another window" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.send(.of(1), .{ .pointer_entered = middle }, apart);
    var now = apart;
    now.pointer_window = .main;
    case.send(.main, .{ .reset = .{ .pointer = middle, .focused = true } }, now);
    try expect_equal(1, case.state_of(1).went);
    try expect_equal(1, case.state_of(0).came);
}

test "windows: the mouse of a window that closed is not in the next one until it enters" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.send(.of(1), .{ .pointer_entered = middle }, apart);
    case.close();
    // The compositor does not say that it left, because the window is gone.
    case.send(.main, press, apart);
    try expect_equal(0, case.state_of(0).came);
    try case.open();
    const before = case.state_of(1);
    var inside = apart;
    inside.focus_window = .of(1);
    case.send(.of(1), press, inside);
    try expect_equal(before.came, case.state_of(1).came);
    // The queue calls it a move, because it never heard that the mouse left.
    case.send(.of(1), .{ .pointer_moved = middle }, inside);
    try expect_equal(before.came + 1, case.state_of(1).came);
}

test "windows: a notice brings its window to the front, or the first one when it closed" {
    for ([_]enum { stays, closes, is_another }{ .stays, .closes, .is_another }) |what| {
        var case: Case = undefined;
        try case.init();
        defer case.deinit();
        case.send(.of(1), .{ .pointer_entered = middle }, apart);
        _ = case.ui.store.dispatch(case.spots[1].on(.ask));
        if (what != .stays) case.close();
        // Another one that opens in its place showed no notice.
        if (what == .is_another) try case.open();
        const own = &case.ui.sources.desktop.?;
        // With a script, the one of a Mac does what the one of Linux does.
        const desktop = if (@hasField(@TypeOf(own.*), "books")) &own.books else own;
        @memcpy(desktop.token_bytes[0..4], "word");
        desktop.token_size = 4;
        const view = case.ui.view();
        const ticket = case.state_of(1).ticket;
        _ = view.desktop.?(view.context, .{ .notice = .{ .ticket = ticket, .what = .opened } });
        const expected: WindowIndex = if (what == .stays) .of(1) else .main;
        try expect_equal(expected, case.desktop.raised.?);
        try expect_equal(expected, case.desktop.maximized.?);
    }
}

test "windows: one that closes under what is dragged tells its view that it is gone" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const over: platform.DropNews = .{ .over = .{ .at = middle, .kinds = .{ .files = true } } };
    case.drag(over);
    try std.testing.expect(case.state_of(1).is_dropping);
    case.close();
    try std.testing.expect(!case.state_of(1).is_dropping);
    // The other program says it late, about a window that nobody sees.
    case.drag(.left);
    try case.open();
    try std.testing.expect(!case.state_of(1).is_dropping);
    case.drag(over);
    try std.testing.expect(case.state_of(1).is_dropping);
}

test "windows: one that closes under a press of the trackpad ends it, and the next one is heard" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const deep: platform.Input = .{ .pushed = .{ .depth = .deep, .amount = 0.5 } };
    case.send(.of(1), .{ .pointer_entered = middle }, apart);
    case.send(.of(1), deep, apart);
    try std.testing.expect(case.state_of(1).is_pushed);
    case.close();
    try expect_equal(2, case.state_of(1).pushes);
    try std.testing.expect(!case.state_of(1).is_pushed);
    const here: platform.InputState = .{ .pointer = middle, .focused = true };
    case.send(.main, .{ .pointer_entered = middle }, here);
    case.send(.main, deep, here);
    try std.testing.expect(case.state_of(0).is_pushed);
}

/// It counts how many times it is pressed.
const Menu = struct {
    const Context = core.Context(Menu);

    state: struct { chosen: u32 = 0 } = .{},

    pub fn choose(menu: *Menu, _: *Context) void {
        menu.state.chosen += 1;
    }

    pub fn describe(_: *const Menu, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = 60 }, .height = .{ .points = 80 } },
            .fill = .{ .red = 255, .green = 255, .blue = 255 },
            .on_click = context.on(.choose),
        });
    }
};

/// A bar that shows its menu under itself once it was pressed.
const Bar = struct {
    const Context = core.Context(Bar);
    const height = 20;

    state: struct { menu: core.Entity(Menu), menu_top: f32 = height, is_open: bool = false },

    pub fn open(bar: *Bar, context: *Context) void {
        bar.state.is_open = true;
        context.notify();
    }

    pub fn describe(bar: *const Bar, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = height } },
            .on_click = context.on(.open),
        });
        if (bar.state.is_open) try builder.leaf(.{
            .view = bar.state.menu.view(),
            .floats = true,
            .style = .{ .position = .absolute, .inset = .{
                .top = .{ .points = bar.state.menu_top },
            } },
        });
        builder.close();
    }
};

test "windows: the menu of every bar is in a popup, and hears the mouse" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Bar, 2), .of(Menu, 2) },
        .limits = .{ .nodes = 8, .keys = 4 },
        .fonts = null,
        .windows = 2,
    });
    defer ui.deinit(allocator);
    const menus = [_]core.Entity(Menu){
        try ui.store.create(Menu, .{}), try ui.store.create(Menu, .{}),
    };
    ui.show(try ui.store.create(Bar, .{ .state = .{ .menu = menus[0] } }));
    ui.show_in(.of(1), try ui.store.create(Bar, .{ .state = .{ .menu = menus[1] } }));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 100, .height = Bar.height },
        .other_size = .{ .width = 100, .height = Bar.height },
        .windows = 2,
        .primitives_max = 64,
        .has_popups = true,
    });
    defer app.deinit(allocator);
    for (0..2) |index| {
        const window: WindowIndex = .of(index);
        // In the bar, and then in its menu.
        var time_ns: u64 = 0;
        var script: [8]platform.Moment = undefined;
        for ([_]f32{ 5, 50 }, 0..) |y, step| {
            const events = [_]?platform.Input{
                if (step == 0)
                    .{ .pointer_entered = .{ .x = 5, .y = y } }
                else
                    .{ .pointer_moved = .{ .x = 5, .y = y } },
                .{ .button_pressed = .left },
                .{ .button_released = .left },
                null,
            };
            for (events, script[step * 4 ..][0..4]) |event, *moment| {
                time_ns += 1_000_000;
                moment.* = .{ .time_ns = time_ns, .window = window };
                if (event) |input| moment.event = .{ .input = input };
            }
        }
        try app.run(ui.view(), &script);
        const target = if (index == 0) &app.target else &app.others[0].?.target;
        // The menu of the first bar is still open when the second one opens its own.
        try expect_equal(index + 1, app.popups_opened);
        try expect_equal(1, target.popups[0].count);
        try expect_equal(gpu.Size{ .width = 60, .height = 80 }, target.popups[0].size);
        try expect_equal(1, ui.store.read(menus[index]).?.state.chosen);
    }
}

test "windows: a menu over the edges that the app pulls is chosen from, and pulls nothing" {
    const allocator = std.testing.allocator;
    // Out of the window, and over its lowest units, where the edge is.
    for ([_]f32{ 50, Bar.height - 2 }) |y| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Bar, 1), .of(Menu, 1) },
            .limits = .{ .nodes = 8, .keys = 4 },
            .fonts = null,
        });
        defer ui.deinit(allocator);
        const menu = try ui.store.create(Menu, .{});
        ui.show(try ui.store.create(Bar, .{ .state = .{
            .menu = menu,
            .menu_top = @min(y - 1, Bar.height),
        } }));
        var app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 100, .height = Bar.height },
            .primitives_max = 64,
            .has_popups = true,
            .has_title_bars = false,
        });
        defer app.deinit(allocator);
        var script: [8]platform.Moment = undefined;
        const inputs = [_]?platform.Input{
            .{ .pointer_entered = .{ .x = 30, .y = 8 } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
            null,
            .{ .pointer_moved = .{ .x = 30, .y = y } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
            null,
        };
        for (inputs, &script, 1..) |maybe, *moment, number| {
            moment.* = .{ .time_ns = number * 1_000_000 };
            if (maybe) |input| moment.event = .{ .input = input };
        }
        try app.run(ui.view(), &script);
        try expect_equal(1, app.popups_opened);
        try expect_equal(1, ui.store.read(menu).?.state.chosen);
        // The pointer does not say that the window can be pulled from there.
        const view = ui.view();
        try expect_equal(.default, view.pointer_shape.?(view.context, .main));
    }
}

/// Opens every window that an app may have, half of them as panels.
const Many = struct {
    const Context = core.Context(Many);
    const count = platform.windows_max;

    state: struct { others: [count - 1]core.Entity(Spot) },

    pub fn open(many: *Many, context: *Context) void {
        for (many.state.others, 1..) |spot, index| {
            // Nobody keeps these names once it returns.
            var title: [16:0]u8 = @splat(0);
            var screen: [8]u8 = undefined;
            _ = std.fmt.bufPrint(&title, "window {d}", .{index}) catch unreachable;
            const output = std.fmt.bufPrint(&screen, "DP-{d}", .{index}) catch unreachable;
            context.open_window(.of(index), spot, .{
                .title = &title,
                .size = .{ .width = 100, .height = 100 },
                .linux = .{ .layer = if (index % 2 == 0) null else .{
                    .size = .{ .width = 0, .height = @intCast(20 + index) },
                    .output = output,
                } },
            });
        }
    }

    pub fn change(_: *Many, context: *Context) void {
        context.ask_window_in(.of(2), .{ .size = .{ .width = 60, .height = 70 } });
        context.ask_window_in(.of(3), .{ .layer = .{ .size = .{ .width = 9, .height = 8 } } });
    }

    pub fn describe(_: *const Many, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column, .grow = 1 } });
        for ([_]core.Handler{ context.on(.open), context.on(.change) }) |handler| {
            try builder.leaf(.{
                .style = .{ .width = .{ .points = 50 }, .height = .{ .points = 50 } },
                .on_click = handler,
            });
        }
        builder.close();
    }
};

test "windows: an app opens sixteen, and any of them may be a panel" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Many, 1), .of(Spot, Many.count - 1) },
        .limits = .{ .nodes = 8, .keys = 4 },
        .fonts = null,
        .windows = Many.count,
    });
    defer ui.deinit(allocator);
    var others: [Many.count - 1]core.Entity(Spot) = undefined;
    for (&others) |*other| other.* = try ui.store.create(Spot, .{});
    ui.show(try ui.store.create(Many, .{ .state = .{ .others = others } }));
    var app: HeadlessApp = try .init(allocator, .{
        .windows = Many.count,
        .open_at_start = 0,
        .primitives_max = 64,
    });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{
        .{ .time_ns = 1_000_000 },
        .{ .time_ns = 2_000_000, .event = .{ .input = .{
            .pointer_entered = .{ .x = 5, .y = 5 },
        } } },
        .{ .time_ns = 3_000_000, .event = .{ .input = .{ .button_pressed = .left } } },
        .{ .time_ns = 4_000_000, .event = .{ .input = .{ .button_released = .left } } },
        .{ .time_ns = 5_000_000 },
        .{ .time_ns = 6_000_000 },
    });
    for (app.others, 1..) |other, index| {
        const size = other.?.geometry.size;
        try std.testing.expect(other.?.is_open);
        const height: u32 = if (index % 2 == 0) 100 else @intCast(20 + index);
        try expect_equal(height, size.height);
        try expect_equal(if (index % 2 == 0) 100 else app.screen.width, size.width);
        try std.testing.expect(ui.frame_of(.of(index)).scene.primitives.len > 0);
        try expect_equal(true, ui.windows[index].now.is_shown);
    }

    // The second box, under the first one.
    try app.run(ui.view(), &.{
        .{ .time_ns = 11_000_000 },
        .{ .time_ns = 12_000_000, .event = .{ .input = .{
            .pointer_entered = .{ .x = 5, .y = 55 },
        } } },
        .{ .time_ns = 13_000_000, .event = .{ .input = .{ .button_pressed = .left } } },
        .{ .time_ns = 14_000_000, .event = .{ .input = .{ .button_released = .left } } },
        .{ .time_ns = 15_000_000 },
        .{ .time_ns = 16_000_000 },
    });
    const wanted: [2]platform.Size = .{
        .{ .width = 60, .height = 70 }, .{ .width = 9, .height = 8 },
    };
    for (wanted, [_]WindowIndex{ .of(2), .of(3) }) |size, window| {
        try expect_equal(size, app.others[window.index() - 1].?.geometry.size);
        const seen = ui.windows[window.index()].now.state.size;
        try expect_equal([2]f32{ @floatFromInt(size.width), @floatFromInt(size.height) }, seen);
    }
}

test "windows: an item of a menu is of the window with the focus, wherever the mouse went" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.ui.set_menus(.{});
    // On its way to the top of the screen the mouse crosses the other window.
    case.send(.of(1), .{ .pointer_entered = middle }, apart);
    case.send(.of(1), .pointer_left, .{ .focused = true });
    try std.testing.expect(case.choose(.save));
    try expect_equal(1, case.state_of(0).saved);
    try expect_equal(0, case.state_of(1).saved);
    // What it asks of its window goes there too.
    try expect_equal(WindowIndex.main, case.desktop.maximized.?);
    // Only the first one prints, and the second one only once it has the focus.
    try std.testing.expect(case.choose(.print));
    case.send(.of(1), .focus_gained, .{ .focused = true, .focus_window = .of(1) });
    case.send(.main, .{ .pointer_entered = middle }, .{
        .pointer = middle,
        .focused = true,
        .focus_window = .of(1),
    });
    try std.testing.expect(!case.choose(.print));
    try std.testing.expect(case.choose(.save));
    try expect_equal(1, case.state_of(1).saved);
    try expect_equal(WindowIndex.of(1), case.desktop.maximized.?);
    // It closed, and nobody said yet who has the focus.
    case.close();
    try std.testing.expect(case.choose(.save));
    try expect_equal(2, case.state_of(0).saved);
}

test "windows: a link is for the window with the focus, wherever the mouse went" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const view = case.ui.view();
    const links: platform.DesktopNews = .{ .links = "notes://one\x00" };
    // What it asks of its window says in which one it was told.
    case.ui.hear_links(case.spots[0].on(.answer).with(.save));
    case.send(.of(1), .{ .pointer_entered = middle }, apart);
    _ = view.desktop.?(view.context, links);
    try expect_equal(1, case.state_of(0).saved);
    try expect_equal(WindowIndex.main, case.desktop.maximized.?);
    // The other way round.
    var turned = apart;
    turned.pointer_window = .main;
    turned.focus_window = .of(1);
    case.send(.of(1), .pointer_left, .{ .focused = true, .focus_window = .of(1) });
    case.send(.main, .{ .pointer_entered = middle }, turned);
    _ = view.desktop.?(view.context, links);
    try expect_equal(WindowIndex.of(1), case.desktop.maximized.?);
    // It closed, and nobody said yet who has the focus.
    case.close();
    _ = view.desktop.?(view.context, links);
    try expect_equal(WindowIndex.main, case.desktop.maximized.?);
    try expect_equal(3, case.state_of(0).saved);
}

test "windows: one press in each of two windows is not a double one" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const down: platform.Input = .{ .button_pressed = .left };
    const up: platform.Input = .{ .button_released = .left };
    const press_in = struct {
        fn press_in(asked: *Case, window: WindowIndex) void {
            const state: platform.InputState = .{ .pointer = middle, .pointer_window = window };
            for ([_]platform.Input{ .{ .pointer_entered = middle }, down, up }) |input| {
                asked.send(window, input, state);
            }
        }
    }.press_in;
    press_in(&case, .main);
    press_in(&case, .of(1));
    press_in(&case, .main);
    try expect_equal(0, case.desktop.titles_pressed);
    press_in(&case, .main);
    try expect_equal(1, case.desktop.titles_pressed);
    // The window that opens in the place of one that closed was not pressed yet.
    press_in(&case, .of(1));
    case.close();
    try case.open();
    press_in(&case, .of(1));
    try expect_equal(1, case.desktop.titles_pressed);
}

test "windows: when what was heard is lost, nobody goes on composing in any of them" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const window: WindowIndex = .of(1);
    {
        var lease = case.ui.store.lease(case.spots[1]).?;
        defer lease.release();
        lease.value.state.writes = true;
        lease.context.notify();
    }
    try case.show(window);
    const frame = case.ui.frame_of(window);
    const view = case.ui.view();
    case.send(window, .focus_gained, .{ .focused = true, .focus_window = window });
    frame.ask_focus(.{ .view = case.spots[1].view(), .key = 1 });
    try case.show(window);
    _ = view.composed.?(view.context, .{ .text = "に" });
    try expect_equal(3, frame.composition.size);
    // What is lost is told in the first one.
    case.send(.main, .{ .reset = .{ .lost_count = 1 } }, .{});
    try expect_equal(0, frame.composition.size);
}

/// One press opens a link and closes the app, which has nothing else to do.
const Launcher = struct {
    const Context = core.Context(Launcher);

    state: struct {} = .{},

    pub fn go(_: *Launcher, context: *Context) void {
        context.open_link("https://example.org/");
        context.close_window(.main);
    }

    pub fn describe(_: *const Launcher, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 100 } },
            .on_click = context.on(.go),
        });
    }
};

test "windows: what is asked of the desktop right before the app closes is sent" {
    const allocator = std.testing.allocator;
    // The bus of the session, which hears all and never answers. The app ends all the same.
    const ends = platform.ChannelEnd.pair() orelse return error.NoPair;
    defer ends[1].close();
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Launcher, 1)},
        .limits = .{ .nodes = 8, .keys = 4 },
        .fonts = null,
        .sources = .{
            .desktop = .{ .name = "Launcher" },
            .voice = null,
            .linux = .{ .session_bus = "" },
        },
    });
    defer ui.deinit(allocator);
    const desktop = &ui.sources.desktop.?;
    // The ones of a Mac and of Windows have the one of the bus inside.
    const books = if (@hasField(@TypeOf(desktop.*), "books")) &desktop.books else desktop;
    books.bus.adopt(ends[0].socket);
    ui.show(try ui.store.create(Launcher, .{}));
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 100 } });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{
        .{ .time_ns = 1 },
        .{ .time_ns = 2, .event = .{ .input = .{ .pointer_entered = middle } } },
        .{ .time_ns = 3, .event = .{ .input = .{ .button_pressed = .left } } },
        .{ .time_ns = 4, .event = .{ .input = .{ .button_released = .left } } },
        .{ .time_ns = 5 },
    });
    books.bus.close();
    // All that ever left.
    var room: [4 << 10]u8 = undefined;
    var size: usize = 0;
    while (ends[1].receive(room[size..])) |part| size += part.len;
    try std.testing.expect(std.mem.find(u8, room[0..size], "https://example.org/") != null);
}

test "windows: what goes to the same place of another window is taken there too" {
    const here: platform.DropNews = .{ .over = .{ .at = middle, .kinds = .{ .files = true } } };
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.close();
    case.ui.show_in(.of(1), case.spots[0]);
    try case.show(.of(1));
    case.drag(here);
    try expect_equal(WindowIndex.of(1), case.desktop.taken.window);
    // In one turn the app only hears where it came to.
    const view = case.ui.view();
    _ = view.drop.?(view.context, .main, here);
    try expect_equal(WindowIndex.main, case.desktop.taken.window);
    try expect_equal(.files, case.desktop.taken.kind.?);
    _ = view.drop.?(view.context, .main, .left);
    try expect_equal(null, case.desktop.taken.kind);
}
