//! text-check
//!
//! Writes in a field in a real window of this Mac, with keys that go all the way through AppKit and
//! its input methods. The events are made here and go only to this program. The window closes by
//! itself after a few seconds.
//!
//! It takes the focus, as `window-check` does: leave the Mac alone for those seconds. It reads the
//! keyboard layout that the person has and never changes it, so what only another one has is said
//! to be not tried.

const std = @import("std");
const gpuzi = @import("gpuzi");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;

const CgEvent = *const opaque {};
extern fn CGEventCreateKeyboardEvent(?*const anyopaque, u16, bool) callconv(.c) ?CgEvent;
extern fn CGEventSetFlags(CgEvent, u64) callconv(.c) void;
extern fn CFRelease(CgEvent) callconv(.c) void;

const wait_max_ms = 3_000;
const all_max_ms = 30_000;
const shift_held: u64 = 1 << 17;
const option_held: u64 = 1 << 19;
const command_held: u64 = 1 << 20;
const dark: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const light: gpuzi.Color = .{ .red = 239, .green = 241, .blue = 245 };

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { field: gpuzi.Entity(gpuzi.TextField) },

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1, .padding = .all(24) }, .fill = dark });
        try builder.leaf(.{ .view = page.state.field.view() });
        builder.close();
    }
};

const Seen = struct {
    frames: u32 = 0,
    text: [64]u8 = undefined,
    text_size: u32 = 0,
    selected_size: u32 = 0,
    is_composing: bool = false,
    is_key: bool = false,
    window: Id = null,
    number: isize = 0,
};

const Check = struct {
    ui: *gpuzi.Ui,
    field: gpuzi.Entity(gpuzi.TextField),
    io: std.Io,
    gpa: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    seen: Seen = .{},
    failure: ?anyerror = null,
    is_over: std.atomic.Value(bool) = .init(false),

    fn look(check: *Check) Seen {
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
            if (is_so(check.look())) return std.debug.print("ok: {s}\n", .{what});
            check.sleep(10);
        }
        const seen = check.look();
        std.debug.print("NOT SEEN: {s}. \"{s}\", {d} selected, composing {}, key window {}\n", .{
            what,              seen.text[0..seen.text_size], seen.selected_size,
            seen.is_composing, seen.is_key,
        });
        return error.NotSeen;
    }
};

var the_check: ?*Check = null;

/// In the thread of the app, after each frame.
fn on_frame(_: gpuzi.Times) void {
    const check = the_check.?;
    const pool: objc.Pool = .start();
    defer pool.end();
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    const window = send(Id, send(Id, application, "windows", .{}), "firstObject", .{});
    const view = send(Id, window, "contentView", .{});
    const field = check.ui.read(check.field).?;
    check.mutex.lockUncancelable(check.io);
    defer check.mutex.unlock(check.io);
    const seen = &check.seen;
    seen.frames += 1;
    const text = field.text();
    seen.text_size = @intCast(@min(text.len, seen.text.len));
    @memcpy(seen.text[0..seen.text_size], text[0..seen.text_size]);
    seen.selected_size = @intCast(field.data.editor.selected().len);
    seen.is_composing = objc.is_yes(send(objc.Bool, view, "hasMarkedText", .{}));
    seen.is_key = objc.is_yes(send(objc.Bool, window, "isKeyWindow", .{}));
    seen.window = window;
    seen.number = send(isize, window, "windowNumber", .{});
}

/// Made by Quartz, which finds its letters in the layout as for a real key. It is not posted to the
/// system: it goes straight to the window of this program.
fn press(check: *Check, code: u16, flags: u64) !void {
    const seen = check.look();
    for ([_]bool{ true, false }) |is_down| {
        const event = CGEventCreateKeyboardEvent(null, code, is_down) orelse return error.NoEvent;
        defer CFRelease(event);
        CGEventSetFlags(event, flags);
        const key = send(Id, objc.class("NSEvent"), "eventWithCGEvent:", .{event});
        send(void, seen.window, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
            objc.selector("sendEvent:"), key, objc.bool_of(false),
        });
    }
}

/// In units of UTF-16, as the system says it.
const Range = extern struct { location: u64, length: u64 };
const no_range: Range = .{ .location = std.math.maxInt(i64), .length = 0 };
const family = "👨\u{200d}👩\u{200d}👧";

fn write_in_view(_: Id, _: objc.Selector, view: Id) callconv(.c) void {
    send(void, view, "insertText:replacementRange:", .{ objc.string(family), no_range });
}

/// As the panel of emoji does, which is another program: the text comes from the run loop, without
/// a key and without any event that ends the wait.
fn write_without_key(check: *Check) void {
    const panel_class = objc.define("GpuziCheckPanel", "NSObject", &.{
        .{ .name = "write:", .types = "v@:@", .function = @ptrCast(&write_in_view) },
    });
    const panel = send(Id, send(Id, panel_class, "alloc", .{}), "init", .{});
    defer objc.release(panel);
    const view = send(Id, check.look().window, "contentView", .{});
    // It keeps both until it ran.
    send(void, panel, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        objc.selector("write:"), view, objc.bool_of(false),
    });
}

