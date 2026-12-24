//! Checks several windows (U9, ADR 0041) in an app without a screen: two windows that show the
//! same counter, each with a box that adds to it, and a third one that the app opens and closes
//! while it runs. Each window gets only its own input, a change reaches every window that shows
//! it, a window at rest draws nothing, and closing one leaves the others working.
//!
//! windows [--ledger FILE]

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const ledger = @import("ledger");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");
const WindowIndex = stdx.WindowIndex;

/// What the boxes are painted with, so that the counter is found in what each window shows.
const mark = 77;
const side = 20;

/// Shown in both windows.
const Counter = struct {
    const Context = core.Context(Counter);

    state: struct { count: u8 = 0 },

    pub fn describe(counter: *const Counter, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = side }, .height = .{ .points = side } },
            .fill = .{ .red = counter.state.count, .green = 0, .blue = mark },
        });
    }

    fn add(context: anytype, counter: core.Entity(Counter)) void {
        var lease = context.lease(counter).?;
        defer lease.release();
        lease.value.state.count += 1;
        lease.context.notify();
    }
};

/// The first window: the counter, a box that adds, and a box that only this window shows.
const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        counter: core.Entity(Counter),
        /// Shown in the third window, which the app opens.
        third: core.Entity(Dialog),
        added: u32 = 0,
        is_lit: bool = false,
        dialog_closed: bool = false,
    },

    pub fn open_third(page: *Page, context: *Context) void {
        context.open_window(.of(2), page.state.third, .{
            .title = "third",
            .size = .{ .width = 40, .height = 40 },
        });
    }

    pub fn close_third(_: *Page, context: *Context) void {
        context.close_window(.of(2));
    }

    pub fn add(page: *Page, context: *Context) void {
        page.state.added += 1;
        Counter.add(context, page.state.counter);
    }

    pub fn light(page: *Page, context: *Context) void {
        page.state.is_lit = !page.state.is_lit;
        context.notify();
    }

    pub fn dialog_closed(page: *Page, context: *Context) void {
        page.state.dialog_closed = true;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = page.state.counter.view() });
        try builder.leaf(button(2, context.on(.add)));
        var lit = button(3, context.on(.light));
        lit.fill = if (page.state.is_lit) .{ .red = 255, .green = 255, .blue = 0 } else lit.fill;
        try builder.leaf(lit);
        try builder.leaf(button(4, context.on(.open_third)));
        try builder.leaf(button(5, context.on(.close_third)));
        builder.close();
    }
};

/// The second window: the same counter, and its own box that adds.
const Dialog = struct {
    const Context = core.Context(Dialog);

    state: struct { counter: core.Entity(Counter), added: u32 = 0 },

    pub fn add(dialog: *Dialog, context: *Context) void {
        dialog.state.added += 1;
        Counter.add(context, dialog.state.counter);
    }

    pub fn describe(dialog: *const Dialog, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = dialog.state.counter.view() });
        try builder.leaf(button(2, context.on(.add)));
        builder.close();
    }
};

/// A box under the counter that a click, or space while it has the focus, presses.
fn button(element_key: u64, handler: core.Handler) core.Element {
    return .{
        .key = element_key,
        .style = .{ .width = .{ .points = side }, .height = .{ .points = side } },
        .fill = .{ .red = 40, .green = 40, .blue = 40 },
        .on_click = handler,
        .keys = &.{ .takes_focus = true },
    };
}

