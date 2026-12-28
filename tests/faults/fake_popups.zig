//! Where the fake compositor puts each popup, from what the app says with its `xdg_positioner`, and
//! a pointer that rests over the window.
//!
//! The screen may end close to the window. Then a popup is moved up, as a desktop does, perhaps to
//! under the pointer. The pointer goes to it unless its surface lets the input through.

const std = @import("std");
const blame = @import("calls.zig").blame;
const fake_wayland = @import("fake_wayland.zig");
const Argument = fake_wayland.Argument;
const Proxy = fake_wayland.Proxy;
const send = fake_wayland.send;

/// Of the whole test, because each one that opens is another.
const popups_max = 32;

pub const Popup = struct {
    object: *Proxy,
    xdg_surface: *Proxy,
    /// Its first corner, from the one of the window.
    place: [2]i32,
    size: [2]i32,
    /// Where it was asked for, wherever the screen ends.
    wanted: [2]i32,
    /// The app wants to hear when the desktop has to put it somewhere else.
    is_reactive: bool,
    is_configured: bool = false,
    /// It was asked to be somewhere else. It goes there with the first image after the app took
    /// the answer.
    next: ?struct {
        place: [2]i32,
        size: [2]i32,
        state: enum { asked, answered, taken } = .asked,
        /// Not by the app: the screen ends somewhere else now.
        is_of_desk: bool = false,
    } = null,
    /// It has an image, so it is on the screen.
    is_seen: bool = false,

    fn holds(popup: *const Popup, point: [2]i32) bool {
        for (point, popup.place, popup.size) |at, start, length| {
            if (at < start or at >= start + length) return false;
        }
        return true;
    }

    /// Whether it neither covers a part of the window nor is beside it. With only a corner in
    /// common it is not beside it.
    fn is_apart(popup: *const Popup, window: [2]i32) bool {
        var touch_count: u32 = 0;
        for (popup.place, popup.size, window) |start, length, side| {
            if (start > side or start + length < 0) return true;
            touch_count += @intFromBool(start == side or start + length == 0);
        }
        return touch_count == 2;
    }
};

/// What was said to the last positioner.
const Asked = struct {
    size: [2]i32 = .{ 0, 0 },
    /// The first corner of the anchor, and its size.
    anchor: [4]i32 = @splat(0),
    offset: [2]i32 = .{ 0, 0 },
    is_reactive: bool = false,
};

pub const Desk = struct {
    /// The size of the window, when the test says it.
    window: ?[2]i32 = null,
    /// How far under the start of the window the screen ends.
    bottom: ?i32 = null,
    /// Where the pointer rests, from the corner of the window. Null for the mouse that moves.
    pointer: ?[2]i32 = null,
    /// The surface that the pointer is in, and where in it.
    over: ?*Proxy = null,
    at: [2]i32 = .{ 0, 0 },
    asked: Asked = .{},
    popups: [popups_max]Popup = undefined,
    /// How many were opened in all.
    popup_count: u32 = 0,

    /// The one with this number of those that are open now.
    pub fn open_one(shown: *Desk, number: u32) ?*Popup {
        var left = number;
        for (shown.popups[0..shown.popup_count]) |*popup| {
            if (!popup.object.alive) continue;
            if (left == 0) return popup;
            left -= 1;
        }
        return null;
    }
};

pub var desk: Desk = .{};

