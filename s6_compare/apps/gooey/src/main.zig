//! gooey under gui-bench: the analytics app and the long list, written the way the examples of
//! gooey are. A render function builds the whole window from the state, in every frame that gooey
//! asks for. Parts of gooey: boxes, one grid for the table, text input, checkbox, list, layers and
//! `animation.loop`. No box of gooey turns, so the turning square is painted by hand.

const std = @import("std");
const gooey = @import("gooey");
const components = @import("gooey-components");
const data = @import("data");
const ui = gooey.ui;
const Cx = gooey.Cx;
const Key = gooey.Key;
const Token = ui.ColorToken;

const row_height = 51;

const Row = struct {
    number: []const u8,
    initials: []const u8,
    name: []const u8,
    amount: []const u8,
    avatar: Token,
    status: data.Status,
    progress: f32,
};

const Message = struct {
    initials: []const u8,
    author: []const u8,
    time: []const u8,
    body: []const u8,
    avatar: Token,
};

pub const State = struct {
    is_list: bool = false,
    rows: []Row = &.{},
    messages: []Message = &.{},
    /// The rows in the order in which they are shown.
    order: []u32 = &.{},
    is_sorted: bool = false,
    nav: u32 = 0,
    search: []const u8 = "",
    is_live: bool = false,
    live_since: u64 = 0,
    tick: u64 = 0,
    turn: f32 = 0,
    series: u32 = 0,
    compares: bool = false,
    exports: bool = false,
    shown: [data.Status.all.len]bool = @splat(true),

    fn init(state: *State, process: gooey.Init, _: *gooey.Effects) void {
        state.create(process.io) catch |failure| std.debug.panic("no data: {t}", .{failure});
    }

    fn create(state: *State, io: std.Io) !void {
        var buffer: [4096]u8 = undefined;
        const line = try std.Io.Dir.cwd().readFile(io, "/proc/self/cmdline", &buffer);
        var arguments = std.mem.splitScalar(u8, line, 0);
        var count: u32 = 100;
        while (arguments.next()) |argument| {
            if (std.mem.eql(u8, argument, "--scenario")) {
                state.is_list = std.mem.eql(u8, arguments.next() orelse "", "list");
            }
            if (std.mem.eql(u8, argument, "--rows")) {
                count = try std.fmt.parseInt(u32, arguments.next() orelse "", 10);
            }
        }
        try state.fill(std.heap.page_allocator, count);
        state.sort(false);
    }

    fn fill(state: *State, gpa: std.mem.Allocator, count: u32) !void {
        // It lives as long as the process.
        const arena = try gpa.create(std.heap.ArenaAllocator);
        arena.* = .init(gpa);
        const allocator = arena.allocator();
        state.rows = try allocator.alloc(Row, count);
        state.messages = try allocator.alloc(Message, if (state.is_list) 0 else count);
        state.order = try allocator.alloc(u32, count);
        var buffer: [data.Message.body_size_max]u8 = undefined;
        for (state.rows, 0..) |*row, index| {
            const of: data.Order = .of(@intCast(index));
            row.* = .{
                .number = try std.fmt.allocPrint(allocator, "#{d}", .{of.number}),
                .initials = try allocator.dupe(u8, of.customer.initials(&buffer)),
                .name = try allocator.dupe(u8, of.customer.name(&buffer)),
                .amount = try allocator.dupe(u8, of.amount(&buffer)),
                .avatar = c(of.customer.avatar),
                .status = of.status,
                .progress = @floatFromInt(of.progress),
            };
        }
        for (state.messages, 0..) |*message, index| {
            const of: data.Message = .of(@intCast(index));
            const time = .{ of.hour, of.minute };
            message.* = .{
                .initials = try allocator.dupe(u8, of.author.initials(&buffer)),
                .author = try allocator.dupe(u8, of.author.name(&buffer)),
                .time = try std.fmt.allocPrint(allocator, "{d:0>2}:{d:0>2}", time),
                .body = try allocator.dupe(u8, of.body(&buffer)),
                .avatar = c(of.author.avatar),
            };
        }
    }

    fn sort(state: *State, is_sorted: bool) void {
        state.is_sorted = is_sorted;
        for (state.order, 0..) |*index, place| index.* = @intCast(place);
        if (is_sorted) data.sort(state.order);
    }

    pub fn toggle_sort(state: *State) void {
        state.sort(!state.is_sorted);
    }

    pub fn go(state: *State, index: u32) void {
        state.nav = index;
    }

    pub fn toggle_live(state: *State) void {
        state.is_live = !state.is_live;
        state.live_since = 0;
        state.tick = 0;
    }

    pub fn toggle_compare(state: *State) void {
        state.compares = !state.compares;
    }

    pub fn toggle_exports(state: *State) void {
        state.exports = !state.exports;
    }

    pub fn close_exports(state: *State) void {
        state.exports = false;
    }

    pub fn choose_series(state: *State, index: u32) void {
        state.series = index;
    }

    pub fn toggle_status(state: *State, index: u32) void {
        state.shown[index] = !state.shown[index];
    }

    pub fn reset(state: *State) void {
        state.shown = @splat(true);
        state.compares = false;
        state.series = 0;
        state.search = "";
        state.sort(false);
    }

    pub fn apply(_: *State) void {}
};

