//! Seeing the screen or a window of another program (ADR 0133), with the dialog that the system has
//! for it since macOS 14. Whoever is asked there needs no other permission.
//!
//! The dialog and the stream speak from any thread, so what they say is passed to the first one.
//! Only the pictures come there by themselves, in its queue.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const Books = @import("../desktop.zig").Desktop;
const Id = objc.Id;
const MacDesktop = @import("desktop.zig").MacDesktop;
const ScreenCast = @import("../screen_cast.zig").ScreenCast;
const objc = stdx.objc;
const pass = @import("notices.zig").pass;
const send = objc.send;
const wake = @import("notices.zig").wake;
const assert = stdx.assert;

extern const _NSConcreteStackBlock: opaque {};
extern const _dispatch_main_q: opaque {};

const kit_path = "/System/Library/Frameworks/ScreenCaptureKit.framework/ScreenCaptureKit";
/// `SCContentSharingPickerMode`.
const picks_window: usize = 1 << 0;
const picks_display: usize = 1 << 4;
/// `SCStreamOutputTypeScreen`.
const output_screen: isize = 0;
/// The app keeps two or three of them while the graphics card reads.
const pictures_max: isize = 6;
const four_letters_bgra: u32 = 0x42475241;

/// What the system is asked for. A test has its own, so that nobody is asked and nothing is seen.
pub const Calls = struct {
    /// False when this Mac has no such dialog.
    ask: *const fn (hearer: Id, asked: stdx.ScreenAsked) bool = &present_picker,
    /// The stream is of whoever asks. Null when there is none.
    start: *const fn (hearer: Id, filter: Id, asked: stdx.ScreenAsked) ?Started = &start_stream,
    stop: *const fn (hearer: Id, stream: Id) void = &stop_stream,
    /// Null for one that only says that nothing changed.
    picture_of: *const fn (sample: Id) Id = &picture_of_sample,
    /// Nobody asks nor sees anything any more.
    rest: *const fn (hearer: Id) void = &rest_picker,
};

pub const Started = struct { stream: Id, size: [2]u32 };

