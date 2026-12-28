//! The one place where this layer chooses the system that it is compiled for. The rest of it names
//! what is here, and knows no system.

const std = @import("std");
const builtin = @import("builtin");

const is_macos = builtin.os.tag == .macos;
const is_windows = builtin.os.tag == .windows;

pub const Window = if (is_macos)
    @import("macos/window.zig").MacWindow
else if (is_windows)
    @import("windows/window.zig").WinWindow
else
    @import("linux_window.zig").LinuxWindow;

/// The one of a Mac keeps the same books, without a bus.
pub const Desktop = if (is_macos)
    @import("macos/desktop.zig").MacDesktop
else if (is_windows)
    @import("windows/desktop.zig").WinDesktop
else
    @import("desktop.zig").Desktop;

pub const FontFinder = if (is_macos)
    @import("macos/font_finder.zig").FontFinder
else if (is_windows)
    @import("windows/font_finder.zig").FontFinder
else
    @import("font_finder.zig").FontFinder;

pub const list_families = if (is_macos)
    @import("macos/font_finder.zig").list_families
else if (is_windows)
    @import("windows/font_finder.zig").list_families
else
    @import("font_finder.zig").list_families;

pub const WallClock = if (is_macos)
    @import("macos/wall_clock.zig").WallClock
else if (is_windows)
    @import("windows/wall_clock.zig").WallClock
else
    @import("wall_clock.zig").WallClock;

pub const FileWatch = if (is_macos)
    @import("macos/file_watch.zig").FileWatch
else if (is_windows)
    @import("windows/file_watch.zig").FileWatch
else
    @import("file_watch.zig").FileWatch;

/// What talks to threads and to other programs.
pub const sockets = if (is_windows) @import("windows/sockets.zig") else @import("sockets.zig");

/// Where the libraries are copied that an app takes its code from while it runs (ADR 0065). Null
/// where a file needs no name.
pub const CodeCopies: ?type = if (is_macos)
    @import("macos/code_copies.zig").CodeCopies
else if (is_windows)
    @import("windows/code_copies.zig").CodeCopies
else
    null;

/// What a library that is open calls so. Null when it has nothing with that name.
pub fn find_symbol(library: *anyopaque, name: [:0]const u8) ?*const anyopaque {
    if (is_windows) return @import("windows/memory.zig").find_symbol(library, name);
    return std.c.dlsym(library, name);
}

/// Nothing may point into it.
pub fn close_library(library: *anyopaque) void {
    if (is_windows) return @import("windows/memory.zig").close_library(library);
    _ = std.c.dlclose(library);
}

/// Whether a whole path starts with the letter of a disk, and has its folders apart as Windows.
pub const has_disks = is_windows;

/// The folder where the program was started. Null when it does not fit.
pub fn own_folder(room: []u8) ?[]u8 {
    if (is_windows) return @import("windows/memory.zig").own_folder(room);
    const folder = std.c.getcwd(room.ptr, room.len) orelse return null;
    return std.mem.span(@as([*:0]u8, @ptrCast(folder)));
}

/// Asks for small pages in what is large and mostly never written, where the pages may be large.
pub fn want_small_pages(pages: []align(std.heap.page_size_min) u8) void {
    if (builtin.os.tag != .linux or pages.len == 0) return;
    // It is only advice: without it there is more memory in use, and nothing else changes.
    _ = std.c.madvise(pages.ptr, pages.len, std.c.MADV.NOHUGEPAGE);
}

/// What is there is not needed any more. Linux gives the pages back now, and the others when
/// somebody else needs them.
pub fn give_pages_back(pages: []align(std.heap.page_size_min) u8) void {
    if (is_windows) return @import("windows/memory.zig").give_back(pages);
    const advice = if (is_macos) std.c.MADV.FREE else std.c.MADV.DONTNEED;
    _ = std.c.madvise(pages.ptr, pages.len, advice);
}

/// Whether what was given back is zero from then on. Only a test looks.
pub const gives_zeros = builtin.os.tag == .linux;