const limits: gooey.ResourceLimits = blk: {
    var value: gooey.ResourceLimits = .large;
    value.build = .ceiling;
    value.records = .ceiling;
    value.records.paint_record_count_frame_max = 200_000;
    break :blk value;
};

pub const App = gooey.App(State, render, .{
    .title = "gui-bench gooey",
    .width = 1280,
    .height = 800,
    .limits = limits,
    .keymap = gooey.keymaps.text_default,
    .on_init = State.init,
});

pub const main = App.main;

// The looks.
// gooey counts letters in whole points: 11 are the 14 pixels of the others, or nearly.

const ink = c(data.ink);
const muted = c(data.muted);
const white = c(data.white);
const primary = c(data.primary);

fn c(color: anytype) Token {
    return .{ .rgba = .{
        .r = @as(f32, @floatFromInt(color.red)) / 255.0,
        .g = @as(f32, @floatFromInt(color.green)) / 255.0,
        .b = @as(f32, @floatFromInt(color.blue)) / 255.0,
        .a = 1,
    } };
}

fn faded(color: Token, alpha: f32) Token {
    var result = color.rgba;
    result.a = alpha;
    return .{ .rgba = result };
}

const shadow_card: ui.Shadow = .{ .blur = 12, .offset_y = 4, .color = faded(ink, 0.10) };
const shadow_small: ui.Shadow = .{ .blur = 3, .offset_y = 1, .color = faded(ink, 0.25) };
const spacer = ui.box(.{ .style = .{ .width = .fill } }, .{});

fn size(width: f32, height: f32) ui.Style {
    return .{ .width = .{ .fixed = width }, .height = .{ .fixed = height } };
}

fn filled(width: f32, height: f32, color: Token, radius: f32) ui.Style {
    var style = size(width, height);
    style.background = color;
    style.corner_radius = .all(radius);
    return style;
}

fn rectangle(width: f32, height: f32, color: Token, radius: f32) ui.Box.Element(@TypeOf(.{})) {
    return ui.box(.{ .style = filled(width, height, color, radius) }, .{});
}

/// A text in the middle of a round box.
const Badge = struct {
    width: ?f32 = null,
    height: f32,
    padding: f32 = 0,
    text: []const u8,
    size: u16 = 9,
    ink: Token = white,
    fill: Token,

    pub fn render(badge: Badge, cx: *Cx) void {
        cx.render(ui.box(.{ .style = .{
            .width = if (badge.width) |width| .{ .fixed = width } else .fit,
            .height = .{ .fixed = badge.height },
            .padding = .symmetric(badge.padding, 0),
            .alignment = .center,
            .background = badge.fill,
            .corner_radius = .all(badge.height / 2),
        } }, .{ui.text(badge.text, .{
            .size = badge.size,
            .weight = .semibold,
            .color = badge.ink,
        })}));
    }
};

