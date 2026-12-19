//! Which characters are drawn as emoji, in color, and which as text. Both have the same codes: a
//! heart can be either. UTS #51 gives the default of each one and how a text changes it.

const std = @import("std");
const properties = @import("properties.zig");
const unicode = @import("unicode.zig");
const Utf8 = @import("utf8.zig").Utf8;

/// Variation selectors 15 and 16, which ask for one or the other.
const wants_text = 0xfe0e;
const wants_emoji = 0xfe0f;
const joiner = 0x200d;

/// Whether one grapheme, as `Graphemes` gives it, should be drawn with a font of emoji. The whole
/// grapheme goes to the same font, because the font joins its characters into one picture.
///
/// It does not know which flags and families exist. A font that lacks one draws its pieces.
pub fn is_emoji(grapheme: []const u8) bool {
    var reader: Utf8 = .init(grapheme);
    const first = reader.next() orelse return false;
    const entry = unicode.lookup(first.code);
    // Digits are in here too, because of the keycaps.
    if (!entry.emoji) return false;
    var before_joiner = false;
    var is_second = true;
    while (reader.next()) |character| {
        if (is_second) {
            if (character.code == wants_text) return false;
            if (character.code == wants_emoji) return true;
            const is_modifier = unicode.lookup(character.code).emoji_modifier;
            if (entry.emoji_modifier_base and is_modifier) return true;
        }
        is_second = false;
        // Two emoji joined are one picture, also when somebody forgot the selectors.
        if (before_joiner and unicode.lookup(character.code).emoji) return true;
        before_joiner = character.code == joiner;
    }
    return entry.emoji_presentation;
}

test "emoji: the same characters as text and as emoji" {
    const expect = std.testing.expect;
    try expect(!is_emoji(""));
    try expect(!is_emoji("a"));
    try expect(!is_emoji("1"));
    try expect(is_emoji("1\u{fe0f}\u{20e3}"));
    try expect(!is_emoji("a\u{fe0f}"));
    try expect(is_emoji("😀"));
    try expect(!is_emoji("😀\u{fe0e}"));
    try expect(!is_emoji("❤"));
    try expect(is_emoji("❤\u{fe0f}"));
    try expect(is_emoji("❤\u{200d}🔥"));
    try expect(is_emoji("☝🏽"));
    try expect(is_emoji("🇩🇴"));
}
