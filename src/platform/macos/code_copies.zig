//! Opens the library with the code of an app again and again while it runs (ADR 0065). The loader
//! gives back the library that it has when the file is the same one, so each time it is a copy.
//!
//! A Mac has no files without a name. The copies are in a folder of their own, among the temporary
//! files, until the app ends: who looks for the lines of the code reads them.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const assert = stdx.assert;

extern fn mkdtemp([*:0]u8) callconv(.c) ?[*:0]u8;

pub const CodeCopies = struct {
    /// Empty until the first one.
    folder_bytes: [std.fs.max_path_bytes:0]u8 = undefined,
    folder_size: u32 = 0,
    count: u32 = 0,

    /// Nothing that was loaded goes away, only its files.
    pub fn deinit(copies: *CodeCopies) void {
        if (copies.folder_size > 0) {
            const io = std.Options.debug_io;
            // What stays is among the temporary files, which the system cleans.
            std.Io.Dir.cwd().deleteTree(io, copies.folder()) catch {};
        }
        copies.* = undefined;
    }

    pub fn folder(copies: *const CodeCopies) [:0]const u8 {
        return copies.folder_bytes[0..copies.folder_size :0];
    }

    /// Null when it is not a library, or only a part of one. It is never closed here.
    pub fn open(copies: *CodeCopies, from: []const u8) ?*anyopaque {
        if (copies.folder_size == 0 and !copies.make_folder()) return null;
        const io = std.Options.debug_io;
        const cwd = std.Io.Dir.cwd();
        copies.count += 1;
        var room: [std.fs.max_path_bytes]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&room, "{s}/{d}.dylib", .{
            copies.folder(), copies.count,
        }, 0) catch return null;
        cwd.copyFile(from, cwd, path, io, .{}) catch return null;
        const library = std.c.dlopen(path, .{ .NOW = true });
        if (library == null) {
            const why = if (std.c.dlerror()) |text| std.mem.span(text) else "nobody says why";
            // A test that is right says nothing.
            if (!builtin.is_test) stdx.log.warn("the code was not loaded: {s}", .{why});
            // It goes with its folder otherwise.
            cwd.deleteFile(io, path) catch {};
        }
        return library;
    }

    fn make_folder(copies: *CodeCopies) bool {
        assert(copies.folder_size == 0);
        const parent = if (std.c.getenv("TMPDIR")) |said| std.mem.span(said) else "/tmp";
        const bytes = &copies.folder_bytes;
        // The system changes the letters at the end for others that nobody has.
        const name = std.fmt.bufPrintSentinel(bytes, "{s}/gpuzi-code-XXXXXX", .{
            std.mem.trimEnd(u8, parent, "/"),
        }, 0) catch return false;
        if (mkdtemp(name.ptr) == null) return false;
        copies.folder_size = @intCast(name.len);
        return true;
    }
};

test "code copies: what is no library is refused, and nothing stays behind" {
    const io = std.testing.io;
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    try folder.dir.writeFile(io, .{ .sub_path = "code.dylib", .data = "no library" });
    var room: [std.fs.max_path_bytes]u8 = undefined;
    const size = try folder.dir.realPath(io, &room);
    const path = try std.fmt.bufPrint(room[size..], "/code.dylib", .{});
    var copies: CodeCopies = .{};
    try std.testing.expectEqual(null, copies.open(room[0 .. size + path.len]));
    try std.testing.expectEqual(null, copies.open("/nothing/is/here.dylib"));
    var kept = copies.folder_bytes;
    const name = kept[0..copies.folder_size :0];
    // Only the person can look inside, and what was refused is not there.
    var found: std.c.Stat = undefined;
    try std.testing.expectEqual(0, std.c.fstatat(std.c.AT.FDCWD, name, &found, 0));
    try std.testing.expectEqual(0o700, found.mode & 0o777);
    var made = try std.Io.Dir.cwd().openDir(io, name, .{ .iterate = true });
    var entries = made.iterate();
    try std.testing.expectEqual(null, try entries.next(io));
    // Something that was loaded.
    try made.writeFile(io, .{ .sub_path = "9.dylib", .data = "a" });
    made.close(io);
    copies.deinit();
    try std.testing.expect(std.c.fstatat(std.c.AT.FDCWD, name, &found, 0) != 0);
}
