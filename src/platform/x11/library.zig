//! The part of libxcb and of the X11 half of xkbcommon that this uses. They are opened the first
//! time that a window of X11 is wanted, so an app in Wayland loads none of it (ADR 0134).

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");

pub const Connection = opaque {};

/// As libxcb gives it. What is longer goes on after these 36 bytes.
pub const RawEvent = extern struct {
    bytes: [32]u8 align(4),
    /// It writes its own number in the middle of the long ones.
    sequence: u32,
};

pub const Part = extern struct { base: ?[*]const u8, len: c_ulong };
pub const Protocol = extern struct {
    count: c_ulong,
    /// Always null: which extension it is for is already in its first byte.
    extension: ?*anyopaque = null,
    opcode: u8,
    is_void: u8,
};

pub const flag_checked = 1;

/// A table instead of the functions themselves, so a test can be the server.
pub const Library = struct {
    xcb_connect: *const fn (?[*:0]const u8, ?*c_int) callconv(.c) ?*Connection,
    xcb_disconnect: *const fn (*Connection) callconv(.c) void,
    xcb_connection_has_error: *const fn (*Connection) callconv(.c) c_int,
    xcb_get_file_descriptor: *const fn (*Connection) callconv(.c) c_int,
    xcb_get_setup: *const fn (*Connection) callconv(.c) [*]const u8,
    xcb_generate_id: *const fn (*Connection) callconv(.c) u32,
    xcb_flush: *const fn (*Connection) callconv(.c) c_int,
    xcb_poll_for_event: *const fn (*Connection) callconv(.c) ?*RawEvent,
    xcb_poll_for_queued_event: *const fn (*Connection) callconv(.c) ?*RawEvent,
    xcb_send_request: *const fn (
        *Connection,
        c_int,
        [*]Part,
        *const Protocol,
    ) callconv(.c) c_uint,
    xcb_wait_for_reply: *const fn (
        *Connection,
        c_uint,
        ?*?*anyopaque,
    ) callconv(.c) ?[*]align(4) u8,

    pub fn open() ?Library {
        return open_table(Library, "libxcb.so.1");
    }
};

/// How the keyboard of the server is read, whose layout comes in many messages.
pub const KeyboardLibrary = struct {
    xkb_x11_setup_xkb_extension: *const fn (
        *Connection,
        u16,
        u16,
        c_int,
        ?*u16,
        ?*u16,
        ?*u8,
        ?*u8,
    ) callconv(.c) c_int,
    xkb_x11_get_core_keyboard_device_id: *const fn (*Connection) callconv(.c) i32,
    xkb_x11_keymap_new_from_device: *const fn (
        *anyopaque,
        *Connection,
        i32,
        c_int,
    ) callconv(.c) ?*anyopaque,

    pub fn open() ?KeyboardLibrary {
        return open_table(KeyboardLibrary, "libxkbcommon-x11.so.0");
    }
};

/// The shapes of the pointer in the theme of the person. Without it the pointer keeps one shape.
pub const CursorLibrary = struct {
    xcb_cursor_context_new: *const fn (
        *Connection,
        *const anyopaque,
        *?*anyopaque,
    ) callconv(.c) c_int,
    xcb_cursor_load_cursor: *const fn (*anyopaque, [*:0]const u8) callconv(.c) u32,
    xcb_cursor_context_free: *const fn (*anyopaque) callconv(.c) void,

    pub fn open() ?CursorLibrary {
        return open_table(CursorLibrary, "libxcb-cursor.so.0");
    }
};

/// It stays open until the app ends: opening it again is free.
fn open_table(comptime Table: type, name: [:0]const u8) ?Table {
    if (builtin.os.tag != .linux) return null;
    const handle = std.c.dlopen(name, .{ .NOW = true }) orelse {
        // The shapes of the pointer may be missing. Without the others there is no window.
        if (Table != CursorLibrary) stdx.log.warn("X11 needs {s}, which is not installed", .{name});
        return null;
    };
    var table: Table = undefined;
    inline for (@typeInfo(Table).@"struct".field_names) |field| {
        const found = std.c.dlsym(handle, field) orelse return null;
        @field(table, field) = @ptrCast(@alignCast(found));
    }
    return table;
}
