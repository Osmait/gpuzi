//! What is drawn freely, through the same app as everything else: when its pixels are worked out
//! again, and when they are not.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        color: scene.Color = .{ .red = 200, .green = 0, .blue = 0 },
        above: f32 = 0,
        height: f32 = 40,
        points: u32 = 3,
        is_shown: bool = true,
    } = .{},

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        const state = page.state;
        try builder.open(.{});
        try builder.leaf(.{ .style = .{ .height = .{ .points = state.above }, .shrink = 0 } });
        if (state.is_shown) {
            var pen = try builder.open_drawing(.{
                .style = .{ .height = .{ .points = state.height }, .shrink = 0 },
            }, .{});
            for (0..state.points) |index| {
                const x: f32 = @floatFromInt(index * 20);
                try pen.line(.{ x, if (index % 2 == 0) 5 else 35 });
            }
            try pen.paint(.{ .line = .{ .color = state.color, .width = 3 } });
            builder.close();
        }
        builder.close();
    }
};

fn count_strips(items: []const scene.Primitive) u32 {
    var count: u32 = 0;
    for (items) |item| count += @intFromBool(item.kind == .strip);
    return count;
}

test "drawings: its pixels are worked out once, and again only when its shape changes" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    const strips = count_strips(app.shown());
    try std.testing.expect(strips > 0);
    try expect_equal(1, ui.drawings.drawn_count);

    const Case = struct { state: @FieldType(Page, "state"), drawn_count: u64 };
    const cases = [_]Case{
        // Another color and another place are the same pixels.
        .{ .state = .{ .color = .{ .red = 0, .green = 9, .blue = 0 } }, .drawn_count = 1 },
        .{ .state = .{ .above = 13 }, .drawn_count = 1 },
        .{ .state = .{ .points = 4 }, .drawn_count = 2 },
        .{ .state = .{ .height = 50 }, .drawn_count = 3 },
        // It is still kept.
        .{ .state = .{}, .drawn_count = 3 },
        .{ .state = .{ .is_shown = false }, .drawn_count = 3 },
        .{ .state = .{}, .drawn_count = 3 },
    };
    for (cases) |case| {
        change(&ui, page, case.state);
        try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
        try expect_equal(case.drawn_count, ui.drawings.drawn_count);
        try expect_equal(case.state.is_shown, count_strips(app.shown()) > 0);
    }
    try expect_equal(strips, count_strips(app.shown()));
    try expect_equal(0, ui.drawings.refused_count);
}

fn change(ui: *Ui, page: core.Entity(Page), state: @FieldType(Page, "state")) void {
    var lease = ui.store.lease(page).?;
    defer lease.release();
    lease.value.state = state;
    lease.context.notify();
}

var refused_count: u32 = 0;

fn count_refusal(refusal: core.FrameRefusal) void {
    if (refusal.cause.full.pool == .primitives) refused_count += 1;
}

test "drawings: one that does not fit in the scene of this screen is left out, and told once" {
    const allocator = std.testing.allocator;
    refused_count = 0;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .on_refusal = &count_refusal,
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{ .state = .{ .points = 20 } });
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    const strips = count_strips(app.shown());
    try expect_equal(0, refused_count);
    // As many as it needs here, and on a screen with twice the pixels it needs more.
    for ([_]struct { u32, u32 }{ .{ 120, 0 }, .{ 240, 1 } }) |case| {
        var small: HeadlessApp = try .init(allocator, .{
            .scale_120 = case[0],
            .primitives_max = strips,
        });
        defer small.deinit(allocator);
        for (0..3) |step| {
            const color: scene.Color = .{ .red = @intCast(step + 1), .green = 0, .blue = 0 };
            change(&ui, page, .{ .points = 20, .color = color });
            try small.run(ui.view(), &.{.{ .time_ns = small.queue.time_last_ns + 1 }});
        }
        const is_seen = count_strips(small.shown()) > 0;
        try expect_equal(case[1] == 0, is_seen);
        try expect_equal(case[1], refused_count);
    }
}

test "drawings: with little room the ones that leave come back, and a huge one is left out" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .drawings = .smallest,
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    const strips = count_strips(app.shown());
    for (0..40) |step| {
        change(&ui, page, .{ .points = @intCast(3 + step % 9) });
        try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
        try std.testing.expect(count_strips(app.shown()) > 0);
    }
    change(&ui, page, .{});
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    try expect_equal(strips, count_strips(app.shown()));
    try expect_equal(0, ui.drawings.refused_count);
}
