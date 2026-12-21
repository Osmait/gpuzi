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
