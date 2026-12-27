//! Compressed data in memory, in the zlib format of PNG. Only memory: nothing here touches a file,
//! so a deterministic layer may use it.

const std = @import("std");
const reserve = @import("reserve.zig").reserve;
const release = @import("reserve.zig").release;
const assert = @import("assert.zig").assert;
const flate = std.compress.flate;

/// What `inflate` needs to look back at.
pub const window_size = flate.max_window_len;

/// Fills `out`, or says that `compressed` has less than that or is damaged. What it has after it is
/// not looked at.
pub fn inflate(compressed: []const u8, window: []u8, out: []u8) error{Damaged}!void {
    assert(window.len >= window_size);
    var input: std.Io.Reader = .fixed(compressed);
    var decompress: flate.Decompress = .init(&input, .zlib, window[0..window_size]);
    decompress.reader.readSliceAll(out) catch return error.Damaged;
    // One that has no more than this has to have its end too.
    var extra: [1]u8 = undefined;
    _ = decompress.reader.readSliceShort(&extra) catch return error.Damaged;
}

/// Of something that does not say how large it is. Returns what it was, which is in `out`.
pub fn inflate_into(
    compressed: []const u8,
    window: []u8,
    out: []u8,
) error{ Damaged, NoRoom }![]const u8 {
    assert(window.len >= window_size);
    var input: std.Io.Reader = .fixed(compressed);
    var decompress: flate.Decompress = .init(&input, .zlib, window[0..window_size]);
    const size = decompress.reader.readSliceShort(out) catch return error.Damaged;
    if (size == out.len) {
        // One that is exactly as large as the room has its end now.
        var extra: [1]u8 = undefined;
        const more = decompress.reader.readSliceShort(&extra) catch return error.Damaged;
        if (more > 0) return error.NoRoom;
    }
    return out[0..size];
}

/// The other way, without asking for memory: quickly, and not as small as it could be. What it
/// returns is in `out`, which has to be larger than 8 bytes.
pub fn deflate_into(bytes: []const u8, window: []u8, out: []u8) error{NoRoom}![]const u8 {
    assert(window.len >= window_size);
    var output: std.Io.Writer = .fixed(out);
    const room = window[0..window_size];
    var compress = flate.Compress.init(&output, room, .zlib, .fastest) catch return error.NoRoom;
    compress.writer.writeAll(bytes) catch return error.NoRoom;
    compress.finish() catch return error.NoRoom;
    return output.buffered();
}

/// For tests and tools, which may ask for memory.
pub fn deflate(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    // The compressor wants some room from the start.
    var compressed: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    errdefer compressed.deinit();
    const window = try reserve(allocator, u8, flate.max_window_len);
    defer release(allocator, window);
    var compress: flate.Compress = try .init(&compressed.writer, window, .zlib, .level_6);
    try compress.writer.writeAll(bytes);
    try compress.finish();
    return compressed.toOwnedSlice();
}

test "zlib: without asking for memory, and an end that is too near" {
    const allocator = std.testing.allocator;
    const window = try allocator.alloc(u8, window_size);
    defer allocator.free(window);
    var bytes: [5_000]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(1);
    // It repeats, and yet it does not fit in little.
    for (&bytes, 0..) |*byte, index| byte.* = if (index % 3 == 0) 7 else prng.random().int(u8);
    var room: [6_000]u8 = undefined;
    const compressed = try deflate_into(&bytes, window, &room);
    var out: [bytes.len]u8 = undefined;
    try inflate(compressed, window, &out);
    try std.testing.expectEqualStrings(&bytes, &out);
    const size = compressed.len;
    for ([_]usize{ 9, 100, size / 2, size - 1 }) |short| {
        try std.testing.expectError(error.NoRoom, deflate_into(&bytes, window, room[0..short]));
    }
}

test "zlib: what is deflated inflates to the same, or to as much of it as is asked for" {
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
    // What is left is of nobody.
    @memset(&out, 0);
    try inflate(compressed, window, out[0 .. out.len - 1]);
    try std.testing.expectEqualStrings(bytes[0 .. bytes.len - 1], out[0 .. out.len - 1]);
    // And one without its end was cut.
    const cut = compressed[0 .. compressed.len - 1];
    try std.testing.expectError(error.Damaged, inflate(cut, window, &out));
    // The same for one that does not say how large it is, with exactly the room that it needs.
    try std.testing.expectEqualStrings(bytes, try inflate_into(compressed, window, &out));
    try std.testing.expectError(error.Damaged, inflate_into(cut, window, &out));
    try std.testing.expectEqualStrings(bytes, try inflate_into(compressed, window, &longer));
    const less = out[0 .. out.len - 1];
    try std.testing.expectError(error.NoRoom, inflate_into(compressed, window, less));
}