pub const MacScreens = struct {
    calls: Calls = .{},
    /// Who hears the system. It stays for a late call when all this is gone.
    hearer: Id = null,
    /// The dialog of the system is one for the whole app.
    asking: ?stdx.VideoIndex = null,
    seen: [stdx.videos_max]Seen = @splat(.{}),

    const Seen = struct {
        asked: stdx.ScreenAsked = .{},
        stream: Id = null,
        size: [2]u32 = @splat(0),
        /// The newest one, which stays until the next.
        picture: Id = null,
    };

    pub fn deinit(screens: *MacScreens) void {
        for (0..screens.seen.len) |video| screens.leave(@intCast(video));
        if (screens.hearer) |hearer| {
            screens.calls.rest(hearer);
            objc.set_owner(hearer, null);
            objc.release(hearer);
        }
        screens.* = undefined;
    }

    /// The books say already that it is shown elsewhere.
    pub fn ask(screens: *MacScreens, books: *Books, asked: stdx.ScreenAsked) void {
        const video = asked.video;
        assert(screens.seen[video].stream == null);
        if (screens.asking != null) {
            stdx.log.warn("the person is choosing another screen", .{});
            return books.screens[video].end_elsewhere(.failed);
        }
        if (screens.hearer == null) {
            screens.hearer = send(Id, send(Id, hearer_class(), "alloc", .{}), "init", .{});
        }
        if (!screens.calls.ask(screens.hearer, asked)) {
            stdx.log.warn("this Mac does not show its screens to apps", .{});
            return books.screens[video].end_elsewhere(.failed);
        }
        screens.seen[video].asked = asked;
        screens.asking = video;
    }

    pub fn stop(screens: *MacScreens, video: stdx.VideoIndex) void {
        // The dialog stays until the person closes it, and then nobody hears it.
        if (screens.asking == video) screens.asking = null;
        screens.leave(video);
        screens.rest();
    }

    fn leave(screens: *MacScreens, video: stdx.VideoIndex) void {
        const seen = &screens.seen[video];
        if (seen.stream != null) screens.calls.stop(screens.hearer, seen.stream);
        objc.release(seen.stream);
        objc.release(seen.picture);
        seen.* = .{};
    }

    /// The system says in the menu bar that the app may see something, until it does not.
    fn rest(screens: *MacScreens) void {
        if (screens.asking != null) return;
        for (&screens.seen) |*seen| if (seen.stream != null) return;
        if (screens.hearer != null) screens.calls.rest(screens.hearer);
    }

    // What the system said, in the first thread.

    fn hear_choice(screens: *MacScreens, books: *Books, filter: Id) void {
        const video = screens.asking orelse return;
        screens.asking = null;
        const seen = &screens.seen[video];
        if (screens.calls.start(screens.hearer, filter, seen.asked)) |started| {
            seen.stream = started.stream;
            seen.size = started.size;
        } else screens.end(books, video, .failed);
    }

    fn hear_no_choice(screens: *MacScreens, books: *Books, why: stdx.ScreenNews.What) void {
        const video = screens.asking orelse return;
        screens.asking = null;
        screens.end(books, video, why);
    }

    fn hear_picture(screens: *MacScreens, books: *Books, stream: Id, sample: Id) void {
        const video = screens.video_of(stream) orelse return;
        const picture = screens.calls.picture_of(sample) orelse return;
        const seen = &screens.seen[video];
        const last = seen.picture;
        seen.picture = objc.retain(picture);
        objc.release(last);
        books.screens[video].show_elsewhere(.{
            .width = seen.size[0],
            .height = seen.size[1],
            .what = .{ .mac_buffer = picture },
        });
    }

    fn hear_end(screens: *MacScreens, books: *Books, stream: Id) void {
        const video = screens.video_of(stream) orelse return;
        screens.end(books, video, .ended);
    }

    fn end(
        screens: *MacScreens,
        books: *Books,
        video: stdx.VideoIndex,
        why: stdx.ScreenNews.What,
    ) void {
        books.screens[video].end_elsewhere(why);
        screens.leave(video);
        screens.rest();
    }

    fn video_of(screens: *const MacScreens, stream: Id) ?stdx.VideoIndex {
        if (stream == null) return null;
        return for (&screens.seen, 0..) |*seen, video| {
            if (seen.stream == stream) break @intCast(video);
        } else null;
    }
};

// The system.

/// Loaded when the first app asks: most of them never do.
fn has_kit() bool {
    if (std.c.dlopen(kit_path, .{ .LAZY = true }) == null) return false;
    // It is newer than the rest.
    return send(Id, objc.class_or_null("SCContentSharingPicker"), "class", .{}) != null;
}

fn shared_picker() Id {
    return send(Id, objc.class("SCContentSharingPicker"), "sharedPicker", .{});
}

fn present_picker(hearer: Id, asked: stdx.ScreenAsked) bool {
    // No test asks the person for anything.
    assert(!builtin.is_test);
    if (!has_kit()) return false;
    const picker = shared_picker();
    const configuration = objc.new("SCContentSharingPickerConfiguration");
    defer objc.release(configuration);
    const modes: usize = switch (asked.kinds) {
        .any => picks_window | picks_display,
        .screens => picks_display,
        .windows => picks_window,
    };
    send(void, configuration, "setAllowedPickerModes:", .{modes});
    send(void, configuration, "setAllowsChangingSelectedContent:", .{objc.bool_of(false)});
    send(void, picker, "setDefaultConfiguration:", .{configuration});
    // Once is enough, and twice would be heard twice.
    send(void, picker, "removeObserver:", .{hearer});
    send(void, picker, "addObserver:", .{hearer});
    send(void, picker, "setActive:", .{objc.bool_of(true)});
    send(void, picker, "present", .{});
    return true;
}

fn rest_picker(hearer: Id) void {
    if (!has_kit()) return;
    const picker = shared_picker();
    send(void, picker, "removeObserver:", .{hearer});
    send(void, picker, "setActive:", .{objc.bool_of(false)});
}

