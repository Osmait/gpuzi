//! Conversations with threads of the app and with other programs, on Linux and on a Mac. The ones
//! of Windows are in `windows/sockets.zig` and have the same functions.

const std = @import("std");
const builtin = @import("builtin");

/// Of the two systems that this file is for.
const is_macos = builtin.os.tag == .macos;
/// For a socket that no program that the app starts may get. A Mac sets it afterwards.
const private = if (is_macos) 0 else std.c.SOCK.CLOEXEC;

pub const Socket = std.c.fd_t;
/// One that is open, and may go to another program.
pub const File = std.c.fd_t;
/// Where the bus listens.
pub const Place = struct { socket: std.c.sockaddr.un, size: std.c.socklen_t };
/// Whether open files go through them.
pub const gives_files = true;
/// Whether the first thing that is sent to somebody who left says so. Otherwise a later one does.
pub const tells_at_once = true;

/// Whether other programs are reached by the name of a file.
pub fn has_names() bool {
    return true;
}

/// For tests: a short one where a socket may have a name.
pub const folder = "/tmp/";
pub const PollEntry = std.c.pollfd;
pub const poll_read = std.c.POLL.IN;
pub const poll_write = std.c.POLL.OUT;

/// What to do when the other side is behind.
pub const Patience = enum { wait, give_up };

pub const Received = union(enum) {
    /// How many bytes. Never none.
    size: u32,
    /// Nothing for now. Only without waiting.
    nothing,
    /// The other side closed it.
    finished,
    broken,
};

/// Null when nobody listens there, or when the path is too long for the system.
pub fn connect(path: []const u8) ?Socket {
    var address: std.c.sockaddr.un = .{ .path = @splat(0) };
    // One byte less, for the zero at the end.
    if (path.len >= address.path.len) return null;
    @memcpy(address.path[0..path.len], path);
    const socket = open_socket() orelse return null;
    // With this kind of socket it is done at once, or it fails.
    const size = @sizeOf(std.c.sockaddr.un);
    if (std.c.connect(socket, @ptrCast(&address), size) == 0) return socket;
    close(socket);
    return null;
}

/// From now on neither sending nor receiving waits.
pub fn never_wait(socket: Socket) void {
    const status = std.c.fcntl(socket, std.c.F.GETFL);
    const no_wait: c_int = @bitCast(std.c.O{ .NONBLOCK = true });
    _ = std.c.fcntl(socket, std.c.F.SETFL, status | no_wait);
}

/// How many bytes went, which may be fewer. Null when the other side is gone, or behind when this
/// does not wait.
pub fn send(socket: Socket, bytes: []const u8, patience: Patience) ?usize {
    const now: u32 = if (patience == .wait) 0 else std.c.MSG.DONTWAIT;
    while (true) {
        const size = std.c.send(socket, bytes.ptr, bytes.len, std.c.MSG.NOSIGNAL | now);
        if (size >= 0) return @intCast(size);
        if (!can_try_again(std.c.errno(size), socket, .write, patience)) return null;
    }
}

pub fn receive(socket: Socket, room: []u8, patience: Patience) Received {
    const now: u32 = if (patience == .wait) 0 else std.c.MSG.DONTWAIT;
    while (true) {
        const size = std.c.recv(socket, room.ptr, room.len, @intCast(now));
        if (size > 0) return .{ .size = @intCast(size) };
        if (size == 0) return .finished;
        const failure = std.c.errno(size);
        if (can_try_again(failure, socket, .read, patience)) continue;
        return if (patience == .give_up and failure == .AGAIN) .nothing else .broken;
    }
}

pub fn close(socket: Socket) void {
    _ = std.c.close(socket);
}

/// Null for as long as it takes. False when nothing is ready, also after a signal.
pub fn poll(entries: []PollEntry, limit_ms: ?u31) bool {
    return std.c.poll(entries.ptr, @intCast(entries.len), if (limit_ms) |ms| ms else -1) > 0;
}

/// It never waits, and no program that the app starts gets it. Null when there is none to have.
fn open_socket() ?std.c.fd_t {
    const waits_not = if (is_macos) 0 else std.c.SOCK.NONBLOCK;
    const kind = std.c.SOCK.STREAM | private | waits_not;
    const socket = std.c.socket(std.c.AF.UNIX, kind, 0);
    if (socket < 0) return null;
    if (is_macos) prepare(socket);
    return socket;
}

/// Two that are joined. False when there are none to have. Those that wait are for whoever asks
/// `can_try_again`.
pub fn open_pair(ends: *[2]Socket, patience: Patience) bool {
    var kind: c_uint = std.c.SOCK.STREAM | private;
    if (!is_macos and patience == .give_up) kind |= std.c.SOCK.NONBLOCK;
    if (std.c.socketpair(std.c.AF.UNIX, kind, 0, ends) != 0) return false;
    if (is_macos) for (ends) |end| prepare(end);
    return true;
}

