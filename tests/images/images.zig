//! Checks the PNG decoder of the scene against files of every kind, written here by an encoder of
//! its own, against damaged copies of them, and against PngSuite (ADR 0040), whose pixels were
//! found by another decoder and Pillow. And the readers of SVG and of photos against files that are
//! right and damaged ones.
//!
//! images SUITE_DIRECTORY PHOTOS_DIRECTORY PROFILES_DIRECTORY [--ledger FILE]

const std = @import("std");
const ledger = @import("ledger");
const photo_files = @import("photo_files.zig");
const profile_files = @import("profile_files.zig");
const scene = @import("scene");
const svg_cases = @import("svg_cases.zig");
const svg_files = @import("svg_files.zig");
const stdx = @import("stdx");
const png = scene.png;
const assert = stdx.assert;

/// What another decoder read in each file of PngSuite.
const Expected = struct {
    name: []const u8,
    width: u32 = 0,
    height: u32 = 0,
    /// SHA-256 of 8-bit RGBA with straight alpha, in hexadecimal.
    digest: []const u8 = "",
    /// A damaged file, which has to be refused.
    refused: bool = false,
};

const suite: []const Expected = @import("png_suite_expected");
const file_size_max = 1 << 20;

const signature = "\x89PNG\r\n\x1a\n";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    if (words.len < 4) return error.WrongArguments;
    const directory = words[1];
    var ledger_path: ?[]const u8 = null;
    if (words.len == 6 and std.mem.eql(u8, words[4], "--ledger")) {
        ledger_path = words[5];
    } else if (words.len != 4) return error.WrongArguments;
    const kinds = try every_kind(arena);
    std.debug.print("images: {d} kinds read right\n", .{kinds});
    const damaged = try every_damage(arena);
    std.debug.print("images: {d} damaged files refused, none crashed\n", .{damaged});
    const read = try png_suite(arena, init.io, directory);
    std.debug.print("images: PngSuite, {d} files read as Pillow reads them, {d} refused\n", .{
        read,
        suite.len - read,
    });
    const drawings = try svg_files.every_file(arena);
    std.debug.print("images: damaged drawings, {d} refused and {d} drawn, none crashed\n", .{
        drawings.refused,
        drawings.read,
    });
    const drawn = try svg_cases.every_case(arena);
    std.debug.print("images: {d} drawings as other programs draw them, {d} refused\n", .{
        drawn.same,
        drawn.refused,
    });
    const photos = try photo_files.every_file(arena, init.io, words[2]);
    std.debug.print("images: {d} photos read as other programs read them\n", .{photos.files});
    std.debug.print("images: damaged photos, {d} refused and {d} read, none crashed\n", .{
        photos.refused,
        photos.read,
    });
    const profiles = try profile_files.every_file(arena, init.io, words[3]);
    std.debug.print("images: {d} profiles seen as LittleCMS shows them\n", .{profiles.files});
    std.debug.print("images: damaged profiles, {d} refused and {d} read, none crashed\n", .{
        profiles.refused,
        profiles.read,
    });
    const checks = [_][]const u8{
        "images.drawings", "faults.images",   "faults.svg",       "faults.photos",
        "images.photos",   "images.profiles", "images.png_suite", "images.other_kinds",
    };
    if (ledger_path) |path| try ledger.write(init.io, path, &checks);
}

/// Each file of the suite as the other decoder read it, and every damaged one refused. Returns
/// how many were read.
fn png_suite(arena: std.mem.Allocator, io: std.Io, path: []const u8) !u32 {
    var directory = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer directory.close(io);
    var count: u32 = 0;
    var iterator = directory.iterate();
    while (try iterator.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".png")) continue;
        count += 1;
        _ = expected_of(entry.name) orelse {
            std.debug.print("images: {s} is not in expected.zon\n", .{entry.name});
            return error.FileNotExpected;
        };
    }
    if (count != suite.len) return error.FileMissing;
    var read: u32 = 0;
    for (suite) |expected| {
        const limit: std.Io.Limit = .limited(file_size_max);
        const bytes = try directory.readFileAlloc(io, expected.name, arena, limit);
        const pixels = decode_file(arena, bytes) catch |failure| {
            if (expected.refused) continue;
            std.debug.print("images: {s}: {s}\n", .{ expected.name, @errorName(failure) });
            return error.SuiteFileRefused;
        };
        if (expected.refused) {
            std.debug.print("images: {s} is damaged, and was read\n", .{expected.name});
            return error.DamagedFileRead;
        }
        if (pixels.width != expected.width or pixels.height != expected.height) {
            return error.SizeDiffers;
        }
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(pixels.pixels, &digest, .{});
        const hex = std.fmt.bytesToHex(digest, .lower);
        if (!std.mem.eql(u8, &hex, expected.digest)) {
            std.debug.print("images: {s}: other pixels\n", .{expected.name});
            return error.PixelsDiffer;
        }
        read += 1;
    }
    return read;
}

