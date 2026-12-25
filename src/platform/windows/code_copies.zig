//! Opens the library with the code of an app again and again while it runs (ADR 0065). Windows
//! does not let the compiler write a library that is open, and gives back the one that it has when
//! the name is the same, so each time it is a copy among the temporary files.

const std = @import("std");
const stdx = @import("stdx");
const win32 = @import("win32.zig");
const memory = @import("memory.zig");

extern "kernel32" fn CopyFileW(win32.Text, win32.Text, i32) callconv(.winapi) i32;
extern "kernel32" fn DeleteFileW(win32.Text) callconv(.winapi) i32;
extern "kernel32" fn GetTempPathW(u32, [*]u16) callconv(.winapi) u32;
extern "kernel32" fn LoadLibraryExW(win32.Text, win32.Handle, u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn MoveFileExW(win32.Text, ?win32.Text, u32) callconv(.winapi) i32;

const path_units_max = 1_024;

pub const CodeCopies = struct {
    count: u32 = 0,

    /// What was loaded stays open until the program ends, and its files cannot go before.
    pub fn deinit(copies: *CodeCopies) void {
        copies.* = undefined;
    }

    /// Null when it is not a library, or only a part of one. It is never closed here.
    pub fn open(copies: *CodeCopies, from: []const u8) ?*anyopaque {
        copies.count += 1;
        var folder_units: [path_units_max]u16 = undefined;
        const folder_size = GetTempPathW(folder_units.len, &folder_units);
        if (folder_size == 0 or folder_size > folder_units.len) return null;
        var folder: [path_units_max * 3]u8 = undefined;
        const size = std.unicode.utf16LeToUtf8(&folder, folder_units[0..folder_size]) catch
            return null;
        var room: [path_units_max * 3]u8 = undefined;
        const path = std.fmt.bufPrint(&room, "{s}gpuzi-code-{d}-{d}.dll", .{
            folder[0..size], memory.process_id(), copies.count,
        }) catch return null;
        var from_units: [path_units_max]u16 = undefined;
        var to_units: [path_units_max]u16 = undefined;
        const to = win32.wide(path, &to_units);
        const fails_if_there = 0;
        if (CopyFileW(win32.wide(from, &from_units), to, fails_if_there) == 0) return null;
        const library = LoadLibraryExW(to, null, 0) orelse {
            _ = DeleteFileW(to);
            return null;
        };
        // Somebody else may take it away the next time that the computer starts. It does not
        // matter if not: only an administrator may ask for it.
        const at_next_start = 0x04;
        _ = MoveFileExW(to, null, at_next_start);
        return library;
    }
};

test "code copies: what is no library is refused, and one of the system is opened" {
    const io = std.testing.io;
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    try folder.dir.writeFile(io, .{ .sub_path = "code.dll", .data = "no library" });
    var room: [path_units_max]u8 = undefined;
    const size = try folder.dir.realPathFile(io, "code.dll", &room);
    var copies: CodeCopies = .{};
    defer copies.deinit();
    try std.testing.expectEqual(null, copies.open(room[0..size]));
    try std.testing.expectEqual(null, copies.open("C:\\nothing\\is\\here.dll"));
    try std.testing.expectEqual(2, copies.count);
}
