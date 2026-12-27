//! Reads PNG files, of every kind that the format allows, into 8-bit RGBA with straight alpha. It
//! asks for no memory: the caller gives room for the worst case, which `room_size` tells from the
//! header. Images come from other programs, so any byte may be wrong, and a wrong byte is an error,
//! never a crash.

const std = @import("std");
const stdx = @import("stdx");
const color_profile = @import("color_profile.zig");
const assert = stdx.assert;
const zlib = stdx.zlib;

const signature = "\x89PNG\r\n\x1a\n";
/// Of the data of the first chunk.
const header_size = 13;

/// Of every kind of picture that is read or written. The other files take it from here, so that
/// what was read from any of them can be copied as a PNG.
pub const side_max = 16_384;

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

/// What `decode` needs besides the place of the pixels: the window of the inflater, and after it
/// the data of every `IDAT` joined and the rows before their filters are undone, or later the
/// profile of its colors.
pub fn room_size(header: Header, file_size: usize) usize {
    return zlib.window_size + @max(file_size + header.filtered_size(), profile_size_max);
}

/// One with a curve for each channel is much smaller. Those with large tables are not read.
const profile_size_max = 64 << 10;

pub fn pixels_size(header: Header) usize {
    return @as(usize, header.width) * header.height * 4;
}

pub fn is_likely(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, signature);
}

pub fn read_header(bytes: []const u8) Error!Header {
    if (!is_likely(bytes)) return error.NotPng;
    var chunks: Chunks = .{ .bytes = bytes, .at = signature.len };
    return read_first(&chunks);
}

fn read_first(chunks: *Chunks) Error!Header {
    // Before it is added up: an icon may name thousands of pictures, and all of them may be the
    // same place of the file, with a first chunk that is as long as the rest.
    const rest = chunks.bytes[chunks.at..];
    if (rest.len < 4) return error.Damaged;
    if (std.mem.readInt(u32, rest[0..4], .big) != header_size) return error.Damaged;
    const first = try chunks.next() orelse return error.Damaged;
    if (!std.mem.eql(u8, &first.name, "IHDR")) return error.Damaged;
    const data = first.data[0..header_size];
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
    return decode_for(bytes, room, pixels, .srgb);
}

/// The same with the numbers of another kind of screen.
pub fn decode_for(
    bytes: []const u8,
    room: []u8,
    pixels: []u8,
    colors: stdx.Colors,
) Error!Image {
    const header = try read_header(bytes);
    if (room.len < room_size(header, bytes.len)) return error.NoRoom;
    if (pixels.len != pixels_size(header)) return error.NoRoom;
    const window = room[0..zlib.window_size];
    const joined = room[window.len..][0..bytes.len];
    const filtered = room[window.len + bytes.len ..][0..header.filtered_size()];

    const found = try read_chunks(bytes, header, joined);
    try zlib.inflate(joined[0..found.joined_size], window, filtered);
    try unpack(header, filtered, &found.palette, found.key, pixels);
    // The rows are not needed any more.
    if (found.colors) |named| {
        color_profile.Profile.show_from(named, colors, pixels);
    } else {
        const profile = if (found.profile) |data|
            unpack_profile(data, window, room[window.len..])
        else
            null;
        const space: color_profile.Space = switch (header.color) {
            .gray, .gray_alpha => .gray,
            else => .rgb,
        };
        color_profile.Profile.show(profile, space, colors, pixels);
    }
    return .{ .width = header.width, .height = header.height, .pixels = pixels };
}

/// A profile that is damaged is as none: the picture is still right.
fn unpack_profile(data: []const u8, window: []u8, room: []u8) ?[]const u8 {
    // Its name, which ends in a zero, and the only way of packing that there is.
    const name_size = std.mem.indexOfScalar(u8, data, 0) orelse return null;
    if (data.len < name_size + 2 or data[name_size + 1] != 0) return null;
    const packed_bytes = data[name_size + 2 ..];
    return zlib.inflate_into(packed_bytes, window, room[0..profile_size_max]) catch null;
}

/// The four numbers of a `cICP` chunk: which colors, which curve, that they are not light and
/// color apart, and that they use all of the range (ITU-T H.273).
fn code_of(colors: stdx.Colors) [4]u8 {
    return .{ if (colors == .srgb) 1 else 12, 13, 0, 1 };
}

