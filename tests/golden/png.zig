//! Writes PNG files and reads back the ones written here: 8-bit RGBA without filters.

const std = @import("std");
const flate = std.compress.flate;

const signature = "\x89PNG\r\n\x1a\n";
const bytes_per_pixel = 4;
/// 8 bits per channel, RGBA, and the only compression, filter and interlacing used here.
const header_tail = [_]u8{ 8, 6, 0, 0, 0 };
const side_max = 4_096;

pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []const u8,
};

pub fn encode(arena: std.mem.Allocator, image: Image) ![]const u8 {
    if (image.pixels.len != image.width * image.height * bytes_per_pixel) return error.WrongSize;
    var compressed: std.Io.Writer.Allocating = try .initCapacity(arena, 4096);
    const window = try arena.alloc(u8, flate.max_window_len);
    var compress: flate.Compress = try .init(&compressed.writer, window, .zlib, .level_6);
    const stride = image.width * bytes_per_pixel;
    for (0..image.height) |row| {
        try compress.writer.writeByte(0);
        try compress.writer.writeAll(image.pixels[row * stride ..][0..stride]);
    }
    try compress.finish();

    var file: std.Io.Writer.Allocating = .init(arena);
    try file.writer.writeAll(signature);
    var header: [13]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], image.width, .big);
    std.mem.writeInt(u32, header[4..8], image.height, .big);
    header[8..].* = header_tail;
    try write_chunk(&file.writer, "IHDR", &header);
    try write_chunk(&file.writer, "IDAT", compressed.written());
    try write_chunk(&file.writer, "IEND", "");
    return file.written();
}

fn write_chunk(writer: *std.Io.Writer, name: *const [4]u8, data: []const u8) !void {
    try writer.writeInt(u32, @intCast(data.len), .big);
    try writer.writeAll(name);
    try writer.writeAll(data);
    var checksum: std.hash.Crc32 = .init();
    checksum.update(name);
    checksum.update(data);
    try writer.writeInt(u32, checksum.final(), .big);
}

pub fn decode(arena: std.mem.Allocator, bytes: []const u8) !Image {
    var reader: std.Io.Reader = .fixed(bytes);
    if (!std.mem.eql(u8, try reader.take(signature.len), signature)) return error.NotPng;
    const header = try read_chunk(&reader, "IHDR");
    if (header.len != 13) return error.BadHeader;
    if (!std.mem.eql(u8, header[8..], &header_tail)) return error.NotWrittenHere;
    const width = std.mem.readInt(u32, header[0..4], .big);
    const height = std.mem.readInt(u32, header[4..8], .big);
    if (width == 0 or width > side_max) return error.BadHeader;
    if (height == 0 or height > side_max) return error.BadHeader;

    var data: std.Io.Reader = .fixed(try read_chunk(&reader, "IDAT"));
    const window = try arena.alloc(u8, flate.max_window_len);
    var decompress: flate.Decompress = .init(&data, .zlib, window);
    const stride = width * bytes_per_pixel;
    const pixels = try arena.alloc(u8, height * stride);
    for (0..height) |row| {
        if (try decompress.reader.takeByte() != 0) return error.NotWrittenHere;
        try decompress.reader.readSliceAll(pixels[row * stride ..][0..stride]);
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn read_chunk(reader: *std.Io.Reader, name: *const [4]u8) ![]const u8 {
    const size = try reader.takeInt(u32, .big);
    const start = reader.seek;
    if (!std.mem.eql(u8, try reader.take(4), name)) return error.NotWrittenHere;
    const data = try reader.take(size);
    const checksum = std.hash.Crc32.hash(reader.buffer[start..reader.seek]);
    if (try reader.takeInt(u32, .big) != checksum) return error.Damaged;
    return data;
}

test "png: what is written is read back, and damage is noticed" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var pixels: [5 * 3 * bytes_per_pixel]u8 = undefined;
    for (&pixels, 0..) |*byte, index| byte.* = @truncate(index * 7);
    const bytes = try encode(arena.allocator(), .{ .width = 5, .height = 3, .pixels = &pixels });
    const image = try decode(arena.allocator(), bytes);
    try std.testing.expectEqual(5, image.width);
    try std.testing.expectEqual(3, image.height);
    try std.testing.expectEqualSlices(u8, &pixels, image.pixels);

    const damaged = try arena.allocator().dupe(u8, bytes);
    damaged[bytes.len / 2] ^= 1;
    try std.testing.expectError(error.Damaged, decode(arena.allocator(), damaged));
}
