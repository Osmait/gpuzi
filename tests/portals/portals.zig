//! An app that asks the desktop for things, with this program as its desktop: it is the bus, the
//! portals and who shows the notices, at the other end of a real socket (U19, U20).
//!
//! portals [--ledger FILE]

const std = @import("std");
const gpuzi = @import("gpuzi");
const ledger = @import("ledger");
const platform = @import("platform");
const Desk = @import("desk.zig").Desk;
const Stage = @import("stage").Stage(Asker);
const screens = @import("screens.zig");

const Wish = enum(u8) {
    open,
    save,
    folder,
    link,
    notice,
    take_away,
    file,
    place,
    find_secret,
    keep_secret,
    forget_secret,
    none,
};
const row_height = 10;
/// The desktop of a Mac has the one of the bus inside.
const has_books = @import("builtin").os.tag == .macos;
const secret_place = "https://example.org";
const portal_name = "org.freedesktop.portal.Desktop";
const notifier_name = "org.freedesktop.Notifications";

/// Whether the app takes its last notice away when one closes.
var tidies = false;
var sound: gpuzi.Notice.Sound = .automatic;

/// Whether the app asks for some things and ends, as a launcher does.
var leaves = false;

/// What the view read the last time that it was described.
var seen: struct {
    text_scale: f32 = 0,
    buttons: gpuzi.TitleButtons = .{},
    saves: bool = false,
    notices: gpuzi.NoticeAccess = .unknown,
} = .{};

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
        slept: [8]bool = undefined,
        slept_count: u32 = 0,
        secret_count: u32 = 0,
        secret_answer: gpuzi.SecretAnswer = .failed,
        secret: [64]u8 = undefined,
        secret_size: u32 = 0,
        links_count: u32 = 0,
        links: [256]u8 = undefined,
        links_size: u32 = 0,
    };

    pub fn take_links(asker: *Asker, context: *Context) void {
        const state = &asker.state;
        state.links_count += 1;
        var links = context.told_links();
        var writer: std.Io.Writer = .fixed(&state.links);
        while (links.next()) |given| switch (given) {
            .file => |path| writer.print("{s}|", .{path}) catch unreachable,
            .link => |link| writer.print("{s}|", .{link}) catch unreachable,
        };
        state.links_size = @intCast(writer.end);
    }

    pub fn hear_secret(asker: *Asker, context: *Context, answer: gpuzi.SecretAnswer) void {
        const state = &asker.state;
        const told = context.told_secret();
        var writer: std.Io.Writer = .fixed(&state.secret);
        writer.print("{s}:{s}", .{ told.account, told.secret }) catch unreachable;
        state.secret_size = @intCast(writer.end);
        state.secret_answer = answer;
        state.secret_count += 1;
    }

    pub fn sleep(asker: *Asker, _: *Context, falls: bool) void {
        asker.state.slept[asker.state.slept_count] = falls;
        asker.state.slept_count += 1;
    }

    pub fn describe(_: *const Asker, context: *const Context, builder: *gpuzi.Builder) !void {
        // Seen in what is painted.
        const shade: u8 = @backingInt(context.color_scheme());
        const stillness: u8 = @intFromBool(context.reduces_motion());
        seen = .{
            .text_scale = context.text_scale(),
            .buttons = context.title_buttons(),
            .saves = context.saves_power(),
            .notices = context.notice_access(),
        };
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
        if (leaves) {
            context.open_link("https://example.org/");
            context.open_file("/etc/passwd");
            context.close_notice(context.show_notice(.{ .title = "Bye" }, context.on(.noticed)));
            return context.close_window(.main);
        }
        switch (wish) {
            .find_secret => context.find_secret(secret_place, context.on(.hear_secret)),
            .forget_secret => context.forget_secret(secret_place, context.on(.hear_secret)),
            .keep_secret => context.keep_secret(
                secret_place,
                .{ .account = "ana", .secret = "new" },
                context.on(.hear_secret),
            ),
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
                .sound = sound,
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

    pub fn noticed(asker: *Asker, context: *Context, news: gpuzi.NoticeNews) void {
        if (tidies and news.what == .closed) context.close_notice(asker.state.ticket);
        const state = &asker.state;
        state.news[state.news_count % state.news.len] = news;
        state.news_count += 1;
    }
};

const Case = struct {
    stage: Stage,
    desk: Desk,

    fn init(case: *Case, gpa: std.mem.Allocator) !void {
        return case.init_with(gpa, null);
    }

    /// `system` is the bus of the system, for an app that hears of the energy.
    fn init_with(case: *Case, gpa: std.mem.Allocator, system: ?*Desk) !void {
        case.desk = try .init(gpa);
        errdefer case.desk.deinit(gpa);
        var ui: gpuzi.Ui = try .init(gpa, .{
            .entities = &.{.of(Asker, 1)},
            .limits = .{ .nodes = 16, .descriptions = 16 },
            .fonts = null,
            .sources = .{
                .desktop = .{
                    .name = "Asker",
                    .id = "org.example.Asker",
                    .hears_power = system != null,
                    .hears_notice_access = true,
                },
                // This desktop has no screen reader to talk to.
                .voice = null,
                .linux = .{
                    .session_bus = case.desk.address(),
                    .system_bus = if (system) |desk| desk.address() else null,
                },
            },
        });
        errdefer ui.deinit(gpa);
        const root = try ui.create(Asker, .{});
        if (system != null) ui.hear_sleep(root.on(.sleep));
        ui.hear_links(root.on(.take_links));
        ui.show(root);
        const app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
            .size = .{ .width = 100, .height = 100 },
        });
        case.stage = .{ .ui = ui, .app = app, .root = root };
        const desktop = &case.stage.ui.inner.sources.desktop.?;
        // The one of a Mac has the one of the bus inside.
        const books = if (has_books) &desktop.books else desktop;
        try case.desk.greet(books);
        if (system) |desk| try desk.greet_bus(&books.power.?.bus);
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

    fn expect_call(case: *const Case, wanted: []const u8) !void {
        try std.testing.expectEqualStrings(wanted, case.desk.asked());
    }

    fn expect_secret(
        case: *const Case,
        count: u32,
        answer: gpuzi.SecretAnswer,
        both: []const u8,
    ) !void {
        const state = case.stage.state();
        try std.testing.expectEqual(count, state.secret_count);
        try std.testing.expectEqual(answer, state.secret_answer);
        try std.testing.expectEqualStrings(both, state.secret[0..state.secret_size]);
    }

    fn expect_links(case: *const Case, count: u32, links: []const u8) !void {
        const state = case.stage.state();
        try std.testing.expectEqual(count, state.links_count);
        try std.testing.expectEqualStrings(links, state.links[0..state.links_size]);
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

/// The size of the texts and the buttons of a window, which only some desktops say.
fn preferences(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    const usual: gpuzi.TitleButtons = .{};
    try std.testing.expectEqual(1, seen.text_scale);
    try std.testing.expectEqual(usual, seen.buttons);
    desk.answer_text_scale(1.25);
    desk.answer_buttons("close:minimize");
    try case.hear();
    try case.hear();
    try std.testing.expectEqual(1.25, seen.text_scale);
    const none: gpuzi.TitleButtons.Button = .none;
    const own: gpuzi.TitleButtons = .{
        .left = .{ .close, none, none },
        .right = .{ .minimize, none, none },
    };
    try std.testing.expectEqual(own, seen.buttons);
    // A key of another place, and a value of another type.
    desk.change_text("org.gnome.other", "button-layout", ":close");
    desk.change_text("org.gnome.desktop.interface", "text-scaling-factor", "2");
    try case.hear();
    try std.testing.expectEqual(own, seen.buttons);
    try std.testing.expectEqual(1.25, seen.text_scale);
    // No letter is as large as a setting may say by mistake.
    for ([_]f64{ 1_000, 0 }, [_]f32{ 4, 0.5 }) |said, read| {
        desk.change_number("org.gnome.desktop.interface", "text-scaling-factor", said);
        try case.hear();
        try std.testing.expectEqual(read, seen.text_scale);
    }
    const layout = ":minimize,maximize,close";
    desk.change_text("org.gnome.desktop.wm.preferences", "button-layout", layout);
    try case.hear();
    try case.hear();
    try std.testing.expectEqual(usual, seen.buttons);
}

/// What the bus of the system says: the computer sleeps, and spends less.
fn energy(gpa: std.mem.Allocator) !void {
    for ([_]u8{ 0, 1 }) |which| {
        var system: Desk = try .init(gpa);
        defer system.deinit(gpa);
        var case: Case = undefined;
        try case.init_with(gpa, &system);
        defer case.deinit(gpa);
        try system.listen();
        try expect(system.sleeper_asked != 0, "the app asks who puts it to sleep");
        // Nobody knows yet who may say it.
        system.sleep(true);
        system.answer_sleeper();
        if (which == 1) system.refuse_profile(0);
        try hear_system(&case, &system);
        try std.testing.expectEqual(0, case.stage.state().slept_count);
        try expect(system.profile_asked[which] != 0, "both names are asked, one after the other");
        system.answer_profile(which, "power-saver");
        try hear_system(&case, &system);
        try std.testing.expect(seen.saves);
        system.change_profile(which, "balanced");
        try hear_system(&case, &system);
        try std.testing.expect(!seen.saves);
        // A whole night between two turns of the loop.
        system.sleep(true);
        system.sleep(false);
        try hear_system(&case, &system);
        const state = case.stage.state();
        const slept = state.slept[0..state.slept_count];
        try std.testing.expectEqualSlices(bool, &.{ true, false }, slept);
        system.sender = ":1.666";
        system.sleep(true);
        system.change_profile(which, "power-saver");
        try hear_system(&case, &system);
        try std.testing.expectEqual(2, case.stage.state().slept_count);
        try std.testing.expect(!seen.saves);
    }
}

/// A password is found, kept in the place of another one, and forgotten.
fn secrets(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    const search = "SearchItems secrets url=" ++ secret_place;
    try case.click(.find_secret);
    try case.expect_call("OpenSession secrets");
    desk.open_session();
    try case.hear();
    try case.expect_call(search);
    desk.find_items("", "7");
    try case.hear();
    try case.expect_call("Unlock secrets");
    const prompt = "/org/freedesktop/secrets/prompt/3";
    desk.unlock(prompt);
    try case.hear();
    try case.expect_call("Prompt 3");
    desk.agree();
    // Another program says that the person agreed, and then the one that asked them.
    desk.sender = ":1.666";
    desk.end_prompt(prompt, false);
    try case.hear();
    try case.expect_call("Prompt 3");
    desk.sender = Desk.portal_sender;
    desk.end_prompt(prompt, false);
    try case.hear();
    try case.expect_call("Get 7");
    desk.tell_account("ana");
    try case.hear();
    try case.expect_call("GetSecret 7");
    desk.tell_secret("a b");
    try case.hear();
    try case.expect_secret(1, .done, "ana:a b");

    // The session is open. The item of another account goes when the new one is there.
    try case.click(.keep_secret);
    try case.expect_call(search);
    // Nobody is asked now, whoever says that the last question ended.
    desk.end_prompt(prompt, true);
    try case.hear();
    try std.testing.expectEqual(1, case.stage.state().secret_count);
    desk.find_items("7", "");
    try case.hear();
    desk.unlock("");
    try case.hear();
    const created = "CreateItem default url=" ++ secret_place ++ " username=ana | ";
    try case.expect_call(created ++ "/org/freedesktop/secrets/session/1 new");
    desk.tell_kept("8");
    try case.hear();
    try case.expect_call("Delete 7");
    try std.testing.expectEqual(1, case.stage.state().secret_count);
    desk.agree_to_delete();
    try case.hear();
    try case.expect_secret(2, .done, ":");

    // Nothing to forget is as good as forgotten, and nothing to find is not.
    for ([_]Wish{ .forget_secret, .find_secret }, 3..) |wish, count| {
        try case.click(wish);
        desk.find_items("", "");
        try case.hear();
        const answer: gpuzi.SecretAnswer = if (wish == .find_secret) .nothing else .done;
        try case.expect_secret(@intCast(count), answer, ":");
    }
    try secrets_refused(&case);
}

fn secrets_refused(case: *Case) !void {
    const desk = &case.desk;
    const prompt = "/org/freedesktop/secrets/prompt/4";
    try case.click(.forget_secret);
    desk.find_items("", "8");
    try case.hear();
    desk.unlock(prompt);
    try case.hear();
    desk.agree();
    desk.end_prompt(prompt, true);
    try case.hear();
    try case.expect_secret(5, .refused, ":");
    try case.click(.find_secret);
    desk.refuse_secret();
    try case.hear();
    try case.expect_secret(6, .failed, ":");
    // It does not know the session any more, so there is another one. Then it is gone.
    try case.click(.find_secret);
    try case.expect_call("OpenSession secrets");
    desk.change_owner("org.freedesktop.secrets", "");
    try case.hear();
    try case.expect_secret(7, .failed, ":");
}

const created_secret = "CreateItem default url=" ++ secret_place ++
    " username=ana | /org/freedesktop/secrets/session/1 new";
const no_object = "org.freedesktop.Secret.Error.NoSuchObject";

/// Up to where the keyring says whether it has a place for what is new.
fn keep_first(case: *Case, is_first: bool) !void {
    const desk = &case.desk;
    try case.click(.keep_secret);
    if (is_first) {
        desk.open_session();
        try case.hear();
    }
    desk.find_items("", "");
    try case.hear();
    try case.expect_call("Unlock secrets");
}

/// A new user has no keyring until some program asks for one.
fn first_secret(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    const prompt = "/org/freedesktop/secrets/prompt/1";
    // The person chooses a password for it, and then the one of the app is kept.
    try keep_first(&case, true);
    desk.unlock("");
    try case.hear();
    try case.expect_call(created_secret);
    desk.miss_collection(no_object);
    try case.hear();
    try case.expect_call("CreateCollection secrets default");
    desk.tell_collection(prompt);
    try case.hear();
    try case.expect_call("Prompt 1");
    desk.agree();
    desk.end_prompt(prompt, false);
    try case.hear();
    try case.expect_call(created_secret);
    desk.tell_kept("8");
    try case.hear();
    try case.expect_secret(1, .done, ":");

    // They close the question.
    try keep_first(&case, false);
    desk.unlock("");
    try case.hear();
    desk.miss_collection("org.freedesktop.DBus.Error.UnknownMethod");
    try case.hear();
    try case.expect_call("CreateCollection secrets default");
    desk.tell_collection(prompt);
    try case.hear();
    desk.agree();
    desk.end_prompt(prompt, true);
    try case.hear();
    try case.expect_secret(2, .refused, ":");

    // One that says it before, asks nobody, and does not have it afterwards either.
    try keep_first(&case, false);
    desk.miss_collection(no_object);
    try case.hear();
    try case.expect_call("CreateCollection secrets default");
    desk.tell_collection("");
    try case.hear();
    try case.expect_call(created_secret);
    desk.miss_collection(no_object);
    try case.hear();
    try case.expect_secret(3, .failed, ":");
}

fn hear_system(case: *Case, system: *Desk) !void {
    system.speak();
    // One thing is told in each turn.
    for (0..3) |_| try case.stage.run(&.{});
    try system.listen();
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

/// Windows that close before the portal said how it calls their dialogs, one after another.
fn dialogs_given_up(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    const desktop = &case.stage.ui.inner.sources.desktop.?;
    // Of all the windows of an app there are no more on their way.
    var serials: [platform.windows_max]u32 = undefined;
    for (&serials, 1..) |*serial, count| {
        try case.click(.open);
        serial.* = desk.dialog_serial;
        desktop.forget(.main);
        try case.hear();
        try case.expect_files(@intCast(count), .cancelled, "");
    }
    // From a portal that never answers nobody waits for one more.
    try case.click(.open);
    try case.hear();
    try expect(desk.dialog_count == serials.len, "nothing more is asked");
    try case.expect_files(serials.len + 1, .failed, "");
    // Each one goes as soon as it has a name.
    for (serials, 0..) |serial, index| {
        var room: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&room, "/request/{d}", .{index});
        desk.dialog_serial = serial;
        desk.show_dialog(name);
        try case.hear();
        try std.testing.expectEqualStrings(name, desk.closed());
    }
    try case.click(.open);
    try expect(desk.dialog_count == serials.len + 1, "there is room again");
    // One without a name can neither answer nor be closed.
    desk.show_dialog("not a path");
    try case.hear();
    try case.expect_files(serials.len + 2, .failed, "");
    try case.click(.open);
    desktop.forget(.main);
    try case.hear();
    try case.expect_files(serials.len + 3, .cancelled, "");
    desk.show_dialog("not a path");
    try case.hear();
    try std.testing.expectEqualStrings("/request/15", desk.closed());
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

fn sounds(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    defer sound = .automatic;
    sound = .system;
    // A slow server must not hold up a notice.
    try case.click(.notice);
    const prefix = "Notify Asker 0 org.example.Asker | It is <done> | " ++
        "1 &lt; 2 &amp; more | default= 0=Again 1=Never | desktop-entry=org.example.Asker " ++
        "urgency=2";
    try std.testing.expectEqualStrings(prefix ++ " | -1", desk.asked());
    try desk.capabilities(&.{ "body", "sound", "actions" });
    try case.hear();
    try case.click(.notice);
    const with_sound = prefix ++ " sound-name=message-new-instant | -1";
    try std.testing.expectEqualStrings(with_sound, desk.asked());
    sound = .silent;
    try case.click(.notice);
    try std.testing.expectEqualStrings(prefix ++ " suppress-sound=true | -1", desk.asked());
    sound = .automatic;
    try case.click(.notice);
    try std.testing.expectEqualStrings(prefix ++ " | -1", desk.asked());
    // A new server knows nothing of the old one.
    desk.change_owner(notifier_name, "");
    desk.start_owner(notifier_name, Desk.portal_sender);
    try case.hear();
    try case.hear();
    try desk.capabilities(&.{ "sounds", "body" });
    try case.hear();
    sound = .system;
    try case.click(.notice);
    try std.testing.expectEqualStrings(prefix ++ " | -1", desk.asked());
}

/// Whether somebody shows the notices, each time that it changes.
fn notice_access(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    const expect_access = struct {
        fn expect_access(wanted: gpuzi.NoticeAccess) !void {
            try std.testing.expectEqual(wanted, seen.notices);
        }
    }.expect_access;
    try expect_access(.unknown);
    try desk.capabilities(&.{"body"});
    try case.hear();
    try expect_access(.allowed);
    // It ended, and another one takes its place, which has to say it.
    desk.change_owner(notifier_name, "");
    try case.hear();
    try expect_access(.blocked);
    desk.start_owner(notifier_name, Desk.portal_sender);
    try case.hear();
    try expect_access(.blocked);
    try desk.capabilities(&.{});
    try case.hear();
    try expect_access(.allowed);
    // Nobody has the name, and nobody can start it.
    desk.change_owner(notifier_name, "");
    desk.start_owner(notifier_name, Desk.portal_sender);
    try case.hear();
    desk.refuse_capabilities("org.freedesktop.DBus.Error.Spawn.ExecFailed");
    try case.hear();
    try expect_access(.blocked);
    // One that does not know the question shows them too.
    desk.change_owner(notifier_name, "");
    desk.start_owner(notifier_name, Desk.portal_sender);
    try case.hear();
    desk.refuse_capabilities("org.freedesktop.DBus.Error.UnknownMethod");
    try case.hear();
    try expect_access(.allowed);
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

/// The app takes away one that closed too, before it heard so. Who shows them now is another
/// program, and its notice with that number is of somebody else.
fn closes_too_late(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    const desk = &case.desk;
    try case.click(.notice);
    desk.start_owner(notifier_name, Desk.portal_sender);
    desk.show_notice(70);
    try case.hear();
    try case.click(.notice);
    desk.show_notice(71);
    try case.hear();
    tidies = true;
    defer tidies = false;
    desk.change_owner(notifier_name, ":1.3");
    try case.hear();
    try case.stage.run(&.{.pointer_left});
    try expect(case.stage.state().news_count == 2, "both close");
    try expect(desk.closed_id == 0, "and nobody is asked to close them");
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
    var secrets_asked: u32 = 0;
    for (0..steps) |_| {
        if (random.uintLessThan(u32, 100) < 45) {
            const wish = random.enumValue(Wish);
            const desktop = &case.stage.ui.inner.sources.desktop.?;
            const is_free = !desktop.is_choosing(.main);
            try case.click(wish);
            switch (wish) {
                .open, .save, .folder => dialogs_shown += @intFromBool(is_free),
                .notice => notices_shown += 1,
                // Also one that comes while another waits: it hears that it failed.
                .find_secret, .keep_secret, .forget_secret => secrets_asked += 1,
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
    try expect(state.secret_count == secrets_asked, "each question about a secret too");
    try expect_ends(state.news[0..state.news_count], notices_shown);
}

fn say_anything(desk: *Desk, random: std.Random) void {
    const handles = [_][]const u8{ "/request/1", "/request/2" };
    const handle = handles[random.uintLessThan(usize, handles.len)];
    const uris: []const []const u8 = &.{ "file:///a%20b", "file:///c", "http://no" };
    const id = random.uintLessThan(u32, 6);
    // Another program with the name of the desktop may say anything there.
    const named = if (random.uintLessThan(u32, 4) == 0) "not a path" else handle;
    switch (random.uintLessThan(u32, 19)) {
        0, 1 => desk.show_dialog(named),
        2 => desk.choose(handle, random.uintLessThan(u32, 4), uris[0..random.uintAtMost(usize, 3)]),
        3 => desk.refuse_dialog(),
        4, 5 => desk.show_notice(id),
        6 => desk.refuse_notice(),
        7 => desk.press_notice(id, if (random.boolean()) "default" else "1", "word"),
        8 => desk.close_notice(id),
        9 => desk.change_owner(portal_name, if (random.boolean()) "" else ":1.3"),
        10 => desk.change_owner(notifier_name, ""),
        11 => desk.open_session(),
        12 => desk.find_items(if (random.boolean()) "7" else "", if (random.boolean()) "8" else ""),
        13 => desk.unlock(if (random.boolean()) "" else named),
        14 => desk.end_prompt(handle, random.boolean()),
        15 => desk.tell_secret("a"),
        16 => desk.refuse_secret(),
        17 => desk.miss_collection(no_object),
        18 => desk.tell_collection(if (random.boolean()) "" else named),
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

/// The process that starts waits for the bus, so the bus is in a thread meanwhile.
const Bystander = struct {
    desk: *Desk,
    is_over: std.atomic.Value(bool) = .init(false),
    failure: ?anyerror = null,

    fn run(bystander: *Bystander) void {
        while (!bystander.is_over.load(.acquire)) {
            bystander.desk.listen() catch |failure| {
                bystander.failure = failure;
                return;
            };
            var nobody: [0]std.c.pollfd = .{};
            _ = std.c.poll(&nobody, 0, 1);
        }
    }
};

/// An app that asks for things and ends in the same moment. The desktop gets all of them, and with
/// one that never answers the app ends too.
fn last_wishes(gpa: std.mem.Allocator) !void {
    leaves = true;
    defer leaves = false;
    for ([_]bool{ true, false }) |answers| {
        var case: Case = undefined;
        try case.init(gpa);
        defer case.deinit(gpa);
        case.desk.answers_at_once = answers;
        var bystander: Bystander = .{ .desk = &case.desk };
        const thread: std.Thread = try .spawn(.{}, Bystander.run, .{&bystander});
        const result = case.stage.click(case.stage.root.view(), 1);
        bystander.is_over.store(true, .release);
        thread.join();
        try result;
        if (bystander.failure) |failure| return failure;
        try case.desk.listen();
        try expect(case.desk.opened_count == 2, "the link and the file arrived");
        try expect(case.desk.notice_serial != 0, "and the notice");
        // Only who shows it can say how it is called.
        const wanted: u32 = if (answers) Desk.notice_at_once else 0;
        try expect(case.desk.closed_id == wanted, "which was taken away");
    }
}

fn give(case: *Case, arguments: []const [:0]const u8) !bool {
    var bystander: Bystander = .{ .desk = &case.desk };
    const thread: std.Thread = try .spawn(.{}, Bystander.run, .{&bystander});
    const given = case.stage.ui.give_to_first(arguments);
    bystander.is_over.store(true, .release);
    thread.join();
    if (bystander.failure) |failure| return failure;
    return given;
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

/// An app that runs only once: the second process gives what it has to the first, and ends.
fn instances(gpa: std.mem.Allocator) !void {
    try first_instance(gpa);
    try expect(setenv("XDG_ACTIVATION_TOKEN", "word", 1) == 0, "a token");
    // Somebody has the name: with links, and only to be seen.
    inline for (.{
        .{ &[_][:0]const u8{ "notes://one", "/tmp/a b" }, "Open |notes://one|file:///tmp/a%20b|" },
        .{ &[_][:0]const u8{}, "Activate |" },
    }) |kind| {
        var case: Case = undefined;
        try case.init(gpa);
        defer case.deinit(gpa);
        case.desk.name_answer = 3;
        try expect(try give(&case, kind[0]), "the first one has them");
        try case.expect_call("org.example.Asker /org/example/Asker " ++ kind[1] ++
            " desktop-startup-id=word activation-token=word");
        try case.hear();
        try expect(case.stage.state().links_count == 0, "and this one does not hear them");
    }
    try instance_that_ends(gpa);
    // Nobody answers, the bus or the first one: the person sees a window anyway.
    for ([_]?u32{ null, 3 }) |answer| {
        var case: Case = undefined;
        try case.init(gpa);
        defer case.deinit(gpa);
        case.desk.name_answer = answer;
        case.desk.first_answers = false;
        try expect(!try give(&case, &.{"notes://one"}), "it goes on alone");
        try case.hear();
        try case.expect_links(1, "notes://one|");
        // And another one does not come to it.
        const serial = case.desk.start_again("/org/example/Asker", &.{"a:1"}, "");
        try case.hear();
        try case.hear();
        try std.testing.expectEqualStrings(unknown_method, case.desk.failure_of(serial).?);
        try case.expect_links(1, "notes://one|");
    }
}

/// The first process ends while the second one calls it, which has its name from then on.
fn instance_that_ends(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    case.desk.name_answer = 3;
    case.desk.first_ends = true;
    try expect(!try give(&case, &.{"notes://two"}), "nobody has them");
    try case.hear();
    try case.expect_links(1, "notes://two|");
    const third = case.desk.start_again("/org/example/Asker", &.{"notes://three"}, "");
    try case.hear();
    try case.hear();
    try std.testing.expectEqualStrings("", case.desk.failure_of(third).?);
    try case.expect_links(2, "notes://three|");
}

fn first_instance(gpa: std.mem.Allocator) !void {
    var case: Case = undefined;
    try case.init(gpa);
    defer case.deinit(gpa);
    try expect(!try give(&case, &.{ "notes://one", "/tmp/a b" }), "it is the first one");
    try case.expect_call("RequestName org.example.Asker");
    try case.hear();
    try case.expect_links(1, "notes://one|/tmp/a b|");
    try expect(case.stage.app.raised == null, "nobody gave a word to raise it");

    // Two others before the app hears of the first of them.
    const desk = &case.desk;
    const path = "/org/example/Asker";
    _ = desk.start_again(path, &.{ "a:1", "a:2" }, "new");
    const second = desk.start_again(path, &.{"a:3"}, "newer");
    try case.hear();
    try case.hear();
    try case.expect_links(2, "a:1|a:2|a:3|");
    try std.testing.expectEqualStrings("", desk.failure_of(second).?);
    try expect_raised(&case.stage.app, "newer");
    const seen_only = desk.start_again(path, &.{}, "");
    try case.hear();
    try case.hear();
    try case.expect_links(3, "");
    try std.testing.expectEqualStrings("", desk.failure_of(seen_only).?);
    try expect_raised(&case.stage.app, "old");
    // Whoever has no word wants to see it too.
    case.stage.app.raised = null;
    _ = desk.start_again(path, &.{}, Desk.no_word);
    try case.hear();
    try case.hear();
    try case.expect_links(4, "");
    try expect_raised(&case.stage.app, "");

    // Another object, and what does not fit, are refused, and nothing of them is heard.
    const long: [9 << 10]u8 = @splat('a');
    for ([_][]const u8{ "/org/example/Other", path }, 0..) |to, is_long| {
        const links = [_][]const u8{ "a:1", &long, &long };
        const refused = desk.start_again(to, links[0..if (is_long == 1) 3 else 1], "");
        try case.hear();
        try case.hear();
        try std.testing.expectEqualStrings(unknown_method, desk.failure_of(refused).?);
        try case.expect_links(4, "");
    }
    const last = desk.start_again(path, &.{ "a:1", "a:4" }, "");
    try case.hear();
    try case.hear();
    try std.testing.expectEqualStrings("", desk.failure_of(last).?);
    try case.expect_links(5, "a:1|a:4|");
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
    try preferences(gpa);
    try secrets(gpa);
    try first_secret(gpa);
    // On a Mac the system says it, and not a bus.
    if (@import("builtin").os.tag == .linux) try energy(gpa);
    try old_portals(gpa);
    try calls(gpa);
    try last_wishes(gpa);
    std.debug.print("portals: what an app asks for in the moment in which it ends\n", .{});
    try instances(gpa);
    std.debug.print("portals: one process of an app, which gets what the others are given\n", .{});
    try dialogs(gpa);
    try dialogs_given_up(gpa);
    std.debug.print("portals: light and dark, dialogs of files, and a link\n", .{});
    try sounds(gpa);
    try notice_access(gpa);
    try notices(gpa);
    try closes_too_late(gpa);
    std.debug.print("portals: notices are shown, pressed, taken away and closed\n", .{});
    try screens.check(gpa);
    std.debug.print("portals: a screen is chosen, seen, refused and ended\n", .{});
    for (0..seeds) |seed| anything(gpa, seed) catch |failure| {
        std.debug.print("portals: with seed {d}\n", .{seed});
        return failure;
    };
    std.debug.print("portals: {d} desktops that say anything\n", .{seeds});
    if (debug.deinit() == .leak) return error.MemoryLeaked;
    const checks = [_][]const u8{
        "portals.dialogs",
        "portals.instances",
        "portals.last_wishes",
        "portals.notifications",
        "portals.screens",
    };
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}
