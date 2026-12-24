//! Where the fake compositor puts each popup, from what the app says with its `xdg_positioner`.

const std = @import("std");
const blame = @import("calls.zig").blame;
const fake_wayland = @import("fake_wayland.zig");
const Argument = fake_wayland.Argument;
const Proxy = fake_wayland.Proxy;

/// Of the whole test, because each one that opens is another.
const popups_max = 32;

pub const Popup = struct {
    object: *Proxy,
    /// Its first corner, from the one of the window.
    place: [2]i32,
    size: [2]i32,
};

/// What was said to the last positioner.
const Asked = struct {
    size: [2]i32 = .{ 0, 0 },
    /// The first corner of the anchor, and its size.
    anchor: [4]i32 = @splat(0),
    offset: [2]i32 = .{ 0, 0 },
};

pub const Desk = struct {
    /// The size of the window, when the test says it.
    window: ?[2]i32 = null,
    asked: Asked = .{},
    popups: [popups_max]Popup = undefined,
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
    const some = arguments orelse return;
    if (std.mem.eql(u8, proxy.name, "xdg_wm_base")) {
        const create_positioner = 1;
        if (opcode == create_positioner) desk.asked = .{};
    } else if (std.mem.eql(u8, proxy.name, "xdg_positioner")) {
        hear_positioner(opcode, some);
    } else if (std.mem.eql(u8, proxy.name, "xdg_surface")) {
        const get_popup = 2;
        if (opcode == get_popup) open(created orelse return);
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

/// The app always asks for the first corner of the anchor, and for a popup that goes down and to
/// the right from there.
fn open(object: *Proxy) void {
    const asked = &desk.asked;
    if (desk.window) |window| for (0..2) |axis| {
        // A real compositor may end the connection.
        const start = asked.anchor[axis];
        if (start < 0 or start + asked.anchor[axis + 2] > window[axis]) blame("xdg_positioner");
    };
    desk.popups[desk.popup_count] = .{
        .object = object,
        .place = .{ asked.anchor[0] + asked.offset[0], asked.anchor[1] + asked.offset[1] },
        .size = asked.size,
    };
    desk.popup_count += 1;
}

fn signed(argument: Argument) i32 {
    return @bitCast(argument.number);
}
