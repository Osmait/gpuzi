//! dialog-check DIRECTORY
//!
//! Asks for two real dialogs over a small window of this Mac, and closes both by itself: the first
//! one as who changes their mind, and the second one saving with the name that it proposes. The
//! folder is the one that is given, and nothing is written in it. The window closes by itself after
//! a few seconds.
//!
//! It takes the focus, as `window-check` does: leave the Mac alone for those seconds.

const std = @import("std");
const gpuzi = @import("gpuzi");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;

const wait_max_ms = 5_000;
const all_max_ms = 40_000;
const dark: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const proposed = "a \u{1F600} name.txt";

var the_folder: []const u8 = "";

/// The left half of the window asks for a file, and the right one for a place to save.
const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        answers: u32 = 0,
        answer: gpuzi.FilesAnswer = .failed,
        path: [1_024]u8 = undefined,
        path_size: u32 = 0,
    } = .{},

    pub fn ask(_: *Page, context: *Context, kind: gpuzi.FilesAsked.Kind) void {
        context.choose_files(.{
            .kind = kind,
            .title = "gpuzi closes this by itself",
            .folder = the_folder,
            .name = if (kind == .save) proposed else "",
        }, context.on(.answered));
    }

    pub fn answered(page: *Page, context: *Context, answer: gpuzi.FilesAnswer) void {
        page.state.answers += 1;
        page.state.answer = answer;
        page.state.path_size = 0;
        var paths = context.told_paths();
        const path = paths.next() orelse return;
        @memcpy(page.state.path[0..path.len], path);
        page.state.path_size = @intCast(path.len);
    }

    pub fn describe(_: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 }, .fill = dark });
        for ([_]gpuzi.FilesAsked.Kind{ .open, .save }, 1..) |kind, key| try builder.leaf(.{
            .key = @intCast(key),
            .style = .{ .grow = 1 },
            .on_click = context.on_with(.ask, kind),
        });
        builder.close();
    }
};

const Seen = struct {
    is_key: bool = false,
    window: Id = null,
    number: isize = 0,
    height: f64 = 0,
    sheet: Id = null,
    answers: u32 = 0,
    answer: gpuzi.FilesAnswer = .failed,
    path: [1_024]u8 = undefined,
    path_size: u32 = 0,
};

const Check = struct {
    ui: *gpuzi.Ui,
    page: gpuzi.Entity(Page),
    io: std.Io,
    gpa: std.mem.Allocator,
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
        std.debug.print("NOT SEEN: {s}. {d} answers, {t}, \"{s}\", key window {}\n", .{
            what,                         seen.answers, seen.answer,
            seen.path[0..seen.path_size], seen.is_key,
        });
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
        std.debug.print("sheet {}, app in use {}\n", .{
            seen.sheet != null, objc.is_yes(send(objc.Bool, application, "isActive", .{})),
        });
        return error.NotSeen;
    }
};

var the_check: ?*Check = null;

/// In the thread of the app too.
fn accept(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const window = the_check.?.seen.window;
    const response_ok: isize = 1;
    send(void, window, "endSheet:returnCode:", .{
        send(Id, window, "attachedSheet", .{}), response_ok,
    });
}

/// In the thread of the app, whenever the script asks.
fn note(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const check = the_check.?;
    const pool: objc.Pool = .start();
    defer pool.end();
    const state = &check.ui.read(check.page).?.state;
    check.mutex.lockUncancelable(check.io);
    defer check.mutex.unlock(check.io);
    const seen = &check.seen;
    if (seen.window == null) {
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
        seen.window = send(Id, send(Id, application, "windows", .{}), "firstObject", .{});
        seen.number = send(isize, seen.window, "windowNumber", .{});
    }
    const view = send(Id, seen.window, "contentView", .{});
    seen.height = send(objc.Rect, view, "bounds", .{}).size.height;
    seen.is_key = objc.is_yes(send(objc.Bool, seen.window, "isKeyWindow", .{}));
    seen.sheet = send(Id, seen.window, "attachedSheet", .{});
    seen.answers = state.answers;
    seen.answer = state.answer;
    seen.path = state.path;
    seen.path_size = state.path_size;
}

/// At a point that counts from the top left corner of the window.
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

fn tell(object: Id, name: objc.Selector) void {
    send(void, object, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        name, @as(Id, null), objc.bool_of(false),
    });
}

fn has_focus(seen: Seen) bool {
    return seen.is_key and seen.sheet == null;
}

fn has_sheet(seen: Seen) bool {
    return seen.sheet != null and !seen.is_key;
}

fn script(check: *Check) !void {
    const pool: objc.Pool = .start();
    defer pool.end();
    try check.need("the focus", has_focus);
    check.sleep(500);
    click(check.look().number, check.look().height, 50, 30);
    try check.need("a dialog as a sheet of the window", has_sheet);
    check.sleep(700);
    tell(check.look().sheet, objc.selector("cancel:"));
    try check.need("it was cancelled, and the app heard it", struct {
        fn is_so(seen: Seen) bool {
            return seen.answers == 1 and seen.answer == .cancelled;
        }
    }.is_so);
    try check.need("the window has the focus again", has_focus);
    check.sleep(500);
    click(check.look().number, check.look().height, 250, 30);
    try check.need("a dialog to save", has_sheet);
    check.sleep(1_000);
    // No program may press the button of a panel. This ends it with the same answer.
    const noter = send(Id, objc.class("GpuziNoter"), "new", .{});
    defer objc.release(noter);
    tell(noter, objc.selector("accept:"));
    try check.need("the path that it proposed", struct {
        fn is_so(seen: Seen) bool {
            const path = seen.path[0..seen.path_size];
            return seen.answers == 2 and seen.answer == .chosen and
                std.mem.endsWith(u8, path, "/" ++ proposed);
        }
    }.is_so);
    const seen = check.look();
    std.debug.print("it says {s}\n", .{seen.path[0..seen.path_size]});
}

fn run_script(check: *Check) void {
    script(check) catch |failure| {
        check.failure = failure;
        // Nobody is left with a dialog to close.
        if (check.look().sheet) |sheet| tell(sheet, objc.selector("cancel:"));
        check.sleep(500);
    };
    const pool: objc.Pool = .start();
    defer pool.end();
    send(void, check.look().window, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        objc.selector("performClose:"), @as(Id, null), objc.bool_of(false),
    });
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
        .entities = &.{.of(Page, 1)},
        .sources = .{ .desktop = .{ .name = "gpuzi dialogs" } },
    });
    defer ui.deinit(init.gpa);
    const page = try ui.create(Page, .{});
    ui.show(page);
    var check: Check = .{
        .ui = &ui,
        .page = page,
        .io = init.io,
        .gpa = init.gpa,
    };
    the_check = &check;
    the_folder = words[1];
    _ = objc.define("GpuziNoter", "NSObject", &.{
        .{ .name = "note:", .types = "v@:@", .function = @ptrCast(&note) },
        .{ .name = "accept:", .types = "v@:@", .function = @ptrCast(&accept) },
    });
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi dialogs",
        .app_id = "dev.gpuzi.dialogs",
        .size = .{ .width = 300, .height = 60 },
        .background = dark,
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
    std.debug.print("ok: it closed\n", .{});
}
