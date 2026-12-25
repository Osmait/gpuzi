//! Breaks a text in lines, and puts the glyphs of a line in the order in which they are seen.
//! Lengths are in em.

const std = @import("std");
const stdx = @import("stdx");
const glyph_store = @import("glyph_store.zig");
const Chain = glyph_store.Chain;
const Cursor = glyph_store.Cursor;
const Glyph = glyph_store.Glyph;
const GlyphStore = glyph_store.GlyphStore;
const assert = stdx.assert;

/// A line with more glyphs than this ends there. It would be wider than any screen, and only a
/// field where somebody writes moves to show the rest.
pub const line_glyphs_max = 16_384;

/// Asking for exactly the width of a text must give one line, also when the number comes back from
/// the layout with other roundings. At 14 pixels this is a hundredth of one.
const tolerance = 0.001;

pub const Line = struct {
    start: Cursor,
    /// Without the spaces at its end, which take no room.
    count: u32,
    width: f32,
    is_right_to_left: bool,
    /// Where it starts in the text, in bytes.
    offset: u32,
    /// With the spaces at its end, where a person may still write.
    count_whole: u32 = 0,
    /// It ends where a word is cut, and its last glyph is a soft hyphen that is seen.
    has_hyphen: bool = false,
};

pub const Lines = struct {
    cursor: Cursor,
    width: f32,
    offset: u32 = 0,
    /// Whether a word that does not fit alone goes on in the next line.
    breaks_words: bool = false,

    /// A line that could end somewhere, and what follows it.
    const End = struct { line: Line, rest: Cursor, offset: u32 };

    pub fn init(cursor: Cursor, width: f32) Lines {
        assert(width >= 0);
        return .{ .cursor = cursor, .width = width };
    }

    /// Takes as many words as fit. A word that does not fit alone sticks out, as in CSS, or is
    /// broken. Every line has at least one letter, even if not even that one fits.
    pub fn next(lines: *Lines) ?Line {
        var line: Line = .{
            .start = lines.cursor,
            .count = 0,
            .width = 0,
            .is_right_to_left = false,
            .offset = lines.offset,
        };
        // The line as it would be if it ended at the last place where it can, and what follows.
        var ended: ?End = null;
        // The same before the last letter, if words may be broken.
        var letter: ?End = null;
        var cursor = lines.cursor;
        var offset = lines.offset;
        var width: f32 = 0;
        for (0..line_glyphs_max) |index| {
            const before = cursor;
            const glyph = cursor.next() orelse {
                lines.cursor = cursor;
                lines.offset = offset;
                return if (index == 0) null else line;
            };
            if (lines.breaks_words and glyph.size > 0 and index > 0) {
                letter = .{ .line = line, .rest = before, .offset = offset };
            }
            offset += glyph.size;
            // It goes as the paragraph where it starts.
            if (index == 0) line.is_right_to_left = glyph.flags.is_right_to_left;
            width += glyph.advance;
            if (!glyph.flags.is_space) {
                if (width > lines.width + tolerance) if (ended orelse letter) |end| {
                    lines.cursor = end.rest;
                    lines.offset = end.offset;
                    return end.line;
                };
                line.count = @intCast(index + 1);
                // A glyph may go back, and then the line is as wide as before it.
                line.width = @max(line.width, width);
            }
            line.count_whole = @intCast(index + 1);
            if (glyph.flags.must_end) break;
            if (glyph.flags.may_end) {
                var end: End = .{ .line = line, .rest = cursor, .offset = offset };
                if (glyph.flags.is_soft_hyphen) {
                    const whole = width + glyph.shown_hyphen().advance;
                    // The hyphen has to fit too, if there is another place.
                    if (whole > lines.width + tolerance and ended != null) continue;
                    end.line.width = @max(line.width, whole);
                    end.line.has_hyphen = true;
                }
                ended = end;
            }
        }
        lines.cursor = cursor;
        lines.offset = offset;
        return line;
    }
};

/// As many letters of a line as fit in `width`, from its start and without the spaces after them.
/// No letter is cut between its glyphs.
pub fn shortened(line: Line, width: f32) Line {
    var result = line;
    result.count = 0;
    result.width = 0;
    result.has_hyphen = false;
    // What there is up to the letter that is being read.
    var whole: struct { count: u32 = 0, width: f32 = 0 } = .{};
    var cursor = line.start;
    var reached: f32 = 0;
    for (0..line.count) |index| {
        const glyph = cursor.next().?;
        if (glyph.size > 0) {
            result.count = whole.count;
            result.width = whole.width;
        }
        reached += glyph.advance;
        if (reached > width + tolerance) break;
        if (glyph.flags.is_space) continue;
        whole = .{ .count = @intCast(index + 1), .width = @max(whole.width, reached) };
    } else {
        result.count = whole.count;
        result.width = whole.width;
    }
    result.count_whole = result.count;
    return result;
}

