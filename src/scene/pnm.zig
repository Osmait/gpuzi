//! Reads PBM, PGM, PPM and PAM files: a few words, and then the pixels as they are.

const std = @import("std");
const stdx = @import("stdx");
const photo_target = @import("photo_target.zig");
const samples = @import("samples.zig");
const assert = stdx.assert;

const side_max = @import("png.zig").side_max;

pub const Error = error{ NotPnm, Damaged, TooLarge, Unsupported };

pub const Header = struct {
    width: u32,
    height: u32,
    /// Of each pixel: gray, or red, green and blue, and alpha after them when there is one more.
    count: u8,
    most: u32,
    written: enum { as_text, as_bytes, as_bits },
    /// In the ones of bits a one is black.
    is_inverted: bool,
    data: []const u8,
};

pub fn is_likely(bytes: []const u8) bool {
    if (bytes.len < 2 or bytes[0] != 'P' or bytes[1] < '1' or bytes[1] > '7') return false;
    return bytes.len == 2 or bytes[2] == '#' or std.ascii.isWhitespace(bytes[2]);
}

pub fn read_header(bytes: []const u8) Error!Header {
    if (!is_likely(bytes)) return error.NotPnm;
    var words: Words = .{ .bytes = bytes, .at = 2 };
    const header = if (bytes[1] == '7') try read_named(&words) else header: {
        const kind = bytes[1] - '0';
        const width = try words.number();
        const height = try words.number();
        const has_bits = kind == 1 or kind == 4;
        const most = if (has_bits) 1 else try words.number();
        // One blank, and what looks like another one is a pixel.
        if (kind > 3) try words.skip_blank();
        break :header Header{
            .width = width,
            .height = height,
            .count = if (kind == 3 or kind == 6) 3 else 1,
            .most = most,
            .written = if (kind <= 3) .as_text else if (has_bits) .as_bits else .as_bytes,
            .is_inverted = has_bits,
            .data = bytes[words.at..],
        };
    };
    if (header.width == 0 or header.height == 0) return error.Damaged;
    if (header.width > side_max or header.height > side_max) return error.TooLarge;
    if (header.most == 0 or header.most > std.math.maxInt(u16)) return error.Damaged;
    const needed = switch (header.written) {
        // At least a digit for each one.
        .as_text => @as(usize, header.width) * header.height * header.count,
        else => row_size(&header) * header.height,
    };
    if (header.data.len < needed) return error.Damaged;
    return header;
}

/// PAM says what each number is.
fn read_named(words: *Words) Error!Header {
    const Name = enum { WIDTH, HEIGHT, DEPTH, MAXVAL, TUPLTYPE, ENDHDR };
    var width: u32 = 0;
    var height: u32 = 0;
    var count: u32 = 0;
    var most: u32 = 0;
    while (true) {
        const word = try words.next();
        switch (std.meta.stringToEnum(Name, word) orelse return error.Damaged) {
            .WIDTH => width = try words.number(),
            .HEIGHT => height = try words.number(),
            .DEPTH => count = try words.number(),
            .MAXVAL => most = try words.number(),
            // The numbers of each pixel already say it.
            .TUPLTYPE => _ = try words.next(),
            .ENDHDR => break,
        }
    }
    try words.skip_blank();
    if (count == 0) return error.Damaged;
    if (count > 4) return error.Unsupported;
    return .{
        .width = width,
        .height = height,
        .count = @intCast(count),
        .most = most,
        .written = .as_bytes,
        .is_inverted = false,
        .data = words.bytes[words.at..],
    };
}

const Words = struct {
    bytes: []const u8,
    at: u64,

    /// What comes after a # until its line ends is for people.
    fn skip(words: *Words) void {
        var is_said = false;
        while (words.at < words.bytes.len) : (words.at += 1) {
            const byte = words.bytes[words.at];
            if (byte == '#') is_said = true;
            if (byte == '\n') is_said = false;
            if (!is_said and !std.ascii.isWhitespace(byte)) return;
        }
    }

    fn next(words: *Words) error{Damaged}![]const u8 {
        words.skip();
        const start = words.at;
        while (words.at < words.bytes.len) : (words.at += 1) {
            const byte = words.bytes[words.at];
            if (byte == '#' or std.ascii.isWhitespace(byte)) break;
        }
        if (words.at == start) return error.Damaged;
        return words.bytes[start..words.at];
    }

    fn number(words: *Words) error{Damaged}!u32 {
        const word = try words.next();
        var value: u32 = 0;
        for (word) |byte| {
            if (!std.ascii.isDigit(byte)) return error.Damaged;
            value = value *| 10 +| (byte - '0');
        }
        return value;
    }

    /// One digit, which may touch the next one.
    fn bit(words: *Words) error{Damaged}!u32 {
        words.skip();
        if (words.at == words.bytes.len) return error.Damaged;
        defer words.at += 1;
        return switch (words.bytes[words.at]) {
            '0' => 0,
            '1' => 1,
            else => error.Damaged,
        };
    }

    fn skip_blank(words: *Words) Error!void {
        if (words.at == words.bytes.len) return error.Damaged;
        if (!std.ascii.isWhitespace(words.bytes[words.at])) return error.Damaged;
        words.at += 1;
    }
};