/// A file or a folder, only to give it to somebody else. Null when it cannot be read.
pub fn open_to_read(path: []const u8) ?File {
    var room: [std.c.PATH_MAX]u8 = undefined;
    if (path.len >= room.len or std.mem.findScalar(u8, path, 0) != null) return null;
    @memcpy(room[0..path.len], path);
    room[path.len] = 0;
    // Without waiting, or a pipe with nobody at its other end would stop the app.
    const flags: std.c.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true };
    const file = std.c.open(room[0..path.len :0], flags);
    return if (file < 0) null else file;
}

/// As `send`, and a file that is open may go with the first byte. The other side gets one of its
/// own. Never waits, and says what `send` does.
fn send_once(socket: std.c.fd_t, bytes: []const u8, file: ?std.c.fd_t) isize {
    const flags = std.c.MSG.NOSIGNAL;
    const descriptor = file orelse return std.c.send(socket, bytes.ptr, bytes.len, flags);
    const Control = extern struct {
        size: if (builtin.os.tag == .linux) usize else u32,
        level: c_int,
        kind: c_int,
        descriptor: std.c.fd_t,
    };
    const rights = 1;
    const control: Control = .{
        // Without what is left empty at its end.
        .size = @offsetOf(Control, "descriptor") + @sizeOf(std.c.fd_t),
        .level = std.c.SOL.SOCKET,
        .kind = rights,
        .descriptor = descriptor,
    };
    const parts = [1]std.posix.iovec_const{.{ .base = bytes.ptr, .len = bytes.len }};
    return std.c.sendmsg(socket, &.{
        .name = null,
        .namelen = 0,
        .iov = &parts,
        .iovlen = parts.len,
        .control = &control,
        .controllen = @sizeOf(Control),
        .flags = 0,
    }, flags);
}

/// The open files that came from the other side, in their order.
pub const FilesCame = struct {
    list: [kept_max]std.c.fd_t = undefined,
    count: u32 = 0,
    /// Those after them that had no place, which are closed already.
    lost: u32 = 0,

    pub const kept_max = 8;

    fn add(files: *FilesCame, file: std.c.fd_t) void {
        // One that comes after a lost one is not the next one any more.
        if (files.lost > 0 or files.count == kept_max) {
            _ = std.c.close(file);
            files.lost += 1;
            return;
        }
        files.list[files.count] = file;
        files.count += 1;
    }

    /// The first one of a message that has this many, and closes the others of it.
    pub fn take(files: *FilesCame, wanted: u32) ?std.c.fd_t {
        const kept = @min(wanted, files.count);
        files.lost -|= wanted - kept;
        if (kept == 0) return null;
        const first = files.list[0];
        for (files.list[1..kept]) |file| _ = std.c.close(file);
        files.count -= kept;
        @memmove(files.list[0..files.count], files.list[kept..][0..files.count]);
        return first;
    }

    pub fn clear(files: *FilesCame) void {
        for (files.list[0..files.count]) |file| _ = std.c.close(file);
        files.* = .{};
    }
};

/// As `recv`, and the open files that come with the bytes go to `files`. No program that the app
/// starts gets them.
fn receive_once(socket: std.c.fd_t, room: []u8, files: *FilesCame) isize {
    const Head = extern struct {
        size: if (builtin.os.tag == .linux) usize else u32,
        level: c_int,
        kind: c_int,
    };
    const rights = 1;
    // As many as one message of a socket may bring, so that none is lost without a word.
    const file_size = @sizeOf(std.c.fd_t);
    var control: [@sizeOf(Head) + 256 * file_size]u8 align(@alignOf(Head)) = undefined;
    var parts = [1]std.posix.iovec{.{ .base = room.ptr, .len = room.len }};
    var message: std.c.msghdr = .{
        .name = null,
        .namelen = 0,
        .iov = &parts,
        .iovlen = parts.len,
        .control = &control,
        .controllen = control.len,
        .flags = 0,
    };
    const flags = if (is_macos) 0 else std.c.MSG.CMSG_CLOEXEC;
    const size = std.c.recvmsg(socket, &message, flags);
    if (size < 0) return size;
    var at: usize = 0;
    while (at + @sizeOf(Head) <= message.controllen) {
        const head: *const Head = @ptrCast(@alignCast(&control[at]));
        if (head.size < @sizeOf(Head) or head.size > message.controllen - at) break;
        if (head.level == std.c.SOL.SOCKET and head.kind == rights) {
            const bytes = control[at..][@sizeOf(Head)..head.size];
            var file_at: usize = 0;
            while (file_at + file_size <= bytes.len) : (file_at += file_size) {
                const file: std.c.fd_t = @bitCast(bytes[file_at..][0..file_size].*);
                if (is_macos) _ = std.c.fcntl(file, std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC));
                files.add(file);
            }
        }
        at += std.mem.alignForward(usize, head.size, @alignOf(Head));
    }
    return size;
}

