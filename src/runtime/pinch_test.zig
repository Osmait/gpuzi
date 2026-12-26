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
        /// The picture is as large as its zoom says.
        shrinks: bool = false,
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
        const zoom = if (page.state.shrinks) page.state.zoom else 1;
        try builder.leaf(.{
            .key = 2,
            .style = .{
                .width = .{ .points = 100 * zoom },
                .height = .{ .points = 50 * zoom },
            },
            .keys = &.{ .on_pinch = context.on(.pinch) },
        });
        builder.close();
        builder.close();
    }
};

const State = @FieldType(Page, "state");

fn run(inputs: []const platform.Input, seen_caps: *bool) !State {
    return run_from(.{}, inputs, seen_caps);
}

fn run_from(first: State, inputs: []const platform.Input, seen_caps: *bool) !State {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{
        .state = first,
        .data = .{ .seen_caps = seen_caps },
    });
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

test "pinch: who hears it begin hears all of it, also when it is not under the pointer any more" {
    var seen_caps = false;
    const step: platform.Input = .{ .pinched = .{ .what = .change, .scale = 0.5 } };
    const state = try run_from(.{ .shrinks = true }, &.{
        .{ .pointer_entered = .{ .x = 80, .y = 40 } },
        .{ .pinched = .{ .what = .begin } },
        step,
        step,
        step,
        .{ .pinched = .{ .what = .end } },
        // This one began where the picture is not, and it is of who is there.
        .{ .pinched = .{ .what = .begin } },
        .{ .pointer_moved = .{ .x = 1, .y = 1 } },
        step,
        .{ .pinched = .{ .what = .cancel } },
        // Nobody heard it begin.
        step,
    }, &seen_caps);
    try expect_equal(5, state.steps);
    try expect_equal(0.125, state.zoom);
    try expect_equal(.end, state.last.?.what);
    try expect_equal(3, state.around);
}

test "pinch: who hears it begin hears that nothing else comes, whatever happens to the window" {
    var seen_caps = false;
    const begin: platform.Input = .{ .pinched = .{ .what = .begin } };
    const step: platform.Input = .{ .pinched = .{ .what = .change, .scale = 2 } };
    const end: platform.Input = .{ .pinched = .{ .what = .end } };
    const enter: platform.Input = .{ .pointer_entered = .{ .x = 25, .y = 25 } };
    for ([_][]const platform.Input{
        &.{ enter, begin, step, .pointer_left, end },
        &.{ enter, begin, step, .{ .reset = .{} } },
        &.{ enter, begin, step, .pointer_left, end, enter, step },
    }) |inputs| {
        const state = try run(inputs, &seen_caps);
        try expect_equal(3, state.steps);
        try expect_equal(2, state.zoom);
        try expect_equal(.cancel, state.last.?.what);
        try std.testing.expectApproxEqAbs(0.5, state.last.?.fraction_x(), 0.001);
    }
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
