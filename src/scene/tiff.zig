//! Reads TIFF files: the first picture of the file, in strips or in tiles, as it is or compressed
//! as LZW, Deflate or PackBits. Not the ones of a fax, nor those with a JPEG inside.

const std = @import("std");
const stdx = @import("stdx");
const exif = @import("exif.zig");
const photo_target = @import("photo_target.zig");
const samples = @import("samples.zig");
const assert = stdx.assert;

const side_max = @import("png.zig").side_max;
/// Of each pixel. The colors, an alpha and some that nobody reads.
const samples_max = 16;
/// How many times all of the file may be unpacked, because several pieces may be the same bytes.
const passes_max = 4;
/// Besides that, a byte may be unpacked for so many that come out. Pieces that are worth sharing
/// are of one color, and take much less.
const shared_ratio = 32;
/// A tile may be much wider than the picture, and what is beside it has to be unpacked too. So many
/// bytes of that are read for any picture: a tile of 2,048 pixels on each side, in color and with
/// alpha.
const beside_max = 1 << 24;

pub const Error = error{ NotTiff, Damaged, TooLarge, Unsupported };

/// What the file says with one name: a number, or many.
const Numbers = struct {
    bytes: []const u8 = &.{},
    order: std.builtin.Endian = .little,
    /// Of each one, in bytes.
    size: u8 = 1,

    fn count(numbers: *const Numbers) usize {
        return numbers.bytes.len / numbers.size;
    }

    fn at(numbers: *const Numbers, index: usize) Error!u32 {
        if (index >= numbers.count()) return error.Damaged;
        const bytes = numbers.bytes[index * numbers.size ..];
        return switch (numbers.size) {
            1 => bytes[0],
            2 => std.mem.readInt(u16, bytes[0..2], numbers.order),
            4 => std.mem.readInt(u32, bytes[0..4], numbers.order),
            else => unreachable,
        };
    }

    fn first_or(numbers: *const Numbers, usual: u32) u32 {
        return numbers.at(0) catch usual;
    }
};

const Tag = enum(u16) {
    width = 256,
    height = 257,
    depths = 258,
    compression = 259,
    color = 262,
    bit_order = 266,
    strip_starts = 273,
    orientation = 274,
    samples = 277,
    rows_per_strip = 278,
    strip_sizes = 279,
    planes = 284,
    predictor = 317,
    palette = 320,
    tile_width = 322,
    tile_height = 323,
    tile_starts = 324,
    tile_sizes = 325,
    inks = 332,
    extra = 338,
    sample_format = 339,
    profile = 34675,
};

const Compression = enum { none, lzw, deflate, runs };

pub const Header = struct {
    /// Before turning it.
    width: u32,
    height: u32,
    orientation: exif.Orientation,
    order: std.builtin.Endian,
    color: enum { gray, gray_inverted, rgb, palette, inks },
    /// The bits of each sample.
    depth: u8,
    /// Of each pixel.
    samples: u32,
    alpha: ?struct { index: u32, is_multiplied: bool },
    /// Each kind of sample has pieces of its own.
    is_apart: bool,
    compression: Compression,
    /// Each sample is what it is more than the one at its left.
    has_differences: bool,
    /// A strip is a piece as wide as the picture.
    piece_width: u32,
    piece_height: u32,
    is_tiled: bool,
    starts: Numbers,
    sizes: Numbers,
    palette: Numbers,
    profile: ?[]const u8,

    fn colors(header: *const Header) u32 {
        return switch (header.color) {
            .gray, .gray_inverted, .palette => 1,
            .rgb => 3,
            .inks => 4,
        };
    }

    fn across(header: *const Header) usize {
        return std.math.divCeil(usize, header.width, header.piece_width) catch unreachable;
    }

    fn down(header: *const Header) usize {
        return std.math.divCeil(usize, header.height, header.piece_height) catch unreachable;
    }

    /// Of a piece, in bytes.
    fn row_size(header: *const Header) usize {
        const each = if (header.is_apart) 1 else header.samples;
        return (@as(usize, header.piece_width) * each * header.depth + 7) / 8;
    }

    fn planes(header: *const Header) usize {
        return if (header.is_apart) header.samples else 1;
    }

    /// Of a piece, in bytes, without the rows of a tile that are below the picture.
    fn plane_size(header: *const Header) usize {
        return header.row_size() * @min(header.piece_height, header.height);
    }

    /// Of all the pieces, without those rows either.
    fn unpacked_size(header: *const Header) usize {
        return header.row_size() * header.across() * header.height * header.planes();
    }

    pub fn is_gray(header: *const Header) bool {
        return header.color == .gray or header.color == .gray_inverted;
    }
};

