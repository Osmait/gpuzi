//! Reads JPEG files into 8-bit RGBA: baseline and progressive, gray, in color and for printers,
//! with any sampling. As `png.zig`, it asks for no memory, and a wrong byte is an error and never
//! a crash.
//!
//! A photo may be read at a half, a quarter or an eighth of its size. That takes as much less
//! memory, because the pixels that would be thrown away are never worked out.

const std = @import("std");
const stdx = @import("stdx");
const exif = @import("exif.zig");
pub const photo_target = @import("photo_target.zig");
const transform = @import("jpeg_transform.zig");
const Reduction = photo_target.Reduction;
const Target = photo_target.Target;
const assert = stdx.assert;

const side_max = @import("png.zig").side_max;
/// How many times each block may be visited, one with another. Every scan of a progressive file
/// visits all of the blocks of its components, and programs write about ten. A file of a few bytes
/// for each scan could ask for endless work.
const visits_max = 64;

pub const Error = error{ NotJpeg, Damaged, TooLarge, Unsupported, NoRoom };

/// How many pixels are left of the 8 on a side of a block.
fn block_side(reduction: Reduction) u32 {
    return 8 / reduction.side();
}

pub const Header = struct {
    width: u32,
    height: u32,
    is_progressive: bool,
    /// How it has to be turned to be seen as it was taken. `decode` does not do it.
    orientation: exif.Orientation,
    /// What its colors are, inside the bytes of the file.
    profile: ?[]const u8 = null,
    count: u32,
    components: [4]Component,
    /// The largest ones of all components.
    across_max: u32,
    down_max: u32,
    color: Color,

    /// How many pixels of a side of a block are kept for a component. One that has less than the
    /// others, as the colors of nearly every photo, is reduced less, or not at all, so that it
    /// loses nothing that the picture still has. One that has less only across, or only down, is
    /// then the average of two in the other direction.
    fn side_of(header: *const Header, component: *const Component, reduction: Reduction) u32 {
        const less = @max(header.across_max / component.across, header.down_max / component.down);
        // Of three, two: a block is only kept at 1, 2, 4 or 8.
        const larger = @min(std.math.floorPowerOfTwo(u32, less), reduction.side());
        return block_side(reduction) * larger;
    }

    fn unit_columns(header: *const Header) u32 {
        return divide_up(header.width, 8 * header.across_max);
    }

    fn unit_rows(header: *const Header) u32 {
        return divide_up(header.height, 8 * header.down_max);
    }
};

const Component = struct {
    id: u8 = 0,
    /// How many blocks it has in a unit, across and down.
    across: u32 = 0,
    down: u32 = 0,
    quantization: u8 = 0,
    /// In blocks. The first ones have only what is seen, and the others fill the last unit.
    columns: u32 = 0,
    rows: u32 = 0,
    columns_all: u32 = 0,
    rows_all: u32 = 0,
};

const Color = enum { gray, rgb, ycc, cmyk, ycck, cmyk_inverted, ycck_inverted };

fn divide_up(value: u32, by: u32) u32 {
    return (value + by - 1) / by;
}

pub fn is_likely(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, "\xff\xd8\xff");
}

const Marker = struct {
    code: u8,
    /// Without its length.
    data: []const u8,
};

const Markers = struct {
    bytes: []const u8,
    at: u64,

    fn next(markers: *Markers) Error!Marker {
        const bytes = markers.bytes;
        // Some programs leave other bytes between two markers.
        while (markers.at < bytes.len and bytes[markers.at] != 0xff) markers.at += 1;
        while (markers.at < bytes.len and bytes[markers.at] == 0xff) markers.at += 1;
        if (markers.at >= bytes.len) return error.Damaged;
        const code = bytes[markers.at];
        markers.at += 1;
        switch (code) {
            // They have no data.
            0x00, 0x01, 0xd0...0xd9 => return .{ .code = code, .data = "" },
            else => {},
        }
        if (bytes.len - markers.at < 2) return error.Damaged;
        const length = std.mem.readInt(u16, bytes[markers.at..][0..2], .big);
        if (length < 2 or length > bytes.len - markers.at) return error.Damaged;
        const data = bytes[markers.at + 2 .. markers.at + length];
        markers.at += length;
        return .{ .code = code, .data = data };
    }
};

