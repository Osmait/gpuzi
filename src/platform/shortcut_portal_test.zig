//! The test is the portal, at the other end of the connection.

const std = @import("std");
const stdx = @import("stdx");
const Bus = @import("bus/bus.zig").Bus;
const Reader = @import("bus/reader.zig").Reader;
const ShortcutBooks = @import("global_shortcuts.zig").ShortcutBooks;
const ShortcutPortal = @import("shortcut_portal.zig").ShortcutPortal;
const TwoEnds = @import("bus/two_ends.zig").TwoEnds;
const interface = @import("shortcut_portal.zig").interface;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const request = "org.freedesktop.portal.Request";
const session = "org.freedesktop.portal.Session";
const What = stdx.GlobalShortcutNews.What;
const Global = enum { show, pause };
const both = [_]stdx.GlobalShortcut{
    .of("Show the notes", Global.show, "ctrl+alt+n"),
    .of("Pause", Global.pause, "f9"),
};

const Case = struct {
    ends: TwoEnds,
    books: ShortcutBooks,
    portal: ShortcutPortal = .{},
    serial: u32 = 0,
    question_count: u8 = 0,
    question: [16]u8 = undefined,

    fn init() !Case {
        var ends: TwoEnds = try .init();
        errdefer ends.deinit();
        return .{ .ends = ends, .books = try .init(std.testing.allocator, 2) };
    }

    fn deinit(case: *Case) void {
        case.books.deinit(std.testing.allocator);
        case.ends.deinit();
    }

    fn ask(case: *Case, asked: []const stdx.GlobalShortcut) !void {
        try case.books.fill(asked);
        case.portal.ask(&case.ends.near, &case.books);
    }

    fn expect_call(case: *Case, of: []const u8, member: []const u8) !Reader {
        const message = try case.ends.heard();
        try expect_text(member, message.head.member);
        try expect(message.is_call(of, member));
        case.serial = message.head.serial;
        return message.body;
    }

    fn expect_closed(case: *Case, of: []const u8, path: []const u8) !void {
        const message = try case.ends.heard();
        try expect(message.is_call(of, "Close"));
        try expect_text(path, message.head.path);
    }

    /// The portal takes the question, and says how it calls it.
    fn take(case: *Case) !void {
        case.question_count += 1;
        var draft = case.ends.answer(case.serial, ":1.2", "o");
        draft.values.path(case.question_path());
        _ = try draft.send();
        try case.hear_answer();
    }

    fn question_path(case: *Case) []const u8 {
        return std.fmt.bufPrint(&case.question, "/question/{d}", .{case.question_count}) catch
            unreachable;
    }

    fn hear_answer(case: *Case) !void {
        const message = try case.ends.said();
        try expect(case.portal.hear_answer(&case.ends.near, &case.books, &message));
    }

    fn signal(
        case: *Case,
        path: []const u8,
        of: []const u8,
        member: []const u8,
        signature: []const u8,
    ) Bus.Draft {
        return case.ends.start(.{
            .kind = .signal,
            .path = path,
            .interface = of,
            .member = member,
            .sender = ":1.2",
            .signature = signature,
        });
    }

    fn hear(case: *Case, draft: *Bus.Draft) !?[]const u8 {
        _ = try draft.send();
        const message = try case.ends.said();
        return case.portal.hear_signal(&case.ends.near, &case.books, &message);
    }

    fn create(case: *Case, path: []const u8) !void {
        _ = try case.expect_call(interface, "CreateSession");
        try case.take();
        var draft = case.signal(case.question_path(), request, "Response", "ua{sv}");
        draft.values.number(u32, 0);
        const results = draft.values.open_array("{sv}");
        draft.values.option("session_handle", .{ .string = path });
        draft.values.close_array(results);
        try expect_equal(null, try case.hear(&draft));
    }

    const Said = struct { name: []const u8, keys: ?[]const u8 = null };

    fn write_list(values: anytype, list: []const Said) void {
        const all = values.open_array("(sa{sv})");
        for (list) |one| {
            values.structure();
            values.string(one.name);
            const options = values.open_array("{sv}");
            values.option("description", .{ .string = "What it does" });
            if (one.keys) |keys| values.option("trigger_description", .{ .string = keys });
            values.close_array(options);
        }
        values.close_array(all);
    }

    fn agree(case: *Case, list: []const Said) !void {
        try case.take();
        var draft = case.signal(case.question_path(), request, "Response", "ua{sv}");
        draft.values.number(u32, 0);
        const results = draft.values.open_array("{sv}");
        draft.values.structure();
        draft.values.string("shortcuts");
        draft.values.variant("a(sa{sv})");
        write_list(&draft.values, list);
        draft.values.close_array(results);
        try expect_equal(null, try case.hear(&draft));
    }

    fn respond(case: *Case, code: u32) !void {
        var draft = case.signal(case.question_path(), request, "Response", "ua{sv}");
        draft.values.number(u32, code);
        draft.values.close_array(draft.values.open_array("{sv}"));
        try expect_equal(null, try case.hear(&draft));
    }

    fn press(case: *Case, path: []const u8, name: []const u8, word: ?[]const u8) !?[]const u8 {
        var draft = case.signal("/portal", interface, "Activated", "osta{sv}");
        draft.values.path(path);
        draft.values.string(name);
        draft.values.number(u64, 5);
        const options = draft.values.open_array("{sv}");
        if (word) |some| draft.values.option("activation_token", .{ .string = some });
        draft.values.close_array(options);
        return case.hear(&draft);
    }

    fn expect_news(case: *Case, what: What, which: Global, keys: []const u8) !void {
        const news = case.books.next() orelse return error.NoNews;
        try expect_equal(stdx.GlobalShortcutNews.of(what, .of(which)), news.news);
        try expect_text(keys, news.keys);
        try expect(case.books.hears(news, false));
    }

    fn expect_all(case: *Case, what: What) !void {
        try case.expect_news(what, .show, "");
        try case.expect_news(what, .pause, "");
        try expect_equal(null, case.books.next());
    }
};

