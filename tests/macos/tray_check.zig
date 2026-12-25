//! tray-check DIRECTORY
//!
//! A real icon in the bar of this Mac, and a real shortcut, of an app that starts without a window:
//! while another app has the focus the keys bring its small window, the red button puts it away, an
//! entry of the menu of the icon brings it back, and Quit ends it. Afterwards the icon is gone and
//! the keys are free. It all takes a few seconds and closes by itself.
//!
//! The focus stays where it was: what would take it is counted here and not done, and the check
//! fails if this app ever gets it. The keys are control, option, shift, command and F12 at once,
//! and they are only pressed when the system gave them to this app and already lets this program
//! press keys. It never asks for that. With the screen locked they would go to whoever asks for the
//! password, so they are not pressed either. Then it does the rest, and ends with an error, because
//! not everything was checked. It leaves nothing in the directory.

const std = @import("std");
const gpuzi = @import("gpuzi");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;

/// An event, or where it comes from.
const EventRef = *opaque {};
extern fn CGPreflightPostEventAccess() callconv(.c) bool;
extern fn CGEventSourceCreate(i32) callconv(.c) ?EventRef;
extern fn CGEventCreateKeyboardEvent(?EventRef, u16, bool) callconv(.c) ?EventRef;
extern fn CGEventSetFlags(EventRef, u64) callconv(.c) void;
extern fn CGEventPost(u32, EventRef) callconv(.c) void;
extern fn CFRelease(EventRef) callconv(.c) void;
extern fn CGSessionCopyCurrentDictionary() callconv(.c) Id;
const KeyId = extern struct { signature: u32, number: u32 };
extern fn GetEventDispatcherTarget() callconv(.c) *anyopaque;
extern fn RegisterEventHotKey(u32, u32, KeyId, *anyopaque, u32, *?*anyopaque) callconv(.c) i32;
extern fn UnregisterEventHotKey(*anyopaque) callconv(.c) i32;
extern fn class_replaceMethod(
    objc.Class,
    objc.Selector,
    *const anyopaque,
    [*:0]const u8,
) callconv(.c) ?*const anyopaque;

const wait_max_ms = 3_000;
const all_max_ms = 30_000;
const key_f12 = 111;
const dark: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };

const Entry = enum { show, sound };
const Global = enum { show };

/// A square with a hole.
const picture = blk: {
    var pixels: [36 * 36][4]u8 = @splat(.{ 0, 0, 0, 255 });
    for (12..24) |y| for (12..24) |x| {
        pixels[y * 36 + x] = @splat(0);
    };
    break :blk pixels;
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        is_in_tray: bool = false,
        presses: u32 = 0,
        choices: u32 = 0,
        quits: u32 = 0,
        keys: [32]u8 = @splat(0),
        keys_size: u32 = 0,
        is_refused: bool = false,
    } = .{},

    pub fn hear_tray(page: *Page, context: *Context, news: gpuzi.TrayNews) void {
        switch (news.what) {
            .shown => page.state.is_in_tray = true,
            .missing, .pressed => {},
            .chosen => {
                page.state.choices += 1;
                if (news.as(Entry).? == .show) context.raise_window(.main);
            },
        }
    }

    pub fn hear_shortcut(page: *Page, context: *Context, news: gpuzi.GlobalShortcutNews) void {
        switch (news.what) {
            .ready => {
                const keys = context.told();
                @memcpy(page.state.keys[0..keys.len], keys);
                page.state.keys_size = @intCast(keys.len);
            },
            .refused, .missing => page.state.is_refused = true,
            .pressed => {
                page.state.presses += 1;
                context.raise_window(.main);
            },
        }
    }

    pub fn close_asked(page: *Page, context: *Context) void {
        if (!context.is_quit_asked()) return context.hide_window(.main);
        page.state.quits += 1;
        context.close_window(.main);
    }

    pub fn describe(_: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.leaf(.{ .style = .{ .grow = 1 }, .fill = dark });
    }
};

const Seen = struct {
    page: @FieldType(Page, "state") = .{},
    is_visible: bool = false,
    is_active: bool = false,
    is_icon_visible: bool = false,
    icon_width: f64 = 0,
    window: Id = null,
};

