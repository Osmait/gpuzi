//! The orders: the table of the app, where each row is an element, and the long list, where only
//! the rows that are seen exist.

const std = @import("std");
const gpuzi = @import("gpuzi");
const data = @import("dashboard_data.zig");
const parts = @import("dashboard_parts.zig");
const Builder = gpuzi.Builder;
const Order = data.Order;

pub const row_height = 52;
pub const header_height = 44;
const columns = [_]struct { title: []const u8, left: f32 }{
    .{ .title = "ORDER", .left = 24 },
    .{ .title = "CUSTOMER", .left = 140 },
    .{ .title = "STATUS", .left = 440 },
    .{ .title = "PROGRESS", .left = 600 },
};

/// One row of the table. It is a view, so the mouse over it paints nothing else again.
pub const Row = struct {
    const Context = gpuzi.Context(Row);

    state: struct { index: u32 },

    pub fn describe(row: *const Row, _: *const Context, builder: *Builder) !void {
        try describe_row(builder, 0, row.state.index);
    }
};

fn describe_row(builder: *Builder, key: u64, index: u32) parts.Error!void {
    const order: Order = .of(index);
    var buffer: [64]u8 = undefined;
    try builder.open(.{
        .key = key,
        .style = .{ .height = parts.points(row_height), .shrink = 0 },
        .fill = data.white,
        .hovered_fill = data.row_hover,
    });
    const number = data.print(&buffer, "#{d}", .{order.number});
    try builder.leaf(parts.label(24, 0, number, .{ .line = 51, .color = data.muted }));
    const initials = order.customer.initials(&buffer);
    const face = parts.at(140, 11.5, 28, 28);
    try builder.leaf(parts.avatar(face, 28, initials, order.customer.avatar));
    try builder.leaf(parts.label(180, 0, order.customer.name(&buffer), .{ .line = 51 }));
    const status = order.status;
    try builder.leaf(parts.pill(440, 14.5, 10, status.label(), status.pill()));
    try builder.open(.{
        .style = parts.at(600, 22.5, 120, 6),
        .fill = data.track,
        .radius = 3,
    });
    const done = 1.2 * @as(f32, @floatFromInt(order.progress));
    try builder.leaf(.{ .style = parts.at(0, 0, done, 6), .fill = data.primary, .radius = 3 });
    builder.close();
    try builder.leaf(.{
        .style = at_right(51),
        .text = parts.text(order.amount(&buffer), .{
            .line = 51,
            .weight = .semibold,
            .alignment = .end,
        }),
    });
    try describe_rule(builder, data.row_rule);
    builder.close();
}

fn at_right(height: f32) gpuzi.Style {
    return .{
        .position = .absolute,
        .inset = .{ .right = parts.points(24), .top = parts.points(0) },
        .width = parts.points(120),
        .height = parts.points(height),
    };
}

fn describe_rule(builder: *Builder, color: gpuzi.Color) parts.Error!void {
    try builder.leaf(.{
        .style = .{
            .position = .absolute,
            .inset = .{
                .left = parts.points(0),
                .right = parts.points(0),
                .bottom = parts.points(0),
            },
            .height = parts.points(1),
        },
        .fill = color,
    });
}

fn describe_header(
    builder: *Builder,
    radius: f32,
    is_sorted: bool,
    sort: gpuzi.Handler,
) parts.Error!void {
    try builder.open(.{
        .style = .{ .height = parts.points(header_height), .shrink = 0 },
        .fill = data.header_fill,
        .radius = radius,
    });
    // A radius is of the four corners, and here the lower ones are square.
    if (radius > 0) try builder.leaf(.{
        .style = .{
            .margin = .{ .top = radius },
            .height = parts.points(header_height - radius),
        },
        .fill = data.header_fill,
    });
    const look: parts.Look = .{
        .size = 12,
        .line = header_height - 1,
        .color = data.muted,
        .weight = .semibold,
    };
    for (columns) |column| try builder.leaf(parts.label(column.left, 0, column.title, look));
    var last = look;
    last.alignment = .end;
    if (is_sorted) last.color = data.primary;
    try builder.leaf(.{
        .style = at_right(header_height),
        .text = parts.text("AMOUNT", last),
        .on_click = sort,
    });
    try describe_rule(builder, data.rule);
    builder.close();
}

pub const Orders = struct {
    const Context = gpuzi.Context(Orders);

    state: struct {
        field: gpuzi.Entity(gpuzi.TextField),
        is_sorted: bool = false,
        shown: [data.Status.all.len]bool = @splat(true),
        count: u32,
        /// Its page is the one that is seen. Otherwise it filters when it is.
        is_seen: bool = true,
        is_stale: bool = false,
    },
    data: struct { rows: []const gpuzi.Entity(Row), visible: []u32 },

    pub fn deinit(_: *Orders) void {
        // What it points to belongs to `main`, which outlives it.
    }

    pub fn sort(orders: *Orders, context: *Context) void {
        orders.state.is_sorted = !orders.state.is_sorted;
        orders.filter(context);
    }

    pub fn show(orders: *Orders, context: *Context, is_seen: bool) void {
        orders.state.is_seen = is_seen;
        if (is_seen and orders.state.is_stale) orders.filter(context);
    }

    /// The text, the statuses or the order changed.
    pub fn filter(orders: *Orders, context: *Context) void {
        // Who types on another page does not wait for orders that nobody sees.
        orders.state.is_stale = !orders.state.is_seen;
        if (orders.state.is_stale) return;
        const wanted = context.read(orders.state.field).?.text();
        var count: u32 = 0;
        for (0..orders.data.rows.len) |index| {
            const order: Order = .of(@intCast(index));
            if (!orders.state.shown[@backingInt(order.status)]) continue;
            if (!order.matches(wanted)) continue;
            orders.data.visible[count] = @intCast(index);
            count += 1;
        }
        if (orders.state.is_sorted) data.sort(orders.data.visible[0..count]);
        orders.state.count = count;
        context.notify();
    }

    pub fn describe(orders: *const Orders, context: *const Context, builder: *Builder) !void {
        try builder.open(parts.card);
        try describe_header(builder, 12, orders.state.is_sorted, context.on(.sort));
        for (orders.data.visible[0..orders.state.count]) |index| try builder.leaf(.{
            .key = index + 1,
            .view = orders.data.rows[index].view(),
        });
        builder.close();
    }
};

/// The other scenario: a list as long as one wants.
pub const List = struct {
    const Context = gpuzi.Context(List);

    state: struct { is_sorted: bool = false } = .{},
    /// By amount. The order of the data needs no table.
    data: struct { sorted: []const u32 },

    pub fn deinit(_: *List) void {
        // What it points to belongs to `main`, which outlives it.
    }

    pub fn sort(list: *List, context: *Context) void {
        list.state.is_sorted = !list.state.is_sorted;
        context.notify();
    }

    pub fn describe(list: *const List, context: *const Context, builder: *Builder) !void {
        try builder.open(.{ .fill = data.white });
        try describe_header(builder, 0, list.state.is_sorted, context.on(.sort));
        const sorted = list.data.sorted;
        const rows = try builder.open_rows(.{
            .key = 1,
            .style = .{
                .grow = 1,
                .basis = parts.points(0),
                .min_height = parts.points(0),
            },
            .scroll = &.{ .thumb = data.control_border },
        }, .{ .count = @intCast(sorted.len), .row_height = row_height });
        for (rows.first..rows.end) |place| {
            const index: u32 = if (list.state.is_sorted) sorted[place] else @intCast(place);
            try describe_row(builder, index + 1, index);
        }
        builder.close();
        builder.close();
    }
};
