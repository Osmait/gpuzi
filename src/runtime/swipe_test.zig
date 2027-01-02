//! Two fingers that slide to a side over a touchpad, as an app hears them (ADR 0163).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

/// All of it hears the fingers. At the top there is something wide and low that scrolls to a side,
/// then something tall, and under them something that takes the wheel.
const Page = struct {
    state: struct {
        begun: u32 = 0,
        steps: u32 = 0,
        ended: u32 = 0,
        last: ?core.Swiped = null,
        wheeled: u32 = 0,
        across: f64 = 0,
        down: f64 = 0,
        /// It is not there any more once the fingers begin.
        goes: bool = false,
    } = .{},

    pub fn swipe(page: *Page, context: *core.Context(Page), swiped: core.Swiped) void {
        const state = &page.state;
        switch (swiped.what) {
            .begin => state.begun += 1,
            .change => state.steps += 1,
            .end, .cancel => state.ended += 1,
        }
        state.last = swiped;
        context.notify();
    }

    pub fn wheel(page: *Page, _: *core.Context(Page), _: core.Wheeled) void {
        page.state.wheeled += 1;
    }

    pub fn look(page: *Page, context: *core.Context(Page)) void {
        page.state.across = context.scroll_of(2).?[0];
        page.state.down = context.scroll_of(3).?[1];
    }

    pub fn describe(
        page: *const Page,
        context: *const core.Context(Page),
        builder: *core.Builder,
    ) !void {
        const is_there = !page.state.goes or page.state.begun == 0;
        try builder.open(.{
            .key = 1,
            .style = .{ .grow = 1 },
            .keys = &.{
                .on_swipe = if (is_there) context.on(.swipe) else null,
                .on_hover = context.on_hover(.hover, 0),
            },
        });
        defer builder.close();
        for ([_]struct { u64, core.Element }{
            .{ 2, .{ .scroll = &.{ .axes = .horizontal } } },
            .{ 3, .{ .scroll = &.{} } },
        }) |case| {
            const key, var element = case;
            element.key = key;
            element.style = .{ .height = .{ .points = 100 }, .shrink = 0 };
            try builder.open(element);
            try builder.leaf(.{ .style = .{
                .width = .{ .points = 1_000 },
                .height = .{ .points = 300 },
                .shrink = 0,
            } });
            builder.close();
        }
        try builder.leaf(.{
            .key = 4,
            .style = .{ .height = .{ .points = 50 }, .shrink = 0 },
            .keys = &.{ .on_wheel = context.on(.wheel) },
        });
    }

    pub fn hover(_: *Page, _: *core.Context(Page), _: core.Hovered) void {}
};

const State = @FieldType(Page, "state");

fn moves(x: f32, y: f32) platform.Input {
    return .{ .scrolled = .{ .x = x, .y = y } };
}

const begin: platform.Input = .{ .slid = .begin };
const lift: platform.Input = .{ .slid = .lift };
const rest: platform.Input = .{ .slid = .rest };

/// With the pointer at this height, and 10 ms between two things.
fn run(first: State, y: f32, inputs: []const platform.Input) !State {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{ .state = first });
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var script: [24]platform.Moment = undefined;
    script[0] = .{
        .time_ns = 50_000_000,
        .event = .{ .input = .{ .pointer_entered = .{ .x = 50, .y = y } } },
    };
    for (inputs, script[1..][0..inputs.len], 1..) |input, *moment, index| {
        moment.* = .{ .time_ns = 50_000_000 + index * 10_000_000, .event = .{ .input = input } };
    }
    script[inputs.len + 1] = .{ .time_ns = 900_000_000 };
    try app.run(ui.view(), script[0 .. inputs.len + 2]);
    _ = ui.store.dispatch(page.on(.look));
    return ui.store.read(page).?.state;
}

test "swipe: who asks hears how far they went, how fast, and that they went up" {
    const state = try run(.{}, 280, &.{
        begin,        moves(-2, 0), moves(-3, 1), moves(-10, 2), moves(-10, 30), lift,
        // What goes on by itself is of nobody, until it ends.
        moves(-9, 0), moves(-5, 0), rest,
    });
    try expect_equal(1, state.begun);
    try expect_equal(2, state.steps);
    try expect_equal(1, state.ended);
    try expect_equal(.end, state.last.?.what);
    try expect_equal(25, state.last.?.x);
    // The last steps are 10 points in 10 ms.
    try std.testing.expect(state.last.?.speed > 700 and state.last.?.speed <= 1_000);
}

test "swipe: up and down scrolls all that it moved, also the first points" {
    const state = try run(.{}, 150, &.{ begin, moves(1, 2), moves(0, 3), moves(-40, 10), lift });
    try expect_equal(0, state.begun);
    try expect_equal(15, state.down);
    const short = try run(.{}, 150, &.{ begin, moves(0, 2), rest });
    try expect_equal(2, short.down);
}

test "swipe: what scrolls to that side goes first, and has all of the fingers" {
    // It can only go 100 points, and what is left after them is of nobody.
    const inside = try run(.{}, 50, &.{ begin, moves(60, 0), moves(60, 0), moves(60, 0), lift });
    try expect_equal(0, inside.begun);
    try expect_equal(100, inside.across);
    // At its start it cannot go that way.
    const edge = try run(.{}, 50, &.{ begin, moves(-60, 0), moves(200, 0), rest });
    try expect_equal(1, edge.begun);
    try expect_equal(0, edge.across);
    try expect_equal(-140, edge.last.?.x);
}

test "swipe: a wheel, what takes the wheel and a key that is held have nothing of it" {
    const wheel = try run(.{}, 280, &.{ moves(-60, 0), moves(-60, 0) });
    try expect_equal(0, wheel.begun);
    const map = try run(.{}, 220, &.{ begin, moves(-60, 0), rest });
    try expect_equal(0, map.begun);
    try expect_equal(1, map.wheeled);
    const held = try run(.{}, 280, &.{
        .focus_gained, .{ .modifiers_changed = .{ .ctrl = true } }, begin, moves(-60, 0), rest,
    });
    try expect_equal(0, held.begun);
}

test "swipe: who hears them begin hears one end, whatever happens" {
    const step = moves(-20, 0);
    for ([_]struct { []const platform.Input, core.Swiped.What }{
        .{ &.{ begin, step, .pointer_left }, .cancel },
        .{ &.{ begin, step, .{ .reset = .{} } }, .cancel },
        .{ &.{ begin, step, .{ .slid = .cancel } }, .cancel },
        .{ &.{ begin, step, begin, moves(0, 9), rest }, .cancel },
        .{ &.{ begin, step, rest, moves(0, 9) }, .end },
        .{ &.{ begin, step, lift, rest, lift }, .end },
    }) |case| {
        const state = try run(.{}, 280, case[0]);
        try expect_equal(1, state.begun);
        try expect_equal(1, state.ended);
        try expect_equal(case[1], state.last.?.what);
    }
    const gone = try run(.{ .goes = true }, 280, &.{ begin, step, step, step, lift });
    try expect_equal(1, gone.ended);
    try expect_equal(.cancel, gone.last.?.what);
}

test "swipe: who stops before the fingers go up throws nothing" {
    const stays: platform.Input = .{ .pointer_moved = .{ .x = 50, .y = 280 } };
    const state = try run(.{}, 280, &([_]platform.Input{ begin, moves(-20, 0), moves(-20, 0) } ++
        @as([9]platform.Input, @splat(stays)) ++ [_]platform.Input{lift}));
    try expect_equal(40, state.last.?.x);
    try expect_equal(0, state.last.?.speed);
}
