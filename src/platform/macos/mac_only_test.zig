//! What only a Mac has: links that the system gives, what a window says of its document, the place
//! of its three buttons and tabs. No window is shown.

const std = @import("std");
const stdx = @import("stdx");
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacWindow = @import("window.zig").MacWindow;
const Surface = @import("surface.zig").Surface;
const cf = @import("core_foundation.zig");
const platform_input = @import("../input.zig");
const objc = stdx.objc;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const Case = struct {
    pool: objc.Pool,
    queue: EventQueue,
    window: MacWindow,

    fn init(case: *Case, options: stdx.MacOptions) !void {
        const allocator = std.testing.allocator;
        case.pool = .start();
        errdefer case.pool.end();
        case.queue = try .init(allocator, 64);
        errdefer case.queue.deinit(allocator);
        case.queue.want(.{ .desktop = true });
        case.window = .{
            .application = send(Id, objc.class("NSApplication"), "sharedApplication", .{}),
            .queue = &case.queue,
            .input_method = .{ .queue = &case.queue },
            .options = options,
        };
        try case.window.open(.main, .{
            .title = "test",
            .app_id = "org.example.test",
            .size = .{ .width = 300, .height = 200 },
            .title_bar = .app,
        });
        while (case.queue.pop()) |_| {}
    }

    fn deinit(case: *Case) void {
        case.surface().deinit();
        case.queue.deinit(std.testing.allocator);
        case.pool.end();
    }

    fn surface(case: *Case) *Surface {
        return &case.window.surfaces[0].?;
    }
};

test "mac only: links that arrive before the first wait are told in it" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const delegate = @import("window.zig").create_delegate(&case.window);
    defer objc.release(delegate);
    defer objc.set_owner(delegate, null);
    const urls = objc.new("NSMutableArray");
    defer objc.release(urls);
    for ([_][:0]const u8{ "notes://one", "file:///tmp/a%20b" }) |link| {
        const url = send(Id, objc.class("NSURL"), "URLWithString:", .{objc.text_of(link)});
        send(void, urls, "addObject:", .{url});
    }
    send(void, delegate, "application:openURLs:", .{ case.window.application, urls });
    case.window.around.around.deliver(1, &case.queue);
    const links = case.queue.pop().?.event.desktop.links;
    try std.testing.expectEqualStrings("notes://one\x00file:///tmp/a%20b\x00", links);
}

test "mac only: a window that opened gets its first frame before any event" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    // It ends without waiting, and only the next one takes what the system has.
    try expect(!case.window.has_waited);
    const before = std.Io.Clock.awake.now(std.testing.io);
    try case.window.wait(.{ .timeout_ms = 60_000 });
    const passed = before.durationTo(std.Io.Clock.awake.now(std.testing.io));
    try expect(passed.toMilliseconds() < 30_000);
    try expect(case.window.has_waited);
}

test "mac only: a window says whether it is saved, and how it looks" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const object = case.surface().object;
    case.window.control(.main, .{ .edited = true });
    try expect(objc.is_yes(send(objc.Bool, object, "isDocumentEdited", .{})));
    case.window.control(.main, .{ .edited = false });
    try expect(!objc.is_yes(send(objc.Bool, object, "isDocumentEdited", .{})));
    case.window.control(.main, .{ .system_scheme = .dark });
    const looks = send(Id, object, "appearance", .{});
    const name = objc.bytes_of(send(Id, looks, "name", .{}));
    try std.testing.expectEqualStrings("NSAppearanceNameDarkAqua", name);
    case.window.control(.main, .{ .system_scheme = .unknown });
    try expect_equal(null, send(Id, object, "appearance", .{}));
}

test "mac only: the three buttons go where the app says, and stay there with another size" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    case.window.control(.main, .{ .system_buttons = .{ 20, 16 } });
    for ([_]objc.Size{
        .{ .width = 300, .height = 200 },
        .{ .width = 640, .height = 480 },
    }) |size| {
        send(void, case.surface().object, "setContentSize:", .{size});
        const first = case.surface().frame_of_button(0).?;
        const last = case.surface().frame_of_button(2).?;
        try expect_equal(20, first.origin.x);
        try expect_equal(16, first.origin.y);
        try expect_equal(16, last.origin.y);
        try expect(last.origin.x > first.origin.x + first.size.width);
        const room = case.surface().geometry().state.system_buttons;
        try expect_equal(32 + first.size.height, @as(f64, @floatFromInt(room.height)));
    }
}