const Case = struct {
    ui: runtime.Ui,
    app: runtime.HeadlessApp,
    page: core.Entity(Page),
    dialog: core.Entity(Dialog),
    counter: core.Entity(Counter),
    time_ns: u64 = 0,

    fn init(case: *Case, allocator: std.mem.Allocator) !void {
        try case.init_with(allocator, null);
    }

    fn init_with(
        case: *Case,
        allocator: std.mem.Allocator,
        inspector: @FieldType(runtime.Ui.Options, "inspector"),
    ) !void {
        case.ui = try .init(allocator, .{
            .inspector = inspector,
            .entities = &.{ .of(Page, 1), .of(Dialog, 2), .of(Counter, 1) },
            .limits = .{ .nodes = 16, .keys = 8 },
            .fonts = if (inspector == null)
                null
            else
                .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            .windows = 3,
        });
        errdefer case.ui.deinit(allocator);
        case.counter = try case.ui.create(Counter, .{ .state = .{} });
        case.dialog = try case.ui.create(Dialog, .{ .state = .{ .counter = case.counter } });
        const third = try case.ui.create(Dialog, .{ .state = .{ .counter = case.counter } });
        case.page = try case.ui.create(Page, .{ .state = .{
            .counter = case.counter,
            .third = third,
        } });
        case.ui.show(case.page);
        case.ui.show_in(.of(1), case.dialog);
        case.ui.hear_closed(.of(1), case.page.on(.dialog_closed));
        case.app = try .init(allocator, .{
            .size = .{ .width = 100, .height = 100 },
            .windows = 3,
            .open_at_start = 1,
            .other_size = .{ .width = 60, .height = 60 },
        });
    }

    fn deinit(case: *Case, allocator: std.mem.Allocator) void {
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
    }

    /// Each step in a moment of its own, and quiet moments after them for the frames.
    fn run(case: *Case, steps: []const Step) !void {
        var script: [64]platform.Moment = undefined;
        var size: u32 = 0;
        for (steps) |step| {
            case.time_ns += std.time.ns_per_ms;
            script[size] = .{ .time_ns = case.time_ns, .event = step.event, .window = step.window };
            size += 1;
        }
        for (0..4) |_| {
            case.time_ns += std.time.ns_per_ms;
            script[size] = .{ .time_ns = case.time_ns };
            size += 1;
        }
        try case.app.run(case.ui.view(), script[0..size]);
    }

    /// How many frames each window drew in a run.
    fn frames_of(case: *Case, steps: []const Step) ![platform.windows_max]u32 {
        const before = case.app.frames_in;
        try case.run(steps);
        var result: [platform.windows_max]u32 = undefined;
        for (&result, case.app.frames_in, before) |*frames, after, start| frames.* = after - start;
        return result;
    }

    fn page_state(case: *const Case) @FieldType(Page, "state") {
        return case.ui.read(case.page).?.state;
    }

    fn count(case: *const Case) u8 {
        return case.ui.read(case.counter).?.state.count;
    }

    /// Whether a window paints the counter with this number.
    fn shows_count(case: *const Case, window: WindowIndex, expected: u8) bool {
        for (case.app.shown_in(window)) |primitive| {
            const color = primitive.color;
            if (color.blue == mark and color.green == 0 and color.red == expected) return true;
        }
        return false;
    }
};

const Step = struct { window: WindowIndex = .main, event: platform.Event };

fn input(window: WindowIndex, value: platform.Input) Step {
    return .{ .window = window, .event = .{ .input = value } };
}

fn key(comptime stroke: []const u8) platform.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(31),
        .stroke = comptime stdx.Stroke.parse(stroke) catch unreachable,
    } };
}

const release_key: platform.Input = .{ .key_released = @fromBackingInt(31) };
const press: platform.Input = .{ .button_pressed = .left };
const release: platform.Input = .{ .button_released = .left };

fn enter(x: f32, y: f32) platform.Input {
    return .{ .pointer_entered = .{ .x = x, .y = y } };
}

const Failure = error{
    ClickLost,
    NotInThePast,
    HeardInThePast,
    NotBack,
    NotMaximized,
    NotRestored,
    StateNotShown,
    TitleNotChanged,
    NotMinimized,
    MovedTooSoon,
    NotMoved,
    NotPulled,
    EdgeAlsoClicked,
    MenuNotShown,
    ButtonMovedTheWindow,
    BarWhereTheDesktopHasOne,
    ClickInTheOtherWindow,
    ChangeNotInBothWindows,
    KeyInTheOtherWindow,
    RestingWindowDrew,
    HeldAcrossWindows,
    CloseNotHeard,
    FirstWindowStopped,
    ClosedWindowDrew,
    NotOpened,
    NotClosedByTheApp,
};

fn expect(is_true: bool, failure: Failure) Failure!void {
    if (!is_true) return failure;
}