const Button = struct {
    key: []const u8,
    text: []const u8,
    width: f32,
    is_primary: bool,
    on_click: gooey.Handler,

    pub fn render(button: Button, cx: *Cx) void {
        var style = filled(button.width, 36, if (button.is_primary) primary else white, 8);
        style.alignment = .center;
        style.cursor = .pointer;
        if (!button.is_primary) style.border = .{ .color = c(data.control_border) };
        if (button.is_primary) style.shadow = shadow_small;
        cx.render(ui.box(.{
            .key = .{ .name = button.key },
            .style = style,
            .focusable = true,
            .on_click = button.on_click,
            .a11y = .{ .role = .button, .label = button.text },
        }, .{ui.text(button.text, .{
            .size = 11,
            .weight = .semibold,
            .color = if (button.is_primary) white else ink,
        })}));
    }
};

/// The one of gooey is taller, so this one has the size of the others.
const Switch = struct {
    key: []const u8,
    is_on: bool,
    on_click: gooey.Handler,

    pub fn render(toggle: Switch, cx: *Cx) void {
        var style = filled(40, 22, if (toggle.is_on) primary else c(data.control_border), 11);
        style.direction = .row;
        style.padding = .all(2);
        style.alignment.main = if (toggle.is_on) .end else .start;
        var knob = filled(18, 18, white, 9);
        knob.shadow = shadow_small;
        cx.render(ui.box(.{
            .key = .{ .name = toggle.key },
            .style = style,
            .focusable = true,
            .on_click = toggle.on_click,
            .a11y = .{ .role = .checkbox, .label = toggle.key, .checked = toggle.is_on },
        }, .{ui.box(.{ .style = knob }, .{})}));
    }
};

fn card(width: ui.Sizing, height: ui.Sizing) ui.Style {
    return .{
        .width = width,
        .height = height,
        .background = white,
        .corner_radius = .all(12),
        .shadow = shadow_card,
    };
}

// The window.

pub fn render(cx: *Cx) void {
    const state = cx.state(State);
    cx.render(ui.row(.{
        .width = .fill,
        .height = .fill,
        .background = if (state.is_list) white else c(data.page_fill),
    }, .{
        ui.when(state.is_list, show_list),
        ui.when(!state.is_list, show_sidebar),
        ui.when(!state.is_list, show_page),
    }));
}

fn show_sidebar(cx: *Cx) void {
    cx.render(ui.box(.{ .style = .{
        .width = .{ .fixed = 240 },
        .height = .fill,
        .background = ink,
    } }, .{
        ui.row(.{ .height = .{ .fixed = 80 }, .padding = .{ .left = 20, .top = 18 }, .gap = 12 }, .{
            rectangle(28, 28, c(data.logo), 8),
            ui.row(.{ .height = .{ .fixed = 28 }, .alignment = .center_cross }, .{
                ui.text("Acme Analytics", .{ .size = 12, .weight = .semibold, .color = white }),
            }),
        }),
        ui.box(.{ .style = .{ .width = .fill, .padding = .symmetric(12, 0), .gap = 4 } }, .{NavItems{}}),
        ui.box(.{ .style = .{ .height = .fill } }, .{}),
        ui.box(.{ .style = .{
            .width = .fill,
            .height = .{ .fixed = 1 },
            .background = c(data.nav_active),
        } }, .{}),
        ui.row(.{
            .height = .{ .fixed = 79 },
            .padding = .symmetric(20, 0),
            .gap = 12,
            .alignment = .center_cross,
        }, .{
            Badge{ .width = 32, .height = 32, .text = "AL", .size = 10, .fill = c(data.user) },
            ui.box(.{}, .{
                ui.text("Ada Lovelace", .{ .size = 11, .color = white }),
                ui.text("Admin", .{ .size = 9, .color = c(data.nav_muted) }),
            }),
        }),
    }));
}

const NavItems = struct {
    pub fn render(_: NavItems, cx: *Cx) void {
        for (0..data.nav_items.len) |index| cx.render(NavItem{ .index = @intCast(index) });
    }
};

