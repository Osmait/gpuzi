//! Reads GIF files, still ones and moving ones, frame by frame into one picture.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

const side_max = @import("png.zig").side_max;

pub const Error = error{ NotGif, Damaged, TooLarge };

pub const Header = struct {
    width: u32,
    height: u32,
    /// How many times it is seen. Zero is for ever.
    times: u32 = 1,
    /// Where its first frame is.
    start: u64,
    /// Three bytes for each one. Empty when each frame brings its own.
    colors: []const u8,
};

/// What becomes of a frame before the next one.
pub const After = enum { stays, is_cleared, goes_back };

pub const Frame = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    milliseconds: u32,
    after: After,
    is_interlaced: bool,
    colors: []const u8,
    /// Which color is not painted.
    clear: ?u8,
    code_size: u5,
    data: Blocks,
};

pub fn is_likely(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, "GIF87a") or std.mem.startsWith(u8, bytes, "GIF89a");
}

pub fn read_header(bytes: []const u8) Error!Header {
    if (!is_likely(bytes)) return error.NotGif;
    if (bytes.len < 13) return error.Damaged;
    var header: Header = .{
        .width = std.mem.readInt(u16, bytes[6..8], .little),
        .height = std.mem.readInt(u16, bytes[8..10], .little),
        .start = 13,
        .colors = &.{},
    };
    header.colors = try take_colors(bytes, &header.start, bytes[10]);
    // How many times it is seen comes before the first frame, among other things.
    var at = header.start;
    while (at < bytes.len and bytes[at] == '!') {
        if (try read_times(bytes[at..])) |times| header.times = times;
        at = try after_extension(bytes, at);
    }
    if (header.width == 0 or header.height == 0) try take_size(&header, bytes[at..]);
    if (header.width > side_max or header.height > side_max) return error.TooLarge;
    return header;
}

/// Some programs write no size for the canvas. Then it is as large as its first frame needs.
fn take_size(header: *Header, frame: []const u8) Error!void {
    if (frame.len < 9 or frame[0] != ',') return error.Damaged;
    const width = std.mem.readInt(u16, frame[5..7], .little);
    const height = std.mem.readInt(u16, frame[7..9], .little);
    if (width == 0 or height == 0) return error.Damaged;
    if (header.width == 0) {
        header.width = @as(u32, std.mem.readInt(u16, frame[1..3], .little)) + width;
    }
    if (header.height == 0) {
        header.height = @as(u32, std.mem.readInt(u16, frame[3..5], .little)) + height;
    }
}

fn take_colors(bytes: []const u8, at: *u64, flags: u8) Error![]const u8 {
    if (flags & 0x80 == 0) return &.{};
    const size = @as(usize, 3) << @intCast((flags & 7) + 1);
    if (size > bytes.len - at.*) return error.Damaged;
    defer at.* += size;
    return bytes[at.*..][0..size];
}

/// The way of saying it that one browser made up, and all of them follow.
fn read_times(extension: []const u8) Error!?u32 {
    const start = "!\xff\x0bNETSCAPE2.0\x03\x01";
    if (!std.mem.startsWith(u8, extension, start)) return null;
    if (extension.len < start.len + 2) return error.Damaged;
    const said = std.mem.readInt(u16, extension[start.len..][0..2], .little);
    // It says how many times it is seen again.
    return if (said == 0) 0 else @as(u32, said) + 1;
}

fn after_extension(bytes: []const u8, at: usize) Error!usize {
    if (bytes.len - at < 2) return error.Damaged;
    var blocks: Blocks = .{ .bytes = bytes, .at = at + 2 };
    while (try blocks.next()) |_| {}
    return blocks.at;
}