test "shortcut portal: the person says which ones there are, and with which keys" {
    var case: Case = try .init();
    defer case.deinit();
    try case.ask(&both);
    try case.create("/session/1");
    var body = try case.expect_call(interface, "BindShortcuts");
    try expect_text("/session/1", try body.string());
    var all = try body.open(.array);
    for ([_][3][]const u8{
        .{ "show", "Show the notes", "CTRL+ALT+n" },
        .{ "pause", "Pause", "F9" },
    }) |wanted| {
        var one = try all.open(.structure);
        try expect_text(wanted[0], try one.string());
        var options = try one.open(.array);
        for ([_][]const u8{ "description", "preferred_trigger" }, wanted[1..]) |name, text| {
            var pair = try options.open(.entry);
            try expect_text(name, try pair.string());
            var held = try pair.open(.variant);
            try expect_text(text, try held.string());
        }
    }
    try expect(!all.has_more());
    try expect_equal(null, case.books.next());
    // The person changes one and refuses the other, and nobody knows of the third.
    try case.agree(&.{ .{ .name = "show", .keys = "Ctrl+M" }, .{ .name = "other" } });
    try case.expect_news(.ready, .show, "Ctrl+M");
    try case.expect_news(.refused, .pause, "");
    try expect_text("word-1", (try case.press("/session/1", "show", "word-1")).?);
    try case.expect_news(.pressed, .show, "");
    // One that was refused, one that is not there, and one of another session.
    try expect_equal(null, try case.press("/session/1", "pause", "word-2"));
    try expect_equal(null, try case.press("/session/1", "other", "word-2"));
    try expect_equal(null, try case.press("/session/2", "show", "word-2"));
    try expect_equal(null, case.books.next());
    // Another day they are others.
    var draft = case.signal("/portal", interface, "ShortcutsChanged", "oa(sa{sv})");
    draft.values.path("/session/1");
    Case.write_list(&draft.values, &.{.{ .name = "pause", .keys = "F8" }});
    try expect_equal(null, try case.hear(&draft));
    try case.expect_news(.refused, .show, "");
    try case.expect_news(.ready, .pause, "F8");
    try case.ends.expect_quiet();
}

