//! What is around the content: the side bar, the top bar with its live switch, and the menu.

const std = @import("std");
const gpuzi = @import("gpuzi");
const data = @import("dashboard_data.zig");
const parts = @import("dashboard_parts.zig");
const Builder = gpuzi.Builder;
const Metrics = @import("dashboard_cards.zig").Metrics;
const points = parts.points;

const sidebar_width = 240;
const topbar_height = 64;

pub const Shell = struct {
    const Context = gpuzi.Context(Shell);

    state: struct {
        item: u32 = 0,
        is_menu_open: bool = false,
        topbar: gpuzi.Entity(Topbar),
        overview: gpuzi.Entity(Overview),
        messages: gpuzi.Entity(Messages),
    },

    pub fn show(shell: *Shell, context: *Context, item: u32) void {
        shell.state.item = item;
        context.notify();
        var lease = context.lease(shell.state.topbar).?;
        defer lease.release();
        lease.value.state.item = item;
        lease.context.notify();
        const orders = context.read(shell.state.overview).?.state.orders;
        var orders_lease = context.lease(orders).?;
        defer orders_lease.release();
        orders_lease.value.show(&orders_lease.context, item == 0);
    }

    pub fn toggle_menu(shell: *Shell, context: *Context) void {
        shell.state.is_menu_open = !shell.state.is_menu_open;
        context.notify();
    }

    pub fn describe(shell: *const Shell, context: *const Context, builder: *Builder) !void {
        try builder.open(.{ .style = .{ .direction = .row }, .fill = data.page_fill });
        try shell.describe_sidebar(context, builder);
        try builder.open(.{ .style = .{
            .grow = 1,
            .basis = points(0),
            .min_width = points(0),
        } });
        try builder.leaf(.{
            .style = .{ .height = points(topbar_height), .shrink = 0 },
            .view = shell.state.topbar.view(),
        });
        try shell.describe_content(builder);
        builder.close();
        if (shell.state.is_menu_open) try describe_menu(context, builder);
        builder.close();
    }

    fn describe_content(shell: *const Shell, builder: *Builder) !void {
        const item = shell.state.item;
        try builder.open(.{
            // Each page remembers where it was.
            .key = 100 + item,
            .style = .{
                .grow = 1,
                .basis = points(0),
                .min_height = points(0),
                .padding = .all(24),
            },
            .scroll = &.{},
        });
        if (item == 0) {
            try builder.leaf(.{ .view = shell.state.overview.view() });
        } else if (item == data.messages_item) {
            try builder.leaf(.{ .view = shell.state.messages.view() });
        } else try builder.leaf(.{
            .style = .{ .padding = .{ .top = 48 } },
            .text = parts.text("Nothing here yet", .{
                .color = data.muted,
                .alignment = .center,
            }),
        });
        builder.close();
    }

    fn describe_sidebar(shell: *const Shell, context: *const Context, builder: *Builder) !void {
        try builder.open(.{
            .style = .{ .width = points(sidebar_width), .shrink = 0 },
            .fill = data.ink,
        });
        try builder.leaf(.{
            .style = parts.at(20, 18, 28, 28),
            .fill = data.logo,
            .radius = 8,
        });
        const brand: parts.Look = .{ .size = 16, .color = data.white, .weight = .semibold };
        try builder.leaf(parts.label(60, 22, "Acme Analytics", brand));
        for (data.nav_items, 0..) |name, index| {
            const item: u32 = @intCast(index);
            const is_active = item == shell.state.item;
            try describe_item(builder, name, item, is_active, context.on_with(.show, item));
        }
        try describe_user(builder);
        builder.close();
    }

    fn describe_item(
        builder: *Builder,
        name: []const u8,
        item: u32,
        is_active: bool,
        handler: gpuzi.Handler,
    ) !void {
        const top = 80 + 44 * @as(f32, @floatFromInt(item));
        try builder.open(.{
            .style = parts.at(12, top, 216, 40),
            .fill = if (is_active) data.nav_active else .transparent,
            .hovered_fill = if (is_active) .transparent else data.nav_hover,
            .radius = 8,
            .on_click = handler,
        });
        try builder.leaf(.{
            .style = parts.at(16, 12, 16, 16),
            .fill = if (is_active) data.nav_icon_active else data.nav_icon,
            .radius = 4,
        });
        const color = if (is_active) data.white else data.nav_text;
        try builder.leaf(parts.label(44, 0, name, .{ .line = 40, .color = color }));
        if (item == data.messages_item) try builder.leaf(.{
            .style = .{
                .position = .absolute,
                .inset = .{ .right = points(12), .top = points(10) },
                .height = points(20),
                .padding = .{ .left = 7, .right = 7 },
            },
            .fill = data.badge,
            .radius = 10,
            .text = parts.text("3", .{
                .size = 12,
                .color = data.white,
                .weight = .semibold,
            }),
        });
        builder.close();
    }

    fn describe_user(builder: *Builder) !void {
        try builder.open(.{ .style = .{
            .position = .absolute,
            .inset = .{ .left = points(0), .right = points(0), .bottom = points(0) },
            .height = points(80),
        } });
        try builder.leaf(.{ .style = .{ .height = points(1) }, .fill = data.nav_active });
        try builder.leaf(parts.avatar(parts.at(20, 20, 32, 32), 32, "AL", data.user));
        const name: parts.Look = .{ .line = 18, .color = data.white };
        try builder.leaf(parts.label(64, 19, "Ada Lovelace", name));
        const role: parts.Look = .{ .size = 12, .line = 16, .color = data.nav_muted };
        try builder.leaf(parts.label(64, 37, "Admin", role));
        builder.close();
    }

    fn describe_menu(context: *const Context, builder: *Builder) !void {
        var menu = parts.card;
        menu.radius = 8;
        menu.border_width = 1;
        menu.border_color = data.rule;
        menu.style = .{
            .position = .absolute,
            .inset = .{ .right = points(20), .top = points(54) },
            .width = points(160),
            .padding = .all(4),
        };
        try builder.open(menu);
        for (data.menu_items) |name| try builder.leaf(.{
            .style = .{ .height = points(36), .padding = .{ .left = 8 } },
            .hovered_fill = data.row_rule,
            .radius = 6,
            .on_click = context.on(.toggle_menu),
            .text = parts.text(name, .{ .line = 36 }),
        });
        builder.close();
    }
};