/// Data comes in pieces of 255 bytes or less, until one that is empty.
const Blocks = struct {
    bytes: []const u8,
    at: u64,

    fn next(blocks: *Blocks) Error!?[]const u8 {
        if (blocks.at >= blocks.bytes.len) return error.Damaged;
        const size = blocks.bytes[blocks.at];
        blocks.at += 1;
        if (size == 0) return null;
        if (size > blocks.bytes.len - blocks.at) return error.Damaged;
        defer blocks.at += size;
        return blocks.bytes[blocks.at..][0..size];
    }
};

/// The one at `at`, which moves after it. Null after the last one.
pub fn next_frame(bytes: []const u8, at: *u64, header: *const Header) Error!?Frame {
    var after: After = .stays;
    var clear: ?u8 = null;
    var milliseconds: u32 = 0;
    while (at.* < bytes.len) {
        switch (bytes[at.*]) {
            '!' => {
                const extension = bytes[at.*..];
                at.* = try after_extension(bytes, at.*);
                if (extension[1] != 0xf9 or extension[2] < 4 or extension.len < 8) continue;
                const flags = extension[3];
                after = switch (flags >> 2 & 7) {
                    2 => .is_cleared,
                    3 => .goes_back,
                    else => .stays,
                };
                milliseconds = std.mem.readInt(u16, extension[4..6], .little) * @as(u32, 10);
                clear = if (flags & 1 != 0) extension[6] else null;
            },
            ',' => {
                const start = bytes[at.*..];
                if (start.len < 11) return error.Damaged;
                at.* += 10;
                var frame: Frame = .{
                    .x = std.mem.readInt(u16, start[1..3], .little),
                    .y = std.mem.readInt(u16, start[3..5], .little),
                    .width = std.mem.readInt(u16, start[5..7], .little),
                    .height = std.mem.readInt(u16, start[7..9], .little),
                    .milliseconds = milliseconds,
                    .after = after,
                    .is_interlaced = start[9] & 0x40 != 0,
                    .colors = undefined,
                    .clear = clear,
                    .code_size = undefined,
                    .data = undefined,
                };
                const seen = @as(u64, header.width) * header.height;
                const all = @as(u64, frame.width) * frame.height;
                if (all > 4 * seen + pixels_out_max) return error.Damaged;
                const own = try take_colors(bytes, at, start[9]);
                frame.colors = if (own.len > 0) own else header.colors;
                if (at.* >= bytes.len) return error.Damaged;
                const size = bytes[at.*];
                if (size < 1 or size > 8) return error.Damaged;
                at.* += 1;
                frame.code_size = @intCast(size);
                frame.data = .{ .bytes = bytes, .at = at.* };
                var data = frame.data;
                while (try data.next()) |_| {}
                at.* = data.at;
                return frame;
            },
            // Its end. What comes after it is of nobody.
            ';' => return null,
            else => return error.Damaged,
        }
    }
    // Many files end without saying so.
    return null;
}

const codes_max = 4_096;
/// A frame may go out of the canvas, as in some real files. But each of its pixels takes time, also
/// those that nobody sees.
const pixels_out_max = 1 << 16;

/// Over the canvas, which has the size of the header: red, green, blue and alpha. A damaged frame
/// may leave a part of it there. Whoever wants all of it or nothing asks `check` before.
pub fn paint(frame: *const Frame, header: *const Header, canvas: []u8) Error!void {
    assert(canvas.len == @as(usize, header.width) * header.height * 4);
    var painter: Painter = .init(frame, header, canvas);
    try read_codes(frame, &painter);
}

/// Whether `paint` will come to its end. It takes less time, because it goes code by code and not
/// pixel by pixel.
pub fn check(frame: *const Frame) Error!void {
    try read_codes(frame, null);
}