pub fn read_header(bytes: []const u8) Error!Header {
    if (!is_likely(bytes)) return error.NotJpeg;
    var markers: Markers = .{ .bytes = bytes, .at = 2 };
    var orientation: exif.Orientation = .upright;
    var profile: ?[]const u8 = null;
    var has_jfif = false;
    var adobe: ?u8 = null;
    while (true) {
        const marker = try markers.next();
        const data = marker.data;
        switch (marker.code) {
            0xe0 => has_jfif = has_jfif or std.mem.startsWith(u8, data, "JFIF\x00"),
            0xe1 => if (std.mem.startsWith(u8, data, "Exif\x00\x00")) {
                orientation = exif.orientation_of(data[6..]);
            },
            // Which one it is and how many there are. Only one with large tables is in several, and
            // none of those is read.
            0xe2 => if (std.mem.startsWith(u8, data, "ICC_PROFILE\x00\x01\x01")) {
                profile = data[14..];
            },
            0xee => if (std.mem.startsWith(u8, data, "Adobe") and data.len >= 12) {
                adobe = data[11];
            },
            0xc0, 0xc1, 0xc2 => {
                var header = try read_frame(data);
                header.is_progressive = marker.code == 0xc2;
                header.orientation = orientation;
                header.profile = profile;
                header.color = color_of(&header, has_jfif, adobe);
                return header;
            },
            // Without loss, by differences or with another way of packing. Nobody makes photos so.
            0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf => return error.Unsupported,
            // The picture before its size, or its end.
            0xda, 0xd9 => return error.Damaged,
            else => {},
        }
    }
}

fn read_frame(data: []const u8) Error!Header {
    if (data.len < 6) return error.Damaged;
    if (data[0] != 8) return error.Unsupported;
    const height = std.mem.readInt(u16, data[1..3], .big);
    const width = std.mem.readInt(u16, data[3..5], .big);
    const count = data[5];
    // A height of zero comes after the picture, and no program of today does it.
    if (height == 0) return error.Unsupported;
    if (width == 0) return error.Damaged;
    if (width > side_max or height > side_max) return error.TooLarge;
    if (count != 1 and count != 3 and count != 4) return error.Unsupported;
    if (data.len != 6 + 3 * @as(usize, count)) return error.Damaged;
    var header: Header = .{
        .width = width,
        .height = height,
        .is_progressive = false,
        .orientation = .upright,
        .count = count,
        .components = @splat(.{}),
        .across_max = 1,
        .down_max = 1,
        .color = .gray,
    };
    for (header.components[0..count], 0..) |*component, index| {
        const said = data[6 + 3 * index ..][0..3];
        component.* = .{
            .id = said[0],
            .across = said[1] >> 4,
            .down = said[1] & 15,
            .quantization = said[2],
        };
        for (header.components[0..index]) |other| if (other.id == said[0]) return error.Damaged;
        if (component.across < 1 or component.across > 4) return error.Damaged;
        if (component.down < 1 or component.down > 4) return error.Damaged;
        if (component.quantization > 3) return error.Damaged;
        header.across_max = @max(header.across_max, component.across);
        header.down_max = @max(header.down_max, component.down);
    }
    if (count == 1) {
        // One alone goes block by block, whatever it says.
        header.components[0].across = 1;
        header.components[0].down = 1;
        header.across_max = 1;
        header.down_max = 1;
    }
    for (header.components[0..count]) |*component| {
        const wide = divide_up(header.width * component.across, header.across_max);
        const high = divide_up(header.height * component.down, header.down_max);
        component.columns = divide_up(wide, 8);
        component.rows = divide_up(high, 8);
        component.columns_all = header.unit_columns() * component.across;
        component.rows_all = header.unit_rows() * component.down;
    }
    return header;
}

fn color_of(header: *const Header, has_jfif: bool, adobe: ?u8) Color {
    const ids = [3]u8{
        header.components[0].id, header.components[1].id, header.components[2].id,
    };
    return switch (header.count) {
        1 => .gray,
        // A JFIF is never of red, green and blue, also when a later program added who it is.
        3 => if (has_jfif)
            .ycc
        else if (adobe) |said|
            (if (said == 0) .rgb else .ycc)
        else if (std.mem.eql(u8, &ids, "RGB"))
            .rgb
        else
            .ycc,
        // The programs that say who they are write them the other way around.
        4 => if (adobe) |said|
            (if (said == 2) .ycck_inverted else .cmyk_inverted)
        else
            .cmyk,
        else => unreachable,
    };
}

/// What `decode` needs besides the place of the pixels: how much of each color there is. In a
/// progressive file it is all that was read of each block, because every scan adds something to it,
/// and the colors take its place at the end.
pub fn room_size(header: *const Header, reduction: Reduction) usize {
    var size: usize = @alignOf(i16);
    for (header.components[0..header.count]) |*component| {
        const blocks = @as(usize, component.columns_all) * component.rows_all;
        const side = header.side_of(component, reduction);
        size += if (header.is_progressive)
            lead_size(component) + blocks * 64 * @sizeOf(i16)
        else
            blocks * side * side;
    }
    return size;
}

/// How far what was read of the blocks is after the start of the plane that takes its place. The
/// blocks go one row after another, and one of them is at most 64 pixels and always 128 bytes. So
/// with a row of pixels before them, none is written over before it was used.
fn lead_size(component: *const Component) usize {
    return @as(usize, component.columns_all) * 64;
}

