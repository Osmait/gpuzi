//! What a person takes for one character, such as a letter with its accents or a family of emoji:
//! the extended grapheme clusters of UAX #29. The cursor never stops inside one.

const std = @import("std");
const properties = @import("properties.zig");
const unicode = @import("unicode.zig");
const Utf8 = @import("utf8.zig").Utf8;

const Class = properties.GraphemeClass;

pub const Grapheme = struct {
    /// In bytes. A text with nothing but marks is one grapheme, so the size has no limit.
    offset: u32,
    size: u32,
};

/// Reads each character once and keeps none.
pub const Graphemes = struct {
    reader: Utf8,
    /// The first character of the next grapheme, which was already read to end the one before.
    first: ?Character,
    /// Of what is before `first`, also when that is of another grapheme.
    conjunct: Conjunct = .none,

    /// The last characters are a consonant and marks, and then also a linker (GB9c).
    const Conjunct = enum {
        none,
        open,
        linked,

        fn after(before: Conjunct, entry: properties.Properties) Conjunct {
            return switch (entry.conjunct) {
                .none => .none,
                .consonant => .open,
                .extend => before,
                .linker => if (before == .none) .none else .linked,
            };
        }
    };

    const Character = struct { offset: u32, properties: properties.Properties };

    /// What the rules remember of the grapheme, up to its last character.
    const State = struct {
        last: Class,
        conjunct: Conjunct,
        /// They are a pictograph and marks, and then also a joiner (GB11).
        pictograph: enum { none, open, joined },
        /// An odd number of regional indicators ends here (GB12 and GB13).
        flag_is_open: bool,

        fn start(entry: properties.Properties, conjunct: Conjunct) State {
            return .{
                .last = entry.grapheme,
                .conjunct = conjunct.after(entry),
                .pictograph = if (entry.pictograph) .open else .none,
                .flag_is_open = entry.grapheme == .regional_indicator,
            };
        }

        fn add(state: *State, entry: properties.Properties) void {
            const before = state.*;
            state.* = .start(entry, before.conjunct);
            if (before.pictograph == .open) {
                if (entry.grapheme == .extend) state.pictograph = .open;
                if (entry.grapheme == .zwj) state.pictograph = .joined;
            }
            if (before.flag_is_open) state.flag_is_open = false;
        }
    };

    pub fn init(bytes: []const u8) Graphemes {
        var graphemes: Graphemes = .{ .reader = .init(bytes), .first = null };
        graphemes.first = graphemes.read();
        return graphemes;
    }

    pub fn next(graphemes: *Graphemes) ?Grapheme {
        const first = graphemes.first orelse return null;
        var state: State = .start(first.properties, graphemes.conjunct);
        graphemes.first = graphemes.read();
        while (graphemes.first) |character| {
            if (is_boundary(state, character.properties)) break;
            state.add(character.properties);
            graphemes.first = graphemes.read();
        }
        graphemes.conjunct = state.conjunct;
        const end = if (graphemes.first) |character| character.offset else graphemes.reader.offset;
        return .{ .offset = first.offset, .size = end - first.offset };
    }

    fn read(graphemes: *Graphemes) ?Character {
        const character = graphemes.reader.next() orelse return null;
        return .{ .offset = character.offset, .properties = unicode.lookup(character.code) };
    }

    fn is_boundary(state: State, entry: properties.Properties) bool {
        const left = state.last;
        const right = entry.grapheme;
        // Two characters with nothing special, which is most of the text.
        if (left == .other and right == .other and state.conjunct != .linked) return true;
        // GB3 to GB5.
        if (left == .cr and right == .lf) return false;
        if (left == .control or left == .cr or left == .lf) return true;
        if (right == .control or right == .cr or right == .lf) return true;
        const is_syllable = switch (left) {
            .l => right == .l or right == .v or right == .lv or right == .lvt,
            .lv, .v => right == .v or right == .t,
            .lvt, .t => right == .t,
            else => false,
        };
        if (is_syllable) return false;
        // GB9, GB9a and GB9b.
        if (right == .extend or right == .zwj or right == .spacing_mark) return false;
        if (left == .prepend) return false;
        if (state.conjunct == .linked and entry.conjunct == .consonant) return false;
        if (state.pictograph == .joined and entry.pictograph) return false;
        return !(state.flag_is_open and right == .regional_indicator);
    }
};

fn expect_sizes(expected: []const u32, bytes: []const u8) !void {
    var graphemes: Graphemes = .init(bytes);
    var offset: u32 = 0;
    for (expected) |size| {
        const grapheme: Grapheme = .{ .offset = offset, .size = size };
        try std.testing.expectEqual(grapheme, graphemes.next());
        offset += size;
    }
    try std.testing.expectEqual(null, graphemes.next());
    try std.testing.expectEqual(bytes.len, offset);
}

test "grapheme: nothing, one, and what a person takes for one" {
    try expect_sizes(&.{}, "");
    try expect_sizes(&.{1}, "a");
    try expect_sizes(&.{ 1, 2, 1 }, "\xff\r\na");
    try expect_sizes(&.{ 3, 25 }, "e\u{301}👩‍👩‍👧‍👦");
    // Two flags, and half of one.
    try expect_sizes(&.{ 8, 8, 4 }, "🇩🇴🇪🇸🇩");
}

test "grapheme: only two consonants with a linker between them are one" {
    try expect_sizes(&.{9}, "\u{915}\u{94d}\u{915}");
    try expect_sizes(&.{15}, "\u{915}\u{94d}\u{94d}\u{200d}\u{915}");
    // After a letter of others, or after nothing, there is nobody to join.
    try expect_sizes(&.{ 4, 3 }, "a\u{94d}\u{915}");
    try expect_sizes(&.{ 3, 3 }, "\u{94d}\u{915}");
    try expect_sizes(&.{ 6, 3 }, "\u{915}\u{93f}\u{915}");
    // This linker is no mark, so it starts another one, and still joins what is around it.
    try expect_sizes(&.{ 3, 6 }, "\u{915}\u{1cf5}\u{915}");
}