fn check(allocator: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(allocator);
    defer case.deinit(allocator);
    // A click on the box of the second window adds, as that window, and both show it.
    const below = side + side / 2;
    try case.run(&.{
        input(.of(1), enter(side / 2, below)),
        input(.of(1), press),
        input(.of(1), release),
    });
    try expect(case.page_state().added == 0, error.ClickInTheOtherWindow);
    try expect(case.ui.read(case.dialog).?.state.added == 1, error.ClickInTheOtherWindow);
    const is_in_both = case.shows_count(.main, 1) and case.shows_count(.of(1), 1);
    try expect(is_in_both, error.ChangeNotInBothWindows);
    // Keys go to the window with the focus. What only the first window shows changes, and the
    // second one, at rest, draws nothing more than in a run where nothing happens: each run
    // opens the windows again, and each one draws its first frame then.
    const empty = try case.frames_of(&.{});
    const before = case.app.frames_in;
    try case.run(&.{
        input(.main, .focus_gained),
        input(.main, key("tab")),
        input(.main, release_key),
        input(.main, key("tab")),
        input(.main, release_key),
        input(.main, key("space")),
        input(.main, release_key),
    });
    try expect(case.page_state().is_lit, error.KeyInTheOtherWindow);
    try expect(case.ui.read(case.dialog).?.state.added == 1, error.KeyInTheOtherWindow);
    try expect(case.app.frames_in[0] > before[0] + empty[0], error.RestingWindowDrew);
    try expect(case.app.frames_in[1] == before[1] + empty[1], error.RestingWindowDrew);
    // Pressed in one window and let go in the other is no click.
    try case.run(&.{
        input(.main, enter(side / 2, below)),
        input(.main, press),
        input(.of(1), enter(side / 2, below)),
        input(.of(1), release),
    });
    try expect(case.count() == 1, error.HeldAcrossWindows);
    // The second one closes, the app hears it, and the first one goes on alone. A closed window
    // draws nothing, not even what each run opens with.
    const open_frames = case.app.frames_in;
    try case.run(&.{
        .{ .window = .of(1), .event = .close_requested },
        input(.main, enter(side / 2, below)),
        input(.main, press),
        input(.main, release),
    });
    try expect(case.page_state().dialog_closed, error.CloseNotHeard);
    try expect(case.page_state().added == 1 and case.count() == 2, error.FirstWindowStopped);
    try expect(case.shows_count(.main, 2), error.FirstWindowStopped);
    try expect(case.app.frames_in[1] <= open_frames[1] + empty[1], error.ClosedWindowDrew);
    const closed_frames = case.app.frames_in;
    try case.run(&.{input(.main, enter(side / 2, below))});
    try expect(case.app.frames_in[1] == closed_frames[1], error.ClosedWindowDrew);
    try open_and_close(&case);
}

/// The app opens the third window while it runs, and it shows the counter as it is. Then the app
/// closes it, and it draws no more.
fn open_and_close(case: *Case) !void {
    try expect(case.app.frames_in[2] == 0, error.NotOpened);
    const open_box = 3 * side + side / 2;
    const shut_box = 4 * side + side / 2;
    try case.run(&.{
        input(.main, enter(side / 2, open_box)),
        input(.main, press),
        input(.main, release),
    });
    try expect(case.app.frames_in[2] > 0, error.NotOpened);
    try expect(case.shows_count(.of(2), case.count()), error.NotOpened);
    try case.run(&.{
        input(.main, enter(side / 2, shut_box)),
        input(.main, press),
        input(.main, release),
    });
    const shut_frames = case.app.frames_in[2];
    try case.run(&.{input(.main, enter(side / 2, side + side / 2))});
    try expect(case.app.frames_in[2] == shut_frames, error.NotClosedByTheApp);
}

/// While somebody looks at an earlier moment in the first window, the second one hears nothing, and
/// what is closed meanwhile is told when the app goes on.
fn look_at_the_past(allocator: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init_with(allocator, .{});
    defer case.deinit(allocator);
    const below = side + side / 2;
    const click = [_]Step{
        input(.of(1), enter(side / 2, below)),
        input(.of(1), press),
        input(.of(1), release),
    };
    try case.run(&click);
    try case.run(&click);
    try expect(case.count() == 2, error.ClickLost);
    try type_in_first(&case, &.{ "ctrl+shift+i", "t", "left" });
    try expect(case.count() == 1, error.NotInThePast);
    try case.run(&click);
    try expect(case.count() == 1, error.HeardInThePast);
    try case.run(&.{.{ .window = .of(1), .event = .close_requested }});
    try expect(!case.page_state().dialog_closed, error.HeardInThePast);
    // Back to now, where everything is as it was, and the app hears of its window.
    try type_in_first(&case, &.{"escape"});
    try expect(case.count() == 2, error.NotBack);
    try expect(case.page_state().dialog_closed, error.CloseNotHeard);
}

fn type_in_first(case: *Case, comptime strokes: []const []const u8) !void {
    inline for (strokes) |stroke| {
        try case.run(&.{
            input(.main, .focus_gained),
            input(.main, key(stroke)),
            input(.main, release_key),
        });
    }
}

