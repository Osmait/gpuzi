//! How hard a trackpad is pressed, as an app hears it (ADR 0129).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

/// A file of 100 by 50 that opens with a click and is only looked at with a deep one.
const Page = struct {
    state: struct { opened: u32 = 0, steps: u32 = 0, last: ?core.Pushed = null } = .{},

    pub fn open(page: *Page, _: *core.Context(Page)) void {
        page.state.opened += 1;
    }

    pub fn push(page: *Page, _: *core.Context(Page), pushed: core.Pushed) void {
        page.state.steps += 1;
        page.state.last = pushed;
    }

    pub fn describe(
        _: *const Page,
        context: *const core.Context(Page),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .direction = .column } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 50 } },
            .on_click = context.on(.open),
            .keys = &.{ .on_push = context.on(.push) },
        });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 50 } },
            .keys = &.{ .on_push = context.on(.push) },
        });
        builder.close();
    }
};

fn run(inputs: []const platform.Input) !@FieldType(Page, "state") {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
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

test "push: what did not hear it start does not hear the rest" {
    const crossed = try run(&.{
        .{ .pointer_entered = .{ .x = 300, .y = 300 } },
        .{ .pushed = .{ .depth = .click } },
        .{ .pushed = .{ .depth = .none } },
    });
    try expect_equal(0, crossed.steps);
}

test "push: a click is still one, and after a deep press letting go is none" {
    const clicked = try run(&.{
        .{ .pushed = .{ .depth = .click } },
        .{ .pointer_entered = .{ .x = 25, .y = 25 } },
        .{ .button_pressed = .left },
        .{ .pushed = .{ .depth = .click, .amount = 0.5 } },
        .{ .button_released = .left },
        .{ .pushed = .{ .depth = .none } },
    });
    try expect_equal(1, clicked.opened);
    try expect_equal(2, clicked.steps);
    try expect_equal(.none, clicked.last.?.depth);

    // It ends for who heard it, although the pointer is somewhere else by then.
    const left = try run(&.{
        .{ .pointer_entered = .{ .x = 25, .y = 25 } },
        .{ .button_pressed = .left },
        .{ .pushed = .{ .depth = .deep, .amount = 0.25 } },
        // It is over another one that hears it, and this step is of neither.
        .{ .pointer_moved = .{ .x = 25, .y = 75 } },
        .{ .pushed = .{ .depth = .deep, .amount = 0.5 } },
        .{ .button_released = .left },
        .{ .pushed = .{ .depth = .none } },
        .{ .pushed = .{ .depth = .none } },
    });
    try expect_equal(2, left.steps);
    try expect_equal(.none, left.last.?.depth);
    // And also when the window is told that nothing is held any more.
    const lost = try run(&.{
        .{ .pointer_entered = .{ .x = 25, .y = 25 } },
        .{ .pushed = .{ .depth = .deep, .amount = 0.25 } },
        .{ .reset = .{ .lost_count = 1, .pointer = null } },
    });
    try expect_equal(2, lost.steps);
    try expect_equal(.none, lost.last.?.depth);

    const looked = try run(&.{
        .{ .pointer_entered = .{ .x = 25, .y = 25 } },
        .{ .button_pressed = .left },
        .{ .pushed = .{ .depth = .click, .amount = 1 } },
        .{ .pushed = .{ .depth = .deep, .amount = 0.25 } },
        .{ .button_released = .left },
        .{ .pointer_moved = .{ .x = 300, .y = 300 } },
        .{ .pushed = .{ .depth = .deep, .amount = 1 } },
    });
    try expect_equal(0, looked.opened);
    try expect_equal(2, looked.steps);
    const last = looked.last.?;
    try expect_equal(.deep, last.depth);
    try expect_equal(0.25, last.amount);
    try std.testing.expectApproxEqAbs(0.25, last.fraction_x(), 0.001);
    try std.testing.expectApproxEqAbs(0.5, last.fraction_y(), 0.001);
}

test "push: when the pointer leaves it is over, and another element hears the next one" {
    const state = try run(&.{
        .{ .pointer_entered = .{ .x = 25, .y = 25 } },
        .{ .pushed = .{ .depth = .deep, .amount = 0.25 } },
        .pointer_left,
        .{ .pointer_entered = .{ .x = 25, .y = 75 } },
        .{ .pushed = .{ .depth = .click, .amount = 0.5 } },
    });
    try expect_equal(3, state.steps);
    try expect_equal(.click, state.last.?.depth);
}