const NavItem = struct {
    index: u32,

    pub fn render(item: NavItem, cx: *Cx) void {
        const is_active = cx.state(State).nav == item.index;
        const key: Key = .{ .index = item.index };
        const fill: ?Token = if (is_active)
            c(data.nav_active)
        else if (cx.hovered(cx.id(key))) c(data.nav_hover) else null;
        const name = data.nav_items[item.index];
        cx.render(ui.box(.{
            .key = key,
            .style = .{
                .direction = .row,
                .width = .fill,
                .height = .{ .fixed = 40 },
                .padding = .{ .left = 16, .right = 12 },
                .gap = 12,
                .alignment = .center_cross,
                .background = fill,
                .corner_radius = .all(8),
            },
            .on_click = cx.on(State.go, .{ .arg = item.index }),
            .a11y = .{ .role = .button, .label = name },
        }, .{
            rectangle(16, 16, c(if (is_active) data.nav_icon_active else data.nav_icon), 4),
            ui.text(name, .{ .size = 11, .color = if (is_active) white else c(data.nav_text) }),
            spacer,
            if (item.index == data.messages_item)
                Badge{ .height = 20, .padding = 7, .text = "3", .fill = c(data.badge) }
            else
                null,
        }));
    }
};

fn show_page(cx: *Cx) void {
    const state = cx.state(State);
    cx.render(ui.box(.{ .style = .{ .width = .fill, .height = .fill } }, .{
        TopBar{},
        // Every page remembers where it was.
        ui.box(.{ .key = .{ .index = state.nav }, .style = .{
            .width = .fill,
            .height = .fill,
            .padding = .all(24),
            .scroll = .{},
        } }, .{
            ui.when(state.nav == 0, show_overview),
            ui.when(state.nav == data.messages_item, show_messages),
            ui.when(state.nav != 0 and state.nav != data.messages_item, show_nothing),
        }),
    }));
}

fn show_nothing(cx: *Cx) void {
    cx.render(ui.box(.{ .style = .{
        .width = .fill,
        .padding = .{ .top = 48 },
        .alignment = .{ .cross = .center },
    } }, .{ui.text("Nothing here yet", .{ .size = 11, .color = muted })}));
}

const TopBar = struct {
    pub fn render(_: TopBar, cx: *Cx) void {
        const state = cx.state(State);
        cx.render(ui.row(.{
            .width = .fill,
            .height = .{ .fixed = 64 },
            .padding = .symmetric(24, 0),
            .alignment = .center_cross,
            .background = white,
        }, .{
            ui.text(data.nav_items[state.nav], .{ .size = 15, .weight = .semibold, .color = ink }),
            spacer,
            components.TextInput{
                .key = "search",
                .bind = &state.search,
                .placeholder = "Search customers",
                .width = 280,
            },
            ui.box(.{ .style = size(20, 0) }, .{}),
            Switch{ .key = "live", .is_on = state.is_live, .on_click = cx.on(State.toggle_live, .{}) },
            ui.row(.{
                .width = .{ .fixed = 84 },
                .height = .{ .fixed = 24 },
                .padding = .{ .left = 24 },
            }, .{ui.when(state.is_live, show_spinner)}),
            // The button is inside, so pressing it again closes the menu only once.
            ui.box(.{
                .on_click_outside = if (state.exports) cx.on(State.close_exports, .{}) else null,
            }, .{
                Button{
                    .key = "export",
                    .text = "Export",
                    .width = 96,
                    .is_primary = true,
                    .on_click = cx.on(State.toggle_exports, .{}),
                },
                ui.when(state.exports, show_exports),
            }),
            ui.box(.{ .style = size(24, 0) }, .{}),
            Badge{ .width = 36, .height = 36, .text = "AL", .size = 10, .fill = c(data.user) },
        }));
    }
};

