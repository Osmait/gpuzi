//! The app that gui-bench draws with each framework, here with gpuzi, to compare them.
//!
//! dashboard-bench [--scenario app|list] [--rows N]
//!
//! What it looks like, with its texts and numbers, comes from https://github.com/zortax/gui-bench,
//! which is Apache 2.0. `bench/README.md` says how to run the comparison.

const std = @import("std");
const gpuzi = @import("gpuzi");
const cards = @import("dashboard_cards.zig");
const data = @import("dashboard_data.zig");
const orders_zig = @import("dashboard_orders.zig");
const parts = @import("dashboard_parts.zig");
const shell_zig = @import("dashboard_shell.zig");
const Orders = orders_zig.Orders;
const Row = orders_zig.Row;

pub const Scenario = enum { app, list };

pub const Arguments = struct { scenario: Scenario = .app, rows: u32 = 100 };

/// Each row of the table is a view, and no app has more than this.
const app_rows_max: u32 = 100_000;
/// Only the rows that are seen exist. It is the longest list that gui-bench asks for.
const list_rows_max: u32 = 1_000_000;

fn parse(words: []const [:0]const u8) !Arguments {
    var arguments: Arguments = .{};
    var index: usize = 1;
    while (index < words.len) : (index += 1) {
        const word = words[index];
        const equals = std.mem.findScalar(u8, word, '=');
        const name = word[0 .. equals orelse word.len];
        const value = if (equals) |place| word[place + 1 ..] else value: {
            index += 1;
            if (index == words.len) return error.NoValue;
            break :value words[index];
        };
        if (std.mem.eql(u8, name, "--scenario")) {
            arguments.scenario = std.meta.stringToEnum(Scenario, value) orelse
                return error.UnknownScenario;
        } else if (std.mem.eql(u8, name, "--rows")) {
            arguments.rows = try std.fmt.parseInt(u32, value, 10);
        } else return error.UnknownFlag;
    }
    const rows_max = switch (arguments.scenario) {
        .app => app_rows_max,
        .list => list_rows_max,
    };
    if (arguments.rows > rows_max) return error.TooManyRows;
    return arguments;
}

/// Room for all the rows and messages, which are there also when they are not seen. The page that
/// is not shown is kept if it fits too, so that going back to it is quick (ADR 0031).
fn limits_for(rows: u32) gpuzi.FrameLimits {
    return .{
        .nodes = 1_024 + 24 * rows,
        .views = 16 + rows,
        .descriptions = 1_024 + 16 * rows,
        .text_size = (64 << 10) + 512 * rows,
        .texts = 512 + 12 * rows,
        .glyphs = 16 * (512 + 48 * rows),
        .blocks = 512 + 6 * rows,
        .hit_areas = 4_096,
    };
}

fn create_field(ui: *gpuzi.Ui, gpa: std.mem.Allocator) !gpuzi.Entity(gpuzi.TextField) {
    var made: gpuzi.TextField = try .init(gpa, .{
        .bytes_max = 256,
        .placeholder = "Search customers",
        .text = .{ .size = 14, .line_height = 20.0 / 14.0, .color = data.ink },
        .placeholder_color = data.muted,
        .caret_color = data.ink,
        .box = .{
            .style = .{
                .height = parts.points(36),
                .padding = .{ .left = 12, .top = 8, .right = 12, .bottom = 8 },
            },
            .fill = data.header_fill,
            .radius = 8,
            .border_width = 1,
            .border_color = data.control_border,
        },
        .border_focused = data.primary,
    });
    return ui.create(gpuzi.TextField, made) catch |failure| {
        made.deinit();
        return failure;
    };
}

