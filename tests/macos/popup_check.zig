//! popup-check DIRECTORY
//!
//! Opens a menu in a small window of this Mac, larger than the window, and uses it: with the mouse,
//! with escape, and leaving the app. The events are made here and go only to this program. The
//! window closes by itself after a few seconds.
//!
//! It takes the focus, as `window-check` does: leave the Mac alone for those seconds. It leaves a
//! picture of its own menu in the directory, when macOS already allows it, and never asks for that.

const std = @import("std");
const gpuzi = @import("gpuzi");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;

extern fn CGPreflightScreenCaptureAccess() callconv(.c) bool;

const wait_max_ms = 3_000;
const all_max_ms = 30_000;
const dark: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };

const Choice = enum(u32) { none, new, copy };
const entries: []const gpuzi.MenuEntry = &.{
    .{ .item = .{ .label = "New", .choice = @backingInt(Choice.new) } },
    .separator,
    .{ .submenu = .{ .label = "More", .entries = &.{
        .{ .item = .{ .label = "Copy", .choice = @backingInt(Choice.copy) } },
    } } },
    .{ .item = .{ .label = "One that is quite long", .choice = 9 } },
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        file: gpuzi.Entity(gpuzi.MenuButton),
        chosen: Choice = .none,
    },

    pub fn choose(page: *Page, _: *Context, choice: Choice) void {
        page.state.chosen = choice;
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start, .grow = 1 }, .fill = dark });
        try builder.leaf(.{ .view = page.state.file.view() });
        builder.close();
    }
};

const Seen = struct {
    frames: u32 = 0,
    chosen: Choice = .none,
    is_key: bool = false,
    window: Id = null,
    number: isize = 0,
    content: objc.Rect = undefined,
    /// Those on the screen that belong to the window, from back to front.
    popups: u32 = 0,
    popup_numbers: [4]isize = @splat(0),
    popup_frames: [4]objc.Rect = undefined,
    drawn: objc.Size = undefined,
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
        std.debug.print("NOT SEEN: {s}. {d} popups, chosen {t}, key window {}\n", .{
            what, seen.popups, seen.chosen, seen.is_key,
        });
        std.debug.print("window {any}, popup {any}, drawn {any}\n", .{
            seen.content, seen.popup_frames[0], seen.drawn,
        });
        return error.NotSeen;
    }

    fn picture(check: *Check) !void {
        if (!CGPreflightScreenCaptureAccess()) {
            return std.debug.print("no picture: macOS does not allow it\n", .{});
        }
        for ([_]isize{ check.look().number, check.look().popup_numbers[0] }, 0..) |number, index| {
            var which: [32]u8 = undefined;
            var place: [1_024]u8 = undefined;
            const window = try std.fmt.bufPrint(&which, "-l{d}", .{number});
            const path = try std.fmt.bufPrint(&place, "{s}/popup-{d}.png", .{
                check.directory, index,
            });
            const made = try std.process.run(check.gpa, check.io, .{
                .argv = &.{ "/usr/sbin/screencapture", "-x", "-o", window, path },
            });
            check.gpa.free(made.stdout);
            check.gpa.free(made.stderr);
        }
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
    seen.chosen = page.state.chosen;
    seen.is_key = objc.is_yes(send(objc.Bool, seen.window, "isKeyWindow", .{}));
    const frame = send(objc.Rect, seen.window, "frame", .{});
    seen.content = send(objc.Rect, seen.window, "contentRectForFrameRect:", .{frame});
    const children = send(Id, seen.window, "childWindows", .{});
    seen.popups = 0;
    for (0..send(usize, children, "count", .{})) |index| {
        const popup = send(Id, children, "objectAtIndex:", .{index});
        if (!objc.is_yes(send(objc.Bool, popup, "isVisible", .{}))) continue;
        seen.popup_numbers[seen.popups] = send(isize, popup, "windowNumber", .{});
        seen.popup_frames[seen.popups] = send(objc.Rect, popup, "frame", .{});
        const layer = send(Id, send(Id, popup, "contentView", .{}), "layer", .{});
        if (seen.popups == 0) seen.drawn = send(objc.Size, layer, "drawableSize", .{});
        seen.popups += 1;
    }
}