fn show_exports(cx: *Cx) void {
    cx.render(ui.box(.{
        .key = .{ .name = "exports" },
        .layer = .{ .kind = .popover, .anchor = .{ .parent = .{ .x = 0, .y = 42 } }, .clip = .escape },
        .style = .{
            .width = .{ .fixed = 160 },
            .padding = .all(4),
            .background = white,
            .corner_radius = .all(8),
            .border = .{ .color = c(data.rule) },
            .shadow = shadow_card,
        },
    }, .{ExportItems{}}));
}

const ExportItems = struct {
    pub fn render(_: ExportItems, cx: *Cx) void {
        for (data.menu_items, 0..) |name, index| {
            const key: Key = .{ .index = index };
            cx.render(ui.box(.{
                .key = key,
                .style = .{
                    .direction = .row,
                    .width = .fill,
                    .height = .{ .fixed = 36 },
                    .padding = .symmetric(8, 0),
                    .alignment = .center_cross,
                    .corner_radius = .all(6),
                    .background = if (cx.hovered(cx.id(key))) c(data.row_rule) else null,
                },
                .on_click = cx.on(State.close_exports, .{}),
                .a11y = .{ .role = .menuitem, .label = name },
            }, .{ui.text(name, .{ .size = 11, .color = ink })}));
        }
    }
};

fn show_spinner(cx: *Cx) void {
    const state = cx.state(State);
    if (state.live_since == 0) state.live_since = cx.now();
    state.tick = (cx.now() - state.live_since) / (100 * std.time.ns_per_ms);
    state.turn = gooey.animation.loop(cx, .{ .name = "turn" }, 1000);
    cx.render(ui.paint(State, state, paint_spinner, size(24, 24)));
}

fn paint_spinner(state: *const State, painter: *ui.Painter) void {
    const steps = 5;
    const bounds = painter.bounds;
    const center = [2]f32{ bounds.x + bounds.width / 2, bounds.y + bounds.height / 2 };
    const sine = @sin(2 * std.math.pi * state.turn);
    const cosine = @cos(2 * std.math.pi * state.turn);
    var edge: [4 * steps][2]f32 = undefined;
    const sides = [4][2]f32{ .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 }, .{ 1, -1 } };
    for (&edge, 0..) |*point, index| {
        const corner = index / steps;
        const part = @as(f32, @floatFromInt(index % steps)) / (steps - 1);
        const angle = std.math.pi / 2.0 * (@as(f32, @floatFromInt(corner)) + part);
        const x = sides[corner][0] * 6 + 6 * @cos(angle);
        const y = sides[corner][1] * 6 + 6 * @sin(angle);
        point.* = .{ center[0] + x * cosine - y * sine, center[1] + x * sine + y * cosine };
    }
    var triangles: [3 * edge.len][2]f32 = undefined;
    for (edge, 0..) |point, index| {
        triangles[3 * index ..][0..3].* = .{ center, point, edge[(index + 1) % edge.len] };
    }
    painter.triangles(&triangles, primary.rgba);
}

// The page with the numbers.

fn show_overview(cx: *Cx) void {
    cx.render(ui.box(.{ .style = .{ .width = .fill, .gap = 16 } }, .{
        ui.row(.{ .width = .fill, .gap = 16 }, .{Metrics{}}),
        ui.row(.{ .width = .fill, .height = .{ .fixed = 320 }, .gap = 16 }, .{ Chart{}, Filters{} }),
        Orders{},
    }));
}

const Metrics = struct {
    pub fn render(_: Metrics, cx: *Cx) void {
        for (0..data.kpis.len) |index| cx.render(Metric{ .index = @intCast(index) });
    }
};

