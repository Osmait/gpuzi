//! An app that asks the desktop for things, with this program as its desktop: it is the bus, the
//! portals and who shows the notices, at the other end of a real socket (U19, U20).
//!
//! portals [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const Desk = @import("desk.zig").Desk;
const Stage = @import("stage").Stage(Asker);

const Wish = enum(u8) { open, save, folder, link, notice, take_away, file, place, none };
const row_height = 10;
const portal_name = "org.freedesktop.portal.Desktop";
const notifier_name = "org.freedesktop.Notifications";

/// Each row asks for one thing.
const Asker = struct {
    state: State = .{},

    const Context = gpuzi.Context(Asker);

    const State = struct {
        answer_count: u32 = 0,
        answer: gpuzi.FilesAnswer = .cancelled,
        paths: [256]u8 = undefined,
        paths_size: u32 = 0,
        ticket: u32 = 0,
        news: [256]gpuzi.NoticeNews = undefined,
        news_count: u32 = 0,
    };

    pub fn describe(_: *const Asker, context: *const Context, builder: *gpuzi.Builder) !void {
        // Seen in what is painted.
        const shade: u8 = @backingInt(context.color_scheme());
        const stillness: u8 = @intFromBool(context.reduces_motion());
        try builder.open(.{ .style = .{ .direction = .column } });
        for (std.enums.values(Wish)) |wish| try builder.leaf(.{
            .key = @backingInt(wish) + 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = row_height } },
            .fill = .{ .red = 10 + shade, .green = stillness, .blue = 0 },
            .on_click = context.on_with(.ask, wish),
        });
        builder.close();
    }

    pub fn ask(asker: *Asker, context: *Context, wish: Wish) void {
        switch (wish) {
            .open => context.choose_files(.{
                .kind = .open_many,
                .title = "Open <it>",
                .filters = &.{.{ .name = "Images", .patterns = &.{ "*.png", "*.svg" } }},
            }, context.on(.answered)),
            .save => context.choose_files(.{
                .kind = .save,
                .title = "Save",
                .name = "a\xff.txt",
                .folder = "/some where",
            }, context.on(.answered)),
            .folder => context.choose_files(.{
                .kind = .folder,
                .title = "Where",
            }, context.on(.answered)),
            .link => context.open_link("https://example.org/?a=1&b=ñ"),
            .notice => asker.state.ticket = context.show_notice(.{
                .title = "It is <done>",
                .body = "1 < 2 & more",
                .buttons = &.{ "Again", "Never" },
                .urgency = .critical,
            }, context.on(.noticed)),
            .take_away => context.close_notice(asker.state.ticket),
            // One that every computer has.
            .file => context.open_file("/etc/passwd"),
            .place => context.show_in_folder("/etc/passwd"),
            .none => context.open_file("/etc/no such file"),
        }
    }

    pub fn answered(asker: *Asker, context: *Context, answer: gpuzi.FilesAnswer) void {
        const state = &asker.state;
        state.answer_count += 1;
        state.answer = answer;
        state.paths_size = 0;
        var paths = context.told_paths();
        while (paths.next()) |path| {
            @memcpy(state.paths[state.paths_size..][0..path.len], path);
            state.paths[state.paths_size + path.len] = '|';
            state.paths_size += @intCast(path.len + 1);
        }
    }

    pub fn noticed(asker: *Asker, _: *Context, news: gpuzi.NoticeNews) void {
        const state = &asker.state;
        state.news[state.news_count % state.news.len] = news;
        state.news_count += 1;
    }
};

