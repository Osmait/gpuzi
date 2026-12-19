//! Splits a text into words and what is between them: the default rules of UAX #29. A double click
//! selects one of these pieces, and the keys that move by words stop at them.
//!
//! Spaces and punctuation are pieces too. Languages without spaces need a dictionary, which is not
//! here: each Chinese character is a piece.

const std = @import("std");
const properties = @import("properties.zig");
const unicode = @import("unicode.zig");
const Utf8 = @import("utf8.zig").Utf8;

const Class = properties.WordClass;

pub const Word = struct {
    /// In bytes.
    offset: u32,
    size: u32,
};

/// A character with what WB4 ignores after it.
const Unit = packed struct(u64) {
    class: Class,
    offset: u32,
    /// Not a character but the start or the end of the text.
    is_edge: bool = false,
    pictograph: bool = false,
    /// Whether something was ignored, and whether the last of it is a joiner.
    is_extended: bool = false,
    ends_with_joiner: bool = false,
    _: u23 = 0,

    const edge: Unit = .{ .class = .other, .offset = 0, .is_edge = true };

    fn is_letter(unit: Unit) bool {
        return unit.class == .a_letter or unit.class == .hebrew_letter;
    }

    /// Inside a word they are part of it: `can't`.
    fn joins_letters(unit: Unit) bool {
        return switch (unit.class) {
            .mid_letter, .mid_num_let, .single_quote => true,
            else => false,
        };
    }

    /// Inside a number they are part of it: `3.14`.
    fn joins_digits(unit: Unit) bool {
        return switch (unit.class) {
            .mid_num, .mid_num_let, .single_quote => true,
            else => false,
        };
    }

    fn ends_line(unit: Unit) bool {
        return unit.class == .newline or unit.class == .cr or unit.class == .lf;
    }
};

/// Reads each character once, and at most two units before it has to decide.
pub const Words = struct {
    reader: Utf8,
    pending: ?Character,
    /// The first unit of the next word.
    first: Unit = .edge,
    after: Unit = .edge,

    const Character = struct { offset: u32, properties: properties.Properties };

    pub fn init(bytes: []const u8) Words {
        var words: Words = .{ .reader = .init(bytes), .pending = null };
        words.pending = words.read_character();
        words.first = words.read_unit();
        words.after = words.read_unit();
        return words;
    }

    pub fn next(words: *Words) ?Word {
        const first = words.first;
        if (first.is_edge) return null;
        var before: Unit = .edge;
        var left = first;
        // WB15 and WB16. A flag is a word, so the count starts again with each one.
        var flag_is_open = first.class == .regional_indicator;
        words.advance();
        while (!words.first.is_edge) {
            const right = words.first;
            const is_flag = flag_is_open and right.class == .regional_indicator;
            if (!is_flag and words.is_boundary(before, left, right)) break;
            flag_is_open = right.class == .regional_indicator and !flag_is_open;
            before = left;
            left = right;
            words.advance();
        }
        const end = if (words.first.is_edge) words.reader.offset else words.first.offset;
        return .{ .offset = first.offset, .size = end - first.offset };
    }

    fn advance(words: *Words) void {
        words.first = words.after;
        words.after = words.read_unit();
    }

    fn read_character(words: *Words) ?Character {
        const character = words.reader.next() orelse return null;
        return .{ .offset = character.offset, .properties = unicode.lookup(character.code) };
    }

    fn read_unit(words: *Words) Unit {
        const first = words.pending orelse return .edge;
        var unit: Unit = .{
            .class = first.properties.word,
            .offset = first.offset,
            .pictograph = first.properties.pictograph,
            .ends_with_joiner = first.properties.word == .zwj,
        };
        words.pending = words.read_character();
        if (unit.ends_line()) return unit;
        while (words.pending) |character| {
            const class = character.properties.word;
            if (class != .extend and class != .format and class != .zwj) break;
            unit.is_extended = true;
            unit.ends_with_joiner = class == .zwj;
            words.pending = words.read_character();
        }
        return unit;
    }

    /// All but the rules about flags. `before` is the unit before `left`, in the same word: the
    /// rules that look at it never reach across a boundary.
    fn is_boundary(words: *const Words, before: Unit, left: Unit, right: Unit) bool {
        if (left.class == .cr and right.class == .lf) return false;
        if (left.ends_line() or right.ends_line()) return true;
        if (left.ends_with_joiner and right.pictograph) return false;
        if (left.class == .w_seg_space and right.class == .w_seg_space) return left.is_extended;

        const after = words.after;
        if (left.is_letter()) {
            if (right.is_letter() or right.class == .numeric) return false;
            if (right.joins_letters() and after.is_letter()) return false;
            if (right.class == .extend_num_let) return false;
        }
        if (left.class == .hebrew_letter) {
            if (right.class == .single_quote) return false;
            const is_inside = after.class == .hebrew_letter;
            if (right.class == .double_quote and is_inside) return false;
        }
        if (left.class == .numeric) {
            if (right.class == .numeric or right.is_letter()) return false;
            const is_inside = after.class == .numeric;
            if (right.joins_digits() and is_inside) return false;
            if (right.class == .extend_num_let) return false;
        }
        if (before.is_letter() and left.joins_letters() and right.is_letter()) return false;
        if (before.class == .hebrew_letter and left.class == .double_quote) {
            if (right.class == .hebrew_letter) return false;
        }
        if (before.class == .numeric and left.joins_digits() and right.class == .numeric) {
            return false;
        }
        if (left.class == .katakana) {
            if (right.class == .katakana or right.class == .extend_num_let) return false;
        }
        if (left.class == .extend_num_let) {
            if (right.class == .extend_num_let or right.class == .katakana) return false;
            if (right.is_letter() or right.class == .numeric) return false;
        }
        return true;
    }
};

fn expect_words(expected: []const []const u8, bytes: []const u8) !void {
    var words: Words = .init(bytes);
    for (expected) |text| {
        const word = words.next() orelse return error.TooFew;
        try std.testing.expectEqualStrings(text, bytes[word.offset..][0..word.size]);
    }
    try std.testing.expectEqual(null, words.next());
}

test "word: nothing, one, and what is between them" {
    try expect_words(&.{}, "");
    try expect_words(&.{"\xff"}, "\xff");
    const expected = [_][]const u8{ "I", " ", "can't", "  ", "pay", " ", "$", "3.14", "." };
    try expect_words(&expected, "I can't  pay $3.14.");
}
