//! dvui under gui-bench: the analytics app and the long list, written the way the examples of dvui
//! are. One function builds the whole window from the state, in every frame that dvui asks for.
//! Parts of dvui: scroll area, text entry, checkbox, menu with a floating menu, button, text layout,
//! timer and animation. dvui has no switch and turns no box, so those two are painted by hand.

const std = @import("std");
const dvui = @import("dvui");
const data = @import("data");
const SDLBackend = @import("sdl-backend");
const Options = dvui.Options;
const Rect = dvui.Rect;

const Source = std.builtin.SourceLocation;
const row_height = 52;
const header_height = 44;

const Row = struct {
    number: []const u8,
    initials: []const u8,
    name: []const u8,
    amount: []const u8,
    avatar: dvui.Color,
    status: data.Status,
    progress: f32,
};

const Message = struct {
    initials: []const u8,
    author: []const u8,
    time: []const u8,
    body: []const u8,
    avatar: dvui.Color,
};

const State = struct {
    is_list: bool,
    rows: []Row,
    messages: []Message,
    /// The rows in the order in which they are shown.
    order: []u32,
    is_sorted: bool = false,
    nav: usize = 0,
    search: [64]u8 = @splat(0),
    is_live: bool = false,
    tick: u64 = 0,
    series: u32 = 0,
    compares: bool = false,
    shown: [data.Status.all.len]bool = @splat(true),
    list_info: dvui.ScrollInfo = .{ .vertical = .given },

    fn sort(state: *State, is_sorted: bool) void {
        state.is_sorted = is_sorted;
        for (state.order, 0..) |*index, place| index.* = @intCast(place);
        if (is_sorted) data.sort(state.order);
    }

    fn reset(state: *State) void {
        state.shown = @splat(true);
        state.compares = false;
        state.series = 0;
        state.search = @splat(0);
        state.sort(false);
    }
};

// The looks.

const Weight = enum { regular, semibold, bold };
const Look = struct {
    size: f32 = 14,
    weight: Weight = .regular,
    color: dvui.Color = ink,
    x: f32 = 0,
};

const ink = c(data.ink);
const muted = c(data.muted);
const white = c(data.white);
const primary = c(data.primary);

fn c(color: anytype) dvui.Color {
    return .{ .r = color.red, .g = color.green, .b = color.blue, .a = color.alpha };
}

fn fill(color: dvui.Color) dvui.ColorOrGradient {
    return .{ .color = color };
}

/// dvui counts the size of a font by its capital M, in whole pixels.
fn font(size: f32, weight: Weight) dvui.Font {
    return .find(.{
        .family = switch (weight) {
            .regular => "regular",
            .semibold => "semibold",
            .bold => "bold",
        },
        .size = @round(size * 0.714),
    });
}

const shadow_card: Options.BoxShadow = .{
    .color = ink,
    .offset = .{ .x = 0, .y = 4 },
    .fade = 12,
    .alpha = 0.10,
};
const shadow_small: Options.BoxShadow = .{
    .color = ink,
    .offset = .{ .x = 0, .y = 1 },
    .fade = 3,
    .alpha = 0.25,
};

const plain: Options = .{ .margin = .{}, .padding = .{}, .border = .{} };