/// An app with its own title bar, over a box that a click paints and that renames the window.
const Framed = struct {
    const Context = core.Context(Framed);

    state: struct { bar: core.Entity(elements.TitleBar), clicks: u32 = 0 },

    pub fn rename(framed: *Framed, context: *Context) void {
        framed.state.clicks += 1;
        // Gone when this returns.
        var room: [32]u8 = undefined;
        const clicks = framed.state.clicks;
        const title = std.fmt.bufPrintSentinel(&room, "renamed {d}", .{clicks}, 0) catch
            unreachable;
        context.ask_window_in(.main, .{ .title = title });
        context.notify();
    }

    pub fn describe(framed: *const Framed, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{});
        try builder.leaf(.{ .view = framed.state.bar.view() });
        // As wide as the window, and it says how the window is.
        const is_maximized = context.window_state().is_maximized;
        try builder.leaf(.{
            .style = .{ .grow = 1 },
            .fill = .{ .red = if (is_maximized) 200 else 100, .green = 0, .blue = mark },
            .on_click = context.on(.rename),
        });
        builder.close();
    }
};

const FramedCase = struct {
    ui: runtime.Ui,
    app: runtime.HeadlessApp,
    page: core.Entity(Framed),
    time_ns: u64 = 0,

    const size: platform.Size = .{ .width = 300, .height = 200 };
    const screen: platform.Size = .{ .width = 800, .height = 600 };

    fn init(case: *FramedCase, allocator: std.mem.Allocator, has_title_bars: bool) !void {
        case.time_ns = 0;
        case.ui = try .init(allocator, .{
            .entities = &.{ .of(Framed, 1), .of(elements.TitleBar, 1) },
            .limits = .{ .nodes = 32, .keys = 8 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer case.ui.deinit(allocator);
        const bar = try case.ui.create(elements.TitleBar, .{ .data = .{ .title = "" } });
        case.page = try case.ui.create(Framed, .{ .state = .{ .bar = bar } });
        case.ui.show(case.page);
        case.app = try .init(allocator, .{
            .size = size,
            .screen = screen,
            .has_title_bars = has_title_bars,
        });
    }

    fn deinit(case: *FramedCase, allocator: std.mem.Allocator) void {
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
    }

    /// Returns what the app asked of the desktop meanwhile.
    fn run(case: *FramedCase, inputs: []const platform.Input) ![]const runtime.HeadlessApp.Asked {
        var script: [32]platform.Moment = undefined;
        for (script[0 .. inputs.len + 4], 0..) |*moment, index| {
            case.time_ns += 10 * std.time.ns_per_ms;
            moment.* = .{ .time_ns = case.time_ns };
            if (index < inputs.len) moment.event = .{ .input = inputs[index] };
        }
        try case.app.run(case.ui.view(), script[0 .. inputs.len + 4]);
        // Far enough that the next press is not the second one of these.
        case.time_ns += std.time.ns_per_s;
        return case.app.commands[0..case.app.command_count];
    }

    /// The box under the bar in the last frame: how wide it is and what it says.
    fn box(case: *const FramedCase) ?scene.Primitive {
        for (case.app.shown()) |primitive| {
            if (primitive.color.blue == mark and primitive.color.green == 0) return primitive;
        }
        return null;
    }
};

fn move(x: f32, y: f32) platform.Input {
    return .{ .pointer_moved = .{ .x = x, .y = y } };
}

fn is_same(asked: stdx.WindowCommand, wanted: stdx.WindowCommand) bool {
    return std.meta.eql(asked, wanted);
}

fn check_controls(allocator: std.mem.Allocator) !void {
    var case: FramedCase = undefined;
    try case.init(allocator, false);
    defer case.deinit(allocator);
    const bar_y: f32 = elements.TitleBar.height / 2;
    const button_width: f32 = elements.TitleBar.height + 4;
    const right: f32 = FramedCase.size.width;
    const right_large: f32 = FramedCase.screen.width;
    // Pressed twice in the same place, the window takes the whole screen, and the view that shows
    // how the window is changes in the same frame as its size.
    const twice = [_]platform.Input{ enter(50, bar_y), press, release, press, release };
    const large = try case.run(&twice);
    try expect(large.len == 1, error.NotMaximized);
    try expect(is_same(large[0].what, .{ .maximize = true }), error.NotMaximized);
    const box = case.box() orelse return error.StateNotShown;
    try expect(box.bounds[2] == FramedCase.screen.width, error.NotMaximized);
    try expect(box.color.red == 200, error.StateNotShown);
    // And back, with the button of the bar, in the same run: each run opens the window again.
    const both = try case.run(&(twice ++ [_]platform.Input{
        move(right_large - 1.5 * button_width, bar_y), press, release,
    }));
    try expect(both.len == 2 and is_same(both[1].what, .{ .maximize = false }), error.NotRestored);
    const small = case.box() orelse return error.NotRestored;
    try expect(small.bounds[2] == right and small.color.red == 100, error.NotRestored);
    // A little is the hand that shakes, and more than that pulls the window, once.
    const still = try case.run(&.{ enter(50, bar_y), press, move(52, bar_y), release });
    try expect(still.len == 0, error.MovedTooSoon);
    const pulled = try case.run(&.{
        enter(50, bar_y), press, move(60, bar_y), move(90, bar_y), release,
    });
    try expect(pulled.len == 1 and pulled[0].what == .move, error.NotMoved);
    // A press on a button of the bar does not pull the window, wherever it goes then.
    const minimize_x = right - 2.5 * button_width;
    const missed = try case.run(&.{ enter(minimize_x, bar_y), press, move(50, bar_y), release });
    try expect(missed.len == 0, error.ButtonMovedTheWindow);
    const minimized = try case.run(&.{ enter(minimize_x, bar_y), press, release });
    try expect(minimized.len == 1 and minimized[0].what == .minimize, error.NotMinimized);
    try check_edges(&case);
    // Where the desktop has its own bar there is none of the app, and the edges are not its own.
    var other: FramedCase = undefined;
    try other.init(allocator, true);
    defer other.deinit(allocator);
    const none = try other.run(&.{ enter(right - 1, bar_y), press, release });
    try expect(none.len == 1 and none[0].what == .title, error.BarWhereTheDesktopHasOne);
    try expect(std.mem.eql(u8, none[0].what.title, "renamed 1"), error.TitleNotChanged);
}

fn check_edges(case: *FramedCase) !void {
    const right: f32 = FramedCase.size.width;
    const bottom: f32 = FramedCase.size.height;
    const clicks = case.ui.read(case.page).?.state.clicks;
    const Edge = struct { x: f32, y: f32, edge: stdx.WindowEdge };
    for ([_]Edge{
        .{ .x = 100, .y = 1, .edge = .top },
        .{ .x = 100, .y = bottom - 1, .edge = .bottom },
        .{ .x = 1, .y = 100, .edge = .left },
        .{ .x = right - 1, .y = 100, .edge = .right },
        .{ .x = 10, .y = 1, .edge = .top_left },
        .{ .x = right - 1, .y = 10, .edge = .top_right },
        .{ .x = 1, .y = bottom - 10, .edge = .bottom_left },
        .{ .x = right - 10, .y = bottom - 1, .edge = .bottom_right },
    }) |each| {
        const asked = try case.run(&.{ enter(each.x, each.y), press, release });
        const wanted: stdx.WindowCommand = .{ .pull = each.edge };
        try expect(asked.len == 1 and is_same(asked[0].what, wanted), error.NotPulled);
    }
    const now = case.ui.read(case.page).?.state.clicks;
    try expect(now == clicks, error.EdgeAlsoClicked);
    const menu = try case.run(&.{ enter(50, 17), .{ .button_pressed = .right } });
    const wanted: stdx.WindowCommand = .{ .show_menu = .{ 50, 17 } };
    try expect(menu.len == 1 and is_same(menu[0].what, wanted), error.MenuNotShown);
    const renamed = try case.run(&.{ enter(100, 100), press, release, press, release });
    try expect(renamed.len == 2, error.TitleNotChanged);
    for (renamed, now + 1..) |asked, number| {
        var room: [32]u8 = undefined;
        const title = std.fmt.bufPrint(&room, "renamed {d}", .{number}) catch unreachable;
        try expect(asked.what == .title, error.TitleNotChanged);
        try expect(std.mem.eql(u8, asked.what.title, title), error.TitleNotChanged);
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        ledger_path = words[2];
    } else if (words.len != 1) return error.WrongArguments;
    var debug: std.heap.DebugAllocator(.{}) = .init;
    check(debug.allocator()) catch |failure| {
        std.debug.print("windows: {s}\n", .{@errorName(failure)});
        return failure;
    };
    check_controls(debug.allocator()) catch |failure| {
        std.debug.print("windows: controls: {s}\n", .{@errorName(failure)});
        return failure;
    };
    look_at_the_past(debug.allocator()) catch |failure| {
        std.debug.print("windows: at another moment: {s}\n", .{@errorName(failure)});
        return failure;
    };
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    std.debug.print("windows: each window hears its own input, shares changes and rests\n", .{});
    const checks = [_][]const u8{ "windows.script", "windows.controls" };
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}
