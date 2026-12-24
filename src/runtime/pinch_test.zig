//! Two fingers over a touchpad, and the keys that are held, as an app hears them (ADR 0109).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

/// A picture of 100 by 50 inside of a box of 200 by 200, and both hear the fingers.
const Page = struct {
    state: struct {
        zoom: f32 = 1,
        steps: u32 = 0,
        last: ?core.Pinched = null,
        around: u32 = 0,
        held: stdx.Modifiers = .{},
        told: u32 = 0,
    } = .{},
    data: struct { seen_caps: *bool },

    /// What it points to belongs to the test.
    pub fn deinit(_: *Page) void {}

    pub fn pinch(page: *Page, context: *core.Context(Page), pinched: core.Pinched) void {
        page.state.zoom *= pinched.scale;
        page.state.steps += 1;
        page.state.last = pinched;
        context.notify();
    }

    pub fn pinch_around(page: *Page, _: *core.Context(Page), _: core.Pinched) void {
        page.state.around += 1;
    }

    pub fn hold(page: *Page, _: *core.Context(Page), held: stdx.Modifiers) void {
        page.state.held = held;
        page.state.told += 1;
    }

    pub fn describe(
        page: *const Page,
        context: *const core.Context(Page),
        builder: *core.Builder,
    ) !void {
        page.data.seen_caps.* = context.has_caps_lock();
        // The first one is as large as the window.
        try builder.open(.{});
        try builder.open(.{
            .key = 1,
            .style = .{ .width = .{ .points = 200 }, .height = .{ .points = 200 } },
            .keys = &.{ .on_pinch = context.on(.pinch_around) },
        });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 50 } },
            .keys = &.{ .on_pinch = context.on(.pinch) },
        });
        builder.close();
        builder.close();
    }
};

fn run(inputs: []const platform.Input, seen_caps: *bool) !@FieldType(Page, "state") {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{ .data = .{ .seen_caps = seen_caps } });
    ui.hear_modifiers(page.on(.hold));
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var script: [16]platform.Moment = undefined;
    for (inputs, script[0..inputs.len], 1..) |input, *moment, index| {
        moment.* = .{ .time_ns = index * 20_000_000, .event = .{ .input = input } };
    }
    script[inputs.len] = .{ .time_ns = (inputs.len + 2) * 20_000_000 };
    try app.run(ui.view(), script[0 .. inputs.len + 1]);
    return ui.store.read(page).?.state;
}

test "pinch: the closest one hears each step, and where the pointer is" {
    var seen_caps = false;
    const state = try run(&.{
        .{ .pinched = .{ .what = .begin } },
        .{ .pointer_entered = .{ .x = 25, .y = 25 } },
        .{ .pinched = .{ .what = .begin } },
        .{ .pinched = .{ .what = .change, .scale = 1.5 } },
        .{ .pinched = .{ .what = .change, .scale = 2 } },
        .{ .pinched = .{ .what = .end } },
        .{ .pointer_moved = .{ .x = 25, .y = 150 } },
        .{ .pinched = .{ .what = .begin } },
        .{ .pointer_moved = .{ .x = 300, .y = 300 } },
        .{ .pinched = .{ .what = .begin } },
    }, &seen_caps);
    try expect_equal(4, state.steps);
    try expect_equal(3, state.zoom);
    try expect_equal(.end, state.last.?.what);
    try std.testing.expectApproxEqAbs(0.25, state.last.?.fraction_x(), 0.001);
    try std.testing.expectApproxEqAbs(0.5, state.last.?.fraction_y(), 0.001);
    try expect_equal(1, state.around);
}

test "keys: an app hears which modifiers are held, and that none is without the focus" {
    var seen_caps = false;
    const held = try run(&.{
        .focus_gained,
        .{ .modifiers_changed = .{ .ctrl = true } },
        .{ .modifiers_changed = .{ .ctrl = true } },
        .{ .modifiers_changed = .{ .ctrl = true, .shift = true } },
        .{ .caps_lock_changed = true },
    }, &seen_caps);
    try expect_equal(stdx.Modifiers{ .ctrl = true, .shift = true }, held.held);
    try expect_equal(2, held.told);
    try expect_equal(true, seen_caps);
    const left = try run(&.{
        .focus_gained,
        .{ .modifiers_changed = .{ .ctrl = true } },
        .{ .caps_lock_changed = true },
        .focus_lost,
    }, &seen_caps);
    try expect_equal(stdx.Modifiers{}, left.held);
    try expect_equal(2, left.told);
    try expect_equal(false, seen_caps);
}
