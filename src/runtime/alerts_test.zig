//! What is said of a page whose alert and whose status change.

const std = @import("std");
const core = @import("core");
const Alerts = @import("alerts.zig").Alerts;
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const Page = struct {
    state: struct { status: Words = .none, alert: Words = .none } = .{},

    const Words = enum(u8) { none, saved, full };

    pub fn show(page: *Page, context: *core.Context(Page), shown: u16) void {
        const status: u8 = @truncate(shown);
        const alert: u8 = @intCast(shown >> 8);
        page.state = .{ .status = @fromBackingInt(status), .alert = @fromBackingInt(alert) };
        context.notify();
    }

    pub fn describe(page: *const Page, _: *const core.Context(Page), builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 } });
        try add(builder, .status, page.state.status);
        try add(builder, .alert, page.state.alert);
        builder.close();
    }

    fn add(builder: *core.Builder, role: core.Role, words: Words) !void {
        try builder.leaf(.{ .style = .{ .grow = 1 } });
        try builder.say(.{ .role = role, .name = switch (words) {
            .none => "",
            .saved => "Saved",
            .full => "The disk is full",
        } });
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    alerts: Alerts = .{},
    rooms: [2][Alerts.text_max]u8 = undefined,
    found: [2]Alerts.Alert = undefined,

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)} });
        errdefer ui.deinit(allocator);
        const page = try ui.store.create(Page, .{});
        ui.show(page);
        return .{ .ui = ui, .app = try .init(allocator, .{}), .page = page };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn shows(case: *Case, status: Page.Words, alert: Page.Words) ![]const Alerts.Alert {
        const shown = @as(u16, @backingInt(alert)) << 8 | @backingInt(status);
        _ = case.ui.store.dispatch(case.page.on_with(.show, shown));
        const start_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        try case.app.run(case.ui.view(), &.{
            .{ .time_ns = start_ns },
            .{ .time_ns = start_ns + 1 },
            .{ .time_ns = start_ns + 2 },
        });
        const reading = case.ui.read(.main).?;
        return case.alerts.news(&reading, .main, &case.rooms, &case.found);
    }
};

test "alerts: what is new is said once, and not what the window opened with" {
    var case: Case = try .init();
    defer case.deinit();
    try expect_equal(0, (try case.shows(.saved, .none)).len);
    try expect_equal(0, (try case.shows(.saved, .none)).len);
    const full = try case.shows(.saved, .full);
    try expect_equal(1, full.len);
    try expect(full[0].is_urgent);
    try std.testing.expectEqualStrings("The disk is full", full[0].text);
    try expect_equal(0, (try case.shows(.saved, .full)).len);
    // Nothing to say is no news, and the same words are news again after it.
    try expect_equal(0, (try case.shows(.none, .none)).len);
    const both = try case.shows(.saved, .saved);
    try expect_equal(2, both.len);
    try expect(both[0].is_urgent and !both[1].is_urgent);
    // The next window in its place opens with what it shows.
    case.alerts.forget(.main);
    try expect(!case.alerts.knows(.main));
    try expect_equal(0, (try case.shows(.full, .full)).len);
}
