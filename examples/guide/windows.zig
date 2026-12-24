//! A window that opens a panel and a sign, and that changes its own size.

const std = @import("std");
const builtin = @import("builtin");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// Which window is each one. The first one is `.main`.
const panel_window: gpuzi.WindowIndex = .of(1);
const sign_window: gpuzi.WindowIndex = .of(2);

const small: gpuzi.Size = .{ .width = 320, .height = 260 };
const large: gpuzi.Size = .{ .width = 480, .height = 360 };

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        buttons: [4]gpuzi.Entity(gpuzi.Button),
        sign: gpuzi.Entity(Sign),
        is_large: bool = false,
        is_tall: bool = false,
        is_open: bool = false,
    },

    /// A part of the desktop, where Linux has them.
    pub fn open_panel(page: *Page, context: *Context) void {
        if (page.state.is_open) return;
        page.state.is_open = true;
        context.open_window(panel_window, page.state.sign, .{
            .title = "Panel",
            .size = .{ .width = 400, .height = 40 },
            .linux = .{ .layer = panel(40) },
        });
    }

    /// Its place, how much it takes from the windows, and all that a layer says.
    pub fn change_panel(page: *Page, context: *Context) void {
        if (!page.state.is_open) return;
        page.state.is_tall = !page.state.is_tall;
        const height: u32 = if (page.state.is_tall) 80 else 40;
        context.ask_window_in(panel_window, .{ .layer = panel(height) });
    }

    fn panel(height: u32) gpuzi.linux.Layer {
        return .{
            .edge = .bottom,
            .size = .{ .width = 0, .height = height },
            .reserved = height,
        };
    }

    /// The clicks on it go to what is behind.
    pub fn open_sign(page: *Page, context: *Context) void {
        const size: gpuzi.Size = .{ .width = 240, .height = 80 };
        const over_all: gpuzi.linux.Layer = .{ .depth = .overlay, .size = size };
        context.open_window(sign_window, page.state.sign, .{
            .title = "Sign",
            .size = size,
            .title_bar = .app,
            .takes_input = false,
            .linux = .{ .layer = if (builtin.os.tag == .linux) over_all else null },
        });
    }

    pub fn change_size(page: *Page, context: *Context) void {
        page.state.is_large = !page.state.is_large;
        context.ask_window(.{ .size = if (page.state.is_large) large else small });
    }

    pub fn closed(page: *Page, _: *Context) void {
        page.state.is_open = false;
        page.state.is_tall = false;
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{
            .direction = .column,
            .padding = .all(24),
            .gap = 12,
            .align_items = .start,
        } });
        for (page.state.buttons) |button| try builder.leaf(.{ .view = button.view() });
        const size = context.window_state().size;
        var room: [48]u8 = undefined;
        const text = std.fmt.bufPrint(&room, "{d} by {d}", .{ size[0], size[1] }) catch "";
        try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        builder.close();
    }
};

const Sign = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Sign, _: *const gpuzi.Context(Sign), builder: *gpuzi.Builder) !void {
        try builder.leaf(.{
            .style = .{ .grow = 1, .padding = .all(10) },
            .fill = theme.surface,
            .text = .{ .bytes = "Only to look at", .style = theme.text },
        });
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{ .of(Page, 1), .of(Sign, 1), .of(gpuzi.Button, 4) },
    // Up to 16. Each one takes its memory at the start.
    .windows = 3,
};

fn show_page(ui: *gpuzi.Ui) !void {
    const labels = [_][]const u8{ "Panel", "Another height", "Sign", "Another size" };
    var buttons: [labels.len]gpuzi.Entity(gpuzi.Button) = undefined;
    for (&buttons, labels) |*button, label| {
        button.* = try ui.create(gpuzi.Button, .{ .data = .{ .label = label } });
    }
    const sign = try ui.create(Sign, .{});
    const page = try ui.create(Page, .{ .state = .{ .buttons = buttons, .sign = sign } });
    const handlers = [_]gpuzi.Handler{
        page.on(.open_panel), page.on(.change_panel), page.on(.open_sign), page.on(.change_size),
    };
    for (buttons, handlers) |button, handler| {
        var lease = ui.lease(button).?;
        defer lease.release();
        lease.value.state.on_press = handler;
    }
    // Also when the desktop has no panels, and then it never opened.
    ui.hear_closed(panel_window, page.on(.closed));
    ui.show(page);
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_page(&ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "Windows",
        .app_id = "org.example.windows",
        .size = small,
    }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "windows: it opens a panel, and changes its own size" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init_with(gpa, &ui, .{
        .windows = options.windows,
        .open_at_start = 0,
        .size = small,
    });
    defer person.deinit();

    try expect(person.sees("320 by 260"));
    try person.clicks("Another size");
    try expect(person.sees("480 by 360"));
    try person.clicks("Panel");
    const other = &person.app.others[0].?;
    try expect(other.is_open);
    try std.testing.expectEqual(40, other.geometry.size.height);
    try person.clicks("Another height");
    try std.testing.expectEqual(80, other.geometry.size.height);
}
