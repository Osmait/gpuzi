//! title-bar-check DIRECTORY
//!
//! A small window of this Mac whose title bar is of the app: a button of the app inside of the bar
//! is pressed, then the bar is pressed twice, and the red button of the system closes it. The
//! events are made here and go only to this program. The window closes by itself after a few
//! seconds.
//!
//! It takes the focus, as `window-check` does: leave the Mac alone for those seconds. It leaves a
//! picture of its own window in the directory, when macOS already allows it, and never asks for
//! that. Moving the window needs a hand: the system follows the real pointer.

const std = @import("std");
const gpuzi = @import("gpuzi");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;

extern fn CGPreflightScreenCaptureAccess() callconv(.c) bool;
extern fn class_replaceMethod(
    objc.Class,
    objc.Selector,
    *const anyopaque,
    [*:0]const u8,
) callconv(.c) ?*const anyopaque;

const wait_max_ms = 3_000;
const all_max_ms = 30_000;
const width = 360;
const button_width = 60;
const dark: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const blue: gpuzi.Color = .{ .red = 137, .green = 180, .blue = 250 };

/// Below the bar of gpuzi there is another one, with a button in the row of the red one.
const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        bar: gpuzi.Entity(gpuzi.TitleBar),
        clicks: u32 = 0,
        window: gpuzi.WindowState = .{},
    },

    pub fn click(page: *Page, context: *Context) void {
        page.state.clicks += 1;
        page.state.window = context.window_state();
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1, .direction = .column }, .fill = dark });
        try builder.open(.{ .style = .{ .direction = .row, .shrink = 0 } });
        try builder.open(.{ .style = .{ .grow = 1, .basis = .{ .points = 0 } } });
        try builder.leaf(.{ .view = page.state.bar.view() });
        builder.close();
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = button_width }, .height = .{ .points = 34 } },
            .fill = blue,
            .on_click = context.on(.click),
        });
        builder.close();
        builder.close();
    }
};

const Seen = struct {
    frames: u32 = 0,
    clicks: u32 = 0,
    state: gpuzi.WindowState = .{},
    is_key: bool = false,
    window: Id = null,
    number: isize = 0,
    frame: objc.Rect = undefined,
    /// The middle of the red button, from the top left corner.
    red: objc.Point = undefined,
};

const Check = struct {
    ui: *gpuzi.Ui,
    page: gpuzi.Entity(Page),
    io: std.Io,
    gpa: std.mem.Allocator,
    directory: []const u8,
    mutex: std.Io.Mutex = .init,
    seen: Seen = .{},
    failure: ?anyerror = null,
    is_over: std.atomic.Value(bool) = .init(false),

    fn look(check: *Check) Seen {
        const noter = send(Id, objc.class("GpuziNoter"), "new", .{});
        defer objc.release(noter);
        send(void, noter, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
            objc.selector("note:"), @as(Id, null), objc.bool_of(true),
        });
        check.mutex.lockUncancelable(check.io);
        defer check.mutex.unlock(check.io);
        return check.seen;
    }

    fn sleep(check: *Check, milliseconds: u32) void {
        // Nobody cancels it.
        check.io.sleep(.fromMilliseconds(milliseconds), .awake) catch {};
    }

    /// Waits until a frame shows it.
    fn need(check: *Check, what: []const u8, is_so: *const fn (Seen) bool) !void {
        var waited: u32 = 0;
        while (waited < wait_max_ms) : (waited += 10) {
            if (is_so(check.look())) {
                // As a hand would. Until the screen took the last frame, a click is still for what
                // was there before.
                check.sleep(150);
                return std.debug.print("ok: {s}\n", .{what});
            }
            check.sleep(10);
        }
        const seen = check.look();
        std.debug.print("NOT SEEN: {s}. {d} clicks, {d} doubles, key window {}, {any}, {any}\n", .{
            what, seen.clicks, the_double_count, seen.is_key, seen.frame, seen.state,
        });
        return error.NotSeen;
    }

    fn picture(check: *Check) !void {
        if (!CGPreflightScreenCaptureAccess()) {
            return std.debug.print("no picture: macOS does not allow it\n", .{});
        }
        var which: [32]u8 = undefined;
        var place: [1_024]u8 = undefined;
        const window = try std.fmt.bufPrint(&which, "-l{d}", .{check.look().number});
        const path = try std.fmt.bufPrint(&place, "{s}/title-bar.png", .{check.directory});
        const made = try std.process.run(check.gpa, check.io, .{
            .argv = &.{ "/usr/sbin/screencapture", "-x", "-o", window, path },
        });
        check.gpa.free(made.stdout);
        check.gpa.free(made.stderr);
    }
};

var the_check: ?*Check = null;

/// After each frame, in the thread of the app.
fn on_frame(_: gpuzi.Times) void {
    the_check.?.seen.frames += 1;
}

/// In that thread too, whenever the script asks.
fn note(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const check = the_check.?;
    const pool: objc.Pool = .start();
    defer pool.end();
    const page = check.ui.read(check.page).?;
    check.mutex.lockUncancelable(check.io);
    defer check.mutex.unlock(check.io);
    const seen = &check.seen;
    if (seen.window == null) {
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
        seen.window = send(Id, send(Id, application, "windows", .{}), "firstObject", .{});
        seen.number = send(isize, seen.window, "windowNumber", .{});
    }
    seen.clicks = page.state.clicks;
    seen.state = page.state.window;
    seen.is_key = objc.is_yes(send(objc.Bool, seen.window, "isKeyWindow", .{}));
    seen.frame = send(objc.Rect, seen.window, "frame", .{});
    const red = send(Id, seen.window, "standardWindowButton:", .{@as(usize, 0)});
    const inside = send(objc.Rect, red, "bounds", .{});
    const view = send(Id, seen.window, "contentView", .{});
    const place = send(objc.Rect, view, "convertRect:fromView:", .{ inside, red });
    seen.red = .{
        .x = place.origin.x + place.size.width / 2,
        .y = place.origin.y + place.size.height / 2,
    };
}