/// Null for the other kinds, which are read as if nothing was said.
fn colors_of(code: []const u8) ?stdx.Colors {
    for ([_]stdx.Colors{ .srgb, .display_p3 }) |colors| {
        if (std.mem.eql(u8, code, &code_of(colors))) return colors;
    }
    return null;
}

const Found = struct {
    palette: Palette,
    key: ?[3]u16,
    joined_size: u32,
    profile: ?[]const u8,
    /// Counts more than the profile.
    colors: ?stdx.Colors,
};

/// Joins the data of every `IDAT`, and keeps the colors that the pixels may need.
fn read_chunks(bytes: []const u8, header: Header, joined: []u8) Error!Found {
    var palette: Palette = .{};
    var key: ?[3]u16 = null;
    var joined_size: u32 = 0;
    var profile: ?[]const u8 = null;
    var colors: ?stdx.Colors = null;
    var chunks: Chunks = .{ .bytes = bytes, .at = signature.len };
    _ = try chunks.next();
    var stage: enum { before_data, data, after_data } = .before_data;
    while (try chunks.next()) |chunk| {
        const name = chunk.name;
        if (std.mem.eql(u8, &name, "IEND")) break;
        if (std.mem.eql(u8, &name, "IDAT")) {
            if (stage == .after_data) return error.Damaged;
            stage = .data;
            @memcpy(joined[joined_size..][0..chunk.data.len], chunk.data);
            joined_size += @intCast(chunk.data.len);
            continue;
        }
        if (stage == .data) stage = .after_data;
        if (std.mem.eql(u8, &name, "iCCP")) {
            profile = chunk.data;
        } else if (std.mem.eql(u8, &name, "cICP")) {
            colors = colors_of(chunk.data);
        } else if (std.mem.eql(u8, &name, "PLTE")) {
            if (stage != .before_data or palette.count > 0) return error.Damaged;
            try palette.read_colors(chunk.data);
        } else if (std.mem.eql(u8, &name, "tRNS")) {
            // Its place is before the data, and some programs write it after.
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
    }
    // Some files end without saying so, and nothing is missing in them if the data came.
    if (stage == .before_data) return error.Damaged;
    if (header.color == .palette and palette.count == 0) return error.Damaged;
    return .{
        .palette = palette,
        .key = key,
        .joined_size = joined_size,
        .profile = profile,
        .colors = colors,
    };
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
            if (header.depth == 8 and key == null and !header.interlaced) {
                const all = @as(usize, width) * 4;
                put_row(header.color, line, palette, pixels[row * all ..][0..all]);
                continue;
            }
            for (0..width) |column| {
                const x = pass.x + @as(u32, @intCast(column)) * pass.dx;
                const y = pass.y + @as(u32, @intCast(row)) * pass.dy;
                const at = (@as(usize, y) * header.width + x) * 4;
                const pixel = color_of(header, line, @intCast(column), palette, key);
                pixels[at..][0..4].* = pixel;
            }
        }
    }
    assert(offset == filtered.len);
}

/// A whole row of 8 bits where no color is clear, as nearly every file has them.
fn put_row(color: ColorType, line: []const u8, palette: *const Palette, out: []u8) void {
    const pixels = std.mem.bytesAsSlice([4]u8, out);
    assert(line.len == pixels.len * color.channels());
    switch (color) {
        .gray => for (pixels, line) |*pixel, level| {
            pixel.* = .{ level, level, level, 255 };
        },
        .palette => for (pixels, line) |*pixel, index| {
            pixel.* = palette.colors[index];
        },
        .gray_alpha => for (pixels, 0..) |*pixel, index| {
            const level = line[index * 2];
            pixel.* = .{ level, level, level, line[index * 2 + 1] };
        },
        .rgb => for (pixels, 0..) |*pixel, index| {
            pixel.* = line[index * 3 ..][0..3].* ++ [1]u8{255};
        },
        .rgba => @memcpy(out, line),
        _ => unreachable,
    }
}

/// What `encode` needs besides the file that it writes: where to look back, and the rows.
pub fn encode_room_size(width: u32, height: u32) usize {
    return zlib.window_size + (@as(usize, width) * 4 + 1) * height;
}

/// The file of an image whose colors are multiplied by their alpha, as `premultiply` leaves them.
/// The file is what is left of `room`. Where it is clear, some of the color was lost before.
pub fn encode(
    pixels: []const u8,
    width: u32,
    height: u32,
    room: []u8,
) error{NoRoom}![]const u8 {
    return encode_for(pixels, width, height, room, .srgb);
}