fn at(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

/// A filled box that holds nothing.
fn paint(src: Source, extra: usize, rect: Rect, color: dvui.Color, radius: f32) void {
    const box = dvui.box(src, .{}, plain.override(.{
        .id_extra = extra,
        .rect = rect,
        .background = true,
        .color_fill = fill(color),
        .corners = .round(radius),
    }));
    box.deinit();
}

fn text(src: Source, extra: usize, rect: Rect, bytes: []const u8, look: Look) void {
    dvui.labelNoFmt(src, bytes, .{ .align_x = look.x, .align_y = 0.5 }, plain.override(.{
        .id_extra = extra,
        .rect = rect,
        .font = font(look.size, look.weight),
        .color_text = fill(look.color),
    }));
}

/// A text in the middle of a round box.
fn badge(
    src: Source,
    extra: usize,
    rect: Rect,
    bytes: []const u8,
    look: Look,
    color: dvui.Color,
) void {
    dvui.labelNoFmt(src, bytes, .{ .align_x = 0.5, .align_y = 0.5 }, plain.override(.{
        .id_extra = extra,
        .rect = rect,
        .font = font(look.size, look.weight),
        .color_text = fill(look.color),
        .background = true,
        .color_fill = fill(color),
        .corners = .round(rect.h / 2),
    }));
}

fn pill(src: Source, x: f32, y: f32, padding: f32, bytes: []const u8, colors: data.Pill) void {
    const width = font(12, .semibold).textSize(bytes).w + 2 * padding;
    const look: Look = .{ .size = 12, .weight = .semibold, .color = c(colors.ink) };
    badge(src, 0, at(x, y, width, 22), bytes, look, c(colors.fill));
}

const card: Options = plain.override(.{
    .background = true,
    .color_fill = fill(white),
    .corners = .round(12),
    .box_shadow = shadow_card,
});

fn is_hovered(box: *dvui.BoxWidget) bool {
    for (dvui.events()) |*event| {
        if (!box.matchEvent(event)) continue;
        if (event.evt == .mouse and event.evt.mouse.action == .position) return true;
    }
    return false;
}

fn toggle(src: Source, x: f32, y: f32, is_on: *bool) bool {
    const track = if (is_on.*) primary else c(data.control_border);
    var box = dvui.box(src, .{}, plain.override(.{
        .rect = at(x, y, 40, 22),
        .background = true,
        .color_fill = fill(track),
        .corners = .round(11),
    }));
    defer box.deinit();
    const knob = dvui.box(@src(), .{}, plain.override(.{
        .rect = at(if (is_on.*) 20 else 2, 2, 18, 18),
        .background = true,
        .color_fill = fill(white),
        .corners = .round(9),
        .box_shadow = shadow_small,
    }));
    knob.deinit();
    if (!dvui.clicked(box.data(), .{})) return false;
    is_on.* = !is_on.*;
    return true;
}

fn button(src: Source, rect: Rect, name: []const u8, is_primary: bool) bool {
    return dvui.button(src, name, .{ .draw_focus = false }, button_options(rect, is_primary));
}

fn button_options(rect: Rect, is_primary: bool) Options {
    const color = if (is_primary) primary else white;
    return .{
        .rect = rect,
        .margin = .{},
        .padding = .{},
        .border = .all(if (is_primary) 0 else 1),
        .color_border = fill(c(data.control_border)),
        .color_fill = fill(color),
        .color_fill_hover = fill(color),
        .color_fill_press = fill(color),
        .color_text = fill(if (is_primary) white else ink),
        .font = font(14, .semibold),
        .corners = .round(8),
        .background = true,
        .box_shadow = if (is_primary) shadow_small else null,
    };
}

// The window.

fn show(state: *State) void {
    var root = dvui.box(@src(), .{ .dir = .horizontal }, plain.override(.{
        .expand = .both,
        .background = true,
        .color_fill = fill(if (state.is_list) white else c(data.page_fill)),
    }));
    defer root.deinit();
    if (state.is_list) return show_list(state);
    show_sidebar(state);
    var column = dvui.box(@src(), .{}, plain.override(.{ .expand = .both }));
    defer column.deinit();
    show_topbar(state);
    // Every page remembers where it was.
    var scroll = dvui.scrollArea(@src(), .{ .vertical_bar = .auto_overlay }, plain.override(.{
        .id_extra = state.nav,
        .expand = .both,
        .background = false,
    }));
    defer scroll.deinit();
    var content = dvui.box(@src(), .{}, plain.override(.{
        .expand = .horizontal,
        .padding = .all(24),
    }));
    defer content.deinit();
    if (state.nav == 0) {
        show_overview(state);
    } else if (state.nav == data.messages_item) {
        show_messages(state);
    } else dvui.labelNoFmt(@src(), "Nothing here yet", .{ .align_x = 0.5 }, plain.override(.{
        .expand = .horizontal,
        .margin = .{ .y = 48 },
        .font = font(14, .regular),
        .color_text = fill(muted),
    }));
}

fn show_sidebar(state: *State) void {
    var side = dvui.box(@src(), .{}, plain.override(.{
        .min_size_content = .{ .w = 240, .h = 0 },
        .expand = .vertical,
        .background = true,
        .color_fill = fill(ink),
    }));
    defer side.deinit();
    paint(@src(), 0, at(20, 18, 28, 28), c(data.logo), 8);
    const brand: Look = .{ .size = 16, .weight = .semibold, .color = white };
    text(@src(), 0, at(60, 18, 170, 28), "Acme Analytics", brand);
    for (data.nav_items, 0..) |name, index| show_item(state, name, index);
    const bottom = side.data().contentRect().h;
    paint(@src(), 1, at(0, bottom - 80, 240, 1), c(data.nav_active), 0);
    const initials: Look = .{ .size = 13, .weight = .semibold, .color = white };
    badge(@src(), 0, at(20, bottom - 60, 32, 32), "AL", initials, c(data.user));
    text(@src(), 1, at(64, bottom - 61, 160, 18), "Ada Lovelace", .{ .color = white });
    const role: Look = .{ .size = 12, .color = c(data.nav_muted) };
    text(@src(), 2, at(64, bottom - 43, 160, 16), "Admin", role);
}

fn show_item(state: *State, name: []const u8, index: usize) void {
    const is_active = index == state.nav;
    var item: dvui.BoxWidget = undefined;
    item.init(@src(), .{}, plain.override(.{
        .id_extra = index,
        .rect = at(12, 80 + 44 * @as(f32, @floatFromInt(index)), 216, 40),
        .corners = .round(8),
        .background = is_active,
        .color_fill = fill(c(data.nav_active)),
    }));
    defer item.deinit();
    var hovered = false;
    if (dvui.clicked(item.data(), .{ .hovered = &hovered })) state.nav = index;
    if (hovered and !is_active) {
        item.data().options.background = true;
        item.data().options.color_fill = fill(c(data.nav_hover));
    }
    item.drawBackground();
    paint(@src(), 0, at(16, 12, 16, 16), c(if (is_active) data.nav_icon_active else data.nav_icon), 4);
    const color = if (is_active) white else c(data.nav_text);
    text(@src(), 0, at(44, 0, 130, 40), name, .{ .color = color });
    if (index != data.messages_item) return;
    const look: Look = .{ .size = 12, .weight = .semibold, .color = white };
    const width = font(12, .semibold).textSize("3").w + 14;
    badge(@src(), 0, at(204 - width, 10, width, 20), "3", look, c(data.badge));
}

fn show_topbar(state: *State) void {
    var bar = dvui.box(@src(), .{}, plain.override(.{
        .expand = .horizontal,
        .min_size_content = .{ .w = 0, .h = 64 },
        .background = true,
        .color_fill = fill(white),
    }));
    defer bar.deinit();
    const right = bar.data().contentRect().w;
    const title: Look = .{ .size = 20, .weight = .semibold };
    text(@src(), 0, at(24, 18, 300, 28), data.nav_items[state.nav], title);
    var entry = dvui.textEntry(@src(), .{
        .text = .{ .buffer = &state.search },
        .placeholder = "Search customers",
    }, .{
        .rect = at(right - 604, 14, 280, 36),
        .margin = .{},
        .border = .all(1),
        .padding = .{ .x = 12, .y = 8, .w = 12, .h = 8 },
        .corners = .round(8),
        .color_fill = fill(c(data.header_fill)),
        .color_border = fill(c(data.control_border)),
        .color_text = fill(ink),
        .font = font(14, .regular),
    });
    entry.deinit();
    if (toggle(@src(), right - 304, 21, &state.is_live)) state.tick = 0;
    if (state.is_live) show_spinner(state, at(right - 240, 20, 24, 24));
    show_menu(at(right - 180, 14, 96, 36));
    const initials: Look = .{ .size = 13, .weight = .semibold, .color = white };
    badge(@src(), 0, at(right - 60, 14, 36, 36), "AL", initials, c(data.user));
    paint(@src(), 0, at(0, 63, right, 1), c(data.rule), 0);
}

fn show_menu(rect: Rect) void {
    var menu = dvui.menu(@src(), .horizontal, plain.override(.{ .rect = rect }));
    defer menu.deinit();
    var options = button_options(at(0, 0, rect.w, rect.h), true);
    options.padding = .{ .x = 20, .y = 8, .w = 20, .h = 8 };
    const from = dvui.menuItemLabel(@src(), "Export", .{ .submenu = true }, options) orelse return;
    var floating = dvui.floatingMenu(@src(), .{ .from = from }, .{
        .padding = .all(4),
        .border = .all(1),
        .min_size_content = .{ .w = 150, .h = 0 },
        .corners = .round(8),
        .background = true,
        .color_fill = fill(white),
        .color_border = fill(c(data.rule)),
        .box_shadow = shadow_card,
    });
    defer floating.deinit();
    for (data.menu_items, 0..) |name, index| {
        if (dvui.menuItemLabel(@src(), name, .{}, .{
            .id_extra = index,
            .expand = .horizontal,
            .margin = .{},
            .padding = .{ .x = 8, .y = 9, .w = 8, .h = 9 },
            .corners = .round(6),
            .font = font(14, .regular),
            .color_text = fill(ink),
            .color_fill_hover = fill(c(data.row_rule)),
        })) |_| menu.close();
    }
}

fn show_spinner(state: *State, rect: Rect) void {
    var box = dvui.box(@src(), .{}, plain.override(.{ .rect = rect }));
    defer box.deinit();
    const id = box.data().id;
    if (dvui.timerDoneOrNone(id)) {
        if (dvui.timerDone(id)) state.tick += 1;
        dvui.timer(id, 100_000);
    }
    const part = dvui.animationRepeat(id, "turn", .{ .end_time = 1_000_000 }) orelse 0;
    const angle = 2 * std.math.pi * part;
    const screen = box.data().contentRectScale();
    const center = screen.r.center();
    const size = 12 * screen.s;
    const radius = 6 * screen.s;
    var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
    defer path.deinit();
    for (0..4) |corner| for (0..5) |step| {
        const quarter = std.math.pi / 2.0 * (@as(f32, @floatFromInt(corner)) +
            @as(f32, @floatFromInt(step)) / 4);
        const sides = [4][2]f32{ .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 }, .{ 1, -1 } };
        const x = sides[corner][0] * (size - radius) + radius * @cos(quarter);
        const y = sides[corner][1] * (size - radius) + radius * @sin(quarter);
        path.addPoint(.{
            .x = center.x + x * @cos(angle) - y * @sin(angle),
            .y = center.y + x * @sin(angle) + y * @cos(angle),
        });
    };
    path.build().fillConvex(.{ .color = fill(primary), .fade = 1 });
}