/// At a point that counts from the top left corner of the window.
fn click(seen: Seen, x: f64, y: f64, times: u32) void {
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    const place: objc.Point = .{ .x = x, .y = seen.frame.size.height - y };
    for (0..2 * times) |index| {
        const kind = 1 + index % 2;
        const count: isize = @intCast(1 + index / 2);
        const event = send(
            Id,
            objc.class("NSEvent"),
            "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "eventNumber:clickCount:pressure:",
            .{
                kind,          place, @as(usize, 0), @as(f64, 0), seen.number,
                @as(Id, null), count, count,         @as(f32, 1),
            },
        );
        send(void, application, "postEvent:atStart:", .{ event, objc.bool_of(false) });
    }
}

fn script(check: *Check) !void {
    const pool: objc.Pool = .start();
    defer pool.end();
    try check.need("the focus", struct {
        fn is_so(seen: Seen) bool {
            return seen.frames > 0 and seen.is_key;
        }
    }.is_so);
    check.sleep(500);
    try check.picture();
    const seen = check.look();
    click(seen, width - button_width / 2, seen.red.y, 1);
    try check.need("a button of the app in the title bar hears a click", struct {
        fn is_so(now: Seen) bool {
            const taken = now.state.system_buttons;
            return now.clicks == 1 and !now.state.has_title_bar and taken.width > 0 and
                now.red.x < @as(f64, @floatFromInt(taken.width));
        }
    }.is_so);
    click(check.look(), 200, seen.red.y, 2);
    // Time enough for a second answer to the same presses.
    check.sleep(600);
    try check.need("two presses of the bar do once what the person chose", struct {
        fn is_so(_: Seen) bool {
            const defaults = send(Id, objc.class("NSUserDefaults"), "standardUserDefaults", .{});
            const name = objc.string("AppleActionOnDoubleClick");
            const said = objc.bytes_of(send(Id, defaults, "stringForKey:", .{name}));
            const wanted: u32 = if (std.mem.eql(u8, said, "None")) 0 else 1;
            return the_double_count == wanted;
        }
    }.is_so);
    click(check.look(), seen.red.x, seen.red.y, 1);
    var waited: u32 = 0;
    while (waited < wait_max_ms) : (waited += 10) {
        if (check.is_over.load(.acquire)) return;
        check.sleep(10);
    }
    std.debug.print("NOT SEEN: the red button closes it\n", .{});
    return error.NotSeen;
}

var the_double_count: u32 = 0;

/// In the place of the one of AppKit, so that the window keeps its size whatever the person chose.
fn count_double(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    the_double_count += 1;
}

/// Before it is on the screen. A program that puts the windows of the person in their places leaves
/// alone those that have one size.
fn keep_small() void {
    const pool: objc.Pool = .start();
    defer pool.end();
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    const window = send(Id, send(Id, application, "windows", .{}), "firstObject", .{});
    const resizable: usize = 8;
    const style = send(usize, window, "styleMask", .{});
    send(void, window, "setStyleMask:", .{style & ~resizable});
}

fn run_script(check: *Check) void {
    script(check) catch |failure| {
        check.failure = failure;
    };
    if (check.failure == null) return;
    const pool: objc.Pool = .start();
    defer pool.end();
    send(void, check.look().window, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        objc.selector("performClose:"), @as(Id, null), objc.bool_of(false),
    });
}

/// The window never stays, not even when the app hangs.
fn watch(check: *Check) void {
    var waited: u32 = 0;
    while (waited < all_max_ms) : (waited += 50) {
        if (check.is_over.load(.acquire)) return;
        check.sleep(50);
    }
    std.debug.print("the window did not close\n", .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    if (words.len != 2) return error.WrongArguments;
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = &.{ .of(Page, 1), .of(gpuzi.TitleBar, 1) },
    });
    defer ui.deinit(init.gpa);
    const bar = try ui.create(gpuzi.TitleBar, .{ .data = .{ .title = "A bar of the app" } });
    const page = try ui.create(Page, .{ .state = .{ .bar = bar } });
    ui.show(page);
    var check: Check = .{
        .ui = &ui,
        .page = page,
        .io = init.io,
        .gpa = init.gpa,
        .directory = words[1],
    };
    the_check = &check;
    _ = objc.define("GpuziNoter", "NSObject", &.{
        .{ .name = "note:", .types = "v@:@", .function = @ptrCast(&note) },
    });
    for ([_]objc.Selector{ objc.selector("zoom:"), objc.selector("miniaturize:") }) |each| {
        _ = class_replaceMethod(objc.class("NSWindow"), each, &count_double, "v@:@");
    }
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi title bar",
        .app_id = "dev.gpuzi.title-bar",
        .size = .{ .width = width, .height = 140 },
        .title_bar = .app,
        .background = dark,
        .on_frame = &on_frame,
    }, ui.view());
    keep_small();
    const watching = try std.Thread.spawn(.{}, watch, .{&check});
    const using = try std.Thread.spawn(.{}, run_script, .{&check});
    const result = app.run();
    app.deinit();
    check.is_over.store(true, .release);
    using.join();
    watching.join();
    try result;
    if (check.failure) |failure| return failure;
    std.debug.print("ok: it closed, after {d} frames\n", .{check.seen.frames});
}
