//! The icon of the app at the end of the bar of menus. What it shows is in the books of the tray,
//! and here it becomes an item of the system, whose clicks and choices go back to them.

const std = @import("std");
const stdx = @import("stdx");
const MacDesktop = @import("desktop.zig").MacDesktop;
const TrayBooks = @import("../tray.zig").TrayBooks;
const action_of = @import("app_menu.zig").action_of;
const fill = @import("app_menu.zig").fill;
const image_of = @import("picture.zig").image_of;
const objc = stdx.objc;
const post_wake = @import("window.zig").post_wake;
const send = objc.send;
const shared_application = @import("window.zig").shared_application;
const text_of = objc.text_of;
const Id = objc.Id;

/// As wide as the pictures of the system are there, in points.
const picture_side = 18;
/// `NSVariableStatusItemLength`: as wide as what is in it.
const as_wide_as_needed: f64 = -1;
/// Of `NSEventMask`, both buttons when they go up.
const both_buttons: usize = 1 << 2 | 1 << 4;
const right_went_up: usize = 4;
const held_control: usize = 1 << 18;

/// What the system is asked for. A test puts its own, so that nothing is in the bar.
pub const Calls = struct {
    /// Null when there is no bar.
    open: *const fn () Id = &open_in_bar,
    close: *const fn (Id) void = &close_in_bar,
};

pub const MacTray = struct {
    calls: Calls = .{},
    /// What is in the bar. Null while the app has nothing there.
    item: Id = null,
    menu: Id = null,
    /// Who hears the clicks. It stays for a late one when all this is gone.
    hearer: Id = null,
    /// The app changed the books, and the bar does not show it yet.
    is_late: bool = false,

    pub fn deinit(tray: *MacTray) void {
        tray.close();
        if (tray.hearer) |hearer| objc.set_owner(hearer, null);
        objc.release(tray.hearer);
        tray.* = undefined;
    }

    fn close(tray: *MacTray) void {
        if (tray.item) |item| tray.calls.close(item);
        objc.release(tray.item);
        objc.release(tray.menu);
        tray.item = null;
        tray.menu = null;
    }

    /// Shows what the books say, once for each time that they change. In the first thread, once the
    /// program is one that has windows.
    pub fn show(tray: *MacTray, books: *TrayBooks) void {
        if (!tray.is_late) return;
        tray.is_late = false;
        const shown = &(books.shown orelse return tray.close());
        if (tray.hearer == null) {
            tray.hearer = send(Id, send(Id, hearer_class(), "alloc", .{}), "init", .{});
        }
        if (tray.item == null) tray.item = objc.retain(tray.calls.open());
        if (tray.item == null) return books.say_place(false);
        const menu = if (shown.menu.len > 0) objc.new("NSMenu") else null;
        if (menu != null) fill(menu, shown.menu, tray.hearer, &.{});
        // The last one may be open, and then AppKit keeps it until it closes.
        objc.release(tray.menu);
        tray.menu = menu;
        const button = send(Id, tray.item, "button", .{});
        const picture = image_of(shown.picture, picture_side);
        defer objc.release(picture);
        send(void, picture, "setTemplate:", .{objc.bool_of(shown.is_symbol)});
        send(void, button, "setImage:", .{picture});
        const title = text_of(shown.title);
        send(void, button, "setToolTip:", .{title});
        send(void, button, "setAccessibilityLabel:", .{title});
        // With a menu of its own the item opens it with any click, and tells nobody.
        const opens_menu = shown.click == .opens_menu;
        send(void, tray.item, "setMenu:", .{if (opens_menu) menu else null});
        send(void, button, "setTarget:", .{tray.hearer});
        send(void, button, "setAction:", .{objc.selector("gpuziTray:")});
        _ = send(isize, button, "sendActionOn:", .{both_buttons});
        books.say_place(true);
    }

    fn open_menu(tray: *MacTray) void {
        // It has to be there for the click that opens it, and to be gone for the next one.
        send(void, tray.item, "setMenu:", .{tray.menu});
        const button = send(Id, tray.item, "button", .{});
        // It returns once the menu closed.
        send(void, button, "performClick:", .{@as(Id, null)});
        send(void, tray.item, "setMenu:", .{@as(Id, null)});
    }
};

fn open_in_bar() Id {
    const bar = send(Id, objc.class("NSStatusBar"), "systemStatusBar", .{});
    return send(Id, bar, "statusItemWithLength:", .{as_wide_as_needed});
}

fn close_in_bar(item: Id) void {
    const bar = send(Id, objc.class("NSStatusBar"), "systemStatusBar", .{});
    send(void, bar, "removeStatusItem:", .{item});
}

fn hearer_class() objc.Class {
    return objc.define("GpuziTray", "NSObject", &.{
        .{ .name = "gpuziTray:", .types = "v@:@", .function = @ptrCast(&on_click) },
        .{ .name = "gpuziMenu:", .types = "v@:@", .function = @ptrCast(&on_choice) },
    });
}

fn on_click(hearer: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    const event = send(Id, shared_application(), "currentEvent", .{});
    // VoiceOver presses it without any.
    const kind = if (event != null) send(usize, event, "type", .{}) else 0;
    const held = if (event != null) send(usize, event, "modifierFlags", .{}) else 0;
    const is_other = kind == right_went_up or held & held_control != 0;
    if (is_other and desktop.tray.menu != null) return desktop.tray.open_menu();
    desktop.books.tray.?.press();
    post_wake(shared_application());
}

fn on_choice(hearer: Id, _: objc.Selector, item: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.books.tray.?.choose(action_of(item) orelse return);
    post_wake(shared_application());
}
