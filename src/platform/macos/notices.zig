//! The notices of an app with a bundle, through the center of the system. Without a bundle there is
//! no center, and the app hears that its notice closed, as on a Linux without notices.
//!
//! The person decides whether they want them. The system asks them the first time that the app
//! shows one, and from then on it answers by itself. What the center says comes from any thread, so
//! it is passed to the first one.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const Books = @import("../desktop.zig").Desktop;
const Id = objc.Id;
const MacDesktop = @import("desktop.zig").MacDesktop;
const clean = @import("../desktop.zig").clean;
const notices_max = @import("../desktop.zig").notices_max;
const objc = stdx.objc;
const post_wake = @import("window.zig").post_wake;
const send = objc.send;
const text_of = objc.text_of;
const assert = stdx.assert;

extern const UNNotificationDefaultActionIdentifier: Id;
extern const _NSConcreteStackBlock: opaque {};

/// The first question covers later notices too, even when the first one is quiet.
const wants_sound: usize = 1 << 1;
const wants_alerts: usize = 1 << 2;
/// `UNNotificationCategoryOptionCustomDismissAction`: it is told when the person takes it away.
const tells_end: usize = 1 << 0;
/// In the list, and over what is there, also while the app is the one in use.
const show_always: usize = 1 << 3 | 1 << 4;
const level_passive: usize = 0;
const level_active: usize = 1;

