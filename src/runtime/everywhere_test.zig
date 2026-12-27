//! An app that goes on without a window: its icon in the tray, the shortcuts that it hears in any
//! app, and the window that it puts away and brings back. A script says what the desktop and the
//! person do.

const std = @import("std");
const core = @import("core");
const loop_zig = @import("loop.zig");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const WindowIndex = stdx.WindowIndex;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_strings = std.testing.expectEqualStrings;

const Entry = enum { show, sound, away, quit };
const Global = enum { show, pause };
const picture: [4]u8 = @splat(255);

/// One more than there is room for.
const three = [_]stdx.GlobalShortcut{
    .of("Show the notes", Global.show, "ctrl+alt+n"),
    .of("Pause", Global.pause, "ctrl+alt+p"),
    .of("Another", Entry.quit, "ctrl+alt+q"),
};

fn shown(is_loud: bool) stdx.Tray {
    return .{
        .title = "Notes",
        .picture = .{ .side = 1, .bytes = &picture },
        .menu = if (is_loud) &loud else &silent,
    };
}

const loud = menu_of(true);
const silent = menu_of(false);

fn menu_of(is_loud: bool) [5]stdx.AppMenuItem {
    return .{
        .of("Show", Entry.show),
        .{ .action = .{
            .title = "Sound",
            .action = .of(Entry.sound),
            .is_checked = is_loud,
        } },
        .of("Go away", Entry.away),
        .line,
        .of("Quit", Entry.quit),
    };
}

/// Writes down what it hears, with a letter for each kind of thing.
const Notes = struct {
    const Context = core.Context(Notes);

    state: struct {
        has_tray: bool = false,
        is_loud: bool = true,
        notes: [64]u8 = @splat(0),
        size: u32 = 0,
    } = .{},
    data: struct { hidden: *Hidden },

    /// What the view saw of its window, each time that it was described.
    const Hidden = struct { seen: [16]bool = undefined, count: u32 = 0 };

    /// What it points to belongs to the test.
    pub fn deinit(_: *Notes) void {}

    fn note(notes: *Notes, bytes: []const u8) void {
        @memcpy(notes.state.notes[notes.state.size..][0..bytes.len], bytes);
        notes.state.size += @intCast(bytes.len);
    }

    pub fn hear_tray(notes: *Notes, context: *Context, news: stdx.TrayNews) void {
        switch (news.what) {
            .shown, .missing => {
                notes.state.has_tray = news.what == .shown;
                notes.note(if (notes.state.has_tray) "t" else "n");
            },
            .pressed => notes.note("p"),
            .chosen => switch (news.as(Entry).?) {
                .show => context.raise_window(.main),
                .sound => {
                    notes.state.is_loud = !notes.state.is_loud;
                    context.show_tray(shown(notes.state.is_loud), context.on(.hear_tray)) catch
                        unreachable;
                },
                .away => {
                    const wide: [65 * 65][4]u8 = @splat(picture);
                    context.show_tray(.{
                        .title = "Large",
                        .picture = .{ .side = 65, .bytes = std.mem.asBytes(&wide) },
                    }, context.on(.hear_tray)) catch notes.note("f");
                    context.hide_tray();
                },
                .quit => context.close_window(.main),
            },
        }
    }

    /// What a timer of the app finds, and what somebody who does not see the window does.
    pub fn look(notes: *Notes, context: *Context) void {
        notes.note(if (context.window_state().is_hidden) "h" else "v");
    }

    pub fn close_asked(notes: *Notes, context: *Context) void {
        notes.note(if (context.is_quit_asked()) "Q" else "c");
        if (notes.state.has_tray and !context.is_quit_asked()) return context.hide_window(.main);
        context.close_window(.main);
    }

    pub fn hear_shortcut(notes: *Notes, context: *Context, news: stdx.GlobalShortcutNews) void {
        notes.note(@tagName(news.as(Global).?)[0..1]);
        switch (news.what) {
            .ready => notes.note(context.told()),
            .refused => notes.note("-"),
            .missing => {
                notes.note("?");
                const handler = context.on(.hear_shortcut);
                context.ask_global_shortcuts(&three, handler) catch notes.note("f");
                context.ask_global_shortcuts(three[0..1], handler) catch unreachable;
            },
            .pressed => notes.note("!"),
        }
    }

    pub fn describe(notes: *const Notes, context: *const Context, builder: *core.Builder) !void {
        const hidden = notes.data.hidden;
        hidden.seen[hidden.count] = context.window_state().is_hidden;
        hidden.count += 1;
        try builder.leaf(.{});
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    hidden: Notes.Hidden = .{},
    notes: core.Entity(Notes) = undefined,

    /// In place, because the notes keep a pointer to what they saw.
    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.* = .{ .ui = undefined, .app = undefined };
        case.ui = try .init(allocator, .{
            .entities = &.{.of(Notes, 1)},
            .fonts = null,
            .sources = .{
                .desktop = .{ .name = "Notes", .tray = .{}, .global_shortcuts = 2 },
                .is_scripted = true,
            },
        });
        errdefer case.ui.deinit(allocator);
        case.app = try .init(allocator, .{});
        errdefer case.app.deinit(allocator);
        case.notes = try case.ui.store.create(Notes, .{ .data = .{ .hidden = &case.hidden } });
        case.ui.show(case.notes);
        case.ui.hear_close(.main, case.notes.on(.close_asked));
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    /// As an app does in `main`, before it runs, with `gpuzi.Ui`.
    fn show_tray(case: *Case) !void {
        const listener = case.notes.on(.hear_tray);
        try case.ui.desktop.everywhere.show_tray(&case.ui.sources, shown(true), listener);
    }

    fn expect_notes(case: *const Case, expected: []const u8) !void {
        const state = &case.ui.store.read(case.notes).?.state;
        try expect_strings(expected, state.notes[0..state.size]);
    }
};

fn tray(time_ns: u64, news: stdx.TrayNews) platform.Moment {
    return .{ .time_ns = time_ns, .event = .{ .desktop = .{ .tray = news } } };
}

fn shortcut(
    time_ns: u64,
    what: stdx.GlobalShortcutNews.What,
    which: Global,
    keys: []const u8,
) platform.Moment {
    const said: platform.DesktopNews = .{ .global_shortcut = .{
        .news = .of(what, .of(which)),
        .keys = keys,
    } };
    return .{ .time_ns = time_ns, .event = .{ .desktop = said } };
}

test "everywhere: an app closes its last window, stays in the tray and opens it again there" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    try case.app.run(case.ui.view(), &.{
        .{ .time_ns = 1 },
        tray(2, .of(.shown)),
        .{ .time_ns = 3, .event = .close_requested },
        .{ .time_ns = 4 },
        // Nobody sees it, and the app still hears.
        tray(5, .of(.pressed)),
        tray(6, .choice(.of(Entry.show))),
        .{ .time_ns = 7 },
        .{ .time_ns = 8, .event = .close_requested },
        .{ .time_ns = 9 },
        // The end of a script asks the app to quit.
    });
    try case.expect_notes("tcpcQ");
    // Away, back, and away again, which is how the script leaves it.
    try std.testing.expectEqualSlices(
        bool,
        &.{ false, true, false, true },
        case.hidden.seen[0..case.hidden.count],
    );
    try expect(case.app.hidden_windows[0]);
}

