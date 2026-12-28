//! A connection with an X11 server, with the names and the extensions that this uses. What it is
//! asked goes through here, and what it says is given back as plain bytes.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Connection = @import("library.zig").Connection;
const Library = @import("library.zig").Library;
const Part = @import("library.zig").Part;
const Protocol = @import("library.zig").Protocol;
const RawEvent = @import("library.zig").RawEvent;
const Screen = @import("screen.zig").Screen;
const flag_checked = @import("library.zig").flag_checked;
const assert = stdx.assert;

/// The names that the server numbers when it starts. Those that it always has are in `known`.
pub const Atom = enum {
    WM_PROTOCOLS,
    WM_DELETE_WINDOW,
    WM_CHANGE_STATE,
    WM_STATE,
    UTF8_STRING,
    TEXT,
    STRING,
    TARGETS,
    TIMESTAMP,
    INCR,
    CLIPBOARD,
    GPUZI_TRANSFER,
    GPUZI_TRANSFER_2,
    GPUZI_DROP,
    GPUZI_DROP_2,
    _MOTIF_WM_HINTS,
    _GTK_SHOW_WINDOW_MENU,
    _KDE_NET_WM_BLUR_BEHIND_REGION,
    _NET_ACTIVE_WINDOW,
    _NET_FRAME_EXTENTS,
    _NET_MOVERESIZE_WINDOW,
    _NET_STARTUP_ID,
    _NET_SUPPORTED,
    _NET_SUPPORTING_WM_CHECK,
    _NET_WM_CM_S0,
    _NET_WM_ICON,
    _NET_WM_ICON_NAME,
    _NET_WM_MOVERESIZE,
    _NET_WM_NAME,
    _NET_WM_PID,
    _NET_WM_PING,
    _NET_WM_STATE,
    _NET_WM_STATE_DEMANDS_ATTENTION,
    _NET_WM_STATE_FULLSCREEN,
    _NET_WM_STATE_HIDDEN,
    _NET_WM_STATE_MAXIMIZED_HORZ,
    _NET_WM_STATE_MAXIMIZED_VERT,
    _NET_WM_WINDOW_TYPE,
    _NET_WM_WINDOW_TYPE_DIALOG,
    _NET_WM_WINDOW_TYPE_NORMAL,
    _NET_WM_WINDOW_TYPE_POPUP_MENU,
    XdndActionCopy,
    XdndAware,
    XdndDrop,
    XdndEnter,
    XdndFinished,
    XdndLeave,
    XdndPosition,
    XdndSelection,
    XdndStatus,
    XdndTypeList,
    @"text/plain;charset=utf-8",
    @"text/plain",
    @"text/uri-list",
    @"image/png",
};

pub const known = struct {
    pub const primary = 1;
    pub const atom = 4;
    pub const cardinal = 6;
    pub const resource_manager = 23;
    pub const string = 31;
    pub const window = 33;
    pub const wm_hints = 35;
    pub const wm_name = 39;
    pub const wm_normal_hints = 40;
    pub const wm_size_hints = 41;
    pub const wm_class = 67;
    pub const wm_transient_for = 68;
};

pub const Extension = struct { major: u8, event_first: u8 };

/// What the server answered. It is given back with `deinit`.
pub const Answer = struct {
    memory: [*]align(4) u8,

    pub fn deinit(answer: Answer) void {
        std.c.free(answer.memory);
    }

    pub fn bytes(answer: Answer) []const u8 {
        const more = std.mem.bytesToValue(u32, answer.memory[4..8]);
        return answer.memory[0 .. 32 + @as(usize, more) * 4];
    }

    pub fn read(answer: Answer, comptime T: type, offset: usize) T {
        assert(offset + @sizeOf(T) <= 32);
        return wire.value(T, answer.bytes(), offset).?;
    }
};

