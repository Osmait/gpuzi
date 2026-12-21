//! Reads PNG files, of every kind that the format allows, into 8-bit RGBA with straight alpha. It
//! asks for no memory: the caller gives room for the worst case, which `room_size` tells from the
//! header. Images come from other programs, so any byte may be wrong, and a wrong byte is an error,
//! never a crash.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;
const zlib = stdx.zlib;

const signature = "\x89PNG\r\n\x1a\n";

/// As large as the atlas of images.
pub const side_max = 2_048;

pub const Error = error{
    NotPng,
    Damaged,
    TooLarge,
    Unsupported,
    NoRoom,
};

pub const ColorType = enum(u8) {
    gray = 0,
    rgb = 2,
    palette = 3,
    gray_alpha = 4,
    rgba = 6,
    _,

    fn channels(color: ColorType) u8 {
        return switch (color) {
            .gray, .palette => 1,
            .gray_alpha => 2,
            .rgb => 3,
            .rgba => 4,
            _ => unreachable,
        };
    }
};

pub const Header = struct {
    width: u32,
    height: u32,
    depth: u8,
    color: ColorType,
    interlaced: bool,

    /// Bytes of a row of `width` pixels, without the byte that says its filter.
    fn row_size(header: Header, width: u32) u32 {
        const bits = @as(u64, width) * header.depth * header.color.channels();
        return @intCast((bits + 7) / 8);
    }

    /// Bytes between a pixel and the one before it, as filters count them: at least one.
    fn pixel_size(header: Header) u32 {
        return @max(1, @as(u32, header.depth) * header.color.channels() / 8);
    }

    /// What inflating gives: every row of every pass, each with its filter byte.
    fn filtered_size(header: Header) u32 {
        var size: u64 = 0;
        const passes: []const Pass = if (header.interlaced) &adam7 else &.{whole};
        for (passes) |pass| {
            const width = pass.columns(header.width);
            const height = pass.rows(header.height);
            if (width == 0 or height == 0) continue;
            size += @as(u64, height) * (1 + header.row_size(width));
        }
        return @intCast(size);
    }
};

pub const Image = struct {
    width: u32,
    height: u32,
    /// Red, green, blue and alpha, row after row.
    pixels: []u8,
};

/// What `decode` needs besides the place of the pixels: the window of the inflater, the data of
/// every `IDAT` joined, and the rows before their filters are undone.
pub fn room_size(header: Header, file_size: usize) usize {
    return zlib.window_size + file_size + header.filtered_size();
}

pub fn pixels_size(header: Header) usize {
    return @as(usize, header.width) * header.height * 4;
}

pub fn read_header(bytes: []const u8) Error!Header {
    if (bytes.len < signature.len + 8 + 13 + 4) return error.NotPng;
    if (!std.mem.eql(u8, bytes[0..signature.len], signature)) return error.NotPng;
    var chunks: Chunks = .{ .bytes = bytes, .at = signature.len };
    const first = try chunks.next() orelse return error.Damaged;
    if (!std.mem.eql(u8, &first.name, "IHDR")) return error.Damaged;
    if (first.data.len != 13) return error.Damaged;
    const data = first.data;
    const header: Header = .{
        .width = std.mem.readInt(u32, data[0..4], .big),
        .height = std.mem.readInt(u32, data[4..8], .big),
        .depth = data[8],
        .color = @fromBackingInt(@intCast(data[9])),
        .interlaced = data[12] == 1,
    };
    if (header.width == 0 or header.height == 0) return error.Damaged;
    if (header.width > side_max or header.height > side_max) return error.TooLarge;
    if (data[10] != 0 or data[11] != 0 or data[12] > 1) return error.Damaged;
    const depths: []const u8 = switch (header.color) {
        .gray => &.{ 1, 2, 4, 8, 16 },
        .palette => &.{ 1, 2, 4, 8 },
        .rgb, .gray_alpha, .rgba => &.{ 8, 16 },
        _ => return error.Damaged,
    };
    if (std.mem.indexOfScalar(u8, depths, header.depth) == null) return error.Damaged;
    return header;
}

