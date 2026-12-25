//! window-check DIRECTORY
//!
//! Uses the example of `examples/basket.zig` in a real window of this Mac, as a person would: it
//! clicks, turns the wheel, presses keys, changes the size and closes. The events are made here and
//! go only to this program, so the pointer of whoever uses the Mac does not move. Each step waits
//! until a frame shows what it should. The window closes by itself after a few seconds.
//!
//! It takes the focus. Whoever goes to another window meanwhile takes it back, and then a click
//! does nothing and the check fails: leave the Mac alone for those seconds.
//!
//! It leaves pictures of its own window in the directory, when macOS already allows it. It never
//! asks for that permission.

const std = @import("std");
const basket_view = @import("basket_view");
const gpuzi = @import("gpuzi");
const stdx = @import("stdx");
const Id = objc.Id;
const objc = stdx.objc;
const send = objc.send;

const wait_max_ms = 3_000;
const all_max_ms = 30_000;
const command_held: usize = 1 << 20;

const CgEvent = *const opaque {};
const CgPoint = objc.Point;
extern fn CGPreflightScreenCaptureAccess() callconv(.c) bool;
extern fn CGEventCreateScrollWheelEvent2(
    ?*const anyopaque,
    u32,
    u32,
    i32,
    i32,
    i32,
) callconv(.c) ?CgEvent;
extern fn CGEventSetLocation(CgEvent, CgPoint) callconv(.c) void;
extern fn CFRelease(CgEvent) callconv(.c) void;

/// What the last frame showed. Written by the thread of the app after each one.
const Seen = struct {
    frames: u32 = 0,
    count: u32 = 0,
    last: ?u32 = null,
    more: gpuzi.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    shelf: gpuzi.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    /// The first row that is whole in the shelf, with its number.
    row: gpuzi.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    row_number: ?u32 = null,
    content: objc.Size = undefined,
    scale: f64 = 0,
    drawable: objc.Size = undefined,
    number: isize = 0,
    window: Id = null,
    is_key: bool = false,
};

const Check = struct {
    ui: *gpuzi.Ui,
    basket: gpuzi.Entity(basket_view.Basket),
    io: std.Io,
    gpa: std.mem.Allocator,
    directory: []const u8,
    mutex: std.Io.Mutex = .init,
    seen: Seen = .{},
    /// Of the content, asked for by the script and done by the thread of the app.
    size_asked: ?objc.Size = null,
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

    /// Waits until the window has had one size for a while. A program that puts the windows of the
    /// person in their places may change it after it opens, and a click would miss.
    fn rest(check: *Check) !void {
        const rest_ms = 500;
        var size = check.look().content;
        var rested: u32 = 0;
        var waited: u32 = 0;
        while (waited < wait_max_ms) : (waited += 10) {
            if (rested >= rest_ms) return;
            check.sleep(10);
            const now = check.look().content;
            rested = if (std.meta.eql(now, size)) rested + 10 else 0;
            size = now;
        }
        return error.SizeNeverRests;
    }

    /// Waits until a frame shows it.
    fn need(
        check: *Check,
        what: []const u8,
        wanted: anytype,
        is_so: fn (Seen, @TypeOf(wanted)) bool,
    ) !void {
        var waited: u32 = 0;
        while (waited < wait_max_ms) : (waited += 10) {
            if (is_so(check.look(), wanted)) {
                return std.debug.print("ok: {s}\n", .{what});
            }
            check.sleep(10);
        }
        const seen = check.look();
        std.debug.print("NOT SEEN: {s}. count {d}, last {?d}, first row {?d}, key window {}\n", .{
            what, seen.count, seen.last, seen.row_number, seen.is_key,
        });
        return error.NotSeen;
    }

    fn picture(check: *Check, name: []const u8) !void {
        if (!CGPreflightScreenCaptureAccess()) {
            return std.debug.print("no picture: macOS does not allow it\n", .{});
        }
        var number: [32]u8 = undefined;
        var place: [1_024]u8 = undefined;
        const which = try std.fmt.bufPrint(&number, "-l{d}", .{check.look().number});
        const path = try std.fmt.bufPrint(&place, "{s}/{s}.png", .{ check.directory, name });
        const made = try std.process.run(check.gpa, check.io, .{
            .argv = &.{ "/usr/sbin/screencapture", "-x", "-o", which, path },
        });
        check.gpa.free(made.stdout);
        check.gpa.free(made.stderr);
        if (made.term != .exited or made.term.exited != 0) return error.NoPicture;
    }
};

var the_check: ?*Check = null;