const Case = struct {
    stage: Stage,
    desk: Desk,

    fn init(case: *Case, gpa: std.mem.Allocator) !void {
        case.desk = try .init(gpa);
        errdefer case.desk.deinit(gpa);
        var ui: gpuzi.Ui = try .init(gpa, .{
            .entities = &.{.of(Asker, 1)},
            .limits = .{ .nodes = 16, .descriptions = 16 },
            .fonts = null,
            .sources = .{
                .desktop = .{ .name = "Asker", .id = "org.example.Asker" },
                // This desktop has no screen reader to talk to.
                .voice = null,
                .linux = .{ .session_bus = case.desk.address() },
            },
        });
        errdefer ui.deinit(gpa);
        const root = try ui.create(Asker, .{});
        ui.show(root);
        const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
            .size = .{ .width = 100, .height = 100 },
        });
        case.stage = .{ .ui = ui, .app = app, .root = root };
        const desktop = &case.stage.ui.inner.sources.desktop.?;
        // The one of a Mac has the one of the bus inside.
        const has_books = @hasField(@TypeOf(desktop.*), "books");
        try case.desk.greet(if (has_books) &desktop.books else desktop);
        // The first frame, and the first question.
        try case.stage.run(&.{});
        try case.desk.listen();
    }

    fn deinit(case: *Case, gpa: std.mem.Allocator) void {
        case.stage.deinit(gpa);
        case.desk.deinit(gpa);
    }

    fn click(case: *Case, wish: Wish) !void {
        try case.stage.click(case.stage.root.view(), @backingInt(wish) + 1);
        // What was asked leaves with the next turn.
        try case.stage.run(&.{});
        try case.desk.listen();
    }

    /// The app hears what the desktop said.
    fn hear(case: *Case) !void {
        case.desk.speak();
        try case.stage.run(&.{});
        // It may have answered.
        try case.desk.listen();
    }

    /// The program that shows dialogs ends with one open, and before it said how it is called. Then
    /// the window does. Each one answers, and the next one is not in its way. `count` is how many
    /// answers there will be after the first of them.
    fn gone(case: *Case, count: u32) !void {
        const desk = &case.desk;
        try case.click(.open);
        desk.show_dialog("/request/5");
        desk.change_owner("org.example.Other", "");
        try case.hear();
        try expect(case.stage.state().answer_count == count - 1, "another program is not ours");
        desk.change_owner(portal_name, "");
        try case.hear();
        try case.expect_files(count, .failed, "");
        try case.click(.open);
        desk.change_owner(portal_name, ":1.3");
        try case.hear();
        try case.expect_files(count + 1, .failed, "");

        const desktop = &case.stage.ui.inner.sources.desktop.?;
        try case.click(.open);
        desk.show_dialog("/request/6");
        try case.hear();
        desktop.forget(.main);
        try case.hear();
        try case.expect_files(count + 2, .cancelled, "");
        try std.testing.expectEqualStrings("/request/6", desk.closed());
        // Before it has a name it goes as soon as it has one.
        try case.click(.open);
        desktop.forget(.main);
        try case.hear();
        try case.expect_files(count + 3, .cancelled, "");
        desk.show_dialog("/request/7");
        try case.hear();
        try std.testing.expectEqualStrings("/request/7", desk.closed());
        try case.click(.open);
        desk.show_dialog("/request/8");
        desk.choose("/request/8", 0, &.{"file:///c"});
        try case.hear();
        try case.expect_files(count + 4, .chosen, "/c|");
    }

    fn expect_scheme(case: *const Case, wanted: gpuzi.ColorScheme) !void {
        const fill = case.stage.app.shown()[0].color;
        try std.testing.expectEqual(10 + @as(u8, @backingInt(wanted)), fill.red);
    }

    fn expect_stillness(case: *const Case, wanted: bool) !void {
        const fill = case.stage.app.shown()[0].color;
        try std.testing.expectEqual(@intFromBool(wanted), fill.green);
    }

    fn expect_files(
        case: *const Case,
        count: u32,
        answer: gpuzi.FilesAnswer,
        paths: []const u8,
    ) !void {
        const state = case.stage.state();
        try expect(state.answer_count == count, "each dialog answers once");
        try std.testing.expectEqual(answer, state.answer);
        try std.testing.expectEqualStrings(paths, state.paths[0..state.paths_size]);
    }
};

fn expect(is_true: bool, comptime what: []const u8) !void {
    if (is_true) return;
    std.debug.print("portals: not so: {s}\n", .{what});
    return error.CheckFailed;
}

fn color_scheme(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    try case.expect_scheme(.unknown);
    try expect(case.desk.scheme_asked != 0, "the app asks at the start");
    case.desk.answer_scheme(1);
    try case.hear();
    try case.expect_scheme(.dark);
    case.desk.change_setting("org.freedesktop.appearance", "color-scheme", 2);
    try case.hear();
    try case.expect_scheme(.light);
    case.desk.change_setting("org.freedesktop.appearance", "contrast", 1);
    case.desk.change_setting("org.gnome.other", "color-scheme", 1);
    try case.hear();
    // Other settings are something else.
    try case.expect_scheme(.light);
    for ([_][]const u8{ ":1.666", ":1.22", "" }) |stranger| {
        case.desk.sender = stranger;
        case.desk.change_setting("org.freedesktop.appearance", "color-scheme", 1);
        try case.hear();
        try case.expect_scheme(.light);
    }
    // Another program has the name of the portal from now on.
    case.desk.sender = Desk.portal_sender;
    case.desk.change_owner(portal_name, ":1.30");
    case.desk.change_setting("org.freedesktop.appearance", "color-scheme", 1);
    try case.hear();
    try case.expect_scheme(.light);
    case.desk.sender = ":1.30";
    case.desk.change_setting("org.freedesktop.appearance", "color-scheme", 1);
    try case.hear();
    try case.expect_scheme(.dark);
}