/// After reading or writing failed in one of those two: whether to do it again. Waits before when
/// the other side is behind.
///
/// A Mac waits in `send` also when it is told not to, so there they never wait by themselves.
fn can_try_again(
    failure: std.c.E,
    socket: std.c.fd_t,
    way: enum { read, write },
    patience: Patience,
) bool {
    // A signal came in the middle, and says nothing about the other side.
    if (failure == .INTR) return true;
    if (!is_macos or failure != .AGAIN or patience == .give_up) return false;
    var waited = [_]std.c.pollfd{.{
        .fd = socket,
        .events = if (way == .read) std.c.POLL.IN else std.c.POLL.OUT,
        .revents = 0,
    }};
    // A signal also ends it. Then it fails once more and comes back here.
    _ = std.c.poll(&waited, waited.len, -1);
    return true;
}

/// What waits in a socket of Linux until the other side reads it, unless somebody changed that. A
/// Mac has 8 KiB. There only the side that sends counts, so what is on the other one is the same.
const send_room: c_int = 208 << 10;

/// What Linux does with two flags of the call, and the room that it gives.
fn prepare(socket: std.c.fd_t) void {
    _ = std.c.fcntl(socket, std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC));
    const status = std.c.fcntl(socket, std.c.F.GETFL);
    const no_wait: c_int = @bitCast(std.c.O{ .NONBLOCK = true });
    _ = std.c.fcntl(socket, std.c.F.SETFL, status | no_wait);
    // With less, what is larger looks as if nobody read. The socket works all the same.
    const size = @sizeOf(c_int);
    _ = std.c.setsockopt(socket, std.c.SOL.SOCKET, std.c.SO.SNDBUF, &send_room, size);
}

pub const Sent = union(enum) {
    size: u32,
    /// The other side is behind.
    nothing,
    broken,
};

/// As `send` without waiting, and a file that is open may go with the first byte. The other side
/// gets one of its own.
pub fn send_with(socket: Socket, bytes: []const u8, file: ?File) Sent {
    while (true) {
        const size = send_once(socket, bytes, file);
        if (size >= 0) return .{ .size = @intCast(size) };
        switch (std.c.errno(size)) {
            .INTR => {},
            .AGAIN => return .nothing,
            else => return .broken,
        }
    }
}

/// As `receive` without waiting, and the open files that come with the bytes go to `files`.
pub fn receive_with(socket: Socket, room: []u8, files: *FilesCame) Received {
    while (true) {
        const size = receive_once(socket, room, files);
        if (size > 0) return .{ .size = @intCast(size) };
        if (size == 0) return .finished;
        switch (std.c.errno(size)) {
            .INTR => {},
            .AGAIN => return .nothing,
            else => return .broken,
        }
    }
}

pub fn close_file(file: File) void {
    _ = std.c.close(file);
}

/// The one of a library, which is of the library.
pub fn of_library(descriptor: c_int) Socket {
    return descriptor;
}

pub fn for_library(file: File) c_int {
    return file;
}

/// Who runs the app, as the bus wants to hear it.
pub fn user_id() u32 {
    return std.c.getuid();
}

/// To one of the addresses that the desktop said.
pub fn connect_to(place: *const Place) ?Socket {
    const socket = open_socket() orelse return null;
    // A socket of this kind connects at once or not at all.
    if (std.c.connect(socket, @ptrCast(&place.socket), place.size) == 0) return socket;
    close(socket);
    return null;
}

/// For tests: another program that listens, in this one.
pub fn listen_at(path: []const u8) ?Socket {
    var address: std.c.sockaddr.un = .{ .path = @splat(0) };
    if (path.len >= address.path.len) return null;
    @memcpy(address.path[0..path.len], path);
    _ = std.c.unlink(@ptrCast(&address.path));
    const door = std.c.socket(std.c.AF.UNIX, std.c.SOCK.STREAM | private, 0);
    if (door < 0) return null;
    const size = @sizeOf(std.c.sockaddr.un);
    if (std.c.bind(door, @ptrCast(&address), size) == 0 and std.c.listen(door, 4) == 0) return door;
    close(door);
    return null;
}

/// For tests. The name stays there after the socket is closed.
pub fn forget(path: []const u8) void {
    var room: [std.c.PATH_MAX]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&room, "{s}", .{path}, 0) catch return;
    _ = std.c.unlink(name);
}

/// For tests. Waits until somebody calls.
pub fn accept_at(door: Socket) ?Socket {
    const socket = std.c.accept(door, null, null);
    return if (socket < 0) null else socket;
}

test "sockets: a signal in the middle is no failure, also for who does not wait" {
    if (comptime builtin.os.tag == .windows) return;
    const unused: Socket = -1;
    for (std.enums.values(Patience)) |patience| {
        try std.testing.expect(can_try_again(.INTR, unused, .write, patience));
        try std.testing.expect(can_try_again(.INTR, unused, .read, patience));
        try std.testing.expect(!can_try_again(.PIPE, unused, .write, patience));
    }
    try std.testing.expect(!can_try_again(.AGAIN, unused, .write, .give_up));
    try std.testing.expect(!can_try_again(.AGAIN, unused, .read, .give_up));
}
