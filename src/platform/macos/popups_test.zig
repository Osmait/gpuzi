//! Opens the popups of a window and speaks to their views as AppKit does. The window is never on
//! the screen, so neither are they.

const std = @import("std");
const stdx = @import("stdx");
const Box = @import("../popups.zig").Box;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const Input = @import("../input.zig").Input;
const MacWindow = @import("window.zig").MacWindow;
const Range = @import("input_method.zig").Range;
const Surface = @import("surface.zig").Surface;
const objc = stdx.objc;
const send = objc.send;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const left_down: usize = 1;
const left_up: usize = 2;
const moved: usize = 5;

const Case = struct {
    pool: objc.Pool,
    queue: EventQueue,
    window: MacWindow,

    /// With its first corner at the one of the screen, below the menu bar.
    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.pool = .start();
        errdefer case.pool.end();
        case.queue = try .init(allocator, 64);
        errdefer case.queue.deinit(allocator);
        const application = send(Id, objc.class("NSApplication"), "sharedApplication", .{});
        case.window = .{
            .application = application,
            .queue = &case.queue,
            .input_method = .{ .queue = &case.queue },
        };
        try case.window.open(.main, .{
            .title = "test",
            .app_id = "test",
            .size = .{ .width = 300, .height = 200 },
        });
        const screens = send(Id, objc.class("NSScreen"), "screens", .{});
        // A Mac without a screen has nowhere to put a popup.
        if (send(usize, screens, "count", .{}) == 0) return error.SkipZigTest;
        const area = case.visible();
        case.move(.{ .x = area.origin.x + 100, .y = area.origin.y + area.size.height });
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

    fn visible(_: *Case) objc.Rect {
        const screens = send(Id, objc.class("NSScreen"), "screens", .{});
        const screen = send(Id, screens, "firstObject", .{});
        return send(objc.Rect, screen, "visibleFrame", .{});
    }

    /// Its corner at the top left goes there.
    fn move(case: *Case, corner: objc.Point) void {
        send(void, case.surface().object, "setFrameTopLeftPoint:", .{corner});
        // The system says so when the event loop runs, and here it does not.
        send(void, case.surface().view, "windowDidMove:", .{@as(Id, null)});
    }

    fn popup(case: *Case, index: u32) Id {
        return case.surface().popups.slots[index].window;
    }

    fn frame(case: *Case, index: u32) objc.Rect {
        return send(objc.Rect, case.popup(index), "frame", .{});
    }

    /// What the view of a popup hears, at a point that counts from its own top left corner.
    fn say(case: *Case, index: u32, comptime name: [:0]const u8, kind: usize, at: [2]f64) void {
        const place: objc.Point = .{ .x = at[0], .y = case.frame(index).size.height - at[1] };
        const event = send(
            Id,
            objc.class("NSEvent"),
            "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
                "eventNumber:clickCount:pressure:",
            .{
                kind,               place,
                @as(usize, 0),      @as(f64, 0),
                case.number(index), @as(Id, null),
                @as(isize, 0),      @as(isize, 1),
                @as(f32, 1),
            },
        );
        send(void, case.surface().popups.slots[index].view, name, .{event});
    }

    fn number(case: *Case, index: u32) isize {
        return send(isize, case.popup(index), "windowNumber", .{});
    }

    fn next(case: *Case) !Input {
        const entry = case.queue.pop() orelse return error.NothingHeard;
        return entry.event.input;
    }

    fn expect_point(case: *Case, x: f32, y: f32) !void {
        switch (try case.next()) {
            .pointer_entered, .pointer_moved => |point| {
                try std.testing.expectApproxEqAbs(x, point.x, 0.01);
                try std.testing.expectApproxEqAbs(y, point.y, 0.01);
            },
            else => return error.NotAMove,
        }
    }
};

const menu: Box = .{ .x = 250, .y = 180, .width = 120, .height = 90 };
const second: Box = .{ .x = 340, .y = 200, .width = 60, .height = 40 };