fn reduced_motion(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    try expect(case.desk.motion_asked != 0, "the app asks at the start");
    try case.expect_stillness(false);
    case.desk.answer_motion(1);
    try case.hear();
    try case.expect_stillness(true);
    try case.expect_scheme(.unknown);
    case.desk.change_setting("org.freedesktop.appearance", "reduced-motion", 0);
    try case.hear();
    try case.expect_stillness(false);
    // Both change before the app hears of any. It is told one thing at a time.
    case.desk.change_setting("org.freedesktop.appearance", "reduced-motion", 1);
    case.desk.change_setting("org.freedesktop.appearance", "color-scheme", 1);
    try case.hear();
    try case.hear();
    try case.expect_stillness(true);
    try case.expect_scheme(.dark);
}

/// A portal from before `ReadOne`, and one that knows no colors at all.
fn old_portals(gpa: std.mem.Allocator) !void {
    for ([_]bool{ true, false }) |has_scheme| {
        var case: Case = undefined;
        try case.init(gpa);
        defer case.deinit(gpa);
        const desk = &case.desk;
        try expect(desk.scheme_asked_before == 0, "a new portal is asked once");
        desk.refuse_scheme();
        try case.hear();
        try expect(desk.scheme_asked_before != 0, "an old one is asked in its own words");
        if (has_scheme) desk.answer_scheme_before(1) else desk.refuse_scheme_before();
        const asked = desk.scheme_asked_before;
        try case.hear();
        try case.expect_scheme(if (has_scheme) .dark else .unknown);
        try expect(desk.scheme_asked_before == asked, "and nobody insists");
        // What changes later is said in the same way by all of them.
        desk.change_setting("org.freedesktop.appearance", "color-scheme", 2);
        try case.hear();
        try case.expect_scheme(.light);
    }
}

/// Whoever looks at every name of the bus waits for each one of them.
fn calls(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    for ([_][3][]const u8{
        .{ "org.freedesktop.DBus.Peer", "Ping", "" },
        .{ "org.freedesktop.DBus.Peer", "Pong", unknown_method },
        .{ "org.example.Other", "Ping", unknown_method },
    }) |question| {
        const serial = case.desk.call(question[0], question[1]);
        try case.hear();
        // The answer leaves with the next turn.
        try case.hear();
        const failure = case.desk.failure_of(serial) orelse return error.NotAnswered;
        try std.testing.expectEqualStrings(question[2], failure);
    }
}

const unknown_method = "org.freedesktop.DBus.Error.UnknownMethod";

fn dialogs(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    try case.click(.open);
    try std.testing.expectEqualStrings("OpenFile || Open <it> | modal multiple" ++
        " filters:Images(*.png,*.svg)", desk.asked());
    try case.click(.save);
    try expect(desk.dialog_count == 1, "a window has one dialog at a time");
    desk.show_dialog("/request/1");
    desk.choose("/request/other", 0, &.{"file:///no"});
    try case.hear();
    try expect(case.stage.state().answer_count == 0, "another dialog is not ours");
    for ([_][]const u8{ ":1.666", ":1.22", "" }) |stranger| {
        desk.sender = stranger;
        desk.choose("/request/1", 0, &.{"file:///home/evil"});
        desk.change_owner(portal_name, "");
        try case.hear();
        try expect(case.stage.state().answer_count == 0, "only the portal answers its dialog");
    }
    desk.sender = Desk.portal_sender;
    desk.choose("/request/1", 0, &.{ "file:///a%20b/%C3%B1.png", "file:///c" });
    try case.hear();
    try case.expect_files(1, .chosen, "/a b/ñ.png|/c|");

    try case.click(.save);
    try std.testing.expectEqualStrings("SaveFile || Save | modal current_name=a\u{FFFD}.txt" ++
        " current_folder=/some where", desk.asked());
    desk.show_dialog("/request/2");
    desk.choose("/request/2", 1, &.{});
    try case.hear();
    try case.expect_files(2, .cancelled, "");

    try case.click(.folder);
    try std.testing.expectEqualStrings("OpenFile || Where | modal directory", desk.asked());
    desk.refuse_dialog();
    try case.hear();
    try case.expect_files(3, .failed, "");

    // What is not a file of this computer, more of them than there is room for, and none at all.
    const many: [300][]const u8 = @splat("file:///a");
    const wrong = [_][]const []const u8{ &.{ "file:///a", "https://a/b" }, &many, &.{} };
    for (wrong, 4..) |uris, count| {
        try case.click(.open);
        desk.show_dialog("/request/3");
        desk.choose("/request/3", 0, uris);
        try case.hear();
        try case.expect_files(@intCast(count), .failed, "");
    }

    try case.gone(7);

    try openings(&case);

    try case.click(.open);
    desk.show_dialog("/request/4");
    try case.hear();
    desk.leave();
    try case.hear();
    try case.expect_files(12, .failed, "");
    try case.click(.open);
    try case.expect_files(13, .failed, "");
}

