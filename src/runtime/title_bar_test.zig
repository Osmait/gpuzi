//! The title bar of the app below the buttons of a system that keeps its own, as a Mac does.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const loop_zig = @import("loop.zig");
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const TitleBar = elements.TitleBar;
const bar_key = 1;
const button_keys = [_]u64{ 2, 3, 4 };

const Page = struct {
    const Context = core.Context(Page);

    state: struct { bar: core.Entity(TitleBar) },

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column } });
        try builder.leaf(.{ .view = page.state.bar.view() });
        builder.close();
    }
};

test "title bar: below the buttons of the system there is nothing of the app, nor a second close" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Page, 1), .of(TitleBar, 1) },
        .limits = .{ .nodes = 32, .keys = 8 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    const bar = try ui.store.create(TitleBar, .{ .data = .{ .title = "Notes" } });
    ui.show(try ui.store.create(Page, .{ .state = .{ .bar = bar } }));
    const Seen = struct { taken: stdx.Size, height: f32, has_buttons: bool };
    for ([_]Seen{
        .{ .taken = .{ .width = 0, .height = 0 }, .height = 34, .has_buttons = true },
        .{ .taken = .{ .width = 76, .height = 28 }, .height = 34, .has_buttons = false },
        // As tall as what the system has there.
        .{ .taken = .{ .width = 76, .height = 52 }, .height = 52, .has_buttons = false },
    }) |case| {
        const geometry: platform.Geometry = .{
            .size = .{ .width = 400, .height = 100 },
            .scale_120 = 120,
            .state = .{ .has_title_bar = false, .system_buttons = case.taken },
        };
        try app.run(ui.view(), &.{
            .{ .time_ns = 1, .event = .{ .geometry = geometry } },
            .{ .time_ns = 2 },
            .{ .time_ns = 3 },
        });
        const frame = ui.frame_of(.main);
        const whole = frame.bounds(.{ .view = bar.view(), .key = bar_key }).?;
        try expect_equal(400, whole.width);
        try expect_equal(case.height, whole.height);
        for (button_keys) |key| {
            const found = frame.bounds(.{ .view = bar.view(), .key = key });
            try expect_equal(case.has_buttons, found != null);
        }
        // The title starts after them, and the bar itself is behind.
        const taken: f32 = @floatFromInt(case.taken.width);
        for (app.content.items()[1..]) |shape| try expect(shape.bounds[0] >= taken);
        try expect(app.content.items().len > 1);
        // All of it still pulls the window.
        try expect(frame.moves_window(200, 10));
    }
}

test "title bar: its buttons are where the person has them in other windows" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Page, 1), .of(TitleBar, 1) },
        .limits = .{ .nodes = 32, .keys = 8 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .sources = .{ .desktop = .{ .name = "Notes" }, .is_scripted = true },
    });
    defer ui.deinit(allocator);
    const bar = try ui.store.create(TitleBar, .{
        .data = .{ .title = "Notes", .buttons = .of_desktop },
    });
    ui.show(try ui.store.create(Page, .{ .state = .{ .bar = bar } }));
    try app.run(ui.view(), &.{
        .{ .time_ns = 1, .event = .{ .geometry = .{
            .size = .{ .width = 400, .height = 100 },
            .scale_120 = 120,
            .state = .{ .has_title_bar = false },
        } } },
        .{ .time_ns = 2, .event = .{ .desktop = .{ .title_buttons = .parse("close:maximize") } } },
        .{ .time_ns = 20_000_000 },
        .{ .time_ns = 40_000_000 },
    });
    const frame = ui.frame_of(.main);
    const place_of = struct {
        fn place_of(from: anytype, view: anytype, key: u64) ?[2]f32 {
            const found = from.bounds(.{ .view = view, .key = key }) orelse return null;
            return .{ found.x, found.x + found.width };
        }
    }.place_of;
    // The keys of minimize, maximize and close.
    try expect_equal(null, place_of(frame, bar.view(), 2));
    try expect_equal(400, place_of(frame, bar.view(), 3).?[1]);
    try expect_equal(0, place_of(frame, bar.view(), 4).?[0]);
}

/// What was asked for the first window.
const Asked = struct {
    maximized: ?bool = null,
    presses: u32 = 0,

    fn opener(asked: *Asked, is_chosen_by_person: bool) loop_zig.Opener {
        return .{
            .context = asked,
            .open = &open,
            .close = &close,
            .control = &control,
            .raise = &raise,
            .name = &name,
            .press_title_bar_twice = if (is_chosen_by_person) &press_twice else null,
        };
    }

    const Options = loop_zig.WindowOptions;

    fn open(_: *anyopaque, _: stdx.WindowIndex, _: Options) loop_zig.OpenError!void {}
    fn close(_: *anyopaque, _: stdx.WindowIndex) void {}
    fn raise(_: *anyopaque, _: stdx.WindowIndex, _: [:0]const u8) void {}

    fn name(_: *anyopaque, _: stdx.WindowIndex) []const u8 {
        return "";
    }

    fn control(context: *anyopaque, _: stdx.WindowIndex, command: stdx.WindowCommand) void {
        const asked: *Asked = @ptrCast(@alignCast(context));
        if (command == .maximize) asked.maximized = command.maximize;
    }

    fn press_twice(context: *anyopaque, _: stdx.WindowIndex) void {
        const asked: *Asked = @ptrCast(@alignCast(context));
        asked.presses += 1;
    }
};

test "title bar: a double press is of the person where they choose what it does" {
    const allocator = std.testing.allocator;
    for ([_]bool{ false, true }) |is_chosen_by_person| {
        var app: HeadlessApp = try .init(allocator, .{});
        defer app.deinit(allocator);
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(TitleBar, 1) },
            .limits = .{ .nodes = 32, .keys = 8 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        defer ui.deinit(allocator);
        const bar = try ui.store.create(TitleBar, .{ .data = .{ .title = "Notes" } });
        ui.show(try ui.store.create(Page, .{ .state = .{ .bar = bar } }));
        try app.run(ui.view(), &.{
            .{ .time_ns = 1, .event = .{ .geometry = .{
                .size = .{ .width = 400, .height = 100 },
                .scale_120 = 120,
                .state = .{ .has_title_bar = false },
            } } },
            .{ .time_ns = 2 },
            .{ .time_ns = 3 },
        });
        var asked: Asked = .{};
        const view = ui.view();
        view.windows.?(view.context, asked.opener(is_chosen_by_person));
        var state: platform.InputState = .{};
        for ([_]platform.Input{
            .{ .pointer_entered = .{ .x = 200, .y = 10 } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        }, 1..) |input, index| {
            state.apply(input);
            _ = view.input.?(view.context, .{
                .time_ns = index * 20 * std.time.ns_per_ms,
                .input = input,
                .state = &state,
            });
        }
        try expect_equal(@as(u32, @intFromBool(is_chosen_by_person)), asked.presses);
        try expect_equal(if (is_chosen_by_person) null else true, asked.maximized);
    }
}