pub fn is_likely(bytes: []const u8) bool {
    return order_of(bytes) != null;
}

/// The second two are of the kind for files of more than 4 GB.
fn order_of(bytes: []const u8) ?std.builtin.Endian {
    if (std.mem.startsWith(u8, bytes, "II*\x00")) return .little;
    if (std.mem.startsWith(u8, bytes, "MM\x00*")) return .big;
    if (std.mem.startsWith(u8, bytes, "II+\x00")) return .little;
    if (std.mem.startsWith(u8, bytes, "MM\x00+")) return .big;
    return null;
}

/// The list of names of the first picture.
const List = struct {
    file: []const u8,
    entries: []const u8,
    order: std.builtin.Endian,

    fn init(bytes: []const u8) Error!List {
        const order = order_of(bytes) orelse return error.NotTiff;
        if (std.mem.readInt(u16, bytes[2..4], order) != 42) return error.Unsupported;
        if (bytes.len < 8) return error.Damaged;
        const start = std.mem.readInt(u32, bytes[4..8], order);
        if (start > bytes.len or bytes.len - start < 2) return error.Damaged;
        const count = std.mem.readInt(u16, bytes[start..][0..2], order);
        const entries = bytes[start + 2 ..];
        if (entries.len < @as(usize, count) * 12) return error.Damaged;
        return .{ .file = bytes, .entries = entries[0 .. @as(usize, count) * 12], .order = order };
    }

    /// Empty when the file does not say it.
    fn get(list: *const List, tag: Tag) Error!Numbers {
        var at: usize = 0;
        const entry = while (at < list.entries.len) : (at += 12) {
            const entry = list.entries[at..][0..12];
            if (std.mem.readInt(u16, entry[0..2], list.order) == @backingInt(tag)) break entry;
        } else return .{};
        const each: u8 = switch (std.mem.readInt(u16, entry[2..4], list.order)) {
            1, 7 => 1,
            3 => 2,
            4 => 4,
            else => return error.Damaged,
        };
        const size = @as(u64, std.mem.readInt(u32, entry[4..8], list.order)) * each;
        const start = std.mem.readInt(u32, entry[8..12], list.order);
        const bytes = if (size <= 4) entry[8..][0..@intCast(size)] else bytes: {
            if (start > list.file.len or size > list.file.len - start) return error.Damaged;
            break :bytes list.file[start..][0..@intCast(size)];
        };
        return .{ .bytes = bytes, .order = list.order, .size = each };
    }

    fn number(list: *const List, tag: Tag, usual: u32) Error!u32 {
        const numbers = try list.get(tag);
        return numbers.first_or(usual);
    }
};

pub fn read_header(bytes: []const u8) Error!Header {
    const list: List = try .init(bytes);
    const width = try list.number(.width, 0);
    const height = try list.number(.height, 0);
    if (width == 0 or height == 0) return error.Damaged;
    if (width > side_max or height > side_max) return error.TooLarge;
    const count = try list.number(.samples, 1);
    if (count == 0) return error.Damaged;
    if (count > samples_max) return error.Unsupported;
    const orientation = try list.number(.orientation, 1);
    const profile = try list.get(.profile);
    var header: Header = .{
        .width = width,
        .height = height,
        // One that is wrong is no reason not to show it.
        .orientation = if (orientation < 1 or orientation > 8)
            .upright
        else
            @fromBackingInt(@as(u4, @intCast(orientation))),
        .order = list.order,
        .color = switch (try list.number(.color, std.math.maxInt(u32))) {
            0 => .gray_inverted,
            1 => .gray,
            2 => .rgb,
            3 => .palette,
            5 => .inks,
            std.math.maxInt(u32) => return error.Damaged,
            else => return error.Unsupported,
        },
        .depth = try depth_of(&list, count),
        .samples = count,
        .alpha = null,
        .is_apart = count > 1 and try list.number(.planes, 1) == 2,
        .compression = switch (try list.number(.compression, 1)) {
            1 => .none,
            5 => .lzw,
            8, 32_946 => .deflate,
            32_773 => .runs,
            else => return error.Unsupported,
        },
        .has_differences = false,
        .piece_width = undefined,
        .piece_height = undefined,
        .is_tiled = undefined,
        .starts = undefined,
        .sizes = undefined,
        .palette = try list.get(.palette),
        .profile = if (profile.bytes.len > 0) profile.bytes else null,
    };
    if (try list.number(.bit_order, 1) != 1) return error.Unsupported;
    try check_colors(&header, &list);
    try take_pieces(&header, &list);
    return header;
}