pub const Topbar = struct {
    const Context = gpuzi.Context(Topbar);

    state: struct {
        item: u32 = 0,
        is_live: bool = false,
        tick: u64 = 0,
        timer: gpuzi.Timer = .none,
        field: gpuzi.Entity(gpuzi.TextField),
        metrics: gpuzi.Entity(Metrics),
        spinner: gpuzi.Entity(Spinner),
        shell: ?gpuzi.Entity(Shell) = null,
    },

    pub fn toggle_live(topbar: *Topbar, context: *Context) void {
        const is_live = !topbar.state.is_live;
        topbar.state.is_live = is_live;
        if (is_live) {
            // The app has two timers.
            topbar.state.timer = context.timers().every(
                context.on(.pass),
                100 * std.time.ns_per_ms,
            ) catch unreachable;
        } else {
            _ = context.timers().cancel(topbar.state.timer);
        }
        topbar.show_tick(context, 0);
        context.notify();
        var lease = context.lease(topbar.state.spinner).?;
        defer lease.release();
        lease.value.turn_on(&lease.context, is_live);
    }

    pub fn pass(topbar: *Topbar, context: *Context) void {
        topbar.show_tick(context, topbar.state.tick + 1);
    }

    fn show_tick(topbar: *Topbar, context: *Context, tick: u64) void {
        topbar.state.tick = tick;
        var lease = context.lease(topbar.state.metrics).?;
        defer lease.release();
        lease.value.state.tick = tick;
        lease.context.notify();
    }

    pub fn describe(topbar: *const Topbar, context: *const Context, builder: *Builder) !void {
        const state = &topbar.state;
        try builder.open(.{ .style = .{ .grow = 1 }, .fill = data.white });
        const title: parts.Look = .{ .size = 20, .line = 28, .weight = .semibold };
        try builder.leaf(parts.label(24, 18, data.nav_items[state.item], title));
        try builder.leaf(.{ .style = at_right(324, 14, 280, 36), .view = state.field.view() });
        try builder.open(.{ .style = at_right(264, 21, 40, 22) });
        try parts.toggle(builder, 0, 0, state.is_live, context.on(.toggle_live));
        builder.close();
        try builder.leaf(.{ .style = at_right(216, 20, 24, 24), .view = state.spinner.view() });
        const menu = state.shell.?.on(.toggle_menu);
        try builder.leaf(parts.button(at_right(84, 14, 96, 36), "Export", true, menu));
        try builder.leaf(parts.avatar(at_right(24, 14, 36, 36), 36, "AL", data.user));
        try builder.leaf(.{
            .style = .{
                .position = .absolute,
                .inset = .{ .left = points(0), .right = points(0), .bottom = points(0) },
                .height = points(1),
            },
            .fill = data.rule,
        });
        builder.close();
    }

    fn at_right(right: f32, top: f32, width: f32, height: f32) gpuzi.Style {
        return .{
            .position = .absolute,
            .inset = .{ .right = points(right), .top = points(top) },
            .width = points(width),
            .height = points(height),
        };
    }
};

