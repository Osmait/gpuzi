//! A clock of work that goes on without a window: it stays in the tray, and a shortcut brings it
//! back from any other app.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// What the menu of the icon has.
const Entry = enum { show, pause, quit };
/// What is heard while any app has the focus.
const Global = enum { show };

/// A disc, of which a Mac only takes the shape.
const disc = blk: {
    @setEvalBranchQuota(20_000);
    const side = 36;
    var pixels: [side * side][4]u8 = @splat(@splat(0));
    for (&pixels, 0..) |*pixel, index| {
        const x = @as(i32, index % side) * 2 - side + 1;
        const y = @as(i32, index / side) * 2 - side + 1;
        if (x * x + y * y < 30 * 30) pixel.* = .{ 137, 180, 250, 255 };
    }
    break :blk pixels;
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        has_tray: bool = false,
        is_paused: bool = false,
        /// As this desktop writes the keys of the shortcut. Empty when it is not heard.
        keys: [48]u8 = @splat(0),
        keys_size: u32 = 0,
    } = .{},

    pub fn hear_tray(page: *Page, context: *Context, news: gpuzi.TrayNews) void {
        switch (news.what) {
            .shown => page.state.has_tray = true,
            .missing => {
                page.state.has_tray = false;
                // Without its icon nobody could find the app again.
                context.raise_window(.main);
            },
            .pressed => context.raise_window(.main),
            .chosen => page.choose(context, news.as(Entry).?),
        }
    }

    fn choose(page: *Page, context: *Context, entry: Entry) void {
        switch (entry) {
            .show => context.raise_window(.main),
            .pause => {
                page.state.is_paused = !page.state.is_paused;
                // The same icon, with a mark in its menu. It fits in the usual room.
                const tray = tray_with(&menu_with(page.state.is_paused));
                context.show_tray(tray, context.on(.hear_tray)) catch unreachable;
                context.notify();
            },
            .quit => context.close_window(.main),
        }
    }

    pub fn close_asked(page: *Page, context: *Context) void {
        const goes_on = page.state.has_tray and !context.is_quit_asked();
        if (goes_on) context.hide_window(.main) else context.close_window(.main);
    }

    pub fn hear_shortcut(page: *Page, context: *Context, news: gpuzi.GlobalShortcutNews) void {
        switch (news.what) {
            .ready => page.keep_keys(context.told()),
            .refused, .missing => page.keep_keys(""),
            .pressed => context.raise_window(.main),
        }
        context.notify();
    }

    fn keep_keys(page: *Page, keys: []const u8) void {
        const size = @min(keys.len, page.state.keys.len);
        @memcpy(page.state.keys[0..size], keys[0..size]);
        page.state.keys_size = @intCast(size);
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        const state = &page.state;
        const keys = state.keys[0..state.keys_size];
        try builder.open(.{ .style = .{
            .grow = 1,
            .direction = .column,
            .padding = .all(24),
            .gap = 8,
        } });
        const doing = if (state.is_paused) "Paused" else "Working";
        try builder.leaf(.{ .text = .{ .bytes = doing, .style = theme.text } });
        const how = if (keys.len > 0) keys else "No keys bring it back";
        try builder.leaf(.{ .text = .{ .bytes = how, .style = theme.text } });
        builder.close();
    }
};

fn menu_with(is_paused: bool) [4]gpuzi.AppMenuItem {
    return .{
        .of("Show", Entry.show),
        .{ .action = .{
            .title = "Pause",
            .action = .of(Entry.pause),
            .is_checked = is_paused,
        } },
        .line,
        .of("Quit", Entry.quit),
    };
}

fn tray_with(menu: []const gpuzi.AppMenuItem) gpuzi.Tray {
    return .{
        .title = "Clock",
        .picture = .{ .side = 36, .bytes = @ptrCast(&disc) },
        .is_symbol = true,
        .menu = menu,
    };
}

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    .sources = .{
        .desktop = .{
            .name = "Clock",
            .id = "org.example.clock",
            // The usual room for an icon with its menu, and one shortcut.
            .tray = .{},
            .global_shortcuts = 1,
        },
    },
};

fn start(ui: *gpuzi.Ui) !void {
    const page = try ui.create(Page, .{});
    ui.show(page);
    ui.hear_close(.main, page.on(.close_asked));
    try ui.show_tray(tray_with(&menu_with(false)), page.on(.hear_tray));
    try ui.ask_global_shortcuts(&.{
        .of("Show the clock", Global.show, "ctrl+alt+k"),
    }, page.on(.hear_shortcut));
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try start(&ui);
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "Clock",
        .app_id = "org.example.clock",
        .size = .{ .width = 320, .height = 140 },
    }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = gpuzi.testing.Person;
const expect = std.testing.expect;

test "tray: the clock goes on without a window, and its icon and its keys bring it back" {
    const gpa = std.testing.allocator;
    var scripted = options;
    // There is no desktop here: what one would say is in the script.
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    try start(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try std.testing.expectEqualStrings("Clock", person.app.tray().?.title);
    try std.testing.expectEqualStrings("show", person.app.global_shortcuts()[0].name);
    try person.hears(.{ .desktop = .{ .tray = .of(.shown) } });
    try person.hears(.{ .desktop = .{ .global_shortcut = .{
        .news = .of(.ready, .of(Global.show)),
        .keys = "Ctrl+Alt+K",
    } } });
    try expect(person.sees("Ctrl+Alt+K"));
    try person.hears(.close_requested);
    try expect(person.app.hidden_windows[0]);
    try person.hears(.{ .desktop = .{ .tray = .choice(.of(Entry.pause)) } });
    try expect(person.sees("Paused"));
    try expect(person.app.tray().?.menu[1].action.is_checked);
    try person.hears(.{ .desktop = .{ .global_shortcut = .{
        .news = .of(.pressed, .of(Global.show)),
    } } });
    try expect(person.app.raised.?.window == .main);
}
