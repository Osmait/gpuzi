//! Asks for dialogs, links and colors, and looks at what the system would be asked. Nothing is ever
//! opened, and the answers are given here, as the panel would give them.

const std = @import("std");
const stdx = @import("stdx");
const Calls = @import("desktop.zig").Calls;
const DesktopNews = @import("../desktop.zig").DesktopNews;
const EventQueue = @import("../event.zig").EventQueue;
const Handler = @import("desktop.zig").Handler;
const Id = objc.Id;
const MacDesktop = @import("desktop.zig").MacDesktop;
const Room = @import("../secrets.zig").Room;
const SecretJob = @import("secrets.zig").Job;
const objc = stdx.objc;
const read_paths = @import("desktop.zig").read_paths;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

/// What the system was asked for. One test runs at a time.
const Asked = struct {
    var link: [256]u8 = undefined;
    var link_size: ?usize = null;
    var link_count: u32 = 0;
    var panel: Id = null;
    var window: Id = null;
    var handler: ?Handler = null;

    const calls: Calls = .{
        .open_link = &note_link,
        .show_in_folder = &note_folder,
        .show_panel = &note_panel,
    };
    /// What is asked for is to be shown in its folder.
    var is_folder = false;

    fn note_folder(url: Id) void {
        note_link(url);
        is_folder = true;
    }

    fn note_link(url: Id) void {
        const said = objc.bytes_of(send(Id, url, "absoluteString", .{}));
        @memcpy(link[0..said.len], said);
        link_size = said.len;
        link_count += 1;
    }

    fn note_panel(shown: Id, over: Id, asks: *const Handler) void {
        panel = shown;
        window = over;
        handler = asks.*;
    }

    fn answer(response: isize) void {
        const asks = handler.?;
        handler = null;
        asks.invoke(&asks, response);
    }
};

const Case = struct {
    pool: objc.Pool,
    queue: EventQueue,
    desktop: MacDesktop,

    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.pool = .start();
        errdefer case.pool.end();
        case.queue = try .init(allocator, EventQueue.events_min + 1);
        errdefer case.queue.deinit(allocator);
        case.queue.want(.{ .desktop = true });
        case.desktop = try .init(allocator, .{ .name = "test" });
        case.desktop.calls = Asked.calls;
        // All that the person prefers comes first, and most of the tests are not about it.
        while (case.news() != null) {}
    }

    fn deinit(case: *Case) void {
        case.desktop.deinit(std.testing.allocator);
        case.queue.deinit(std.testing.allocator);
        case.pool.end();
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
        send(void, application, "setAppearance:", .{@as(Id, null)});
    }

    /// What the app hears in one turn.
    fn news(case: *Case) ?DesktopNews {
        case.desktop.pump(0, &case.queue);
        const entry = case.queue.pop() orelse return null;
        expect(case.desktop.hears(entry.event.desktop)) catch return null;
        return entry.event.desktop;
    }

    fn property(_: *Case, comptime name: [:0]const u8) bool {
        return objc.is_yes(send(objc.Bool, Asked.panel, name, .{}));
    }

    fn enables(_: *Case, path: []const u8) bool {
        const url = send(Id, objc.class("NSURL"), "fileURLWithPath:", .{objc.text_of(path)});
        const delegate = send(Id, Asked.panel, "delegate", .{});
        return objc.is_yes(send(objc.Bool, delegate, "panel:shouldEnableURL:", .{
            Asked.panel, url,
        }));
    }
};

