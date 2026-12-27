//! Reads WebP files into 8-bit RGBA: with loss, without it, with transparency, and moving ones. Two
//! formats that have nothing in common share this name and the box around them.

const std = @import("std");
const stdx = @import("stdx");
const exif = @import("exif.zig");
const lossless = @import("webp_lossless.zig");
const lossy = @import("webp_lossy.zig");
const photo_target = @import("photo_target.zig");
const Reduction = photo_target.Reduction;
const Room = lossless.Room;
const Size = lossless.Size;
const Target = photo_target.Target;
const assert = stdx.assert;

pub const Error = error{ NotWebp, Damaged, Unsupported, NoRoom };

pub const Header = struct {
    width: u32,
    height: u32,
    orientation: exif.Orientation = .upright,
    /// What its colors are, inside the bytes of the file.
    profile: ?[]const u8 = null,
    /// Null when it does not move.
    movement: ?Movement = null,
    /// The picture, or the first one of those that move.
    first: Frame,
};

pub const Movement = struct {
    /// How many times it is seen. Zero is for ever.
    times: u32,
    /// Where its first frame is in the file.
    start: u64,
};

pub const Frame = struct {
    x: u32 = 0,
    y: u32 = 0,
    width: u32,
    height: u32,
    milliseconds: u32 = 0,
    /// Over what was there, and not in its place.
    is_over: bool = false,
    /// Its box is clear again before the next one.
    is_cleared: bool = false,
    is_lossless: bool,
    data: []const u8,
    /// Of a picture with loss, when it is not opaque.
    alpha: ?[]const u8 = null,
};

pub fn is_likely(bytes: []const u8) bool {
    return bytes.len >= 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and
        std.mem.eql(u8, bytes[8..12], "WEBP");
}

const Chunk = struct { name: [4]u8, data: []const u8 };

const Chunks = struct {
    bytes: []const u8,
    at: u64,

    fn next(chunks: *Chunks) Error!?Chunk {
        const rest = chunks.bytes[chunks.at..];
        if (rest.len < 8) return null;
        const size = std.mem.readInt(u32, rest[4..8], .little);
        if (size > rest.len - 8) return error.Damaged;
        // Each one starts in an even place.
        chunks.at = @min(chunks.bytes.len, chunks.at + 8 + size + size % 2);
        return .{ .name = rest[0..4].*, .data = rest[8..][0..size] };
    }
};

pub fn read_header(bytes: []const u8) Error!Header {
    if (!is_likely(bytes)) return error.NotWebp;
    var chunks: Chunks = .{ .bytes = bytes, .at = 12 };
    const first = try chunks.next() orelse return error.Damaged;
    if (!is_named(first, "VP8X")) {
        chunks.at = 12;
        const frame = try read_picture(&chunks);
        return .{ .width = frame.width, .height = frame.height, .first = frame };
    }
    if (first.data.len < 10) return error.Damaged;
    const flags = first.data[0];
    const width = @as(u32, std.mem.readInt(u24, first.data[4..7], .little)) + 1;
    const height = @as(u32, std.mem.readInt(u24, first.data[7..10], .little)) + 1;
    // The format allows more, and nobody could show it.
    if (width > side_max or height > side_max) return error.Unsupported;
    var header: Header = .{ .width = width, .height = height, .first = undefined };
    const orientation_flag = 0x08;
    if (flags & orientation_flag != 0) header.orientation = find_orientation(chunks);
    const profile_flag = 0x20;
    if (flags & profile_flag != 0) {
        // It comes before any picture.
        var following = chunks;
        const chunk = try following.next() orelse return error.Damaged;
        if (is_named(chunk, "ICCP")) header.profile = chunk.data;
    }
    const movement_flag = 0x02;
    if (flags & movement_flag == 0) {
        header.first = try read_picture(&chunks);
        const is_whole = header.first.width == width and header.first.height == height;
        return if (is_whole) header else error.Damaged;
    }
    // Turning what moves is something that no camera does.
    header.orientation = .upright;
    var movement: Movement = .{ .times = 0, .start = 0 };
    while (true) {
        const before = chunks.at;
        const chunk = try chunks.next() orelse return error.Damaged;
        if (is_named(chunk, "ANIM")) {
            if (chunk.data.len < 6) return error.Damaged;
            movement.times = std.mem.readInt(u16, chunk.data[4..6], .little);
        }
        if (!is_named(chunk, "ANMF")) continue;
        movement.start = before;
        header.first = try read_frame(chunk.data, width, height);
        header.movement = movement;
        return header;
    }
}