/// `room` holds at least `room_size`, and `pixels` exactly `pixels_size`.
pub fn decode(bytes: []const u8, room: []u8, pixels: []u8) Error!Image {
    const header = try read_header(bytes);
    if (room.len < room_size(header, bytes.len)) return error.NoRoom;
    if (pixels.len != pixels_size(header)) return error.NoRoom;
    const window = room[0..zlib.window_size];
    const joined = room[window.len..][0..bytes.len];
    const filtered = room[window.len + bytes.len ..][0..header.filtered_size()];

    const found = try read_chunks(bytes, header, joined);
    try zlib.inflate(joined[0..found.joined_size], window, filtered);
    try unpack(header, filtered, &found.palette, found.key, pixels);
    return .{ .width = header.width, .height = header.height, .pixels = pixels };
}

const Found = struct { palette: Palette, key: ?[3]u16, joined_size: u32 };

/// Joins the data of every `IDAT`, and keeps the colors that the pixels may need.
fn read_chunks(bytes: []const u8, header: Header, joined: []u8) Error!Found {
    var palette: Palette = .{};
    var key: ?[3]u16 = null;
    var joined_size: u32 = 0;
    var chunks: Chunks = .{ .bytes = bytes, .at = signature.len };
    _ = try chunks.next();
    var stage: enum { before_data, data, after_data } = .before_data;
    while (try chunks.next()) |chunk| {
        const name = chunk.name;
        if (std.mem.eql(u8, &name, "IEND")) {
            if (stage == .before_data) return error.Damaged;
            break;
        }
        if (std.mem.eql(u8, &name, "IDAT")) {
            if (stage == .after_data) return error.Damaged;
            stage = .data;
            @memcpy(joined[joined_size..][0..chunk.data.len], chunk.data);
            joined_size += @intCast(chunk.data.len);
            continue;
        }
        if (stage == .data) stage = .after_data;
        if (std.mem.eql(u8, &name, "PLTE")) {
            if (stage != .before_data or palette.count > 0) return error.Damaged;
            try palette.read_colors(chunk.data);
        } else if (std.mem.eql(u8, &name, "tRNS")) {
            if (stage != .before_data) return error.Damaged;
            switch (header.color) {
                .palette => try palette.read_alphas(chunk.data),
                .gray => {
                    if (chunk.data.len != 2) return error.Damaged;
                    const gray = std.mem.readInt(u16, chunk.data[0..2], .big);
                    key = .{ gray, gray, gray };
                },
                .rgb => {
                    if (chunk.data.len != 6) return error.Damaged;
                    var rgb: [3]u16 = undefined;
                    for (&rgb, 0..) |*value, index| {
                        value.* = std.mem.readInt(u16, chunk.data[index * 2 ..][0..2], .big);
                    }
                    key = rgb;
                },
                else => return error.Damaged,
            }
        } else if (name[0] & 0x20 == 0) {
            // A chunk that a reader must understand to show the image.
            return error.Unsupported;
        }
    } else return error.Damaged;
    if (header.color == .palette and palette.count == 0) return error.Damaged;
    return .{ .palette = palette, .key = key, .joined_size = joined_size };
}

/// Undoes the filters of every pass, and puts each pixel in its place.
fn unpack(
    header: Header,
    filtered: []u8,
    palette: *const Palette,
    key: ?[3]u16,
    pixels: []u8,
) Error!void {
    const passes: []const Pass = if (header.interlaced) &adam7 else &.{whole};
    var offset: u32 = 0;
    for (passes) |pass| {
        const width = pass.columns(header.width);
        const height = pass.rows(header.height);
        if (width == 0 or height == 0) continue;
        const size = height * (1 + header.row_size(width));
        const part = filtered[offset..][0..size];
        offset += size;
        try unfilter(part, header.row_size(width), header.pixel_size());
        const stride = 1 + header.row_size(width);
        for (0..height) |row| {
            const line = part[row * stride + 1 ..][0 .. stride - 1];
            for (0..width) |column| {
                const x = pass.x + @as(u32, @intCast(column)) * pass.dx;
                const y = pass.y + @as(u32, @intCast(row)) * pass.dy;
                const at = (@as(usize, y) * header.width + x) * 4;
                const pixel = try color_of(header, line, @intCast(column), palette, key);
                pixels[at..][0..4].* = pixel;
            }
        }
    }
    assert(offset == filtered.len);
}