test "mac only: windows are tabs of one only in an app that says so" {
    const never: isize = 2;
    for ([_]bool{ true, false }) |tabs| {
        var case: Case = undefined;
        try case.init(.{ .tabs = tabs });
        defer case.deinit();
        const mode = send(isize, case.surface().object, "tabbingMode", .{});
        try expect_equal(!tabs, mode == never);
    }
}

test "mac only: what was looked for is in a board of its own" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const allocator = std.testing.allocator;
    var memory: @import("../clipboard.zig").ClipboardMemory = try .init(allocator, .{
        .text_bytes_max = 64,
    });
    defer memory.deinit(allocator);
    // What the person copied and looked for is left as it is.
    const boards = objc.class("NSPasteboard");
    const copied = send(Id, boards, "pasteboardWithUniqueName", .{});
    defer send(void, copied, "releaseGlobally", .{});
    const searched = send(Id, boards, "pasteboardWithUniqueName", .{});
    defer send(void, searched, "releaseGlobally", .{});
    var clipboard: @import("clipboard.zig").MacClipboard = .{
        .queue = &case.queue,
        .memory = &memory,
        .pasteboard = copied,
        .search_board = searched,
    };
    const access = clipboard.access();
    try access.write(.clipboard, "copied");
    try access.write(.search, "needle");
    try expect(access.read(.search));
    const answer = case.queue.pop().?.event.clipboard;
    try expect_equal(.search, answer.from);
    try std.testing.expectEqualStrings("needle", answer.result.text);
    try expect(access.read(.clipboard));
    try std.testing.expectEqualStrings("copied", case.queue.pop().?.event.clipboard.result.text);
}

test "mac only: what is behind a window is seen while it is open, and then it is not" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const surface = case.surface();
    const object = surface.object;
    for ([_]stdx.Backdrop{ .blurred, .blurred, .clear, .solid, .blurred, .solid }) |backdrop| {
        case.window.control(.main, .{ .backdrop = backdrop });
        const is_solid = backdrop == .solid;
        try expect_equal(is_solid, objc.is_yes(send(objc.Bool, object, "isOpaque", .{})));
        try expect_equal(is_solid, objc.is_yes(send(objc.Bool, surface.layer, "isOpaque", .{})));
        // Only what blurs has the view of the app inside of another one.
        const outer = send(Id, object, "contentView", .{});
        try expect_equal(backdrop != .blurred, outer == surface.view);
        try expect_equal(object, send(Id, surface.view, "window", .{}));
        try expect_equal(surface.view, send(Id, object, "firstResponder", .{}));
        const size = send(objc.Rect, surface.view, "bounds", .{}).size;
        try expect_equal(objc.Size{ .width = 300, .height = 200 }, size);
    }
}

test "mac only: a window goes to the middle of the screen that the app says" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const object = case.surface().object;
    const free = @import("surroundings.zig").MacSurroundings.free_area(0) orelse {
        return error.NoScreenToTryOn;
    };
    case.window.control(.main, .{ .display = 0 });
    const frame = send(objc.Rect, object, "frame", .{});
    const beside = frame.origin.x + frame.size.width / 2 - free.origin.x - free.size.width / 2;
    const above = frame.origin.y + frame.size.height / 2 - free.origin.y - free.size.height / 2;
    // The system puts it on whole points.
    try expect(@abs(beside) <= 1 and @abs(above) <= 1);
    // With no such screen it stays.
    case.window.control(.main, .{ .display = stdx.displays_max - 1 });
    try expect_equal(frame, send(objc.Rect, object, "frame", .{}));
}