/// `room` holds at least `room_size`.
pub fn decode(
    bytes: []const u8,
    room: []u8,
    target: *const Target,
    reduction: Reduction,
) Error!void {
    const header = try read_header(bytes);
    if (room.len < room_size(&header, reduction)) return error.NoRoom;
    assert(target.width == reduction.of(header.width));
    assert(target.height == reduction.of(header.height));
    var decoder: Decoder = .{
        .header = &header,
        .reduction = reduction,
        .bits = .{ .bytes = bytes, .at = 0 },
    };
    decoder.share(room);
    try decoder.read_all(bytes);
    if (header.is_progressive) try decoder.transform_all();
    decoder.paint(target);
}

const Decoder = struct {
    header: *const Header,
    reduction: Reduction,
    /// How many blocks the scans that follow may still visit.
    visits_left: u64 = 0,
    quantization: [4]?[64]u16 = @splat(null),
    direct: [4]?Codes = @splat(null),
    alternating: [4]?Codes = @splat(null),
    restart_interval: u32 = 0,
    bits: Bits,
    /// The last average of each component. Only what it changes is written.
    averages: [4]i32 = @splat(0),
    /// How many blocks have nothing more in this scan.
    empty_blocks: u32 = 0,
    planes: [4][]u8 = @splat(&.{}),
    coefficients: [4][]i16 = @splat(&.{}),
    /// Which bit of each coefficient is known, to refuse a scan that says it again.
    has_average: [4]bool = @splat(false),

    const Scan = struct {
        /// Which components it has.
        members: [4]u8 = undefined,
        direct: [4]u8 = undefined,
        alternating: [4]u8 = undefined,
        count: u32 = 0,
        first: u32 = 0,
        last: u32 = 63,
        /// The bits that were known before, or zero in the first scan of a coefficient.
        high: u4 = 0,
        low: u4 = 0,
    };

    fn share(decoder: *Decoder, room: []u8) void {
        const header = decoder.header;
        const start = std.mem.alignPointerOffset(room.ptr, @alignOf(i16)).?;
        var rest = room[start..];
        for (0..header.count) |index| {
            const component = &header.components[index];
            const blocks = @as(usize, component.columns_all) * component.rows_all;
            const side = header.side_of(component, decoder.reduction);
            const size = blocks * side * side;
            decoder.visits_left += blocks * visits_max;
            decoder.planes[index] = rest[0..size];
            if (header.is_progressive) {
                assert(side <= 8);
                const words_size = blocks * 64 * @sizeOf(i16);
                const after = rest[lead_size(component)..];
                const words: []align(@alignOf(i16)) u8 = @alignCast(after[0..words_size]);
                decoder.coefficients[index] = std.mem.bytesAsSlice(i16, words);
                @memset(decoder.coefficients[index], 0);
                rest = after[words_size..];
                continue;
            }
            // One that no scan brings is in the middle: no color.
            @memset(decoder.planes[index], 128);
            rest = rest[size..];
        }
    }

    fn read_all(decoder: *Decoder, bytes: []const u8) Error!void {
        var markers: Markers = .{ .bytes = bytes, .at = 2 };
        while (true) {
            // Many files end without saying so. What matters is that every component came.
            const marker = markers.next() catch |failure| {
                if (decoder.is_complete()) return;
                return failure;
            };
            switch (marker.code) {
                0xdb => try decoder.read_quantization(marker.data),
                0xc4 => try decoder.read_codes(marker.data),
                0xdd => {
                    if (marker.data.len != 2) return error.Damaged;
                    decoder.restart_interval = std.mem.readInt(u16, marker.data[0..2], .big);
                },
                0xda => {
                    const scan = try decoder.read_scan(marker.data);
                    decoder.bits = .{ .bytes = bytes, .at = markers.at };
                    try decoder.run(&scan);
                    markers.at = decoder.bits.end();
                },
                0xd9 => return if (decoder.is_complete()) {} else error.Damaged,
                0xcc => return error.Unsupported,
                else => {},
            }
        }
    }

    fn is_complete(decoder: *const Decoder) bool {
        for (decoder.has_average[0..decoder.header.count]) |has| if (!has) return false;
        return true;
    }

    fn read_quantization(decoder: *Decoder, all: []const u8) Error!void {
        var data = all;
        while (data.len > 0) {
            const is_wide = data[0] >> 4 == 1;
            const index = data[0] & 15;
            if (data[0] >> 4 > 1 or index > 3) return error.Damaged;
            const size: usize = if (is_wide) 129 else 65;
            if (data.len < size) return error.Damaged;
            var table: [64]u16 = undefined;
            for (0..64) |at| {
                table[zigzag[at]] = if (is_wide)
                    std.mem.readInt(u16, data[1 + 2 * at ..][0..2], .big)
                else
                    data[1 + at];
            }
            decoder.quantization[index] = table;
            data = data[size..];
        }
    }

    fn read_codes(decoder: *Decoder, all: []const u8) Error!void {
        var data = all;
        while (data.len > 0) {
            if (data.len < 17) return error.Damaged;
            const kind = data[0] >> 4;
            const index = data[0] & 15;
            if (kind > 1 or index > 3) return error.Damaged;
            var count: usize = 0;
            for (data[1..17]) |each| count += each;
            if (count > 256 or data.len < 17 + count) return error.Damaged;
            const codes: Codes = try .init(data[1..17], data[17..][0..count]);
            if (kind == 0) decoder.direct[index] = codes else decoder.alternating[index] = codes;
            data = data[17 + count ..];
        }
    }

    fn read_scan(decoder: *Decoder, data: []const u8) Error!Scan {
        if (data.len < 1) return error.Damaged;
        const header = decoder.header;
        var scan: Scan = .{ .count = data[0] };
        if (scan.count < 1 or scan.count > header.count) return error.Damaged;
        if (data.len != 4 + 2 * scan.count) return error.Damaged;
        var blocks: u32 = 0;
        for (0..scan.count) |index| {
            const id = data[1 + 2 * index];
            const tables = data[2 + 2 * index];
            const member = for (header.components[0..header.count], 0..) |component, at| {
                if (component.id == id) break at;
            } else return error.Damaged;
            for (scan.members[0..index]) |other| if (other == member) return error.Damaged;
            scan.members[index] = @intCast(member);
            scan.direct[index] = tables >> 4;
            scan.alternating[index] = tables & 15;
            if (tables >> 4 > 3 or tables & 15 > 3) return error.Damaged;
            const component = header.components[member];
            blocks += component.across * component.down;
        }
        // As the format says, or a unit could be of any size.
        if (scan.count > 1 and blocks > 10) return error.Damaged;
        const range = data[1 + 2 * scan.count ..][0..3];
        if (header.is_progressive) {
            if (range[0] > range[1] or range[1] > 63) return error.Damaged;
            // The averages go alone, and the rest one component at a time.
            if (range[0] == 0 and range[1] != 0) return error.Damaged;
            if (range[0] > 0 and scan.count != 1) return error.Damaged;
            if (range[2] >> 4 > 13 or range[2] & 15 > 13) return error.Damaged;
            scan.first = range[0];
            scan.last = range[1];
            scan.high = @intCast(range[2] >> 4);
            scan.low = @intCast(range[2] & 15);
            if (scan.high > 0 and scan.high != scan.low + 1) return error.Damaged;
        }
        for (scan.members[0..scan.count], 0..) |member, index| {
            const has_direct = decoder.direct[scan.direct[index]] != null;
            const has_alternating = decoder.alternating[scan.alternating[index]] != null;
            if (scan.first == 0 and scan.high == 0 and !has_direct) return error.Damaged;
            if (scan.last > 0 and !has_alternating) return error.Damaged;
            // The values are only right with the table that there is now.
            if (!header.is_progressive) {
                if (decoder.quantization[header.components[member].quantization] == null) {
                    return error.Damaged;
                }
            }
            if (scan.first == 0) decoder.has_average[member] = true;
        }
        return scan;
    }

    fn run(decoder: *Decoder, scan: *const Scan) Error!void {
        const header = decoder.header;
        decoder.averages = @splat(0);
        decoder.empty_blocks = 0;
        const is_alone = scan.count == 1;
        const only = header.components[scan.members[0]];
        const columns = if (is_alone) only.columns else header.unit_columns();
        const rows = if (is_alone) only.rows else header.unit_rows();
        var blocks: u64 = 0;
        for (scan.members[0..scan.count]) |member| {
            const component = header.components[member];
            blocks += if (is_alone) 1 else component.across * component.down;
        }
        blocks *= @as(u64, columns) * rows;
        if (blocks > decoder.visits_left) return error.TooLarge;
        decoder.visits_left -= blocks;
        var left = decoder.restart_interval;
        for (0..rows) |y| for (0..columns) |x| {
            if (decoder.restart_interval > 0) {
                if (left == 0) {
                    try decoder.bits.restart();
                    decoder.averages = @splat(0);
                    decoder.empty_blocks = 0;
                    left = decoder.restart_interval;
                }
                left -= 1;
            }
            if (is_alone) {
                try decoder.read_block(scan, 0, @intCast(x), @intCast(y));
            } else for (0..scan.count) |index| {
                const component = header.components[scan.members[index]];
                for (0..component.down) |down| for (0..component.across) |across| {
                    const column = x * component.across + across;
                    const row = y * component.down + down;
                    try decoder.read_block(scan, index, @intCast(column), @intCast(row));
                };
            }
            // It gave zeros after the last byte, so that nobody had to look before each bit.
            if (decoder.bits.is_over()) return error.Damaged;
        };
    }

    fn read_block(
        decoder: *Decoder,
        scan: *const Scan,
        index: u64,
        column: u32,
        row: u32,
    ) Error!void {
        const member = scan.members[index];
        const component = decoder.header.components[member];
        const at = @as(usize, row) * component.columns_all + column;
        if (decoder.header.is_progressive) {
            const block = decoder.coefficients[member][at * 64 ..][0..64];
            if (scan.first == 0) {
                if (scan.high == 0) {
                    const average = try decoder.next_average(member, scan.direct[index]);
                    block[0] = @truncate(average << scan.low);
                } else if (decoder.bits.take(1) == 1) {
                    block[0] |= @as(i16, 1) << scan.low;
                }
                return;
            }
            const codes = &decoder.alternating[scan.alternating[index]].?;
            if (scan.high == 0) return decoder.read_first(codes, scan, block);
            return decoder.refine(codes, scan, block);
        }
        var block: [64]i16 = @splat(0);
        block[0] = @truncate(try decoder.next_average(member, scan.direct[index]));
        const codes = &decoder.alternating[scan.alternating[index]].?;
        var place: u32 = 1;
        while (place < 64) {
            const symbol = try codes.read(&decoder.bits);
            const zeros = symbol >> 4;
            const size: u4 = @intCast(symbol & 15);
            if (size == 0) {
                if (zeros != 15) break;
                place += 16;
                continue;
            }
            place += zeros;
            if (place > 63) return error.Damaged;
            block[zigzag[place]] = @intCast(decoder.bits.take_signed(size));
            place += 1;
        }
        decoder.put_block(member, column, row, &block);
    }

    fn next_average(decoder: *Decoder, member: u8, table: u8) Error!i32 {
        const size = try decoder.direct[table].?.read(&decoder.bits);
        if (size > 15) return error.Damaged;
        // Around, because a damaged file may go as far as it wants.
        decoder.averages[member] +%= decoder.bits.take_signed(@intCast(size));
        return decoder.averages[member];
    }

    /// The first bits of some coefficients of a block.
    fn read_first(
        decoder: *Decoder,
        codes: *const Codes,
        scan: *const Scan,
        block: *[64]i16,
    ) Error!void {
        if (decoder.empty_blocks > 0) {
            decoder.empty_blocks -= 1;
            return;
        }
        var place = scan.first;
        while (place <= scan.last) {
            const symbol = try codes.read(&decoder.bits);
            const zeros: u5 = @intCast(symbol >> 4);
            const size: u4 = @intCast(symbol & 15);
            if (size == 0) {
                if (zeros < 15) {
                    decoder.empty_blocks = (@as(u32, 1) << zeros) - 1;
                    decoder.empty_blocks += decoder.bits.take(@intCast(zeros));
                    return;
                }
                place += 16;
                continue;
            }
            place += zeros;
            if (place > scan.last) return error.Damaged;
            const value = decoder.bits.take_signed(size);
            block[zigzag[place]] = @truncate(value << scan.low);
            place += 1;
        }
    }

    /// One more bit of each coefficient that is known, and the first one of some that were zero.
    fn refine(
        decoder: *Decoder,
        codes: *const Codes,
        scan: *const Scan,
        block: *[64]i16,
    ) Error!void {
        const bit = @as(i16, 1) << scan.low;
        var place = scan.first;
        if (decoder.empty_blocks == 0) while (place <= scan.last) {
            const symbol = try codes.read(&decoder.bits);
            var zeros: i32 = symbol >> 4;
            var value: i16 = 0;
            switch (symbol & 15) {
                0 => if (zeros < 15) {
                    decoder.empty_blocks = @as(u32, 1) << @intCast(zeros);
                    decoder.empty_blocks += decoder.bits.take(@intCast(zeros));
                    break;
                },
                1 => value = if (decoder.bits.take(1) == 1) bit else -bit,
                else => return error.Damaged,
            }
            // The known ones on the way are not counted.
            while (place <= scan.last) : (place += 1) {
                const coefficient = &block[zigzag[place]];
                if (coefficient.* != 0) {
                    decoder.refine_one(coefficient, bit);
                    continue;
                }
                if (zeros == 0) {
                    coefficient.* = value;
                    place += 1;
                    break;
                }
                zeros -= 1;
            }
        };
        if (decoder.empty_blocks == 0) return;
        decoder.empty_blocks -= 1;
        // Nearly all of them in the first scans, and there is nothing to look for.
        var known: @Vector(64, i16) = block.*;
        known[0] = 0;
        if (@reduce(.Or, known) == 0) return;
        while (place <= scan.last) : (place += 1) {
            const coefficient = &block[zigzag[place]];
            if (coefficient.* != 0) decoder.refine_one(coefficient, bit);
        }
    }

    fn refine_one(decoder: *Decoder, coefficient: *i16, bit: i16) void {
        if (decoder.bits.take(1) == 0 or coefficient.* & bit != 0) return;
        coefficient.* +%= if (coefficient.* > 0) bit else -bit;
    }

    fn put_block(
        decoder: *Decoder,
        member: u64,
        column: u32,
        row: u32,
        block: *const [64]i16,
    ) void {
        const component = &decoder.header.components[member];
        const side = decoder.header.side_of(component, decoder.reduction);
        const stride = @as(usize, component.columns_all) * side;
        const target = decoder.planes[member][row * side * stride + column * side ..];
        const table = &decoder.quantization[component.quantization].?;
        transform.inverse(block, table, target, stride, side);
    }

    /// Each plane takes the place of its blocks: see `lead_size`.
    fn transform_all(decoder: *Decoder) Error!void {
        for (0..decoder.header.count) |member| {
            const component = decoder.header.components[member];
            if (decoder.quantization[component.quantization] == null) return error.Damaged;
            for (0..component.rows_all) |row| for (0..component.columns_all) |column| {
                const at = row * component.columns_all + column;
                const block = decoder.coefficients[member][at * 64 ..][0..64];
                decoder.put_block(member, @intCast(column), @intCast(row), block);
            };
        }
    }

    /// Every component at the size of the picture, and then its colors.
    fn paint(decoder: *const Decoder, target: *const Target) void {
        const header = decoder.header;
        const width = target.width;
        // A piece of a row at a time, so that nothing as wide as the picture is needed.
        var channels: [4][piece_max]u8 = undefined;
        var piece: [piece_max * 4]u8 = undefined;
        for (0..target.height) |y| {
            var x: u32 = 0;
            while (x < width) : (x += piece_max) {
                const count: u32 = @min(piece_max, width - x);
                for (0..header.count) |index| {
                    decoder.sample(index, x, @intCast(y), channels[index][0..count]);
                }
                convert(header.color, &channels, piece[0 .. count * 4]);
                target.put(x, @intCast(y), piece[0 .. count * 4]);
            }
        }
    }

    /// Between the four closest ones, because a color that was kept every two pixels is in the
    /// middle of both.
    fn sample(
        decoder: *const Decoder,
        index: u64,
        x: u32,
        y: u32,
        out: []u8,
    ) void {
        const header = decoder.header;
        const component = &header.components[index];
        const side = header.side_of(component, decoder.reduction);
        const stride = @as(usize, component.columns_all) * side;
        const plane = decoder.planes[index];
        // One that was reduced less than the picture has that many more for each of its pixels.
        const larger = side / block_side(decoder.reduction);
        const each_across = component.across * larger;
        const each_down = component.down * larger;
        const whole_wide = divide_up(header.width * component.across, header.across_max);
        const whole_high = divide_up(header.height * component.down, header.down_max);
        const wide = divide_up(whole_wide * side, 8);
        const high = divide_up(whole_high * side, 8);
        const upper, const lower, const part = near(y, each_down, header.down_max, high);
        const above = plane[upper * stride ..][0..stride];
        const below = plane[lower * stride ..][0..stride];
        if (each_across == header.across_max) {
            if (part == 0) {
                @memcpy(out, above[x..][0..out.len]);
                return;
            }
            for (out, above[x..][0..out.len], below[x..][0..out.len]) |*result, a, b| {
                result.* = @intCast((a * (256 - part) + b * part + 128) >> 8);
            }
            return;
        }
        if (2 * each_across == header.across_max) {
            // Nearly every photo. Each one is a quarter of the way to a neighbor. A piece starts
            // in an even place.
            const last = wide - 1;
            const first = x / 2;
            const count = divide_up(@intCast(out.len), 2);
            var before = mixed(above, below, first -| 1, part);
            var middle = mixed(above, below, first, part);
            for (0..count) |pair| {
                const after = mixed(above, below, @min(first + pair + 1, last), part);
                out[2 * pair] = @intCast((middle * 3 + before + (1 << 9)) >> 10);
                if (2 * pair + 1 < out.len) {
                    out[2 * pair + 1] = @intCast((middle * 3 + after + (1 << 9)) >> 10);
                }
                before = middle;
                middle = after;
            }
            return;
        }
        for (out, x..) |*result, column| {
            const left, const right, const across =
                near(@intCast(column), each_across, header.across_max, wide);
            const a = above[left] * (256 - part) + below[left] * part;
            const b = above[right] * (256 - part) + below[right] * part;
            result.* = @intCast((a * (256 - across) + b * across + (1 << 15)) >> 16);
        }
    }

    /// Of a color between two rows, in parts of 256.
    inline fn mixed(above: []const u8, below: []const u8, at: usize, part: u32) u32 {
        return above[at] * (256 - part) + below[at] * part;
    }

    /// The two places of `count` around the middle of a pixel, and how far it is from the first
    /// one to the second, in parts of 256.
    fn near(at: u32, each: u32, most: u32, count: u32) struct { u32, u32, u32 } {
        if (each == most) return .{ @min(at, count - 1), @min(at, count - 1), 0 };
        const place = @as(i32, @intCast((2 * at + 1) * each * 128 / most)) - 128;
        const first = @max(0, place);
        const whole: u32 = @intCast(first >> 8);
        return .{ @min(whole, count - 1), @min(whole + 1, count - 1), @intCast(first & 255) };
    }
};

