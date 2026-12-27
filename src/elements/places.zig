//! Where the characters and the words of a text start, for what is written and for what is only
//! read. A line may be very long, so each question reads the text from the nearest place before
//! where one starts for certain.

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

/// A place before `offset` where a word starts for certain, or the start of the text. A letter
/// after a space or a sign is one, unless it is a sign that joins two parts of a word or a number.
pub fn word_start_before(bytes: []const u8, offset: u32) u32 {
    var at = offset -| 1;
    while (at > 0) : (at -= 1) {
        const left = bytes[at - 1];
        if (left == '\n') return at;
        if (left >= 0x80 or !std.ascii.isAlphanumeric(bytes[at])) continue;
        const joins = std.mem.findScalar(u8, "_.,:;'", left) != null;
        if (!joins and !std.ascii.isAlphanumeric(left)) return at;
    }
    return 0;
}

/// A character starts there for certain, not after `offset` and before the end.
fn character_start(bytes: []const u8, offset: u32) u32 {
    return if (offset == 0) 0 else text.grapheme_start_before(bytes, offset + 1);
}

/// The first place between two characters that is not before `offset`.
pub fn boundary_from(bytes: []const u8, offset: u32) u32 {
    if (offset >= bytes.len) return @intCast(bytes.len);
    const from = character_start(bytes, offset);
    var graphemes: text.Graphemes = .init(bytes[from..]);
    while (graphemes.next()) |grapheme| {
        if (from + grapheme.offset >= offset) return from + grapheme.offset;
    }
    return @intCast(bytes.len);
}

/// The last place between two characters that is not after `offset`.
pub fn boundary_to(bytes: []const u8, offset: u32) u32 {
    if (offset >= bytes.len) return @intCast(bytes.len);
    const from = character_start(bytes, offset);
    var before = from;
    var graphemes: text.Graphemes = .init(bytes[from..]);
    while (graphemes.next()) |grapheme| {
        if (from + grapheme.offset > offset) break;
        before = from + grapheme.offset;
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
    const from = word_start_before(bytes, offset);
    var words: text.Words = .init(bytes[from..]);
    while (words.next()) |word| {
        const start = from + word.offset;
        const end = start + word.size;
        if (end > offset or end >= bytes.len) return .{
            .start = boundary_to(bytes, start),
            .end = boundary_from(bytes, end),
        };
    }
    return .{ .start = offset, .end = offset };
}