fn start_stream(hearer: Id, filter: Id, asked: stdx.ScreenAsked) ?Started {
    const rect = send(objc.Rect, filter, "contentRect", .{});
    const scale = send(f32, filter, "pointPixelScale", .{});
    const size = size_in_pixels(rect.size, scale) orelse return null;
    const configuration = objc.new("SCStreamConfiguration");
    defer objc.release(configuration);
    send(void, configuration, "setWidth:", .{@as(usize, size[0])});
    send(void, configuration, "setHeight:", .{@as(usize, size[1])});
    send(void, configuration, "setPixelFormat:", .{four_letters_bgra});
    send(void, configuration, "setColorSpaceName:", .{objc.string("kCGColorSpaceSRGB")});
    send(void, configuration, "setShowsCursor:", .{objc.bool_of(asked.shows_pointer)});
    send(void, configuration, "setQueueDepth:", .{pictures_max});
    const made = send(Id, objc.class("SCStream"), "alloc", .{});
    const stream = send(Id, made, "initWithFilter:configuration:delegate:", .{
        filter, configuration, hearer,
    });
    if (stream == null) return null;
    const queue: *const anyopaque = &_dispatch_main_q;
    const nowhere: ?*Id = null;
    const is_added = send(objc.Bool, stream, "addStreamOutput:type:sampleHandlerQueue:error:", .{
        hearer, output_screen, queue, nowhere,
    });
    if (!objc.is_yes(is_added)) {
        objc.release(stream);
        return null;
    }
    const handler: Handler = .{ .hearer = objc.retain(hearer), .stream = objc.retain(stream) };
    send(void, stream, "startCaptureWithCompletionHandler:", .{&handler});
    return .{ .stream = stream, .size = size };
}

/// The nearest one that a video may have, with the same shape. Null for nothing.
fn size_in_pixels(size: objc.Size, scale: f32) ?[2]u32 {
    const side_max: f64 = stdx.VideoRoom.side_max;
    const width = size.width * scale;
    const height = size.height * scale;
    // Also false for what is not a number.
    if (!(width >= 1 and height >= 1)) return null;
    const longest = @max(width, height);
    if (!(longest < std.math.maxInt(u32))) return null;
    const fits = @min(1, side_max / longest);
    return .{
        @max(1, @as(u32, @trunc(width * fits))),
        @max(1, @as(u32, @trunc(height * fits))),
    };
}

fn stop_stream(hearer: Id, stream: Id) void {
    const nowhere: ?*Id = null;
    _ = send(objc.Bool, stream, "removeStreamOutput:type:error:", .{
        hearer, output_screen, nowhere,
    });
    const nobody: ?*const anyopaque = null;
    send(void, stream, "stopCaptureWithCompletionHandler:", .{nobody});
}

/// CoreMedia comes with ScreenCaptureKit, so it is there when a sample is.
fn picture_of_sample(sample: Id) Id {
    const Function = fn (Id) callconv(.c) Id;
    const Known = struct {
        var function: ?*const Function = null;
    };
    if (Known.function == null) {
        const kit = std.c.dlopen(kit_path, .{ .LAZY = true }) orelse return null;
        const found = std.c.dlsym(kit, "CMSampleBufferGetImageBuffer") orelse return null;
        Known.function = @ptrCast(@alignCast(found));
    }
    return Known.function.?(sample);
}

/// A block of ours, which is called once when the stream started or could not.
pub const Handler = extern struct {
    isa: *const anyopaque = &_NSConcreteStackBlock,
    flags: c_int = 0,
    reserved: c_int = 0,
    invoke: *const fn (*const Handler, Id) callconv(.c) void = &on_started,
    descriptor: *const Descriptor = &.{ .size = @sizeOf(Handler) },
    /// Kept for this one call, as the stream.
    hearer: Id,
    stream: Id,

    const Descriptor = extern struct { reserved: c_ulong = 0, size: c_ulong };
};

