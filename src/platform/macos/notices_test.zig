//! Is the center of the notices: it notes what it is asked for and answers as the person would. The
//! one of the system is never asked, so nobody is asked for a permission and nothing is shown.

const std = @import("std");
const stdx = @import("stdx");
const DesktopNews = @import("../desktop.zig").DesktopNews;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacDesktop = @import("desktop.zig").MacDesktop;
const notices_max = @import("../desktop.zig").notices_max;
const objc = stdx.objc;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

extern const UNNotificationDefaultActionIdentifier: Id;
extern const UNNotificationDismissActionIdentifier: Id;
extern fn _Block_copy(*const anyopaque) callconv(.c) *const anyopaque;
extern fn _Block_release(*const anyopaque) callconv(.c) void;

const Permission = extern struct {
    head: [2]usize,
    invoke: *const fn (*const anyopaque, objc.Bool, Id) callconv(.c) void,
};
const Settings = extern struct {
    head: [2]usize,
    invoke: *const fn (*const anyopaque, Id) callconv(.c) void,
};
const Added = extern struct {
    head: [2]usize,
    invoke: *const fn (*const anyopaque, Id) callconv(.c) void,
};

/// What the center was asked for. One test runs at a time.
const Center = struct {
    var object: Id = null;
    var delegate: Id = null;
    var options: usize = 0;
    var asked_count: u32 = 0;
    var permission: ?*const anyopaque = null;
    /// What the system says when it is asked, and how many times it was.
    var status: isize = 0;
    var status_count: u32 = 0;
    var requests: Id = null;
    var added: ?*const anyopaque = null;
    var categories: Id = null;
    var removed: [64]u8 = undefined;
    var removed_size: usize = 0;

    fn find() Id {
        return object;
    }

    fn class() objc.Class {
        const on_two = "v@:@@?";
        return objc.define("GpuziTestCenter", "NSObject", &.{
            .{ .name = "setDelegate:", .types = "v@:@", .function = @ptrCast(&set_delegate) },
            .{
                .name = "requestAuthorizationWithOptions:completionHandler:",
                .types = "v@:Q@?",
                .function = @ptrCast(&ask),
            },
            .{
                .name = "addNotificationRequest:withCompletionHandler:",
                .types = on_two,
                .function = @ptrCast(&add),
            },
            .{ .name = "authorizationStatus", .types = "q@:", .function = @ptrCast(&status_of) },
            .{
                .name = "getNotificationSettingsWithCompletionHandler:",
                .types = "v@:@?",
                .function = @ptrCast(&say_status),
            },
            .{
                .name = "setNotificationCategories:",
                .types = "v@:@",
                .function = @ptrCast(&set_categories),
            },
            .{
                .name = "removePendingNotificationRequestsWithIdentifiers:",
                .types = "v@:@",
                .function = @ptrCast(&ignore),
            },
            .{
                .name = "removeDeliveredNotificationsWithIdentifiers:",
                .types = "v@:@",
                .function = @ptrCast(&remove),
            },
        });
    }

    fn set_delegate(_: Id, _: objc.Selector, who: Id) callconv(.c) void {
        delegate = who;
    }

    fn ask(_: Id, _: objc.Selector, wanted: usize, handler: *const anyopaque) callconv(.c) void {
        options = wanted;
        asked_count += 1;
        permission = _Block_copy(handler);
    }

    fn add(_: Id, _: objc.Selector, new: Id, handler: *const anyopaque) callconv(.c) void {
        send(void, requests, "addObject:", .{new});
        if (added) |last| _Block_release(last);
        added = _Block_copy(handler);
    }

    /// The center is its own settings.
    fn say_status(itself: Id, _: objc.Selector, block: *const Settings) callconv(.c) void {
        status_count += 1;
        block.invoke(block, itself);
    }

    fn status_of(_: Id, _: objc.Selector) callconv(.c) isize {
        return status;
    }

    fn set_categories(_: Id, _: objc.Selector, all: Id) callconv(.c) void {
        objc.release(categories);
        categories = objc.retain(all);
    }

    fn remove(_: Id, _: objc.Selector, names: Id) callconv(.c) void {
        const name = objc.bytes_of(send(Id, names, "firstObject", .{}));
        @memcpy(removed[0..name.len], name);
        removed_size = name.len;
    }

    fn ignore(_: Id, _: objc.Selector, _: Id) callconv(.c) void {}

    fn start() void {
        object = send(Id, send(Id, class(), "alloc", .{}), "init", .{});
        requests = send(Id, send(Id, objc.class("NSMutableArray"), "alloc", .{}), "init", .{});
        asked_count = 0;
        status = 0;
        status_count = 0;
        removed_size = 0;
    }

    fn end() void {
        for ([_]?*const anyopaque{ permission, added }) |block| if (block) |some| {
            _Block_release(some);
        };
        permission = null;
        added = null;
        for ([_]Id{ object, requests, categories }) |each| objc.release(each);
        object = null;
        categories = null;
    }

    /// From another thread, as the system does.
    fn answer(is_given: bool) !void {
        const block: *const Permission = @ptrCast(@alignCast(permission.?));
        const yes = objc.bool_of(is_given);
        const thread = try std.Thread.spawn(.{}, struct {
            fn run(some: *const Permission, said: objc.Bool) void {
                some.invoke(some, said, null);
            }
        }.run, .{ block, yes });
        thread.join();
        _Block_release(block);
        permission = null;
    }

    fn fail_last() void {
        const block: *const Added = @ptrCast(@alignCast(added.?));
        const why = send(Id, objc.class("NSError"), "errorWithDomain:code:userInfo:", .{
            objc.string("test"), @as(isize, 1), @as(Id, null),
        });
        block.invoke(block, why);
    }

    fn count() usize {
        return send(usize, requests, "count", .{});
    }

    fn request(index: usize) Id {
        return send(Id, requests, "objectAtIndex:", .{index});
    }

    /// The buttons of a notice, which are in the category that it names.
    fn buttons_of(index: usize) Id {
        const content = send(Id, request(index), "content", .{});
        const wanted = send(Id, content, "categoryIdentifier", .{});
        const all = send(Id, categories, "allObjects", .{});
        for (0..send(usize, all, "count", .{})) |at| {
            const each = send(Id, all, "objectAtIndex:", .{at});
            const name = send(Id, each, "identifier", .{});
            if (objc.is_yes(send(objc.Bool, name, "isEqual:", .{wanted}))) {
                return send(Id, each, "actions", .{});
            }
        }
        return null;
    }
};