pub const MacNotices = struct {
    /// Gives the center, or null when the app may have none. A test gives one of its own.
    find_center: *const fn () Id = &center_of_app,
    center: Id = null,
    /// Who hears the center. It stays for a late call when all this is gone.
    hearer: Id = null,
    /// In the same places as in the books.
    slots: [notices_max]Slot = @splat(.{}),
    /// The person did not answer yet, or the system for them.
    is_asking: bool = false,
    /// The person pressed a notice, so its window comes to the front.
    raises: bool = false,

    const Slot = struct {
        ticket: u32 = 0,
        /// Until the center gets it.
        request: Id = null,
        /// Its buttons, which the center knows apart.
        category: Id = null,

        fn forget(slot: *Slot) void {
            objc.release(slot.request);
            objc.release(slot.category);
            slot.* = .{};
        }
    };

    pub fn deinit(notices: *MacNotices) void {
        for (&notices.slots) |*slot| slot.forget();
        if (notices.hearer) |hearer| {
            send(void, notices.center, "setDelegate:", .{@as(Id, null)});
            objc.set_owner(hearer, null);
            objc.release(hearer);
        }
        objc.release(notices.center);
        notices.* = undefined;
    }

    /// `ticket` is already in the books, which say that it closed: nobody else shows it. False when
    /// that is so.
    pub fn show(notices: *MacNotices, books: *Books, ticket: u32, notice: stdx.Notice) bool {
        if (notices.center == null and !notices.connect()) return false;
        const index = index_of(books, ticket).?;
        const slot = &notices.slots[index];
        slot.forget();
        slot.* = .{
            .ticket = ticket,
            .request = objc.retain(request_for(ticket, notice)),
            .category = objc.retain(category_for(ticket, notice)),
        };
        books.notices[index].state = .elsewhere;
        notices.tell_categories(books);
        if (!notices.is_asking) {
            notices.is_asking = true;
            const handler: Handler = .{
                .invoke = @ptrCast(&on_permission),
                .hearer = objc.retain(notices.hearer),
            };
            const name = "requestAuthorizationWithOptions:completionHandler:";
            send(void, notices.center, name, .{ wants_alerts | wants_sound, &handler });
        }
        return true;
    }

    /// Asks the system, and never the person, whether the app may show notices. False when there is
    /// no center, so that it may not.
    pub fn ask_access(notices: *MacNotices) bool {
        if (notices.center == null and !notices.connect()) return false;
        const handler: Handler = .{
            .invoke = @ptrCast(&on_access),
            .hearer = objc.retain(notices.hearer),
        };
        send(void, notices.center, "getNotificationSettingsWithCompletionHandler:", .{&handler});
        return true;
    }

    fn connect(notices: *MacNotices) bool {
        const center = notices.find_center() orelse return false;
        notices.center = objc.retain(center);
        notices.hearer = send(Id, send(Id, hearer_class(), "alloc", .{}), "init", .{});
        send(void, center, "setDelegate:", .{notices.hearer});
        return true;
    }

    /// The center has only one list of them, and a notice without its own loses its buttons.
    fn tell_categories(notices: *MacNotices, books: *const Books) void {
        const all = send(Id, objc.class("NSMutableSet"), "set", .{});
        for (&notices.slots, &books.notices) |*slot, *shown| {
            if (slot.ticket == 0) continue;
            if (shown.ticket != slot.ticket) {
                slot.forget();
            } else send(void, all, "addObject:", .{slot.category});
        }
        send(void, notices.center, "setNotificationCategories:", .{all});
    }

    /// Takes it away. The app still hears that it closed.
    pub fn close(notices: *MacNotices, books: *Books, ticket: u32) void {
        const index = index_of(books, ticket) orelse return;
        const slot = &notices.slots[index];
        if (slot.ticket != ticket) return;
        if (slot.request == null) {
            const ids = send(Id, objc.class("NSArray"), "arrayWithObject:", .{name_of(ticket)});
            const center = notices.center;
            send(void, center, "removePendingNotificationRequestsWithIdentifiers:", .{ids});
            send(void, center, "removeDeliveredNotificationsWithIdentifiers:", .{ids});
        }
        books.notices[index].close();
        slot.forget();
    }

    // What the center said, in the first thread.

    pub fn hear_permission(notices: *MacNotices, books: *Books, is_given: bool) void {
        notices.is_asking = false;
        for (&notices.slots, &books.notices) |*slot, *shown| {
            const request = slot.request orelse continue;
            // Many others came later, and nobody hears this one any more.
            if (shown.ticket != slot.ticket) continue;
            slot.request = null;
            defer objc.release(request);
            if (!is_given) {
                shown.close();
                continue;
            }
            const handler: Handler = .{
                .invoke = @ptrCast(&on_added),
                .hearer = objc.retain(notices.hearer),
                .ticket = slot.ticket,
            };
            const name = "addNotificationRequest:withCompletionHandler:";
            send(void, notices.center, name, .{ request, &handler });
        }
    }

    pub fn hear_failure(_: *MacNotices, books: *Books, ticket: u32) void {
        const index = index_of(books, ticket) orelse return;
        books.notices[index].close();
    }

    /// The person did something with it, and then it is not there any more.
    pub fn hear_response(notices: *MacNotices, books: *Books, name: []const u8, what: Id) void {
        const index = index_of(books, ticket_of(name) orelse return) orelse return;
        const shown = &books.notices[index];
        if (shown.state == .closed) return;
        shown.close();
        const key = objc.bytes_of(what);
        const default = UNNotificationDefaultActionIdentifier;
        if (objc.is_yes(send(objc.Bool, what, "isEqual:", .{default}))) {
            shown.pressed = .{ .is_button = false };
            notices.raises = true;
        } else if (key.len == 1 and key[0] -% '0' < stdx.Notice.buttons_max) {
            shown.pressed = .{ .is_button = true, .button = key[0] - '0' };
        }
    }
};

fn index_of(books: *const Books, ticket: u32) ?usize {
    assert(ticket != 0);
    return for (&books.notices, 0..) |*shown, index| {
        if (shown.ticket == ticket) break index;
    } else null;
}

/// One of another run of the app may still be on the screen, so the process is in the name.
fn name_of(ticket: u32) Id {
    var room: [40]u8 = undefined;
    const words = .{ std.c.getpid(), ticket };
    return text_of(std.fmt.bufPrint(&room, "gpuzi.{d}.{d}", words) catch unreachable);
}

fn ticket_of(name: []const u8) ?u32 {
    const at = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    const ticket = std.fmt.parseInt(u32, name[at + 1 ..], 10) catch return null;
    if (ticket == 0) return null;
    return if (std.mem.eql(u8, name, objc.bytes_of(name_of(ticket)))) ticket else null;
}