const piece_max = 256;

fn convert(color: Color, channels: *const [4][piece_max]u8, pixels: []u8) void {
    const count = pixels.len / 4;
    var done: usize = 0;
    // Nearly every photo has these colors, so many of its pixels go at once.
    if (color == .ycc) while (done + lanes <= count) : (done += lanes) {
        const rgb = from_ycc(
            channels[0][done..][0..lanes].*,
            channels[1][done..][0..lanes].*,
            channels[2][done..][0..lanes].*,
        );
        const reds: [lanes]u8 = rgb[0];
        const greens: [lanes]u8 = rgb[1];
        const blues: [lanes]u8 = rgb[2];
        const target = pixels[done * 4 ..][0 .. lanes * 4];
        for (reds, greens, blues, 0..) |r, g, b, lane| {
            target[lane * 4 ..][0..4].* = .{ r, g, b, 255 };
        }
    };
    for (done..count) |at| {
        const four = [4]u8{ channels[0][at], channels[1][at], channels[2][at], channels[3][at] };
        const rgb = one_color(color, four);
        pixels[at * 4 ..][0..4].* = .{ rgb[0], rgb[1], rgb[2], 255 };
    }
}

fn one_color(color: Color, four: [4]u8) [3]u8 {
    const a = four[0];
    const b = four[1];
    const c = four[2];
    // How much of the light is left by the black ink.
    const rest = switch (color) {
        .cmyk, .ycck => 255 - four[3],
        else => four[3],
    };
    const mixed: [3]u8 = switch (color) {
        .gray => return .{ a, a, a },
        .rgb => return .{ a, b, c },
        .ycc, .ycck, .ycck_inverted => mixed: {
            const all = from_ycc([1]u8{a} ++ @as([lanes - 1]u8, @splat(0)), @splat(b), @splat(c));
            break :mixed .{ all[0][0], all[1][0], all[2][0] };
        },
        .cmyk, .cmyk_inverted => .{ a, b, c },
    };
    return switch (color) {
        .gray, .rgb => unreachable,
        .ycc => mixed,
        .ycck, .cmyk_inverted => .{
            times(mixed[0], rest), times(mixed[1], rest), times(mixed[2], rest),
        },
        .cmyk, .ycck_inverted => .{
            times(255 - mixed[0], rest),
            times(255 - mixed[1], rest),
            times(255 - mixed[2], rest),
        },
    };
}