test "mac desktop: the dialog is asked as the app wants, and its end is told once" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const desktop = &case.desktop;
    try expect(desktop.choose_files(.main, "", .{
        .kind = .open_many,
        .title = "Which \xff ones",
        .folder = "/",
        .filters = &.{
            .{ .name = "Images", .patterns = &.{ "*.png", "*.svg" } },
            .{ .name = "Notes", .patterns = &.{"note-?.txt"} },
        },
    }));
    try expect(case.property("allowsMultipleSelection") and case.property("canChooseFiles"));
    try expect(!case.property("canChooseDirectories"));
    try expect_text("Which \u{FFFD} ones", objc.bytes_of(send(Id, Asked.panel, "message", .{})));
    // Any of the filters, and the folders to go into them.
    try expect(case.enables("/nowhere/a.png") and case.enables("/nowhere/A.PNG"));
    try expect(case.enables("/nowhere/note-1.txt") and case.enables("/usr"));
    try expect(!case.enables("/nowhere/note-12.txt") and !case.enables("/nowhere/png"));
    // One at a time.
    try expect(!desktop.choose_files(.main, "", .{ .title = "Another" }));
    try expect_equal(null, case.news());
    Asked.answer(0);
    try expect(desktop.is_choosing(.main));
    try expect_equal(stdx.FilesAnswer.cancelled, case.news().?.files.answer);
    try expect(!desktop.is_choosing(.main));
    try expect_equal(null, case.news());
}

test "mac desktop: the dialog of a window that is gone closes, and a late answer is of nobody" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const desktop = &case.desktop;
    desktop.forget(.main);
    try expect_equal(null, case.news());
    try expect(desktop.choose_files(.main, "", .{ .title = "Which" }));
    desktop.forget(.main);
    try expect_equal(stdx.FilesAnswer.cancelled, case.news().?.files.answer);
    Asked.answer(1);
    try expect_equal(null, case.news());
    // And the next window with its number may ask.
    try expect(desktop.choose_files(.main, "", .{ .title = "Another" }));
    Asked.answer(0);
    try expect_equal(stdx.FilesAnswer.cancelled, case.news().?.files.answer);
}

test "mac desktop: a folder, and a name to save with" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try expect(case.desktop.choose_files(.main, "", .{ .kind = .folder, .title = "Where" }));
    try expect(case.property("canChooseDirectories") and !case.property("canChooseFiles"));
    Asked.answer(0);
    _ = case.news();
    try expect(case.desktop.choose_files(.main, "", .{
        .kind = .save,
        .title = "Save",
        .name = "año.txt",
        .filters = &.{.{ .name = "Images", .patterns = &.{"*.png"} }},
    }));
    const name = send(Id, Asked.panel, "nameFieldStringValue", .{});
    try expect_text("año.txt", objc.bytes_of(name));
    try expect(!case.property("isExtensionHidden"));
    // It goes away with the app, and what the system says later is for nobody.
    case.desktop.deinit(std.testing.allocator);
    Asked.answer(1);
    case.desktop = try .init(std.testing.allocator, .{ .name = "test" });
}

test "mac desktop: the dialog is over the window that asked" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const frame: objc.Rect = .{
        .origin = .{ .x = 0, .y = 0 },
        .size = .{ .width = 50, .height = 50 },
    };
    // Never on the screen.
    const made = send(Id, objc.class("NSWindow"), "alloc", .{});
    const window = send(Id, made, "initWithContentRect:styleMask:backing:defer:", .{
        frame, @as(usize, 0), @as(usize, 2), objc.bool_of(false),
    });
    defer objc.release(window);
    var room: [20]u8 = undefined;
    const number = send(isize, window, "windowNumber", .{});
    const name = try std.fmt.bufPrint(&room, "{d}", .{number});
    try expect(case.desktop.choose_files(.main, name, .{ .title = "Which" }));
    try expect_equal(window, Asked.window);
    Asked.answer(0);
}

fn urls_of(paths: []const [:0]const u8) Id {
    const list = send(Id, objc.class("NSMutableArray"), "array", .{});
    for (paths) |path| {
        const url = if (path[0] == '/')
            send(Id, objc.class("NSURL"), "fileURLWithPath:", .{objc.text_of(path)})
        else
            send(Id, objc.class("NSURL"), "URLWithString:", .{objc.text_of(path)});
        send(void, list, "addObject:", .{url});
    }
    return list;
}