fn expected_of(name: []const u8) ?Expected {
    for (suite) |expected| {
        if (std.mem.eql(u8, expected.name, name)) return expected;
    }
    return null;
}

fn decode_file(arena: std.mem.Allocator, bytes: []const u8) !png.Image {
    const header = try png.read_header(bytes);
    const room = try arena.alloc(u8, png.room_size(header, bytes.len));
    const pixels = try arena.alloc(u8, png.pixels_size(header));
    return png.decode(bytes, room, pixels);
}

/// Every color type and depth, with and without interlacing, at sizes that leave passes empty and
/// rows of bits half full. Returns how many were read.
fn every_kind(arena: std.mem.Allocator) !u32 {
    var prng: stdx.Prng = .init(7);
    const kinds = [_]struct { color: png.ColorType, depths: []const u8 }{
        .{ .color = .gray, .depths = &.{ 1, 2, 4, 8, 16 } },
        .{ .color = .palette, .depths = &.{ 1, 2, 4, 8 } },
        .{ .color = .rgb, .depths = &.{ 8, 16 } },
        .{ .color = .gray_alpha, .depths = &.{ 8, 16 } },
        .{ .color = .rgba, .depths = &.{ 8, 16 } },
    };
    var count: u32 = 0;
    for (kinds) |kind| for (kind.depths) |depth| for ([_]bool{ false, true }) |interlaced| {
        for ([_][2]u32{ .{ 1, 1 }, .{ 3, 2 }, .{ 9, 7 }, .{ 17, 13 } }) |size| {
            const header: png.Header = .{
                .width = size[0],
                .height = size[1],
                .depth = depth,
                .color = kind.color,
                .interlaced = interlaced,
            };
            const image = try random_image(arena, &prng, header);
            const bytes = try image.encode(arena);
            const read = try png.read_header(bytes);
            if (!std.meta.eql(header, read)) return error.HeaderDiffers;
            const room = try arena.alloc(u8, png.room_size(read, bytes.len));
            const pixels = try arena.alloc(u8, png.pixels_size(read));
            const decoded = try png.decode(bytes, room, pixels);
            const expected = try image.expected(arena);
            if (!std.mem.eql(u8, expected, decoded.pixels)) return error.PixelsDiffer;
            count += 1;
        }
    };
    if (count != 15 * 2 * 4) return error.KindsMissing;
    return count;
}

/// Each byte of a file of each kind changed in three ways, and the file cut at each byte. Any of
/// them may be read or refused, but a crash ends this program, and with it the check. Returns how
/// many were refused.
fn every_damage(arena: std.mem.Allocator) !u32 {
    var prng: stdx.Prng = .init(11);
    var refused: u32 = 0;
    var tried: u32 = 0;
    for ([_]png.ColorType{ .gray, .palette, .rgb, .gray_alpha, .rgba }) |color| {
        const header: png.Header = .{
            .width = 5,
            .height = 4,
            .depth = if (color == .palette) 2 else 8,
            .color = color,
            .interlaced = color == .palette,
        };
        const bytes = try (try random_image(arena, &prng, header)).encode(arena);
        // Room for a header that says a little more than the right one.
        const room = try arena.alloc(u8, png.room_size(header, bytes.len) * 4);
        const changed = try arena.dupe(u8, bytes);
        for (0..bytes.len) |at| {
            for ([_]u8{ 0x01, 0x80, 0xff }) |flip| {
                @memcpy(changed, bytes);
                changed[at] ^= flip;
                tried += 1;
                refused += @intFromBool(try is_refused(arena, changed, room));
            }
            tried += 1;
            refused += @intFromBool(try is_refused(arena, bytes[0..at], room));
        }
        const pixels = try arena.alloc(u8, png.pixels_size(header));
        const short = room[0 .. png.room_size(header, bytes.len) - 1];
        const refusal = png.decode(bytes, short, pixels);
        if (refusal != error.NoRoom) return error.TooLittleRoomAccepted;
    }
    // Most changes break the sum of their chunk, so nearly all are refused.
    if (refused * 4 < tried * 3) return error.TooFewRefused;
    return refused;
}

fn is_refused(arena: std.mem.Allocator, bytes: []const u8, room: []u8) !bool {
    const header = png.read_header(bytes) catch return true;
    if (png.room_size(header, bytes.len) > room.len) return true;
    const pixels = try arena.alloc(u8, png.pixels_size(header));
    _ = png.decode(bytes, room, pixels) catch return true;
    return false;
}

fn channels_of(color: png.ColorType) u32 {
    return switch (color) {
        .gray, .palette => 1,
        .gray_alpha => 2,
        .rgb => 3,
        .rgba => 4,
        _ => unreachable,
    };
}