fn times(a: u8, b: u8) u8 {
    return @intCast((@as(u32, a) * b + 127) / 255);
}

const lanes = 16;
const Bytes = @Vector(lanes, u8);
const Numbers = @Vector(lanes, i32);

/// The numbers of JFIF, in parts of 65,536.
fn from_ycc(y: Bytes, blue: Bytes, red: Bytes) [3]Bytes {
    const light = @as(Numbers, y) * all_of(1 << 16) + all_of(1 << 15);
    const cb = @as(Numbers, blue) - all_of(128);
    const cr = @as(Numbers, red) - all_of(128);
    return .{
        to_bytes(light + all_of(91_881) * cr),
        to_bytes(light - all_of(22_554) * cb - all_of(46_802) * cr),
        to_bytes(light + all_of(116_130) * cb),
    };
}

fn all_of(value: i32) Numbers {
    return @splat(value);
}

fn to_bytes(sums: Numbers) Bytes {
    const whole = sums >> @as(@Vector(lanes, u5), @splat(16));
    return @intCast(@min(all_of(255), @max(all_of(0), whole)));
}

/// From the place in the file to the place in the block.
const zigzag = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
};

/// The bits of a scan, from the highest one of each byte. A byte 255 comes with a zero after it,
/// and with anything else it is a marker, where the scan ends.
const Bits = struct {
    bytes: []const u8,
    at: u64,
    held: u64 = 0,
    count: u32 = 0,
    /// How many of the held ones were made up because there were no more.
    missing: u32 = 0,

    fn fill(bits: *Bits) void {
        while (bits.count <= 56) {
            var byte: u8 = 0;
            const has_byte = bits.at < bits.bytes.len and (bits.bytes[bits.at] != 0xff or
                (bits.at + 1 < bits.bytes.len and bits.bytes[bits.at + 1] == 0));
            if (has_byte) {
                byte = bits.bytes[bits.at];
                bits.at += if (byte == 0xff) 2 else 1;
            } else bits.missing += 8;
            bits.held |= @as(u64, byte) << @intCast(56 - bits.count);
            bits.count += 8;
        }
    }

    /// Whether somebody took bits that were not there.
    fn is_over(bits: *const Bits) bool {
        return bits.missing > bits.count;
    }

    fn take(bits: *Bits, size: u5) u32 {
        if (size == 0) return 0;
        if (bits.count < size) bits.fill();
        const value: u32 = @intCast(bits.held >> @intCast(@as(u7, 64) - size));
        bits.drop(size);
        return value;
    }

    fn drop(bits: *Bits, size: u5) void {
        bits.held <<= size;
        bits.count -= size;
    }

    /// The first half of the numbers of this size are the negative ones.
    fn take_signed(bits: *Bits, size: u4) i32 {
        if (size == 0) return 0;
        const value: i32 = @intCast(bits.take(size));
        const half = @as(i32, 1) << (size - 1);
        return if (value < half) value - 2 * half + 1 else value;
    }

    /// After a restart marker, which has to be here.
    fn restart(bits: *Bits) Error!void {
        if (bits.is_over()) return error.Damaged;
        const at = bits.end();
        if (at + 2 > bits.bytes.len or bits.bytes[at] != 0xff) return error.Damaged;
        if (bits.bytes[at + 1] & 0xf8 != 0xd0) return error.Damaged;
        bits.* = .{ .bytes = bits.bytes, .at = at + 2 };
    }

    /// Where the next marker may be. The bytes that were held and not used are only what fills the
    /// last one, or a file that says more than its picture has.
    fn end(bits: *const Bits) usize {
        var at = bits.at;
        while (at + 1 < bits.bytes.len) : (at += 1) {
            const next = bits.bytes[at + 1];
            if (bits.bytes[at] == 0xff and next != 0 and next != 0xff) break;
        }
        return at;
    }
};