/// All the samples have the same, and they are whole numbers.
fn depth_of(list: *const List, count: u32) Error!u8 {
    const depths = try list.get(.depths);
    const depth = depths.first_or(1);
    for (0..@min(depths.count(), count)) |index| {
        if (try depths.at(index) != depth) return error.Unsupported;
    }
    const formats = try list.get(.sample_format);
    for (0..@min(formats.count(), count)) |index| {
        if (try formats.at(index) != 1) return error.Unsupported;
    }
    return switch (depth) {
        1, 2, 4, 8, 16 => @intCast(depth),
        else => error.Unsupported,
    };
}

fn check_colors(header: *Header, list: *const List) Error!void {
    if (header.samples < header.colors()) return error.Damaged;
    if (header.color == .palette) {
        if (header.depth > 8) return error.Unsupported;
        if (header.palette.count() < @as(usize, 3) << @intCast(header.depth)) return error.Damaged;
    }
    // Other inks than the four usual ones.
    if (header.color == .inks and try list.number(.inks, 1) != 1) return error.Unsupported;
    if (header.samples > header.colors()) {
        const extra = try list.get(.extra);
        switch (extra.first_or(0)) {
            1, 2 => |kind| header.alpha = .{
                .index = header.colors(),
                .is_multiplied = kind == 1,
            },
            // Nobody knows what it is.
            else => {},
        }
    }
    if (header.compression != .lzw and header.compression != .deflate) return;
    switch (try list.number(.predictor, 1)) {
        1 => {},
        2 => {
            if (header.depth < 8) return error.Unsupported;
            header.has_differences = true;
        },
        else => return error.Unsupported,
    }
}

fn take_pieces(header: *Header, list: *const List) Error!void {
    const tile_width = try list.number(.tile_width, 0);
    header.is_tiled = tile_width > 0;
    if (header.is_tiled) {
        header.piece_width = tile_width;
        header.piece_height = try list.number(.tile_height, 0);
        header.starts = try list.get(.tile_starts);
        header.sizes = try list.get(.tile_sizes);
        if (@max(tile_width, header.piece_height) > side_max) return error.TooLarge;
    } else {
        header.piece_width = header.width;
        header.piece_height = @min(header.height, try list.number(.rows_per_strip, header.height));
        header.starts = try list.get(.strip_starts);
        header.sizes = try list.get(.strip_sizes);
    }
    if (header.piece_height == 0) return error.Damaged;
    const count = header.across() * header.down() * header.planes();
    if (header.starts.count() < count) return error.Damaged;
    // Some old files leave them out, and only what is compressed needs them.
    const needs_sizes = header.compression != .none or header.sizes.count() > 0;
    if (needs_sizes and header.sizes.count() < count) return error.Damaged;
    if (header.compression != .none) try check_sizes(header, count, list.file.len);
}

/// Some programs write once the pieces that are the same. But compressed bytes may also give
/// nothing for long, such as a table of codes that nobody uses, and thousands of pieces that are
/// those same bytes would take minutes. So this is looked at before any of them is unpacked.
fn check_sizes(header: *const Header, count: usize, file_size: usize) Error!void {
    const unpacked_size = header.unpacked_size();
    const own_size = @as(usize, header.width) * header.samples * header.depth / 8 * header.height;
    if (unpacked_size > 4 * own_size + beside_max) return error.TooLarge;
    var left = passes_max * file_size + unpacked_size / shared_ratio;
    for (0..count) |which| {
        const size = try header.sizes.at(which);
        if (size > left) return error.Damaged;
        left -= size;
    }
}