/// Every request goes through here too, with the object that it created.
pub fn hear(proxy: *Proxy, opcode: u32, arguments: ?[*]Argument, created: ?*Proxy) void {
    const set_reactive = 7;
    const is_positioner = std.mem.eql(u8, proxy.name, "xdg_positioner");
    // The only one that says something without arguments.
    if (is_positioner and opcode == set_reactive) desk.asked.is_reactive = true;
    const some = arguments orelse return;
    const Object = enum {
        xdg_wm_base,
        xdg_positioner,
        xdg_surface,
        xdg_popup,
        zwlr_layer_surface_v1,
        wl_region,
        wl_surface,
        wp_viewporter,
        wp_viewport,
    };
    switch (std.meta.stringToEnum(Object, proxy.name) orelse return) {
        .wp_viewporter => if (opcode == 1) {
            if (created) |viewport| viewport.surface = proxy_of(some[1]);
        },
        .wp_viewport => if (opcode == 2) {
            proxy.surface.?.destination = .{ some[0].number, some[1].number };
        },
        .xdg_wm_base => switch (opcode) {
            1 => desk.asked = .{},
            2 => if (created) |xdg_surface| {
                xdg_surface.surface = proxy_of(some[1]);
            },
            else => {},
        },
        .xdg_positioner => hear_positioner(opcode, some),
        .xdg_surface => switch (opcode) {
            2 => {
                const popup = created orelse return;
                popup.parent = proxy_of(some[1]);
                open(proxy, popup);
            },
            4 => if (popup_of(proxy.surface.?)) |popup| if (popup.next) |*next| {
                if (next.state == .answered) next.state = .taken;
            },
            else => {},
        },
        // The other way to say what a popup is of.
        .zwlr_layer_surface_v1 => if (opcode == 5) {
            proxy_of(some[0]).?.parent = proxy;
        },
        .xdg_popup => if (opcode == 2) {
            const popup = popup_of_object(proxy).?;
            // Only one that is shown may move.
            if (!popup.is_seen) blame("xdg_popup");
            popup.wanted = place_asked();
            popup.is_reactive = desk.asked.is_reactive;
            popup.next = .{
                .place = on_screen(popup.wanted, desk.asked.size),
                .size = desk.asked.size,
            };
        },
        .wl_region => if (opcode == 1) {
            proxy.is_empty = false;
        },
        // Without a region it takes all of it. It counts from the next commit on.
        .wl_surface => if (opcode == 5) {
            const region = proxy_of(some[0]);
            proxy.next_takes_input = if (region) |given| !given.is_empty else true;
        },
    }
}

fn hear_positioner(opcode: u32, arguments: [*]const Argument) void {
    const asked = &desk.asked;
    switch (opcode) {
        1 => asked.size = .{ signed(arguments[0]), signed(arguments[1]) },
        2 => for (&asked.anchor, arguments[0..4]) |*length, argument| {
            length.* = signed(argument);
        },
        6 => asked.offset = .{ signed(arguments[0]), signed(arguments[1]) },
        else => {},
    }
}

/// Down and to the right from the first corner of the anchor, as the app always asks.
fn place_asked() [2]i32 {
    const asked = &desk.asked;
    if (desk.window) |window| for (0..2) |axis| {
        // A real compositor may end the connection.
        const start = asked.anchor[axis];
        if (start < 0 or start + asked.anchor[axis + 2] > window[axis]) blame("xdg_positioner");
    };
    return .{ asked.anchor[0] + asked.offset[0], asked.anchor[1] + asked.offset[1] };
}

/// It is moved up when it does not fit.
fn on_screen(place: [2]i32, size: [2]i32) [2]i32 {
    const bottom = desk.bottom orelse return place;
    return .{ place[0], @min(place[1], bottom - size[1]) };
}

fn open(xdg_surface: *Proxy, object: *Proxy) void {
    xdg_surface.surface.?.is_of_popup = true;
    desk.popups[desk.popup_count] = .{
        .object = object,
        .xdg_surface = xdg_surface,
        .place = on_screen(place_asked(), desk.asked.size),
        .size = desk.asked.size,
        .wanted = place_asked(),
        .is_reactive = desk.asked.is_reactive,
    };
    desk.popup_count += 1;
}

/// Of the surface of a popup, with the size of its new image, if there is one.
pub fn commit(surface: *Proxy, image: ?[2]u32) void {
    surface.takes_input = surface.next_takes_input;
    const size = image orelse return;
    surface.image = size;
    // A real compositor ends the connection when the part leaves the image.
    if (surface.part) |part| {
        if (part[0] > size[0] or part[1] > size[1]) blame("wp_viewport");
    }
    const popup = popup_of(surface) orelse return blame("wl_surface");
    if (!popup.is_configured) blame("xdg_surface");
    popup.is_seen = true;
    const next = popup.next orelse return;
    if (next.state != .taken) return;
    popup.place = next.place;
    popup.size = next.size;
    popup.next = null;
}