/// The shorter ones are found at once, and the others bit by bit.
const Codes = struct {
    /// The symbol and the size of the code that starts with these bits, or zero.
    quick: [1 << quick_size]u16,
    symbols: [256]u8,
    /// Of each size: the first code that is larger than all of its codes, and what to add to one to
    /// have the place of its symbol.
    limits: [17]u32,
    offsets: [17]i32,

    const quick_size = 9;

    fn init(counts: *const [16]u8, symbols: []const u8) Error!Codes {
        var codes: Codes = .{
            .quick = @splat(0),
            .symbols = @splat(0),
            .limits = @splat(0),
            .offsets = @splat(0),
        };
        @memcpy(codes.symbols[0..symbols.len], symbols);
        var code: u32 = 0;
        var place: u32 = 0;
        for (counts, 1..) |count, size| {
            codes.offsets[size] = @as(i32, @intCast(place)) - @as(i32, @intCast(code));
            if (code + count > @as(u32, 1) << @intCast(size)) return error.Damaged;
            for (0..count) |_| {
                if (size <= quick_size) {
                    const shift: u5 = @intCast(quick_size - size);
                    const value = @as(u16, @intCast(size)) << 8 | codes.symbols[place];
                    @memset(codes.quick[code << shift ..][0 .. @as(u32, 1) << shift], value);
                }
                code += 1;
                place += 1;
            }
            codes.limits[size] = code;
            code <<= 1;
        }
        return codes;
    }

    fn read(codes: *const Codes, bits: *Bits) Error!u8 {
        if (bits.count < 16) bits.fill();
        const found = codes.quick[@intCast(bits.held >> (64 - quick_size))];
        if (found != 0) {
            bits.drop(@intCast(found >> 8));
            return @truncate(found);
        }
        for (quick_size + 1..17) |size| {
            const code: u32 = @intCast(bits.held >> @intCast(64 - size));
            if (code >= codes.limits[size]) continue;
            const place = @as(i32, @intCast(code)) + codes.offsets[size];
            if (place < 0 or place > 255) return error.Damaged;
            bits.drop(@intCast(size));
            return codes.symbols[@intCast(place)];
        }
        return error.Damaged;
    }
};

