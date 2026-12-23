//! Where the characters and the words of a text start, for what is written and for what is only
//! read. Each question reads the text from the start of a line, as both always end at a line break.

const std = @import("std");
const text = @import("text");

pub const Range = struct { start: u32, end: u32 };

/// The last line that starts before `offset`, or the first one.
pub fn line_before(bytes: []const u8, offset: u32) u32 {
    if (offset == 0) return 0;
    const found = std.mem.findScalarLast(u8, bytes[0 .. offset - 1], '\n');
    return if (found) |place| @intCast(place + 1) else 0;
}

/// The first place between two characters that is not before `offset`.
pub fn boundary_from(bytes: []const u8, offset: u32) u32 {
    const line = line_before(bytes, offset);
    var graphemes: text.Graphemes = .init(bytes[line..]);
    while (graphemes.next()) |grapheme| {
        if (line + grapheme.offset >= offset) return line + grapheme.offset;
    }
    return @intCast(bytes.len);
}

/// What is around `offset` between two places where a word may start or end.
pub fn word_at(bytes: []const u8, offset: u32) Range {
    const line = line_before(bytes, offset);
    var words: text.Words = .init(bytes[line..]);
    while (words.next()) |word| {
        const start = line + word.offset;
        const end = start + word.size;
        if (end > offset or end >= bytes.len) return .{ .start = start, .end = end };
    }
    return .{ .start = offset, .end = offset };
}