fn row_size(header: png.Header, width: u32) u32 {
    const bits = @as(u64, width) * header.depth * channels_of(header.color);
    return @intCast((bits + 7) / 8);
}

fn pixel_size(header: png.Header) u32 {
    return @max(1, @as(u32, header.depth) * channels_of(header.color) / 8);
}

fn paeth(left: u8, up: u8, corner: u8) u8 {
    const estimate = @as(i16, left) + up - corner;
    const to_left = @abs(estimate - left);
    const to_up = @abs(estimate - up);
    const to_corner = @abs(estimate - corner);
    if (to_left <= to_up and to_left <= to_corner) return left;
    if (to_up <= to_corner) return up;
    return corner;
}

const Pass = struct {
    x: u32,
    y: u32,
    dx: u32,
    dy: u32,

    fn columns(pass: Pass, width: u32) u32 {
        return if (width > pass.x) (width - pass.x + pass.dx - 1) / pass.dx else 0;
    }

    fn rows(pass: Pass, height: u32) u32 {
        return if (height > pass.y) (height - pass.y + pass.dy - 1) / pass.dy else 0;
    }
};

const whole: Pass = .{ .x = 0, .y = 0, .dx = 1, .dy = 1 };

/// From the standard, written again here so that a mistake in the decoder is not copied.
const adam7 = [_]Pass{
    .{ .x = 0, .y = 0, .dx = 8, .dy = 8 },
    .{ .x = 4, .y = 0, .dx = 8, .dy = 8 },
    .{ .x = 0, .y = 4, .dx = 4, .dy = 8 },
    .{ .x = 2, .y = 0, .dx = 4, .dy = 4 },
    .{ .x = 0, .y = 2, .dx = 2, .dy = 4 },
    .{ .x = 1, .y = 0, .dx = 2, .dy = 2 },
    .{ .x = 0, .y = 1, .dx = 1, .dy = 2 },
};