/// A square that turns. gpuzi turns nothing, but a square with round corners is also what a circle
/// covers when it moves over a smaller square. Here the circle stops in enough places.
pub const Spinner = struct {
    const Context = gpuzi.Context(Spinner);

    state: struct {
        timer: gpuzi.Timer = .none,
        started_ns: u64 = 0,
        /// Of a turn.
        part: f32 = 0,
    } = .{},

    const period_ns = std.time.ns_per_s;
    const radius = 6;
    const stops = 5;

    fn turn_on(spinner: *Spinner, context: *Context, is_on: bool) void {
        const timers = context.timers();
        if (is_on) {
            // More often than any screen asks for a frame. The loop draws once for each of them.
            spinner.state = .{
                .timer = timers.every(
                    context.on(.turn),
                    2 * std.time.ns_per_ms,
                ) catch unreachable,
                .started_ns = timers.now_ns,
            };
        } else {
            _ = timers.cancel(spinner.state.timer);
            spinner.state = .{};
        }
        context.notify();
    }

    pub fn turn(spinner: *Spinner, context: *Context) void {
        const passed = (context.timers().now_ns - spinner.state.started_ns) % period_ns;
        spinner.state.part = @as(f32, @floatFromInt(passed)) / period_ns;
        context.notify();
    }

    pub fn describe(spinner: *const Spinner, _: *const Context, builder: *Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 } });
        defer builder.close();
        if (spinner.state.timer == .none) return;
        const angle = 2 * std.math.pi * spinner.state.part;
        const sine = @sin(angle);
        const cosine = @cos(angle);
        const step = (24 - 2 * radius) / @as(f32, stops - 1);
        for (0..stops * stops) |index| {
            const x = step * @as(f32, @floatFromInt(index % stops)) - radius;
            const y = step * @as(f32, @floatFromInt(index / stops)) - radius;
            try builder.leaf(.{
                .style = parts.at(
                    12 - radius + x * cosine - y * sine,
                    12 - radius + x * sine + y * cosine,
                    2 * radius,
                    2 * radius,
                ),
                .fill = data.primary,
                .radius = radius,
            });
        }
    }
};

/// The page with the cards and the orders. It never changes: each card is a view.
pub const Overview = struct {
    const Context = gpuzi.Context(Overview);
    const cards = @import("dashboard_cards.zig");
    const Orders = @import("dashboard_orders.zig").Orders;

    state: struct {
        metrics: gpuzi.Entity(Metrics),
        chart: gpuzi.Entity(cards.Chart),
        filters: gpuzi.Entity(cards.Filters),
        orders: gpuzi.Entity(Orders),
    },

    pub fn describe(overview: *const Overview, _: *const Context, builder: *Builder) !void {
        const state = &overview.state;
        try builder.open(.{ .style = .{ .gap = 16 } });
        try builder.leaf(.{ .view = state.metrics.view() });
        try builder.open(.{ .style = .{
            .direction = .row,
            .height = points(320),
            .gap = 16,
        } });
        try builder.leaf(.{
            .style = .{ .grow = 1, .basis = points(0), .min_width = points(0) },
            .view = state.chart.view(),
        });
        try builder.leaf(.{
            .style = .{ .width = points(336), .shrink = 0 },
            .view = state.filters.view(),
        });
        builder.close();
        try builder.leaf(.{ .view = state.orders.view() });
        builder.close();
    }
};

pub const Messages = struct {
    const Context = gpuzi.Context(Messages);

    state: struct { count: u32 },

    pub fn describe(messages: *const Messages, _: *const Context, builder: *Builder) !void {
        try builder.open(.{ .style = .{ .gap = 12 } });
        for (0..messages.state.count) |index| {
            try describe_message(builder, .of(@intCast(index)));
        }
        builder.close();
    }

    fn describe_message(builder: *Builder, message: data.Message) !void {
        var buffer: [data.Message.body_size_max]u8 = undefined;
        var card = parts.card;
        card.style = .{
            .direction = .row,
            .padding = .{ .left = 20, .top = 16, .right = 20, .bottom = 16 },
            .gap = 12,
            .align_items = .start,
        };
        try builder.open(card);
        const author = message.author;
        const face: gpuzi.Style = .{ .width = points(36), .height = points(36), .shrink = 0 };
        try builder.leaf(parts.avatar(face, 36, author.initials(&buffer), author.avatar));
        try builder.open(.{ .style = .{
            .grow = 1,
            .basis = points(0),
            .min_width = points(0),
        } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 8 } });
        const name = author.name(&buffer);
        try builder.leaf(.{ .text = parts.text(name, .{ .weight = .semibold }) });
        const format = "{d:0>2}:{d:0>2}";
        const time = data.print(&buffer, format, .{ message.hour, message.minute });
        try builder.leaf(.{ .text = parts.text(time, .{ .size = 13, .color = data.muted }) });
        builder.close();
        try builder.leaf(.{ .text = parts.text(message.body(&buffer), .{ .wraps = true }) });
        builder.close();
        builder.close();
    }
};
