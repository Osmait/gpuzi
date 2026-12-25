//! Reads BMP files, and the pictures without a file header that an icon has inside.

const std = @import("std");
const stdx = @import("stdx");
const photo_target = @import("photo_target.zig");
const samples = @import("samples.zig");
const assert = stdx.assert;

const side_max = @import("png.zig").side_max;
const file_header_size = 14;

pub const Error = error{ NotBmp, Damaged, TooLarge, Unsupported };

pub const Header = struct {
    width: u32,
    height: u32,
    /// Most of them have their last row first.
    is_from_top: bool,
    bits: u8,
    coding: enum { none, runs },
    /// Which bits of a pixel of 16 or 32 are red, green, blue and alpha.
    masks: [4]u32,
    /// Blue, green and red of each one, and one byte more in most files.
    colors: []const u8,
    color_size: u8,
    data: []const u8,
    /// Its rows are followed by a bit for each pixel, which says where it is clear.
    is_icon: bool,
};

pub fn is_likely(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, "BM");
}

pub fn read_header(bytes: []const u8) Error!Header {
    if (!is_likely(bytes)) return error.NotBmp;
    if (bytes.len < file_header_size) return error.Damaged;
    const start = std.mem.readInt(u32, bytes[10..14], .little);
    if (start < file_header_size) return error.Damaged;
    return read_info(bytes[file_header_size..], start - file_header_size, false);
}

/// Of the picture of an icon, which is twice as tall as what is seen.
pub fn read_icon(bytes: []const u8) Error!Header {
    return read_info(bytes, null, true);
}

/// `data_start` is null when the pixels come right after the colors.
fn read_info(info: []const u8, data_start: ?u32, is_icon: bool) Error!Header {
    if (info.len < 12) return error.Damaged;
    const size = std.mem.readInt(u32, info[0..4], .little);
    var header: Header = .{
        .width = undefined,
        .height = undefined,
        .is_from_top = false,
        .bits = undefined,
        .coding = .none,
        .masks = @splat(0),
        .colors = &.{},
        .color_size = 4,
        .data = undefined,
        .is_icon = is_icon,
    };
    if (size == 12) {
        // The oldest one.
        header.width = std.mem.readInt(u16, info[4..6], .little);
        header.height = std.mem.readInt(u16, info[6..8], .little);
        header.bits = try bits_of(std.mem.readInt(u16, info[10..12], .little));
        header.color_size = 3;
        header.masks = usual_masks(header.bits, is_icon);
        try take_colors(&header, info, size, 0, data_start);
    } else {
        if (size < 40 or size > info.len) return error.Damaged;
        const width = std.mem.readInt(i32, info[4..8], .little);
        const height = std.mem.readInt(i32, info[8..12], .little);
        if (width <= 0) return error.Damaged;
        header.width = @intCast(width);
        header.height = @abs(height);
        header.is_from_top = height < 0;
        header.bits = try bits_of(std.mem.readInt(u16, info[14..16], .little));
        const masks_size = try read_coding(&header, info, size);
        const used = std.mem.readInt(u32, info[32..36], .little);
        try take_colors(&header, info, @as(u64, size) + masks_size, used, data_start);
    }
    if (is_icon) header.height /= 2;
    if (header.width == 0 or header.height == 0) return error.Damaged;
    if (header.width > side_max or header.height > side_max) return error.TooLarge;
    if (header.coding == .none and header.data.len < rows_size(&header)) return error.Damaged;
    return header;
}

fn bits_of(said: u16) Error!u8 {
    return switch (said) {
        1, 2, 4, 8, 16, 24, 32 => @intCast(said),
        // The picture is a JPEG or a PNG file, which only printers got.
        0 => error.Unsupported,
        else => error.Damaged,
    };
}

fn usual_masks(bits: u8, has_alpha: bool) [4]u32 {
    if (bits == 16) return .{ 0x7c00, 0x03e0, 0x001f, 0 };
    // In a file nobody says what the fourth byte is, and many programs leave it as it was.
    return .{ 0xff_0000, 0xff00, 0xff, if (has_alpha) 0xff00_0000 else 0 };
}