const side_max = @import("png.zig").side_max;

fn is_named(chunk: Chunk, name: *const [4]u8) bool {
    return std.mem.eql(u8, &chunk.name, name);
}

fn find_orientation(from: Chunks) exif.Orientation {
    var chunks = from;
    while (chunks.next() catch null) |chunk| {
        if (!is_named(chunk, "EXIF")) continue;
        // Some programs leave the name that it has in a JPEG.
        const has_name = std.mem.startsWith(u8, chunk.data, "Exif\x00\x00");
        return exif.orientation_of(chunk.data[if (has_name) 6 else 0..]);
    }
    return .upright;
}

/// The next picture, with the transparency that comes before it.
fn read_picture(chunks: *Chunks) Error!Frame {
    var alpha: ?[]const u8 = null;
    while (try chunks.next()) |chunk| {
        if (is_named(chunk, "ALPH")) alpha = chunk.data;
        const is_lossless = is_named(chunk, "VP8L");
        if (!is_lossless and !is_named(chunk, "VP8 ")) continue;
        const size = if (is_lossless)
            try lossless.read_size(chunk.data)
        else
            try lossy.read_size(chunk.data);
        return .{
            .width = size.width,
            .height = size.height,
            .is_lossless = is_lossless,
            .data = chunk.data,
            .alpha = if (is_lossless) null else alpha,
        };
    }
    return error.Damaged;
}

fn read_frame(data: []const u8, width: u32, height: u32) Error!Frame {
    if (data.len < 16) return error.Damaged;
    var chunks: Chunks = .{ .bytes = data, .at = 16 };
    var frame = try read_picture(&chunks);
    frame.x = @as(u32, std.mem.readInt(u24, data[0..3], .little)) * 2;
    frame.y = @as(u32, std.mem.readInt(u24, data[3..6], .little)) * 2;
    const wide = @as(u32, std.mem.readInt(u24, data[6..9], .little)) + 1;
    const high = @as(u32, std.mem.readInt(u24, data[9..12], .little)) + 1;
    if (frame.width != wide or frame.height != high) return error.Damaged;
    if (frame.x + wide > width or frame.y + high > height) return error.Damaged;
    frame.milliseconds = std.mem.readInt(u24, data[12..15], .little);
    frame.is_over = data[15] & 2 == 0;
    frame.is_cleared = data[15] & 1 != 0;
    return frame;
}

/// The frame that is at `at` in the file, which moves to the next one. Null after the last one.
pub fn next_frame(bytes: []const u8, at: *u64, header: *const Header) Error!?Frame {
    var chunks: Chunks = .{ .bytes = bytes, .at = at.* };
    while (try chunks.next()) |chunk| {
        at.* = chunks.at;
        if (is_named(chunk, "ANMF")) {
            return try read_frame(chunk.data, header.width, header.height);
        }
    }
    return null;
}

/// What `decode` needs besides the place of the pixels.
pub fn room_size(frame: *const Frame) usize {
    const size: Size = .{ .width = frame.width, .height = frame.height };
    const result: usize = lossless.room_alignment;
    if (frame.is_lossless) return result + lossless.room_size(size);
    if (frame.alpha == null) return result + lossy.room_size(size);
    // The transparency stays there while the rest is read, and what reading it took does not. Its
    // codes are of one color and not of four, so they may take less.
    const count = @as(usize, size.width) * size.height;
    const less: usize = @min(count, 1 << 20);
    return result + count + @max(lossless.room_size(size) - less, lossy.room_size(size));
}

/// Enough for any frame of this size or less.
pub fn room_size_max(width: u32, height: u32) usize {
    const nothing: []const u8 = &.{};
    var frame: Frame = .{
        .width = width,
        .height = height,
        .is_lossless = false,
        .data = nothing,
        .alpha = nothing,
    };
    const size = room_size(&frame);
    frame.is_lossless = true;
    return @max(size, room_size(&frame));
}

pub fn decode(
    frame: *const Frame,
    bytes: []u8,
    target: *const Target,
    reduction: Reduction,
) Error!void {
    assert(target.width == reduction.of(frame.width));
    assert(target.height == reduction.of(frame.height));
    const start = std.mem.alignPointerOffset(bytes.ptr, lossless.room_alignment) orelse
        return error.NoRoom;
    if (start > bytes.len) return error.NoRoom;
    var room: Room = .{ .bytes = bytes[start..] };
    if (frame.is_lossless) {
        const pixels = try lossless.read(frame.data, &room);
        return put_words(pixels, frame.width, frame.height, target, reduction);
    }
    const size: Size = .{ .width = frame.width, .height = frame.height };
    const alpha = if (frame.alpha) |data| try read_alpha(data, size, &room) else null;
    if (alpha) |plane| {
        _ = photo_target.shrink_plane(plane, size.width, size.width, size.height, reduction);
    }
    const planes = try lossy.read(frame.data, &room);
    paint(&planes, alpha, size, target, reduction);
}