const Metric = struct {
    index: u32,

    pub fn render(metric: Metric, cx: *Cx) void {
        const kpi = &data.kpis[metric.index];
        var buffer: [32]u8 = undefined;
        const value = data.kpi_value(&buffer, metric.index, cx.state(State).tick);
        const colors = if (kpi.is_up) data.good else data.bad;
        var style = card(.fill, .{ .fixed = 112 });
        style.direction = .row;
        style.padding = .{ .left = 20, .right = 20, .top = 16, .bottom = 12 };
        cx.render(ui.box(.{ .style = style }, .{
            ui.box(.{ .style = .{ .height = .fill, .alignment = .{ .main = .space_between } } }, .{
                ui.text(kpi.label, .{ .size = 10, .color = muted }),
                ui.text(cx.fmt("{s}", .{value}), .{ .size = 18, .weight = .bold, .color = ink }),
                Badge{
                    .height = 22,
                    .padding = 8,
                    .text = kpi.delta,
                    .ink = c(colors.ink),
                    .fill = c(colors.fill),
                },
            }),
            spacer,
            ui.row(.{ .height = .fill, .gap = 3, .padding = .{ .bottom = 8 }, .alignment = .{ .cross = .end } }, .{
                Spark{ .heights = &kpi.spark },
            }),
        }));
    }
};

const Spark = struct {
    heights: []const f32,

    pub fn render(spark: Spark, cx: *Cx) void {
        for (spark.heights) |height| cx.render(rectangle(6, height, c(data.spark), 2));
    }
};

const Chart = struct {
    pub fn render(_: Chart, cx: *Cx) void {
        var style = card(.fill, .fill);
        style.padding = .{ .left = 20, .right = 20, .top = 16, .bottom = 20 };
        cx.render(ui.box(.{ .style = style }, .{
            ui.row(.{ .width = .fill, .height = .{ .fixed = 32 }, .alignment = .center_cross }, .{
                ui.text("Revenue", .{ .size = 12, .weight = .semibold, .color = ink }),
                spacer,
                ui.row(.{
                    .padding = .all(2),
                    .background = c(data.page_fill),
                    .corner_radius = .all(8),
                }, .{Segments{}}),
            }),
            // As the charts of gooey, which paint what they show.
            ui.paint(State, cx.state(State), paint_bars, .{ .width = .fill, .height = .fill }),
        }));
    }
};

const Segments = struct {
    pub fn render(_: Segments, cx: *Cx) void {
        const state = cx.state(State);
        for (data.segments, 0..) |name, index| {
            const is_selected = index == state.series;
            var style = size(64, 28);
            style.alignment = .center;
            style.corner_radius = .all(6);
            if (is_selected) style.background = white;
            if (is_selected) style.shadow = shadow_small;
            cx.render(ui.box(.{
                .key = .{ .index = index },
                .style = style,
                .on_click = cx.on(State.choose_series, .{ .arg = @as(u32, @intCast(index)) }),
                .a11y = .{ .role = .button, .label = name },
            }, .{ui.text(name, .{
                .size = 10,
                .weight = .semibold,
                .color = if (is_selected) ink else muted,
            })}));
        }
    }
};

fn paint_bars(state: *const State, painter: *ui.Painter) void {
    const area = painter.bounds;
    const bottom = area.y + area.height;
    for ([_]f32{ 216, 162, 108, 54 }) |height| {
        paint_box(painter, area.x, bottom - height, 600, 1, data.grid, 0);
    }
    for (0..data.chart_bars) |index| {
        const left = area.x + 25 * @as(f32, @floatFromInt(index));
        const now = data.bar_height(state.series, @intCast(index));
        if (state.compares) {
            const before = data.previous_height(state.series, @intCast(index));
            paint_box(painter, left + 3, bottom - before, 8, before, data.bar_previous, 4);
            paint_box(painter, left + 13, bottom - now, 8, now, data.bar, 4);
        } else paint_box(painter, left + 4, bottom - now, 17, now, data.bar, 4);
    }
}

fn paint_box(
    painter: *ui.Painter,
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    color: anytype,
    radius: f32,
) void {
    painter.quad(.{
        .bounds = .{ .x = x, .y = y, .width = width, .height = height },
        .fill = c(color).rgba,
        .border = .{ .width = 0, .color = c(color).rgba },
        .corners = .all(radius),
        .blur = 0,
    });
}

