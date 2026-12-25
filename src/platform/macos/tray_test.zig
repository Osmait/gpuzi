//! Shows a tray in a bar that is made here: the one of the system is never asked, so no icon is
//! seen. The clicks and the choices are the ones that AppKit would tell.

const std = @import("std");
const stdx = @import("stdx");
const DesktopNews = @import("../desktop.zig").DesktopNews;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacDesktop = @import("desktop.zig").MacDesktop;
const PollList = @import("../poll_list.zig").PollList;
const objc = stdx.objc;
const send = objc.send;
const shared_application = @import("window.zig").shared_application;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

/// What is in the bar. One test runs at a time.
const Bar = struct {
    var item: Id = null;
    var button: Id = null;
    var menu: Id = null;
    var opened: u32 = 0;
    var closed: u32 = 0;
    var has_room = true;
    /// The menu that a click of the app itself opened.
    var clicked_with: Id = null;

    fn start() void {
        const button_class = objc.define("GpuziTestTrayButton", "NSButton", &.{
            .{ .name = "performClick:", .types = "v@:@", .function = @ptrCast(&on_click) },
        });
        const class = objc.define("GpuziTestTrayItem", "NSObject", &.{
            .{ .name = "button", .types = "@@:", .function = @ptrCast(&give_button) },
            .{ .name = "setMenu:", .types = "v@:@", .function = @ptrCast(&set_menu) },
        });
        item = send(Id, send(Id, class, "alloc", .{}), "init", .{});
        button = send(Id, send(Id, button_class, "alloc", .{}), "init", .{});
        menu = null;
        clicked_with = null;
        opened = 0;
        closed = 0;
        has_room = true;
    }

    fn stop() void {
        objc.release(menu);
        objc.release(button);
        objc.release(item);
    }

    fn open() Id {
        opened += 1;
        return if (has_room) item else null;
    }

    fn close(gone: Id) void {
        stdx.assert(gone == item);
        closed += 1;
    }

    fn give_button(_: Id, _: objc.Selector) callconv(.c) Id {
        return button;
    }

    fn set_menu(_: Id, _: objc.Selector, given: Id) callconv(.c) void {
        _ = objc.retain(given);
        objc.release(menu);
        menu = given;
    }

    fn on_click(_: Id, _: objc.Selector, _: Id) callconv(.c) void {
        clicked_with = menu;
    }

    /// What AppKit does with a click, when the item has no menu of its own.
    fn click() void {
        const does = send(?objc.Selector, button, "action", .{});
        const target = send(Id, button, "target", .{});
        _ = send(objc.Bool, shared_application(), "sendAction:to:from:", .{ does, target, button });
    }

    fn choose(from: Id, index: isize) void {
        const chosen = send(Id, from, "itemAtIndex:", .{index});
        const does = send(?objc.Selector, chosen, "action", .{});
        const target = send(Id, chosen, "target", .{});
        _ = send(objc.Bool, shared_application(), "sendAction:to:from:", .{ does, target, chosen });
    }
};

const Case = struct {
    pool: objc.Pool,
    queue: EventQueue,
    desktop: MacDesktop,

    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.pool = .start();
        errdefer case.pool.end();
        case.queue = try .init(allocator, EventQueue.events_min + 1);
        errdefer case.queue.deinit(allocator);
        case.queue.want(.{ .desktop = true });
        case.desktop = try .init(allocator, .{ .name = "test", .tray = .{} });
        Bar.start();
        case.desktop.tray.calls = .{ .open = &Bar.open, .close = &Bar.close };
        // What the person prefers comes first, and these tests are not about it.
        while (case.next() != null) {}
    }

    fn deinit(case: *Case) void {
        case.desktop.deinit(std.testing.allocator);
        Bar.stop();
        case.queue.deinit(std.testing.allocator);
        case.pool.end();
    }

    fn next(case: *Case) ?DesktopNews {
        case.desktop.pump(1, &case.queue);
        const entry = case.queue.pop() orelse return null;
        stdx.assert(case.desktop.hears(entry.event.desktop));
        return entry.event.desktop;
    }

    fn expect_news(case: *Case, expected: stdx.TrayNews) !void {
        try expect_equal(expected, case.next().?.tray);
    }
};

const Entry = enum { show, sound, quit };
const pixels: [4]u8 = .{ 0, 0, 0, 255 };
const sample: stdx.Tray = .{
    .title = "Notes",
    .picture = .{ .side = 1, .bytes = &pixels },
    .is_symbol = true,
    .menu = &.{
        .of("Show", Entry.show),
        .{ .menu = .{ .title = "More", .items = &.{.{ .action = .{
            .title = "Sound",
            .action = .of(Entry.sound),
            .is_checked = true,
        } }} } },
        .of("Quit", Entry.quit),
    },
};