fn show_overview(state: *State) void {
    show_metrics(state);
    {
        var line = dvui.box(@src(), .{ .dir = .horizontal }, plain.override(.{
            .expand = .horizontal,
            .margin = .{ .y = 16, .h = 16 },
            .min_size_content = .{ .w = 0, .h = 320 },
        }));
        defer line.deinit();
        const width = line.data().contentRect().w;
        show_chart(state, at(0, 0, width - 352, 320));
        show_filters(state, at(width - 336, 0, 336, 320));
    }
    show_orders(state);
}

fn show_metrics(state: *State) void {
    var line = dvui.box(@src(), .{ .dir = .horizontal }, plain.override(.{
        .expand = .horizontal,
        .min_size_content = .{ .w = 0, .h = 112 },
    }));
    defer line.deinit();
    const width = (line.data().contentRect().w - 48) / 4;
    for (&data.kpis, 0..) |*kpi, index| {
        const left = (width + 16) * @as(f32, @floatFromInt(index));
        var box = dvui.box(@src(), .{}, card.override(.{
            .id_extra = index,
            .rect = at(left, 0, width, 112),
        }));
        defer box.deinit();
        text(@src(), 0, at(20, 18, width - 40, 18), kpi.label, .{ .size = 13, .color = muted });
        var buffer: [32]u8 = undefined;
        const value = data.kpi_value(&buffer, @intCast(index), state.tick);
        text(@src(), 0, at(20, 40, width - 40, 32), value, .{ .size = 24, .weight = .bold });
        pill(@src(), 20, 78, 8, kpi.delta, if (kpi.is_up) data.good else data.bad);
        for (kpi.spark, 0..) |height, bar| {
            const x = width - 26 - 9 * @as(f32, @floatFromInt(11 - bar));
            paint(@src(), bar, at(x, 92 - height, 6, height), c(data.spark), 2);
        }
    }
}