test "shortcut portal: another list is another session" {
    var case: Case = try .init();
    defer case.deinit();
    try case.ask(both[0..1]);
    // It changes before the session is there, so only the last one is asked for.
    try case.ask(&both);
    try case.create("/session/1");
    var body = try case.expect_call(interface, "BindShortcuts");
    _ = try body.string();
    var all = try body.open(.array);
    _ = try all.open(.structure);
    try expect(all.has_more());
    // And while the person thinks about it.
    try case.take();
    try case.ask(both[1..]);
    try case.expect_closed(request, "/question/2");
    try case.expect_closed(session, "/session/1");
    try case.create("/session/2");
    _ = try case.expect_call(interface, "BindShortcuts");
    // With no keys that the desktop could name it is heard all the same.
    try case.agree(&.{.{ .name = "pause" }});
    try case.expect_news(.ready, .pause, "");
    // The person takes the session away.
    var draft = case.signal("/session/2", session, "Closed", "");
    try expect_equal(null, try case.hear(&draft));
    try case.expect_news(.refused, .pause, "");
    try case.ends.expect_quiet();
    // The app wants none any more, before its session is there.
    try case.ask(&both);
    try case.ask(&.{});
    try case.create("/session/3");
    try case.expect_closed(session, "/session/3");
    try case.ends.expect_quiet();
}

test "shortcut portal: a desktop that has none, and a person who says no" {
    var case: Case = try .init();
    defer case.deinit();
    try case.ask(&both);
    _ = try case.expect_call(interface, "CreateSession");
    try case.ends.refuse(case.serial);
    try case.hear_answer();
    try case.expect_all(.missing);
    try case.ask(&both);
    _ = try case.expect_call(interface, "CreateSession");
    try case.take();
    try case.respond(2);
    try case.expect_all(.missing);
    try case.ask(&both);
    try case.create("/session/1");
    _ = try case.expect_call(interface, "BindShortcuts");
    try case.take();
    try case.respond(1);
    try case.expect_all(.refused);
    try case.expect_closed(session, "/session/1");
    try case.ask(&both);
    try case.create("/session/2");
    _ = try case.expect_call(interface, "BindShortcuts");
    try case.ends.refuse(case.serial);
    try case.hear_answer();
    try case.expect_all(.refused);
    try case.expect_closed(session, "/session/2");
    try case.ends.expect_quiet();
}

test "shortcut portal: another portal takes the place of the one that ended" {
    var case: Case = try .init();
    defer case.deinit();
    try case.ask(&both);
    // It started for this question, so nothing is asked twice.
    case.portal.hear_owner(&case.ends.near, &case.books);
    try case.create("/session/1");
    _ = try case.expect_call(interface, "BindShortcuts");
    try case.agree(&.{ .{ .name = "show", .keys = "F1" }, .{ .name = "pause", .keys = "F2" } });
    try case.expect_news(.ready, .show, "F1");
    try case.expect_news(.ready, .pause, "F2");
    // Nor when it is told late that the portal is there.
    case.portal.hear_owner(&case.ends.near, &case.books);
    try case.ends.expect_quiet();
    case.portal.give_up(&case.books);
    try case.expect_all(.missing);
    case.portal.hear_owner(&case.ends.near, &case.books);
    try case.create("/session/2");
    _ = try case.expect_call(interface, "BindShortcuts");
    try case.ends.expect_quiet();
}