/// Room for what is seen of a piece of each plane, and for what Deflate looks back at.
pub fn room_size(header: *const Header) usize {
    if (header.compression == .none) return 0;
    const window: usize = if (header.compression == .deflate) stdx.zlib.window_size else 0;
    return window + header.plane_size() * header.planes();
}

/// `target` measures as the header, and `room` as `room_size`.
pub fn decode(
    bytes: []const u8,
    header: *const Header,
    room: []u8,
    target: *const photo_target.Target,
) Error!void {
    assert(target.width == header.width and target.height == header.height);
    assert(room.len >= room_size(header));
    const palette = try palette_of(header);
    const across = header.across();
    for (0..header.down()) |row| for (0..across) |column| {
        const top: u32 = @intCast(row * header.piece_height);
        const seen = @min(header.piece_height, header.height - top);
        var planes: [samples_max][]const u8 = undefined;
        for (planes[0..header.planes()], 0..) |*plane, index| {
            const which = (index * header.down() + row) * across + column;
            plane.* = try unpack(bytes, header, room, which, index, seen * header.row_size());
        }
        const left: u32 = @intCast(column * header.piece_width);
        for (0..seen) |y| put_row(&.{
            .header = header,
            .planes = planes[0..header.planes()],
            .palette = &palette,
            .y = @intCast(y),
        }, left, top, target);
    };
}

/// The bytes of a piece, which are in the file or in the room.
fn unpack(
    bytes: []const u8,
    header: *const Header,
    room: []u8,
    which: usize,
    plane: usize,
    size: usize,
) Error![]const u8 {
    const start = try header.starts.at(which);
    if (start > bytes.len) return error.Damaged;
    const rest = bytes[start..];
    const said = if (header.sizes.count() > 0) try header.sizes.at(which) else rest.len;
    if (said > rest.len) return error.Damaged;
    const data = rest[0..said];
    if (header.compression == .none) {
        if (data.len < size) return error.Damaged;
        return data[0..size];
    }
    const window_size: usize = if (header.compression == .deflate) stdx.zlib.window_size else 0;
    const pieces = room[window_size..];
    const out = pieces[plane * header.plane_size() ..][0..size];
    switch (header.compression) {
        .none => unreachable,
        .lzw => try unpack_lzw(data, out),
        .deflate => try stdx.zlib.inflate(data, room[0..window_size], out),
        .runs => try unpack_runs(data, out),
    }
    if (header.has_differences) add_differences(header, out);
    return out;
}

/// Bytes one by one after a count, or one of them many times.
fn unpack_runs(data: []const u8, out: []u8) Error!void {
    var at: usize = 0;
    var done: usize = 0;
    while (done < out.len) {
        if (at == data.len) return error.Damaged;
        const said = data[at];
        at += 1;
        if (said == 128) continue;
        const is_same = said > 128;
        const count = if (is_same) 257 - @as(usize, said) else @as(usize, said) + 1;
        const taken: usize = if (is_same) 1 else count;
        if (data.len - at < taken) return error.Damaged;
        const seen = @min(count, out.len - done);
        const place = out[done..][0..seen];
        if (is_same) @memset(place, data[at]) else @memcpy(place, data[at..][0..seen]);
        at += taken;
        done += seen;
    }
}

const codes_max = 4_096;
const code_clear = 256;
const code_end = 257;