/// A link, and files that are given open.
fn openings(case: *Case) !void {
    const desk = &case.desk;
    try case.click(.link);
    try std.testing.expectEqualStrings("OpenURI || https://example.org/?a=1&b=ñ |", desk.asked());
    try case.click(.file);
    try std.testing.expectEqualStrings("OpenFile || 1 |", desk.asked());
    try case.click(.place);
    try std.testing.expectEqualStrings("OpenDirectory || 1 |", desk.asked());
    // Of a file that is not there nobody is asked.
    try case.click(.none);
    try std.testing.expectEqualStrings("OpenDirectory || 1 |", desk.asked());
}

fn notices(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    try case.click(.notice);
    try std.testing.expectEqualStrings("Notify Asker 0 org.example.Asker | It is <done> | " ++
        "1 &lt; 2 &amp; more | default= 0=Again 1=Never | desktop-entry=org.example.Asker " ++
        "urgency=2 | -1", desk.asked());
    const first = case.stage.state().ticket;
    // Nobody showed them yet, and the bus started somebody who does.
    desk.start_owner(notifier_name, Desk.portal_sender);
    desk.show_notice(40);
    try case.hear();
    try strangers_press(&case);
    desk.press_notice(40, "1", "");
    try case.hear();
    desk.press_notice(41, "0", "");
    desk.press_notice(40, "9", "");
    desk.press_notice(40, "default", "a word");
    try case.hear();
    // The word is of the press on the notice, and not of its buttons.
    try expect_raised(&case.stage.app, "a word");
    desk.close_notice(40);
    desk.press_notice(40, "0", "");
    try case.hear();
    try expect_news(&case, &.{
        .{ .ticket = first, .what = .pressed, .button = 1 },
        .{ .ticket = first, .what = .opened },
        .{ .ticket = first, .what = .closed },
    });

    // Taken away before the desktop said what it is called.
    try case.click(.notice);
    try case.click(.take_away);
    try expect(desk.closed_id == 0, "it has no name yet");
    desk.show_notice(50);
    try case.hear();
    try expect(desk.closed_id == 50, "it goes as soon as it has one");
    desk.close_notice(50);
    try case.hear();
    try expect(case.stage.state().news_count == 4, "and its end is heard");

    // One that the desktop refuses was never there.
    try case.click(.notice);
    desk.refuse_notice();
    try case.hear();
    try expect(case.stage.state().news_count == 5, "it closes");

    try nobody_shows(&case, 5);

    // Of too many the first one is forgotten, and nothing else is.
    for (0..17) |index| {
        try case.click(.notice);
        desk.show_notice(@intCast(100 + index));
        try case.hear();
    }
    desk.close_notice(100);
    desk.close_notice(101);
    desk.close_notice(116);
    try case.hear();
    try expect(case.stage.state().news_count == 9, "the first one is not heard any more");
    desk.leave();
    try case.hear();
    try case.stage.run(&.{ .pointer_left, .pointer_left, .pointer_left, .pointer_left });
    try expect(case.stage.state().news_count == 9 + 14, "all of them close with the desktop");
}

/// Any program may say what it wants of the notice 40, which nobody has touched.
fn strangers_press(case: *Case) !void {
    const desk = &case.desk;
    for ([_][]const u8{ ":1.666", ":1.22", "" }) |stranger| {
        desk.sender = stranger;
        desk.press_notice(40, "0", "a word");
        desk.close_notice(40);
        desk.change_owner(notifier_name, "");
        try case.hear();
        try expect(case.stage.state().news_count == 0, "only who shows a notice tells of it");
    }
    desk.sender = Desk.portal_sender;
}

/// Whoever shows them ends, with one that it never answered about. `count` was heard before.
fn nobody_shows(case: *Case, count: u32) !void {
    const desk = &case.desk;
    try case.click(.notice);
    desk.show_notice(60);
    try case.click(.notice);
    desk.change_owner(notifier_name, ":1.3");
    desk.show_notice(61);
    try case.hear();
    try case.stage.run(&.{.pointer_left});
    try expect(case.stage.state().news_count == count + 2, "both close");
}