const Filters = struct {
    pub fn render(_: Filters, cx: *Cx) void {
        const state = cx.state(State);
        var style = card(.{ .fixed = 336 }, .fill);
        style.padding = .all(20);
        cx.render(ui.box(.{ .style = style }, .{
            ui.text("Filters", .{ .size = 12, .weight = .semibold, .color = ink, .line_height = 22 }),
            ui.box(.{ .style = .{ .padding = .{ .top = 14 } } }, .{StatusBoxes{}}),
            ui.row(.{
                .width = .fill,
                .height = .{ .fixed = 52 },
                .alignment = .{ .main = .space_between, .cross = .center },
            }, .{
                ui.text("Compare to previous period", .{ .size = 11, .color = ink }),
                Switch{
                    .key = "compare",
                    .is_on = state.compares,
                    .on_click = cx.on(State.toggle_compare, .{}),
                },
            }),
            ui.box(.{ .style = .{ .height = .fill } }, .{}),
            ui.row(.{ .width = .fill, .gap = 12, .alignment = .{ .main = .end } }, .{
                Button{
                    .key = "reset",
                    .text = "Reset",
                    .width = 100,
                    .is_primary = false,
                    .on_click = cx.on(State.reset, .{}),
                },
                Button{
                    .key = "apply",
                    .text = "Apply",
                    .width = 100,
                    .is_primary = true,
                    .on_click = cx.on(State.apply, .{}),
                },
            }),
        }));
    }
};

const StatusBoxes = struct {
    pub fn render(_: StatusBoxes, cx: *Cx) void {
        const state = cx.state(State);
        for (data.Status.all, 0..) |status, index| cx.render(ui.row(.{
            .width = .{ .fixed = 296 },
            .height = .{ .fixed = 32 },
            .alignment = .center_cross,
        }, .{components.Checkbox{
            .key = .{ .index = index },
            .checked = state.shown[index],
            .label = status.label(),
            .size = .small,
            .indicator_size = 18,
            .on_click = cx.on(State.toggle_status, .{ .arg = @as(u32, @intCast(index)) }),
        }}));
    }
};

// The table.

const columns = [_]ui.Track{
    .fixed(140), .fixed(40), .fixed(260), .fixed(160), .fixed(120),
    .{ .sizing = .{ .grow = 1 }, .cell_alignment = .end },
};

const Header = struct {
    pub fn render(_: Header, cx: *Cx) void {
        const state = cx.state(State);
        const radius: f32 = if (state.is_list) 0 else 12;
        const look: ui.Text = .{ .size = 9, .weight = .semibold, .color = muted };
        var last = look;
        if (state.is_sorted) last.color = primary;
        cx.render(ui.row(.{
            .width = .fill,
            .height = .{ .fixed = 43 },
            .padding = .symmetric(24, 0),
            .alignment = .center_cross,
            .background = c(data.header_fill),
            .corner_radius = .{ .top_left = radius, .top_right = radius },
        }, .{
            ui.box(.{ .style = .{ .width = .{ .fixed = 116 } } }, .{ui.text("ORDER", look)}),
            ui.box(.{ .style = .{ .width = .{ .fixed = 300 } } }, .{ui.text("CUSTOMER", look)}),
            ui.box(.{ .style = .{ .width = .{ .fixed = 160 } } }, .{ui.text("STATUS", look)}),
            ui.box(.{ .style = .{ .width = .{ .fixed = 120 } } }, .{ui.text("PROGRESS", look)}),
            spacer,
            ui.box(.{
                .key = .{ .name = "amount" },
                .style = .{
                    .direction = .row,
                    .width = .{ .fixed = 120 },
                    .height = .fill,
                    .alignment = .{ .main = .end, .cross = .center },
                },
                .on_click = cx.on(State.toggle_sort, .{}),
                .a11y = .{ .role = .button, .label = "Sort by amount" },
            }, .{ui.text("AMOUNT", last)}),
        }));
    }
};

const Orders = struct {
    pub fn render(_: Orders, cx: *Cx) void {
        cx.render(ui.box(.{ .style = card(.fill, .fit) }, .{
            Header{},
            // What is seen between the rows is their line.
            ui.box(.{ .style = .{
                .width = .fill,
                .padding = .symmetric(0, 1),
                .grid = .{ .columns = &columns, .row_gap = 1 },
                .background = c(data.row_rule),
            } }, .{Rows{}}),
        }));
    }
};