/// As in a GIF, but with the bits in the other order, and codes that grow one before.
fn unpack_lzw(data: []const u8, out: []u8) Error!void {
    // How the first programs did it, before the format said how.
    if (data.len >= 2 and data[0] == 0 and data[1] & 1 == 1) return error.Unsupported;
    // Each code is another one and a byte after it, and it remembers its first byte.
    var before: [codes_max]u16 = undefined;
    var lasts: [codes_max]u8 = undefined;
    var firsts: [codes_max]u8 = undefined;
    var lengths: [codes_max]u16 = undefined;
    for (0..256) |code| {
        lasts[code] = @intCast(code);
        firsts[code] = @intCast(code);
        lengths[code] = 1;
    }
    var bits: Bits = .{ .bytes = data };
    var next: u16 = code_end + 1;
    var size: u4 = 9;
    var old: ?u16 = null;
    var done: usize = 0;
    while (done < out.len) {
        const code = bits.take(size) orelse return error.Damaged;
        if (code == code_clear) {
            next = code_end + 1;
            size = 9;
            old = null;
            continue;
        }
        if (code == code_end) return error.Damaged;
        if (old) |of| {
            // The one that is about to be made is allowed: it starts and ends with the same byte.
            if (code > next or (code == next and next == codes_max)) return error.Damaged;
            if (next < codes_max) {
                before[next] = of;
                firsts[next] = firsts[of];
                lasts[next] = if (code == next) firsts[of] else firsts[code];
                lengths[next] = lengths[of] + 1;
                next += 1;
                if (next + 1 == @as(u16, 1) << size and size < 12) size += 1;
            }
        } else if (code > 255) return error.Damaged;
        old = code;
        var place: usize = lengths[code];
        const end = done + place;
        var from = code;
        while (place > 0) {
            place -= 1;
            if (done + place < out.len) out[done + place] = lasts[from];
            if (place > 0) from = before[from];
        }
        done = @min(end, out.len);
    }
}

const Bits = struct {
    bytes: []const u8,
    at: u64 = 0,
    held: u32 = 0,
    count: u5 = 0,

    fn take(bits: *Bits, size: u4) ?u16 {
        while (bits.count < size) {
            if (bits.at == bits.bytes.len) return null;
            bits.held = bits.held << 8 | bits.bytes[bits.at];
            bits.at += 1;
            bits.count += 8;
        }
        bits.count -= size;
        const mask = (@as(u32, 1) << size) - 1;
        return @intCast(bits.held >> bits.count & mask);
    }
};

fn add_differences(header: *const Header, out: []u8) void {
    const each: usize = if (header.is_apart) 1 else header.samples;
    var start: usize = 0;
    while (start < out.len) : (start += header.row_size()) {
        const row = out[start..][0..header.row_size()];
        if (header.depth == 8) {
            for (each..row.len) |index| row[index] +%= row[index - each];
            continue;
        }
        for (each..row.len / 2) |index| {
            const left = std.mem.readInt(u16, row[(index - each) * 2 ..][0..2], header.order);
            const place = row[index * 2 ..][0..2];
            const own = std.mem.readInt(u16, place, header.order);
            std.mem.writeInt(u16, place, own +% left, header.order);
        }
    }
}

const Palette = [256][3]u8;

/// All the reds, then the greens and the blues, of 16 bits.
fn palette_of(header: *const Header) Error!Palette {
    var palette: Palette = @splat(@splat(0));
    if (header.color != .palette) return palette;
    const count = @as(usize, 1) << @intCast(header.depth);
    for (palette[0..count], 0..) |*color, index| for (color, 0..) |*channel, which| {
        channel.* = @truncate(try header.palette.at(which * count + index) >> 8);
    };
    return palette;
}