/// An `UNNotificationResponse`, which only the system can make. It is its own notification too.
const Response = struct {
    request: Id,
    what: Id,
    var done_count: u32 = 0;
    var options: usize = 0;

    const Block = extern struct {
        isa: ?*const anyopaque = null,
        flags: c_int = 0,
        reserved: c_int = 0,
        invoke: *const anyopaque,
    };

    fn class() objc.Class {
        return objc.define("GpuziTestResponse", "NSObject", &.{
            .{ .name = "notification", .types = "@@:", .function = @ptrCast(&itself) },
            .{ .name = "request", .types = "@@:", .function = @ptrCast(&request_of) },
            .{ .name = "actionIdentifier", .types = "@@:", .function = @ptrCast(&what_of) },
        });
    }

    fn itself(object: Id, _: objc.Selector) callconv(.c) Id {
        return object;
    }

    fn request_of(object: Id, _: objc.Selector) callconv(.c) Id {
        return objc.owner_of(Response, object).?.request;
    }

    fn what_of(object: Id, _: objc.Selector) callconv(.c) Id {
        return objc.owner_of(Response, object).?.what;
    }

    fn done(_: *const anyopaque) callconv(.c) void {
        done_count += 1;
    }

    fn present(_: *const anyopaque, wanted: usize) callconv(.c) void {
        options = wanted;
    }

    fn give(request: Id, what: Id) void {
        var response: Response = .{ .request = request, .what = what };
        const object = send(Id, send(Id, class(), "alloc", .{}), "init", .{});
        defer objc.release(object);
        objc.set_owner(object, &response);
        const block: Block = .{ .invoke = @ptrCast(&done) };
        const name = "userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:";
        send(void, Center.delegate, name, .{ Center.object, object, &block });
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
        Center.start();
        case.desktop.notices.find_center = &Center.find;
        // All that the person prefers comes first, and it is of another test.
        while (case.news() != null) {}
    }

    fn deinit(case: *Case) void {
        case.desktop.deinit(std.testing.allocator);
        expect_equal(null, Center.delegate) catch unreachable;
        Center.end();
        case.queue.deinit(std.testing.allocator);
        case.pool.end();
    }

    /// What the app hears in one turn.
    fn news(case: *Case) ?DesktopNews {
        run_waiting();
        case.desktop.pump(0, &case.queue);
        const entry = case.queue.pop() orelse return null;
        expect(case.desktop.hears(entry.event.desktop)) catch return null;
        return entry.event.desktop;
    }

    /// The person says yes to the first one.
    fn show(case: *Case, notice: stdx.Notice) !u32 {
        const ticket = case.desktop.show_notice(notice);
        try Center.answer(true);
        try expect_equal(null, case.news());
        return ticket;
    }
};

