//! Checks several windows (U9, ADR 0041) in an app without a screen: two windows that show the
//! same counter, each with a box that adds to it, and a third one that the app opens and closes
//! while it runs. Each window gets only its own input, a change reaches every window that shows
//! it, a window at rest draws nothing, and closing one leaves the others working.
//!
//! windows [--ledger FILE]

const std = @import("std");
const core = @import("core");
const ledger = @import("ledger");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");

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
        context.open_window(2, page.state.third, .{ .title = "third", .width = 40, .height = 40 });
    }

    pub fn close_third(_: *Page, context: *Context) void {
        context.close_window(2);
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
        case.ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(Dialog, 2), .of(Counter, 1) },
            .limits = .{ .nodes = 16, .keys = 8 },
            .fonts = null,
            .windows = 3,
        });
        errdefer case.ui.deinit(allocator);
        case.counter = try case.ui.store.create(Counter, .{ .state = .{} });
        case.dialog = try case.ui.store.create(Dialog, .{ .state = .{ .counter = case.counter } });
        const third = try case.ui.store.create(Dialog, .{ .state = .{ .counter = case.counter } });
        case.page = try case.ui.store.create(Page, .{ .state = .{
            .counter = case.counter,
            .third = third,
        } });
        case.ui.show(case.page);
        case.ui.show_in(1, case.dialog);
        case.ui.tell_closed(1, case.page, .dialog_closed);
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
        return case.ui.store.read(case.page).?.state;
    }

    fn count(case: *const Case) u8 {
        return case.ui.store.read(case.counter).?.state.count;
    }

    /// Whether a window paints the counter with this number.
    fn shows_count(case: *const Case, window: u8, expected: u8) bool {
        for (case.app.shown_in(window)) |primitive| {
            const color = primitive.color;
            if (color.blue == mark and color.green == 0 and color.red == expected) return true;
        }
        return false;
    }
};

const Step = struct { window: u8 = 0, event: platform.Event };

fn input(window: u8, value: platform.Input) Step {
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
        input(1, enter(side / 2, below)),
        input(1, press),
        input(1, release),
    });
    try expect(case.page_state().added == 0, error.ClickInTheOtherWindow);
    try expect(case.ui.store.read(case.dialog).?.state.added == 1, error.ClickInTheOtherWindow);
    try expect(case.shows_count(0, 1) and case.shows_count(1, 1), error.ChangeNotInBothWindows);
    // Keys go to the window with the focus. What only the first window shows changes, and the
    // second one, at rest, draws nothing more than in a run where nothing happens: each run
    // opens the windows again, and each one draws its first frame then.
    const empty = try case.frames_of(&.{});
    const before = case.app.frames_in;
    try case.run(&.{
        input(0, .focus_gained),
        input(0, key("tab")),
        input(0, release_key),
        input(0, key("tab")),
        input(0, release_key),
        input(0, key("space")),
        input(0, release_key),
    });
    try expect(case.page_state().is_lit, error.KeyInTheOtherWindow);
    try expect(case.ui.store.read(case.dialog).?.state.added == 1, error.KeyInTheOtherWindow);
    try expect(case.app.frames_in[0] > before[0] + empty[0], error.RestingWindowDrew);
    try expect(case.app.frames_in[1] == before[1] + empty[1], error.RestingWindowDrew);
    // Pressed in one window and let go in the other is no click.
    try case.run(&.{
        input(0, enter(side / 2, below)),
        input(0, press),
        input(1, enter(side / 2, below)),
        input(1, release),
    });
    try expect(case.count() == 1, error.HeldAcrossWindows);
    // The second one closes, the app hears it, and the first one goes on alone. A closed window
    // draws nothing, not even what each run opens with.
    const open_frames = case.app.frames_in;
    try case.run(&.{
        .{ .window = 1, .event = .close_requested },
        input(0, enter(side / 2, below)),
        input(0, press),
        input(0, release),
    });
    try expect(case.page_state().dialog_closed, error.CloseNotHeard);
    try expect(case.page_state().added == 1 and case.count() == 2, error.FirstWindowStopped);
    try expect(case.shows_count(0, 2), error.FirstWindowStopped);
    try expect(case.app.frames_in[1] <= open_frames[1] + empty[1], error.ClosedWindowDrew);
    const closed_frames = case.app.frames_in;
    try case.run(&.{input(0, enter(side / 2, below))});
    try expect(case.app.frames_in[1] == closed_frames[1], error.ClosedWindowDrew);
    try open_and_close(&case);
}

/// The app opens the third window while it runs, and it shows the counter as it is. Then the app
/// closes it, and it draws no more.
fn open_and_close(case: *Case) !void {
    try expect(case.app.frames_in[2] == 0, error.NotOpened);
    const open_box = 3 * side + side / 2;
    const shut_box = 4 * side + side / 2;
    try case.run(&.{ input(0, enter(side / 2, open_box)), input(0, press), input(0, release) });
    try expect(case.app.frames_in[2] > 0, error.NotOpened);
    try expect(case.shows_count(2, case.count()), error.NotOpened);
    try case.run(&.{ input(0, enter(side / 2, shut_box)), input(0, press), input(0, release) });
    const shut_frames = case.app.frames_in[2];
    try case.run(&.{input(0, enter(side / 2, side + side / 2))});
    try expect(case.app.frames_in[2] == shut_frames, error.NotClosedByTheApp);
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
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    std.debug.print("windows: each window hears its own input, shares changes and rests\n", .{});
    if (ledger_path) |path| try ledger.write(init.io, path, &.{"windows.script"});
}
