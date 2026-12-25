//! Conversations with threads of the app and with other programs, on Windows. The functions are the
//! ones of `../sockets.zig`. Windows has no pair that is joined from the start, so one is made
//! through the network of the computer itself, which nobody else reaches.

const std = @import("std");
const stdx = @import("stdx");
const win32 = @import("win32.zig");
const Patience = @import("../sockets.zig").Patience;
const Received = @import("../sockets.zig").Received;
const assert = stdx.assert;

pub const Socket = enum(usize) { none = std.math.maxInt(usize), _ };

pub const PollEntry = extern struct { fd: Socket, events: i16, revents: i16 };
pub const poll_read: i16 = 0x0100;
pub const poll_write: i16 = 0x0010;

/// No program gives one to another through a socket here, and there is no bus that would ask.
pub const File = Socket;
pub const gives_files = false;
pub const tells_at_once = false;
pub const Place = struct { socket: AddressOfFile, size: u32 };
/// For tests: a short one where a socket may have a name.
pub const folder = "C:\\windows\\temp\\";

const family_unix = 1;
const family_internet = 2;
const stream = 1;
/// `FIONBIO`.
const command_no_wait: i32 = @bitCast(@as(u32, 0x8004667e));
const would_block = 10_035;
/// `FD_READ`, `FD_ACCEPT` and `FD_CLOSE`.
const news_of_reading = 0x01 | 0x08 | 0x20;

const Address = extern struct {
    family: u16 = family_internet,
    port: u16 = 0,
    /// 127.0.0.1, in the order of the network.
    host: [4]u8 = .{ 127, 0, 0, 1 },
    rest: [8]u8 = @splat(0),
};
const AddressOfFile = extern struct { family: u16 = family_unix, path: [108]u8 = @splat(0) };

extern "ws2_32" fn WSAStartup(u16, *[408]u8) callconv(.winapi) i32;
extern "ws2_32" fn WSAGetLastError() callconv(.winapi) i32;
extern "ws2_32" fn WSAPoll([*]PollEntry, u32, i32) callconv(.winapi) i32;
extern "ws2_32" fn WSAEventSelect(Socket, win32.Handle, i32) callconv(.winapi) i32;
extern "ws2_32" fn socket(i32, i32, i32) callconv(.winapi) Socket;
extern "ws2_32" fn closesocket(Socket) callconv(.winapi) i32;
extern "ws2_32" fn bind(Socket, *const anyopaque, i32) callconv(.winapi) i32;
extern "ws2_32" fn listen(Socket, i32) callconv(.winapi) i32;
extern "ws2_32" fn accept(Socket, ?*anyopaque, ?*i32) callconv(.winapi) Socket;
extern "ws2_32" fn getsockname(Socket, *anyopaque, *i32) callconv(.winapi) i32;
extern "ws2_32" fn getpeername(Socket, *anyopaque, *i32) callconv(.winapi) i32;
extern "ws2_32" fn setsockopt(Socket, i32, i32, *const i32, i32) callconv(.winapi) i32;
extern "ws2_32" fn ioctlsocket(Socket, i32, *u32) callconv(.winapi) i32;
const raw = struct {
    extern "ws2_32" fn connect(Socket, *const anyopaque, i32) callconv(.winapi) i32;
    extern "ws2_32" fn send(Socket, [*]const u8, i32, i32) callconv(.winapi) i32;
    extern "ws2_32" fn recv(Socket, [*]u8, i32, i32) callconv(.winapi) i32;
};

/// Windows wants to hear it before the first one. Asking again is allowed, and only counts.
fn open(family: i32) ?Socket {
    var about: [408]u8 align(8) = undefined;
    const version = 0x0202;
    if (WSAStartup(version, &about) != 0) return null;
    const opened = socket(family, stream, 0);
    return if (opened == .none) null else opened;
}

/// Whoever does not want to wait says it in each call, so both kinds are the same here.
pub fn open_pair(ends: *[2]Socket, _: Patience) bool {
    const door = open(family_internet) orelse return false;
    defer close(door);
    var address: Address = .{};
    var size: i32 = @sizeOf(Address);
    if (bind(door, &address, size) != 0 or listen(door, 1) != 0) return false;
    if (getsockname(door, &address, &size) != 0) return false;
    const one = open(family_internet) orelse return false;
    if (raw.connect(one, &address, @sizeOf(Address)) != 0) return give_up(one);
    const other = accept(door, null, null);
    if (other == .none) return give_up(one);
    // Another program could have come through the door first.
    if (!is_joined(one, other)) {
        close(other);
        return give_up(one);
    }
    for ([_]Socket{ one, other }) |end| prepare(end);
    ends.* = .{ one, other };
    return true;
}

fn give_up(one: Socket) bool {
    close(one);
    return false;
}

fn is_joined(one: Socket, other: Socket) bool {
    var own: Address = .{};
    var seen: Address = .{};
    var size: i32 = @sizeOf(Address);
    if (getsockname(one, &own, &size) != 0) return false;
    if (getpeername(other, &seen, &size) != 0) return false;
    return own.port == seen.port and std.mem.eql(u8, &own.host, &seen.host);
}

/// A line is sent at once, and as much fits as the guide says.
fn prepare(end: Socket) void {
    const yes: i32 = 1;
    const of_tcp = 6;
    const no_delay = 1;
    _ = setsockopt(end, of_tcp, no_delay, &yes, @sizeOf(i32));
    make_room(end);
}

fn make_room(end: Socket) void {
    const room: i32 = 208 << 10;
    const of_socket = 0xffff;
    for ([_]i32{ 0x1001, 0x1002 }) |side| {
        _ = setsockopt(end, of_socket, side, &room, @sizeOf(i32));
    }
}

