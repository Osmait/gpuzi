//! What the desktop answers is told in the window that it was asked from, wherever the mouse is by
//! then, and what nobody asked in the one where the person writes.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const WindowIndex = stdx.WindowIndex;
const expect_equal = std.testing.expectEqual;

const Asks = enum { files, secret, screen, notice };
const Verb = enum { open };

/// Asks the desktop for something when it is pressed. What it asks of its window when it hears the
/// answer says in which one it was told.
const Page = struct {
    const Context = core.Context(Page);

    state: struct { asks: Asks = .files, told: u32 = 0, failed: u32 = 0 } = .{},

    pub fn ask(page: *Page, context: *Context) void {
        switch (page.state.asks) {
            .files => context.choose_files(.{ .title = "Open" }, context.on(.hear_files)),
            .secret => context.find_secret("https://example.org", context.on(.hear_secret)),
            .screen => context.show_screen(.{}, context.on(.hear_screen)),
            .notice => _ = context.show_notice(.{ .title = "News" }, context.on(.hear_notice)),
        }
    }

    pub fn hear(page: *Page, context: *Context) void {
        page.state.told += 1;
        context.ask_window(.{ .maximize = true });
    }

    pub fn hear_files(page: *Page, context: *Context, _: stdx.FilesAnswer) void {
        page.hear(context);
    }

    pub fn hear_secret(page: *Page, context: *Context, answered: stdx.SecretAnswer) void {
        page.state.failed += @intFromBool(answered == .failed);
        page.hear(context);
    }

    pub fn hear_screen(page: *Page, context: *Context, news: stdx.ScreenNews) void {
        // What the news says can be used as it comes.
        if (news.what != .ended) context.stop_screen(news.video);
        page.hear(context);
    }

    pub fn hear_notice(page: *Page, context: *Context, _: stdx.NoticeNews) void {
        page.hear(context);
    }

    pub fn hear_colors(page: *Page, context: *Context, _: core.ColorScheme) void {
        page.hear(context);
    }

    pub fn hear_sleep(page: *Page, context: *Context, _: bool) void {
        page.hear(context);
    }

    pub fn answer(page: *Page, context: *Context, _: Verb) void {
        page.hear(context);
    }

    pub fn describe(_: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .style = .{ .grow = 1 },
            .on_click = context.on(.ask),
            .keys = &.{ .answers = context.answers(Verb, &.{.open}, .answer) },
        });
    }
};

/// Opens the second window again when it is pressed.
const Door = struct {
    state: struct { page: core.Entity(Page) },

    pub fn open(door: *Door, context: *core.Context(Door)) void {
        context.open_window(.of(1), door.state.page, .{
            .title = "Another one",
            .size = .{ .width = 100, .height = 100 },
        });
    }

    pub fn answer(door: *Door, context: *core.Context(Door), _: Verb) void {
        _ = door;
        context.ask_window(.{ .maximize = true });
    }

    pub fn describe(
        _: *const Door,
        context: *const core.Context(Door),
        builder: *core.Builder,
    ) !void {
        try builder.leaf(.{
            .style = .{ .grow = 1 },
            .on_click = context.on(.open),
            .keys = &.{ .answers = context.answers(Verb, &.{.open}, .answer) },
        });
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),

    /// The door in the first window, and a page in the second one.
    fn init(asks: Asks) !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(Door, 1) },
            .limits = .{ .nodes = 8, .keys = 4 },
            .fonts = null,
            .windows = 2,
            .sources = .{ .desktop = .{ .name = "Pages" }, .is_scripted = true },
        });
        errdefer ui.deinit(allocator);
        const page = try ui.store.create(Page, .{ .state = .{ .asks = asks } });
        ui.show(try ui.store.create(Door, .{ .state = .{ .page = page } }));
        ui.show_in(.of(1), page);
        return .{ .ui = ui, .app = try .init(allocator, .{ .windows = 2 }), .page = page };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn told(case: *const Case) u32 {
        return case.ui.store.read(case.page).?.state.told;
    }
};

/// What happens, with a frame of each window after each thing.
const Script = struct {
    moments: [16]platform.Moment = undefined,
    count: u32 = 0,

    fn add(script: *Script, window: WindowIndex, event: ?platform.Event) void {
        script.count += 1;
        script.moments[script.count - 1] = .{
            .time_ns = script.count * 20 * std.time.ns_per_ms,
            .window = window,
            .event = event,
        };
    }

    fn enter(script: *Script, window: WindowIndex) void {
        script.add(window, .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } });
    }

    fn click(script: *Script, window: WindowIndex) void {
        script.enter(window);
        script.add(window, .{ .input = .{ .button_pressed = .left } });
        script.add(window, .{ .input = .{ .button_released = .left } });
    }

    fn all(script: *const Script) []const platform.Moment {
        return script.moments[0..script.count];
    }
};

test "app desktop: an answer is told in the window that asked, or in the first one after it" {
    for (std.enums.values(Asks)) |asks| {
        for ([_]enum { stays, closes, is_another }{ .stays, .closes, .is_another }) |what| {
            errdefer std.debug.print("{t}, and its window {t}\n", .{ asks, what });
            var case: Case = try .init(asks);
            defer case.deinit();
            var script: Script = .{};
            script.add(.main, null);
            script.click(.of(1));
            if (what != .stays) script.add(.of(1), .close_requested);
            script.enter(.main);
            // One that opens in its place asked for nothing.
            if (what == .is_another) script.click(.main);
            script.add(.main, .{ .desktop = switch (asks) {
                .files => .{ .files = .{ .window = .of(1), .answer = .cancelled } },
                .secret => .{ .secret = .{ .answer = .nothing } },
                .screen => .{ .screen = .{ .what = .ended, .video = 0 } },
                .notice => .{ .notice = .{ .ticket = 1, .what = .opened } },
            } });
            script.add(.main, null);
            try case.app.run(case.ui.view(), script.all());
            try expect_equal(1, case.told());
            try expect_equal(what != .closes, case.app.others[0].?.is_open);
            try expect_equal(1, case.app.command_count);
            const expected: WindowIndex = if (what == .stays) .of(1) else .main;
            try expect_equal(expected, case.app.commands[0].window);
        }
    }
}

