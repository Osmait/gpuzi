//! Two windows of one app: what happens in one of them, or after one closes, stays out of the
//! other.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const loop_zig = @import("loop.zig");
const WindowIndex = stdx.WindowIndex;
const expect_equal = std.testing.expectEqual;

/// A box as large as its window that hears what is over it and shows a notice.
const Spot = struct {
    const Context = core.Context(Spot);

    state: struct {
        came: u32 = 0,
        went: u32 = 0,
        is_dropping: bool = false,
        ticket: u32 = 0,
    } = .{},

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

    pub fn describe(_: *const Spot, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 100 } },
            .keys = &.{
                .takes_focus = true,
                .on_hover = context.on_hover(.hover, 0),
                .on_drop = context.on(.dropped),
                .on_drop_over = context.on_hover(.drop_over, 0),
            },
        });
    }
};

/// What the desktop was asked.
const Desktop = struct {
    raised: ?WindowIndex = null,
    maximized: ?WindowIndex = null,

    fn opener(desktop: *Desktop) loop_zig.Opener {
        return .{
            .context = desktop,
            .open = &open,
            .close = &close,
            .control = &control,
            .raise = &raise,
            .name = &name,
        };
    }

    fn open(_: *anyopaque, _: WindowIndex, _: loop_zig.WindowOptions) loop_zig.OpenError!void {}
    fn close(_: *anyopaque, _: WindowIndex) void {}

    fn control(context: *anyopaque, window: WindowIndex, command: stdx.WindowCommand) void {
        const desktop: *Desktop = @ptrCast(@alignCast(context));
        if (command == .maximize) desktop.maximized = window;
    }

    fn raise(context: *anyopaque, window: WindowIndex, _: [:0]const u8) void {
        const desktop: *Desktop = @ptrCast(@alignCast(context));
        desktop.raised = window;
    }

    fn name(_: *anyopaque, _: WindowIndex) []const u8 {
        return "";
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
        for (&case.spots) |*spot| spot.* = try case.ui.store.create(Spot, .{});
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
        case.app.content.clear();
        _ = try view.draw(view.context, .{
            .time_ns = 0,
            .geometry = .{ .size = .{ .width = 100, .height = 100 }, .scale_120 = 120 },
            .glyphs = &case.app.target.glyphs,
            .window = window,
        }, &case.app.content);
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
