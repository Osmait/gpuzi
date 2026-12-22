//! The cards above the orders: the numbers, the chart and the filters.

const gpuzi = @import("gpuzi");
const data = @import("dashboard_data.zig");
const parts = @import("dashboard_parts.zig");
const Builder = gpuzi.Builder;
const Orders = @import("dashboard_orders.zig").Orders;

const title: parts.Look = .{ .size = 16, .line = 22, .weight = .semibold };

pub const Metrics = struct {
    const Context = gpuzi.Context(Metrics);

    /// Zero is what it shows when nothing is live.
    state: struct { tick: u64 = 0 } = .{},

    pub fn describe(metrics: *const Metrics, _: *const Context, builder: *Builder) !void {
        try builder.open(.{ .style = .{
            .direction = .row,
            .height = parts.points(112),
            .gap = 16,
        } });
        for (&data.kpis, 0..) |*kpi, index| {
            var card = parts.card;
            card.style = .{
                .grow = 1,
                .basis = parts.points(0),
                .min_width = parts.points(0),
            };
            card.clips = true;
            try builder.open(card);
            var buffer: [32]u8 = undefined;
            const value = data.kpi_value(&buffer, @intCast(index), metrics.state.tick);
            try describe_kpi(builder, kpi, value);
            builder.close();
        }
        builder.close();
    }

    fn describe_kpi(builder: *Builder, kpi: *const data.Kpi, value: []const u8) !void {
        const small: parts.Look = .{ .size = 13, .line = 18, .color = data.muted };
        try builder.leaf(parts.label(20, 18, kpi.label, small));
        const large: parts.Look = .{ .size = 24, .line = 32, .weight = .bold };
        try builder.leaf(parts.label(20, 40, value, large));
        const colors = if (kpi.is_up) data.good else data.bad;
        try builder.leaf(parts.pill(20, 78, 8, kpi.delta, colors));
        for (kpi.spark, 0..) |height, index| try builder.leaf(.{
            .style = .{
                .position = .absolute,
                .inset = .{
                    .right = parts.points(20 + 9 * @as(f32, @floatFromInt(11 - index))),
                    .top = parts.points(92 - height),
                },
                .width = parts.points(6),
                .height = parts.points(height),
            },
            .fill = data.spark,
            .radius = 2,
        });
    }
};

pub const Chart = struct {
    const Context = gpuzi.Context(Chart);

    state: struct { series: u32 = 0, compares: bool = false } = .{},

    const base = 300;

    pub fn select(chart: *Chart, context: *Context, series: u32) void {
        chart.state.series = series;
        context.notify();
    }

    pub fn describe(chart: *const Chart, context: *const Context, builder: *Builder) !void {
        var card = parts.card;
        card.style = .{ .grow = 1 };
        card.clips = true;
        try builder.open(card);
        try builder.leaf(parts.label(20, 20, "Revenue", title));
        try chart.describe_segments(context, builder);
        for ([_]f32{ 84, 138, 192, 246 }) |top| try builder.leaf(.{
            .style = parts.at(20, top, 600, 1),
            .fill = data.grid,
        });
        for (0..data.chart_bars) |index| try chart.describe_bar(builder, @intCast(index));
        builder.close();
    }

    fn describe_segments(chart: *const Chart, context: *const Context, builder: *Builder) !void {
        try builder.open(.{
            .style = .{
                .direction = .row,
                .position = .absolute,
                .inset = .{ .right = parts.points(20), .top = parts.points(16) },
                .padding = .all(2),
            },
            .fill = data.page_fill,
            .radius = 8,
        });
        for (data.segments, 0..) |name, index| {
            const is_selected = index == chart.state.series;
            try builder.leaf(.{
                .style = .{ .width = parts.points(64), .height = parts.points(28) },
                .fill = if (is_selected) data.white else .transparent,
                .radius = 6,
                .shadow = if (is_selected) parts.shadow_small else .none,
                .on_click = context.on_with(.select, @intCast(index)),
                .text = parts.text(name, .{
                    .size = 13,
                    .line = 28,
                    .color = if (is_selected) data.ink else data.muted,
                    .weight = .semibold,
                    .alignment = .center,
                }),
            });
        }
        builder.close();
    }

    fn describe_bar(chart: *const Chart, builder: *Builder, index: u32) !void {
        const left = 20 + 25 * @as(f32, @floatFromInt(index));
        const series = chart.state.series;
        const now = data.bar_height(series, index);
        if (!chart.state.compares) {
            return describe_column(builder, left + 4, 17, now, data.bar);
        }
        const before = data.previous_height(series, index);
        try describe_column(builder, left + 3, 8, before, data.bar_previous);
        try describe_column(builder, left + 13, 8, now, data.bar);
    }

    fn describe_column(
        builder: *Builder,
        left: f32,
        width: f32,
        height: f32,
        color: gpuzi.Color,
    ) !void {
        try builder.leaf(.{
            .style = parts.at(left, base - height, width, height),
            .fill = color,
            .radius = 4,
        });
    }
};