fn read_alpha(data: []const u8, size: Size, room: *Room) Error![]u8 {
    if (data.len < 1) return error.Damaged;
    const plane = try room.take(u8, @as(usize, size.width) * size.height);
    const used = room.used;
    switch (data[0] & 3) {
        0 => {
            if (data.len - 1 < plane.len) return error.Damaged;
            @memcpy(plane, data[1..][0..plane.len]);
        },
        1 => {
            const pixels = try lossless.read_stream(data[1..], size, room);
            for (plane, pixels) |*value, pixel| value.* = @truncate(pixel >> 8);
        },
        else => return error.Damaged,
    }
    room.used = used;
    const width = size.width;
    const way = data[0] >> 2 & 3;
    if (way == 0) return plane;
    // The first row only has what is on its left, and the first of each row what is above it.
    for (1..width) |x| plane[x] +%= plane[x - 1];
    var start: usize = width;
    while (start < plane.len) : (start += width) {
        const above = plane[start - width ..][0..width];
        const row = plane[start..][0..width];
        row[0] +%= above[0];
        for (row[1..], above[1..], 1..) |*value, over, x| value.* +%= switch (way) {
            1 => row[x - 1],
            2 => over,
            else => followed(row[x - 1], over, above[x - 1]),
        };
    }
    return plane;
}

fn followed(left: u8, above: u8, corner: u8) u8 {
    return @intCast(std.math.clamp(@as(i32, left) + above - corner, 0, 255));
}

const piece_max = 256;

fn put_words(
    pixels: []const u32,
    width: u32,
    height: u32,
    target: *const Target,
    reduction: Reduction,
) void {
    var piece: [piece_max * 4]u8 = undefined;
    for (0..target.height) |y| {
        var x: u32 = 0;
        while (x < target.width) : (x += piece_max) {
            const count: u32 = @min(piece_max, target.width - x);
            for (0..count) |index| {
                const column = x + @as(u32, @intCast(index));
                const pixel = if (reduction == .none)
                    pixels[y * width + column]
                else
                    mean_of(pixels, width, height, column, @intCast(y), reduction);
                piece[index * 4 ..][0..4].* = .{
                    @truncate(pixel >> 16), @truncate(pixel >> 8),
                    @truncate(pixel),       @truncate(pixel >> 24),
                };
            }
            target.put(x, @intCast(y), piece[0 .. count * 4]);
        }
    }
}

/// Of a square. What is clear has no color to give.
fn mean_of(
    pixels: []const u32,
    width: u32,
    height: u32,
    x: u32,
    y: u32,
    reduction: Reduction,
) u32 {
    const side = reduction.side();
    var sums: [3]u32 = @splat(0);
    var alphas: u32 = 0;
    var count: u32 = 0;
    for (y * side..@min((y + 1) * side, height)) |row| {
        for (x * side..@min((x + 1) * side, width)) |column| {
            const pixel = pixels[row * width + column];
            const alpha = pixel >> 24;
            for (&sums, 0..) |*sum, index| {
                sum.* += (pixel >> @intCast(8 * index) & 255) * alpha;
            }
            alphas += alpha;
            count += 1;
        }
    }
    if (alphas == 0) return 0;
    var result = (alphas + count / 2) / count << 24;
    for (sums, 0..) |sum, index| result |= (sum + alphas / 2) / alphas << @intCast(8 * index);
    return result;
}

