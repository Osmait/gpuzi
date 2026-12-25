//! The one place where this layer chooses the system that it is compiled for. The rest of it names
//! what is here, and knows no system.

const std = @import("std");
const builtin = @import("builtin");

const is_macos = builtin.os.tag == .macos;

pub const Window = if (is_macos)
    @import("macos/window.zig").MacWindow
else
    @import("linux_window.zig").LinuxWindow;

/// The one of a Mac keeps the same books, without a bus.
pub const Desktop = if (is_macos)
    @import("macos/desktop.zig").MacDesktop
else
    @import("desktop.zig").Desktop;

pub const FontFinder = if (is_macos)
    @import("macos/font_finder.zig").FontFinder
else
    @import("font_finder.zig").FontFinder;

pub const list_families = if (is_macos)
    @import("macos/font_finder.zig").list_families
else
    @import("font_finder.zig").list_families;

pub const WallClock = if (is_macos)
    @import("macos/wall_clock.zig").WallClock
else
    @import("wall_clock.zig").WallClock;

pub const FileWatch = if (is_macos)
    @import("macos/file_watch.zig").FileWatch
else
    @import("file_watch.zig").FileWatch;

/// Where the libraries are copied that an app takes its code from while it runs (ADR 0065). Null
/// where a file needs no name.
pub const CodeCopies: ?type = if (is_macos) @import("macos/code_copies.zig").CodeCopies else null;

/// For what is large and mostly never written. Null where the pages are always small.
pub const advice_small_pages: ?u32 = if (is_macos) null else std.c.MADV.NOHUGEPAGE;
/// The one of a Mac gives the pages back when somebody else needs them.
pub const advice_give_back: u32 = if (is_macos) std.c.MADV.FREE else std.c.MADV.DONTNEED;
/// Whether what was given back is zero from then on. Only a test looks.
pub const gives_zeros = !is_macos;

/// For a socket that no program that the app starts may get. A Mac sets it afterwards.
pub const socket_private = if (is_macos) 0 else std.c.SOCK.CLOEXEC;

/// Whether the clock wakes up the app with a descriptor, or with the end of the wait.
pub const clock_has_alarm = !is_macos;

/// When what is there last changed, since 1970. Null when nothing is there.
pub fn changed_ns(path: [:0]const u8) ?i128 {
    if (is_macos) {
        var found: std.c.Stat = undefined;
        if (std.c.fstatat(std.c.AT.FDCWD, path, &found, 0) != 0) return null;
        const at = found.mtime();
        return @as(i128, at.sec) * std.time.ns_per_s + at.nsec;
    }
    const linux = std.os.linux;
    var found: linux.Statx = undefined;
    const wanted: linux.STATX = .{ .MTIME = true };
    if (std.c.statx(std.c.AT.FDCWD, path, 0, wanted, &found) != 0) return null;
    return @as(i128, found.mtime.sec) * std.time.ns_per_s + found.mtime.nsec;
}

/// It never waits, and no program that the app starts gets it. Null when there is none to have.
pub fn open_socket() ?std.c.fd_t {
    const waits_not = if (is_macos) 0 else std.c.SOCK.NONBLOCK;
    const kind = std.c.SOCK.STREAM | socket_private | waits_not;
    const socket = std.c.socket(std.c.AF.UNIX, kind, 0);
    if (socket < 0) return null;
    if (is_macos) prepare(socket);
    return socket;
}

/// Two that are joined. False when there are none to have. Those that wait are for whoever asks
/// `can_try_again`.
pub fn open_socket_pair(ends: *[2]std.c.fd_t, when_behind: enum { wait, fail }) bool {
    var kind: c_uint = std.c.SOCK.STREAM | socket_private;
    if (!is_macos and when_behind == .fail) kind |= std.c.SOCK.NONBLOCK;
    if (std.c.socketpair(std.c.AF.UNIX, kind, 0, ends) != 0) return false;
    if (is_macos) for (ends) |end| prepare(end);
    return true;
}

/// A file or a folder, only to give it to somebody else. Null when it cannot be read.
pub fn open_to_read(path: []const u8) ?std.c.fd_t {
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
pub fn send_with(socket: std.c.fd_t, bytes: []const u8, file: ?std.c.fd_t) isize {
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
pub fn receive_with(socket: std.c.fd_t, room: []u8, files: *FilesCame) isize {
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
    const private = if (is_macos) 0 else std.c.MSG.CMSG_CLOEXEC;
    const size = std.c.recvmsg(socket, &message, private);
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
pub fn can_try_again(failure: std.c.E, socket: std.c.fd_t, way: enum { read, write }) bool {
    if (failure == .INTR) return true;
    if (!is_macos or failure != .AGAIN) return false;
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

test {
    if (is_macos) {
        _ = @import("macos/clipboard.zig");
        _ = @import("macos/code_copies.zig");
        _ = @import("macos/desktop.zig");
        _ = @import("macos/drag.zig");
        _ = @import("macos/file_watch.zig");
        _ = @import("macos/font_finder.zig");
        _ = @import("macos/keys.zig");
        _ = @import("macos/notices.zig");
        _ = @import("macos/run_loop.zig");
        _ = @import("macos/wall_clock.zig");
        _ = @import("macos/window.zig");
    } else {
        _ = @import("file_watch.zig");
        _ = @import("font_finder.zig");
        _ = @import("keyboard.zig");
        _ = @import("keymap_test.zig");
        _ = @import("layer.zig");
        _ = @import("pointer.zig");
        _ = @import("text_transfer.zig");
        _ = @import("wall_clock.zig");
        _ = @import("linux_window.zig");
        _ = @import("wayland.zig");
        _ = @import("x11/window_test.zig");
        _ = @import("wayland_clipboard.zig");
        _ = @import("window_icon.zig");
    }
}