/// The time that only goes forward, in nanoseconds.
pub fn now_ns() u64 {
    if (is_windows) return @import("windows/memory.zig").now_ns();
    var time: std.c.timespec = undefined;
    if (std.c.clock_gettime(.MONOTONIC, &time) != 0) unreachable;
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

/// The bytes of a file, as the system lends them. Null when it cannot be read.
pub fn map_file(path: [*:0]const u8) ?[]align(std.heap.page_size_min) const u8 {
    if (is_windows) return @import("windows/memory.zig").map_file(path);
    const flags: std.c.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true };
    const descriptor = std.c.open(path, flags);
    if (descriptor < 0) return null;
    defer _ = std.c.close(descriptor);
    const size = std.c.lseek(descriptor, 0, std.c.SEEK.END);
    if (size <= 0 or size > std.math.maxInt(u32)) return null;
    return std.posix.mmap(
        null,
        @intCast(size),
        .{ .READ = true },
        .{ .TYPE = .PRIVATE },
        descriptor,
        0,
    ) catch null;
}

pub fn unmap_file(map: []align(std.heap.page_size_min) const u8) void {
    if (is_windows) return @import("windows/memory.zig").unmap_file(map);
    std.posix.munmap(map);
}

/// Whether the clock wakes up the app with a descriptor, or with the end of the wait.
pub const clock_has_alarm = builtin.os.tag == .linux;

/// When what is there last changed, since 1970. Null when nothing is there.
pub fn changed_ns(path: [:0]const u8) ?i128 {
    if (is_windows) return @import("windows/memory.zig").changed_ns(path);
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

/// Which one of those that run now is this one.
pub fn process_id() u32 {
    if (is_windows) return @import("windows/memory.zig").process_id();
    return @intCast(std.c.getpid());
}

/// Whether there is a file there that the app may read.
pub fn can_read(path: [:0]const u8) bool {
    if (is_windows) return changed_ns(path) != null;
    return std.c.access(path, std.c.R_OK) == 0;
}

/// All of the file, which has to fit in `buffer`.
pub fn read_file(path: [:0]const u8, buffer: []u8) error{ TooLarge, Unreadable }![]u8 {
    if (is_windows) return @import("windows/memory.zig").read_file(path, buffer);
    const flags: std.c.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true };
    const descriptor = std.c.open(path, flags);
    if (descriptor < 0) return error.Unreadable;
    defer _ = std.c.close(descriptor);
    var length: usize = 0;
    while (true) {
        // One byte more than the room says whether the file is larger.
        if (length == buffer.len) {
            var extra: [1]u8 = undefined;
            const more = std.c.read(descriptor, &extra, 1);
            if (more < 0) return error.Unreadable;
            if (more > 0) return error.TooLarge;
            return buffer[0..length];
        }
        const count = std.c.read(descriptor, buffer[length..].ptr, buffer.len - length);
        if (count < 0) return error.Unreadable;
        if (count == 0) return buffer[0..length];
        length += @intCast(count);
    }
}

test {
    // The themes of icons are found by paths that are written as those of Unix.
    if (!is_windows) _ = @import("icons.zig");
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
    } else if (is_windows) {
        _ = @import("windows/clipboard.zig");
        _ = @import("windows/code_copies.zig");
        _ = @import("windows/desktop.zig");
        _ = @import("windows/file_watch.zig");
        _ = @import("windows/font_finder.zig");
        _ = @import("windows/keys.zig");
        _ = @import("windows/memory.zig");
        _ = @import("windows/sockets.zig");
        _ = @import("windows/wall_clock.zig");
        _ = @import("windows/surface.zig");
        _ = @import("windows/win32.zig");
        _ = @import("windows/window.zig");
        _ = @import("windows/window_test.zig");
        _ = @import("windows/script_test.zig");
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
        _ = @import("outputs.zig");
        _ = @import("wayland.zig");
        _ = @import("x11/window_test.zig");
        _ = @import("x11/drag_test.zig");
        _ = @import("x11/paste_test.zig");
        _ = @import("x11/script_test.zig");
        _ = @import("x11/wheel_test.zig");
        _ = @import("x11/window_more_test.zig");
        _ = @import("wayland_clipboard.zig");
        _ = @import("window_icon.zig");
    }
}
