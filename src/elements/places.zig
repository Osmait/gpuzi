//! Where the characters and the words of a text start, for what is written and for what is only
//! read. Each question reads the text from the start of a line, as both always end at a line break.

const std = @import("std");
const text = @import("text");

pub const Range = struct { start: u32, end: u32 };

/// How a press took hold of a text, which says how a drag after it goes on: by letters, by words,
/// or not at all when it has everything already.
pub const Hold = struct {
    by: enum { letter, word, all } = .letter,
    /// What the press selected.
    first: Range = .{ .start = 0, .end = 0 },

    pub const Ends = struct { anchor: u32, cursor: u32 };

    pub fn drag(hold: Hold, bytes: []const u8, anchor: u32, offset: u32) Ends {
        switch (hold.by) {
            .letter => return .{ .anchor = anchor, .cursor = boundary_from(bytes, offset) },
            .word => {
                const word = word_at(bytes, offset);
                if (word.start < hold.first.start) {
                    return .{ .anchor = hold.first.end, .cursor = word.start };
                }
                return .{
                    .anchor = hold.first.start,
                    .cursor = @max(word.end, hold.first.end),
                };
            },
            .all => return .{ .anchor = hold.first.start, .cursor = hold.first.end },
        }
    }
};

/// The last line that starts before `offset`, or the first one.
pub fn line_before(bytes: []const u8, offset: u32) u32 {
    if (offset == 0) return 0;
    const found = std.mem.findScalarLast(u8, bytes[0 .. offset - 1], '\n');
    return if (found) |place| @intCast(place + 1) else 0;
}

/// The first place between two characters that is not before `offset`.
pub fn boundary_from(bytes: []const u8, offset: u32) u32 {
    // Where most letters are written, and a line may be very long.
    if (offset >= bytes.len) return @intCast(bytes.len);
    const line = line_before(bytes, offset);
    var graphemes: text.Graphemes = .init(bytes[line..]);
    while (graphemes.next()) |grapheme| {
        if (line + grapheme.offset >= offset) return line + grapheme.offset;
    }
    return @intCast(bytes.len);
}

/// The last place between two characters that is not after `offset`.
pub fn boundary_to(bytes: []const u8, offset: u32) u32 {
    if (offset >= bytes.len) return @intCast(bytes.len);
    const line = line_before(bytes, offset);
    var before = line;
    var graphemes: text.Graphemes = .init(bytes[line..]);
    while (graphemes.next()) |grapheme| {
        if (line + grapheme.offset > offset) break;
        before = line + grapheme.offset;
    }
    return before;
}

/// What is around `offset` between two places where a word may start or end. In Thai such a place
/// may be inside of a character, which is then whole in the word.
pub fn word_at(bytes: []const u8, offset: u32) Range {
    // On an empty line there is no word, and to select what ends it would join two lines.
    if (offset < bytes.len and (bytes[offset] == '\n' or bytes[offset] == '\r')) {
        return .{ .start = offset, .end = offset };
    }
    // The last line too, which nothing ends.
    if (offset >= bytes.len and (offset == 0 or bytes[bytes.len - 1] == '\n')) {
        return .{ .start = offset, .end = offset };
    }
    const line = line_before(bytes, offset);
    var words: text.Words = .init(bytes[line..]);
    while (words.next()) |word| {
        const start = line + word.offset;
        const end = start + word.size;
        if (end > offset or end >= bytes.len) return .{
            .start = boundary_to(bytes, start),
            .end = boundary_from(bytes, end),
        };
    }
    return .{ .start = offset, .end = offset };
}
