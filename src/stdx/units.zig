//! How the systems that write in UTF-16 count a text, for an app that has it in UTF-8.

const std = @import("std");

/// The byte where so many units end, or the end of the text.
pub fn byte_at_unit(text: []const u8, units: u64) usize {
    var left = units;
    var at: usize = 0;
    while (at < text.len and left > 0) {
        const size = std.unicode.utf8ByteSequenceLength(text[at]) catch 1;
        // Only the letters of four bytes are two units.
        left -|= if (size == 4) 2 else 1;
        at = @min(at + size, text.len);
    }
    return at;
}

pub fn units_of(text: []const u8) u64 {
    var units: u64 = 0;
    // The bytes that go on with a letter start with "10".
    for (text) |byte| {
        if (byte & 0xc0 != 0x80) units += 1;
        if (byte & 0xf8 == 0xf0) units += 1;
    }
    return units;
}

test "units: the system counts in UTF-16, and the app in bytes" {
    const text = "a漢👍b";
    for ([_]usize{ 0, 1, 4, 8, 8, 9, 9 }, 0..) |byte, units| {
        try std.testing.expectEqual(byte, byte_at_unit(text, units));
    }
    try std.testing.expectEqual(9, byte_at_unit(text, std.math.maxInt(i64)));
    try std.testing.expectEqual(5, units_of(text));
    try std.testing.expectEqual(0, units_of(""));
}