/// The same of pixels with the numbers of another kind of screen, which the file says.
pub fn encode_for(
    pixels: []const u8,
    width: u32,
    height: u32,
    room: []u8,
    colors: stdx.Colors,
) error{NoRoom}![]const u8 {
    assert(width > 0 and height > 0);
    assert(width <= side_max and height <= side_max);
    const stride = @as(usize, width) * 4;
    assert(pixels.len == stride * height);
    const used = encode_room_size(width, height);
    if (room.len < used + file_size_min) return error.NoRoom;
    const rows = room[zlib.window_size..used];
    for (0..height) |row| {
        const line = rows[row * (stride + 1) ..][0 .. stride + 1];
        // Each byte less the one of the pixel before, which is what most drawings repeat.
        line[0] = 1;
        divide(pixels[row * stride ..][0..stride], line[1..]);
        var at = stride;
        while (at > 4) : (at -= 1) line[at] -%= line[at - 4];
    }
    const file = room[used..];
    file[0..signature.len].* = signature.*;
    var header: [header_size]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], width, .big);
    std.mem.writeInt(u32, header[4..8], height, .big);
    // Of 8 bits, with alpha, and the only way of the rest.
    header[8..13].* = .{ 8, @backingInt(ColorType.rgba), 0, 0, 0 };
    var size: usize = signature.len;
    size += put_chunk(file[size..], "IHDR", &header);
    // Without it they are taken for those of sRGB.
    if (colors != .srgb) size += put_chunk(file[size..], "cICP", &code_of(colors));
    // Room for its name, its size and its sum, and for the last chunk.
    const data_room = file[size + 8 .. file.len - 16];
    const data = try zlib.deflate_into(rows, room[0..zlib.window_size], data_room);
    size += end_chunk(file[size..], "IDAT", data.len);
    size += put_chunk(file[size..], "IEND", "");
    return file[0..size];
}

/// The signature, the header, a little data and the end.
const file_size_min = 8 + 25 + 16 + 12 + 9 + 12 + 4;

fn put_chunk(room: []u8, name: *const [4]u8, data: []const u8) usize {
    @memcpy(room[8..][0..data.len], data);
    return end_chunk(room, name, data.len);
}

/// Its data is already in its place.
fn end_chunk(room: []u8, name: *const [4]u8, size: usize) usize {
    std.mem.writeInt(u32, room[0..4], @intCast(size), .big);
    room[4..8].* = name.*;
    const sum = sum_of(room[4..][0 .. size + 4]);
    std.mem.writeInt(u32, room[size + 8 ..][0..4], sum, .big);
    return size + 12;
}

/// What `premultiply` did, undone as well as it can be.
fn divide(pixels: []const u8, out: []u8) void {
    var at: usize = 0;
    while (at < pixels.len) {
        const run = pixels[at..@min(at + opaque_run.len, pixels.len)];
        const target = out[at..][0..run.len];
        at += run.len;
        // What is opaque was not changed.
        if (is_opaque(run)) @memcpy(target, run) else divide_run(run, target);
    }
}

fn divide_run(pixels: []const u8, out: []u8) void {
    var at: usize = 0;
    while (at < pixels.len) : (at += 4) {
        const alpha: u32 = pixels[at + 3];
        for (pixels[at..][0..3], out[at..][0..3]) |channel, *result| {
            const full = if (alpha == 0) 0 else (@as(u32, channel) * 255 + alpha / 2) / alpha;
            result.* = @intCast(@min(full, 255));
        }
        out[at + 3] = pixels[at + 3];
    }
}

/// For the atlas of pictures, whose colors are already multiplied by their alpha.
pub fn premultiply(pixels: []u8) void {
    assert(pixels.len % 4 == 0);
    var at: usize = 0;
    while (at < pixels.len) {
        const run = pixels[at..@min(at + opaque_run.len, pixels.len)];
        at += run.len;
        // Most pictures are opaque nearly everywhere, and what is opaque stays as it is.
        if (!is_opaque(run)) premultiply_run(run);
    }
}

/// The alphas of sixteen opaque pixels.
const opaque_run: [64]u8 = @bitCast(@as([16][4]u8, @splat(.{ 0, 0, 0, 255 })));