test "mac only: a view of the system is where its element is, and cut where the element is" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const parent = case.surface().view;
    const view = objc.new("NSTextField");
    defer objc.release(view);
    var shown: stdx.NativeViewsShown = @splat(null);
    shown[2] = .{ .object = @ptrCast(view.?), .place = .{
        .bounds = .{ 20, 30, 100, 60 },
        .clip = .{ 0, 50, 300, 200 },
    } };
    for (0..2) |_| {
        case.window.place_native_views(.main, &shown);
        try expect_equal(case.surface().object, send(Id, view, "window", .{}));
        // From the top of the window, though the system counts from below.
        const no_view: Id = null;
        const bounds = send(objc.Rect, view, "bounds", .{});
        const whole = send(objc.Rect, view, "convertRect:toView:", .{ bounds, parent });
        try expect_equal(objc.Point{ .x = 20, .y = 30 }, whole.origin);
        try expect_equal(objc.Size{ .width = 100, .height = 60 }, whole.size);
        const holder = send(Id, view, "superview", .{});
        const seen = send(objc.Rect, holder, "frame", .{});
        try expect_equal(objc.Point{ .x = 20, .y = 50 }, seen.origin);
        try expect_equal(objc.Size{ .width = 100, .height = 40 }, seen.size);
        // A click there is of the view, and one beside it is of the app.
        const inside: objc.Point = .{ .x = 60, .y = 70 };
        const in_window = send(objc.Point, parent, "convertPoint:toView:", .{ inside, no_view });
        const outer = send(Id, parent, "superview", .{});
        const there = send(objc.Point, outer, "convertPoint:fromView:", .{ in_window, no_view });
        const hit = send(Id, parent, "hitTest:", .{there});
        try expect(hit != null and hit != parent);
        const inside_children = send(Id, parent, "accessibilityChildren", .{});
        try expect(send(usize, inside_children, "count", .{}) > 0);
        shown[2].?.place.clip = .{ 0, 50, 300, 500 };
    }
    // Scrolled away it is hidden, and then it is not there.
    shown[2].?.place.clip = .{ 0, 150, 300, 200 };
    case.window.place_native_views(.main, &shown);
    try expect(objc.is_yes(send(objc.Bool, view, "isHiddenOrHasHiddenAncestor", .{})));
    // With the keyboard in it, the app has it again when it goes.
    shown[2].?.place.clip = .{ 0, 0, 300, 200 };
    case.window.place_native_views(.main, &shown);
    const object = case.surface().object;
    try expect(objc.is_yes(send(objc.Bool, object, "makeFirstResponder:", .{view})));
    try expect(send(Id, object, "firstResponder", .{}) != parent);
    shown[2] = null;
    case.window.place_native_views(.main, &shown);
    try expect_equal(null, send(Id, view, "superview", .{}));
    try expect_equal(parent, send(Id, object, "firstResponder", .{}));
}

/// A press of a trackpad, as AppKit gives it. Nobody can make a real one of them.
const FakePress = struct {
    stage: isize,
    pressure: f32,

    fn create(press: *const FakePress) Id {
        const made = objc.define("GpuziFakePress", "NSObject", &.{
            .{ .name = "stage", .types = "q@:", .function = @ptrCast(&stage_of) },
            .{ .name = "pressure", .types = "f@:", .function = @ptrCast(&pressure_of) },
            .{ .name = "window", .types = "@@:", .function = @ptrCast(&window_of) },
            .{
                .name = "locationInWindow",
                .types = "{CGPoint=dd}@:",
                .function = @ptrCast(&place_of),
            },
        });
        const object = send(Id, send(Id, made, "alloc", .{}), "init", .{});
        objc.set_owner(object, @constCast(press));
        return object;
    }

    fn stage_of(event: Id, _: objc.Selector) callconv(.c) isize {
        return objc.owner_of(FakePress, event).?.stage;
    }

    fn pressure_of(event: Id, _: objc.Selector) callconv(.c) f32 {
        return objc.owner_of(FakePress, event).?.pressure;
    }

    fn window_of(_: Id, _: objc.Selector) callconv(.c) Id {
        return null;
    }

    fn place_of(_: Id, _: objc.Selector) callconv(.c) objc.Point {
        return .{ .x = 30, .y = 40 };
    }
};

test "mac only: how hard the trackpad is pressed" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const surface = case.surface();
    const presses = [_]FakePress{
        .{ .stage = 1, .pressure = 0.5 },
        .{ .stage = 2, .pressure = 1 },
        .{ .stage = 0, .pressure = 0 },
    };
    for (&presses, [_]platform_input.Push{
        .{ .depth = .click, .amount = 0.5 },
        .{ .depth = .deep, .amount = 1 },
        .{ .depth = .none, .amount = 0 },
    }) |*press, wanted| {
        const event = press.create();
        defer objc.release(event);
        send(void, surface.view, "pressureChangeWithEvent:", .{event});
        // The pointer is where the press is, which comes first.
        const told = while (case.queue.pop()) |news| {
            if (news.event == .input and news.event.input == .pushed) break news.event.input.pushed;
        } else return error.NothingTold;
        try expect_equal(wanted, told);
    }
}