fn on_started(handler: *const Handler, failure: Id) callconv(.c) void {
    const pool: objc.Pool = .start();
    defer pool.end();
    if (failure != null) pass(handler.hearer, objc.selector("gpuziEnded:"), handler.stream);
    objc.release(handler.stream);
    objc.release(handler.hearer);
}

fn hearer_class() objc.Class {
    const on_news = "v@:@";
    return objc.define("GpuziScreens", "NSObject", &.{
        .{
            .name = "contentSharingPicker:didUpdateWithFilter:forStream:",
            .types = "v@:@@@",
            .function = @ptrCast(&on_choice),
        },
        .{
            .name = "contentSharingPicker:didCancelForStream:",
            .types = "v@:@@",
            .function = @ptrCast(&on_cancel),
        },
        .{
            .name = "contentSharingPickerStartDidFailWithError:",
            .types = on_news,
            .function = @ptrCast(&on_no_dialog),
        },
        .{
            .name = "stream:didOutputSampleBuffer:ofType:",
            .types = "v@:@@q",
            .function = @ptrCast(&on_sample),
        },
        .{
            .name = "stream:didStopWithError:",
            .types = "v@:@@",
            .function = @ptrCast(&on_stop),
        },
        .{ .name = "gpuziChosen:", .types = on_news, .function = @ptrCast(&told_choice) },
        .{ .name = "gpuziCancelled:", .types = on_news, .function = @ptrCast(&told_cancel) },
        .{ .name = "gpuziNoDialog:", .types = on_news, .function = @ptrCast(&told_no_dialog) },
        .{ .name = "gpuziEnded:", .types = on_news, .function = @ptrCast(&told_end) },
    });
}

fn on_choice(hearer: Id, _: objc.Selector, _: Id, filter: Id, _: Id) callconv(.c) void {
    pass(hearer, objc.selector("gpuziChosen:"), filter);
}

fn on_cancel(hearer: Id, _: objc.Selector, _: Id, _: Id) callconv(.c) void {
    pass(hearer, objc.selector("gpuziCancelled:"), null);
}

fn on_no_dialog(hearer: Id, _: objc.Selector, _: Id) callconv(.c) void {
    pass(hearer, objc.selector("gpuziNoDialog:"), null);
}

fn on_stop(hearer: Id, _: objc.Selector, stream: Id, _: Id) callconv(.c) void {
    pass(hearer, objc.selector("gpuziEnded:"), stream);
}

/// In the first thread already, because it is of its queue.
fn on_sample(hearer: Id, _: objc.Selector, stream: Id, sample: Id, _: isize) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.screens.hear_picture(&desktop.books, stream, sample);
    wake();
}

fn told_choice(hearer: Id, _: objc.Selector, filter: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.screens.hear_choice(&desktop.books, filter);
    wake();
}

fn told_cancel(hearer: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.screens.hear_no_choice(&desktop.books, .cancelled);
    wake();
}

fn told_no_dialog(hearer: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.screens.hear_no_choice(&desktop.books, .failed);
    wake();
}

fn told_end(hearer: Id, _: objc.Selector, stream: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.screens.hear_end(&desktop.books, stream);
    wake();
}

test "screens: a size in pixels keeps its shape inside of what a video may have" {
    const expect_equal = std.testing.expectEqual;
    const side_max = stdx.VideoRoom.side_max;
    try expect_equal([2]u32{ 3_024, 1_964 }, size_in_pixels(.{ .width = 1_512, .height = 982 }, 2));
    const wide = size_in_pixels(.{ .width = side_max * 2, .height = 100 }, 1);
    try expect_equal([2]u32{ side_max, 50 }, wide);
    try expect_equal([2]u32{ side_max, 1 }, size_in_pixels(.{ .width = 1e9, .height = 1 }, 1));
    const nan = std.math.nan(f64);
    for ([_]f64{ 0, -5, nan, std.math.inf(f64) }) |side| {
        try expect_equal(null, size_in_pixels(.{ .width = side, .height = 100 }, 1));
    }
}

test {
    _ = @import("screens_test.zig");
}
