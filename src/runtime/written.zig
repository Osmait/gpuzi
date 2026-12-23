//! What an input method writes at once is one text for the person, and goes through the queue in
//! pieces. Here they are together again: a field that gets only some would show half of a text, and
//! an emoji of several characters would break where a piece ends.

const std = @import("std");
const platform = @import("platform");
const KeyText = platform.KeyText;

pub const Written = struct {
    bytes: [platform.written_max]u8 = undefined,
    size: u32 = 0,
    /// Whether its first piece came. Without it the others are the end of a text that was lost.
    is_open: bool = false,

    /// The whole text with its last piece, until the next call. Null before.
    pub fn add(written: *Written, piece: *const KeyText) ?[]const u8 {
        const is_start = piece.part == .whole or piece.part == .first;
        if (is_start) written.* = .{ .is_open = true, .size = 0 };
        if (!written.is_open) return null;
        const bytes = piece.slice();
        // Only a recording that somebody changed has more.
        if (bytes.len > written.bytes.len - written.size) {
            written.forget();
            return null;
        }
        @memcpy(written.bytes[written.size..][0..bytes.len], bytes);
        written.size += @intCast(bytes.len);
        if (piece.part == .first or piece.part == .middle) return null;
        written.is_open = false;
        return written.bytes[0..written.size];
    }

    /// The rest will not come, or it would go somewhere else.
    pub fn forget(written: *Written) void {
        written.is_open = false;
    }
};

test "written: a text comes whole or not at all" {
    var written: Written = .{};
    const long = "a text of more than sixteen bytes, with 🇩🇴 in it";
    for ([_][]const u8{ long, "é", long[0..16], long[0..17], long }) |text| {
        var pieces: KeyText.Pieces = .{ .rest = text };
        var whole: ?[]const u8 = null;
        while (pieces.next()) |piece| {
            try std.testing.expectEqual(null, whole);
            whole = written.add(&piece);
        }
        try std.testing.expectEqualStrings(text, whole.?);
    }
    // Without its start, and with a start that takes the place of another.
    var pieces: KeyText.Pieces = .{ .rest = long };
    const first = pieces.next().?;
    _ = written.add(&first);
    written.forget();
    while (pieces.next()) |piece| try std.testing.expectEqual(null, written.add(&piece));
    _ = written.add(&first);
    try std.testing.expectEqualStrings("b", written.add(&KeyText.of("b").?).?);
    // More than any input method sends.
    _ = written.add(&first);
    var middle = first;
    middle.part = .middle;
    for (0..platform.written_max / 16) |_| _ = written.add(&middle);
    middle.part = .last;
    try std.testing.expectEqual(null, written.add(&middle));
}