/// The same from its end: what is left of a line without its first letters. It starts with a letter
/// that is not a space.
pub fn shortened_before(line: Line, width: f32) Line {
    assert(!line.has_hyphen);
    var cursor = line.start;
    var left: f32 = 0;
    for (0..line.count) |_| left += cursor.next().?.advance;
    var result = line;
    for (0..line.count) |index| {
        const gone: u32 = @intCast(index);
        var next = result.start;
        const glyph = next.next().?;
        if (glyph.size > 0 and !glyph.flags.is_space and left <= width + tolerance) {
            result.count = line.count - gone;
            result.count_whole = @max(line.count, line.count_whole) - gone;
            result.width = left;
            return result;
        }
        left -= glyph.advance;
        result.offset += glyph.size;
        result.start = next;
    }
    result.count = 0;
    result.count_whole = 0;
    result.width = 0;
    return result;
}

pub const Widths = struct {
    min: f32,
    max: f32,
    /// How many lines there are when nothing has to be cut.
    lines: u32,

    /// Whether `Lines` cuts nothing at this width. No line is wider than `max` at any point.
    pub fn have_room(of: Widths, width: f32) bool {
        return of.max <= width + tolerance;
    }
};

/// The widest piece that cannot be cut, which is a word or a letter, and the widest line when
/// nothing has to be cut.
pub fn widths(start: Cursor, breaks_words: bool) Widths {
    var result: Widths = .{ .min = 0, .max = 0, .lines = 0 };
    var narrow: Lines = .init(start, 0);
    narrow.breaks_words = breaks_words;
    while (narrow.next()) |line| result.min = @max(result.min, line.width);
    var wide: Lines = .init(start, std.math.floatMax(f32));
    while (wide.next()) |line| {
        result.max = @max(result.max, line.width);
        result.lines += 1;
    }
    return result;
}

pub fn count(all: Lines) u32 {
    var lines = all;
    var result: u32 = 0;
    while (lines.next()) |_| result += 1;
    return result;
}

/// The glyphs of a line from left to right: rule L2 of the algorithm for directions of Unicode.
/// The result is good while `storage` does not change.
pub fn visual(line: Line, storage: *[line_glyphs_max]Glyph) []const Glyph {
    const glyphs = storage[0..line.count];
    var cursor = line.start;
    for (glyphs) |*glyph| glyph.* = cursor.next().?.*;
    if (line.has_hyphen) glyphs[glyphs.len - 1] = glyphs[glyphs.len - 1].shown_hyphen();
    reorder(Glyph, glyphs);
    return glyphs;
}

/// `Item` is anything with a level.
pub fn reorder(comptime Item: type, items: []Item) void {
    var highest: u8 = 0;
    var lowest_odd: u8 = std.math.maxInt(u8);
    for (items) |item| {
        highest = @max(highest, item.level);
        if (item.level % 2 == 1) lowest_odd = @min(lowest_odd, item.level);
    }
    if (lowest_odd > highest) return;
    var level = highest;
    while (level >= lowest_odd) : (level -= 1) reverse_from(Item, items, level);
}

/// Turns around every stretch with this level or a higher one.
fn reverse_from(comptime Item: type, glyphs: []Item, level: u8) void {
    assert(level > 0);
    var first: ?u32 = null;
    for (glyphs, 0..) |glyph, index| {
        if (glyph.level >= level) {
            if (first == null) first = @intCast(index);
            continue;
        }
        if (first) |start| std.mem.reverse(Item, glyphs[start..index]);
        first = null;
    }
    if (first) |start| std.mem.reverse(Item, glyphs[start..]);
}

const testing = std.testing;

/// Each letter is a glyph of width 1. After a space or a hyphen a line may end, and after `|` it
/// has to. Capital letters are read from right to left, and digits among them are not.
const Sample = struct {
    store: GlyphStore,
    chain: Chain,

    fn init(text: []const u8) !Sample {
        var store: GlyphStore = try .init(testing.allocator, 200);
        var glyphs: [200]Glyph = undefined;
        for (text, glyphs[0..text.len]) |letter, *glyph| glyph.* = .{
            .name = .{ .index = letter, .font = 0 },
            .advance = 1,
            .x = 0,
            .y = 0,
            .flags = .{
                .is_space = letter == ' ' or letter == '|',
                .may_end = letter == ' ' or letter == '-',
                .must_end = letter == '|',
            },
            .level = switch (letter) {
                'A'...'Z' => 1,
                '0'...'9' => 2,
                else => 0,
            },
            .size = 1,
        };
        return .{ .chain = store.add(glyphs[0..text.len]), .store = store };
    }

    fn deinit(sample: *Sample) void {
        sample.store.deinit(testing.allocator);
    }

    fn expect_lines(sample: *const Sample, width: f32, expected: []const []const u8) !void {
        var lines: Lines = .init(sample.store.cursor(sample.chain), width);
        var storage: [line_glyphs_max]Glyph = undefined;
        for (expected) |text| {
            const line = lines.next() orelse return error.TooFewLines;
            const glyphs = visual(line, &storage);
            try testing.expectEqual(text.len, glyphs.len);
            for (text, glyphs) |letter, glyph| try testing.expectEqual(letter, glyph.name.index);
            try testing.expectEqual(@as(f32, @floatFromInt(text.len)), line.width);
        }
        try testing.expectEqual(null, lines.next());
        const all: Lines = .init(sample.store.cursor(sample.chain), width);
        try testing.expectEqual(expected.len, count(all));
    }
};

