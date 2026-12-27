//! What a person takes for one character, such as a letter with its accents or a family of emoji:
//! the extended grapheme clusters of UAX #29. The cursor never stops inside one.

const std = @import("std");
const properties = @import("properties.zig");
const stdx = @import("stdx");
const unicode = @import("unicode.zig");
const utf8 = @import("utf8.zig");
const Utf8 = utf8.Utf8;

const assert = stdx.assert;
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

    const Character = struct { offset: u32, properties: properties.Properties };

    /// What the rules remember of the grapheme, up to its last character.
    const State = struct {
        last: Class,
        /// The last characters are a linker and what may follow it (GB9c).
        is_linked: bool,
        /// They are a pictograph and marks, and then also a joiner (GB11).
        pictograph: enum { none, open, joined },
        /// An odd number of regional indicators ends here (GB12 and GB13).
        flag_is_open: bool,

        fn start(entry: properties.Properties) State {
            return .{
                .last = entry.grapheme,
                .is_linked = entry.conjunct == .linker,
                .pictograph = if (entry.pictograph) .open else .none,
                .flag_is_open = entry.grapheme == .regional_indicator,
            };
        }

        fn add(state: *State, entry: properties.Properties) void {
            const before = state.*;
            state.* = .start(entry);
            if (entry.conjunct == .extend) state.is_linked = before.is_linked;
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
        var state: State = .start(first.properties);
        graphemes.first = graphemes.read();
        while (graphemes.first) |character| {
            if (is_boundary(state, character.properties)) break;
            state.add(character.properties);
            graphemes.first = graphemes.read();
        }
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
        if (left == .other and right == .other and !state.is_linked) return true;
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
        if (state.is_linked and entry.conjunct == .consonant) return false;
        if (state.pictograph == .joined and entry.pictograph) return false;
        return !(state.flag_is_open and right == .regional_indicator);
    }
};

/// A place before `offset` where a grapheme starts whatever comes before, to read a long text from
/// there instead of from its start. It is the nearest one that two characters are enough to know.
pub fn start_before(bytes: []const u8, offset: u32) u32 {
    assert(offset > 0 and offset <= bytes.len);
    var at = offset - 1;
    while (at > 0) : (at -= 1) if (is_start(bytes, at)) return at;
    return 0;
}

fn is_start(bytes: []const u8, at: u32) bool {
    const left = bytes[at - 1];
    const right = bytes[at];
    // Nothing of ASCII joins what is next to it, but for the two that end a line.
    if (left < 0x80 and right < 0x80) return left != '\r' or right != '\n';
    const before = utf8.read_before(bytes, at) orelse return false;
    var after: Utf8 = .init(bytes[at..]);
    const last = unicode.lookup(before.code);
    // What is before that one is not known, so it is what would join the most.
    return Graphemes.is_boundary(.{
        .last = last.grapheme,
        .is_linked = last.conjunct == .linker or last.conjunct == .extend,
        .pictograph = if (last.grapheme == .zwj) .joined else .none,
        .flag_is_open = last.grapheme == .regional_indicator,
    }, unicode.lookup(after.next().?.code));
}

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

test "grapheme: a linker joins the consonant after it, whatever is before" {
    // Unicode 18 does not ask for a consonant before the linker, as the versions before it did.
    try expect_sizes(&.{9}, "\u{915}\u{94d}\u{915}");
    try expect_sizes(&.{7}, "a\u{94d}\u{915}");
    try expect_sizes(&.{6}, "\u{94d}\u{915}");
    try expect_sizes(&.{ 6, 3 }, "\u{915}\u{93f}\u{915}");
}

test "grapheme: a long text is read from near the place, and it finds the same" {
    const parts = [_][]const u8{
        "a",        "9",         " ",         "\r",      "\n",   "\r\n",
        "é",
        "e\u{301}",
        "👍🏽",
        "👩‍👧",
        "🇩🇴",
        "漢",
        "한",
        "ᄒ",
        "ᅡ",
        "\u{200d}", "\u{600}",   "\u{94d}",   "\u{915}", "\xff", "\xe2",
        // Linkers that are no marks.
        "\u{1cf5}", "\u{11a3a}", "\u{11a0b}", "\x80",
    };
    for (0..2_000) |seed| {
        var prng: stdx.Prng = .init(seed);
        var room: [128]u8 = undefined;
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
            var whole: Graphemes = .init(bytes);
            var each = whole.next().?;
            while (each.offset < start) each = whole.next().?;
            var near: Graphemes = .init(bytes[start..]);
            while (near.next()) |found| : (each = whole.next() orelse break) {
                try std.testing.expectEqual(each.offset, start + found.offset);
                try std.testing.expectEqual(each.size, found.size);
            }
        }
    }
    // However long it is, only what is next to the place is looked at.
    const letters = [_][]const u8{
        "a",
        "ñ",
        "漢",
        "م",
        "👍",
        "e\u{301}",
        "한",
        "क\u{93f}",
        "\u{1112}\u{1161}",
    };
    for (letters) |letter| {
        var room: [4_096]u8 = undefined;
        const count: u32 = @intCast(room.len / letter.len);
        for (0..count) |index| @memcpy(room[index * letter.len ..][0..letter.len], letter);
        const size: u32 = @intCast(count * letter.len);
        try std.testing.expectEqual(size - letter.len, start_before(room[0..size], size));
    }
}

test "grapheme: what goes on with a conjunct never starts a grapheme" {
    // `State` forgets the linker where a grapheme ends, and this is why it can.
    for (0..properties.codes_count) |code| {
        const entry = unicode.lookup(@intCast(code));
        if (entry.conjunct != .extend) continue;
        try std.testing.expect(entry.grapheme == .extend or entry.grapheme == .zwj);
    }
}
