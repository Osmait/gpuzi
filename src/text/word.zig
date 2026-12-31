//! Splits a text into words and what is between them: the default rules of UAX #29. A double click
//! selects one of these pieces, and the keys that move by words stop at them.
//!
//! Spaces and punctuation are pieces too. Languages without spaces need a dictionary, which is not
//! here: each Chinese character is a piece.

const std = @import("std");
const properties = @import("properties.zig");
const stdx = @import("stdx");
const unicode = @import("unicode.zig");
const utf8 = @import("utf8.zig");
const Utf8 = utf8.Utf8;

const Class = properties.WordClass;

pub const Word = struct {
    /// In bytes.
    offset: u32,
    size: u32,
};

/// Whether a piece says something. Between two words there are pieces too: spaces, commas, quotes.
pub fn is_word(piece: []const u8) bool {
    var reader: Utf8 = .init(piece);
    return while (reader.next()) |character| {
        const code = character.code;
        if (code >= 0x80) {
            if (!is_space(code) and !is_sign(code)) break true;
        } else if (std.ascii.isAlphanumeric(@intCast(code)) or code == '_') break true;
    } else false;
}

/// White_Space of Unicode beyond ASCII. Text that is copied from a page often has some.
fn is_space(code: u21) bool {
    return switch (code) {
        0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => true,
        else => false,
    };
}

/// Beyond ASCII, what opens, closes, ends or joins: quotes, `¿`, dashes and the full stops of any
/// script. Letters, digits and emoji are in other classes of both tables.
fn is_sign(code: u21) bool {
    const found = unicode.lookup(code);
    switch (found.word) {
        // Alone they are no word, as the quotes of Hebrew.
        .mid_letter, .mid_num, .mid_num_let, .single_quote, .double_quote => return true,
        else => {},
    }
    return switch (found.line) {
        .op, .cl, .cp, .qu, .ex, .is, .in, .sy, .b2, .ba, .bb, .hh, .hy, .gl => true,
        else => false,
    };
}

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
        return is_letter_class(unit.class);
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

/// A place before `offset` where a word starts whatever comes before, or the start of the text, to
/// read a long text from there. It is never far when there are words: the two characters around a
/// place say it, and at most one more before a sign.
pub fn start_before(bytes: []const u8, offset: u32) u32 {
    var at = offset -| 1;
    while (at > 0) : (at -= 1) if (is_start(bytes, at)) return at;
    return 0;
}

fn is_start(bytes: []const u8, at: u32) bool {
    const left = bytes[at - 1];
    const right = bytes[at];
    if (left == '\n') return true;
    // Most of a text is this, so nothing is looked up for it. Nobody looks for a sign.
    const is_plain = std.ascii.isAlphanumeric(right) or right == '_';
    if (right < 0x80 and !is_plain) return false;
    if (is_plain and std.ascii.isAlphanumeric(left)) return false;
    var reader: Utf8 = .init(bytes[at..]);
    const next = unicode.lookup(reader.next().?.code);
    if (is_ignored(next.word)) return false;
    const last = Base.before(bytes, at) orelse return false;
    if (last.ends_with_joiner and next.pictograph) return false;
    if (is_apart(last.class, next.word)) return true;
    // A sign joins what is on both sides of it, when it is of the same kind.
    switch (last.class) {
        .mid_num, .mid_letter, .mid_num_let, .single_quote, .double_quote => {},
        else => return false,
    }
    if (last.offset == 0) return true;
    const far = Base.before(bytes, last.offset) orelse return false;
    if (is_ignored(far.class)) return false;
    if (last.class == .double_quote) return far.class != .hebrew_letter;
    return !(is_letter_class(far.class) and is_letter_class(next.word)) and
        !(far.class == .numeric and next.word == .numeric);
}

/// The character before a place, without what WB4 ignores after it.
const Base = struct {
    class: Class,
    offset: u32,
    ends_with_joiner: bool,

    /// Null when what is there is not UTF-8.
    fn before(bytes: []const u8, at: u32) ?Base {
        var end = at;
        var ends_with_joiner = false;
        while (true) {
            const character = utf8.read_before(bytes, end) orelse return null;
            const class = unicode.lookup(character.code).word;
            if (end == at) ends_with_joiner = class == .zwj;
            end = character.offset;
            if (end > 0 and is_ignored(class)) continue;
            return .{ .class = class, .offset = end, .ends_with_joiner = ends_with_joiner };
        }
    }
};