const Rows = struct {
    pub fn render(_: Rows, cx: *Cx) void {
        const state = cx.state(State);
        for (state.order) |index| {
            const row = &state.rows[index];
            if (!state.shown[@backingInt(row.status)]) continue;
            if (state.search.len > 0) {
                if (std.ascii.findIgnoreCase(row.name, state.search) == null) continue;
            }
            cx.render(Line{ .row = row, .index = index });
        }
    }
};

const Line = struct {
    row: *const Row,
    index: u32,

    pub fn render(line: Line, cx: *Cx) void {
        const row = line.row;
        const key: Key = .{ .index = line.index };
        const pill = row.status.pill();
        cx.render(ui.box(.{ .key = key, .style = .{
            .cell = .{ .row = true },
            .height = .{ .fixed = row_height },
            .alignment = .center_cross,
            .background = if (cx.hovered(cx.id(key))) c(data.row_hover) else white,
        } }, .{
            ui.row(.{ .padding = .{ .left = 24 } }, .{ui.text(row.number, .{ .size = 11, .color = muted })}),
            Badge{ .width = 28, .height = 28, .text = row.initials, .size = 8, .fill = row.avatar },
            ui.text(row.name, .{ .size = 11, .color = ink }),
            Badge{
                .height = 22,
                .padding = 10,
                .text = row.status.label(),
                .ink = c(pill.ink),
                .fill = c(pill.fill),
            },
            ui.box(.{ .style = filled(120, 6, c(data.track), 3) }, .{
                rectangle(1.2 * row.progress, 6, primary, 3),
            }),
            ui.row(.{ .padding = .{ .right = 24 } }, .{
                ui.text(row.amount, .{ .size = 11, .weight = .semibold, .color = ink }),
            }),
        }));
    }
};

fn show_list(cx: *Cx) void {
    cx.render(ui.box(.{ .style = .{ .width = .fill, .height = .fill } }, .{
        Header{},
        components.List(ListRow){
            .key = "orders",
            .count = @intCast(cx.state(State).order.len),
            // Whole pixels, as gooey asks of a list this long: each row brings its own line.
            .style = .{ .background = c(data.row_rule), .padding = .{ .top = 1 } },
        },
    }));
}

const ListRow = struct {
    index: u32,

    pub const row_height = 52;

    pub fn render(list_row: ListRow, cx: *Cx) void {
        const state = cx.state(State);
        const index = state.order[list_row.index];
        cx.render(ui.box(.{ .style = .{
            .width = .fill,
            .height = .{ .fixed = ListRow.row_height },
            .grid = .{ .columns = &columns },
        } }, .{
            Line{ .row = &state.rows[index], .index = index },
        }));
    }
};

// The page with the messages.

fn show_messages(cx: *Cx) void {
    cx.render(ui.box(.{ .style = .{ .width = .fill, .gap = 12 } }, .{Messages{}}));
}

const Messages = struct {
    pub fn render(_: Messages, cx: *Cx) void {
        for (cx.state(State).messages) |*message| {
            var style = card(.fill, .fit);
            style.direction = .row;
            style.padding = .symmetric(20, 16);
            style.gap = 12;
            cx.render(ui.box(.{ .style = style }, .{
                Badge{
                    .width = 36,
                    .height = 36,
                    .text = message.initials,
                    .size = 10,
                    .fill = message.avatar,
                },
                ui.box(.{ .style = .{ .width = .fill } }, .{
                    ui.row(.{ .height = .{ .fixed = 20 }, .gap = 8, .alignment = .center_cross }, .{
                        ui.text(message.author, .{ .size = 11, .weight = .semibold, .color = ink }),
                        ui.text(message.time, .{ .size = 10, .color = muted }),
                    }),
                    ui.text(message.body, .{ .size = 11, .color = ink, .wrap = .words, .line_height = 20 }),
                }),
            }));
        }
    }
};