test "lines: words go to the next line, and spaces at the end take no room" {
    var sample: Sample = try .init("one two  three-four");
    defer sample.deinit();
    try sample.expect_lines(100, &.{"one two  three-four"});
    try sample.expect_lines(13, &.{ "one two", "three-four" });
    try sample.expect_lines(7, &.{ "one two", "three-", "four" });
    try sample.expect_lines(6.99, &.{ "one", "two", "three-", "four" });
    // Less than any word: each one sticks out alone.
    try sample.expect_lines(0, &.{ "one", "two", "three-", "four" });
}

test "lines: a word that does not fit alone is broken between two letters, if that is wanted" {
    var sample: Sample = try .init("a lonely  word|no");
    defer sample.deinit();
    const start = sample.store.cursor(sample.chain);
    for ([_]f32{ 4, 0 }, [_][]const []const u8{
        &.{ "a", "lone", "ly", "word", "no" },
        &.{ "a", "l", "o", "n", "e", "l", "y", "w", "o", "r", "d", "n", "o" },
    }) |width, expected| {
        var lines: Lines = .init(start, width);
        lines.breaks_words = true;
        try testing.expectEqual(expected.len, count(lines));
        var storage: [line_glyphs_max]Glyph = undefined;
        var offset: u32 = 0;
        for (expected) |text| {
            const line = lines.next().?;
            try testing.expectEqual(offset, line.offset);
            offset += line.count_whole;
            const glyphs = visual(line, &storage);
            try testing.expectEqual(text.len, glyphs.len);
            for (text, glyphs) |letter, glyph| try testing.expectEqual(letter, glyph.name.index);
        }
        try testing.expectEqual(null, lines.next());
    }
    try testing.expectEqual(1, widths(start, true).min);
    try testing.expectEqual(6, widths(start, false).min);
}

test "lines: the widths are those of the widest word and of the widest line" {
    var sample: Sample = try .init("one two|a  lonely  |b");
    defer sample.deinit();
    const result = widths(sample.store.cursor(sample.chain), false);
    try testing.expectEqual(Widths{ .min = 6, .max = 9, .lines = 3 }, result);
    try sample.expect_lines(result.max, &.{ "one two", "a  lonely", "b" });
    var nothing: Sample = try .init("");
    defer nothing.deinit();
    const empty = widths(nothing.store.cursor(nothing.chain), false);
    try testing.expectEqual(Widths{ .min = 0, .max = 0, .lines = 0 }, empty);
    try nothing.expect_lines(5, &.{});
}

test "lines: a text that has room has the lines that were counted before" {
    const advances = [_]f32{ 1, 1, 1, -2.5, 1, 1, 1, 1, 1, 1 };
    var store: GlyphStore = try .init(testing.allocator, 16);
    defer store.deinit(testing.allocator);
    var glyphs: [advances.len]Glyph = undefined;
    for (&glyphs, advances, 0..) |*glyph, advance, index| glyph.* = .{
        .name = .{ .index = 1, .font = 0 },
        .advance = advance,
        .x = 0,
        .y = 0,
        .flags = .{ .may_end = index % 2 == 1, .must_end = index == 4 },
        .level = 0,
    };
    const start = store.cursor(store.add(&glyphs));
    const result = widths(start, false);
    // The fourth glyph goes back over the others, and they still need their room.
    try testing.expectEqual(5, result.max);
    var seen: [2]u32 = @splat(0);
    for (0..80) |step| {
        const width = @as(f32, @floatFromInt(step)) / 10;
        const has_room = result.have_room(width);
        seen[@intFromBool(has_room)] += 1;
        if (has_room) try testing.expectEqual(result.lines, count(.init(start, width)));
    }
    for (seen) |times| try testing.expect(times > 0);
}

test "lines: an empty line in the middle is a line" {
    var sample: Sample = try .init("a||b|");
    defer sample.deinit();
    try sample.expect_lines(5, &.{ "a", "", "b" });
}

