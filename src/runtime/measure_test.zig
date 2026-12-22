//! A view that lays out by its own size, as a chart or a treemap does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const Chart = struct {
    const Context = core.Context(Chart);

    state: struct {},
    /// The sizes that it saw, one each time that it was described.
    data: struct { seen: *std.ArrayList(?[2]f32) },

    pub fn deinit(_: *Chart) void {}

    pub fn describe(chart: *const Chart, context: *const Context, builder: *core.Builder) !void {
        chart.data.seen.appendAssumeCapacity(context.size_of(1));
        try builder.open(.{ .style = .{ .padding = .all(10) } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .grow = 1 },
            .keys = &.{ .measures_size = true },
        });
        builder.close();
    }
};

test "measure: a view that measures a box is described again when the box changes size" {
    const allocator = std.testing.allocator;
    var seen: std.ArrayList(?[2]f32) = try .initCapacity(allocator, 16);
    defer seen.deinit(allocator);
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Chart, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Chart, .{ .state = .{}, .data = .{ .seen = &seen } }));
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 60 } });
    defer app.deinit(allocator);
    const wide: platform.Geometry = .{ .size = .{ .width = 200, .height = 60 }, .scale_120 = 120 };
    try app.run(ui.view(), &.{
        .{ .time_ns = 1 },
        .{ .time_ns = 2 },
        .{ .time_ns = 3, .event = .{ .geometry = wide } },
        .{ .time_ns = 4 },
        .{ .time_ns = 5 },
    });
    // First nothing is known; after the first layout it is, and after the window grows too.
    const items = seen.items;
    try expect_equal(null, items[0]);
    try expect_equal([2]f32{ 80, 40 }, items[1].?);
    try expect_equal([2]f32{ 180, 40 }, items[items.len - 1].?);
    try expect_equal(3, items.len);
}

/// Ten rows of 10 in a list that shows three.
const Rows = struct {
    const Context = core.Context(Rows);

    state: struct { scrolled: ?[2]f64 = null, other: ?[2]f64 = null } = .{},

    pub fn ask(rows: *Rows, context: *Context) void {
        rows.state = .{ .scrolled = context.scroll_of(1), .other = context.scroll_of(2) };
    }

    pub fn describe(_: *const Rows, _: *const Context, builder: *core.Builder) !void {
        const rows = try builder.open_rows(.{
            .key = 1,
            .style = .{ .height = .{ .points = 30 } },
            .scroll = &.{},
        }, .{ .count = 10, .row_height = 10 });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = 2 + row,
            .style = .{ .height = .{ .points = 10 } },
        });
        builder.close();
    }
};

test "measure: a view knows how far its list is scrolled" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Rows, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const rows = try ui.store.create(Rows, .{});
    ui.show(rows);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 30 } });
    defer app.deinit(allocator);
    for ([_]f32{ 0, 24, 1_000 }, [_]f64{ 0, 24, 70 }, 1..) |distance, wanted, turn| {
        const time_ns = turn * std.time.ns_per_s;
        try app.run(ui.view(), &.{
            .{ .time_ns = time_ns, .event = .{ .input = .{
                .pointer_entered = .{ .x = 5, .y = 5 },
            } } },
            .{ .time_ns = time_ns + 1 },
            .{ .time_ns = time_ns + 2, .event = .{ .input = .{
                .scrolled = .{ .x = 0, .y = distance },
            } } },
            .{ .time_ns = time_ns + 3 },
            .{ .time_ns = time_ns + 4 },
        });
        _ = ui.store.dispatch(rows.on(.ask));
        const state = ui.store.read(rows).?.state;
        try expect_equal([2]f64{ 0, wanted }, state.scrolled);
        try expect_equal(null, state.other);
    }
}