/// In the thread of the app, after each frame.
fn on_frame(_: gpuzi.Times) void {
    const check = the_check.?;
    const pool: objc.Pool = .start();
    defer pool.end();
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    const windows = send(Id, application, "windows", .{});
    const window = send(Id, windows, "firstObject", .{});
    const view = send(Id, window, "contentView", .{});
    const basket = check.ui.read(check.basket).?;
    check.mutex.lockUncancelable(check.io);
    defer check.mutex.unlock(check.io);
    const seen = &check.seen;
    seen.frames += 1;
    seen.count = basket.state.count;
    seen.last = basket.state.last;
    seen.window = window;
    seen.number = send(isize, window, "windowNumber", .{});
    seen.content = send(objc.Rect, view, "bounds", .{}).size;
    seen.scale = send(f64, window, "backingScaleFactor", .{});
    seen.drawable = send(objc.Size, send(Id, view, "layer", .{}), "drawableSize", .{});
    seen.is_key = objc.is_yes(send(objc.Bool, window, "isKeyWindow", .{}));
    note_places(check.ui, seen);
    if (check.size_asked) |size| {
        check.size_asked = null;
        send(void, window, "setContentSize:", .{size});
    }
}

/// Goes through the window as a screen reader does.
fn note_places(ui: *gpuzi.Ui, seen: *Seen) void {
    const reading = ui.reading(.main) orelse return;
    var waiting: [1_024]@TypeOf(reading.window()) = undefined;
    waiting[0] = reading.window();
    var count: u32 = 1;
    seen.row_number = null;
    // The shelf is found before the rows that are in it.
    while (count > 0) {
        count -= 1;
        const thing = waiting[count];
        var room: [128]u8 = undefined;
        const name = reading.name(thing, &room);
        if (std.mem.eql(u8, name, "One more")) seen.more = reading.bounds(thing);
        if (std.mem.eql(u8, name, "Shelf")) seen.shelf = reading.bounds(thing);
        if (row_of(name)) |number| note_row(seen, number, reading.bounds(thing));
        var inside = reading.children(thing);
        while (inside.next()) |child| {
            waiting[count] = child;
            count += 1;
        }
    }
}

/// Some rows are described though they are above the shelf, where nobody can click them.
fn note_row(seen: *Seen, number: u32, bounds: gpuzi.Rect) void {
    if (bounds.y < seen.shelf.y) return;
    if (seen.row_number) |first| if (number >= first) return;
    seen.row_number = number;
    seen.row = bounds;
}

/// "Bread 14" is the row 14. What is not a row has no number at its end, or starts otherwise.
fn row_of(name: []const u8) ?u32 {
    if (std.mem.startsWith(u8, name, "The last one")) return null;
    const space = std.mem.indexOfScalar(u8, name, ' ') orelse return null;
    return std.fmt.parseInt(u32, name[space + 1 ..], 10) catch null;
}

fn post(event: Id) void {
    const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
    send(void, application, "postEvent:atStart:", .{ event, objc.bool_of(false) });
}

/// At a place of the content, in units from its first corner.
fn click(check: *Check, at: gpuzi.Rect) void {
    const seen = check.look();
    const place: objc.Point = .{
        .x = at.x + at.width / 2,
        .y = seen.content.height - (at.y + at.height / 2),
    };
    const down: usize = 1;
    const up: usize = 2;
    for ([_]usize{ down, up }) |kind| {
        post(send(
            Id,
            objc.class("NSEvent"),
            "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "eventNumber:clickCount:pressure:",
            .{
                kind,        place,         @as(usize, 0), @as(f64, 0),
                seen.number, @as(Id, null), @as(isize, 0), @as(isize, 1),
                @as(f32, 1),
            },
        ));
    }
}

fn press(check: *Check, code: c_ushort, characters: []const u8, flags: usize) void {
    const text = objc.text_of(characters);
    const down: usize = 10;
    const up: usize = 11;
    for ([_]usize{ down, up }) |kind| {
        post(send(
            Id,
            objc.class("NSEvent"),
            "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "characters:charactersIgnoringModifiers:isARepeat:keyCode:",
            .{
                kind,                @as(objc.Point, .{ .x = 0, .y = 0 }),
                flags,               @as(f64, 0),
                check.look().number, @as(Id, null),
                text,                text,
                objc.bool_of(false), code,
            },
        ));
    }
}

