//! The `%20` of links and of the addresses of a bus.

const std = @import("std");

/// Writes `bytes` with each `%XX` as the byte that it stands for, and returns how many there are.
/// Null when they do not fit, when a `%` has no two digits behind it, and when one stands for a
/// zero, which would end a name in C. `room` may be the same memory, if it starts no later.
pub fn unescape(bytes: []const u8, room: []u8) ?u32 {
    var size: u32 = 0;
    var at: usize = 0;
    while (at < bytes.len) : (size += 1) {
        if (size == room.len) return null;
        if (bytes[at] != '%') {
            room[size] = bytes[at];
            at += 1;
            continue;
        }
        if (bytes.len - at < 3) return null;
        // Digit by digit, because a number may have a sign and these may not.
        const high = std.fmt.charToDigit(bytes[at + 1], 16) catch return null;
        const low = std.fmt.charToDigit(bytes[at + 2], 16) catch return null;
        const byte = high * 16 + low;
        if (byte == 0) return null;
        room[size] = byte;
        at += 3;
    }
    return size;
}

test "unescape: what stands for a byte, and what does not" {
    var room: [4]u8 = undefined;
    for ([_][2][]const u8{
        .{ "", "" },
        .{ "a%20b", "a b" },
        .{ "%c3%B1", "ñ" },
        .{ "%25%32", "%2" },
        .{ "abcd", "abcd" },
    }) |pair| {
        const size = unescape(pair[0], &room) orelse return error.Refused;
        try std.testing.expectEqualStrings(pair[1], room[0..size]);
    }
    for ([_][]const u8{
        "abcde", "abcd%20", "%", "%2", "a%", "%zz", "%+1", "%-1", "%1_", "% 1", "%00",
    }) |wrong| try std.testing.expectEqual(null, unescape(wrong, &room));
}

test "unescape: in the memory that it reads" {
    var bytes = "%61%62c".*;
    const size = unescape(&bytes, &bytes).?;
    try std.testing.expectEqualStrings("abc", bytes[0..size]);
}
