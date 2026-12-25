//! Is the dialog of the screens and the stream: it notes what it is asked for, and answers from
//! another thread as the system does. Nobody is asked for anything and no screen is seen.

const std = @import("std");
const stdx = @import("stdx");
const DesktopNews = @import("../desktop.zig").DesktopNews;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacDesktop = @import("desktop.zig").MacDesktop;
const Started = @import("screens.zig").Started;
const objc = stdx.objc;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// What the system was asked for. One test runs at a time.
const system = struct {
    var hearer: Id = null;
    var asked: ?stdx.ScreenAsked = null;
    var has_dialog = true;
    var has_stream = true;
    var stream: Id = null;
    var filter: Id = null;
    var open_count: i32 = 0;
    var rests = true;

    fn ask(who: Id, wanted: stdx.ScreenAsked) bool {
        hearer = who;
        asked = wanted;
        rests = false;
        return has_dialog;
    }

    fn start(who: Id, chosen: Id, _: stdx.ScreenAsked) ?Started {
        stdx.assert(who == hearer);
        filter = chosen;
        if (!has_stream) return null;
        open_count += 1;
        stream = objc.new("NSObject");
        return .{ .stream = stream, .size = .{ 8, 4 } };
    }

    fn stop(_: Id, one: Id) void {
        stdx.assert(one != null);
        open_count -= 1;
    }

    /// The sample is the picture, and one without it only says that nothing changed.
    fn picture_of(sample: Id) Id {
        return sample;
    }

    fn rest(_: Id) void {
        rests = true;
    }
};

const Case = struct {
    desktop: MacDesktop,
    queue: EventQueue,
    pool: objc.Pool,

    fn init(case: *Case) !void {
        case.pool = .start();
        case.queue = try .init(std.testing.allocator, EventQueue.events_min + 1);
        case.queue.want(.{ .desktop = true });
        case.desktop = try .init(std.testing.allocator, .{
            .name = "Test",
            .id = "org.gpuzi.Test",
        });
        case.desktop.screens.calls = .{
            .ask = &system.ask,
            .start = &system.start,
            .stop = &system.stop,
            .picture_of = &system.picture_of,
            .rest = &system.rest,
        };
        system.has_dialog = true;
        system.has_stream = true;
        system.open_count = 0;
        _ = case.next();
    }

    fn deinit(case: *Case) void {
        case.desktop.deinit(std.testing.allocator);
        case.queue.deinit(std.testing.allocator);
        case.pool.end();
    }

    /// The next news of a screen, once the first thread did what it was asked.
    fn next(case: *Case) ?stdx.ScreenNews {
        run_first_thread();
        for (0..16) |_| {
            case.desktop.pump(0, &case.queue);
            const entry = case.queue.pop() orelse return null;
            const news = entry.event.desktop;
            _ = case.desktop.hears(news);
            if (news == .screen) return news.screen;
        }
        return null;
    }

    fn choose(case: *Case, video: stdx.VideoIndex) !void {
        try expect(case.desktop.show_screen("", .{ .video = video, .kinds = .windows }));
        try expect_equal(stdx.ScreenAsked.Kinds.windows, system.asked.?.kinds);
        const filter = objc.string("a window");
        try say("contentSharingPicker:didUpdateWithFilter:forStream:", .{
            @as(Id, null), filter, @as(Id, null),
        });
        try expect_equal(null, case.next());
        try expect_equal(filter, system.filter);
    }

    fn show(case: *Case, picture: Id) ?stdx.ScreenNews {
        send(void, system.hearer, "stream:didOutputSampleBuffer:ofType:", .{
            system.stream, picture, @as(isize, 0),
        });
        return case.next();
    }
};

/// From another thread, as the system does.
fn say(comptime name: [:0]const u8, arguments: anytype) !void {
    const thread = try std.Thread.spawn(.{}, struct {
        fn run(given: @TypeOf(arguments)) void {
            const pool: objc.Pool = .start();
            defer pool.end();
            send(void, system.hearer, name, given);
        }
    }.run, .{arguments});
    thread.join();
}