test "jpeg: scans that go over every block again and again are refused, and not for being many" {
    // A gray one of 64 by 64, which are 64 blocks, where every scan says that nothing changes.
    const ones: [64]u8 = @splat(1);
    const zeros: [15]u8 = @splat(0);
    const start = "\xff\xd8" ++
        "\xff\xdb\x00\x43\x00" ++ ones ++
        "\xff\xc2\x00\x0b\x08\x00\x40\x00\x40\x01\x01\x11\x00" ++
        // One code of a single bit for each table: no change, and the end of 64 blocks.
        "\xff\xc4\x00\x14\x00\x01" ++ zeros ++ "\x00" ++
        "\xff\xc4\x00\x14\x10\x01" ++ zeros ++ "\x60" ++
        "\xff\xda\x00\x08\x01\x01\x00\x00\x00\x00" ++ "\x00\x00\x00\x00\x00\x00\x00\x00";
    // A zero, six zeros for the length of the run, and what is left of the byte.
    const again = "\xff\xda\x00\x08\x01\x01\x00\x01\x3f\x00" ++ "\x01";
    var room: [64 * 64 * 3 + 2]u8 = undefined;
    var pixels: [64 * 64 * 4]u8 = undefined;
    const target: Target = .{ .pixels = &pixels, .width = 64, .height = 64 };
    var file: [2_048]u8 = undefined;
    for ([_]u32{ 0, 9, visits_max - 1, visits_max, 100 }) |scans| {
        @memcpy(file[0..start.len], start);
        var size: usize = start.len;
        for (0..scans) |_| {
            @memcpy(file[size..][0..again.len], again);
            size += again.len;
        }
        file[size..][0..2].* = "\xff\xd9".*;
        const result = decode(file[0 .. size + 2], &room, &target, .none);
        // The averages were the first visit.
        if (scans < visits_max) {
            try result;
            try std.testing.expectEqual(128, pixels[0]);
        } else try std.testing.expectError(error.TooLarge, result);
    }
}