const Row = struct {
    header: *const Header,
    planes: []const []const u8,
    palette: *const Palette,
    /// In its piece.
    y: u32,

    fn value(row: *const Row, x: usize, which: u32) u32 {
        const header = row.header;
        const plane = row.planes[if (header.is_apart) which else 0];
        const line = plane[row.y * header.row_size() ..];
        const index = if (header.is_apart) x else x * header.samples + which;
        if (header.depth < 16) return samples.packed_at(line, index, header.depth);
        return std.mem.readInt(u16, line[index * 2 ..][0..2], header.order);
    }

    fn sample(row: *const Row, x: usize, which: u32) u8 {
        const most = (@as(u32, 1) << @intCast(row.header.depth)) - 1;
        return samples.scaled(row.value(x, which), most);
    }

    fn fill(row: *const Row, start: usize, piece: [][4]u8) void {
        if (row.fill_usual(start, piece)) return;
        for (piece, start..) |*color, x| color.* = row.pixel(x);
    }

    /// When its numbers are bytes, and the ones of a pixel are together, as in nearly every file.
    /// False for any other, and then nothing was done.
    fn fill_usual(row: *const Row, start: usize, piece: [][4]u8) bool {
        const header = row.header;
        if (header.depth != 8 or header.is_apart or header.color == .inks) return false;
        const each = header.samples;
        const bytes = row.planes[0][row.y * header.row_size() + start * each ..];
        switch (header.color) {
            .inks => unreachable,
            .rgb => samples.put_colors(piece, bytes, each, false),
            .gray => samples.put_colors(piece, bytes, each, true),
            .gray_inverted => {
                samples.put_colors(piece, bytes, each, true);
                for (piece) |*color| color[0..3].* = @splat(255 - color[0]);
            },
            .palette => for (piece, 0..) |*color, index| {
                color.* = row.palette[bytes[index * each]] ++ [1]u8{255};
            },
        }
        if (header.alpha) |alpha| for (piece, 0..) |*color, index| {
            color[3] = bytes[index * each + alpha.index];
            if (alpha.is_multiplied) color.* = divided(color.*);
        };
        return true;
    }

    /// One that was multiplied by its alpha, as it was before.
    fn divided(color: [4]u8) [4]u8 {
        var result = color;
        for (result[0..3]) |*channel| {
            channel.* = if (color[3] == 0) 0 else samples.scaled(channel.*, color[3]);
        }
        return result;
    }

    fn pixel(row: *const Row, x: usize) [4]u8 {
        var color: [4]u8 = undefined;
        switch (row.header.color) {
            .gray => color[0..3].* = @splat(row.sample(x, 0)),
            .gray_inverted => color[0..3].* = @splat(255 - row.sample(x, 0)),
            .rgb => for (color[0..3], 0..) |*channel, which| {
                channel.* = row.sample(x, @intCast(which));
            },
            .palette => color[0..3].* = row.palette[row.value(x, 0)],
            .inks => {
                // How much light the black ink leaves.
                const light: u32 = 255 - row.sample(x, 3);
                for (color[0..3], 0..) |*channel, which| {
                    const left: u32 = 255 - row.sample(x, @intCast(which));
                    channel.* = @intCast((left * light + 127) / 255);
                }
            },
        }
        color[3] = 255;
        const alpha = row.header.alpha orelse return color;
        color[3] = row.sample(x, alpha.index);
        return if (alpha.is_multiplied) divided(color) else color;
    }
};

fn put_row(row: *const Row, left: u32, top: u32, target: *const photo_target.Target) void {
    const header = row.header;
    const width = @min(header.piece_width, header.width - left);
    var piece: [64][4]u8 = undefined;
    var x: u32 = 0;
    while (x < width) {
        const count = @min(piece.len, width - x);
        row.fill(x, piece[0..count]);
        target.put(left + x, top + row.y, std.mem.sliceAsBytes(piece[0..count]));
        x += count;
    }
}

test "tiff: runs of the same byte and bytes one by one, and no more than fit" {
    var out: [8]u8 = undefined;
    // Three the same, one that says nothing, and two different.
    try unpack_runs(&.{ 254, 7, 128, 1, 8, 9, 254, 5 }, &out);
    try std.testing.expectEqualSlices(u8, &.{ 7, 7, 7, 8, 9, 5, 5, 5 }, &out);
    try unpack_runs(&.{ 200, 3 }, &out);
    try std.testing.expectEqualSlices(u8, &@as([8]u8, @splat(3)), &out);
    try std.testing.expectError(error.Damaged, unpack_runs(&.{ 254, 7 }, &out));
    try std.testing.expectError(error.Damaged, unpack_runs(&.{ 7, 1, 2 }, &out));
}

test "tiff: a row of the usual kind is what each of its pixels is" {
    var prng: stdx.Prng = .init(244);
    var line: [6 * 100]u8 = undefined;
    for (&line) |*byte| byte.* = @truncate(prng.next());
    var palette: Palette = undefined;
    for (&palette) |*color| for (color) |*channel| {
        channel.* = @truncate(prng.next());
    };
    const Alpha = @FieldType(Header, "alpha");
    var usual_count: u32 = 0;
    for (std.enums.values(@FieldType(Header, "color"))) |color| for (1..7) |each| {
        for ([_]?bool{ null, false, true }) |is_multiplied| {
            var header: Header = undefined;
            header.width = 90;
            header.piece_width = 90;
            header.color = color;
            header.samples = @intCast(each);
            header.depth = 8;
            header.is_apart = false;
            header.alpha = null;
            const count = header.colors() + @intFromBool(is_multiplied != null);
            if (each < count) continue;
            if (is_multiplied) |is| header.alpha = @as(@typeInfo(Alpha).optional.child, .{
                .index = header.colors(),
                .is_multiplied = is,
            });
            const planes = [_][]const u8{&line};
            const row: Row = .{ .header = &header, .planes = &planes, .palette = &palette, .y = 0 };
            for ([_]usize{ 0, 7 }) |start| {
                var piece: [64][4]u8 = undefined;
                usual_count += @intFromBool(row.fill_usual(start, &piece));
                row.fill(start, &piece);
                for (piece, start..) |found, x| try std.testing.expectEqual(row.pixel(x), found);
            }
        }
    };
    // All of them but those of inks.
    try std.testing.expectEqual(2 * (3 * (6 + 2 * 5) + 4 + 2 * 3), usual_count);
}

