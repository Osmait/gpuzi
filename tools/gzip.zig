//! Reads a whole file that is compressed with gzip.

const std = @import("std");

/// The largest test of Unicode takes 8 MB.
const size_max = 1 << 24;

pub fn read(
    arena: std.mem.Allocator,
    io: std.Io,
    directory: []const u8,
    name: []const u8,
) ![]const u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}.gz", .{ directory, name });
    const small = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(size_max));
    var input: std.Io.Reader = .fixed(small);
    const window = try arena.alloc(u8, std.compress.flate.max_window_len);
    var decompress: std.compress.flate.Decompress = .init(&input, .gzip, window);
    return decompress.reader.allocRemaining(arena, .limited(size_max));
}