fn request_for(ticket: u32, notice: stdx.Notice) Id {
    var room: [1 << 10]u8 = undefined;
    const content = objc.new("UNMutableNotificationContent");
    defer objc.release(content);
    send(void, content, "setTitle:", .{text_of(clean(&room, notice.title, .as_it_is))});
    // Only the desktops of Linux read marks here.
    send(void, content, "setBody:", .{text_of(clean(&room, notice.body, .as_it_is))});
    send(void, content, "setCategoryIdentifier:", .{name_of(ticket)});
    if (notice.sound == .system) {
        const sound = send(Id, objc.class("UNNotificationSound"), "defaultSound", .{});
        send(void, content, "setSound:", .{sound});
    }
    // More than that needs a permission that Apple gives.
    const level = if (notice.urgency == .low) level_passive else level_active;
    send(void, content, "setInterruptionLevel:", .{level});
    const name = "requestWithIdentifier:content:trigger:";
    return send(Id, objc.class("UNNotificationRequest"), name, .{
        name_of(ticket), content, @as(Id, null),
    });
}

fn category_for(ticket: u32, notice: stdx.Notice) Id {
    var room: [1 << 10]u8 = undefined;
    const buttons = send(Id, objc.class("NSMutableArray"), "array", .{});
    const plain: usize = 0;
    for (notice.buttons, 0..) |button, index| {
        const action = send(
            Id,
            objc.class("UNNotificationAction"),
            "actionWithIdentifier:title:options:",
            .{
                text_of(&.{'0' + @as(u8, @intCast(index))}),
                text_of(clean(&room, button, .as_it_is)),
                plain,
            },
        );
        send(void, buttons, "addObject:", .{action});
    }
    const name = "categoryWithIdentifier:actions:intentIdentifiers:options:";
    return send(Id, objc.class("UNNotificationCategory"), name, .{
        name_of(ticket), buttons, send(Id, objc.class("NSArray"), "array", .{}), tells_end,
    });
}

/// Asking for it without a bundle ends the program.
fn center_of_app() Id {
    const bundle = send(Id, objc.class("NSBundle"), "mainBundle", .{});
    if (send(Id, bundle, "bundleIdentifier", .{}) == null) return null;
    const path = objc.bytes_of(send(Id, bundle, "bundlePath", .{}));
    if (!std.mem.endsWith(u8, path, ".app")) return null;
    // No test asks the person for anything.
    assert(!builtin.is_test);
    const center = objc.class("UNUserNotificationCenter");
    return send(Id, center, "currentNotificationCenter", .{});
}

/// A block of ours, which the center copies as it is.
const Handler = extern struct {
    isa: *const anyopaque = &_NSConcreteStackBlock,
    flags: c_int = 0,
    reserved: c_int = 0,
    invoke: *const fn () callconv(.c) void,
    descriptor: *const Descriptor = &.{ .size = @sizeOf(Handler) },
    /// Kept for this one call.
    hearer: Id,
    ticket: u32 = 0,

    const Descriptor = extern struct { reserved: c_ulong = 0, size: c_ulong };
};

fn on_permission(handler: *const Handler, is_given: objc.Bool, _: Id) callconv(.c) void {
    const pool: objc.Pool = .start();
    defer pool.end();
    defer objc.release(handler.hearer);
    const answer = send(Id, objc.class("NSNumber"), "numberWithBool:", .{is_given});
    pass(handler.hearer, objc.selector("gpuziPermission:"), answer);
}

/// `UNNotificationSettings`, which is only there during the call.
fn on_access(handler: *const Handler, said: Id) callconv(.c) void {
    const pool: objc.Pool = .start();
    defer pool.end();
    defer objc.release(handler.hearer);
    const status = send(isize, said, "authorizationStatus", .{});
    const number = send(Id, objc.class("NSNumber"), "numberWithInteger:", .{status});
    pass(handler.hearer, objc.selector("gpuziAccess:"), number);
}

fn on_added(handler: *const Handler, failure: Id) callconv(.c) void {
    const pool: objc.Pool = .start();
    defer pool.end();
    defer objc.release(handler.hearer);
    if (failure == null) return;
    const number = send(Id, objc.class("NSNumber"), "numberWithUnsignedInt:", .{handler.ticket});
    pass(handler.hearer, objc.selector("gpuziNotShown:"), number);
}

