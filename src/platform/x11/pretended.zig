//! A server of X11 for the tests, which keeps what it is asked and answers what it is told to. Only
//! one test uses it at a time, because the functions of libxcb know nothing but a connection.

const std = @import("std");
const wire = @import("wire.zig");
const Connection = @import("library.zig").Connection;
const Library = @import("library.zig").Library;
const Part = @import("library.zig").Part;
const Protocol = @import("library.zig").Protocol;
const RawEvent = @import("library.zig").RawEvent;
const assert = @import("stdx").assert;

const requests_max = 512;
const events_max = 32;
const request_bytes_max = 512;
/// Room for an event of the pointer with its wheels, and what libxcb puts in the middle.
const event_bytes = 160;
const answer_bytes = 32 + 96;

pub const Request = struct {
    bytes: [request_bytes_max]u8,
    /// All of it, even when it did not fit here.
    size: u64,

    pub fn major(request: *const Request) u8 {
        return request.bytes[0];
    }

    pub fn read(request: *const Request, comptime T: type, offset: usize) T {
        return wire.value(T, request.bytes[0..@min(request.size, request_bytes_max)], offset).?;
    }
};

pub const Property = struct {
    window: u32,
    name: u32,
    kind: u32 = 1,
    bits: u8,
    bytes: []const u8,
};

pub const first_atom = 1000;
pub const root = 100;
/// Of its extensions, in the order in which they are asked for.
pub const first_major = 130;
pub const frames_major = first_major + 2;

var requests: [requests_max]Request = undefined;
var request_count: usize = 0;
var events: [events_max][event_bytes]u8 = undefined;
var event_count: usize = 0;
var events_taken: usize = 0;
var ids: u32 = 0;
var atoms: u32 = 0;
var majors: u8 = 0;
var is_gone = false;
/// Who has what was copied. Null for whoever asked for it last.
pub var owner: ?u32 = null;
/// The window of another program that is under every point of the screen, and takes what is
/// dragged there. Zero for none.
pub var under: u32 = 0;
/// What the windows have written on them. The first one with that window and that name counts.
pub var properties: [4]?Property = @splat(null);
/// Its pointers and their wheels, as it lists them.
pub var devices: []const u8 = "";
/// What the server says while it answers this request, so many times.
pub var meanwhile: ?struct { major: u8, event: [32]u8, times: u8 = 1 } = null;
var owner_asked: u32 = 0;
var setup: [120]u8 align(4) = undefined;
var connection: u32 = 0;

/// As when it has just started.
pub fn start() Library {
    request_count = 0;
    event_count = 0;
    events_taken = 0;
    ids = 5000;
    atoms = 0;
    majors = 0;
    is_gone = false;
    owner = null;
    owner_asked = 0;
    under = 0;
    properties = @splat(null);
    devices = "";
    meanwhile = null;
    setup = @splat(0);
    std.mem.writeInt(u16, setup[6..8], (setup.len - 8) / 4, .native);
    std.mem.writeInt(u16, setup[26..28], 65_535, .native);
    setup[28] = 1;
    const screen = setup[40..];
    std.mem.writeInt(u32, screen[0..4], root, .native);
    std.mem.writeInt(u16, screen[20..22], 1920, .native);
    std.mem.writeInt(u16, screen[22..24], 1080, .native);
    std.mem.writeInt(u32, screen[32..36], root + 1, .native);
    screen[38] = 24;
    screen[39] = 1;
    screen[40] = 24;
    screen[42] = 1;
    return .{
        .xcb_connect = &connect,
        .xcb_disconnect = &disconnect,
        .xcb_connection_has_error = &has_error,
        .xcb_get_file_descriptor = &descriptor,
        .xcb_get_setup = &get_setup,
        .xcb_generate_id = &generate_id,
        .xcb_flush = &flush,
        .xcb_poll_for_event = &poll,
        .xcb_poll_for_queued_event = &poll_queued,
        .xcb_send_request = &send_request,
        .xcb_wait_for_reply = &wait_for_reply,
    };
}

/// The next time that somebody asks, it is there. Its first byte is the kind.
pub fn say(bytes: []const u8) void {
    var event: [event_bytes]u8 = @splat(0);
    const head = @min(bytes.len, 32);
    @memcpy(event[0..head], bytes[0..head]);
    // How much it had heard by then.
    event[2..4].* = @bitCast(@as(u16, @truncate(request_count)));
    if (bytes.len > 32) @memcpy(event[36..][0 .. bytes.len - 32], bytes[32..]);
    events[event_count] = event;
    event_count += 1;
}

/// The numbers go at these places.
pub fn say_numbers(kind: u8, numbers: []const struct { u8, u32 }) void {
    var bytes: [32]u8 align(4) = @splat(0);
    bytes[0] = kind;
    for (numbers) |each| bytes[each[0]..][0..4].* = @bitCast(each[1]);
    say(&bytes);
}

/// What it was asked and what it said until now, so that a long test has room.
pub fn forget() void {
    assert(events_taken == event_count);
    request_count = 0;
    event_count = 0;
    events_taken = 0;
}

pub fn end() void {
    is_gone = true;
}

/// What it was asked from there on.
pub fn heard_since(index: usize) []const Request {
    return requests[index..request_count];
}

pub fn heard_count() usize {
    return request_count;
}

pub fn count_of(major: u8) u32 {
    var found: u32 = 0;
    for (requests[0..request_count]) |*request| found += @intFromBool(request.major() == major);
    return found;
}