fn is(object: Id, comptime name: [:0]const u8) bool {
    return objc.is_yes(send(objc.Bool, object, name, .{}));
}

test "mac popups: a window of its own that leaves the first one and never takes the keys" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.window.show_popups(.main, &.{ menu, second });
    const parent = case.surface().object;
    for (0..2) |index| {
        const popup = case.popup(@intCast(index));
        try expect_equal(parent, send(Id, popup, "parentWindow", .{}));
        try expect(!is(popup, "canBecomeKeyWindow") and !is(popup, "canBecomeMainWindow"));
        try expect(is(popup, "isExcludedFromWindowsMenu") and !is(popup, "isOpaque"));
        // A reader finds what is in it in the window that it belongs to.
        try expect(!is(popup, "isAccessibilityElement"));
        const layer = send(Id, send(Id, popup, "contentView", .{}), "layer", .{});
        const ready = case.window.popup_state(.main, @intCast(index)).ready;
        try expect_equal(@as(*anyopaque, @ptrCast(layer.?)), ready);
    }
    const area = send(objc.Rect, parent, "contentRectForFrameRect:", .{
        send(objc.Rect, parent, "frame", .{}),
    });
    const first = case.frame(0);
    try expect_equal(area.origin.x + 250, first.origin.x);
    try expect_equal(area.origin.y + 200 - 180, first.origin.y + first.size.height);
    try expect(first.origin.y < area.origin.y);
    // The other one stays the same when the first one closes, and nothing is left at the end.
    try case.window.show_popups(.main, &.{menu});
    try expect_equal(1, send(usize, send(Id, parent, "childWindows", .{}), "count", .{}));
    try case.window.show_popups(.main, &.{});
    try expect_equal(0, send(usize, send(Id, parent, "childWindows", .{}), "count", .{}));
    try expect(case.window.popup_state(.main, 0) == .none);
}

test "mac popups: one that opens again is still behind the ones after it" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.window.show_popups(.main, &.{ menu, second });
    case.surface().popups.slots[0].close(case.surface().object);
    try case.window.show_popups(.main, &.{ menu, second });
    const children = send(Id, case.surface().object, "childWindows", .{});
    try expect_equal(case.popup(1), send(Id, children, "lastObject", .{}));
}

test "mac popups: it follows its window, stays on the screen, and is clicked at its place" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.window.show_popups(.main, &.{menu});
    const area = case.visible();
    // The menu would end below the Dock, and out of the screen at the right.
    case.move(.{ .x = area.origin.x + area.size.width - 310, .y = area.origin.y + 240 });
    const frame = case.frame(0);
    try expect_equal(area.origin.x + area.size.width, frame.origin.x + frame.size.width);
    try expect_equal(area.origin.y, frame.origin.y);
    case.say(0, "mouseMoved:", moved, .{ 10, 20 });
    try case.expect_point(260, 200);
    // Back to the middle, it is at its place again.
    case.move(.{ .x = area.origin.x + 100, .y = area.origin.y + area.size.height });
    const parent = send(objc.Rect, case.surface().object, "frame", .{});
    try expect_equal(parent.origin.x + 250, case.frame(0).origin.x);
}

test "mac popups: a press, a drag out of it and the wheel are in the window" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.window.show_popups(.main, &.{menu});
    case.say(0, "mouseDown:", left_down, .{ 5, 5 });
    try case.expect_point(255, 185);
    try expect_equal(Input{ .button_pressed = .left }, try case.next());
    // It is still of the popup, wherever it goes.
    case.say(0, "mouseDragged:", 6, .{ 500, 5 });
    try case.expect_point(750, 185);
    case.say(0, "mouseUp:", left_up, .{ 6, 5 });
    try case.expect_point(256, 185);
    try expect_equal(Input{ .button_released = .left }, try case.next());
    // Over the popup the pointer has not left, though it is out of the window.
    try expect_equal(null, case.queue.pop());
    try expect(case.surface().popups.at(.{
        .x = case.frame(0).origin.x + 6,
        .y = case.frame(0).origin.y + 6,
    }) == 0);
}