/// Returns how much the masks take after the header.
fn read_coding(header: *Header, info: []const u8, size: u32) Error!u32 {
    header.masks = usual_masks(header.bits, header.is_icon);
    switch (std.mem.readInt(u32, info[16..20], .little)) {
        0 => return 0,
        1, 2 => |coding| {
            if (header.bits != @as(u8, if (coding == 1) 8 else 4)) return error.Damaged;
            // An icon is never like this.
            if (header.is_icon) return error.Unsupported;
            header.coding = .runs;
            return 0;
        },
        3, 6 => |coding| {
            // The same number is something else in the files of OS/2.
            if (size == 64) return error.Unsupported;
            if (header.bits != 16 and header.bits != 32) return error.Damaged;
            // Newer headers have them inside, at the same place.
            const inside: u32 = if (size >= 56) 4 else if (size >= 52) 3 else 0;
            const count: u32 = if (inside > 0) inside else if (coding == 6) 4 else 3;
            if (info.len < 40 + count * 4) return error.Damaged;
            header.masks[3] = 0;
            for (header.masks[0..count], 0..) |*mask, index| {
                mask.* = std.mem.readInt(u32, info[40 + index * 4 ..][0..4], .little);
                if (mask.* != 0 and !is_one_piece(mask.*)) return error.Damaged;
            }
            return if (inside > 0) 0 else count * 4;
        },
        else => return error.Unsupported,
    }
}

fn is_one_piece(mask: u32) bool {
    const low = @as(u64, mask >> @intCast(@ctz(mask)));
    return low & (low + 1) == 0;
}

fn take_colors(
    header: *Header,
    info: []const u8,
    start: u64,
    used: u32,
    data_start: ?u32,
) Error!void {
    const has_colors = header.bits <= 8;
    const most = if (has_colors) @as(u32, 1) << @intCast(header.bits) else 0;
    const count: u64 = if (used > 0) used else most;
    const end = start + count * header.color_size;
    const data = data_start orelse end;
    if (start > info.len or data > info.len) return error.Damaged;
    header.data = info[@intCast(data)..];
    if (!has_colors) return;
    // Some files have fewer than they say.
    const last = @min(end, start + @as(u64, most) * header.color_size, @max(data, start));
    header.colors = info[@intCast(start)..@intCast(last)];
}

/// Each row ends where four bytes do.
fn row_size(width: u32, bits: u8) usize {
    return (@as(usize, width) * bits + 31) / 32 * 4;
}

/// Some files do not fill the last one.
fn rows_size(header: *const Header) usize {
    const last = (@as(usize, header.width) * header.bits + 7) / 8;
    const size = row_size(header.width, header.bits);
    return if (header.is_icon) size * header.height else size * (header.height - 1) + last;
}

const Palette = [256][4]u8;

/// One that nobody said is black.
fn palette_of(header: *const Header) Palette {
    var palette: Palette = @splat(.{ 0, 0, 0, 255 });
    for (palette[0 .. header.colors.len / header.color_size], 0..) |*color, index| {
        const of = header.colors[index * header.color_size ..][0..3];
        color.* = .{ of[2], of[1], of[0], 255 };
    }
    return palette;
}

/// `target` measures as the header.
pub fn decode(header: *const Header, target: *const photo_target.Target) Error!void {
    assert(target.width == header.width and target.height == header.height);
    const palette = palette_of(header);
    if (header.coding == .runs) return read_runs(header, target, &palette);
    const icon_mask = if (header.is_icon) try mask_of(header) else null;
    const size = row_size(header.width, header.bits);
    for (0..header.height) |index| {
        const y = row_seen(header, @intCast(index));
        try target.put_line(0, y, header.width, &Line{
            .header = header,
            .bytes = header.data[index * size ..],
            .palette = &palette,
            .mask = if (icon_mask) |mask| mask[index * row_size(header.width, 1) ..] else null,
        });
    }
}

fn row_seen(header: *const Header, index: u32) u32 {
    return if (header.is_from_top) index else header.height - 1 - index;
}

/// Null when the picture has its own alpha, which says it better.
fn mask_of(header: *const Header) Error!?[]const u8 {
    const colors_size = rows_size(header);
    if (header.bits == 32 and header.masks[3] != 0) {
        const pixels = std.mem.bytesAsSlice([4]u8, header.data[0..colors_size]);
        for (pixels) |pixel| {
            if (std.mem.readInt(u32, &pixel, .little) & header.masks[3] != 0) return null;
        }
    }
    const mask = header.data[colors_size..];
    if (mask.len < row_size(header.width, 1) * header.height) return error.Damaged;
    return mask;
}