const seeds = 200;
const steps = 40;

/// A desktop that says anything at any moment: of dialogs and notices that are not there, twice, or
/// too late. Each dialog still answers once, and nothing is heard of a notice after its end.
fn anything(gpa: std.mem.Allocator, seed: u64) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    var source: std.Random.DefaultPrng = .init(seed);
    const random = source.random();
    var dialogs_shown: u32 = 0;
    var notices_shown: u32 = 0;
    for (0..steps) |_| {
        if (random.uintLessThan(u32, 100) < 45) {
            const wish = random.enumValue(Wish);
            const is_free = !case.stage.ui.inner.sources.desktop.?.is_choosing(.main);
            try case.click(wish);
            switch (wish) {
                .open, .save, .folder => dialogs_shown += @intFromBool(is_free),
                .notice => notices_shown += 1,
                .link, .take_away, .file, .place, .none => {},
            }
            continue;
        }
        for (0..random.uintLessThan(u32, 4)) |_| say_anything(&case.desk, random);
        try case.hear();
    }
    case.desk.leave();
    // Each turn tells one thing, and there is one for each notice and more.
    for (0..8) |_| try case.stage.run(&.{ .pointer_left, .pointer_left });
    const state = case.stage.state();
    try expect(state.answer_count == dialogs_shown, "each dialog answers once");
    try expect_ends(state.news[0..state.news_count], notices_shown);
}

fn say_anything(desk: *Desk, random: std.Random) void {
    const handles = [_][]const u8{ "/request/1", "/request/2" };
    const handle = handles[random.uintLessThan(usize, handles.len)];
    const uris: []const []const u8 = &.{ "file:///a%20b", "file:///c", "http://no" };
    const id = random.uintLessThan(u32, 6);
    switch (random.uintLessThan(u32, 11)) {
        0, 1 => desk.show_dialog(handle),
        2 => desk.choose(handle, random.uintLessThan(u32, 4), uris[0..random.uintAtMost(usize, 3)]),
        3 => desk.refuse_dialog(),
        4, 5 => desk.show_notice(id),
        6 => desk.refuse_notice(),
        7 => desk.press_notice(id, if (random.boolean()) "default" else "1", "word"),
        8 => desk.close_notice(id),
        9 => desk.change_owner(portal_name, if (random.boolean()) "" else ":1.3"),
        10 => desk.change_owner(notifier_name, ""),
        else => unreachable,
    }
}

fn expect_ends(news: []const gpuzi.NoticeNews, shown: u32) !void {
    var is_over: [steps + 1]bool = @splat(false);
    for (news) |one| {
        try expect(one.ticket >= 1 and one.ticket <= shown, "of a notice that was shown");
        try expect(!is_over[one.ticket], "nothing is heard after the end");
        is_over[one.ticket] = one.what == .closed;
    }
    // Those that are too many are the only ones without an end.
    for (1..shown + 1) |ticket| {
        try expect(is_over[ticket] or ticket + 16 <= shown, "the end is heard");
    }
}

fn expect_raised(app: *const gpuzi.testing.HeadlessApp, word: []const u8) !void {
    const raised = app.raised orelse return error.NotRaised;
    try std.testing.expectEqualStrings(word, raised.word);
}

fn expect_news(case: *const Case, wanted: []const gpuzi.NoticeNews) !void {
    const state = case.stage.state();
    try std.testing.expectEqualSlices(gpuzi.NoticeNews, wanted, state.news[0..state.news_count]);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    var ledger_path: ?[]const u8 = null;
    if (words.len == 3 and std.mem.eql(u8, words[1], "--ledger")) {
        ledger_path = words[2];
    } else if (words.len != 1) return error.WrongArguments;
    var debug: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug.allocator();
    try color_scheme(gpa);
    try reduced_motion(gpa);
    try old_portals(gpa);
    try calls(gpa);
    try dialogs(gpa);
    std.debug.print("portals: light and dark, dialogs of files, and a link\n", .{});
    try notices(gpa);
    std.debug.print("portals: notices are shown, pressed, taken away and closed\n", .{});
    for (0..seeds) |seed| anything(gpa, seed) catch |failure| {
        std.debug.print("portals: with seed {d}\n", .{seed});
        return failure;
    };
    std.debug.print("portals: {d} desktops that say anything\n", .{seeds});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    const checks = [_][]const u8{ "portals.dialogs", "portals.notifications" };
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}