/// False for the last ones of a picture when they are fewer than a run.
fn is_opaque(run: []const u8) bool {
    if (run.len < opaque_run.len) return false;
    const Run = @Vector(opaque_run.len, u8);
    const alphas: Run = opaque_run;
    const bytes: Run = run[0..opaque_run.len].*;
    return @reduce(.And, bytes & alphas == alphas);
}

fn premultiply_run(pixels: []u8) void {
    var at: usize = 0;
    while (at < pixels.len) : (at += 4) {
        const alpha: u32 = pixels[at + 3];
        for (pixels[at..][0..3]) |*channel| {
            channel.* = @intCast((@as(u32, channel.*) * alpha + 127) / 255);
        }
    }
}

/// How many bytes are added up at once.
const sum_step = 8;

/// `sum_tables[n]` is what each byte does to the sum when `n` more of them come after it.
const sum_tables: [sum_step][256]u32 = tables: {
    @setEvalBranchQuota(20_000);
    var tables: [sum_step][256]u32 = undefined;
    for (&tables[0], 0..) |*result, byte| {
        var sum: u32 = byte;
        for (0..8) |_| sum = sum >> 1 ^ (if (sum & 1 == 1) 0xedb8_8320 else 0);
        result.* = sum;
    }
    for (1..sum_step) |more| for (&tables[more], tables[more - 1]) |*result, sum| {
        result.* = sum >> 8 ^ tables[0][sum & 255];
    };
    break :tables tables;
};

/// Of a chunk. It is `std.hash.Crc32`, which takes one byte at a time, and all of the file goes
/// through it.
fn sum_of(bytes: []const u8) u32 {
    var sum: u32 = 0xffff_ffff;
    var rest = bytes;
    while (rest.len >= sum_step) : (rest = rest[sum_step..]) {
        // Only the first four bytes meet what there was.
        var step = rest[0..sum_step].*;
        for (step[0..4], std.mem.toBytes(std.mem.nativeToLittle(u32, sum))) |*byte, was| {
            byte.* ^= was;
        }
        sum = 0;
        inline for (step, 0..) |byte, index| sum ^= sum_tables[sum_step - 1 - index][byte];
    }
    for (rest) |byte| sum = sum >> 8 ^ sum_tables[0][(sum ^ byte) & 255];
    return ~sum;
}

const Chunk = struct { name: [4]u8, data: []const u8 };

const Chunks = struct {
    bytes: []const u8,
    at: u64,
    /// How many bytes were added up. Only the tests look at it.
    summed: u64 = 0,

    fn next(chunks: *Chunks) Error!?Chunk {
        if (chunks.at == chunks.bytes.len) return null;
        const rest = chunks.bytes[chunks.at..];
        if (rest.len < 12) return error.Damaged;
        const size = std.mem.readInt(u32, rest[0..4], .big);
        if (size > rest.len - 12) return error.Damaged;
        const checked = rest[4..][0 .. 4 + size];
        const sum = std.mem.readInt(u32, rest[8 + size ..][0..4], .big);
        chunks.summed += checked.len;
        if (sum_of(checked) != sum) return error.Damaged;
        chunks.at += 12 + size;
        return .{ .name = checked[0..4].*, .data = checked[4..] };
    }
};

const Palette = struct {
    /// One that the file does not say is black, as in a GIF.
    colors: [256][4]u8 = @splat(.{ 0, 0, 0, 255 }),
    count: u32 = 0,

    fn read_colors(palette: *Palette, data: []const u8) Error!void {
        if (data.len == 0 or data.len % 3 != 0 or data.len > 256 * 3) return error.Damaged;
        palette.count = @intCast(data.len / 3);
        for (palette.colors[0..palette.count], 0..) |*color, index| {
            color.* = .{ data[index * 3], data[index * 3 + 1], data[index * 3 + 2], 255 };
        }
    }

    fn read_alphas(palette: *Palette, data: []const u8) Error!void {
        if (palette.count == 0) return error.Damaged;
        // Some programs write one for each color that there could be.
        const count = @min(data.len, palette.count);
        for (palette.colors[0..count], data[0..count]) |*color, alpha| color[3] = alpha;
    }
};

/// In place. Each row starts with the byte of its filter.
fn unfilter(rows: []u8, row_size: u32, pixel_size: u32) Error!void {
    switch (pixel_size) {
        inline 1, 2, 3, 4, 6, 8 => |size| return Filters(size).undo(rows, row_size),
        else => unreachable,
    }
}