/// For the atlas of pictures, whose colors are already multiplied by their alpha.
pub fn premultiply(pixels: []u8) void {
    assert(pixels.len % 4 == 0);
    var at: usize = 0;
    while (at < pixels.len) : (at += 4) {
        const alpha: u32 = pixels[at + 3];
        for (pixels[at..][0..3]) |*channel| {
            channel.* = @intCast((@as(u32, channel.*) * alpha + 127) / 255);
        }
    }
}

const Chunk = struct { name: [4]u8, data: []const u8 };

const Chunks = struct {
    bytes: []const u8,
    at: u64,

    fn next(chunks: *Chunks) Error!?Chunk {
        if (chunks.at == chunks.bytes.len) return null;
        const rest = chunks.bytes[chunks.at..];
        if (rest.len < 12) return error.Damaged;
        const size = std.mem.readInt(u32, rest[0..4], .big);
        if (size > rest.len - 12) return error.Damaged;
        const checked = rest[4..][0 .. 4 + size];
        const sum = std.mem.readInt(u32, rest[8 + size ..][0..4], .big);
        if (std.hash.Crc32.hash(checked) != sum) return error.Damaged;
        chunks.at += 12 + size;
        return .{ .name = checked[0..4].*, .data = checked[4..] };
    }
};

const Palette = struct {
    colors: [256][4]u8 = undefined,
    count: u32 = 0,

    fn read_colors(palette: *Palette, data: []const u8) Error!void {
        if (data.len == 0 or data.len % 3 != 0 or data.len > 256 * 3) return error.Damaged;
        palette.count = @intCast(data.len / 3);
        for (palette.colors[0..palette.count], 0..) |*color, index| {
            color.* = .{ data[index * 3], data[index * 3 + 1], data[index * 3 + 2], 255 };
        }
    }

    fn read_alphas(palette: *Palette, data: []const u8) Error!void {
        if (palette.count == 0 or data.len > palette.count) return error.Damaged;
        for (palette.colors[0..data.len], data) |*color, alpha| color[3] = alpha;
    }
};