test "mac popups: from the window to a popup the pointer does not leave, and then it does" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.window.show_popups(.main, &.{menu});
    const exited = Surface.exited;
    const frame = case.frame(0);
    const inside: objc.Point = .{ .x = frame.origin.x + 1, .y = frame.origin.y + 1 };
    case.say(0, "mouseMoved:", moved, .{ 10, 20 });
    try case.expect_point(260, 200);
    exited(case.surface(), inside, case.number(0));
    try case.expect_point(251, 269);
    // At the same place there is now a window of another program.
    exited(case.surface(), inside, 0);
    try expect_equal(Input.pointer_left, try case.next());
}

test "mac popups: closed with a button held, what was pressed is over" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.window.show_popups(.main, &.{menu});
    case.say(0, "mouseDown:", left_down, .{ 5, 5 });
    try case.window.show_popups(.main, &.{});
    while (case.queue.pop()) |_| {}
    try expect(!case.queue.state.holds_button(.left));
    try expect_equal(0, case.surface().buttons_count);
}

test "mac popups: a press in the title bar is one outside of them" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.surface().pressed_frame();
    try expect_equal(null, case.queue.pop());
    try case.window.show_popups(.main, &.{menu});
    case.surface().pressed_frame();
    try case.expect_point(-1, -1);
    try expect_equal(Input{ .button_pressed = .left }, try case.next());
}

fn no_window(_: objc.Rect) Id {
    return null;
}

test "mac popups: when the system gives no window the loop is told, until it is another place" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const popups = &case.surface().popups;
    const usual = popups.make_window;
    popups.make_window = &no_window;
    try case.window.show_popups(.main, &.{menu});
    try expect(case.window.popup_state(.main, 0) == .none);
    popups.make_window = usual;
    try case.window.show_popups(.main, &.{menu});
    try expect(case.window.popup_state(.main, 0) == .none);
    try case.window.show_popups(.main, &.{second});
    try expect(case.window.popup_state(.main, 0) == .ready);
}

/// Windows that say what a test wants, and count what costs AppKit a lot. AppKit changes the class
/// of a window by itself, so what changes here is what the class does.
const Told = struct {
    var scale: f64 = 1;
    var zoomed_count: u32 = 0;
    var before: [2]Function = undefined;

    const Function = *const anyopaque;
    const names = [_][:0]const u8{ "isZoomed", "backingScaleFactor" };
    extern fn class_getInstanceMethod(objc.Class, objc.Selector) callconv(.c) ?*anyopaque;
    extern fn method_setImplementation(?*anyopaque, Function) callconv(.c) Function;

    fn is_zoomed(_: Id, _: objc.Selector) callconv(.c) objc.Bool {
        zoomed_count += 1;
        return objc.bool_of(false);
    }

    fn scale_of(_: Id, _: objc.Selector) callconv(.c) f64 {
        return scale;
    }

    fn start(wanted: f64) void {
        scale = wanted;
        zoomed_count = 0;
        const own = [_]Function{ @ptrCast(&is_zoomed), @ptrCast(&scale_of) };
        inline for (names, own, &before) |name, function, *old| old.* = change(name, function);
    }

    fn end() void {
        inline for (names, before) |name, function| _ = change(name, function);
    }

    fn change(comptime name: [:0]const u8, function: Function) Function {
        const method = class_getInstanceMethod(objc.class("NSWindow"), objc.selector(name));
        return method_setImplementation(method, function);
    }
};