/// What a window says of itself under one name.
pub const Property = struct {
    answer: Answer,

    pub fn deinit(property: Property) void {
        property.answer.deinit();
    }

    /// Zero when there is none.
    pub fn kind(property: Property) u32 {
        return property.answer.read(u32, 8);
    }

    /// How much is left after what was read.
    pub fn after(property: Property) u32 {
        return property.answer.read(u32, 12);
    }

    pub fn value(property: Property) []const u8 {
        const unit = property.answer.read(u8, 1) / 8;
        const size = @as(usize, property.answer.read(u32, 16)) * unit;
        const all = property.answer.bytes()[32..];
        return all[0..@min(size, all.len)];
    }

    /// One of its numbers, or null past the end.
    pub fn number(property: Property, index: usize) ?u32 {
        if (property.answer.read(u8, 1) != 32) return null;
        return wire.value(u32, property.value(), index * 4);
    }

    pub fn has(property: Property, wanted: u32) bool {
        var index: usize = 0;
        while (property.number(index)) |each| : (index += 1) if (each == wanted) return true;
        return false;
    }
};

pub const Server = struct {
    library: Library,
    connection: *Connection,
    screen: Screen,
    setup: [*]const u8,
    atoms: std.EnumArray(Atom, u32) = .initFill(0),
    /// The pointer with its wheels and its fingers.
    input: Extension = .{ .major = 0, .event_first = 0 },
    keyboard: Extension = .{ .major = 0, .event_first = 0 },
    /// Says when the screen takes a frame. Without it the time says it.
    frames: ?Extension = null,
    screens: ?Extension = null,
    /// Null in a server where every window hears the pointer.
    shapes: ?Extension = null,
    /// Keeps the screen on. Null in a server that never turns it off.
    sleep: ?Extension = null,

    const extension_names = .{
        .input = "XInputExtension",
        .keyboard = "XKEYBOARD",
        .frames = "Present",
        .screens = "RANDR",
        .shapes = "SHAPE",
        .sleep = "MIT-SCREEN-SAVER",
    };

    pub fn open(library: Library) !Server {
        var number: c_int = 0;
        const connection = library.xcb_connect(null, &number) orelse return error.ConnectFailed;
        errdefer library.xcb_disconnect(connection);
        if (library.xcb_connection_has_error(connection) != 0) return error.ConnectFailed;
        const setup = library.xcb_get_setup(connection);
        const size = @as(usize, std.mem.bytesToValue(u16, setup[6..8])) * 4 + 8;
        const index = std.math.cast(usize, number) orelse return error.ConnectFailed;
        var server: Server = .{
            .library = library,
            .connection = connection,
            .setup = setup,
            .screen = Screen.parse(setup[0..size], index) orelse return error.ConnectFailed,
        };
        try server.learn_names();
        return server;
    }

    pub fn close(server: *Server) void {
        server.library.xcb_disconnect(server.connection);
        server.* = undefined;
    }

    /// All the questions go first, so the server is waited for only once.
    fn learn_names(server: *Server) !void {
        const fields = @typeInfo(@TypeOf(extension_names)).@"struct".field_names;
        var extensions: [fields.len]c_uint = undefined;
        inline for (fields, &extensions) |field, *sequence| {
            const name = @field(extension_names, field);
            const request: wire.ShortText = .{ .head = .{ .major = 98 }, .size = name.len };
            sequence.* = server.start(&request, name);
        }
        var names: std.EnumArray(Atom, c_uint) = .initUndefined();
        for (std.enums.values(Atom)) |each| {
            const name = @tagName(each);
            const size: u16 = @intCast(name.len);
            const request: wire.ShortText = .{ .head = .{ .major = 16 }, .size = size };
            names.set(each, server.start(&request, name));
        }
        inline for (fields, extensions) |field, sequence| {
            const answer = server.finish(sequence) orelse return error.ConnectFailed;
            defer answer.deinit();
            const found: Extension = .{
                .major = answer.read(u8, 9),
                .event_first = answer.read(u8, 10),
            };
            const is_there = answer.read(u8, 8) != 0;
            // Every server of the last fifteen years has the first two.
            if (is_there) @field(server, field) = found else {
                if (@typeInfo(@FieldType(Server, field)) != .optional) return error.DesktopMissing;
            }
        }
        for (std.enums.values(Atom)) |each| {
            const answer = server.finish(names.get(each)) orelse return error.ConnectFailed;
            defer answer.deinit();
            server.atoms.set(each, answer.read(u32, 8));
        }
    }

    pub fn atom(server: *const Server, name: Atom) u32 {
        return server.atoms.get(name);
    }

    pub fn new_id(server: *const Server) u32 {
        return server.library.xcb_generate_id(server.connection);
    }

    /// Null when nothing else is here.
    pub fn next_event(server: *const Server) ?*RawEvent {
        return server.library.xcb_poll_for_event(server.connection);
    }

    pub fn is_lost(server: *const Server) bool {
        return server.library.xcb_connection_has_error(server.connection) != 0;
    }

    pub fn flush(server: *const Server) void {
        _ = server.library.xcb_flush(server.connection);
    }

    /// Something that has no answer. What goes wrong comes as an event, because a window of
    /// another program may be gone at any time.
    pub fn send(server: *const Server, request: anytype, tail: []const u8) void {
        _ = server.write(request, tail, 0, true);
    }

    /// The answer is waited for with `finish`.
    pub fn start(server: *const Server, request: anytype, tail: []const u8) c_uint {
        return server.write(request, tail, flag_checked, false);
    }

    /// Null when the server refused, or is gone.
    pub fn finish(server: *const Server, sequence: c_uint) ?Answer {
        var failure: ?*anyopaque = null;
        const found = server.library.xcb_wait_for_reply(server.connection, sequence, &failure);
        if (failure) |some| std.c.free(some);
        return .{ .memory = found orelse return null };
    }

    pub fn ask(server: *const Server, request: anytype, tail: []const u8) ?Answer {
        return server.finish(server.start(request, tail));
    }

    fn write(
        server: *const Server,
        request: anytype,
        tail: []const u8,
        flags: c_int,
        is_void: bool,
    ) c_uint {
        const head: []const u8 = std.mem.asBytes(request);
        comptime assert(@sizeOf(@typeInfo(@TypeOf(request)).pointer.child) % 4 == 0);
        const zeros: [4]u8 = @splat(0);
        // libxcb writes the first bytes, and uses the two places before what it is given.
        var room: [@sizeOf(@typeInfo(@TypeOf(request)).pointer.child)]u8 align(4) = undefined;
        @memcpy(&room, head);
        var parts: [5]Part = @splat(.{ .base = null, .len = 0 });
        parts[2] = .{ .base = &room, .len = room.len };
        parts[3] = .{ .base = tail.ptr, .len = tail.len };
        parts[4] = .{ .base = &zeros, .len = wire.padding(tail.len) };
        const protocol: Protocol = .{
            .count = 3,
            .opcode = room[0],
            .is_void = @intFromBool(is_void),
        };
        return server.library.xcb_send_request(server.connection, flags, parts[2..], &protocol);
    }

    pub fn set_numbers(
        server: *const Server,
        window: u32,
        property: u32,
        kind: u32,
        numbers: []const u32,
    ) void {
        server.set_property(window, property, kind, 32, std.mem.sliceAsBytes(numbers), .replace);
    }

    /// After the ones that are there, for what is too long to be written at once.
    pub fn add_numbers(
        server: *const Server,
        window: u32,
        property: u32,
        kind: u32,
        numbers: []const u32,
    ) void {
        server.set_property(window, property, kind, 32, std.mem.sliceAsBytes(numbers), .append);
    }

    pub fn set_text(
        server: *const Server,
        window: u32,
        property: u32,
        kind: u32,
        text: []const u8,
    ) void {
        server.set_property(window, property, kind, 8, text, .replace);
    }

    fn set_property(
        server: *const Server,
        window: u32,
        property: u32,
        kind: u32,
        format: u8,
        bytes: []const u8,
        mode: enum(u8) { replace = 0, append = 2 },
    ) void {
        server.send(&wire.ChangeProperty{
            .head = .{ .major = 18, .minor = @backingInt(mode) },
            .window = window,
            .property = property,
            .kind = kind,
            .format = format,
            .count = @intCast(bytes.len / (format / 8)),
        }, bytes);
    }

    pub fn delete_property(server: *const Server, window: u32, property: u32) void {
        server.send(&wire.Two{
            .head = .{ .major = 19 },
            .first = window,
            .second = property,
        }, "");
    }

    /// Null when the window is gone. `size_max` is cut to whole pieces of four bytes.
    pub fn get_property(
        server: *const Server,
        window: u32,
        property: u32,
        size_max: u32,
        then: enum { keep, delete },
    ) ?Property {
        return .{ .answer = server.ask(&wire.GetProperty{
            .head = .{ .major = 20, .minor = @intFromBool(then == .delete) },
            .window = window,
            .property = property,
            .length_max = size_max / 4,
        }, "") orelse return null };
    }

    /// Who has what was copied or is dragged. Zero for nobody.
    pub fn owner_of(server: *const Server, selection: u32) u32 {
        const answer = server.ask(&wire.One{
            .head = .{ .major = 23 },
            .id = selection,
        }, "") orelse return 0;
        defer answer.deinit();
        return answer.read(u32, 8);
    }

    /// Returns once the server did all that it was asked.
    pub fn sync(server: *const Server) void {
        const get_focus = 43;
        const answer = server.ask(&wire.Head{ .major = get_focus }, "") orelse return;
        answer.deinit();
    }

    /// Whether a window hears the pointer. Without it, what is behind does.
    pub fn take_input(server: *const Server, window: u32, takes_input: bool) void {
        const shapes = server.shapes orelse return;
        // Without a picture for it, the shape is the whole window again. Without any rectangle,
        // it is nothing.
        if (takes_input) return server.send(&wire.ShapeMask{
            .head = .{ .major = shapes.major, .minor = 2 },
            .window = window,
        }, "");
        server.send(&wire.Shape{
            .head = .{ .major = shapes.major, .minor = 1 },
            .window = window,
        }, "");
    }

    /// Five numbers for another program, or for the desktop when `to` is the root.
    pub fn tell(
        server: *const Server,
        to: u32,
        window: u32,
        kind: Atom,
        numbers: [5]u32,
    ) void {
        var event: [32]u8 = @splat(0);
        event[0] = client_message;
        event[1] = 32;
        event[4..8].* = @bitCast(window);
        event[8..12].* = @bitCast(server.atom(kind));
        event[12..32].* = @bitCast(numbers);
        // The desktop hears what is sent to the root only with these two.
        const substructure = 1 << 19 | 1 << 20;
        server.send_event(to, if (to == server.screen.root) substructure else 0, event);
    }

    /// Of a window of another program: when it goes away, and what changes in its properties. Each
    /// time says all that is wanted of it.
    pub fn watch(server: *const Server, window: u32, is_on: bool) void {
        const structure: u32 = 1 << 17;
        const properties: u32 = 1 << 22;
        const events = if (is_on) structure | properties else 0;
        server.send(&wire.Change{
            .head = .{ .major = 2 },
            .id = window,
            .mask = 1 << 11,
        }, std.mem.asBytes(&events));
    }

    pub fn send_event(server: *const Server, to: u32, mask: u32, event: [32]u8) void {
        server.send(&wire.SendEvent{
            .head = .{ .major = 25 },
            .to = to,
            .mask = mask,
            .event = event,
        }, "");
    }

    const client_message = 33;
};