/// For pixels of `size` bytes. The filter is chosen once for each row, and not for each byte.
fn Filters(comptime size: u32) type {
    return struct {
        fn undo(rows: []u8, row_size: u32) Error!void {
            const stride = 1 + row_size;
            assert(rows.len % stride == 0 and row_size % size == 0);
            // Above the first row everything is zero.
            const first = rows[1..stride];
            switch (rows[0]) {
                0, 2 => {},
                1, 4 => add_left(first),
                3 => add_half(first),
                else => return error.Damaged,
            }
            var at: usize = stride;
            while (at < rows.len) : (at += stride) {
                const above = rows[at - row_size ..][0..row_size];
                const row = rows[at + 1 ..][0..row_size];
                switch (rows[at]) {
                    0 => {},
                    1 => add_left(row),
                    2 => for (row, above) |*byte, up| {
                        byte.* +%= up;
                    },
                    3 => add_mean(row, above),
                    4 => add_nearest(row, above),
                    else => return error.Damaged,
                }
            }
        }

        fn add_left(row: []u8) void {
            var left: [size]u8 = @splat(0);
            var at: usize = 0;
            while (at < row.len) : (at += size) {
                inline for (&left, 0..) |*byte, channel| {
                    byte.* +%= row[at + channel];
                    row[at + channel] = byte.*;
                }
            }
        }

        /// The mean of the left and of nothing.
        fn add_half(row: []u8) void {
            for (size..row.len) |at| row[at] +%= row[at - size] / 2;
        }

        fn add_mean(row: []u8, above: []const u8) void {
            var left: [size]u8 = @splat(0);
            var at: usize = 0;
            while (at < row.len) : (at += size) {
                inline for (&left, 0..) |*byte, channel| {
                    const mean: u8 = @intCast((@as(u16, byte.*) + above[at + channel]) / 2);
                    byte.* = row[at + channel] +% mean;
                    row[at + channel] = byte.*;
                }
            }
        }

        fn add_nearest(row: []u8, above: []const u8) void {
            var left: [size]u8 = @splat(0);
            var corner: [size]u8 = @splat(0);
            var at: usize = 0;
            while (at < row.len) : (at += size) {
                inline for (&left, &corner, 0..) |*byte, *before, channel| {
                    const up = above[at + channel];
                    byte.* = row[at + channel] +% paeth(byte.*, up, before.*);
                    row[at + channel] = byte.*;
                    before.* = up;
                }
            }
        }
    };
}