/// Writes what `png.decode` reads, of any kind, with each filter in turn.
const TestImage = struct {
    header: png.Header,
    /// One sample per channel and pixel, row after row, as the file has them before packing.
    samples: []const u16,
    palette: []const [4]u8 = &.{},
    key: ?[3]u16 = null,

    fn encode(image: TestImage, arena: std.mem.Allocator) ![]const u8 {
        const header = image.header;
        var raw: std.ArrayList(u8) = .empty;
        const passes: []const Pass = if (header.interlaced) &adam7 else &.{whole};
        for (passes) |pass| {
            const width = pass.columns(header.width);
            const height = pass.rows(header.height);
            if (width == 0 or height == 0) continue;
            var previous: ?[]const u8 = null;
            for (0..height) |row| {
                const line = try arena.alloc(u8, row_size(header, width));
                @memset(line, 0);
                for (0..width) |column| {
                    const x = pass.x + @as(u32, @intCast(column)) * pass.dx;
                    const y = pass.y + @as(u32, @intCast(row)) * pass.dy;
                    image.pack(line, @intCast(column), x, y);
                }
                const filter: u8 = @intCast(row % 5);
                try raw.append(arena, filter);
                try raw.appendSlice(arena, try filtered(arena, line, previous, filter, header));
                previous = line;
            }
        }
        const data = try stdx.zlib.deflate(arena, raw.items);
        var file: std.ArrayList(u8) = .empty;
        try file.appendSlice(arena, signature);
        var ihdr: [13]u8 = undefined;
        std.mem.writeInt(u32, ihdr[0..4], header.width, .big);
        std.mem.writeInt(u32, ihdr[4..8], header.height, .big);
        const interlaced: u8 = @intFromBool(header.interlaced);
        ihdr[8..13].* = .{ header.depth, @backingInt(header.color), 0, 0, interlaced };
        try write_chunk(arena, &file, "IHDR", &ihdr);
        // One that a reader may skip.
        try write_chunk(arena, &file, "tEXt", "Comment\x00made by a test");
        if (image.palette.len > 0) {
            var colors: std.ArrayList(u8) = .empty;
            var alphas: std.ArrayList(u8) = .empty;
            for (image.palette) |color| {
                try colors.appendSlice(arena, color[0..3]);
                try alphas.append(arena, color[3]);
            }
            try write_chunk(arena, &file, "PLTE", colors.items);
            try write_chunk(arena, &file, "tRNS", alphas.items);
        }
        if (image.key) |key| {
            var bytes: [6]u8 = undefined;
            for (key, 0..) |value, index| {
                std.mem.writeInt(u16, bytes[index * 2 ..][0..2], value, .big);
            }
            const used = if (header.color == .gray) bytes[0..2] else &bytes;
            try write_chunk(arena, &file, "tRNS", used);
        }
        // In two parts, as encoders often do.
        const half = data.len / 2;
        try write_chunk(arena, &file, "IDAT", data[0..half]);
        try write_chunk(arena, &file, "IDAT", data[half..]);
        try write_chunk(arena, &file, "IEND", "");
        return file.items;
    }

    fn pack(image: TestImage, line: []u8, column: u32, x: u32, y: u32) void {
        const header = image.header;
        const channels = channels_of(header.color);
        for (0..channels) |channel| {
            const value = image.samples[(y * header.width + x) * channels + channel];
            const index = column * channels + @as(u32, @intCast(channel));
            switch (header.depth) {
                16 => std.mem.writeInt(u16, line[index * 2 ..][0..2], value, .big),
                8 => line[index] = @intCast(value),
                else => {
                    const bit = index * header.depth;
                    const shift: u3 = @intCast(8 - header.depth - bit % 8);
                    line[bit / 8] |= @as(u8, @intCast(value)) << shift;
                },
            }
        }
    }

    fn filtered(
        arena: std.mem.Allocator,
        line: []const u8,
        previous: ?[]const u8,
        filter: u8,
        header: png.Header,
    ) ![]const u8 {
        const pixel = pixel_size(header);
        const out = try arena.alloc(u8, line.len);
        for (line, 0..) |byte, index| {
            const left: u8 = if (index >= pixel) line[index - pixel] else 0;
            const up: u8 = if (previous) |above| above[index] else 0;
            const has_corner = previous != null and index >= pixel;
            const corner: u8 = if (has_corner) previous.?[index - pixel] else 0;
            out[index] = byte -% switch (filter) {
                0 => 0,
                1 => left,
                2 => up,
                3 => @as(u8, @intCast((@as(u16, left) + up) / 2)),
                4 => paeth(left, up, corner),
                else => unreachable,
            };
        }
        return out;
    }

    fn write_chunk(
        arena: std.mem.Allocator,
        file: *std.ArrayList(u8),
        name: *const [4]u8,
        data: []const u8,
    ) !void {
        var number: [4]u8 = undefined;
        std.mem.writeInt(u32, &number, @intCast(data.len), .big);
        try file.appendSlice(arena, &number);
        var crc: std.hash.Crc32 = .init();
        crc.update(name);
        crc.update(data);
        try file.appendSlice(arena, name);
        try file.appendSlice(arena, data);
        std.mem.writeInt(u32, &number, crc.final(), .big);
        try file.appendSlice(arena, &number);
    }

    /// What `decode` must give, worked out without its code.
    fn expected(image: TestImage, arena: std.mem.Allocator) ![]const u8 {
        const header = image.header;
        const channels = channels_of(header.color);
        const count = header.width * header.height;
        const pixels = try arena.alloc(u8, count * 4);
        const most: u32 = (@as(u32, 1) << @intCast(header.depth)) - 1;
        for (0..count) |at| {
            const values = image.samples[at * channels ..][0..channels];
            var level: [4]u8 = undefined;
            for (values, 0..) |value, index| {
                level[index] = @intCast((@as(u32, value) * 255 + most / 2) / most);
            }
            const keyed = if (image.key) |key|
                std.mem.eql(u16, values, key[0..if (header.color == .gray) 1 else 3])
            else
                false;
            const alpha: u8 = if (keyed) 0 else 255;
            pixels[at * 4 ..][0..4].* = switch (header.color) {
                .palette => image.palette[values[0]],
                .gray => .{ level[0], level[0], level[0], alpha },
                .gray_alpha => .{ level[0], level[0], level[0], level[1] },
                .rgb => .{ level[0], level[1], level[2], alpha },
                .rgba => level,
                _ => unreachable,
            };
        }
        return pixels;
    }
};

fn random_image(arena: std.mem.Allocator, prng: *stdx.Prng, header: png.Header) !TestImage {
    const channels = channels_of(header.color);
    const samples = try arena.alloc(u16, header.width * header.height * channels);
    const most: u32 = (@as(u32, 1) << @intCast(header.depth)) - 1;
    var palette: []const [4]u8 = &.{};
    if (header.color == .palette) {
        const colors = try arena.alloc([4]u8, @min(256, most + 1));
        for (colors) |*color| {
            for (color) |*channel| channel.* = @intCast(prng.below(256));
        }
        palette = colors;
    }
    for (samples) |*value| value.* = @intCast(prng.below(most + 1));
    var image: TestImage = .{ .header = header, .samples = samples, .palette = palette };
    if ((header.color == .gray or header.color == .rgb) and prng.chance(50)) {
        // The first pixel is the transparent color, so that it is used at least once.
        image.key = .{ samples[0], samples[0], samples[0] };
        if (header.color == .rgb) image.key = .{ samples[0], samples[1], samples[2] };
    }
    return image;
}