fn run_first_thread() void {
    const loop = send(Id, objc.class("NSRunLoop"), "currentRunLoop", .{});
    const past = send(Id, objc.class("NSDate"), "distantPast", .{});
    for (0..4) |_| _ = send(objc.Bool, loop, "runMode:beforeDate:", .{
        objc.string("kCFRunLoopDefaultMode"), past,
    });
}

test "mac screens: a window is chosen, seen, and ends" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const desktop = &case.desktop;
    try case.choose(1);
    try expect(!desktop.show_screen("", .{ .video = 1 }));
    // One that says that nothing changed is no picture.
    try expect_equal(null, case.show(null));
    const picture = objc.new("NSObject");
    const before = send(usize, picture, "retainCount", .{});
    const shown: stdx.ScreenNews = .{ .what = .shown, .video = 1, .width = 8, .height = 4 };
    try expect_equal(shown, case.show(picture).?);
    const frame = desktop.screen_frame(1).?;
    try expect_equal(@as(*anyopaque, @ptrCast(picture.?)), frame.what.mac_buffer);
    try expect_equal(before + 1, send(usize, picture, "retainCount", .{}));
    try say("stream:didStopWithError:", .{ system.stream, @as(Id, null) });
    try expect_equal(stdx.ScreenNews{ .what = .ended, .video = 1 }, case.next().?);
    try expect_equal(null, desktop.screen_frame(1));
    try expect_equal(before, send(usize, picture, "retainCount", .{}));
    objc.release(picture);
    try expect_equal(0, system.open_count);
    try expect(system.rests);
}

test "mac screens: the person says no, and there may be no dialog or no stream" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const desktop = &case.desktop;
    try expect(desktop.show_screen("", .{ .video = 0 }));
    // There is one dialog for the whole app.
    try expect(desktop.show_screen("", .{ .video = 2 }));
    try expect_equal(stdx.ScreenNews{ .what = .failed, .video = 2 }, case.next().?);
    try say("contentSharingPicker:didCancelForStream:", .{ @as(Id, null), @as(Id, null) });
    try expect_equal(stdx.ScreenNews{ .what = .cancelled, .video = 0 }, case.next().?);
    try expect(system.rests);
    try expect(desktop.show_screen("", .{ .video = 0 }));
    try say("contentSharingPickerStartDidFailWithError:", .{@as(Id, null)});
    try expect_equal(stdx.ScreenNews{ .what = .failed, .video = 0 }, case.next().?);
    system.has_stream = false;
    try expect(desktop.show_screen("", .{ .video = 0 }));
    const filter = objc.string("a window");
    try say("contentSharingPicker:didUpdateWithFilter:forStream:", .{
        @as(Id, null), filter, @as(Id, null),
    });
    try expect_equal(stdx.ScreenNews{ .what = .failed, .video = 0 }, case.next().?);
    system.has_dialog = false;
    try expect(desktop.show_screen("", .{ .video = 0 }));
    try expect_equal(stdx.ScreenNews{ .what = .failed, .video = 0 }, case.next().?);
}

test "mac screens: what the app left is not heard any more" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const desktop = &case.desktop;
    try expect(desktop.show_screen("", .{ .video = 0 }));
    desktop.stop_screen(0);
    try say("contentSharingPicker:didUpdateWithFilter:forStream:", .{
        @as(Id, null), objc.string("a window"), @as(Id, null),
    });
    try expect_equal(null, case.next());
    try expect_equal(0, system.open_count);
    try case.choose(0);
    const stream = objc.retain(system.stream);
    defer objc.release(stream);
    desktop.stop_screen(0);
    try expect_equal(0, system.open_count);
    try expect(system.rests);
    try say("stream:didStopWithError:", .{ stream, @as(Id, null) });
    try expect_equal(null, case.next());
    // And one that is still there when the app ends is stopped too.
    try case.choose(3);
}