/// Whichever is nearer to where the three of them point. It never leaves early, because nobody can
/// foresee which one it is.
fn paeth(left: u8, up: u8, corner: u8) u8 {
    const down = @as(i16, up) - corner;
    const across = @as(i16, left) - corner;
    const to_left = @abs(down);
    const to_up = @abs(across);
    const to_corner = @abs(down + across);
    const other = if (to_up <= to_corner) up else corner;
    return if (to_left <= @min(to_up, to_corner)) left else other;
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
) [4]u8 {
    const channels = header.color.channels();
    const first = column * channels;
    switch (header.color) {
        .palette => {
            return palette.colors[sample(header, line, first)];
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

test "png: the sum of a chunk is the one of the library, for every length and start" {
    var prng: stdx.Prng = .init(277);
    var bytes: [600]u8 = undefined;
    for (&bytes) |*byte| byte.* = @truncate(prng.next());
    for (0..100) |length| for (0..9) |start| {
        const some = bytes[start..][0..length];
        try std.testing.expectEqual(std.hash.Crc32.hash(some), sum_of(some));
    };
    try std.testing.expectEqual(std.hash.Crc32.hash(&bytes), sum_of(&bytes));
    try std.testing.expectEqual(0xcbf4_3926, sum_of("123456789"));
}

test "png: a first chunk that is longer than a header is refused without adding it up" {
    var room: [signature.len + 12 + 4_000]u8 = @splat(0);
    room[0..signature.len].* = signature.*;
    // One pixel of a gray of 8 bits, and whatever comes after it.
    room[signature.len + 8 ..][0..9].* = .{ 0, 0, 0, 1, 0, 0, 0, 1, 8 };
    for ([_]u32{ 13, 14, 4_000, 12 }) |size| {
        // Its sum is right.
        const used = signature.len + end_chunk(room[signature.len..], "IHDR", size);
        var chunks: Chunks = .{ .bytes = room[0..used], .at = signature.len };
        const result = read_first(&chunks);
        if (size == 13) {
            try std.testing.expectEqual(1, (try result).width);
            try std.testing.expectEqual(4 + 13, chunks.summed);
        } else {
            try std.testing.expect(result == error.Damaged);
            try std.testing.expectEqual(0, chunks.summed);
        }
    }
    try std.testing.expectError(error.Damaged, read_header(room[0 .. signature.len + 3]));
}

/// As the format says it: byte by byte.
fn unfilter_slowly(rows: []u8, row_size: u32, pixel_size: u32) Error!void {
    const stride = 1 + row_size;
    for (0..rows.len / stride) |y| for (0..row_size) |x| {
        const at = y * stride + 1 + x;
        const left: i16 = if (x >= pixel_size) rows[at - pixel_size] else 0;
        const up: i16 = if (y > 0) rows[at - stride] else 0;
        const corner: i16 = if (y > 0 and x >= pixel_size) rows[at - stride - pixel_size] else 0;
        const target = left + up - corner;
        const nearest = @min(@abs(target - left), @abs(target - up), @abs(target - corner));
        rows[at] +%= @intCast(switch (rows[y * stride]) {
            0 => 0,
            1 => left,
            2 => up,
            3 => @divFloor(left + up, 2),
            4 => if (@abs(target - left) == nearest)
                left
            else if (@abs(target - up) == nearest) up else corner,
            else => return error.Damaged,
        });
    };
}

test "png: each filter gives what the format says, for pixels of every size" {
    var prng: stdx.Prng = .init(162);
    for ([_]u32{ 1, 2, 3, 4, 6, 8 }) |pixel_size| for (0..400) |round| {
        const row_size = pixel_size * prng.between(1, 20);
        const stride = 1 + row_size;
        const height = prng.between(1, 6);
        var room: [6 * 161]u8 = undefined;
        const rows = room[0 .. height * stride];
        // Near to each other, so that some are as near as others, or anything.
        const limit: u32 = if (round % 2 == 0) 4 else 256;
        for (rows) |*byte| byte.* = @intCast(prng.below(limit));
        for (0..height) |y| rows[y * stride] = @intCast(prng.below(5));
        // One that does not exist, in any row.
        if (round % 10 == 0) rows[prng.below(height) * stride] = @intCast(prng.between(5, 255));
        var expected = room;
        const result = unfilter_slowly(expected[0..rows.len], row_size, pixel_size);
        try std.testing.expectEqual(result, unfilter(rows, row_size, pixel_size));
        if (std.meta.isError(result)) continue;
        try std.testing.expectEqualSlices(u8, expected[0..rows.len], rows);
    };
}

test "png: a whole row gives what each of its pixels does" {
    var prng: stdx.Prng = .init(163);
    var palette: Palette = .{};
    for (palette.colors[0..200]) |*color| color.* = @bitCast(@as(u32, @truncate(prng.next())));
    var line: [4 * 33]u8 = undefined;
    for (&line) |*byte| byte.* = @truncate(prng.next());
    for ([_]ColorType{ .gray, .rgb, .palette, .gray_alpha, .rgba }) |color| {
        for ([_]u32{ 1, 2, 33 }) |width| {
            const header: Header = .{
                .width = width,
                .height = 1,
                .depth = 8,
                .color = color,
                .interlaced = false,
            };
            var out: [4 * 33]u8 = undefined;
            put_row(color, line[0..header.row_size(width)], &palette, out[0 .. 4 * width]);
            for (0..width) |x| {
                const pixel = color_of(header, &line, @intCast(x), &palette, null);
                try std.testing.expectEqual(pixel, out[4 * x ..][0..4].*);
            }
        }
    }
}

test "png: colors are multiplied by their alpha, rounded" {
    var pixels = [_]u8{ 255, 128, 0, 128, 10, 20, 30, 0, 9, 8, 7, 255 };
    premultiply(&pixels);
    try std.testing.expectEqualSlices(u8, &.{ 128, 64, 0, 128, 0, 0, 0, 0, 9, 8, 7, 255 }, &pixels);
}

test "png: runs of opaque pixels are passed over, and no other pixel is" {
    var prng: std.Random.DefaultPrng = .init(3);
    const random = prng.random();
    var pixels: [4 * 50]u8 = undefined;
    // Every size, with one pixel that is not opaque in each place, or none.
    for (0..pixels.len / 4 + 1) |count| for (0..count + 1) |clear| {
        const some = pixels[0 .. count * 4];
        random.bytes(some);
        for (0..count) |index| {
            some[index * 4 + 3] = if (index == clear) random.int(u7) else 255;
        }
        var expected = pixels;
        premultiply_run(expected[0..some.len]);
        premultiply(some);
        try std.testing.expectEqualSlices(u8, expected[0..some.len], some);
    };
}

test "png: what is encoded is read again, and is the same where it is not clear" {
    const allocator = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    for ([_][2]u32{ .{ 1, 1 }, .{ 3, 2 }, .{ 64, 5 }, .{ 1, 300 }, .{ 200, 1 } }) |size| {
        const pixels = try allocator.alloc(u8, size[0] * size[1] * 4);
        defer allocator.free(pixels);
        random.bytes(pixels);
        for (pixels, 0..) |*byte, index| if (index % 4 == 3) {
            byte.* = switch (random.int(u2)) {
                0 => 0,
                1, 2 => 255,
                3 => byte.*,
            };
        };
        premultiply(pixels);
        // Nothing here can be made smaller, so the file is a little larger than its rows.
        const used = encode_room_size(size[0], size[1]);
        const room = try allocator.alloc(u8, 2 * used + 1_000);
        defer allocator.free(room);
        const file = try encode(pixels, size[0], size[1], room);
        const header = try read_header(file);
        try std.testing.expectEqual(size, .{ header.width, header.height });
        const decoding = try allocator.alloc(u8, room_size(header, file.len));
        defer allocator.free(decoding);
        const back = try allocator.alloc(u8, pixels.len);
        defer allocator.free(back);
        _ = try decode(file, decoding, back);
        premultiply(back);
        try std.testing.expectEqualSlices(u8, pixels, back);
        // One byte less than it needs, and as little as it takes to start.
        const needed = used + file.len;
        for ([_]usize{ needed - 1, used + 1, used }) |short| {
            const result = encode(pixels, size[0], size[1], room[0..short]);
            try std.testing.expectError(error.NoRoom, result);
        }
    }
}

test "png: a file says which numbers it has, and each kind of screen gets its own" {
    const expect_equal = std.testing.expectEqual;
    const red = [4]u8{ 255, 0, 0, 255 };
    const red_in_p3 = [4]u8{ 234, 51, 35, 255 };
    var room: [zlib.window_size + profile_size_max + 1_024]u8 = undefined;
    var decoding: [zlib.window_size + profile_size_max + 1_024]u8 = undefined;
    var pixel: [4]u8 = undefined;
    const narrow = try encode(&red, 1, 1, &room);
    _ = try decode(narrow, &decoding, &pixel);
    try expect_equal(red, pixel);
    _ = try decode_for(narrow, &decoding, &pixel, .display_p3);
    try expect_equal(red_in_p3, pixel);
    const wide = try encode_for(&red_in_p3, 1, 1, &room, .display_p3);
    _ = try decode_for(wide, &decoding, &pixel, .display_p3);
    try expect_equal(red_in_p3, pixel);
    _ = try decode(wide, &decoding, &pixel);
    for (red, pixel) |expected, shown| try std.testing.expect(@max(expected, shown) -
        @min(expected, shown) <= 2);
}

/// A picture of two pixels by one with a palette of two colors, or with the chunks that are said.
const TestFile = struct {
    bytes: [512]u8 = undefined,
    size: u32 = 0,

    fn init(chunks: []const struct { *const [4]u8, []const u8 }) TestFile {
        var file: TestFile = .{ .size = signature.len };
        file.bytes[0..signature.len].* = signature.*;
        const header = [13]u8{ 0, 0, 0, 2, 0, 0, 0, 1, 8, 3, 0, 0, 0 };
        file.size += @intCast(put_chunk(file.bytes[file.size..], "IHDR", &header));
        for (chunks) |chunk| {
            file.size += @intCast(put_chunk(file.bytes[file.size..], chunk[0], chunk[1]));
        }
        return file;
    }

    fn read(file: *const TestFile) ![2][4]u8 {
        const allocator = std.testing.allocator;
        const bytes = file.bytes[0..file.size];
        const room = try stdx.reserve(allocator, u8, room_size(try read_header(bytes), bytes.len));
        defer stdx.release(allocator, room);
        var pixels: [8]u8 = undefined;
        _ = try decode(bytes, room, &pixels);
        return @bitCast(pixels);
    }
};

test "png: what is wrong and harms nothing is read as other programs read it" {
    const allocator = std.testing.allocator;
    const colors = "\x0a\x14\x1e\x28\x32\x3c";
    const right = try zlib.deflate(allocator, "\x00\x00\x01");
    defer allocator.free(right);
    const longer = try zlib.deflate(allocator, "\x00\x00\x01 and a row that nobody asked for");
    defer allocator.free(longer);
    const outside = try zlib.deflate(allocator, "\x00\x01\x02");
    defer allocator.free(outside);
    const first = [4]u8{ 10, 20, 30, 255 };
    const second = [4]u8{ 40, 50, 60, 255 };
    const faint = [4]u8{ 10, 20, 30, 7 };
    const fainter = [4]u8{ 40, 50, 60, 9 };
    const expect_equal = std.testing.expectEqual;

    var file: TestFile = .init(&.{ .{ "PLTE", colors }, .{ "IDAT", longer }, .{ "IEND", "" } });
    try expect_equal([2][4]u8{ first, second }, try file.read());
    // Without its end.
    file = .init(&.{ .{ "PLTE", colors }, .{ "IDAT", right } });
    try expect_equal([2][4]u8{ first, second }, try file.read());
    // What is clear, after the data.
    file = .init(&.{
        .{ "PLTE", colors }, .{ "IDAT", right }, .{ "tRNS", "\x07" }, .{ "IEND", "" },
    });
    try expect_equal([2][4]u8{ faint, second }, try file.read());
    // More of it than colors.
    file = .init(&.{
        .{ "PLTE", colors }, .{ "tRNS", "\x07\x09\x0b" }, .{ "IDAT", right }, .{ "IEND", "" },
    });
    try expect_equal([2][4]u8{ faint, fainter }, try file.read());
    // A color that nobody said is black.
    file = .init(&.{ .{ "PLTE", colors }, .{ "IDAT", outside }, .{ "IEND", "" } });
    try expect_equal([2][4]u8{ second, .{ 0, 0, 0, 255 } }, try file.read());
}

test "png: what takes something from the picture is still refused" {
    const allocator = std.testing.allocator;
    const colors = "\x0a\x14\x1e\x28\x32\x3c";
    const right = try zlib.deflate(allocator, "\x00\x00\x01");
    defer allocator.free(right);
    const shorter = try zlib.deflate(allocator, "\x00\x00");
    defer allocator.free(shorter);
    for ([_]TestFile{
        // A row that is not whole, data that is cut, no data and no colors.
        .init(&.{ .{ "PLTE", colors }, .{ "IDAT", shorter }, .{ "IEND", "" } }),
        .init(&.{ .{ "PLTE", colors }, .{ "IDAT", right[0 .. right.len - 5] } }),
        .init(&.{.{ "PLTE", colors }}),
        .init(&.{ .{ "IDAT", right }, .{ "IEND", "" } }),
        // Colors after the data, and what is clear of them before they are said.
        .init(&.{ .{ "IDAT", right }, .{ "PLTE", colors }, .{ "IEND", "" } }),
        .init(&.{ .{ "tRNS", "\x07" }, .{ "PLTE", colors }, .{ "IDAT", right } }),
    }) |file| try std.testing.expectError(error.Damaged, file.read());
    // The end is there, and not all of it.
    var file: TestFile = .init(&.{ .{ "PLTE", colors }, .{ "IDAT", right }, .{ "IEND", "" } });
    file.size -= 1;
    try std.testing.expectError(error.Damaged, file.read());
}

test "png: what is opaque is copied, and the rest divided, in rows of any length" {
    var prng: stdx.Prng = .init(3);
    var pixels: [4 * 70]u8 = undefined;
    for (0..400) |round| {
        const is_opaque_part = round % 4;
        for (&pixels, 0..) |*byte, index| {
            const is_clear = index / 4 % 23 < is_opaque_part;
            byte.* = if (index % 4 == 3 and !is_clear) 255 else @intCast(prng.below(256));
        }
        premultiply(&pixels);
        const used = pixels[0 .. 4 * (1 + round % 70)];
        var copied: [pixels.len]u8 = undefined;
        var each: [pixels.len]u8 = undefined;
        divide(used, copied[0..used.len]);
        divide_run(used, each[0..used.len]);
        try std.testing.expectEqualSlices(u8, each[0..used.len], copied[0..used.len]);
    }
}