/// What other threads left for this one.
fn run_waiting() void {
    const loop = send(Id, objc.class("NSRunLoop"), "currentRunLoop", .{});
    const past = send(Id, objc.class("NSDate"), "distantPast", .{});
    for (0..4) |_| _ = send(objc.Bool, loop, "runMode:beforeDate:", .{
        objc.string("kCFRunLoopDefaultMode"), past,
    });
}

fn text(object: Id, comptime name: [:0]const u8) []const u8 {
    return objc.bytes_of(send(Id, object, name, .{}));
}

test "mac notices: the person is asked with the first one, and it is shown as it was written" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const desktop = &case.desktop;
    // Nobody is asked before.
    try expect_equal(0, Center.asked_count);
    const buttons = [_][]const u8{ "Open <it>", "Later\xff" };
    _ = desktop.show_notice(.{ .title = "Done & 漢", .body = "<b>1</b>", .buttons = &buttons });
    _ = desktop.show_notice(.{ .title = "Quiet", .urgency = .low });
    // Once for both, and nothing is shown before the answer.
    try expect_equal(1, Center.asked_count);
    try expect_equal(4 | 2, Center.options);
    try expect_equal(null, case.news());
    try expect_equal(0, Center.count());
    try Center.answer(true);
    try expect_equal(null, case.news());
    try expect_equal(2, Center.count());
    const content = send(Id, Center.request(0), "content", .{});
    try expect_text("Done & 漢", text(content, "title"));
    try expect_text("<b>1</b>", text(content, "body"));
    try expect_equal(1, send(usize, content, "interruptionLevel", .{}));
    const quiet = send(Id, Center.request(1), "content", .{});
    try expect_equal(0, send(usize, quiet, "interruptionLevel", .{}));
    const actions = Center.buttons_of(0);
    try expect_equal(2, send(usize, actions, "count", .{}));
    for ([_][]const u8{ "Open <it>", "Later\u{fffd}" }, 0..) |wanted, index| {
        try expect_text(wanted, text(send(Id, actions, "objectAtIndex:", .{index}), "title"));
    }
    try expect_equal(0, send(usize, Center.buttons_of(1), "count", .{}));
    // Also while the app is the one in use.
    const block: Response.Block = .{ .invoke = @ptrCast(&Response.present) };
    const name = "userNotificationCenter:willPresentNotification:withCompletionHandler:";
    send(void, Center.delegate, name, .{ Center.object, @as(Id, null), &block });
    try expect_equal(8 | 16, Response.options);
}