const Check = struct {
    ui: *gpuzi.Ui,
    page: gpuzi.Entity(Page),
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    seen: Seen = .{},
    failure: ?anyerror = null,
    is_whole: bool = true,
    is_over: std.atomic.Value(bool) = .init(false),

    fn on_main(_: *Check, comptime name: [:0]const u8) void {
        const noter = send(Id, objc.class("GpuziNoter"), "new", .{});
        defer objc.release(noter);
        send(void, noter, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
            objc.selector(name), @as(Id, null), objc.bool_of(true),
        });
    }

    fn look(check: *Check) Seen {
        check.on_main("note:");
        check.mutex.lockUncancelable(check.io);
        defer check.mutex.unlock(check.io);
        return check.seen;
    }

    fn sleep(check: *Check, milliseconds: u32) void {
        // Nobody cancels it.
        check.io.sleep(.fromMilliseconds(milliseconds), .awake) catch {};
    }

    fn need(check: *Check, what: []const u8, is_so: *const fn (Seen) bool) !void {
        var waited: u32 = 0;
        while (waited < wait_max_ms) : (waited += 10) {
            const seen = check.look();
            if (seen.is_active) {
                std.debug.print("IT TOOK THE FOCUS, before: {s}\n", .{what});
                return error.TookTheFocus;
            }
            if (is_so(seen)) return std.debug.print("ok: {s}\n", .{what});
            check.sleep(10);
        }
        std.debug.print("NOT SEEN: {s}. {any}\n", .{ what, check.look() });
        return error.NotSeen;
    }
};

var the_check: ?*Check = null;
var the_raise_count: u32 = 0;

/// In the place of the one of AppKit, so that the person keeps writing where they were.
fn count_raise(_: Id, _: objc.Selector, _: objc.Bool) callconv(.c) void {
    the_raise_count += 1;
}

fn the_item(check: *Check) Id {
    return check.ui.inner.sources.desktop.?.tray.item;
}

/// In the thread of the app, whenever the script asks.
fn note(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const check = the_check.?;
    const pool: objc.Pool = .start();
    defer pool.end();
    check.mutex.lockUncancelable(check.io);
    defer check.mutex.unlock(check.io);
    const seen = &check.seen;
    seen.page = check.ui.read(check.page).?.state;
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    seen.is_active = objc.is_yes(send(objc.Bool, application, "isActive", .{}));
    seen.is_visible = objc.is_yes(send(objc.Bool, seen.window, "isVisible", .{}));
    const item = the_item(check) orelse return;
    seen.is_icon_visible = objc.is_yes(send(objc.Bool, item, "isVisible", .{}));
    const button = send(Id, item, "button", .{});
    seen.icon_width = send(objc.Rect, button, "frame", .{}).size.width;
}

fn choose_show(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const menu = send(Id, the_item(the_check.?), "menu", .{});
    send(void, menu, "performActionForItemAtIndex:", .{@as(isize, 0)});
}

fn close_window(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    send(void, the_check.?.seen.window, "performClose:", .{@as(Id, null)});
}

fn quit(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    send(void, application, "terminate:", .{@as(Id, null)});
}

/// Why the keys cannot be pressed now. Null when they can.
fn why_not() ?[]const u8 {
    if (!CGPreflightPostEventAccess()) return "macOS does not allow it";
    const session = CGSessionCopyCurrentDictionary() orelse return "nobody is in the session";
    defer objc.release(session);
    const locked = send(Id, session, "objectForKey:", .{objc.string("CGSSessionScreenIsLocked")});
    const is_locked = objc.is_yes(send(objc.Bool, locked, "boolValue", .{}));
    return if (is_locked) "the screen is locked" else null;
}

fn press_keys() void {
    // With a state of its own, so that nothing stays held for the person.
    const private = -1;
    const source = CGEventSourceCreate(private) orelse return;
    defer CFRelease(source);
    // Command, shift, control and option, and that it is a key of functions.
    const flags: u64 = 1 << 20 | 1 << 17 | 1 << 18 | 1 << 19 | 1 << 23;
    for ([_]bool{ true, false }) |is_down| {
        const event = CGEventCreateKeyboardEvent(source, key_f12, is_down) orelse return;
        defer CFRelease(event);
        CGEventSetFlags(event, flags);
        CGEventPost(0, event);
    }
}

fn script(check: *Check) !void {
    const pool: objc.Pool = .start();
    defer pool.end();
    try check.need("the icon is in the bar, and there is no window", struct {
        fn is_so(seen: Seen) bool {
            const has_icon = seen.is_icon_visible and seen.icon_width > 0;
            return seen.page.is_in_tray and has_icon and !seen.is_visible;
        }
    }.is_so);
    try check.need("the system answered about the keys", struct {
        fn is_so(seen: Seen) bool {
            return seen.page.keys_size > 0 or seen.page.is_refused;
        }
    }.is_so);
    const answered = check.look().page;
    std.debug.print("the keys: \"{s}\"\n", .{answered.keys[0..answered.keys_size]});
    if (answered.is_refused) return error.KeysTaken;
    // Long enough for a first frame that would show the window.
    check.sleep(300);
    if (check.look().is_visible) return error.StartedWithAWindow;
    if (why_not()) |why| {
        std.debug.print("NOT CHECKED: the keys were not pressed, because {s}\n", .{why});
        check.is_whole = false;
    } else {
        press_keys();
        try check.need("the keys are heard while another app has the focus", struct {
            fn is_so(seen: Seen) bool {
                return seen.page.presses == 1 and seen.is_visible and the_raise_count == 1;
            }
        }.is_so);
        check.on_main("closeWindow:");
        try check.need("closing the window leaves the app in the bar", struct {
            fn is_so(seen: Seen) bool {
                return !seen.is_visible and seen.is_icon_visible;
            }
        }.is_so);
    }
    check.on_main("chooseShow:");
    try check.need("an entry of the menu brings the window back", struct {
        fn is_so(seen: Seen) bool {
            return seen.page.choices == 1 and seen.is_visible;
        }
    }.is_so);
    check.on_main("closeWindow:");
    try check.need("it goes away again", struct {
        fn is_so(seen: Seen) bool {
            return !seen.is_visible;
        }
    }.is_so);
    check.on_main("quit:");
    var waited: u32 = 0;
    while (waited < wait_max_ms) : (waited += 10) {
        if (check.is_over.load(.acquire)) return;
        check.sleep(10);
    }
    std.debug.print("NOT SEEN: Quit ends an app without a window\n", .{});
    return error.NotSeen;
}