/// The last thing with that first byte.
pub fn last(major: u8) ?*const Request {
    var index = request_count;
    while (index > 0) {
        index -= 1;
        if (requests[index].major() == major) return &requests[index];
    }
    return null;
}

fn connect(_: ?[*:0]const u8, number: ?*c_int) callconv(.c) ?*Connection {
    if (number) |some| some.* = 0;
    return @ptrCast(&connection);
}

fn disconnect(_: *Connection) callconv(.c) void {}

fn has_error(_: *Connection) callconv(.c) c_int {
    return @intFromBool(is_gone);
}

/// Any that is open does, because the tests never wait.
fn descriptor(_: *Connection) callconv(.c) c_int {
    return 0;
}

fn get_setup(_: *Connection) callconv(.c) [*]const u8 {
    return &setup;
}

fn generate_id(_: *Connection) callconv(.c) u32 {
    ids += 1;
    return ids;
}

fn flush(_: *Connection) callconv(.c) c_int {
    return 1;
}

fn poll(_: *Connection) callconv(.c) ?*RawEvent {
    if (events_taken == event_count) return null;
    const memory: *[event_bytes]u8 = @ptrCast(std.c.malloc(event_bytes).?);
    memory.* = events[events_taken];
    events_taken += 1;
    return @ptrCast(@alignCast(memory));
}

fn poll_queued(_: *Connection) callconv(.c) ?*RawEvent {
    return null;
}

fn send_request(
    _: *Connection,
    _: c_int,
    parts: [*]Part,
    protocol: *const Protocol,
) callconv(.c) c_uint {
    assert(request_count < requests_max);
    const request = &requests[request_count];
    request.size = 0;
    for (parts[0..protocol.count]) |part| {
        const base = part.base orelse continue;
        const from = @min(request.size, request_bytes_max);
        const count = @min(part.len, request_bytes_max - from);
        @memcpy(request.bytes[from..][0..count], base[0..count]);
        request.size += part.len;
    }
    request_count += 1;
    const map_window = 8;
    const delete_property = 19;
    const set_owner = 22;
    if (request.major() == map_window) {
        const id = request.read(u32, 4);
        say_numbers(19, &.{ .{ 4, id }, .{ 8, id } });
    }
    if (request.major() == delete_property) if (property_of(request)) |slot| {
        slot.* = null;
    };
    if (request.major() == set_owner) owner_asked = request.read(u32, 4);
    return @intCast(request_count);
}

fn wait_for_reply(
    _: *Connection,
    sequence: c_uint,
    _: ?*?*anyopaque,
) callconv(.c) ?[*]align(4) u8 {
    const request = &requests[sequence - 1];
    const memory: *align(4) [answer_bytes]u8 = @ptrCast(@alignCast(std.c.malloc(answer_bytes).?));
    memory.* = @splat(0);
    memory[0] = 1;
    memory[2..4].* = @bitCast(@as(u16, @truncate(sequence)));
    const intern = 16;
    const get_property = 20;
    const get_owner = 23;
    const translate = 40;
    const query_extension = 98;
    if (meanwhile) |*some| if (some.major == request.major()) {
        say(&some.event);
        some.times -= 1;
        if (some.times == 0) meanwhile = null;
    };
    switch (request.major()) {
        intern => {
            memory[8..12].* = @bitCast(first_atom + atoms);
            atoms += 1;
        },
        get_owner => memory[8..12].* = @bitCast(owner orelse owner_asked),
        // Only that one has something to say, and it is the version of the protocol of dragging.
        get_property => if (property_of(request)) |slot| {
            const property = slot.*.?;
            const size: u32 = @intCast(property.bytes.len);
            memory[1] = property.bits;
            memory[4..8].* = @bitCast((size + 3) / 4);
            memory[8..12].* = @bitCast(property.kind);
            memory[16..20].* = @bitCast(size / (property.bits / 8));
            @memcpy(memory[32..][0..size], property.bytes);
            const is_deleted = request.bytes[1] == 1;
            if (is_deleted) slot.* = null;
        } else if (under != 0 and request.read(u32, 4) == under) {
            const version = 5;
            memory[1] = 32;
            for ([_]u32{ 1, 4, 0, 1 }, 1..) |number, index| {
                memory[index * 4 ..][0..4].* = @bitCast(number);
            }
            memory[32..36].* = @bitCast(@as(u32, version));
        },
        translate => memory[8..12].* = @bitCast(under),
        query_extension => {
            memory[8] = 1;
            memory[9] = first_major + majors;
            memory[10] = 64 + majors * 8;
            majors += 1;
        },
        // The version of the pointer. For the rest it is a place or a list, where zeros do.
        first_major => if (request.bytes[1] == 47) {
            memory[8..12].* = @bitCast([2]u16{ 2, 4 });
        } else if (request.bytes[1] == 48 and devices.len > 0) {
            memory[4..8].* = @bitCast(@as(u32, @intCast(devices.len / 4)));
            memory[8] = 1;
            @memcpy(memory[32..][0..devices.len], devices);
        },
        else => {},
    }
    return memory;
}

fn property_of(request: *const Request) ?*?Property {
    return for (&properties) |*slot| {
        const property = slot.* orelse continue;
        if (property.window != request.read(u32, 4)) continue;
        if (property.name == request.read(u32, 8)) break slot;
    } else null;
}