/// Bytes that a test writes one after the other.
const TestBytes = struct {
    room: [40_000]u8 = undefined,
    size: u32 = 0,

    fn add(bytes: *TestBytes, more: []const u8) void {
        @memcpy(bytes.room[bytes.size..][0..more.len], more);
        bytes.size += @intCast(more.len);
    }

    fn add_number(bytes: *TestBytes, comptime T: type, value: T) void {
        std.mem.writeInt(T, bytes.room[bytes.size..][0..@sizeOf(T)], value, .little);
        bytes.size += @sizeOf(T);
    }

    fn written(bytes: *const TestBytes) []const u8 {
        return bytes.room[0..bytes.size];
    }
};

/// A file with these names, whose numbers are all of 32 bits. Where the pieces start is counted
/// from the start of `data`, which comes last.
fn test_file(entries: []const struct { Tag, []const u32 }, data: []const u8) TestBytes {
    const numbers_at: u32 = @intCast(8 + 2 + 12 * entries.len + 4);
    var data_at = numbers_at;
    for (entries) |entry| {
        if (entry[1].len > 1) data_at += @intCast(4 * entry[1].len);
    }
    var file: TestBytes = .{};
    file.add("II*\x00\x08\x00\x00\x00");
    file.add_number(u16, @intCast(entries.len));
    var many_at = numbers_at;
    for (entries) |entry| {
        const tag, const values = entry;
        file.add_number(u16, @backingInt(tag));
        file.add_number(u16, 4);
        file.add_number(u32, @intCast(values.len));
        const from = if (is_start(tag)) data_at else 0;
        file.add_number(u32, if (values.len == 1) from + values[0] else many_at);
        if (values.len > 1) many_at += @intCast(4 * values.len);
    }
    file.add_number(u32, 0);
    for (entries) |entry| {
        if (entry[1].len == 1) continue;
        const from = if (is_start(entry[0])) data_at else 0;
        for (entry[1]) |value| file.add_number(u32, from + value);
    }
    assert(file.size == data_at);
    file.add(data);
    return file;
}

fn is_start(tag: Tag) bool {
    return tag == .strip_starts or tag == .tile_starts;
}

/// One gray pixel with the number 7, after so many codes that give nothing.
fn test_piece(compression: Compression, nothings: u32) TestBytes {
    var piece: TestBytes = .{};
    switch (compression) {
        .none => unreachable,
        .runs => {
            for (0..nothings) |_| piece.add("\x80");
            piece.add("\x00\x07");
        },
        .lzw => {
            var held: u32 = 0;
            var count: u5 = 0;
            // Some more pixels, so that the last byte is whole.
            for (0..nothings + 9) |index| {
                const code: u16 = if (index <= nothings) code_clear else 7;
                held = held << 9 | code;
                count += 9;
                while (count >= 8) {
                    count -= 8;
                    piece.add_number(u8, @truncate(held >> count));
                }
            }
        },
        .deflate => {
            piece.add("\x78\x9c");
            for (0..nothings) |_| piece.add("\x00\x00\x00\xff\xff");
            piece.add("\x01\x01\x00\xfe\xff\x07" ++ "\x00\x08\x00\x08");
        },
    }
    return piece;
}