test "mac notices: an app that wants to know hears whether they are shown, and nobody is asked" {
    const allocator = std.testing.allocator;
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    // Who does not want to know asks the system for nothing.
    try expect_equal(0, Center.status_count);
    case.desktop.deinit(allocator);
    case.desktop = try .init(allocator, .{ .name = "test", .hears_notice_access = true });
    case.desktop.notices.find_center = &Center.find;
    while (case.news()) |news| try expect(news != .notice_access);
    try expect_equal(1, Center.status_count);
    const others = send(Id, objc.class("NSNotificationCenter"), "defaultCenter", .{});
    const came_back = objc.string("NSApplicationDidBecomeActiveNotification");
    for ([_]isize{ 1, 2, 1, 3, 1, 4 }) |status| {
        Center.status = status;
        send(void, others, "postNotificationName:object:", .{ came_back, @as(Id, null) });
        const wanted: stdx.NoticeAccess = if (status == 1) .blocked else .allowed;
        try expect_equal(wanted, case.news().?.notice_access);
        try expect_equal(null, case.news());
    }
    try expect_equal(0, Center.asked_count);
    // What the person answers to the first notice says it too.
    const ticket = case.desktop.show_notice(.{ .title = "News" });
    try Center.answer(false);
    try expect_equal(.blocked, case.news().?.notice_access);
    try expect_equal(ticket, case.news().?.notice.ticket);
    // Without a center nobody shows them.
    case.desktop.deinit(allocator);
    case.desktop = try .init(allocator, .{ .name = "test", .hears_notice_access = true });
    const access = while (case.news()) |news| {
        if (news == .notice_access) break news.notice_access;
    } else return error.NothingWasSaid;
    try expect_equal(.blocked, access);
}

test "mac notices: only the one that asks for a sound gets it, also in front" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const sounds = [_]stdx.Notice.Sound{ .automatic, .system, .silent };
    for (sounds) |sound| _ = case.desktop.show_notice(.{ .title = "News", .sound = sound });
    try expect_equal(4 | 2, Center.options);
    try Center.answer(true);
    try expect_equal(null, case.news());
    try expect_equal(sounds.len, Center.count());
    for (sounds, 0..) |sound, index| {
        const request = Center.request(index);
        const content = send(Id, request, "content", .{});
        try expect_equal(sound == .system, send(Id, content, "sound", .{}) != null);
        var response: Response = .{ .request = request, .what = null };
        const object = send(Id, send(Id, Response.class(), "alloc", .{}), "init", .{});
        defer objc.release(object);
        objc.set_owner(object, &response);
        const block: Response.Block = .{ .invoke = @ptrCast(&Response.present) };
        const name = "userNotificationCenter:willPresentNotification:withCompletionHandler:";
        send(void, Center.delegate, name, .{ Center.object, object, &block });
        const wanted: usize = if (sound == .system) 2 else 0;
        try expect_equal(8 | 16 | wanted, Response.options);
    }
}

test "mac notices: the person says no, the app hears it and goes on" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const tickets = [_]u32{
        case.desktop.show_notice(.{ .title = "One" }),
        case.desktop.show_notice(.{ .title = "Two" }),
    };
    try Center.answer(false);
    for (tickets) |ticket| {
        const news = case.news().?.notice;
        try expect_equal(ticket, news.ticket);
        try expect_equal(.closed, news.what);
    }
    try expect_equal(null, case.news());
    try expect_equal(0, Center.count());
    // They may change their mind in the settings, so the next one asks the system again.
    _ = try case.show(.{ .title = "Three" });
    try expect_equal(1, Center.count());
    // The buttons of the first ones are not kept for ever.
    try expect_equal(1, send(usize, Center.categories, "count", .{}));
}