pub fn connect(path: []const u8) ?Socket {
    var address: AddressOfFile = .{};
    if (path.len == 0 or path.len >= address.path.len) return null;
    @memcpy(address.path[0..path.len], path);
    const opened = open(family_unix) orelse return null;
    if (raw.connect(opened, &address, @sizeOf(AddressOfFile)) != 0) {
        close(opened);
        return null;
    }
    make_room(opened);
    never_wait(opened);
    return opened;
}

pub fn never_wait(opened: Socket) void {
    var yes: u32 = 1;
    _ = ioctlsocket(opened, command_no_wait, &yes);
}

/// What does not wait here asks first, because a flag for one call does not exist.
pub fn send(opened: Socket, bytes: []const u8, patience: Patience) ?usize {
    while (true) {
        if (patience == .give_up and !is_ready(opened, poll_write, 0)) return null;
        const size = raw.send(opened, bytes.ptr, @intCast(@min(bytes.len, 1 << 30)), 0);
        if (size >= 0) return @intCast(size);
        if (patience == .give_up or WSAGetLastError() != would_block) return null;
        _ = is_ready(opened, poll_write, -1);
    }
}

pub fn receive(opened: Socket, room: []u8, patience: Patience) Received {
    while (true) {
        if (patience == .give_up and !is_ready(opened, poll_read, 0)) return .nothing;
        const size = raw.recv(opened, room.ptr, @intCast(@min(room.len, 1 << 30)), 0);
        if (size > 0) return .{ .size = @intCast(size) };
        if (size == 0) return .finished;
        if (WSAGetLastError() != would_block) return .broken;
        if (patience == .give_up) return .nothing;
        _ = is_ready(opened, poll_read, -1);
    }
}

fn is_ready(opened: Socket, way: i16, limit_ms: i32) bool {
    var entries = [_]PollEntry{.{ .fd = opened, .events = way, .revents = 0 }};
    return WSAPoll(&entries, entries.len, limit_ms) > 0;
}

pub fn close(opened: Socket) void {
    _ = closesocket(opened);
}

/// No bus is on Windows, and an address of one is of somebody who is wrong.
pub fn connect_to(_: *const Place) ?Socket {
    return null;
}

pub const Sent = @import("../sockets.zig").Sent;

/// The file stays here.
pub fn send_with(opened: Socket, bytes: []const u8, _: ?File) Sent {
    return if (send(opened, bytes, .give_up)) |size| .{ .size = @intCast(size) } else .nothing;
}

pub fn receive_with(opened: Socket, room: []u8, _: *FilesCame) Received {
    return receive(opened, room, .give_up);
}

pub const FilesCame = struct {
    pub fn take(_: *FilesCame, _: u32) ?File {
        return null;
    }

    pub fn clear(_: *FilesCame) void {}
};

pub fn open_to_read(_: []const u8) ?File {
    return null;
}

pub fn close_file(file: File) void {
    close(file);
}

/// The only library that has one is of Linux.
pub fn of_library(_: c_int) Socket {
    return .none;
}

pub fn for_library(_: File) c_int {
    return -1;
}

/// Since Windows 10 of 2018. Wine has none.
pub fn has_names() bool {
    close(open(family_unix) orelse return false);
    return true;
}

pub fn user_id() u32 {
    return 0;
}

extern "kernel32" fn DeleteFileW(win32.Text) callconv(.winapi) i32;

/// For tests: another program that listens, in this one.
pub fn listen_at(path: []const u8) ?Socket {
    var address: AddressOfFile = .{};
    if (path.len >= address.path.len) return null;
    @memcpy(address.path[0..path.len], path);
    forget(path);
    const door = open(family_unix) orelse return null;
    if (bind(door, &address, @sizeOf(AddressOfFile)) == 0 and listen(door, 4) == 0) return door;
    close(door);
    return null;
}

/// For tests. The name stays there after the socket is closed.
pub fn forget(path: []const u8) void {
    var room: [128]u16 = undefined;
    _ = DeleteFileW(win32.wide(path, &room));
}

/// For tests. Waits until somebody calls.
pub fn accept_at(door: Socket) ?Socket {
    const other = accept(door, null, null);
    return if (other == .none) null else other;
}

/// Null for as long as it takes. Windows does not wait for an empty list.
pub fn poll(entries: []PollEntry, limit_ms: ?u31) bool {
    if (entries.len > 0) {
        return WSAPoll(entries.ptr, @intCast(entries.len), if (limit_ms) |ms| ms else -1) > 0;
    }
    win32.Sleep(if (limit_ms) |ms| ms else std.math.maxInt(u32));
    return false;
}

/// From now on the bell rings when something arrives in it. It does not wait any more either.
pub fn ring(opened: Socket, bell: win32.Handle, way: i16) void {
    const news_of_writing = 0x02 | 0x20;
    const wanted: i32 = if (way == poll_read) news_of_reading else news_of_writing;
    _ = WSAEventSelect(opened, bell, wanted);
}

test "windows sockets: only the two ends of a pair are joined" {
    var first: [2]Socket = undefined;
    var second: [2]Socket = undefined;
    try std.testing.expect(open_pair(&first, .wait));
    defer for (first) |end| close(end);
    try std.testing.expect(open_pair(&second, .wait));
    defer for (second) |end| close(end);
    try std.testing.expect(is_joined(first[0], first[1]));
    try std.testing.expect(!is_joined(first[0], second[1]));
    var room: [4]u8 = undefined;
    try std.testing.expectEqual(.nothing, receive(first[1], &room, .give_up));
    try std.testing.expectEqual(2, send(first[0], "hi", .give_up));
    try std.testing.expectEqual(2, receive(first[1], &room, .wait).size);
    try std.testing.expectEqual(null, connect("/nowhere/at/all"));
}
