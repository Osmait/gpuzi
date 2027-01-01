//! What the computer says of itself, as an app hears it (ADR 0110).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const Seen = struct {
    text_scale: f32 = 0,
    buttons: stdx.TitleButtons = .{},
    saves: bool = false,
    heat: stdx.Heat = .usual,
    notices: stdx.NoticeAccess = .unknown,
    layout: stdx.ShortName = .{},
    display: ?stdx.Display = null,
    /// Of a number that no computer has.
    beyond: ?stdx.Display = null,
    count: u32 = 0,
};

const Page = struct {
    state: struct { slept: [4]bool = @splat(false), count: u32 = 0 } = .{},
    data: struct { seen: *Seen },

    /// What it points to belongs to the test.
    pub fn deinit(_: *Page) void {}

    pub fn sleep(page: *Page, _: *core.Context(Page), falls: bool) void {
        page.state.slept[page.state.count] = falls;
        page.state.count += 1;
    }

    pub fn describe(
        page: *const Page,
        context: *const core.Context(Page),
        builder: *core.Builder,
    ) !void {
        page.data.seen.* = .{
            .text_scale = context.text_scale(),
            .buttons = context.title_buttons(),
            .saves = context.saves_power(),
            .heat = context.heat(),
            .notices = context.notice_access(),
            .layout = .of(context.keyboard_layout()),
            .display = context.display(1),
            .beyond = context.display(stdx.displays_max),
            .count = page.data.seen.count + 1,
        };
        try builder.leaf(.{});
    }
};

test "surroundings: a view reads them, and is described again when they change" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .sources = .{ .desktop = .{ .name = "Page" }, .is_scripted = true },
    });
    defer ui.deinit(allocator);
    var seen: Seen = .{};
    const page = try ui.store.create(Page, .{ .data = .{ .seen = &seen } });
    ui.hear_sleep(page.on(.sleep));
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    const screen: stdx.Display = .{
        .name = .of("DP-1"),
        .size = .{ .width = 1920, .height = 1080 },
        .scale = 1.5,
    };
    var room: [stdx.Display.bytes_max]u8 = undefined;
    const told = screen.write(&room);
    const buttons: stdx.TitleButtons = .parse("close:");
    const news = [_]platform.DesktopNews{
        .{ .text_scale = 1.5 },
        .{ .title_buttons = buttons },
        .{ .saves_power = true },
        .{ .heat = .serious },
        .{ .notice_access = .blocked },
        .{ .keyboard_layout = "Spanish" },
        .{ .display = .{ .number = 1, .told = told } },
        // One that no computer has. It is dropped.
        .{ .display = .{ .number = stdx.displays_max, .told = told } },
        .{ .sleeps = true },
        .{ .sleeps = false },
    };
    var script: [news.len + 1]platform.Moment = undefined;
    for (news, script[0..news.len], 1..) |each, *moment, index| {
        moment.* = .{ .time_ns = index * 20_000_000, .event = .{ .desktop = each } };
    }
    script[news.len] = .{ .time_ns = (news.len + 2) * 20_000_000 };
    try app.run(ui.view(), &script);
    try expect_equal(1.5, seen.text_scale);
    try expect_equal(buttons, seen.buttons);
    try expect_equal(true, seen.saves);
    try expect_equal(.serious, seen.heat);
    try expect_equal(.blocked, seen.notices);
    try std.testing.expectEqualStrings("Spanish", seen.layout.slice());
    try expect_equal(screen, seen.display.?);
    try expect_equal(null, seen.beyond);
    // None of it is of the window, so pulling its edge describes nobody again.
    const count_before = seen.count;
    var steps: [4]platform.Moment = undefined;
    for (&steps, 1..) |*moment, index| moment.* = .{
        .time_ns = (script.len + 2 + index) * 20_000_000,
        .event = .{ .geometry = .{
            .size = .{ .width = 300 + @as(u32, @intCast(index)), .height = 200 },
            .scale_120 = 120,
        } },
    };
    try app.run(ui.view(), &steps);
    try expect_equal(count_before, seen.count);
    const state = ui.store.read(page).?.state;
    try expect_equal(2, state.count);
    try expect_equal([4]bool{ true, false, false, false }, state.slept);
}

const Verb = enum { open, close, erase };

const Notes = struct {
    state: struct { opened: u32 = 0, links: u32 = 0, last: [16]u8 = @splat(0) } = .{},

    pub fn answer(notes: *Notes, _: *core.Context(Notes), verb: Verb) void {
        if (verb == .open) notes.state.opened += 1;
    }

    pub fn take_links(notes: *Notes, context: *core.Context(Notes)) void {
        var links = context.told_links();
        while (links.next()) |given| {
            notes.state.links += 1;
            const link = switch (given) {
                .file, .link => |text| text,
            };
            @memcpy(notes.state.last[0..link.len], link);
        }
    }

    pub fn describe(
        _: *const Notes,
        context: *const core.Context(Notes),
        builder: *core.Builder,
    ) !void {
        try builder.leaf(.{
            .style = .{ .grow = 1 },
            .keys = &.{ .answers = context.answers(Verb, &.{.open}, .answer) },
        });
    }
};

const menus: stdx.AppMenus = .{ .bar = &.{
    .{ .title = "Notes", .items = &.{.{ .system = .{ .title = "Quit Notes", .does = .quit } }} },
    .{ .title = "File", .items = &.{ .of("Open…", Verb.open), .line, .of("Close", Verb.close) } },
} };

test "surroundings: a menu of the system is answered by whoever answers the keys" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Notes, 1)},
        .limits = .{ .nodes = 16, .glyphs = 16 },
        .fonts = null,
        .sources = .{ .desktop = .{ .name = "Notes" }, .is_scripted = true },
    });
    defer ui.deinit(allocator);
    const notes = try ui.store.create(Notes, .{});
    ui.show(notes);
    ui.set_menus(menus);
    ui.hear_links(notes.on(.take_links));
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    const links = "a:1\x00notes://two\x00";
    try app.run(ui.view(), &.{
        // The first frame, because what is not on the screen answers nothing.
        .{ .time_ns = 20_000_000 },
        .{ .time_ns = 40_000_000, .event = .{ .desktop = .{ .menu = .of(Verb.open) } } },
        // Nobody answers this one, so it was gray and cannot be chosen.
        .{ .time_ns = 60_000_000, .event = .{ .desktop = .{ .menu = .of(Verb.close) } } },
        .{ .time_ns = 80_000_000, .event = .{ .desktop = .{ .links = links } } },
        .{ .time_ns = 100_000_000 },
    });
    const state = ui.store.read(notes).?.state;
    try expect_equal(1, state.opened);
    try expect_equal(2, state.links);
    try std.testing.expectStringStartsWith(&state.last, "notes://two");
    const asked = app.menus.?;
    try expect_equal(2, asked.menus.bar.len);
    try expect_equal(true, asked.can_do(asked.context, .of(Verb.open)));
    try expect_equal(false, asked.can_do(asked.context, .of(Verb.erase)));
}
