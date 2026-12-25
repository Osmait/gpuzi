//! Memory, files and time as Windows gives them.

const std = @import("std");
const win32 = @import("win32.zig");

const Pages = []align(std.heap.page_size_min) u8;
const FilePages = []align(std.heap.page_size_min) const u8;

/// They stay reserved. Windows writes them nowhere, and takes them when it needs them.
pub fn give_back(pages: Pages) void {
    const reset = 0x00080000;
    const read_and_write = 0x04;
    _ = win32.VirtualAlloc(pages.ptr, pages.len, reset, read_and_write);
}

pub fn now_ns() u64 {
    // It never fails since Windows XP, and never changes while the computer is on.
    const state = struct {
        var steps_per_second: std.atomic.Value(i64) = .init(0);
    };
    var rate = state.steps_per_second.load(.monotonic);
    if (rate == 0) {
        _ = win32.QueryPerformanceFrequency(&rate);
        state.steps_per_second.store(rate, .monotonic);
    }
    var steps: i64 = 0;
    _ = win32.QueryPerformanceCounter(&steps);
    const exact = @as(u128, @intCast(steps)) * std.time.ns_per_s / @as(u64, @intCast(rate));
    return @intCast(exact);
}

/// To read it, while others may write it, rename it or delete it.
fn open(path: []const u8) win32.Handle {
    var room: [32 << 10]u16 = undefined;
    const read = 0x80000000;
    const shared_with_all = 1 | 2 | 4;
    const existing = 3;
    // Without it a folder does not open.
    const also_folders = 0x02000000;
    return open_with(win32.wide(path, &room), read, shared_with_all, existing, also_folders);
}

fn open_with(path: win32.Text, access: u32, share: u32, how: u32, flags: u32) win32.Handle {
    const file = win32.CreateFileW(path, access, share, null, how, flags, null);
    return if (win32.is_file(file)) file else null;
}

pub fn map_file(path: [*:0]const u8) ?FilePages {
    const file = open(std.mem.span(path)) orelse return null;
    defer _ = win32.CloseHandle(file);
    var size: i64 = 0;
    if (win32.GetFileSizeEx(file, &size) == 0) return null;
    if (size <= 0 or size > std.math.maxInt(u32)) return null;
    const read_only = 0x02;
    const mapping = win32.CreateFileMappingW(file, null, read_only, 0, 0, null) orelse return null;
    // What is mapped stays without it.
    defer _ = win32.CloseHandle(mapping);
    const to_read = 0x04;
    const bytes = win32.MapViewOfFile(mapping, to_read, 0, 0, 0) orelse return null;
    return @alignCast(bytes[0..@intCast(size)]);
}

pub fn unmap_file(map: FilePages) void {
    _ = win32.UnmapViewOfFile(map.ptr);
}

/// Since 1970. Null when nothing is there.
pub fn changed_ns(path: []const u8) ?i128 {
    const file = open(path) orelse return null;
    defer _ = win32.CloseHandle(file);
    var steps: u64 = 0;
    if (win32.GetFileTime(file, null, null, &steps) == 0) return null;
    const steps_before_1970 = 116_444_736_000_000_000;
    return (@as(i128, steps) - steps_before_1970) * 100;
}

pub fn find_symbol(library: *anyopaque, name: [:0]const u8) ?*const anyopaque {
    return GetProcAddress(library, name);
}

pub fn close_library(library: *anyopaque) void {
    _ = FreeLibrary(library);
}

pub fn own_folder(room: []u8) ?[]u8 {
    var units: [32 << 10]u16 = undefined;
    const count = GetCurrentDirectoryW(units.len, &units);
    if (count == 0 or count >= units.len) return null;
    // Each one is at most three bytes.
    if (std.unicode.calcWtf8Len(units[0..count]) > room.len) return null;
    return room[0 .. std.unicode.utf16LeToUtf8(room, units[0..count]) catch return null];
}

pub fn process_id() u32 {
    return GetCurrentProcessId();
}

pub fn read_file(path: []const u8, buffer: []u8) error{ TooLarge, Unreadable }![]u8 {
    const file = open(path);
    if (!win32.is_file(file)) return error.Unreadable;
    defer _ = win32.CloseHandle(file);
    var length: usize = 0;
    while (true) {
        // One byte more than the room says whether the file is larger.
        var extra: [1]u8 = undefined;
        const is_full = length == buffer.len;
        const rest = if (is_full) &extra else buffer[length..];
        var count: u32 = 0;
        const wanted: u32 = @intCast(@min(rest.len, 1 << 30));
        if (ReadFile(file, rest.ptr, wanted, &count, null) == 0) return error.Unreadable;
        if (count == 0) return buffer[0..length];
        if (is_full) return error.TooLarge;
        length += count;
    }
}

extern "kernel32" fn GetProcAddress(
    *anyopaque,
    [*:0]const u8,
) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn FreeLibrary(*anyopaque) callconv(.winapi) i32;
extern "kernel32" fn GetCurrentDirectoryW(u32, [*]u16) callconv(.winapi) u32;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
extern "kernel32" fn ReadFile(
    win32.Handle,
    [*]u8,
    u32,
    *u32,
    ?*anyopaque,
) callconv(.winapi) i32;

test "windows memory: a file is read where it is, and says when it changed" {
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    const io = std.testing.io;
    try folder.dir.writeFile(io, .{ .sub_path = "año.txt", .data = "letters" });
    var room: [std.fs.max_path_bytes]u8 = undefined;
    const size = try folder.dir.realPathFile(io, "año.txt", room[0 .. room.len - 1]);
    room[size] = 0;
    const path = room[0..size :0];
    const map = map_file(path).?;
    defer unmap_file(map);
    try std.testing.expectEqualStrings("letters", map);
    // After 2020.
    try std.testing.expect(changed_ns(path).? > 1_577_836_800 * std.time.ns_per_s);
    try std.testing.expectEqual(null, map_file("C:\\nowhere\\at\\all"));
    try std.testing.expectEqual(null, changed_ns("C:\\nowhere\\at\\all"));
}
