//! What a popup that is out of a low window says, as in a bar.

const std = @import("std");
const core = @import("core");
const files = @import("test_fonts");
const Alerts = @import("alerts.zig").Alerts;
const Person = @import("person.zig").Person;
const Ui = @import("app_ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

/// With a view that floats under it.
const Bar = struct {
    state: struct { search: core.Entity(Search) },

    pub fn describe(bar: *const Bar, _: *const core.Context(Bar), builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 } });
        try builder.leaf(.{
            .view = bar.state.search.view(),
            .floats = true,
            .style = .{ .position = .absolute, .inset = .{ .top = .{ .points = 30 } } },
        });
        builder.close();
    }
};

const Search = struct {
    state: struct { count: u32 = 0 } = .{},

    pub fn find(search: *Search, context: *core.Context(Search)) void {
        search.state.count = 3;
        context.notify();
    }

    pub fn describe(
        search: *const Search,
        _: *const core.Context(Search),
        builder: *core.Builder,
    ) !void {
        const words = if (search.state.count == 0) "Looking" else "Three found";
        try builder.leaf(.{ .style = .{ .padding = .all(8) }, .text = .{ .bytes = words } });
        try builder.say(.{ .role = .status });
    }
};

test "alerts: what is said in a popup out of a low window is heard, and is found where it is" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Bar, 1), .of(Search, 1) },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    const search = try ui.create(Search, .{});
    ui.show(try ui.create(Bar, .{ .state = .{ .search = search } }));
    var person: Person = try .init_with(allocator, &ui, .{
        .size = .{ .width = 200, .height = 30 },
        .has_popups = true,
    });
    defer person.deinit();
    try person.waits(50);
    try expect_equal(1, person.app.popups_opened);
    var alerts: Alerts = .{};
    var rooms: [2][Alerts.text_max]u8 = undefined;
    var found: [2]Alerts.Alert = undefined;
    const before = ui.reading(.main).?;
    _ = alerts.news(&before, .main, &rooms, &found);
    _ = ui.inner.store.dispatch(search.on(.find));
    try person.waits(50);
    const after = ui.reading(.main).?;
    const status = after.thing_named("Three found").?;
    const news = alerts.news(&after, .main, &rooms, &found);
    try expect_equal(1, news.len);
    try std.testing.expect(after.access(status).states.is_seen);
    try expect_equal(status, after.thing_at(20, 48).?);
}