const Line = struct {
    header: *const Header,
    bytes: []const u8,
    palette: *const Palette,
    /// Of an icon: a bit for each pixel that is clear.
    mask: ?[]const u8 = null,

    pub fn fill(line: *const Line, start: usize, piece: [][4]u8) error{Damaged}!void {
        if (!fill_usual(line.header, line.bytes, start, piece)) for (piece, start..) |*pixel, x| {
            pixel.* = pixel_of(line.header, line.bytes, x, line.palette);
        };
        if (line.mask) |mask| for (piece, start..) |*pixel, x| {
            pixel[3] = if (samples.packed_at(mask, x, 1) == 1) 0 else 255;
        };
    }
};

/// One color for all of them.
const Plain = struct {
    color: [4]u8,

    pub fn fill(plain: Plain, _: usize, piece: [][4]u8) error{Damaged}!void {
        @memset(piece, plain.color);
    }
};

/// When it has 32 bits as nearly every program writes them: blue, green, red, and an alpha or
/// nothing. False for any other, and then nothing was done.
fn fill_usual(header: *const Header, line: []const u8, start: usize, piece: [][4]u8) bool {
    const has_alpha = header.masks[3] != 0;
    if (header.bits != 32) return false;
    if (!std.mem.eql(u32, &header.masks, &usual_masks(32, has_alpha))) return false;
    const opaque_alpha: u8 = if (has_alpha) 0 else 255;
    for (piece, 0..) |*pixel, index| {
        const of = line[(start + index) * 4 ..][0..4];
        pixel.* = .{ of[2], of[1], of[0], of[3] | opaque_alpha };
    }
    return true;
}

fn pixel_of(header: *const Header, line: []const u8, x: usize, palette: *const Palette) [4]u8 {
    switch (header.bits) {
        16 => return of_masks(std.mem.readInt(u16, line[x * 2 ..][0..2], .little), header.masks),
        24 => return .{ line[x * 3 + 2], line[x * 3 + 1], line[x * 3], 255 },
        32 => return of_masks(std.mem.readInt(u32, line[x * 4 ..][0..4], .little), header.masks),
        else => return palette[samples.packed_at(line, x, header.bits)],
    }
}

fn of_masks(value: u32, masks: [4]u32) [4]u8 {
    var pixel: [4]u8 = .{ 0, 0, 0, 255 };
    for (&pixel, masks) |*channel, mask| {
        if (mask == 0) continue;
        const shift: u5 = @intCast(@ctz(mask));
        channel.* = samples.scaled((value & mask) >> shift, mask >> shift);
    }
    return pixel;
}

/// Pairs of a count and a color. A count of zero says something else: a new row, the end, a jump,
/// or colors one by one.
fn read_runs(
    header: *const Header,
    target: *const photo_target.Target,
    palette: *const Palette,
) Error!void {
    var painter: Painter = .{ .header = header, .target = target, .palette = palette };
    try painter.clear();
    const data = header.data;
    var at: usize = 0;
    while (painter.row < header.height) {
        if (data.len - at < 2) break;
        const count = data[at];
        const value = data[at + 1];
        at += 2;
        if (count > 0) {
            painter.put(&.{value}, count);
            continue;
        }
        switch (value) {
            0 => {
                painter.x = 0;
                painter.row += 1;
            },
            1 => return,
            2 => {
                if (data.len - at < 2) return error.Damaged;
                painter.pass(data[at]);
                painter.row += data[at + 1];
                at += 2;
            },
            else => {
                const size = (@as(usize, value) * header.bits + 7) / 8;
                if (data.len - at < size) return error.Damaged;
                painter.put(data[at..][0..size], value);
                // It ends where two bytes do.
                at = @min(data.len, at + size + size % 2);
            },
        }
    }
    // Some files leave out the end after the last pixel.
    const is_done = painter.row >= header.height or
        (painter.row + 1 == header.height and painter.x == header.width);
    if (!is_done) return error.Damaged;
}