fn read_codes(frame: *const Frame, painter: ?*Painter) Error!void {
    const count = @as(usize, frame.width) * frame.height;
    var done: u64 = 0;
    // Each code is another one and a byte after it, and it remembers its first byte.
    var before: [codes_max]u16 = undefined;
    var bytes: [codes_max]u8 = undefined;
    var firsts: [codes_max]u8 = undefined;
    var lengths: [codes_max]u16 = undefined;
    const clear = @as(u16, 1) << @intCast(frame.code_size);
    for (0..clear) |code| {
        bytes[code] = @intCast(code);
        firsts[code] = @intCast(code);
        lengths[code] = 1;
    }
    var bits: Bits = .{ .blocks = frame.data };
    var next = clear + 2;
    var size = frame.code_size + 1;
    var last: ?u16 = null;
    var row: [codes_max]u8 = undefined;
    while (done < count) {
        const code = try bits.take(size) orelse return error.Damaged;
        if (code == clear) {
            next = clear + 2;
            size = frame.code_size + 1;
            last = null;
            continue;
        }
        if (code == clear + 1) return error.Damaged;
        const old = last orelse {
            if (code >= clear) return error.Damaged;
            if (painter) |one| one.put(&.{@intCast(code)});
            done += 1;
            last = code;
            continue;
        };
        // The one that is about to be made is allowed: it starts and ends with the same byte.
        if (code > next or (code == next and next == codes_max)) return error.Damaged;
        if (next < codes_max) {
            before[next] = old;
            firsts[next] = firsts[old];
            bytes[next] = if (code == next) firsts[old] else firsts[code];
            lengths[next] = lengths[old] + 1;
            next += 1;
            if (next == @as(u16, 1) << @intCast(size) and size < 12) size += 1;
        }
        const length = lengths[code];
        done += length;
        last = code;
        const one = painter orelse continue;
        var from = code;
        var place = length;
        while (place > 0) {
            place -= 1;
            row[place] = bytes[from];
            if (place > 0) from = before[from];
        }
        one.put(row[0..length]);
    }
}

const Bits = struct {
    blocks: Blocks,
    piece: []const u8 = &.{},
    held: u32 = 0,
    count: u5 = 0,

    fn take(bits: *Bits, size: u5) Error!?u16 {
        while (bits.count < size) {
            while (bits.piece.len == 0) bits.piece = try bits.blocks.next() orelse return null;
            bits.held |= @as(u32, bits.piece[0]) << bits.count;
            bits.piece = bits.piece[1..];
            bits.count += 8;
        }
        const value: u16 = @intCast(bits.held & ((@as(u32, 1) << size) - 1));
        bits.held >>= size;
        bits.count -= size;
        return value;
    }
};

const Painter = struct {
    frame: *const Frame,
    header: *const Header,
    canvas: []u8,
    /// Its colors as they are painted. One that nobody said is black.
    palette: [256][4]u8 = @splat(.{ 0, 0, 0, 255 }),
    done: u64 = 0,
    x: u32 = 0,
    y: u32 = 0,
    /// Of one whose rows come in four passes.
    pass: u2 = 0,

    fn init(frame: *const Frame, header: *const Header, canvas: []u8) Painter {
        var painter: Painter = .{ .frame = frame, .header = header, .canvas = canvas };
        for (painter.palette[0 .. frame.colors.len / 3], 0..) |*color, index| {
            color[0..3].* = frame.colors[index * 3 ..][0..3].*;
        }
        return painter;
    }

    /// The next ones, as much of a row at once as there is of it.
    fn put(painter: *Painter, colors: []const u8) void {
        const frame = painter.frame;
        const left = @as(usize, frame.width) * frame.height - painter.done;
        var rest = colors[0..@min(colors.len, left)];
        painter.done += rest.len;
        while (rest.len > 0) {
            const run = rest[0..@min(rest.len, frame.width - painter.x)];
            rest = rest[run.len..];
            painter.put_run(run);
            painter.x += @intCast(run.len);
            if (painter.x < frame.width) return;
            painter.x = 0;
            painter.next_row();
        }
    }

    /// Of one row. What is out of the canvas is not seen.
    fn put_run(painter: *Painter, run: []const u8) void {
        const width = painter.header.width;
        const x = painter.frame.x + painter.x;
        const y = painter.frame.y + painter.y;
        if (x >= width or y >= painter.header.height) return;
        const seen = run[0..@min(run.len, width - x)];
        const place = painter.canvas[(@as(usize, y) * width + x) * 4 ..][0 .. seen.len * 4];
        const pixels = std.mem.bytesAsSlice([4]u8, place);
        if (painter.frame.clear) |clear| {
            for (pixels, seen) |*pixel, color| {
                if (color != clear) pixel.* = painter.palette[color];
            }
        } else {
            for (pixels, seen) |*pixel, color| pixel.* = painter.palette[color];
        }
    }

    fn next_row(painter: *Painter) void {
        if (!painter.frame.is_interlaced) {
            painter.y += 1;
            return;
        }
        const steps = [4]u32{ 8, 8, 4, 2 };
        const starts = [4]u32{ 0, 4, 2, 1 };
        painter.y += steps[painter.pass];
        while (painter.y >= painter.frame.height and painter.pass < 3) {
            painter.pass += 1;
            painter.y = starts[painter.pass];
        }
    }
};