/// "informe" and an ñ as an old file has it, and a letter that somebody cut by its middle.
const no_text = "informe\xf1.txt \xf0\x9f";
const as_shown = "informe\u{FFFD}.txt \u{FFFD}\u{FFFD}";

test "mac only: a title that is no text is shown, with the sign for what is no letter" {
    var case: Case = undefined;
    try case.init(.{ .tabs = true });
    defer case.deinit();
    const object = case.surface().object;
    case.window.control(.main, .{ .title = no_text });
    try std.testing.expectEqualStrings(as_shown, objc.bytes_of(send(Id, object, "title", .{})));
    try case.window.open(.of(1), .{
        .title = no_text,
        .app_id = no_text,
        .size = .{ .width = 300, .height = 200 },
    });
    defer case.window.close_window(.of(1));
    const other = case.window.surfaces[1].?.object;
    try std.testing.expectEqualStrings(as_shown, objc.bytes_of(send(Id, other, "title", .{})));
}

test "mac only: a menu whose name is no text is shown" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const bar = objc.new("NSMenu");
    defer objc.release(bar);
    const inside = @import("app_menu.zig").add_menu(bar, no_text);
    try std.testing.expectEqualStrings(as_shown, objc.bytes_of(send(Id, inside, "title", .{})));
}

/// Notes what a window is told, so that none comes to the screen nor takes the focus.
const Screen = struct {
    const Note = enum { front, away, small, large, full, active, back };
    const names = [_]struct { [:0]const u8, [:0]const u8, Note }{
        .{ "NSWindow", "makeKeyAndOrderFront:", .front },
        .{ "NSWindow", "orderOut:", .away },
        .{ "NSWindow", "miniaturize:", .small },
        .{ "NSWindow", "deminiaturize:", .large },
        .{ "NSWindow", "toggleFullScreen:", .full },
        .{ "NSApplication", "activateIgnoringOtherApps:", .active },
        .{ "NSApplication", "unhide:", .back },
    };
    var notes: [16]Note = undefined;
    var count: u32 = 0;
    var is_small = false;
    var is_full = false;
    var is_app_hidden = false;

    before: [names.len + 3]*const anyopaque = undefined,

    fn start(screen: *Screen) void {
        count = 0;
        is_small = false;
        is_full = false;
        is_app_hidden = false;
        inline for (names, 0..) |each, index| {
            screen.before[index] = swap(each[0], each[1], @ptrCast(&Hear(each[2]).run));
        }
        screen.before[names.len] = swap("NSWindow", "isMiniaturized", @ptrCast(&says_small));
        screen.before[names.len + 1] = swap("NSWindow", "styleMask", @ptrCast(&says_style));
        screen.before[names.len + 2] = swap("NSApplication", "isHidden", @ptrCast(&says_hidden));
    }

    fn stop(screen: *Screen) void {
        inline for (names, 0..) |each, index| _ = swap(each[0], each[1], screen.before[index]);
        _ = swap("NSWindow", "isMiniaturized", screen.before[names.len]);
        _ = swap("NSWindow", "styleMask", screen.before[names.len + 1]);
        _ = swap("NSApplication", "isHidden", screen.before[names.len + 2]);
    }

    fn swap(
        comptime class: [:0]const u8,
        comptime name: [:0]const u8,
        new: *const anyopaque,
    ) *const anyopaque {
        const method = class_getInstanceMethod(objc.class(class), objc.selector(name));
        return method_setImplementation(method, new).?;
    }

    fn Hear(comptime note: Note) type {
        return struct {
            fn run(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
                notes[count] = note;
                count += 1;
            }
        };
    }

    fn says_small(_: Id, _: objc.Selector) callconv(.c) objc.Bool {
        return objc.bool_of(is_small);
    }

    fn says_hidden(_: Id, _: objc.Selector) callconv(.c) objc.Bool {
        return objc.bool_of(is_app_hidden);
    }

    fn says_style(_: Id, _: objc.Selector) callconv(.c) usize {
        return if (is_full) 1 << 14 else 0;
    }

    fn expect_notes(expected: []const Note) !void {
        try std.testing.expectEqualSlices(Note, expected, notes[0..count]);
        count = 0;
    }
};