fn run_script(check: *Check) void {
    script(check) catch |failure| {
        check.failure = failure;
    };
    if (check.failure != null) check.on_main("quit:");
}

/// The icon never stays, not even when the app hangs: the system takes it away with the program.
fn watch(check: *Check) void {
    var waited: u32 = 0;
    while (waited < all_max_ms) : (waited += 50) {
        if (check.is_over.load(.acquire)) return;
        check.sleep(50);
    }
    std.debug.print("the app did not end\n", .{});
    std.process.exit(2);
}

/// Once the app is gone. The one who asks here gives them back at once.
fn expect_free_keys() !void {
    const held = 1 << 8 | 1 << 9 | 1 << 11 | 1 << 12;
    const alone = 1;
    var taken: ?*anyopaque = null;
    const id: KeyId = .{ .signature = std.mem.readInt(u32, "chck", .big), .number = 1 };
    const target = GetEventDispatcherTarget();
    if (RegisterEventHotKey(key_f12, held, id, target, alone, &taken) != 0) return error.KeysKept;
    if (UnregisterEventHotKey(taken.?) != 0) return error.KeysKept;
    std.debug.print("ok: the keys are free again\n", .{});
}

/// Whether everything was checked. The icon and the keys go when it returns.
fn use(init: std.process.Init) !bool {
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .sources = .{ .desktop = .{
            .name = "gpuzi tray",
            .tray = .{},
            .global_shortcuts = 1,
        } },
    });
    defer ui.deinit(init.gpa);
    const page = try ui.create(Page, .{});
    ui.show(page);
    ui.hear_close(.main, page.on(.close_asked));
    ui.hide_window(.main);
    try ui.show_tray(.{
        .title = "gpuzi check",
        .picture = .{ .side = 36, .bytes = std.mem.sliceAsBytes(&picture) },
        .is_symbol = true,
        .menu = &.{ .of("Show", Entry.show), .line, .of("Sound", Entry.sound) },
    }, page.on(.hear_tray));
    try ui.ask_global_shortcuts(&.{
        .of("Show the window", Global.show, "ctrl+alt+shift+super+f12"),
    }, page.on(.hear_shortcut));
    var check: Check = .{ .ui = &ui, .page = page, .io = init.io };
    the_check = &check;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi tray",
        .app_id = "dev.gpuzi.tray",
        .size = .{ .width = 160, .height = 100 },
        .background = dark,
        .mac = .{ .in_dock = false },
    }, ui.view());
    {
        const pool: objc.Pool = .start();
        defer pool.end();
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
        const windows = send(Id, application, "windows", .{});
        check.seen.window = send(Id, windows, "firstObject", .{});
    }
    const watching = try std.Thread.spawn(.{}, watch, .{&check});
    const using = try std.Thread.spawn(.{}, run_script, .{&check});
    const result = app.run();
    check.is_over.store(true, .release);
    using.join();
    watching.join();
    app.deinit();
    try result;
    if (check.failure) |failure| return failure;
    if (ui.read(page).?.state.quits != 1) return error.EndedOtherwise;
    std.debug.print("ok: Quit ended an app without a window\n", .{});
    return check.is_whole;
}

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    if (words.len != 2) return error.WrongArguments;
    _ = objc.define("GpuziNoter", "NSObject", &.{
        .{ .name = "note:", .types = "v@:@", .function = @ptrCast(&note) },
        .{ .name = "chooseShow:", .types = "v@:@", .function = @ptrCast(&choose_show) },
        .{ .name = "closeWindow:", .types = "v@:@", .function = @ptrCast(&close_window) },
        .{ .name = "quit:", .types = "v@:@", .function = @ptrCast(&quit) },
    });
    for ([_]objc.Selector{
        objc.selector("activateIgnoringOtherApps:"),
        objc.selector("activate"),
    }) |each| {
        _ = class_replaceMethod(objc.class("NSApplication"), each, @ptrCast(&count_raise), "v@:B");
    }
    const is_whole = try use(init);
    try expect_free_keys();
    if (!is_whole) return error.NotAllWasChecked;
}