test "mac tray: it is in the bar from the next wait on, and its entries are heard" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.desktop.show_tray(sample);
    try expect_equal(0, Bar.opened);
    try case.expect_news(.of(.shown));
    try expect_equal(1, Bar.opened);
    try expect_text("Notes", objc.bytes_of(send(Id, Bar.button, "toolTip", .{})));
    try expect_text("Notes", objc.bytes_of(send(Id, Bar.button, "accessibilityLabel", .{})));
    const image = send(Id, Bar.button, "image", .{});
    try expect(objc.is_yes(send(objc.Bool, image, "isTemplate", .{})));
    try expect_equal(3, send(isize, Bar.menu, "numberOfItems", .{}));
    Bar.choose(Bar.menu, 2);
    try case.expect_news(.choice(.of(Entry.quit)));
    const more = send(Id, send(Id, Bar.menu, "itemAtIndex:", .{@as(isize, 1)}), "submenu", .{});
    const sound = send(Id, more, "itemAtIndex:", .{@as(isize, 0)});
    try expect_equal(1, send(isize, sound, "state", .{}));
    Bar.choose(more, 0);
    try case.expect_news(.choice(.of(Entry.sound)));
    try expect_equal(null, case.next());
}

test "mac tray: a change is in the same icon, and it goes away with everything" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.desktop.show_tray(sample);
    try case.expect_news(.of(.shown));
    var other = sample;
    other.title = "Notes, 2 new";
    other.is_symbol = false;
    other.menu = &.{.of("Quit", Entry.quit)};
    try case.desktop.show_tray(other);
    // It is not told again.
    try expect_equal(null, case.next());
    try expect_equal(1, Bar.opened);
    try expect_text("Notes, 2 new", objc.bytes_of(send(Id, Bar.button, "toolTip", .{})));
    try expect_equal(1, send(isize, Bar.menu, "numberOfItems", .{}));
    // A menu that was open while the app took the icon away may still say something.
    const open = objc.retain(Bar.menu);
    defer objc.release(open);
    try case.desktop.show_tray(null);
    try expect_equal(null, case.next());
    try expect_equal(1, Bar.closed);
    Bar.choose(open, 0);
    try expect_equal(null, case.next());
}

test "mac tray: a click is told when the app wants it, and the other button opens the menu" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    var asked = sample;
    asked.click = .is_told;
    try case.desktop.show_tray(asked);
    try case.expect_news(.of(.shown));
    // With one AppKit would open it, and tell nobody.
    try expect_equal(null, Bar.menu);
    Bar.click();
    try case.expect_news(.of(.pressed));
    var other: Other = .start();
    defer other.stop();
    Bar.click();
    try expect(Bar.clicked_with != null);
    try expect_equal(case.desktop.tray.menu, Bar.clicked_with);
    // For the next click it is as it was.
    try expect_equal(null, Bar.menu);
    try expect_equal(null, case.next());
    // Without a menu there is nothing to open, so both are the same.
    asked.menu = &.{};
    try case.desktop.show_tray(asked);
    try expect_equal(null, case.next());
    Bar.click();
    try case.expect_news(.of(.pressed));
}

test "mac tray: a Mac without a bar says that there is none" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    Bar.has_room = false;
    try case.desktop.show_tray(sample);
    try case.expect_news(.of(.missing));
    Bar.click();
    try expect_equal(null, case.next());
}

/// The person has the other button in the hand, for who asks AppKit.
const Other = struct {
    before: ?*const anyopaque,

    var event: Id = null;

    fn start() Other {
        const make = "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:" ++
            "eventNumber:clickCount:pressure:";
        event = objc.retain(send(Id, objc.class("NSEvent"), make, .{
            @as(usize, 4), @as(objc.Point, .{ .x = 0, .y = 0 }), @as(usize, 0),
            @as(f64, 0),   @as(isize, 0),                        @as(Id, null),
            @as(isize, 0), @as(isize, 1),                        @as(f32, 0),
        }));
        return .{ .before = method_setImplementation(method(), @ptrCast(&give)).? };
    }

    fn stop(other: *Other) void {
        _ = method_setImplementation(method(), other.before.?);
        objc.release(event);
        event = null;
    }

    fn method() ?*anyopaque {
        const name = objc.selector("currentEvent");
        return class_getInstanceMethod(objc.class("NSApplication"), name);
    }

    fn give(_: Id, _: objc.Selector) callconv(.c) Id {
        return event;
    }
};

extern fn class_getInstanceMethod(objc.Class, objc.Selector) callconv(.c) ?*anyopaque;
extern fn method_setImplementation(?*anyopaque, *const anyopaque) callconv(.c) ?*const anyopaque;
