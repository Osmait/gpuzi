//! Compressed data in memory, in the zlib format of PNG. Only memory: nothing here touches a file,
//! so a deterministic layer may use it.

const std = @import("std");
const assert = @import("assert.zig").assert;
const flate = std.compress.flate;

/// What `inflate` needs to look back at.
pub const window_size = flate.max_window_len;

/// Fills `out` exactly, or says that `compressed` is not that.
pub fn inflate(compressed: []const u8, window: []u8, out: []u8) error{Damaged}!void {
    assert(window.len >= window_size);
    var input: std.Io.Reader = .fixed(compressed);
    var decompress: flate.Decompress = .init(&input, .zlib, window[0..window_size]);
    decompress.reader.readSliceAll(out) catch return error.Damaged;
    // More than was announced.
    var extra: [1]u8 = undefined;
    const read = decompress.reader.readSliceShort(&extra) catch return error.Damaged;
    if (read != 0) return error.Damaged;
}

/// For tests and tools, which may ask for memory.
pub fn deflate(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    // The compressor wants some room from the start.
    var compressed: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    errdefer compressed.deinit();
    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);
    var compress: flate.Compress = try .init(&compressed.writer, window, .zlib, .level_6);
    try compress.writer.writeAll(bytes);
    try compress.finish();
    return compressed.toOwnedSlice();
}

test "zlib: what is deflated inflates to the same, and nothing more or less" {
    const allocator = std.testing.allocator;
    const bytes = "abcabcabcabc and then something else entirely";
    const compressed = try deflate(allocator, bytes);
    defer allocator.free(compressed);
    const window = try allocator.alloc(u8, window_size);
    defer allocator.free(window);
    var out: [bytes.len]u8 = undefined;
    try inflate(compressed, window, &out);
    try std.testing.expectEqualStrings(bytes, &out);
    var longer: [bytes.len + 1]u8 = undefined;
    try std.testing.expectError(error.Damaged, inflate(compressed, window, &longer));
    try std.testing.expectError(error.Damaged, inflate(compressed, window, out[0 .. out.len - 1]));
}