fn show_chart(state: *State, rect: Rect) void {
    var box = dvui.box(@src(), .{}, card.override(.{ .rect = rect }));
    defer box.deinit();
    text(@src(), 0, at(20, 20, 200, 22), "Revenue", .{ .size = 16, .weight = .semibold });
    {
        var track = dvui.box(@src(), .{}, plain.override(.{
            .rect = at(rect.w - 216, 16, 196, 32),
            .background = true,
            .color_fill = fill(c(data.page_fill)),
            .corners = .round(8),
        }));
        defer track.deinit();
        for (data.segments, 0..) |name, index| {
            const is_selected = index == state.series;
            const left = 2 + 64 * @as(f32, @floatFromInt(index));
            const color = if (is_selected) white else c(data.page_fill);
            if (dvui.button(@src(), name, .{ .draw_focus = false }, .{
                .id_extra = index,
                .rect = at(left, 2, 64, 28),
                .margin = .{},
                .padding = .{},
                .border = .{},
                .font = font(13, .semibold),
                .corners = .round(6),
                .color_fill = fill(color),
                .color_fill_hover = fill(color),
                .color_fill_press = fill(color),
                .color_text = fill(if (is_selected) ink else muted),
                .box_shadow = if (is_selected) shadow_small else null,
            })) state.series = @intCast(index);
        }
    }
    for ([_]f32{ 84, 138, 192, 246 }, 0..) |top, index| {
        paint(@src(), index, at(20, top, 600, 1), c(data.grid), 0);
    }
    for (0..data.chart_bars) |index| {
        const left = 20 + 25 * @as(f32, @floatFromInt(index));
        const now = data.bar_height(state.series, @intCast(index));
        if (state.compares) {
            const before = data.previous_height(state.series, @intCast(index));
            paint(@src(), index, at(left + 3, 300 - before, 8, before), c(data.bar_previous), 4);
            paint(@src(), index, at(left + 13, 300 - now, 8, now), c(data.bar), 4);
        } else paint(@src(), index, at(left + 4, 300 - now, 17, now), c(data.bar), 4);
    }
}