test "tiff: pieces may be the same bytes, and not when those say nothing for long" {
    const allocator = std.testing.allocator;
    const height = 1_000;
    const starts: [height]u32 = @splat(0);
    for ([_]Compression{ .runs, .lzw, .deflate }, [_]u32{ 32_773, 5, 8 }) |kind, number| {
        // How many rows, how many codes that give nothing before each pixel, and if it is read.
        for ([_]struct { u32, u32, bool }{
            .{ height, 0, true },      .{ height, 1, true }, .{ 1, 2_000, true },
            .{ height, 2_000, false }, .{ 9, 2_000, false },
        }) |case| {
            const rows, const nothings, const is_read = case;
            const piece = test_piece(kind, nothings);
            const sizes: [height]u32 = @splat(piece.size);
            const file = test_file(&.{
                .{ .width, &.{1} },          .{ .height, &.{rows} },
                .{ .depths, &.{8} },         .{ .compression, &.{number} },
                .{ .color, &.{1} },          .{ .strip_starts, starts[0..rows] },
                .{ .rows_per_strip, &.{1} }, .{ .strip_sizes, sizes[0..rows] },
            }, piece.written());
            if (!is_read) {
                try std.testing.expect(read_header(file.written()) == error.Damaged);
                continue;
            }
            const header = try read_header(file.written());
            const room = try allocator.alloc(u8, room_size(&header));
            defer allocator.free(room);
            var pixels: [height][4]u8 = undefined;
            const target: photo_target.Target = .{
                .pixels = std.mem.sliceAsBytes(pixels[0..rows]),
                .width = 1,
                .height = rows,
            };
            try decode(file.written(), &header, room, &target);
            for (pixels[0..rows]) |pixel| {
                try std.testing.expectEqual([4]u8{ 7, 7, 7, 255 }, pixel);
            }
        }
    }
}

test "tiff: a tile takes no more than what is seen of it, whatever it measures" {
    const zeros: [samples_max]u32 = @splat(0);
    for ([_]Compression{ .runs, .lzw, .deflate }, [_]u32{ 32_773, 5, 8 }) |kind, number| {
        const piece = test_piece(kind, 0);
        const sizes: [samples_max]u32 = @splat(piece.size);
        // The sides of the picture and of its tiles, how many samples, and how many bytes one row
        // of a tile has. Null when a tile is too large for so little.
        for ([_]struct { [2]u32, [2]u32, u32, ?u32 }{
            .{ .{ 1, 1 }, .{ 1, side_max }, 1, 1 },
            .{ .{ 1, 1 }, .{ side_max, side_max }, 1, side_max },
            .{ .{ 1, 1 }, .{ side_max, side_max }, samples_max, side_max },
            .{ .{ 1, 1_024 }, .{ side_max, side_max }, 1, side_max },
            .{ .{ 1, 1_025 }, .{ side_max, side_max }, 1, null },
            .{ .{ 1, 1_024 }, .{ side_max, side_max }, samples_max, null },
            .{ .{ 1, side_max }, .{ side_max, side_max }, samples_max, null },
        }) |case| {
            const picture, const tile, const count, const row_size = case;
            const file = test_file(&.{
                .{ .width, &.{picture[0]} },       .{ .height, &.{picture[1]} },
                .{ .depths, &.{8} },               .{ .compression, &.{number} },
                .{ .color, &.{1} },                .{ .samples, &.{count} },
                .{ .planes, &.{2} },               .{ .tile_width, &.{tile[0]} },
                .{ .tile_height, &.{tile[1]} },    .{ .tile_starts, zeros[0..count] },
                .{ .tile_sizes, sizes[0..count] },
            }, piece.written());
            const header = read_header(file.written()) catch |failure| {
                try std.testing.expectEqual(error.TooLarge, failure);
                try std.testing.expectEqual(null, row_size);
                continue;
            };
            const window: usize = if (kind == .deflate) stdx.zlib.window_size else 0;
            const most = @as(usize, row_size.?) * picture[1] * count;
            try std.testing.expectEqual(window + most, room_size(&header));
            if (tile[0] > 1) continue;
            var room: [stdx.zlib.window_size + 1]u8 = undefined;
            var pixel: [4]u8 = undefined;
            // The piece has one row, and the tile says that it has thousands.
            try decode(file.written(), &header, room[0..room_size(&header)], &.{
                .pixels = &pixel,
                .width = 1,
                .height = 1,
            });
            try std.testing.expectEqual([4]u8{ 7, 7, 7, 255 }, pixel);
        }
    }
}