extern fn class_getInstanceMethod(objc.Class, objc.Selector) callconv(.c) ?*anyopaque;
extern fn method_setImplementation(?*anyopaque, *const anyopaque) callconv(.c) ?*const anyopaque;

test "mac only: a window goes away and comes back, also one that was minimized" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    var screen: Screen = .{};
    screen.start();
    defer screen.stop();
    case.surface().expect_frame();
    try Screen.expect_notes(&.{ .front, .active });
    case.window.hide_window(.main);
    try Screen.expect_notes(&.{.away});
    // What it draws meanwhile does not bring it back.
    case.surface().expect_frame();
    try Screen.expect_notes(&.{});
    case.window.raise(.main, "");
    try Screen.expect_notes(&.{ .front, .active });
    Screen.is_small = true;
    case.window.raise(.main, "");
    try Screen.expect_notes(&.{ .large, .front, .active });
    Screen.is_small = false;
    Screen.is_app_hidden = true;
    case.window.raise(.main, "");
    try Screen.expect_notes(&.{ .back, .front, .active });
    // One that the app does not have.
    case.window.hide_window(.of(1));
    try Screen.expect_notes(&.{});
}

test "mac only: the app knows at once that it put its window away, and nothing brings it back" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    var screen: Screen = .{};
    screen.start();
    defer screen.stop();
    case.surface().expect_frame();
    // As if somebody saw it, which the system says late when it goes away.
    case.surface().told.?.state.is_hidden = false;
    while (case.queue.pop()) |_| {}
    case.window.hide_window(.main);
    try expect(case.surface().told.?.state.is_hidden);
    try expect(case.queue.pop().?.event == .geometry);
    try Screen.expect_notes(&.{ .front, .active, .away });
    case.window.control(.main, .minimize);
    case.window.control(.main, .{ .full_screen = true });
    try Screen.expect_notes(&.{});
    case.window.raise(.main, "");
    try Screen.expect_notes(&.{ .front, .full, .active });
}

test "mac only: an app may start without a window" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    var screen: Screen = .{};
    screen.start();
    defer screen.stop();
    case.window.hide_window(.main);
    case.surface().expect_frame();
    try Screen.expect_notes(&.{.away});
}

test "mac only: a window in full screen leaves it before it goes away" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    var screen: Screen = .{};
    screen.start();
    defer screen.stop();
    const view = case.surface().view;
    Screen.is_full = true;
    case.window.hide_window(.main);
    try Screen.expect_notes(&.{.full});
    Screen.is_full = false;
    send(void, view, "windowDidExitFullScreen:", .{@as(Id, null)});
    try Screen.expect_notes(&.{.away});
    // Once it is back, a person who leaves full screen keeps the window, and also when the app
    // changed its mind on the way.
    case.window.raise(.main, "");
    try Screen.expect_notes(&.{ .front, .active });
    send(void, view, "windowDidExitFullScreen:", .{@as(Id, null)});
    try Screen.expect_notes(&.{});
    Screen.is_full = true;
    case.window.hide_window(.main);
    case.window.raise(.main, "");
    Screen.is_full = false;
    send(void, view, "windowDidExitFullScreen:", .{@as(Id, null)});
    try Screen.expect_notes(&.{ .full, .front, .active });
}

test "mac only: opening the app again brings back the window that it put away" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    var screen: Screen = .{};
    screen.start();
    defer screen.stop();
    const delegate = @import("window.zig").create_delegate(&case.window);
    defer objc.release(delegate);
    defer objc.set_owner(delegate, null);
    const reopen = "applicationShouldHandleReopen:hasVisibleWindows:";
    const application = case.window.application;
    // AppKit does what is usual for the ones that the app did not put away.
    const no = objc.bool_of(false);
    const yes = objc.bool_of(true);
    try expect(objc.is_yes(send(objc.Bool, delegate, reopen, .{ application, no })));
    case.window.hide_window(.main);
    try Screen.expect_notes(&.{.away});
    // With another window of the app on the screen, that one is what the person wanted.
    try expect(objc.is_yes(send(objc.Bool, delegate, reopen, .{ application, yes })));
    try Screen.expect_notes(&.{});
    try expect(!objc.is_yes(send(objc.Bool, delegate, reopen, .{ application, no })));
    try Screen.expect_notes(&.{ .front, .active });
}