/// A canvas of two by two, and one frame of the size that is asked. Its data is of two pixels.
fn test_file(width: u16, height: u16) [35]u8 {
    var file = ("GIF89a" ++ "\x02\x00\x02\x00\x80\x00\x00" ++ "\x00\x00\x00\xff\xff\xff" ++
        ",\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++ "\x02\x02\x4c\x01\x00" ++ ";").*;
    std.mem.writeInt(u16, file[24..26], width, .little);
    std.mem.writeInt(u16, file[26..28], height, .little);
    return file;
}

test "gif: whole rows are painted as each of their pixels would be" {
    var prng: stdx.Prng = .init(163);
    const side = 12;
    var colors: [3 * 8]u8 = undefined;
    for (&colors) |*byte| byte.* = @truncate(prng.next());
    const header: Header = .{ .width = side, .height = side, .start = 0, .colors = &.{} };
    for (0..2_000) |_| {
        const frame: Frame = .{
            .x = prng.below(side + 3),
            .y = prng.below(side + 3),
            .width = prng.between(1, side + 6),
            .height = prng.between(1, side + 6),
            .milliseconds = 0,
            .after = .stays,
            .is_interlaced = prng.chance(50),
            .colors = &colors,
            .clear = if (prng.chance(50)) @intCast(prng.below(10)) else null,
            .code_size = 8,
            .data = .{ .bytes = &.{}, .at = 0 },
        };
        // Some of them have no color of their own.
        var values: [(side + 6) * (side + 6) + 9]u8 = undefined;
        for (&values) |*value| value.* = @intCast(prng.below(10));
        var canvas: [side * side * 4]u8 = @splat(7);
        var expected = canvas;
        // In pieces of any size, as the codes give them, and a few pixels too many at the end.
        var painter: Painter = .init(&frame, &header, &canvas);
        const count = frame.width * frame.height;
        var at: u32 = 0;
        while (at < count) {
            const size = prng.between(1, @min(values.len - at, 40));
            painter.put(values[at..][0..size]);
            at += size;
        }
        for (0..count) |index| {
            const color = values[index];
            const x = frame.x + index % frame.width;
            const y = frame.y + row_of(&frame, index / frame.width);
            if (x >= side or y >= side or color == frame.clear) continue;
            const rgb: [3]u8 = if (color < 8) colors[color * 3 ..][0..3].* else @splat(0);
            expected[(y * side + x) * 4 ..][0..4].* = rgb ++ [1]u8{255};
        }
        try std.testing.expectEqualSlices(u8, &expected, &canvas);
    }
}

/// Where the row that comes in this place goes: every eighth one first, then those in between.
fn row_of(frame: *const Frame, place: usize) usize {
    if (!frame.is_interlaced) return place;
    var before: usize = 0;
    for ([_][2]usize{ .{ 0, 8 }, .{ 4, 8 }, .{ 2, 4 }, .{ 1, 2 } }) |pass| {
        var row = pass[0];
        while (row < frame.height) : (row += pass[1]) {
            if (before == place) return row;
            before += 1;
        }
    }
    unreachable;
}

test "gif: a frame may leave its canvas, and not by so much that it only takes time" {
    const cases = [_]struct { u16, u16, bool }{
        .{ 2, 1, true },      .{ 40, 30, true },          .{ 256, 256, true },
        .{ 257, 257, false }, .{ 65_535, 65_535, false },
    };
    for (cases) |case| {
        const file = test_file(case[0], case[1]);
        const header = try read_header(&file);
        var at = header.start;
        if (!case[2]) {
            try std.testing.expectError(error.Damaged, next_frame(&file, &at, &header));
            continue;
        }
        const frame = (try next_frame(&file, &at, &header)).?;
        try std.testing.expectEqual(case[0], frame.width);
        try std.testing.expectEqual(null, try next_frame(&file, &at, &header));
    }
}

test "gif: a side longer than what a PNG takes is refused, as in every other kind of file" {
    for ([_][2]u16{ .{ side_max, 4 }, .{ side_max + 1, 4 }, .{ 4, side_max + 1 } }) |size| {
        var file = "GIF89a\x00\x00\x00\x00\x00\x00\x00;".*;
        std.mem.writeInt(u16, file[6..8], size[0], .little);
        std.mem.writeInt(u16, file[8..10], size[1], .little);
        const header = read_header(&file);
        if (@max(size[0], size[1]) > side_max) {
            try std.testing.expectError(error.TooLarge, header);
        } else {
            try std.testing.expectEqual(size[0], (try header).width);
        }
    }
}

test "gif: a canvas without a size is as large as its first frame needs" {
    for ([_]struct { [2]u16, [2]u16, [2]u16, ?[2]u32 }{
        // What the file says, where its first frame starts, its size, and what it is read as.
        .{ .{ 0, 0 }, .{ 0, 0 }, .{ 2, 1 }, .{ 2, 1 } },
        .{ .{ 0, 0 }, .{ 3, 4 }, .{ 2, 1 }, .{ 5, 5 } },
        .{ .{ 0, 7 }, .{ 0, 0 }, .{ 2, 1 }, .{ 2, 7 } },
        .{ .{ 7, 0 }, .{ 0, 0 }, .{ 2, 1 }, .{ 7, 1 } },
        .{ .{ 0, 0 }, .{ 0, 0 }, .{ 0, 1 }, null },
        .{ .{ 2, 2 }, .{ 0, 0 }, .{ 40, 30 }, .{ 2, 2 } },
    }) |case| {
        var file = test_file(case[2][0], case[2][1]);
        std.mem.writeInt(u16, file[6..8], case[0][0], .little);
        std.mem.writeInt(u16, file[8..10], case[0][1], .little);
        std.mem.writeInt(u16, file[20..22], case[1][0], .little);
        std.mem.writeInt(u16, file[22..24], case[1][1], .little);
        const size = case[3] orelse {
            try std.testing.expectError(error.Damaged, read_header(&file));
            continue;
        };
        const header = try read_header(&file);
        try std.testing.expectEqual(size, .{ header.width, header.height });
        var at = header.start;
        try std.testing.expect(try next_frame(&file, &at, &header) != null);
    }
    // No frame at all, one that is cut, and one that goes too far.
    var file = test_file(side_max, 1);
    file[6..10].* = @splat(0);
    try std.testing.expectError(error.Damaged, read_header(file[0..19]));
    try std.testing.expectError(error.Damaged, read_header(file[0..27]));
    try std.testing.expectEqual(side_max, (try read_header(&file)).width);
    file[20] = 1;
    try std.testing.expectError(error.TooLarge, read_header(&file));
}
