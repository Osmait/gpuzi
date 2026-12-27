//! Reads text that may come from anywhere. What is not UTF-8 is read as U+FFFD and never stops the
//! app: each wrong start of a character counts as one, as Unicode recommends and browsers do.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const replacement = 0xfffd;

pub const Character = struct {
    /// Never a surrogate, and never above 0x10ffff.
    code: u21,
    /// Where its bytes start, and how many they are. Between 1 and 4.
    offset: u32,
    size: u32,
};

pub const Utf8 = struct {
    bytes: []const u8,
    offset: u32 = 0,

    pub fn init(bytes: []const u8) Utf8 {
        assert(bytes.len <= std.math.maxInt(u32));
        return .{ .bytes = bytes };
    }

    pub fn next(reader: *Utf8) ?Character {
        if (reader.offset == reader.bytes.len) return null;
        const character = read(reader.bytes[reader.offset..]);
        assert(character.size > 0);
        defer reader.offset += character.size;
        return .{ .code = character.code, .offset = reader.offset, .size = character.size };
    }

    const Read = struct { code: u21, size: u32 };

    fn read(bytes: []const u8) Read {
        const first = bytes[0];
        if (first < 0x80) return .{ .code = first, .size = 1 };
        // The second byte has its own limits, which leave out what is written in too many bytes,
        // the surrogates and what is above the last code.
        const size: u32, const least: u8, const most: u8 = switch (first) {
            0xc2...0xdf => .{ 2, 0x80, 0xbf },
            0xe0 => .{ 3, 0xa0, 0xbf },
            0xed => .{ 3, 0x80, 0x9f },
            0xe1...0xec, 0xee...0xef => .{ 3, 0x80, 0xbf },
            0xf0 => .{ 4, 0x90, 0xbf },
            0xf1...0xf3 => .{ 4, 0x80, 0xbf },
            0xf4 => .{ 4, 0x80, 0x8f },
            else => return .{ .code = replacement, .size = 1 },
        };
        var code: u21 = first & (@as(u8, 0x7f) >> @intCast(size));
        for (1..size) |index| {
            const is_first = index == 1;
            const low = if (is_first) least else 0x80;
            const high = if (is_first) most else 0xbf;
            const is_cut = index == bytes.len or bytes[index] < low or bytes[index] > high;
            if (is_cut) return .{ .code = replacement, .size = @intCast(index) };
            code = code << 6 | (bytes[index] & 0x3f);
        }
        return .{ .code = code, .size = size };
    }
};

/// The character that ends where another one starts. Null inside of a character, and also after
/// what is not UTF-8: where its characters start depends on what is before.
pub fn read_before(bytes: []const u8, at: u32) ?Character {
    assert(at > 0 and at < bytes.len);
    if (bytes[at] & 0xc0 == 0x80) return null;
    var start = at - 1;
    while (start > 0 and at - start < 4 and bytes[start] & 0xc0 == 0x80) start -= 1;
    const found = Utf8.read(bytes[start..at]);
    if (found.size != at - start) return null;
    return .{ .code = found.code, .offset = start, .size = found.size };
}

fn expect_codes(expected: []const u21, bytes: []const u8) !void {
    var reader: Utf8 = .init(bytes);
    var end: u32 = 0;
    for (expected) |code| {
        const character = reader.next() orelse return error.TooFew;
        try std.testing.expectEqual(code, character.code);
        try std.testing.expectEqual(end, character.offset);
        end += character.size;
    }
    try std.testing.expectEqual(null, reader.next());
    try std.testing.expectEqual(bytes.len, end);
}

test "utf8: every code that exists comes back" {
    for (0..0x110000) |number| {
        const code: u21 = @intCast(number);
        if (code >= 0xd800 and code <= 0xdfff) continue;
        var bytes: [4]u8 = undefined;
        const size = try std.unicode.utf8Encode(code, &bytes);
        try expect_codes(&.{code}, bytes[0..size]);
    }
}

test "utf8: what is wrong is replaced as Unicode recommends" {
    try expect_codes(&.{}, "");
    try expect_codes(&.{ 'a', replacement, 'b' }, "a\xffb");
    // Written in too many bytes, a surrogate, and above the last code.
    try expect_codes(&@as([2]u21, @splat(replacement)), "\xc0\xaf");
    try expect_codes(&@as([3]u21, @splat(replacement)), "\xed\xa0\x80");
    try expect_codes(&@as([4]u21, @splat(replacement)), "\xf4\x90\x80\x80");
    // Cut short by the end, and by something else.
    try expect_codes(&.{replacement}, "\xe2\x82");
    try expect_codes(&.{ replacement, 'x' }, "\xf0\x9f\x98x");
    try expect_codes(&.{ replacement, 0x20ac }, "\xe2\x82\xe2\x82\xac");
}

test "utf8: any three bytes are read to the end" {
    for (0..1 << 24) |number| {
        if (number % 251 != 0) continue;
        const bytes: [3]u8 = @bitCast(@as(u24, @intCast(number)));
        var reader: Utf8 = .init(&bytes);
        var size: u32 = 0;
        while (reader.next()) |character| size += character.size;
        try std.testing.expectEqual(3, size);
    }
}
