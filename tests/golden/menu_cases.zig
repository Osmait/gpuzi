//! A menu with one inside it, as they are after resting on an entry, and the text of a tooltip. And
//! the title bar of a window whose title does not fit.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const Case = @import("glyph_cases.zig").Case;
const control_cases = @import("control_cases.zig");

const theme = control_cases.theme;

pub const all = [_]Case{
    .{ .name = "menus", .build = menus },
    .{ .name = "title_bar", .build = title_bar },
};

const more: []const elements.MenuEntry = &.{
    .{ .item = .{ .label = "Copy", .choice = 0 } },
    .{ .item = .{ .label = "Paste", .choice = 1 } },
};
const entries: []const elements.MenuEntry = &.{
    .{ .item = .{ .label = "New", .choice = 2, .shortcut = "^N" } },
    .{ .item = .{ .label = "Open", .choice = 3, .enabled = false } },
    .separator,
    .{ .submenu = .{ .label = "More", .entries = more } },
    .{ .item = .{ .label = "Wrap", .choice = 4, .is_checked = true } },
};

const Window = struct {
    state: struct {
        file: core.Entity(elements.MenuButton),
        tooltip: core.Entity(elements.Tooltip),
    },

    pub fn describe(
        window: *const Window,
        _: *const core.Context(Window),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{ .style = .{
            .direction = .row,
            .align_items = .start,
            .padding = .all(4),
            .gap = 50,
        } });
        try builder.leaf(.{ .view = window.state.file.view() });
        try builder.leaf(.{ .view = window.state.tooltip.view() });
        builder.close();
    }
};

fn menus(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var nothing: u8 = 0;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{
            .of(Window, 1),
            .of(elements.Button, 1),
            .of(elements.MenuButton, 1),
            .of(elements.Menu, 2),
            .of(elements.Tooltip, 1),
            .of(elements.TooltipText, 1),
        },
        .limits = .{ .nodes = 128, .glyphs = 1_024 },
        .fonts = .{ .source = .{
            .context = &nothing,
            .find = &control_cases.find,
            .load = &control_cases.load,
        } },
    });
    defer ui.deinit(gpa);
    const store = &ui.store;
    const file = try store.create(elements.MenuButton, .{ .data = .{
        .label = "File",
        .menu = .{ .entries = entries, .width_min = 70, .theme = theme },
    } });
    const inner = try store.create(elements.Menu, .{
        .state = .{
            .depth = 1,
            .choose = file.on(.open),
            .done = file.on(.close),
            .back = file.on(.close),
        },
        .data = .{ .entries = more, .width_min = 50, .theme = theme },
    });
    const outer = try store.create(elements.Menu, .{
        .state = .{
            .choose = file.on(.open),
            .done = file.on(.close),
            .back = file.on(.close),
            .child = inner,
            .child_at = 3,
        },
        .data = .{ .entries = entries, .width_min = 70, .theme = theme },
    });
    {
        var lease = store.lease(file).?;
        defer lease.release();
        lease.value.state.opened = .{ .menu = outer, .focus = null };
    }
    const go = try store.create(elements.Button, .{ .data = .{ .label = "Go", .theme = theme } });
    ui.show(try store.create(Window, .{ .state = .{
        .file = file,
        .tooltip = try store.create(elements.Tooltip, .{
            .state = .{ .bubble = try store.create(elements.TooltipText, .{
                .data = .{ .text = "Goes there", .theme = theme },
            }) },
            .data = .{ .content = go.view(), .text = "Goes there", .theme = theme },
        }),
    } }));
    try control_cases.draw(&ui, target, glyphs);
}

/// Two of them, as in a window and in a dialog.
const Framed = struct {
    state: struct { bars: [2]core.Entity(elements.TitleBar) },

    pub fn describe(
        framed: *const Framed,
        _: *const core.Context(Framed),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .gap = 20 } });
        for (framed.state.bars) |bar| try builder.leaf(.{ .view = bar.view() });
        builder.close();
    }
};

fn title_bar(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var nothing: u8 = 0;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{ .of(Framed, 1), .of(elements.TitleBar, 2) },
        .limits = .{ .nodes = 32, .glyphs = 256 },
        .fonts = .{ .source = .{
            .context = &nothing,
            .find = &control_cases.find,
            .load = &control_cases.load,
        } },
    });
    defer ui.deinit(gpa);
    const long: elements.TitleBar.Data = .{ .title = "Notes of today", .theme = theme };
    const short: elements.TitleBar.Data = .{ .title = "Ask", .theme = theme };
    ui.show(try ui.store.create(Framed, .{ .state = .{ .bars = .{
        try ui.store.create(elements.TitleBar, .{ .data = long }),
        try ui.store.create(elements.TitleBar, .{
            .state = .{ .only_closes = true },
            .data = short,
        }),
    } } }));
    try control_cases.draw_as(&ui, .{ .has_title_bar = false }, target, glyphs);
}