test "mac desktop: the paths that were chosen, whole or none" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var room: [16]u8 = undefined;
    var size: u32 = 0;
    // A path with spaces and signs, up to the last byte.
    const both = urls_of(&.{ "/no/a b#%", "/no/c" });
    try expect_equal(.chosen, read_paths(both, &room, &size));
    try expect_text("/no/a b#%\x00/no/c\x00", room[0..size]);
    try expect_equal(.failed, read_paths(both, room[0..15], &size));
    try expect_equal(.failed, read_paths(urls_of(&.{}), &room, &size));
    try expect_equal(.failed, read_paths(urls_of(&.{"https://a/b"}), &room, &size));
    var many: [257][:0]const u8 = @splat("/a");
    var large: [1_024]u8 = undefined;
    try expect_equal(.failed, read_paths(urls_of(&many), &large, &size));
    try expect_equal(.chosen, read_paths(urls_of(many[0..256]), &large, &size));
}

test "mac desktop: the links that Linux opens, and no other" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    for ([_][2][]const u8{
        .{ "https://example.org/?a=1&b=2", "https://example.org/?a=1&b=2" },
        .{ "https://example.org/ñ", "https://example.org/%C3%B1" },
        .{ "mailto:someone@example.org", "mailto:someone@example.org" },
        .{ "file:///Applications", "" },
        .{ "FILE:///Applications", "" },
        .{ "/Applications", "" },
        .{ "example.org", "" },
        .{ "1a:b", "" },
        .{ ":", "" },
        .{ "", "" },
        .{ "https://a\x00b", "" },
        .{ "https://\xff", "" },
    }) |pair| {
        Asked.link_size = null;
        case.desktop.open_link("", pair[0]);
        try expect_equal(pair[1].len == 0, Asked.link_size == null);
        if (Asked.link_size) |size| try expect_text(pair[1], Asked.link[0..size]);
    }
}

test "mac desktop: a file is opened or shown where it is, and one that is not there is not" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    for ([_]struct { []const u8, bool }{
        .{ "/etc/hosts", true },
        .{ "/etc/no such file", false },
        .{ "", false },
        .{ "/etc/ho\x00sts", false },
        .{ "/etc/\xff", false },
    }) |each| {
        for ([_]bool{ false, true }) |in_folder| {
            Asked.link_size = null;
            Asked.is_folder = false;
            const desktop = &case.desktop;
            if (in_folder) desktop.show_in_folder("", each[0]) else desktop.open_file("", each[0]);
            try expect_equal(each[1], Asked.link_size != null);
            if (!each[1]) continue;
            try expect_equal(in_folder, Asked.is_folder);
            try expect(std.mem.endsWith(u8, Asked.link[0..Asked.link_size.?], "/etc/hosts"));
        }
    }
}

test "mac desktop: light or dark at the start, and each time that it changes" {
    const allocator = std.testing.allocator;
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    // Only of this program. What the person has for all of the Mac is left as it is.
    for ([_]struct { [:0]const u8, stdx.ColorScheme }{
        .{ "NSAppearanceNameDarkAqua", .dark },
        .{ "NSAppearanceNameAqua", .light },
        .{ "NSAppearanceNameDarkAqua", .dark },
    }, 0..) |step, index| {
        const appearance = send(Id, objc.class("NSAppearance"), "appearanceNamed:", .{
            objc.text_of(step[0]),
        });
        send(void, application, "setAppearance:", .{appearance});
        const news = case.news();
        // The first one may be what the person already has.
        if (index > 0) try expect_equal(step[1], news.?.color_scheme);
    }
    // Another app starts, and hears it without a change.
    var other: MacDesktop = try .init(allocator, .{ .name = "other" });
    defer other.deinit(allocator);
    other.pump(0, &case.queue);
    try expect_equal(stdx.ColorScheme.dark, case.queue.pop().?.event.desktop.color_scheme);
}

