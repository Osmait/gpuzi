//! The pieces of a text that a screen reader asks for. It counts letters, and the app bytes.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const text = @import("text");

pub const Range = struct { start: u32, end: u32 };

/// Where a piece starts and where the next one does, as AT-SPI numbers them.
pub const Piece = enum(u32) { letter, word, sentence, row, paragraph };

/// The piece that the letter at `offset` is in, in bytes. At the end of the text, the last one.
pub fn piece_at(
    reading: *const core.Reading,
    field: core.Thing,
    bytes: []const u8,
    offset: u32,
    piece: Piece,
) Range {
    if (piece == .row) {
        // An empty field shows a hint, and that is not written in it.
        if (bytes.len == 0) return .{ .start = 0, .end = 0 };
        const row = reading.row_at(field, offset);
        return .{ .start = row.start, .end = row.end };
    }
    return piece_in(bytes, offset, piece);
}

/// The byte of a field where the letter under a point of the window starts. `Reading.offset_at` is
/// for a caret, and in the right half of a letter it says the next one.
pub fn letter_under(reading: *const core.Reading, field: core.Thing, x: f32, y: f32) u32 {
    const frame = reading.frame;
    const slot = frame.tree.nodes.items(.text)[field.node];
    stdx.assert(slot != std.math.maxInt(u32));
    return frame.tree.texts.letter_at(slot, frame.text_box_of(field.node, slot), x, y);
}

fn piece_in(bytes: []const u8, offset: u32, piece: Piece) Range {
    const size: u32 = @intCast(bytes.len);
    if (piece == .letter) {
        var letters: stdx.Letters = .{ .bytes = bytes, .at = offset };
        _ = letters.next();
        return .{ .start = offset, .end = letters.at };
    }
    // The others end at a line break at the latest.
    const before = std.mem.findScalarLast(u8, bytes[0..offset], '\n');
    const start: u32 = if (before) |at| @intCast(at + 1) else 0;
    const after = std.mem.findScalarPos(u8, bytes, offset, '\n');
    const end: u32 = if (after) |at| @intCast(at + 1) else size;
    const paragraph = bytes[start..end];
    const found: Range = switch (piece) {
        .word => word_in(paragraph, offset - start),
        .sentence => sentence_in(paragraph, offset - start),
        else => .{ .start = 0, .end = end - start },
    };
    return .{ .start = start + found.start, .end = start + found.end };
}

/// With the spaces and signs behind it.
fn word_in(paragraph: []const u8, offset: u32) Range {
    var words: text.Words = .init(paragraph);
    var start: u32 = 0;
    while (words.next()) |word| {
        if (!text.is_word(paragraph[word.offset..][0..word.size])) continue;
        if (word.offset > offset) return .{ .start = start, .end = word.offset };
        start = word.offset;
    }
    return .{ .start = start, .end = @intCast(paragraph.len) };
}

/// A sign that ends it and a space behind. That is not so in every language, and then a sentence
/// is the paragraph.
fn sentence_in(paragraph: []const u8, offset: u32) Range {
    var start: u32 = 0;
    if (paragraph.len == 0) return .{ .start = 0, .end = 0 };
    for (1..paragraph.len) |index| {
        const is_start = paragraph[index - 1] == ' ' and paragraph[index] != ' ';
        if (!is_start) continue;
        const said = std.mem.trimEnd(u8, paragraph[0..index], " ");
        if (said.len == 0 or std.mem.findScalar(u8, ".!?", said[said.len - 1]) == null) continue;
        if (index > offset) return .{ .start = start, .end = @intCast(index) };
        start = @intCast(index);
    }
    return .{ .start = start, .end = @intCast(paragraph.len) };
}

test "field text: a sign or a space of any language belongs to the word before it" {
    const signs = [_][]const u8{ ",", "…", "”", "»", "。", "؟", " —", "\u{a0}", "\u{2003}" };
    for (signs) |sign| {
        var room: [32]u8 = undefined;
        const bytes = try std.fmt.bufPrint(&room, "one{s} two", .{sign});
        errdefer std.debug.print("{s}\n", .{bytes});
        for ([_]u32{ 0, 3 }) |offset| {
            const range = piece_in(bytes, offset, .word);
            const wanted = bytes[0 .. bytes.len - "two".len];
            try std.testing.expectEqualStrings(wanted, bytes[range.start..range.end]);
        }
    }
    // One of any other alphabet is a word, and so is a number.
    const range = piece_in("uno ñu", 1, .word);
    try std.testing.expectEqualStrings("uno ", "uno ñu"[range.start..range.end]);
}

test "field text: the pieces around a letter" {
    const bytes = "One, two.  Is it? Yes\n¡Ñu!\n";
    const expect = struct {
        fn expect(offset: u32, piece: Piece, wanted: []const u8) !void {
            const range = piece_in(bytes, offset, piece);
            try std.testing.expectEqualStrings(wanted, bytes[range.start..range.end]);
        }
    }.expect;
    try expect(0, .letter, "O");
    try expect(0, .word, "One, ");
    try expect(4, .word, "One, ");
    try expect(5, .word, "two.  ");
    try expect(18, .word, "Yes\n");
    try expect(2, .sentence, "One, two.  ");
    try expect(12, .sentence, "Is it? ");
    try expect(20, .sentence, "Yes\n");
    try expect(20, .paragraph, "One, two.  Is it? Yes\n");
    try expect(22, .paragraph, "¡Ñu!\n");
    try expect(24, .letter, "Ñ");
    // The empty line at the end.
    try expect(bytes.len, .paragraph, "");
    try expect(bytes.len, .word, "");
    try expect(bytes.len, .letter, "");
    try std.testing.expectEqual(Range{ .start = 0, .end = 0 }, piece_in("", 0, .sentence));
}