/// AppKit finds the window of a wheel by where the real pointer is, and that one stays where the
/// person has it. So the event goes straight to the window, with a place that is already of it:
/// Quartz counts from the top of the main screen, and AppKit from its bottom.
fn turn_wheel(check: *Check, distance: i32) !void {
    const pixels: u32 = 0;
    const event = CGEventCreateScrollWheelEvent2(null, pixels, 1, distance, 0, 0) orelse
        return error.NoEvent;
    defer CFRelease(event);
    const seen = check.look();
    const screens = send(Id, objc.class("NSScreen"), "screens", .{});
    const main_screen = send(Id, screens, "firstObject", .{});
    const screen_height = send(objc.Rect, main_screen, "frame", .{}).size.height;
    const place_y = seen.content.height - (seen.row.y + 60);
    CGEventSetLocation(event, .{ .x = seen.row.x + 60, .y = screen_height - place_y });
    const turned = send(Id, objc.class("NSEvent"), "eventWithCGEvent:", .{event});
    send(void, seen.window, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        objc.selector("sendEvent:"), turned, objc.bool_of(false),
    });
}

fn script(check: *Check) !void {
    const pool: objc.Pool = .start();
    defer pool.end();
    try check.need("the first frame", {}, struct {
        fn is_so(seen: Seen, _: void) bool {
            return seen.frames > 0 and seen.more.width > 0;
        }
    }.is_so);
    try check.need("as many pixels as the screen has", {}, struct {
        fn is_so(seen: Seen, _: void) bool {
            return seen.scale >= 1 and seen.drawable.width == seen.content.width * seen.scale and
                seen.drawable.height == seen.content.height * seen.scale;
        }
    }.is_so);
    std.debug.print("scale {d}\n", .{check.look().scale});
    // Before it, a click only brings the window to the front.
    try check.need("the focus", {}, struct {
        fn is_so(seen: Seen, _: void) bool {
            return seen.is_key;
        }
    }.is_so);
    try check.rest();
    try check.picture("first");
    click(check, check.look().more);
    try check.need("a click on a button", @as(u32, 1), counts);
    click(check, check.look().row);
    try check.need("a click on a row", @as(u32, 2), counts);
    try turn_wheel(check, -720);
    try check.need("the wheel moves the list", @as(u32, 10), struct {
        fn is_so(seen: Seen, least: u32) bool {
            return (seen.row_number orelse 0) >= least;
        }
    }.is_so);
    click(check, check.look().row);
    try check.need("a click on a row that was far", @as(u32, 3), counts);
    try check.picture("used");
    try check_keys(check);
    try check_size(check);
    try check.picture("larger");
}

fn counts(seen: Seen, wanted: u32) bool {
    return seen.count == wanted;
}

fn check_keys(check: *Check) !void {
    const start = check.look().count;
    press(check, 126, "\u{f700}", 0);
    try check.need("the key up", start + 1, counts);
    press(check, 125, "\u{f701}", 0);
    try check.need("the key down", start, counts);
    press(check, 51, "\x7f", command_held);
    try check.need("command and backspace", @as(u32, 0), counts);
    // Again: the first one has to have gone up, though AppKit does not say so with command.
    press(check, 126, "\u{f700}", 0);
    try check.need("one more", @as(u32, 1), counts);
    press(check, 51, "\x7f", command_held);
    try check.need("command and backspace once more", @as(u32, 0), counts);
}

fn check_size(check: *Check) !void {
    const wanted: objc.Size = .{ .width = 640, .height = 700 };
    {
        check.mutex.lockUncancelable(check.io);
        defer check.mutex.unlock(check.io);
        check.size_asked = wanted;
    }
    // Something has to be drawn for the app to look at what is asked.
    press(check, 126, "\u{f700}", 0);
    try check.need("another size", wanted, struct {
        fn is_so(seen: Seen, size: objc.Size) bool {
            return seen.content.width == size.width and
                seen.drawable.width == size.width * seen.scale and
                seen.drawable.height == size.height * seen.scale;
        }
    }.is_so);
    check.sleep(200);
}

fn run_script(check: *Check) void {
    script(check) catch |failure| {
        check.failure = failure;
    };
    // The red button, whatever happened.
    const pool: objc.Pool = .start();
    defer pool.end();
    const window = check.look().window;
    send(void, window, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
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
    var ui: gpuzi.Ui = try .init(init.gpa, basket_view.options);
    defer ui.deinit(init.gpa);
    const basket = try basket_view.prepare(&ui);
    var check: Check = .{
        .ui = &ui,
        .basket = basket,
        .io = init.io,
        .gpa = init.gpa,
        .directory = words[1],
    };
    the_check = &check;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi basket",
        .app_id = "dev.gpuzi.basket",
        .size = .{ .width = 480, .height = 560 },
        .size_min = .{ .width = 320, .height = 360 },
        .background = basket_view.background,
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
    std.debug.print("ok: it closed, after {d} frames\n", .{check.seen.frames});
    if (check.failure) |failure| return failure;
}