fn is_ignored(class: Class) bool {
    return class == .extend or class == .format or class == .zwj;
}

fn is_letter_class(class: Class) bool {
    return class == .a_letter or class == .hebrew_letter;
}

/// Whether these two are never in the same word, whatever is around them. The same rules as
/// `Words.is_boundary`, for when what is before and after is not known.
fn is_apart(left: Class, right: Class) bool {
    if (right == .lf) return left != .cr;
    if (right == .cr or right == .newline) return true;
    return switch (left) {
        .cr, .lf, .newline, .other => true,
        .extend, .format, .zwj => false,
        .w_seg_space, .regional_indicator => right != left,
        .double_quote => right != .hebrew_letter,
        .mid_num => right != .numeric,
        .mid_letter => !is_letter_class(right),
        .mid_num_let, .single_quote => !is_letter_class(right) and right != .numeric,
        .katakana => right != .katakana and right != .extend_num_let,
        .a_letter, .hebrew_letter, .numeric => switch (right) {
            .other, .w_seg_space, .regional_indicator, .katakana => true,
            else => false,
        },
        .extend_num_let => switch (right) {
            .other, .w_seg_space, .regional_indicator => true,
            else => false,
        },
    };
}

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

test "word: a word is looked for from the closest place where one surely starts" {
    // After an end of line, whatever comes after it.
    try std.testing.expectEqual(3, start_before("ab\n,,,", 6));
    try std.testing.expectEqual(3, start_before("ab\n\u{301}", 5));
    try std.testing.expectEqual(3, start_before("ab cd", 5));
    try std.testing.expectEqual(0, start_before("ab.cd", 5));
    // A comma joins numbers and no letters, and a point only what is of the same kind.
    try std.testing.expectEqual(3, start_before("ab,cd", 5));
    try std.testing.expectEqual(0, start_before("12,34", 5));
    try std.testing.expectEqual(3, start_before("12.cd", 5));
}

test "word: a long text is read from near the place, and it finds the same" {
    const parts = [_][]const u8{
        "a",        "9",        " ",      ".",
        "'",        "_",        "\n",     "\r\n",
        "\"",       ",",        ":",
        "слово",
        "مرحبا",
        "汉",
        "，",
        "한국",
        "カ",
        "א",
        "🇩🇴",
        "👩‍👧",
        "\u{301}",  "\u{200d}", "\u{ad}", "\u{3000}",
        "\u{2003}", "\xff",     "\xd0",   "\x80",
    };
    for (0..4_000) |seed| {
        var prng: stdx.Prng = .init(seed);
        var room: [512]u8 = undefined;
        var size: u32 = 0;
        for (0..12) |_| {
            const part = parts[prng.below(parts.len)];
            @memcpy(room[size..][0..part.len], part);
            size += @intCast(part.len);
        }
        const bytes = room[0..size];
        for (1..size + 1) |place| {
            const start = start_before(bytes, @intCast(place));
            try std.testing.expect(start < place);
            var whole: Words = .init(bytes);
            var each = whole.next().?;
            while (each.offset < start) each = whole.next().?;
            var near: Words = .init(bytes[start..]);
            while (near.next()) |found| : (each = whole.next() orelse break) {
                try std.testing.expectEqual(each.offset, start + found.offset);
                try std.testing.expectEqual(each.size, found.size);
            }
        }
    }
}

test "word: what says something is a word, in any alphabet, and a space or a sign is not" {
    const words = [_][]const u8{
        "one",       "x86", "_", "7",
        "ñu",
        "l·l",
        "слово",
        "שׁ״ס",
        "كلمة",
        "क्षि",
        "中",
        "カ",
        "ไทย",
        "한글",
        "Ω",
        "½",
        "٣",
        "👍",
        "👩‍👧",
        "€",
        "🇪🇸",
        "\u{1F600}",
    };
    for (words) |word| {
        errdefer std.debug.print("{s}\n", .{word});
        try std.testing.expect(is_word(word));
    }
    const others = [_][]const u8{
        "",   " ",      ",",        "...",      "\"",
        "“",
        "”",
        "„",
        "«",
        "»",
        "…",
        "—",
        "¿",
        "¡",
        "。",
        "、",
        "「",
        "！",
        "،",
        "؟",
        "।",
        "״",
        "·",
        "’",
        "\n", "\u{a0}", "\u{2011}", "\u{3000}",
    };
    for (others) |other| {
        errdefer std.debug.print("{s}\n", .{other});
        try std.testing.expect(!is_word(other));
    }
}