test "mac only: a dialog is over the first window while both are on the screen" {
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    const dialog: stdx.WindowIndex = .of(1);
    const other: stdx.WindowIndex = .of(2);
    for ([_]stdx.WindowIndex{ dialog, other }) |which| try case.window.open(which, .{
        .title = "another",
        .app_id = "org.example.test",
        .size = .{ .width = 100, .height = 50 },
        .dialog = which == dialog,
    });
    defer case.window.close_window(other);
    var screen: Screen = .{};
    screen.start();
    defer screen.stop();
    const first = case.surface().object;
    const asked = &case.window.surfaces[1].?;
    // Whichever of both comes first.
    asked.expect_frame();
    try expect_equal(null, send(Id, asked.object, "parentWindow", .{}));
    case.surface().expect_frame();
    case.window.surfaces[2].?.expect_frame();
    try expect_equal(first, send(Id, asked.object, "parentWindow", .{}));
    const others = case.window.surfaces[2].?.object;
    try expect_equal(null, send(Id, others, "parentWindow", .{}));
    case.window.hide_window(dialog);
    try expect_equal(null, send(Id, asked.object, "parentWindow", .{}));
    case.window.raise(dialog, "");
    try expect_equal(first, send(Id, asked.object, "parentWindow", .{}));
    case.window.close_window(dialog);
    const children = send(Id, first, "childWindows", .{});
    try expect_equal(0, send(usize, children, "count", .{}));
}

const turned_by_fingers: i64 = 0;
const turned_by_inertia: i64 = 2;
const field_is_exact: u32 = 88;
const field_inertia: u32 = 123;
extern fn CGEventCreateScrollWheelEvent2(
    source: ?cf.Ref,
    unit: u32,
    count: u32,
    down: i32,
    across: i32,
    other: i32,
) callconv(.c) ?cf.Ref;
extern fn CGEventSetIntegerValueField(event: cf.Ref, field: u32, value: i64) callconv(.c) void;

/// How many times the app hears that the wheel turned, after the trackpad says so once.
fn turn(case: *Case, inertia: i64) !u32 {
    const event = CGEventCreateScrollWheelEvent2(null, 0, 1, -20, 0, 0) orelse
        return error.NoEvent;
    defer cf.CFRelease(event);
    CGEventSetIntegerValueField(event, field_is_exact, 1);
    CGEventSetIntegerValueField(event, field_inertia, inertia);
    const turned = send(Id, objc.class("NSEvent"), "eventWithCGEvent:", .{event});
    send(void, case.surface().view, "scrollWheel:", .{turned});
    var count: u32 = 0;
    while (case.queue.pop()) |entry| switch (entry.event) {
        .input => |input| if (input == .scrolled) {
            count += 1;
        },
        else => {},
    };
    return count;
}

fn hold(case: *Case, flags: usize) void {
    const name = "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
        "characters:charactersIgnoringModifiers:isARepeat:keyCode:";
    const flags_changed: usize = 12;
    const control_code: c_ushort = 59;
    const nothing = objc.string("");
    const event = send(Id, objc.class("NSEvent"), name, .{
        flags_changed, objc.Point{ .x = 0, .y = 0 }, flags,   @as(f64, 0),         @as(isize, 0),
        @as(Id, null), nothing,                      nothing, objc.bool_of(false), control_code,
    });
    send(void, case.surface().view, "flagsChanged:", .{event});
}

test "mac only: the inertia of the wheel ends once other keys are held than with the fingers" {
    const control: usize = 1 << 18;
    const caps_lock: usize = 1 << 16;
    var case: Case = undefined;
    try case.init(.{});
    defer case.deinit();
    try expect_equal(1, try turn(&case, turned_by_fingers));
    try expect_equal(1, try turn(&case, turned_by_inertia));
    // It changes nothing of what the wheel does.
    hold(&case, caps_lock);
    try expect_equal(1, try turn(&case, turned_by_inertia));
    // With this one it could make larger what was only going down.
    hold(&case, control);
    try expect_equal(0, try turn(&case, turned_by_inertia));
    // And when it was making it larger, it would go down once the key goes up.
    try expect_equal(1, try turn(&case, turned_by_fingers));
    try expect_equal(1, try turn(&case, turned_by_inertia));
    hold(&case, 0);
    try expect_equal(0, try turn(&case, turned_by_inertia));
    try expect_equal(1, try turn(&case, turned_by_fingers));
}