fn popup_of_object(object: *const Proxy) ?*Popup {
    for (desk.popups[0..desk.popup_count]) |*popup| if (popup.object == object) return popup;
    return null;
}

fn popup_of(surface: *const Proxy) ?*Popup {
    for (desk.popups[0..desk.popup_count]) |*popup| {
        if (popup.object.alive and popup.xdg_surface.surface == surface) return popup;
    }
    return null;
}

/// Answers the popups that wait, and tells who has the pointer now.
pub fn act() void {
    for (desk.popups[0..desk.popup_count]) |*popup| {
        if (!popup.object.alive) continue;
        if (popup.is_seen and popup.is_reactive and popup.next == null) {
            const place = on_screen(popup.wanted, popup.size);
            if (!std.meta.eql(place, popup.place)) {
                popup.next = .{ .place = place, .size = popup.size, .is_of_desk = true };
            }
        }
        if (popup.next) |*next| if (next.state == .asked) {
            next.state = .answered;
            if (!next.is_of_desk) send(popup.object, 2, &.{.{ .number = 0 }});
            send(popup.object, 0, &.{
                of(next.place[0]), of(next.place[1]), of(next.size[0]), of(next.size[1]),
            });
            send(popup.xdg_surface, 0, &.{.{ .number = 9 }});
        };
        if (popup.is_configured) continue;
        popup.is_configured = true;
        // The protocol wants every popup to touch its window, and the desktop of GNOME looks.
        if (desk.window) |window| if (popup.is_apart(window)) {
            send(popup.object, 1, &.{});
            continue;
        };
        send(popup.object, 0, &.{
            of(popup.place[0]), of(popup.place[1]), of(popup.size[0]), of(popup.size[1]),
        });
        send(popup.xdg_surface, 0, &.{.{ .number = 8 }});
    }
    const point = desk.pointer orelse return;
    if (fake_wayland.find("wl_pointer") == null) {
        const pointer = 1;
        send(fake_wayland.find("wl_seat") orelse return, 0, &.{.{ .number = pointer }});
    }
    rest(point);
}

fn rest(point: [2]i32) void {
    const pointer = fake_wayland.find("wl_pointer") orelse return;
    // The one of the window comes before those of its popups.
    const window = fake_wayland.find("xdg_surface") orelse return;
    var surface = window.surface.?;
    var corner: [2]i32 = .{ 0, 0 };
    // The last one is over the others.
    for (desk.popups[0..desk.popup_count]) |*popup| {
        if (!popup.object.alive or !popup.is_seen or !popup.holds(point)) continue;
        const own = popup.xdg_surface.surface.?;
        if (!own.takes_input) continue;
        surface = own;
        corner = popup.place;
    }
    const at: [2]i32 = .{ point[0] - corner[0], point[1] - corner[1] };
    defer desk.at = at;
    // Numbers with 8 bits after the point.
    const x = of(at[0] * 256);
    const y = of(at[1] * 256);
    if (desk.over == surface) {
        // It is somewhere else in what moved under it.
        if (!std.meta.eql(desk.at, at)) send(pointer, 2, &.{ .{ .number = 1 }, x, y });
        return;
    }
    const serial: Argument = .{ .number = 1 };
    if (desk.over) |before| send(pointer, 1, &.{ serial, .{ .pointer = before } });
    desk.over = surface;
    send(pointer, 0, &.{ serial, .{ .pointer = surface }, x, y });
}

fn proxy_of(argument: Argument) ?*Proxy {
    return @ptrCast(@alignCast(@constCast(argument.pointer)));
}

fn of(number: i32) Argument {
    return .{ .number = @bitCast(number) };
}

fn signed(argument: Argument) i32 {
    return @bitCast(argument.number);
}