/// To the first thread, without waiting for it.
pub fn pass(hearer: Id, name: objc.Selector, what: Id) void {
    send(void, hearer, "performSelectorOnMainThread:withObject:waitUntilDone:", .{
        name, what, objc.bool_of(false),
    });
}

fn hearer_class() objc.Class {
    const on_news = "v@:@";
    return objc.define("GpuziNotices", "NSObject", &.{
        .{
            .name = "userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:",
            .types = "v@:@@@?",
            .function = @ptrCast(&on_response),
        },
        .{
            .name = "userNotificationCenter:willPresentNotification:withCompletionHandler:",
            .types = "v@:@@@?",
            .function = @ptrCast(&on_present),
        },
        .{ .name = "gpuziPermission:", .types = on_news, .function = @ptrCast(&told_permission) },
        .{ .name = "gpuziAccess:", .types = on_news, .function = @ptrCast(&told_access) },
        .{ .name = "gpuziNotShown:", .types = on_news, .function = @ptrCast(&told_failure) },
        .{ .name = "gpuziResponse:", .types = on_news, .function = @ptrCast(&told_response) },
    });
}

/// A block of the system, which is called once.
fn Block(comptime Function: type) type {
    return extern struct {
        isa: *const anyopaque,
        flags: c_int,
        reserved: c_int,
        invoke: *const Function,
    };
}

const Done = Block(fn (*const anyopaque) callconv(.c) void);
const Present = Block(fn (*const anyopaque, usize) callconv(.c) void);

fn on_response(
    hearer: Id,
    _: objc.Selector,
    _: Id,
    response: Id,
    done: *const Done,
) callconv(.c) void {
    const notification = send(Id, response, "notification", .{});
    const name = send(Id, send(Id, notification, "request", .{}), "identifier", .{});
    const both = [_]Id{ name, send(Id, response, "actionIdentifier", .{}) };
    const said = send(Id, objc.class("NSArray"), "arrayWithObjects:count:", .{
        @as([*]const Id, &both), both.len,
    });
    pass(hearer, objc.selector("gpuziResponse:"), said);
    done.invoke(done);
}

fn on_present(
    _: Id,
    _: objc.Selector,
    _: Id,
    notification: Id,
    answer: *const Present,
) callconv(.c) void {
    const request = send(Id, notification, "request", .{});
    const content = send(Id, request, "content", .{});
    // UNNotificationPresentationOptionSound applies only to the notice being shown.
    const plays: usize = if (send(Id, content, "sound", .{}) != null) 1 << 1 else 0;
    answer.invoke(answer, show_always | plays);
}

fn told_permission(hearer: Id, _: objc.Selector, answer: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    const is_given = objc.is_yes(send(objc.Bool, answer, "boolValue", .{}));
    desktop.notices.hear_permission(&desktop.books, is_given);
    desktop.hear_access(if (is_given) .allowed else .blocked);
    wake();
}

fn told_access(hearer: Id, _: objc.Selector, number: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    desktop.hear_access(switch (send(isize, number, "integerValue", .{})) {
        // `UNAuthorizationStatusNotDetermined` and `UNAuthorizationStatusDenied`. The others are
        // three ways to say yes.
        0 => .unknown,
        1 => .blocked,
        else => .allowed,
    });
    wake();
}

fn told_failure(hearer: Id, _: objc.Selector, number: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    const ticket = send(c_uint, number, "unsignedIntValue", .{});
    desktop.notices.hear_failure(&desktop.books, ticket);
    wake();
}

fn told_response(hearer: Id, _: objc.Selector, said: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, hearer) orelse return;
    const name = objc.bytes_of(send(Id, said, "objectAtIndex:", .{@as(usize, 0)}));
    const what = send(Id, said, "objectAtIndex:", .{@as(usize, 1)});
    desktop.notices.hear_response(&desktop.books, name, what);
    wake();
}

/// The wait does not end by itself after a call like these.
pub fn wake() void {
    post_wake(send(Id, objc.class("NSApplication"), "sharedApplication", .{}));
}

test {
    _ = @import("notices_test.zig");
}