test "lines: what is read from right to left is turned around inside each line" {
    var sample: Sample = try .init("ab CD EF gh");
    defer sample.deinit();
    try sample.expect_lines(100, &.{"ab DC FE gh"});
    try sample.expect_lines(5, &.{ "ab DC", "FE gh" });
    // A number keeps its order among them.
    var number: Sample = try .init("xAB12CDy");
    defer number.deinit();
    try number.expect_lines(100, &.{"xDC12BAy"});
}

/// A line of three glyphs, of which the second one is a mark of the first one.
fn add_marked(store: *GlyphStore, letter: Glyph) Line {
    var glyphs: [3]Glyph = @splat(letter);
    glyphs[1].size = 0;
    var lines: Lines = .init(store.cursor(store.add(&glyphs)), 100);
    return lines.next().?;
}

test "lines: a line is shortened to whole letters, without the spaces after them" {
    var sample: Sample = try .init("one two");
    defer sample.deinit();
    var lines: Lines = .init(sample.store.cursor(sample.chain), 100);
    const line = lines.next().?;
    for ([_]u32{ 0, 1, 2, 3, 3, 5, 6, 7, 7 }, 0..) |expected, width| {
        const short = shortened(line, @floatFromInt(width));
        try testing.expectEqual(expected, short.count);
        try testing.expectEqual(@as(f32, @floatFromInt(expected)), short.width);
    }
    // The second glyph is a mark of the first one, and goes with it.
    var store: GlyphStore = try .init(testing.allocator, 16);
    defer store.deinit(testing.allocator);
    const marked = add_marked(&store, sample.store.blocks[0].glyphs[0]);
    for ([_]u32{ 0, 0, 2, 3 }, 0..) |expected, width| {
        try testing.expectEqual(expected, shortened(marked, @floatFromInt(width)).count);
    }
}

test "lines: the start of a line is cut, with the spaces before what stays" {
    var sample: Sample = try .init("one two");
    defer sample.deinit();
    var lines: Lines = .init(sample.store.cursor(sample.chain), 100);
    const line = lines.next().?;
    for ([_]u32{ 0, 1, 2, 3, 3, 5, 6, 7, 7 }, 0..) |expected, width| {
        const short = shortened_before(line, @floatFromInt(width));
        try testing.expectEqual(expected, short.count);
        try testing.expectEqual(7 - expected, short.offset);
        try testing.expectEqual(@as(f32, @floatFromInt(expected)), short.width);
    }
    // The second glyph is a mark of the first one, and never starts a line without it.
    var store: GlyphStore = try .init(testing.allocator, 16);
    defer store.deinit(testing.allocator);
    const marked = add_marked(&store, sample.store.blocks[0].glyphs[0]);
    for ([_]u32{ 0, 1, 1, 3 }, 0..) |expected, width| {
        const short = shortened_before(marked, @floatFromInt(width));
        try testing.expectEqual(expected, short.count);
    }
}

test "lines: a line without end is cut" {
    var store: GlyphStore = try .init(testing.allocator, line_glyphs_max + 16);
    defer store.deinit(testing.allocator);
    const letter: Glyph = .{
        .name = .{ .index = 1, .font = 0 },
        .advance = 0,
        .x = 0,
        .y = 0,
        .flags = .{},
        .level = 0,
    };
    const glyphs: [line_glyphs_max + 1]Glyph = @splat(letter);
    const exact = store.add(glyphs[0..line_glyphs_max]);
    try testing.expectEqual(1, count(.init(store.cursor(exact), 10)));
    store.release(exact);
    const longer = store.add(&glyphs);
    try testing.expectEqual(2, count(.init(store.cursor(longer), 10)));
}

test "lines: the width of a text is enough for it at every size of letter" {
    var store: GlyphStore = try .init(testing.allocator, 64);
    defer store.deinit(testing.allocator);
    var glyphs: [40]Glyph = undefined;
    for (&glyphs, 1..) |*glyph, index| glyph.* = .{
        .name = .{ .index = 1, .font = 0 },
        // Not a number that a float can have, so every sum is rounded.
        .advance = 0.1 * @as(f32, @floatFromInt(index % 7 + 1)),
        .x = 0,
        .y = 0,
        .flags = .{ .may_end = index % 5 == 0 },
        .level = 0,
    };
    const start = store.cursor(store.add(&glyphs));
    for (1..500) |number| {
        const size = @as(f32, @floatFromInt(number)) / 7;
        // To the units of the app, inside a box with padding, and back, as the layout does.
        const padding = 3.3;
        const box = widths(start, false).max * size + padding;
        try testing.expectEqual(1, count(.init(start, (box - padding) / size)));
    }
}