const key_a = 0;
const key_e = 14;
const key_space = 49;
const key_backspace = 51;
const key_left = 123;
const key_right = 124;

fn script(check: *Check) !void {
    const pool: objc.Pool = .start();
    defer pool.end();
    try check.need("the focus", struct {
        fn is_so(seen: Seen) bool {
            return seen.frames > 0 and seen.is_key;
        }
    }.is_so);
    try press(check, key_a, 0);
    try press(check, key_space, 0);
    try press(check, key_a, 0);
    try press(check, key_a, 0);
    try check.need("four keys write four letters, once each", struct {
        fn is_so(seen: Seen) bool {
            return seen.text_size == 4;
        }
    }.is_so);
    try press(check, key_left, option_held | shift_held);
    try check.need("option, shift and an arrow select a word", struct {
        fn is_so(seen: Seen) bool {
            return seen.selected_size == 2;
        }
    }.is_so);
    try press(check, key_left, command_held | shift_held);
    try check.need("command, shift and an arrow select up to the start", struct {
        fn is_so(seen: Seen) bool {
            return seen.selected_size == 4;
        }
    }.is_so);
    // To the end again, and then all of the line goes away at once.
    try press(check, key_right, 0);
    try press(check, key_backspace, command_held);
    try check.need("command and backspace delete the line", is_empty);
    // Until nothing else is going on.
    check.sleep(500);
    write_without_key(check);
    try check.need("an emoji of a family that comes without a key is seen, and is whole", struct {
        fn is_so(seen: Seen) bool {
            return std.mem.eql(u8, seen.text[0..seen.text_size], family);
        }
    }.is_so);
    try press(check, key_backspace, command_held);
    try check.need("it goes away too", is_empty);
    try try_dead_key(check);
}

fn is_empty(seen: Seen) bool {
    return seen.text_size == 0;
}

/// Option and E is the accent in the layouts of Apple for English and for others, but not in all.
fn try_dead_key(check: *Check) !void {
    try press(check, key_e, option_held);
    check.sleep(300);
    if (!check.look().is_composing) {
        return std.debug.print("not tried: option and E is no dead key in this layout\n", .{});
    }
    try check.need("an accent waits for its letter, and is not written yet", struct {
        fn is_so(seen: Seen) bool {
            return seen.is_composing and seen.text_size == 0;
        }
    }.is_so);
    try press(check, key_a, 0);
    try check.need("the accent and the letter are one", struct {
        fn is_so(seen: Seen) bool {
            const text = seen.text[0..seen.text_size];
            return !seen.is_composing and std.mem.eql(u8, text, "á");
        }
    }.is_so);
}

fn run_script(check: *Check) void {
    script(check) catch |failure| {
        check.failure = failure;
    };
    ask_to_quit(check) catch |failure| {
        check.failure = failure;
    };
}

/// From another program, as the Dock does and the end of the session, whatever happened before.
fn ask_to_quit(check: *Check) !void {
    var room: [256]u8 = undefined;
    const said = try std.fmt.bufPrint(&room, "ObjC.import('AppKit'); $.NSRunningApplication." ++
        "runningApplicationWithProcessIdentifier({d}).terminate", .{std.c.getpid()});
    const made = try std.process.run(check.gpa, check.io, .{
        .argv = &.{ "/usr/bin/osascript", "-l", "JavaScript", "-e", said },
    });
    defer check.gpa.free(made.stdout);
    defer check.gpa.free(made.stderr);
    if (!std.mem.startsWith(u8, made.stdout, "true")) return error.NobodyAsked;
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
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = &.{ .of(Page, 1), .of(gpuzi.TextField, 1) },
    });
    defer ui.deinit(init.gpa);
    var made: gpuzi.TextField = try .init(init.gpa, .{
        .text = .{ .size = 24, .color = light },
        .caret_color = light,
    });
    const field = ui.create(gpuzi.TextField, made) catch |failure| {
        made.deinit();
        return failure;
    };
    ui.show(try ui.create(Page, .{ .state = .{ .field = field } }));
    ui.ask_focus(field, gpuzi.TextField.key);
    var check: Check = .{ .ui = &ui, .field = field, .io = init.io, .gpa = init.gpa };
    the_check = &check;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi text",
        .app_id = "dev.gpuzi.text",
        .size = .{ .width = 480, .height = 160 },
        .background = dark,
        .on_frame = &on_frame,
    }, ui.view());
    const watching = try std.Thread.spawn(.{}, watch, .{&check});
    const using = try std.Thread.spawn(.{}, run_script, .{&check});
    const result = app.run();
    app.deinit();
    check.is_over.store(true, .release);
    using.join();
    watching.join();
    try result;
    if (check.failure) |failure| return failure;
    const over = "ok: another program ended it, and it got here. {d} frames\n";
    std.debug.print(over, .{check.seen.frames});
}