test "everywhere: who asks for the state of its window hears that the desktop hid it" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    var geometry = case.app.geometry;
    geometry.state.is_hidden = true;
    try case.app.run(case.ui.view(), &.{
        .{ .time_ns = 1 },
        .{ .time_ns = 2, .event = .{ .geometry = geometry } },
        .{ .time_ns = 3 },
        .{ .time_ns = 4, .event = .{ .geometry = case.app.geometry } },
        .{ .time_ns = 5 },
    });
    const seen = case.hidden.seen[0..case.hidden.count];
    try std.testing.expectEqualSlices(bool, &.{ false, true, false }, seen);
}

test "everywhere: a window that is put away is not read, and the app knows it at once" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    try case.app.run(case.ui.view(), &.{ .{ .time_ns = 1 }, tray(2, .of(.shown)) });
    const ui = &case.ui;
    try expect(ui.read(.main) != null);
    var opener = ui.opener;
    defer ui.opener = opener;
    const view = ui.view();
    // The end of the script put it away, and nothing was drawn since.
    view.windows.?(view.context, .{
        .context = &case,
        .open = &Simple.open,
        .close = &Simple.close,
        .control = &Simple.control,
        .raise = &Simple.raise,
        .hide = &Simple.hide,
        .name = &Simple.name,
    });
    opener = ui.opener;
    ui.store.wish_window(.{ .hide = .main });
    _ = ui.look();
    try expect_equal(null, ui.read(.main));
    _ = ui.store.dispatch(case.notes.on(.look));
    ui.store.wish_window(.{ .raise = .main });
    _ = ui.look();
    _ = ui.store.dispatch(case.notes.on(.look));
    try case.expect_notes("tQhv");
}

test "everywhere: who asks the app to quit is told apart from who closes its window" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    try case.app.run(case.ui.view(), &.{
        tray(1, .of(.shown)),
        .{ .time_ns = 2, .event = .close_requested },
        .{ .time_ns = 3, .event = .quit_requested },
        // It ended, so this one is not heard.
        tray(4, .of(.pressed)),
    });
    try case.expect_notes("tcQ");
}