test "mac desktop: there are no notices, and the app is told so" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const ticket = case.desktop.show_notice(.{ .title = "Done" });
    const news = case.news().?.notice;
    try expect_equal(ticket, news.ticket);
    try expect_equal(.closed, news.what);
}

test "mac desktop: with a script nothing of the system is touched" {
    const allocator = std.testing.allocator;
    var desktop: MacDesktop = try .init(allocator, .{ .name = "test", .is_scripted = true });
    defer desktop.deinit(allocator);
    desktop.calls = Asked.calls;
    const before = Asked.link_count;
    Asked.panel = null;
    try expect(desktop.choose_files(.main, "", .{ .title = "Which" }));
    desktop.open_link("", "https://example.org/");
    desktop.open_file("", "/etc/hosts");
    desktop.show_in_folder("", "/etc/hosts");
    try expect_equal(null, Asked.panel);
    try expect_equal(before, Asked.link_count);
    try expect_equal(null, desktop.listener);
}

/// A keychain with one password, which the person may refuse.
const Kept = struct {
    var room: Room = .{};
    var has_one = false;

    fn ask(job: *SecretJob) void {
        const is_refused = std.mem.eql(u8, job.place[0..job.place_size], "refused");
        if (is_refused) {
            job.answer = .refused;
            return;
        }
        job.answer = .done;
        switch (job.kind) {
            .keep => {
                room = job.room;
                has_one = true;
            },
            .find => if (has_one) {
                job.room = room;
            } else {
                job.answer = .nothing;
            },
            .forget => has_one = false,
        }
    }
};

/// The keychain answers in another thread, so it takes some turns of the app.
fn wait_for_secret(case: *Case) !stdx.SecretAnswer {
    for (0..2000) |_| {
        const news = case.news() orelse {
            const pause: std.c.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };
            _ = std.c.nanosleep(&pause, null);
            continue;
        };
        // What the person prefers may still come.
        if (news != .secret) continue;
        const told = stdx.Secret.parse(news.secret.told);
        if (news.secret.answer == .done and case.desktop.books.secrets.kind == .find) {
            try expect_text("ana", told.account);
            try expect_text("a\x00b", told.secret);
        } else try expect_equal(0, news.secret.told.len);
        case.desktop.close_secret();
        return news.secret.answer;
    }
    return error.NobodyAnswered;
}

test "mac desktop: a password is kept, found and forgotten, one question at a time" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.desktop.calls.ask_secret = &Kept.ask;
    const place = "https://example.org";
    const steps = [_]struct { stdx.SecretAsked, stdx.SecretAnswer }{
        .{ .{ .kind = .find, .place = place }, .nothing },
        .{ .{ .kind = .keep, .place = place, .account = "ana", .secret = "a\x00b" }, .done },
        .{ .{ .kind = .find, .place = place }, .done },
        .{ .{ .kind = .find, .place = "refused" }, .refused },
        .{ .{ .kind = .find, .place = "" }, .failed },
        .{ .{ .kind = .forget, .place = place }, .done },
        .{ .{ .kind = .find, .place = place }, .nothing },
    };
    for (steps) |step| {
        try expect(case.desktop.ask_secret(step[0]));
        try expect(!case.desktop.ask_secret(step[0]));
        try expect_equal(step[1], try wait_for_secret(&case));
    }
    // It closes with a question on its way.
    try expect(case.desktop.ask_secret(steps[0][0]));
}

test "mac desktop: the Dock gets a decimal badge, and no label for zero" {
    const Dock = struct {
        var label: Id = null;
        var calls: u32 = 0;

        fn set_label(value: Id) void {
            objc.release(label);
            label = objc.retain(value);
            calls += 1;
        }
    };
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.desktop.calls.set_badge = &Dock.set_label;
    case.desktop.set_badge(std.math.maxInt(u32));
    case.desktop.set_badge(std.math.maxInt(u32));
    try expect_text("4294967295", objc.bytes_of(Dock.label));
    case.desktop.set_badge(0);
    try expect_equal(null, Dock.label);
    try expect_equal(2, Dock.calls);
}
