//! Bytes that say to be text, letter by letter, for who has to give them to others as text. The
//! bytes of an app may come from a file and be anything.

const std = @import("std");

/// Stands for a byte that belongs to no letter.
pub const unknown = "\u{FFFD}";

pub const Letters = struct {
    bytes: []const u8,
    /// Where the next one starts.
    at: u32 = 0,

    /// A letter is one code point here, as other programs count them.
    pub const Letter = struct {
        /// `unknown` for a byte that is none, and for a zero, which ends a text in C.
        bytes: []const u8,
        offset: u32,
    };

    pub fn next(letters: *Letters) ?Letter {
        const rest = letters.bytes[letters.at..];
        if (rest.len == 0) return null;
        const offset = letters.at;
        const size: u32 = std.unicode.utf8ByteSequenceLength(rest[0]) catch 0;
        const is_letter = size > 0 and size <= rest.len and rest[0] != 0 and
            (size == 1 or std.unicode.utf8ValidateSlice(rest[0..size]));
        letters.at += if (is_letter) size else 1;
        return .{ .bytes = if (is_letter) rest[0..size] else unknown, .offset = offset };
    }

    pub fn count(bytes: []const u8) u32 {
        return index_of(bytes, @intCast(bytes.len));
    }

    /// How many letters start before this byte.
    pub fn index_of(bytes: []const u8, offset: u32) u32 {
        var letters: Letters = .{ .bytes = bytes };
        var result: u32 = 0;
        while (letters.at < offset) : (result += 1) _ = letters.next() orelse break;
        return result;
    }

    /// The byte where the letter with this number starts, or the end if there are not so many.
    pub fn offset_of(bytes: []const u8, index: u32) u32 {
        var letters: Letters = .{ .bytes = bytes };
        for (0..index) |_| _ = letters.next() orelse break;
        return letters.at;
    }
};

test "letters: of a text, and of bytes that are none" {
    const bytes = "a\xffñ\x00\xe3\x81b";
    var letters: Letters = .{ .bytes = bytes };
    for ([_][]const u8{ "a", unknown, "ñ", unknown, unknown, unknown, "b" }) |wanted| {
        try std.testing.expectEqualStrings(wanted, letters.next().?.bytes);
    }
    try std.testing.expectEqual(null, letters.next());
    try std.testing.expectEqual(7, Letters.count(bytes));
    try std.testing.expectEqual(4, Letters.offset_of(bytes, 3));
    try std.testing.expectEqual(3, Letters.index_of(bytes, 4));
    try std.testing.expectEqual(bytes.len, Letters.offset_of(bytes, 100));
}