/// The colors are between the four closest ones, because each one is in the middle of four pixels.
fn paint(
    planes: *const lossy.Planes,
    alpha: ?[]const u8,
    size: Size,
    target: *const Target,
    reduction: Reduction,
) void {
    const wide = (size.width + 1) / 2;
    const high = (size.height + 1) / 2;
    var light_stride = planes.light_stride;
    var color_stride = planes.color_stride;
    const is_whole = reduction == .none;
    if (!is_whole) {
        // At a half there is a color for each pixel.
        const rest: Reduction = @fromBackingInt(@backingInt(reduction) - 1);
        light_stride = photo_target.shrink_plane(
            planes.light,
            light_stride,
            size.width,
            size.height,
            reduction,
        );
        _ = photo_target.shrink_plane(planes.blue, color_stride, wide, high, rest);
        color_stride = photo_target.shrink_plane(planes.red, color_stride, wide, high, rest);
    }
    var piece: [piece_max * 4]u8 = undefined;
    var blues: [piece_max]u8 = undefined;
    var reds: [piece_max]u8 = undefined;
    for (0..target.height) |y| {
        const light = planes.light[y * light_stride ..][0..target.width];
        const row = if (is_whole) y / 2 else y;
        const other = if (!is_whole) row else if (y % 2 == 1) @min(row + 1, high - 1) else row -| 1;
        const blue = .{ planes.blue[row * color_stride ..], planes.blue[other * color_stride ..] };
        const red = .{ planes.red[row * color_stride ..], planes.red[other * color_stride ..] };
        var x: u32 = 0;
        while (x < target.width) : (x += piece_max) {
            const count: u32 = @min(piece_max, target.width - x);
            if (is_whole) {
                double(blue[0], blue[1], x / 2, wide - 1, blues[0..count]);
                double(red[0], red[1], x / 2, wide - 1, reds[0..count]);
            } else {
                @memcpy(blues[0..count], blue[0][x..][0..count]);
                @memcpy(reds[0..count], red[0][x..][0..count]);
            }
            color(light[x..][0..count], &blues, &reds, piece[0 .. count * 4]);
            if (alpha) |plane| {
                for (plane[y * target.width + x ..][0..count], 0..) |value, index| {
                    piece[index * 4 + 3] = value;
                }
            }
            target.put(x, @intCast(y), piece[0 .. count * 4]);
        }
    }
}

/// A row of colors for each pixel, from the ones that there are for every two in `row` and in the
/// one that is closest to it. Each pixel is three quarters of its own one, on both sides.
fn double(row: []const u8, other: []const u8, first: u32, last: u32, out: []u8) void {
    var before = down(row, other, first -| 1);
    var middle = down(row, other, first);
    for (0..(out.len + 1) / 2) |pair| {
        const after = down(row, other, @min(first + pair + 1, last));
        out[2 * pair] = @intCast((3 * middle + before + 8) >> 4);
        if (2 * pair + 1 < out.len) out[2 * pair + 1] = @intCast((3 * middle + after + 8) >> 4);
        before = middle;
        middle = after;
    }
}

inline fn down(row: []const u8, other: []const u8, at: usize) u32 {
    return 3 * @as(u32, row[at]) + other[at];
}

const lanes = 16;
const Bytes = @Vector(lanes, u8);
const Numbers = @Vector(lanes, i32);

/// Opaque pixels, many at once. What is after the last ones is worked out too, and not used.
fn color(light: []const u8, blue: *const [piece_max]u8, red: *const [piece_max]u8, out: []u8) void {
    var at: usize = 0;
    while (at < light.len) : (at += lanes) {
        const count = @min(lanes, light.len - at);
        var lights: [lanes]u8 = @splat(0);
        @memcpy(lights[0..count], light[at..][0..count]);
        const rgb = colors_of(lights, blue[at..][0..lanes].*, red[at..][0..lanes].*);
        const r: [lanes]u8 = rgb[0];
        const g: [lanes]u8 = rgb[1];
        const b: [lanes]u8 = rgb[2];
        for (r[0..count], g[0..count], b[0..count], 0..) |one, two, three, lane| {
            out[(at + lane) * 4 ..][0..4].* = .{ one, two, three, 255 };
        }
    }
}

/// The light goes from 16 to 235 and the colors from 16 to 240, in parts of 16,384.
fn colors_of(light: Bytes, blue: Bytes, red: Bytes) [3]Bytes {
    const y = (@as(Numbers, light) - all_of(16)) * all_of(19_077) + all_of(1 << 13);
    const u = @as(Numbers, blue) - all_of(128);
    const v = @as(Numbers, red) - all_of(128);
    return .{
        to_bytes(y + all_of(26_149) * v),
        to_bytes(y - all_of(6_419) * u - all_of(13_320) * v),
        to_bytes(y + all_of(33_050) * u),
    };
}

fn all_of(value: i32) Numbers {
    return @splat(value);
}

fn to_bytes(sums: Numbers) Bytes {
    const whole = sums >> @as(@Vector(lanes, u5), @splat(14));
    return @intCast(@min(all_of(255), @max(all_of(0), whole)));
}