test "app desktop: what nobody asked is told in the window with the focus" {
    const news = [_]platform.DesktopNews{
        .{ .color_scheme = .dark },
        .{ .sleeps = true },
        .{ .links = "notes://one\x00" },
        .{ .menu = .of(Verb.open) },
    };
    for ([_]bool{ false, true }) |closes| for (news) |each| {
        errdefer std.debug.print("{t}, and it closes: {}\n", .{ each, closes });
        var case: Case = try .init(.files);
        defer case.deinit();
        case.ui.hear_color_scheme(case.page.on(.hear_colors));
        case.ui.hear_sleep(case.page.on(.hear_sleep));
        case.ui.hear_links(case.page.on(.hear));
        var script: Script = .{};
        script.add(.main, null);
        script.add(.of(1), .{ .input = .focus_gained });
        // The mouse is over the other one.
        script.enter(if (closes) .of(1) else .main);
        if (closes) script.add(.of(1), .close_requested);
        script.add(.main, .{ .desktop = each });
        script.add(.main, null);
        try case.app.run(case.ui.view(), script.all());
        try expect_equal(1, case.app.command_count);
        const expected: WindowIndex = if (closes) .main else .of(1);
        try expect_equal(expected, case.app.commands[0].window);
    };
}

const Opened = struct {
    state: struct { count: u32 = 0, told: [64 << 10]u8 = undefined, told_size: u32 = 0 } = .{},

    pub fn take(opened: *Opened, context: *core.Context(Opened)) void {
        const state = &opened.state;
        state.count += 1;
        var writer: std.Io.Writer = .fixed(&state.told);
        var links = context.told_links();
        while (links.next()) |given| switch (given) {
            .file => |path| writer.print("file {s}|", .{path}) catch unreachable,
            .link => |link| writer.print("link {s}|", .{link}) catch unreachable,
        };
        state.told_size = @intCast(writer.end);
    }

    pub fn describe(_: *const Opened, _: *const core.Context(Opened), b: *core.Builder) !void {
        try b.leaf(.{});
    }
};

test "app desktop: a file to open is its path, and anything else is the link as it was" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Opened, 1)},
        .limits = .{ .nodes = 4, .keys = 4 },
        .sources = .{ .desktop = .{ .name = "Opened" }, .is_scripted = true },
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Opened, .{});
    ui.show(page);
    ui.hear_links(page.on(.take));
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    const many: [platform.links_size_max + 1]u8 = @splat('a');
    // Exactly as many as may come, and nothing ends the last one.
    const all = platform.links_size_max / 4;
    var most: [4 * all]u8 = undefined;
    for (0..all) |index| most[4 * index ..][0..4].* = "b:1\x00".*;
    most[4 * (all - 1) ..][0..4].* = "c:22".*;
    var told: std.Io.Writer.Allocating = .init(allocator);
    defer told.deinit();
    for (1..all) |_| try told.writer.writeAll("link b:1|");
    try told.writer.writeAll("link c:22|");
    for ([_][2][]const u8{
        .{ "file:///tmp/my%20notes.txt\x00a:1\x00", "file /tmp/my notes.txt|link a:1|" },
        .{ "FILE://localhost/a%C3%B1o\x00", "file /a\u{f1}o|" },
        // The shortest path, and one that has the sign itself.
        .{ "file:///\x00file:///100%25\x00", "file /|file /100%|" },
        // Of another computer, badly written, and with a zero that would end it.
        .{ "file://server/a\x00file:///a%2\x00", "link file://server/a|link file:///a%2|" },
        .{ "file:///a%00b\x00file://\x00", "link file:///a%00b|link file://|" },
        // Nobody makes a file of a link with the mark of one.
        .{ "\x01/etc\x00b:2\x00", "link b:2|" },
        // Only to see the app, and too many of them, which nobody hears.
        .{ "", "" },
        .{ &many, "" },
        .{ &most, told.written() },
    }) |pair| {
        errdefer std.debug.print("the links were {s}\n", .{pair[0][0..@min(pair[0].len, 80)]});
        const count = ui.store.read(page).?.state.count;
        const event: platform.Event = .{ .desktop = .{ .links = pair[0] } };
        try app.run(ui.view(), &.{.{ .time_ns = 1, .event = event }});
        const state = &ui.store.read(page).?.state;
        try expect_equal(count + @intFromBool(pair[0].len < many.len), state.count);
        if (state.count == count) continue;
        try std.testing.expectEqualStrings(pair[1], state.told[0..state.told_size]);
    }
}

test "app desktop: a question about a secret while another one waits is answered too" {
    var case: Case = try .init(.secret);
    defer case.deinit();
    var script: Script = .{};
    script.add(.main, null);
    script.click(.of(1));
    script.click(.of(1));
    script.add(.main, null);
    script.add(.main, .{ .desktop = .{ .secret = .{ .answer = .nothing } } });
    script.add(.main, null);
    try case.app.run(case.ui.view(), script.all());
    // The second one hears that it failed, and the first one its own answer.
    try expect_equal(2, case.told());
    try expect_equal(1, case.ui.store.read(case.page).?.state.failed);
}