const Painter = struct {
    header: *const Header,
    target: *const photo_target.Target,
    palette: *const Palette,
    /// Never more than the width.
    x: u32 = 0,
    row: u32 = 0,

    /// What is jumped over has the first color.
    fn clear(painter: *const Painter) Error!void {
        const plain: Plain = .{ .color = painter.palette[0] };
        for (0..painter.header.height) |y| {
            try painter.target.put_line(0, @intCast(y), painter.header.width, plain);
        }
    }

    /// No further than the end of the row, which a file may never say.
    fn pass(painter: *Painter, count: u8) void {
        painter.x = @min(painter.x + count, painter.header.width);
    }

    /// The colors of `line` again and again. What goes out of its row is not seen.
    fn put(painter: *Painter, line: []const u8, count: u8) void {
        const header = painter.header;
        const seen = @min(count, header.width - painter.x);
        if (seen == 0) return;
        const in_line = line.len * 8 / header.bits;
        var piece: [255][4]u8 = undefined;
        for (piece[0..seen], 0..) |*pixel, index| {
            pixel.* = painter.palette[samples.packed_at(line, index % in_line, header.bits)];
        }
        const y = row_seen(header, painter.row);
        painter.target.put(painter.x, y, std.mem.sliceAsBytes(piece[0..seen]));
        painter.pass(count);
    }
};

test "bmp: the bits of a mask have to be together" {
    for ([_]u32{ 1, 0x7c00, 0xff00_0000, 0xffff_ffff }) |mask| {
        try std.testing.expect(is_one_piece(mask));
    }
    for ([_]u32{ 5, 0x8000_0001 }) |mask| try std.testing.expect(!is_one_piece(mask));
}

test "bmp: a row of the usual kind is what each of its pixels is" {
    var prng: stdx.Prng = .init(244);
    var line: [4 * 100]u8 = undefined;
    for (&line) |*byte| byte.* = @truncate(prng.next());
    const palette: Palette = @splat(.{ 1, 2, 3, 255 });
    for ([_]struct { [4]u32, bool }{
        .{ .{ 0xff_0000, 0xff00, 0xff, 0 }, true },
        .{ .{ 0xff_0000, 0xff00, 0xff, 0xff00_0000 }, true },
        .{ .{ 0xff, 0xff00, 0xff_0000, 0 }, false },
        .{ .{ 0xff_0000, 0xff00, 0xff, 0x7f00_0000 }, false },
        .{ .{ 0x3ff0_0000, 0xf_fc00, 0x3ff, 0 }, false },
    }) |case| {
        var header = test_runs(&.{});
        header.bits, header.masks = .{ 32, case[0] };
        for ([_]usize{ 0, 9 }) |start| {
            var piece: [64][4]u8 = undefined;
            try std.testing.expectEqual(case[1], fill_usual(&header, &line, start, &piece));
            const row: Line = .{ .header = &header, .bytes = &line, .palette = &palette };
            try row.fill(start, &piece);
            for (piece, start..) |found, x| {
                try std.testing.expectEqual(pixel_of(&header, &line, x, &palette), found);
            }
        }
    }
}

/// Three pixels in one row, of two colors.
fn test_runs(data: []const u8) Header {
    return .{
        .width = 3,
        .height = 1,
        .is_from_top = true,
        .bits = 8,
        .coding = .runs,
        .masks = @splat(0),
        .colors = &.{ 1, 2, 3, 0, 4, 5, 6, 0 },
        .color_size = 4,
        .data = data,
        .is_icon = false,
    };
}

test "bmp: a row that never ends goes no further than its last pixel" {
    var pixels: [12]u8 = undefined;
    const target: photo_target.Target = .{ .pixels = &pixels, .width = 3, .height = 1 };
    const header = test_runs(&.{});
    const palette = palette_of(&header);
    var painter: Painter = .{ .header = &header, .target = &target, .palette = &palette };
    try painter.clear();
    painter.pass(1);
    // Seventeen million of these are a file of 34 MB, and more than fits in 32 bits.
    for (0..3) |_| {
        painter.put(&.{1}, 255);
        try std.testing.expectEqual(3, painter.x);
        painter.pass(255);
        try std.testing.expectEqual(3, painter.x);
    }
    const first = [4]u8{ 3, 2, 1, 255 };
    const second = [4]u8{ 6, 5, 4, 255 };
    try std.testing.expectEqualSlices(u8, &(first ++ second ++ second), &pixels);
    // The same from a file: a jump, and then more pixels than the row has, one by one.
    @memset(&pixels, 0);
    const some = test_runs(&.{ 0, 2, 1, 0, 0, 4, 1, 1, 0, 0, 0, 2, 255, 0, 9, 0, 0, 1 });
    try decode(&some, &target);
    try std.testing.expectEqualSlices(u8, &(first ++ second ++ second), &pixels);
}