test "mac popups: neither a frame nor a press asks whether the window is zoomed" {
    for ([_]f64{ 1, 2 }) |scale| {
        var case: Case = undefined;
        try case.init();
        defer case.deinit();
        Told.start(scale);
        defer Told.end();
        // Who asks for all of it does count, so the test sees when somebody asks.
        try expect_equal(scale * 120, @as(f64, @floatFromInt(case.window.geometry().scale_120)));
        const count = Told.zoomed_count;
        try expect(count > 0);
        for (0..3) |_| try case.window.show_popups(.main, &.{});
        try case.window.show_popups(.main, &.{menu});
        const layer = send(Id, case.surface().popups.slots[0].view, "layer", .{});
        try expect_equal(scale, send(f64, layer, "contentsScale", .{}));
        try expect(!case.surface().is_of_system(.{ .x = 15, .y = 15 }));
        try expect(case.surface().is_of_system(.{ .x = 15, .y = -1 }));
        try expect_equal(count, Told.zoomed_count);
    }
}

test "mac popups: one that takes no input leaves the mouse to what is behind it" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    var tooltip = menu;
    for ([_]bool{ true, false, true }) |takes_input| {
        tooltip.takes_input = takes_input;
        try case.window.show_popups(.main, &.{tooltip});
        try expect_equal(!takes_input, is(case.popup(0), "ignoresMouseEvents"));
        const frame = case.frame(0);
        const inside: objc.Point = .{ .x = frame.origin.x + 1, .y = frame.origin.y + 1 };
        const wanted: ?u8 = if (takes_input) 0 else null;
        try expect_equal(wanted, case.surface().popups.at(inside));
    }
    // A new one too, and the one under it still takes them.
    try case.window.show_popups(.main, &.{});
    tooltip.takes_input = false;
    try case.window.show_popups(.main, &.{ menu, tooltip });
    try expect(is(case.popup(1), "ignoresMouseEvents"));
    const frame = case.frame(1);
    const inside: objc.Point = .{ .x = frame.origin.x + 1, .y = frame.origin.y + 1 };
    try expect_equal(0, case.surface().popups.at(inside));
}

test "mac popups: the words to choose from go under the caret of a field in one that was moved" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const view = case.surface().view;
    send(void, view, "windowDidBecomeKey:", .{@as(Id, null)});
    // The window is at the bottom of the screen, so the menu has to go up.
    const area = case.visible();
    case.move(.{ .x = area.origin.x + 100, .y = area.origin.y + 220 });
    try case.window.show_popups(.main, &.{menu});
    const asked = "firstRectForCharacterRange:actualRange:";
    const nothing: struct { Range, ?*Range } = .{ .{ .location = 0, .length = 0 }, null };
    // In a field of the menu, 10 from its left and 20 from its top.
    case.window.tell_writing(.{
        .session = 1,
        .place = .{ .x = 260, .y = 200, .width = 2, .height = 10 },
    });
    const said = send(objc.Rect, view, asked, nothing);
    const shown = case.frame(0);
    try expect_equal(shown.origin.x + 10, said.origin.x);
    try expect_equal(shown.origin.y + shown.size.height - 30, said.origin.y);
    // In one of the window, next to the menu.
    case.window.tell_writing(.{
        .session = 1,
        .place = .{ .x = 20, .y = 30, .width = 2, .height = 10 },
    });
    const own = send(objc.Rect, case.surface().object, "frame", .{});
    const beside = send(objc.Rect, view, asked, nothing);
    try expect_equal(own.origin.x + 20, beside.origin.x);
    const inside = send(objc.Rect, view, "bounds", .{});
    try expect_equal(own.origin.y + inside.size.height - 40, beside.origin.y);
    // And where it was in the menu once that is closed.
    try case.window.show_popups(.main, &.{});
    case.window.tell_writing(.{
        .session = 1,
        .place = .{ .x = 260, .y = 200, .width = 2, .height = 10 },
    });
    const alone = send(objc.Rect, view, asked, nothing);
    try expect_equal(own.origin.y + inside.size.height - 210, alone.origin.y);
}