test "mac notices: what the person presses is told once, and then that it closed" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const Pressed = struct { what: Id, news: ?stdx.NoticeNews };
    for ([_]Pressed{
        .{
            .what = UNNotificationDefaultActionIdentifier,
            .news = .{ .ticket = 0, .what = .opened },
        },
        .{ .what = objc.string("1"), .news = .{ .ticket = 0, .what = .pressed, .button = 1 } },
        .{ .what = UNNotificationDismissActionIdentifier, .news = null },
    }, 0..) |pressed, index| {
        const ticket = try case.show(.{ .title = "Done", .buttons = &.{ "Yes", "No" } });
        Response.done_count = 0;
        Response.give(Center.request(index), pressed.what);
        try expect_equal(1, Response.done_count);
        if (pressed.news) |wanted| {
            var news = case.news().?.notice;
            try expect_equal(ticket, news.ticket);
            news.ticket = 0;
            try expect_equal(wanted, news);
            // Only the notice itself raises its window, once.
            const word = case.desktop.take_token();
            try expect_equal(wanted.what == .opened, word != null);
            try expect_equal(null, case.desktop.take_token());
        }
        try expect_equal(.closed, case.news().?.notice.what);
        // A second answer is of nobody.
        Response.give(Center.request(index), pressed.what);
        try expect_equal(null, case.news());
    }
}

test "mac notices: the app takes one away, before the answer and after it" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const early = [_]u32{
        case.desktop.show_notice(.{ .title = "Early" }),
        case.desktop.show_notice(.{ .title = "Early too" }),
    };
    for (early) |ticket| case.desktop.close_notice(ticket);
    try Center.answer(true);
    for (early) |ticket| try expect_equal(ticket, case.news().?.notice.ticket);
    try expect_equal(null, case.news());
    try expect_equal(0, Center.count());
    const late = try case.show(.{ .title = "Late" });
    case.desktop.close_notice(late);
    const name = text(Center.request(0), "identifier");
    try expect_text(name, Center.removed[0..Center.removed_size]);
    try expect_equal(late, case.news().?.notice.ticket);
    // Closing it again asks for nothing.
    case.desktop.close_notice(late);
    try expect_equal(null, case.news());
}

test "mac notices: one that the system could not show closes, and those of before are not ours" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const ticket = try case.show(.{ .title = "Done" });
    Center.fail_last();
    const news = case.news().?.notice;
    try expect_equal(ticket, news.ticket);
    try expect_equal(.closed, news.what);
    _ = try case.show(.{ .title = "Another" });
    const content = objc.new("UNMutableNotificationContent");
    defer objc.release(content);
    const kind = objc.class("UNNotificationRequest");
    for ([_][]const u8{ "gpuzi.0.2", "gpuzi.2", "", "gpuzi.x", "other.2" }) |name| {
        const old = send(Id, kind, "requestWithIdentifier:content:trigger:", .{
            objc.text_of(name), content, @as(Id, null),
        });
        Response.give(old, UNNotificationDefaultActionIdentifier);
        try expect_equal(null, case.news());
    }
}

test "mac notices: with too many the oldest one is not heard any more" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    for (0..notices_max + 1) |_| _ = case.desktop.show_notice(.{ .title = "Done" });
    try Center.answer(true);
    try expect_equal(null, case.news());
    try expect_equal(notices_max, Center.count());
    try expect_equal(notices_max, send(usize, Center.categories, "count", .{}));
}

test "mac notices: an answer after the app closed is of nobody" {
    var case: Case = undefined;
    try case.init();
    _ = case.desktop.show_notice(.{ .title = "Done" });
    const block: *const Permission = @ptrCast(@alignCast(Center.permission.?));
    Center.permission = null;
    case.deinit();
    block.invoke(block, objc.bool_of(true), null);
    _Block_release(block);
    const pool: objc.Pool = .start();
    defer pool.end();
    run_waiting();
}