pub const Filters = struct {
    const Context = gpuzi.Context(Filters);

    state: struct {
        shown: [data.Status.all.len]bool = @splat(true),
        compares: bool = false,
        chart: gpuzi.Entity(Chart),
        orders: gpuzi.Entity(Orders),
        field: gpuzi.Entity(gpuzi.TextField),
    },

    pub fn toggle_status(filters: *Filters, context: *Context, status: u32) void {
        filters.state.shown[status] = !filters.state.shown[status];
        filters.tell_orders(context);
        context.notify();
    }

    pub fn toggle_compare(filters: *Filters, context: *Context) void {
        filters.state.compares = !filters.state.compares;
        var lease = context.lease(filters.state.chart).?;
        defer lease.release();
        lease.value.state.compares = filters.state.compares;
        lease.context.notify();
        context.notify();
    }

    pub fn reset(filters: *Filters, context: *Context) void {
        filters.state.shown = @splat(true);
        filters.state.compares = false;
        {
            var lease = context.lease(filters.state.chart).?;
            defer lease.release();
            lease.value.state = .{};
            lease.context.notify();
        }
        {
            var lease = context.lease(filters.state.field).?;
            defer lease.release();
            // Nothing is always short enough.
            lease.value.set_text(&lease.context, "") catch unreachable;
        }
        filters.tell_orders(context);
        context.notify();
    }

    fn tell_orders(filters: *Filters, context: *Context) void {
        var lease = context.lease(filters.state.orders).?;
        defer lease.release();
        lease.value.state.shown = filters.state.shown;
        lease.value.filter(&lease.context);
    }

    pub fn describe(filters: *const Filters, context: *const Context, builder: *Builder) !void {
        var card = parts.card;
        card.style = .{ .grow = 1 };
        try builder.open(card);
        try builder.leaf(parts.label(20, 20, "Filters", title));
        for (data.Status.all, filters.state.shown) |status, is_shown| {
            const handler = context.on_with(.toggle_status, @backingInt(status));
            try describe_check(builder, status, is_shown, handler);
        }
        try builder.leaf(parts.label(20, 196, "Compare to previous period", .{ .line = 28 }));
        const compare = context.on(.toggle_compare);
        try parts.toggle(builder, 276, 199, filters.state.compares, compare);
        const reset_place = parts.at(104, 264, 100, 36);
        try builder.leaf(parts.button(reset_place, "Reset", false, context.on(.reset)));
        try builder.leaf(parts.button(parts.at(216, 264, 100, 36), "Apply", true, null));
        builder.close();
    }

    /// gpuzi has no checkbox of its own.
    fn describe_check(
        builder: *Builder,
        status: data.Status,
        is_shown: bool,
        handler: gpuzi.Handler,
    ) !void {
        const top = 56 + 32 * @as(f32, @floatFromInt(@backingInt(status)));
        try builder.open(.{ .style = parts.at(20, top, 296, 32), .on_click = handler });
        try builder.leaf(.{
            .style = parts.at(0, 7, 18, 18),
            .fill = if (is_shown) data.primary else data.white,
            .radius = 4,
            .border_width = if (is_shown) 0 else 1,
            .border_color = data.control_border,
            .text = parts.text(if (is_shown) "✓" else "", .{
                .size = 12,
                .line = 18,
                .color = data.white,
                .weight = .bold,
                .alignment = .center,
            }),
        });
        try builder.leaf(parts.label(28, 0, status.label(), .{ .line = 32 }));
        builder.close();
    }
};
