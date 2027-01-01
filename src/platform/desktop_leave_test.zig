//! An app that ends, with the test at the other end of its bus, and a dialog that ends.

const std = @import("std");
const Bus = @import("bus/bus.zig").Bus;
const Desktop = @import("desktop.zig").Desktop;
const TwoEnds = @import("bus/two_ends.zig").TwoEnds;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const allocator = std.testing.allocator;

const Case = struct {
    desktop: Desktop,
    ends: TwoEnds,

    /// Its near end is the bus of the desktop from then on.
    fn init(case: *Case) !void {
        case.desktop = try .init(allocator, .{ .name = "a", .address = "" });
        errdefer case.desktop.deinit(allocator);
        case.ends = try .init();
        std.mem.swap(Bus, &case.desktop.bus, &case.ends.near);
    }

    fn deinit(case: *Case) void {
        case.desktop.deinit(allocator);
        case.ends.deinit();
    }

    /// The next call that the desktop makes, which has to be this one. Its serial.
    fn called(case: *Case, member: []const u8) !u32 {
        case.desktop.bus.flush();
        case.ends.far.receive();
        const message = case.ends.far.next() orelse return error.NothingWasSaid;
        try expect_text(member, message.head.member);
        return message.head.serial;
    }

    fn is_owed(case: *const Case) bool {
        for (case.desktop.openings) |opening| if (opening != null) return true;
        return case.desktop.bus.has_more_to_say();
    }
};

test "desktop: who ends waits until what it opened has an answer" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.desktop.open_link("", "https://example.org/a");
    const first = try case.called("OpenURI");
    case.desktop.open_link("", "https://example.org/b");
    const second = try case.called("OpenURI");
    try expect(case.is_owed());
    // Nobody can open the second one, and that is an answer too.
    var draft = case.ends.answer(first, ":1.2", "o");
    draft.values.path("/request/1");
    _ = try draft.send();
    try case.ends.refuse(second);
    case.ends.far.flush();
    case.desktop.leave();
    try expect(!case.is_owed());
}

test "desktop: who ends takes away the notice that it does not want any more" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const ticket = case.desktop.show_notice(.{ .title = "a" });
    const serial = try case.called("Notify");
    case.desktop.close_notice(ticket);
    var draft = case.ends.answer(serial, ":1.3", "u");
    draft.values.number(u32, 7);
    _ = try draft.send();
    case.ends.far.flush();
    case.desktop.leave();
    // What was said after the answer left too.
    _ = try case.called("CloseNotification");
}

test "desktop: who ends takes no links from another process, which opens them itself" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const name = "org.example.App";
    const instance = &case.desktop.instance;
    instance.state = .first;
    @memcpy(instance.name[0..name.len], name);
    instance.name_size = name.len;
    case.desktop.open_link("", "https://example.org/");
    const asked = try case.called("OpenURI");
    var call = case.ends.start(.{
        .kind = .call,
        .sender = ":1.9",
        .path = "/org/example/App",
        .interface = "org.freedesktop.Application",
        .member = "Open",
        .signature = "asa{sv}",
    });
    const links = call.values.open_array("s");
    call.values.string("https://example.org/other");
    call.values.close_array(links);
    call.values.close_array(call.values.open_array("{sv}"));
    const given = @backingInt(try call.send());
    try case.ends.refuse(asked);
    case.ends.far.flush();
    case.desktop.leave();
    case.ends.far.receive();
    const answer = case.ends.far.next() orelse return error.NothingWasSaid;
    try expect_equal(.failure, answer.head.kind);
    try expect_equal(given, answer.head.reply_to);
    try expect_equal(null, instance.news());
}

test "desktop: a dialog is heard of when it ends, whoever shows it" {
    var desktop: Desktop = try .init(allocator, .{ .name = "a", .address = "" });
    defer desktop.deinit(allocator);
    // What the person prefers comes first.
    while (desktop.next_news()) |news| try expect(desktop.hears(news));
    // As the desktop of a Mac does it, which asks no portal.
    const dialog = desktop.start_dialog(.main).?;
    try expect_equal(null, desktop.start_dialog(.main));
    try expect_equal(null, desktop.next_news());
    dialog.state = .answered;
    dialog.answer = .cancelled;
    const news = desktop.next_news().?;
    try expect_equal(.cancelled, news.files.answer);
    try expect(desktop.hears(news));
    try expect(desktop.start_dialog(.main) != null);
}

test "desktop: without a bus nobody shows notices, and only who wants to know hears it" {
    for ([_]bool{ true, false }) |hears| {
        var desktop: Desktop = try .init(allocator, .{
            .name = "a",
            .address = "",
            .hears_notice_access = hears,
        });
        defer desktop.deinit(allocator);
        var heard: u32 = 0;
        while (desktop.next_news()) |news| {
            if (news == .notice_access) {
                try expect_equal(.blocked, news.notice_access);
                heard += 1;
            }
            try expect(desktop.hears(news));
        }
        try expect_equal(@intFromBool(hears), heard);
    }
}

test "desktop: the badge gives the dock each change once, even the largest count and zero" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const desktop = &case.desktop;
    // Without a desktop file there is no icon to change.
    desktop.set_badge(1);
    desktop.id = "org.example.Chat";
    desktop.set_badge(0);
    try expect(!desktop.bus.has_more_to_say());
    for ([_]u32{ 1, std.math.maxInt(u32), 0 }) |count| {
        desktop.set_badge(count);
        desktop.set_badge(count);
        desktop.bus.flush();
        case.ends.far.receive();
        var message = case.ends.far.next() orelse return error.NoBadge;
        try expect(message.is_signal("com.canonical.Unity.LauncherEntry", "Update"));
        try expect_text("", message.head.destination);
        try expect_text("/com/canonical/Unity/LauncherEntry", message.head.path);
        try expect_text("sa{sv}", message.head.signature);
        try expect_text("application://org.example.Chat.desktop", try message.body.string());
        var properties = try message.body.open(.array);
        var number = try properties.open(.entry);
        try expect_text("count", try number.string());
        var held = try number.open(.variant);
        try expect_equal(@as(i64, count), try held.number(i64));
        var visible = try properties.open(.entry);
        try expect_text("count-visible", try visible.string());
        var flag = try visible.open(.variant);
        try expect_equal(count != 0, try flag.boolean());
        try expect(!properties.has_more());
        try expect(!message.body.has_more());
        try expect_equal(null, case.ends.far.next());
    }
    // There is no reply to wait for.
    try expect(!case.is_owed());
}