fn show_filters(state: *State, rect: Rect) void {
    var box = dvui.box(@src(), .{}, card.override(.{ .rect = rect }));
    defer box.deinit();
    text(@src(), 0, at(20, 20, 200, 22), "Filters", .{ .size = 16, .weight = .semibold });
    for (data.Status.all, 0..) |status, index| {
        _ = dvui.checkbox(@src(), &state.shown[index], status.label(), .{
            .id_extra = index,
            .rect = at(20, 56 + 32 * @as(f32, @floatFromInt(index)), 296, 32),
            .margin = .{},
            .padding = .{ .y = 6, .h = 6 },
            .corners = .round(4),
            .font = font(14, .regular),
        });
    }
    text(@src(), 1, at(20, 196, 240, 28), "Compare to previous period", .{});
    _ = toggle(@src(), 276, 199, &state.compares);
    if (button(@src(), at(104, 264, 100, 36), "Reset", false)) state.reset();
    _ = button(@src(), at(216, 264, 100, 36), "Apply", true);
}

const columns = [_]struct { title: []const u8, left: f32 }{
    .{ .title = "ORDER", .left = 24 },
    .{ .title = "CUSTOMER", .left = 140 },
    .{ .title = "STATUS", .left = 440 },
    .{ .title = "PROGRESS", .left = 600 },
};