fn row_size(header: *const Header) usize {
    const across = @as(usize, header.width) * header.count;
    if (header.written == .as_bits) return (across + 7) / 8;
    return across * sample_size(header);
}

fn sample_size(header: *const Header) usize {
    return if (header.most > 255) 2 else 1;
}

/// `target` measures as the header.
pub fn decode(header: *const Header, target: *const photo_target.Target) Error!void {
    assert(target.width == header.width and target.height == header.height);
    var words: Words = .{ .bytes = header.data, .at = 0 };
    for (0..header.height) |y| {
        const line = if (header.written == .as_text)
            &.{}
        else
            header.data[y * row_size(header) ..][0..row_size(header)];
        try target.put_line(0, @intCast(y), header.width, &Line{
            .header = header,
            .bytes = line,
            .words = &words,
        });
    }
}

const Line = struct {
    header: *const Header,
    bytes: []const u8,
    /// Where the next number of a file of text is.
    words: *Words,

    pub fn fill(line: *const Line, start: usize, piece: [][4]u8) error{Damaged}!void {
        if (fill_usual(line.header, line.bytes, start, piece)) return;
        for (piece, start..) |*pixel, x| {
            pixel.* = try pixel_of(line.header, line.bytes, x, line.words);
        }
    }
};

/// When its numbers are bytes, and the most is what a byte can say, as in nearly every file. False
/// for any other, and then nothing was done.
fn fill_usual(header: *const Header, line: []const u8, start: usize, piece: [][4]u8) bool {
    if (header.written != .as_bytes or header.most != 255) return false;
    const each = header.count;
    const bytes = line[start * each ..];
    samples.put_colors(piece, bytes, each, each < 3);
    if (each % 2 == 0) {
        for (piece, 0..) |*pixel, index| pixel[3] = bytes[index * each + each - 1];
    }
    return true;
}

/// The numbers of a file of text come from `words`, one after the other.
fn pixel_of(header: *const Header, line: []const u8, x: usize, words: *Words) error{Damaged}![4]u8 {
    var values: [4]u8 = undefined;
    for (values[0..header.count], 0..) |*value, index| {
        const said = if (header.written != .as_text)
            sample_at(header, line, x * header.count + index)
        else if (header.is_inverted) try words.bit() else try words.number();
        value.* = samples.scaled(said, header.most);
        if (header.is_inverted) value.* = 255 - value.*;
    }
    var pixel: [4]u8 = switch (header.count) {
        1, 2 => .{ values[0], values[0], values[0], 255 },
        else => .{ values[0], values[1], values[2], 255 },
    };
    if (header.count % 2 == 0) pixel[3] = values[header.count - 1];
    return pixel;
}

fn sample_at(header: *const Header, line: []const u8, index: usize) u32 {
    if (header.written == .as_bits) return samples.packed_at(line, index, 1);
    if (sample_size(header) == 1) return line[index];
    return std.mem.readInt(u16, line[index * 2 ..][0..2], .big);
}

test "pnm: words with notes between them, digits that touch, and a pixel that looks like a blank" {
    var pixels: [2 * 2 * 4]u8 = undefined;
    const target: photo_target.Target = .{ .pixels = &pixels, .width = 2, .height = 2 };
    const text = try read_header("P1 # of bits\n2 # wide\n2\n10#\n\n0 1");
    try decode(&text, &target);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255, 255, 255, 255, 255 }, pixels[0..8]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255, 0, 0, 0, 255 }, pixels[8..]);
    const bytes = try read_header("P5\n2 2\n255\n\n \t\r");
    try decode(&bytes, &target);
    try std.testing.expectEqualSlices(u8, &.{ '\n', '\n', '\n', 255 }, pixels[0..4]);
    try std.testing.expectError(error.Damaged, read_header("P5\n2 2\n255\n\n \t"));
    try std.testing.expectError(error.Damaged, read_header("P5 2 2 0 1234"));
    try std.testing.expect(!is_likely("P8 2 2") and !is_likely("P6x"));
}

test "pnm: a row of the usual kind is what each of its pixels is" {
    var prng: stdx.Prng = .init(244);
    var line: [4 * 100]u8 = undefined;
    for (&line) |*byte| byte.* = @truncate(prng.next());
    for (1..5) |count| {
        var header: Header = .{
            .width = 90,
            .height = 1,
            .count = @intCast(count),
            .most = 255,
            .written = .as_bytes,
            .is_inverted = false,
            .data = &line,
        };
        var piece: [64][4]u8 = undefined;
        for ([_]usize{ 0, 9 }) |start| {
            try std.testing.expect(fill_usual(&header, &line, start, &piece));
            for (piece, start..) |found, x| {
                try std.testing.expectEqual(try pixel_of(&header, &line, x, undefined), found);
            }
        }
        header.most = 254;
        try std.testing.expect(!fill_usual(&header, &line, 0, &piece));
    }
}