/// In place. Each row starts with the byte of its filter.
fn unfilter(rows: []u8, row_size: u32, pixel_size: u32) Error!void {
    const stride = 1 + row_size;
    assert(rows.len % stride == 0);
    var previous: ?[]const u8 = null;
    var at: usize = 0;
    while (at < rows.len) : (at += stride) {
        const filter = rows[at];
        const row = rows[at + 1 ..][0..row_size];
        for (row, 0..) |*byte, index| {
            const left: u8 = if (index >= pixel_size) row[index - pixel_size] else 0;
            const up: u8 = if (previous) |above| above[index] else 0;
            const corner: u8 = if (previous != null and index >= pixel_size)
                previous.?[index - pixel_size]
            else
                0;
            byte.* +%= switch (filter) {
                0 => 0,
                1 => left,
                2 => up,
                3 => @intCast((@as(u16, left) + up) / 2),
                4 => paeth(left, up, corner),
                else => return error.Damaged,
            };
        }
        previous = row;
    }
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

fn sample(header: Header, line: []const u8, index: u32) u16 {
    switch (header.depth) {
        16 => return std.mem.readInt(u16, line[index * 2 ..][0..2], .big),
        8 => return line[index],
        else => {
            const bit = index * header.depth;
            const byte = line[bit / 8];
            const shift: u3 = @intCast(8 - header.depth - bit % 8);
            const mask: u8 = @intCast((@as(u16, 1) << @intCast(header.depth)) - 1);
            return (byte >> shift) & mask;
        },
    }
}

/// A sample of any depth as 8 bits.
fn scaled(header: Header, value: u16) u8 {
    return switch (header.depth) {
        16 => @intCast((@as(u32, value) * 255 + 32_767) / 65_535),
        8 => @intCast(value),
        else => @intCast(@as(u32, value) * 255 / ((@as(u32, 1) << @intCast(header.depth)) - 1)),
    };
}

fn color_of(
    header: Header,
    line: []const u8,
    column: u32,
    palette: *const Palette,
    key: ?[3]u16,
) Error![4]u8 {
    const channels = header.color.channels();
    const first = column * channels;
    switch (header.color) {
        .palette => {
            const index = sample(header, line, first);
            if (index >= palette.count) return error.Damaged;
            return palette.colors[index];
        },
        .gray => {
            const gray = sample(header, line, first);
            const level = scaled(header, gray);
            const alpha: u8 = if (key != null and key.?[0] == gray) 0 else 255;
            return .{ level, level, level, alpha };
        },
        .gray_alpha => {
            const level = scaled(header, sample(header, line, first));
            return .{ level, level, level, scaled(header, sample(header, line, first + 1)) };
        },
        .rgb => {
            var raw: [3]u16 = undefined;
            for (&raw, 0..) |*value, index| {
                value.* = sample(header, line, first + @as(u32, @intCast(index)));
            }
            const alpha: u8 = if (key != null and std.mem.eql(u16, &key.?, &raw)) 0 else 255;
            const red = scaled(header, raw[0]);
            return .{ red, scaled(header, raw[1]), scaled(header, raw[2]), alpha };
        },
        .rgba => {
            var pixel: [4]u8 = undefined;
            for (&pixel, 0..) |*value, index| {
                value.* = scaled(header, sample(header, line, first + @as(u32, @intCast(index))));
            }
            return pixel;
        },
        _ => unreachable,
    }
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

const adam7 = [_]Pass{
    .{ .x = 0, .y = 0, .dx = 8, .dy = 8 },
    .{ .x = 4, .y = 0, .dx = 8, .dy = 8 },
    .{ .x = 0, .y = 4, .dx = 4, .dy = 8 },
    .{ .x = 2, .y = 0, .dx = 4, .dy = 4 },
    .{ .x = 0, .y = 2, .dx = 2, .dy = 4 },
    .{ .x = 1, .y = 0, .dx = 2, .dy = 2 },
    .{ .x = 0, .y = 1, .dx = 1, .dy = 2 },
};

test "png: what is not a png, or is too large, says so" {
    const other = "GIF89a, and more bytes than a header has";
    try std.testing.expectError(error.NotPng, read_header(other));
    var bytes: [signature.len + 25]u8 = undefined;
    @memcpy(bytes[0..signature.len], signature);
    std.mem.writeInt(u32, bytes[8..12], 13, .big);
    bytes[12..16].* = "IHDR".*;
    std.mem.writeInt(u32, bytes[16..20], side_max + 1, .big);
    std.mem.writeInt(u32, bytes[20..24], 1, .big);
    bytes[24..29].* = .{ 8, 6, 0, 0, 0 };
    std.mem.writeInt(u32, bytes[29..33], std.hash.Crc32.hash(bytes[12..29]), .big);
    try std.testing.expectError(error.TooLarge, read_header(&bytes));
}

test "png: colors are multiplied by their alpha, rounded" {
    var pixels = [_]u8{ 255, 128, 0, 128, 10, 20, 30, 0, 9, 8, 7, 255 };
    premultiply(&pixels);
    try std.testing.expectEqualSlices(u8, &.{ 128, 64, 0, 128, 0, 0, 0, 0, 9, 8, 7, 255 }, &pixels);
}