fn show_header(state: *State, radius: f32) void {
    var header = dvui.box(@src(), .{}, plain.override(.{
        .expand = .horizontal,
        .min_size_content = .{ .w = 0, .h = header_height },
        .background = true,
        .color_fill = fill(c(data.header_fill)),
        .corners = .{ .tl = .round(radius), .tr = .round(radius) },
    }));
    defer header.deinit();
    const width = header.data().contentRect().w;
    const look: Look = .{ .size = 12, .weight = .semibold, .color = muted };
    for (columns, 0..) |column, index| {
        text(@src(), index, at(column.left, 0, 120, 43), column.title, look);
    }
    paint(@src(), 0, at(0, 43, width, 1), c(data.rule), 0);
    var title = dvui.box(@src(), .{}, plain.override(.{ .rect = at(width - 144, 0, 120, 44) }));
    defer title.deinit();
    var last = look;
    last.x = 1;
    if (state.is_sorted) last.color = primary;
    text(@src(), 0, at(0, 0, 120, 43), "AMOUNT", last);
    if (dvui.clicked(title.data(), .{})) state.sort(!state.is_sorted);
}

fn show_row(row: *const Row, index: usize, rect: ?Rect) void {
    var box: dvui.BoxWidget = undefined;
    box.init(@src(), .{}, plain.override(.{
        .id_extra = index,
        .rect = rect,
        .expand = .horizontal,
        .min_size_content = .{ .w = 0, .h = row_height },
        .background = true,
        .color_fill = fill(white),
    }));
    defer box.deinit();
    if (is_hovered(&box)) box.data().options.color_fill = fill(c(data.row_hover));
    box.drawBackground();
    text(@src(), 0, at(24, 0, 100, 51), row.number, .{ .color = muted });
    const initials: Look = .{ .size = 11, .weight = .semibold, .color = white };
    badge(@src(), 0, at(140, 11.5, 28, 28), row.initials, initials, row.avatar);
    text(@src(), 0, at(180, 0, 250, 51), row.name, .{});
    pill(@src(), 440, 14.5, 10, row.status.label(), row.status.pill());
    paint(@src(), 0, at(600, 22.5, 120, 6), c(data.track), 3);
    paint(@src(), 0, at(600, 22.5, 1.2 * row.progress, 6), primary, 3);
    const width = box.data().contentRect().w;
    text(@src(), 0, at(width - 144, 0, 120, 51), row.amount, .{ .weight = .semibold, .x = 1 });
    paint(@src(), 0, at(0, 51, width, 1), c(data.row_rule), 0);
}

fn show_orders(state: *State) void {
    var box = dvui.box(@src(), .{}, card.override(.{ .expand = .horizontal }));
    defer box.deinit();
    show_header(state, 12);
    const wanted = std.mem.sliceTo(&state.search, 0);
    for (state.order) |index| {
        const row = &state.rows[index];
        if (!state.shown[@backingInt(row.status)]) continue;
        if (wanted.len > 0 and std.ascii.findIgnoreCase(row.name, wanted) == null) continue;
        show_row(row, index, null);
    }
}