/// At a point that counts from the top left corner of a window or of a popup.
fn click(number: isize, height: f64, x: f64, y: f64) void {
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    const place: objc.Point = .{ .x = x, .y = height - y };
    for ([_]usize{ 5, 1, 2 }) |kind| {
        const event = send(
            Id,
            objc.class("NSEvent"),
            "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "eventNumber:clickCount:pressure:",
            .{
                kind,          place,         @as(usize, 0), @as(f64, 0), number,
                @as(Id, null), @as(isize, 0), @as(isize, 1), @as(f32, 1),
            },
        );
        send(void, application, "postEvent:atStart:", .{ event, objc.bool_of(false) });
    }
}

fn press_escape(check: *Check) void {
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    for ([_]usize{ 10, 11 }) |kind| {
        const text = objc.string("\x1b");
        const event = send(
            Id,
            objc.class("NSEvent"),
            "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "characters:charactersIgnoringModifiers:isARepeat:keyCode:",
            .{
                kind,                @as(objc.Point, .{ .x = 0, .y = 0 }),
                @as(usize, 0),       @as(f64, 0),
                check.look().number, @as(Id, null),
                text,                text,
                objc.bool_of(false), @as(c_ushort, 53),
            },
        );
        send(void, application, "postEvent:atStart:", .{ event, objc.bool_of(false) });
    }
}

fn open_menu(check: *Check) !void {
    click(check.look().number, check.look().content.size.height, 10, 10);
    try check.need("a menu in a window of its own", has_one);
}

fn has_none(seen: Seen) bool {
    return seen.popups == 0;
}

fn has_one(seen: Seen) bool {
    return seen.popups == 1;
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
    try check.need("a window smaller than its menu", struct {
        fn is_so(seen: Seen) bool {
            return seen.content.size.width == 200 and seen.content.size.height < 100;
        }
    }.is_so);
    try open_menu(check);
    try check.need("it goes out of the window, which keeps the focus", struct {
        fn is_so(seen: Seen) bool {
            const popup = seen.popup_frames[0];
            const scale = seen.drawn.height / popup.size.height;
            return popup.origin.y < seen.content.origin.y and seen.is_key and scale >= 1;
        }
    }.is_so);
    check.sleep(300);
    try check.picture();
    const menu = check.look().popup_frames[0].size;
    const y_more = menu.height * 0.6;
    click(check.look().popup_numbers[0], menu.height, 20, y_more);
    try check.need("a menu inside of it, in front", struct {
        fn is_so(seen: Seen) bool {
            return seen.popups == 2;
        }
    }.is_so);
    const inner = check.look().popup_frames[1].size;
    click(check.look().popup_numbers[1], inner.height, 20, inner.height / 2);
    try check.need("a click in the second one chooses", struct {
        fn is_so(seen: Seen) bool {
            return seen.chosen == .copy;
        }
    }.is_so);
    try check.need("and both close", has_none);
    try open_menu(check);
    press_escape(check);
    try check.need("escape closes it", has_none);
    try open_menu(check);
    click(check.look().number, check.look().content.size.height, 190, 50);
    try check.need("a click elsewhere in the window closes it", has_none);
    try open_menu(check);
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    send(void, application, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        objc.selector("hide:"), @as(Id, null), objc.bool_of(false),
    });
    try check.need("leaving the app closes it", has_none);
}

/// Before it is on the screen. A program that puts the windows of the person in their places leaves
/// alone those that have one size.
fn keep_small() void {
    const pool: objc.Pool = .start();
    defer pool.end();
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    const window = send(Id, send(Id, application, "windows", .{}), "firstObject", .{});
    const titled_and_closable: usize = 1 | 2;
    send(void, window, "setStyleMask:", .{titled_and_closable});
}

fn run_script(check: *Check) void {
    script(check) catch |failure| {
        check.failure = failure;
    };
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
        .entities = &.{ .of(Page, 1), .of(gpuzi.MenuButton, 1), .of(gpuzi.Menu, 2) },
    });
    defer ui.deinit(init.gpa);
    const file = try ui.create(gpuzi.MenuButton, .{ .data = .{
        .label = "File",
        .menu = .{ .entries = entries },
    } });
    const page = try ui.create(Page, .{ .state = .{ .file = file } });
    {
        var lease = ui.lease(file).?;
        defer lease.release();
        lease.value.state.on_choose = page.on(.choose).by_number();
    }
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
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi popups",
        .app_id = "dev.gpuzi.popups",
        .size = .{ .width = 200, .height = 60 },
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