test "everywhere: an entry of the tray ends the app, and another one changes its own mark" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    try expect(case.app.tray() == null);
    try case.app.run(case.ui.view(), &.{
        tray(1, .of(.shown)),
        tray(2, .choice(.of(Entry.sound))),
        tray(3, .choice(.of(Entry.quit))),
        tray(4, .of(.pressed)),
    });
    try case.expect_notes("t");
    const now = case.app.tray().?;
    try expect_strings("Notes", now.title);
    try expect_strings("Sound", now.menu[1].action.title);
    try expect(!now.menu[1].action.is_checked);
}

test "everywhere: without a tray the app closes as any other" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    try case.app.run(case.ui.view(), &.{
        tray(1, .of(.missing)),
        .{ .time_ns = 2, .event = .close_requested },
        tray(3, .of(.shown)),
    });
    try case.expect_notes("nc");
    try expect(!case.app.hidden_windows[0]);
}

test "everywhere: a tray that is gone is not heard, and one that does not fit is refused" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    try case.app.run(case.ui.view(), &.{
        tray(1, .of(.shown)),
        tray(2, .choice(.of(Entry.away))),
        tray(3, .of(.pressed)),
    });
    try case.expect_notes("tfQ");
    try expect(case.app.tray() == null);
}

test "everywhere: a shortcut is heard by its name, with the keys that the desktop gave" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const listener = case.notes.on(.hear_shortcut);
    try case.ui.desktop.everywhere.ask_global_shortcuts(&case.ui.sources, three[0..2], listener);
    try case.app.run(case.ui.view(), &.{
        // Nobody can press it before it is there.
        shortcut(1, .pressed, .show, ""),
        shortcut(2, .ready, .show, "Ctrl+Alt+M"),
        shortcut(3, .refused, .pause, ""),
        shortcut(4, .pressed, .show, ""),
        shortcut(5, .pressed, .pause, ""),
        // The person changes their mind later.
        shortcut(6, .refused, .show, ""),
        shortcut(7, .ready, .pause, "F1"),
        shortcut(8, .pressed, .pause, ""),
        shortcut(9, .missing, .pause, ""),
        // It asked for others, and this one is not among them.
        shortcut(10, .ready, .pause, "F1"),
    });
    try case.expect_notes("sCtrl+Alt+Mp-s!s-pF1p!p?fQ");
    try expect_equal(1, case.app.global_shortcuts().len);
    try expect_strings("show", case.app.global_shortcuts()[0].name);
}

test "everywhere: an app may start without a window" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    case.ui.store.wish_window(.{ .hide = .main });
    try case.app.run(case.ui.view(), &.{ .{ .time_ns = 1 }, tray(2, .of(.shown)) });
    try expect(case.app.hidden_windows[0]);
    try expect(case.hidden.seen[0]);
}

/// A desktop that cannot put a window away.
const Simple = struct {
    var asked: ?struct { window: WindowIndex, is_minimize: bool } = null;
    var raised: ?struct { window: WindowIndex, has_word: bool } = null;

    fn open(_: *anyopaque, _: WindowIndex, _: loop_zig.WindowOptions) loop_zig.OpenError!void {
        return error.OpenFailed;
    }

    fn close(_: *anyopaque, _: WindowIndex) void {}

    fn hide(_: *anyopaque, _: WindowIndex) void {}

    fn control(_: *anyopaque, window: WindowIndex, command: stdx.WindowCommand) void {
        asked = .{ .window = window, .is_minimize = command == .minimize };
    }

    fn raise(_: *anyopaque, window: WindowIndex, word: [:0]const u8) void {
        raised = .{ .window = window, .has_word = word.len > 0 };
    }

    fn name(_: *anyopaque, _: WindowIndex) []const u8 {
        return "";
    }
};

test "everywhere: where a window cannot be put away it is minimized, so the person finds it" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.show_tray();
    const view = case.ui.view();
    try case.app.run(view, &.{tray(1, .of(.shown))});
    view.windows.?(view.context, .{
        .context = &case,
        .open = &Simple.open,
        .close = &Simple.close,
        .control = &Simple.control,
        .raise = &Simple.raise,
        .name = &Simple.name,
    });
    _ = view.asks_to_close.?(view.context, .main).?;
    try expect_equal(.main, Simple.asked.?.window);
    try expect(Simple.asked.?.is_minimize);
    // The word that the desktop gave for the last press goes with it, where there is one.
    _ = view.desktop.?(view.context, .{ .tray = .choice(.of(Entry.show)) });
    try expect_equal(.main, Simple.raised.?.window);
    try expect(!Simple.raised.?.has_word);
}