fn show_messages(state: *State) void {
    for (state.messages, 0..) |*message, index| {
        var box = dvui.box(@src(), .{ .dir = .horizontal }, card.override(.{
            .id_extra = index,
            .expand = .horizontal,
            .margin = .{ .y = if (index == 0) 0 else 12 },
            .padding = .{ .x = 20, .y = 16, .w = 20, .h = 16 },
        }));
        defer box.deinit();
        dvui.labelNoFmt(@src(), message.initials, .{ .align_x = 0.5, .align_y = 0.5 }, plain.override(.{
            .min_size_content = .all(36),
            .margin = .{ .w = 12 },
            .font = font(13, .semibold),
            .color_text = fill(white),
            .background = true,
            .color_fill = fill(message.avatar),
            .corners = .round(18),
        }));
        var column = dvui.box(@src(), .{}, plain.override(.{ .expand = .horizontal }));
        defer column.deinit();
        {
            var line = dvui.box(@src(), .{ .dir = .horizontal }, plain.override(.{
                .min_size_content = .{ .w = 0, .h = 20 },
            }));
            defer line.deinit();
            dvui.labelNoFmt(@src(), message.author, .{}, plain.override(.{
                .font = font(14, .semibold),
                .color_text = fill(ink),
                .margin = .{ .w = 8 },
                .gravity_y = 0.5,
            }));
            dvui.labelNoFmt(@src(), message.time, .{}, plain.override(.{
                .font = font(13, .regular),
                .color_text = fill(muted),
                .gravity_y = 0.5,
            }));
        }
        var body = dvui.textLayout(@src(), .{}, plain.override(.{
            .expand = .horizontal,
            .background = false,
            .font = font(14, .regular),
            .color_text = fill(ink),
        }));
        body.addText(message.body, .{});
        body.deinit();
    }
}

/// Only the rows in sight, as the icon browser of dvui does.
fn show_list(state: *State) void {
    var column = dvui.box(@src(), .{}, plain.override(.{ .expand = .both }));
    defer column.deinit();
    show_header(state, 0);
    const info = &state.list_info;
    info.virtual_size.h = row_height * @as(f32, @floatFromInt(state.order.len));
    var scroll = dvui.scrollArea(@src(), .{ .scroll_info = info, .vertical_bar = .auto_overlay }, plain.override(.{
        .expand = .both,
        .background = false,
    }));
    defer scroll.deinit();
    const first: usize = @intFromFloat(@max(0, @floor(info.viewport.y / row_height)));
    const last: usize = @intFromFloat(@max(0, @ceil((info.viewport.y + info.viewport.h) / row_height)));
    for (first..@min(last, state.order.len)) |place| {
        const top = row_height * @as(f32, @floatFromInt(place));
        const index = state.order[place];
        show_row(&state.rows[index], index, at(0, top, 0, row_height));
    }
}

// The start.

extern "c" fn FcNameParse(name: [*:0]const u8) ?*anyopaque;
extern "c" fn FcConfigSubstitute(config: ?*anyopaque, pattern: *anyopaque, kind: c_int) c_int;
extern "c" fn FcDefaultSubstitute(pattern: *anyopaque) void;
extern "c" fn FcFontMatch(config: ?*anyopaque, pattern: *anyopaque, result: *c_int) ?*anyopaque;
extern "c" fn FcPatternGetString(
    pattern: *anyopaque,
    object: [*:0]const u8,
    n: c_int,
    out: *[*:0]const u8,
) c_int;

fn add_font(win: *dvui.Window, io: std.Io, gpa: std.mem.Allocator, name: []const u8, query: [:0]const u8) !void {
    const pattern = FcNameParse(query) orelse return error.NoFont;
    _ = FcConfigSubstitute(null, pattern, 0);
    FcDefaultSubstitute(pattern);
    var result: c_int = 0;
    const match = FcFontMatch(null, pattern, &result) orelse return error.NoFont;
    var path: [*:0]const u8 = undefined;
    if (FcPatternGetString(match, "file", 0, &path) != 0) return error.NoFont;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, std.mem.span(path), gpa, .limited(64 << 20));
    std.log.info("{s}: {s}", .{ name, path });
    try win.addFont(name, bytes, gpa);
}