fn show_app(ui: *gpuzi.Ui, arena: std.mem.Allocator, gpa: std.mem.Allocator, count: u32) !void {
    const rows = try arena.alloc(gpuzi.Entity(Row), count);
    const visible = try arena.alloc(u32, count);
    for (rows, visible, 0..) |*row, *place, index| {
        row.* = try ui.create(Row, .{ .state = .{ .index = @intCast(index) } });
        place.* = @intCast(index);
    }
    const field = try create_field(ui, gpa);
    const metrics = try ui.create(cards.Metrics, .{});
    const chart = try ui.create(cards.Chart, .{});
    const orders = try ui.create(Orders, .{
        .state = .{ .field = field, .count = count },
        .data = .{ .rows = rows, .visible = visible },
    });
    const filters = try ui.create(cards.Filters, .{
        .state = .{ .chart = chart, .orders = orders, .field = field },
    });
    const topbar = try ui.create(shell_zig.Topbar, .{ .state = .{
        .field = field,
        .metrics = metrics,
        .spinner = try ui.create(shell_zig.Spinner, .{}),
    } });
    const shell = try ui.create(shell_zig.Shell, .{ .state = .{
        .topbar = topbar,
        .overview = try ui.create(shell_zig.Overview, .{ .state = .{
            .metrics = metrics,
            .chart = chart,
            .filters = filters,
            .orders = orders,
        } }),
        .messages = try ui.create(shell_zig.Messages, .{ .state = .{ .count = count } }),
    } });
    {
        var lease = ui.lease(topbar).?;
        defer lease.release();
        lease.value.state.shell = shell;
    }
    {
        var lease = ui.lease(field).?;
        defer lease.release();
        lease.value.state.on_change = orders.on(.filter);
    }
    ui.show(shell);
}

fn show_list(ui: *gpuzi.Ui, arena: std.mem.Allocator, count: u32) !void {
    const sorted = try arena.alloc(u32, count);
    for (sorted, 0..) |*place, index| place.* = @intCast(index);
    data.sort(sorted);
    ui.show(try ui.create(orders_zig.List, .{ .data = .{ .sorted = sorted } }));
}

/// The interface alone. What its views point to goes to `arena`.
pub fn create_ui(
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    arguments: Arguments,
) !*gpuzi.Ui {
    return create_ui_with(arena, gpa, arguments, .{ .families = &parts.families });
}

/// With fonts of its own, to be the same on every computer.
pub fn create_ui_with(
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    arguments: Arguments,
    fonts: gpuzi.FontOptions,
) !*gpuzi.Ui {
    const is_app = arguments.scenario == .app;
    const rows = if (is_app) arguments.rows else 0;
    const ui = try arena.create(gpuzi.Ui);
    ui.* = try .init(gpa, .{
        .entities = &.{
            .of(Row, @max(rows, 1)),
            .of(gpuzi.TextField, 1),
            .of(cards.Metrics, 1),
            .of(cards.Chart, 1),
            .of(cards.Filters, 1),
            .of(Orders, 1),
            .of(orders_zig.List, 1),
            .of(shell_zig.Topbar, 1),
            .of(shell_zig.Spinner, 1),
            .of(shell_zig.Overview, 1),
            .of(shell_zig.Messages, 1),
            .of(shell_zig.Shell, 1),
        },
        .limits = limits_for(rows),
        .fonts = fonts,
    });
    errdefer ui.deinit(gpa);
    if (is_app) {
        try show_app(ui, arena, gpa, rows);
    } else try show_list(ui, arena, arguments.rows);
    return ui;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try parse(try init.minimal.args.toSlice(arena));
    const is_app = arguments.scenario == .app;
    const ui = try create_ui(arena, init.gpa, arguments);
    defer ui.deinit(init.gpa);
    const app = try arena.create(gpuzi.App);
    try app.init(init.gpa, .{
        .title = if (is_app) "gui-bench app" else "gui-bench list",
        .app_id = "dev.gpuzi.dashboard",
        .size = .{ .width = 1280, .height = 800 },
        .background = data.page_fill,
    }, ui.view());
    defer app.deinit();
    try app.run();
}

test "dashboard: the flags are the ones of the others" {
    const expect_equal = std.testing.expectEqual;
    const list: Arguments = .{ .scenario = .list, .rows = 30 };
    try expect_equal(Arguments{}, try parse(&.{"x"}));
    try expect_equal(list, try parse(&.{ "x", "--scenario", "list", "--rows=30" }));
    try expect_equal(error.NoValue, parse(&.{ "x", "--rows" }));
    try expect_equal(error.UnknownFlag, parse(&.{ "x", "--row", "3" }));
    // The flags come in any order, and each scenario has its own limit.
    const long: Arguments = .{ .scenario = .list, .rows = list_rows_max };
    try expect_equal(long, try parse(&.{ "x", "--rows=1000000", "--scenario=list" }));
    try expect_equal(error.TooManyRows, parse(&.{ "x", "--rows=1000001", "--scenario=list" }));
    try expect_equal(error.TooManyRows, parse(&.{ "x", "--rows=100001" }));
    const widest: Arguments = .{ .rows = app_rows_max };
    try expect_equal(widest, try parse(&.{ "x", "--rows=100000" }));
    _ = data;
}