fn create_state(arena: std.mem.Allocator, is_list: bool, count: u32) !State {
    const rows = try arena.alloc(Row, count);
    const messages = try arena.alloc(Message, if (is_list) 0 else count);
    const order = try arena.alloc(u32, count);
    var buffer: [data.Message.body_size_max]u8 = undefined;
    for (rows, 0..) |*row, index| {
        const of: data.Order = .of(@intCast(index));
        row.* = .{
            .number = try std.fmt.allocPrint(arena, "#{d}", .{of.number}),
            .initials = try arena.dupe(u8, of.customer.initials(&buffer)),
            .name = try arena.dupe(u8, of.customer.name(&buffer)),
            .amount = try arena.dupe(u8, of.amount(&buffer)),
            .avatar = c(of.customer.avatar),
            .status = of.status,
            .progress = @floatFromInt(of.progress),
        };
    }
    for (messages, 0..) |*message, index| {
        const of: data.Message = .of(@intCast(index));
        message.* = .{
            .initials = try arena.dupe(u8, of.author.initials(&buffer)),
            .author = try arena.dupe(u8, of.author.name(&buffer)),
            .time = try std.fmt.allocPrint(arena, "{d:0>2}:{d:0>2}", .{ of.hour, of.minute }),
            .body = try arena.dupe(u8, of.body(&buffer)),
            .avatar = c(of.author.avatar),
        };
    }
    var state: State = .{ .is_list = is_list, .rows = rows, .messages = messages, .order = order };
    state.sort(false);
    return state;
}

pub fn main(init: std.process.Init) !void {
    var is_list = false;
    var count: u32 = 100;
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    for (arguments, 0..) |argument, index| {
        if (index + 1 == arguments.len) break;
        const value = arguments[index + 1];
        if (std.mem.eql(u8, argument, "--scenario")) is_list = std.mem.eql(u8, value, "list");
        if (std.mem.eql(u8, argument, "--rows")) count = try std.fmt.parseInt(u32, value, 10);
    }
    var state = try create_state(init.arena.allocator(), is_list, count);
    // Without a title bar, as the windows of the others.
    _ = SDLBackend.c.SDL_SetHint("SDL_VIDEO_WAYLAND_ALLOW_LIBDECOR", "0");
    var backend = try SDLBackend.initWindow(.{
        .io = init.io,
        .environ_map = init.environ_map,
        .size = .{ .w = 1280, .h = 800 },
        .vsync = true,
        .title = if (is_list) "gui-bench list" else "gui-bench app",
        .app = "gui-bench.dvui",
        .org = "gui-bench",
        .persist_window_geometry = false,
    });
    defer backend.deinit();
    _ = SDLBackend.c.SDL_SetWindowBordered(backend.window, false);
    var theme = dvui.Theme.builtin.adwaita_light;
    theme.highlight.fill = primary;
    theme.highlight.text = white;
    var win = try dvui.Window.init(@src(), init.gpa, backend.backend(), .{ .theme = theme });
    defer win.deinit();
    try add_font(&win, init.io, init.gpa, "regular", "sans-serif");
    try add_font(&win, init.io, init.gpa, "semibold", "sans-serif:weight=180");
    try add_font(&win, init.io, init.gpa, "bold", "sans-serif:weight=200");
    var interrupted = false;
    while (true) {
        try win.begin(win.beginWait(interrupted));
        try backend.addAllEvents(&win);
        for (dvui.events()) |*event| {
            if (event.evt == .window and event.evt.window.action == .close) return;
            if (event.evt == .app and event.evt.app.action == .quit) return;
        }
        show(&state);
        const end_micros = try win.end(.{});
        interrupted = try backend.waitEventTimeout(win.waitTime(end_micros));
    }
}
