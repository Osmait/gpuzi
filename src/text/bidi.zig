//! The order in which text is seen when some of it goes from right to left: UAX #9, complete.
//!
//! 1. `analyze` reads one paragraph and gives each character a level. Even levels go from left to
//!    right, and odd ones from right to left.
//! 2. The caller shapes the pieces that `level_runs` gives, and breaks the paragraph into lines.
//! 3. `visual_runs` puts the pieces of one line in the order in which they are seen.
//!
//! The work grows with the length of the paragraph and with nothing else, so no text is slow on
//! purpose. Brackets that have to look the other way (rule L4) are left to HarfBuzz, which
//! changes them when a run goes from right to left, and so are combining marks (rule L3).

const std = @import("std");
const stdx = @import("stdx");
const properties = @import("properties.zig");
const unicode = @import("unicode.zig");
const Sequence = @import("bidi_sequence.zig").Sequence;
const Utf8 = @import("utf8.zig").Utf8;
const assert = stdx.assert;

const BidiClass = properties.BidiClass;
const Classes = std.EnumSet(BidiClass);

pub const Level = u8;

/// `max_depth` of BD2. What is nested deeper is laid out, but goes no deeper.
pub const depth_max = 125;
/// A number inside the deepest text that goes from right to left.
pub const level_max = depth_max + 1;

const none = std.math.maxInt(u32);

pub const Direction = enum { automatic, left_to_right, right_to_left };

pub const Paragraph = struct {
    /// Bytes, with the separator at its end. The next paragraph starts there.
    size: u32,
    level: Level,
};

/// A piece of text that goes in one direction.
pub const Run = struct {
    offset: u32,
    size: u32,
    level: Level,

    pub fn is_right_to_left(run: Run) bool {
        return run.level % 2 == 1;
    }
};

/// With these, or with a paragraph from right to left, some level is not 0.
const directed: Classes = .initMany(&.{
    .r, .al, .an, .lre, .lro, .rle, .rlo, .lri, .rli, .fsi,
});

/// The characters that rule X9 takes away. They stay in the text and have the level of the
/// character before them, so they never split a run.
fn is_removed(class: BidiClass) bool {
    return switch (class) {
        .rle, .lre, .rlo, .lro, .pdf, .bn => true,
        else => false,
    };
}

fn is_isolate(class: BidiClass) bool {
    return class == .lri or class == .rli or class == .fsi;
}

pub const Bidi = struct {
    /// Where each character starts.
    offsets: []u32,
    /// As the tables say.
    classes: []BidiClass,
    /// As the rules change them. What rule X9 takes away is always `bn` here.
    types: []BidiClass,
    levels: []Level,
    /// For an isolate and what closes it, the other one. For a bracket, its pair. Otherwise, and
    /// when an isolate stays open, `none`.
    partners: []u32,
    /// Room for `Sequence`.
    indexes: []u32,
    pairs: []Sequence.Pair,

    count: u32 = 0,
    paragraph: Paragraph = .{ .size = 0, .level = 0 },
    /// Every level is zero, as in most text.
    is_level: bool = true,

    pub fn init(allocator: std.mem.Allocator, characters_max: u32) std.mem.Allocator.Error!Bidi {
        assert(characters_max > 0);
        assert(characters_max <= Sequence.length_max);
        const offsets = try stdx.reserve(allocator, u32, characters_max);
        errdefer stdx.release(allocator, offsets);
        const classes = try stdx.reserve(allocator, BidiClass, characters_max);
        errdefer stdx.release(allocator, classes);
        const types = try stdx.reserve(allocator, BidiClass, characters_max);
        errdefer stdx.release(allocator, types);
        const levels = try stdx.reserve(allocator, Level, characters_max);
        errdefer stdx.release(allocator, levels);
        const partners = try stdx.reserve(allocator, u32, characters_max);
        errdefer stdx.release(allocator, partners);
        const indexes = try stdx.reserve(allocator, u32, characters_max);
        errdefer stdx.release(allocator, indexes);
        const pairs = try stdx.reserve(allocator, Sequence.Pair, characters_max);
        return .{
            .offsets = offsets,
            .classes = classes,
            .types = types,
            .levels = levels,
            .partners = partners,
            .indexes = indexes,
            .pairs = pairs,
        };
    }

    pub fn deinit(bidi: *Bidi, allocator: std.mem.Allocator) void {
        stdx.release(allocator, bidi.offsets);
        stdx.release(allocator, bidi.classes);
        stdx.release(allocator, bidi.types);
        stdx.release(allocator, bidi.levels);
        stdx.release(allocator, bidi.partners);
        stdx.release(allocator, bidi.indexes);
        stdx.release(allocator, bidi.pairs);
        bidi.* = undefined;
    }

    /// Reads the first paragraph of `bytes`, which ends after its separator (rule P1). Everything
    /// else here is about that paragraph, until the next call.
    ///
    /// After an error there is an empty paragraph. The caller decides what to show: for example,
    /// the text cut where it still fits.
    pub fn analyze(
        bidi: *Bidi,
        bytes: []const u8,
        direction: Direction,
    ) error{ParagraphTooLong}!Paragraph {
        bidi.count = 0;
        bidi.paragraph = .{ .size = 0, .level = 0 };
        const seen = try bidi.read(bytes, direction);
        const level = bidi.paragraph.level;
        assert(level <= 1);
        if (level == 0 and seen.intersectWith(directed).eql(.empty)) {
            // Most text ends here.
            @memset(bidi.levels[0..bidi.count], 0);
            bidi.is_level = true;
            return bidi.paragraph;
        }
        bidi.is_level = false;
        bidi.resolve_explicit();
        bidi.resolve_sequences();
        bidi.resolve_implicit();
        return bidi.paragraph;
    }

    /// Rules P1 to P3, and which isolate each PDI closes (BD9). For an FSI it also applies P2 and
    /// P3 to what is inside (X5c), all of it in one pass.
    fn read(
        bidi: *Bidi,
        bytes: []const u8,
        direction: Direction,
    ) error{ParagraphTooLong}!Classes {
        var reader: Utf8 = .init(bytes);
        var seen: Classes = .empty;
        var strong: ?BidiClass = null;
        // Isolates that are open make a list, from the innermost one outwards.
        var innermost: u32 = none;
        var count: u32 = 0;
        while (reader.next()) |character| {
            if (count == bidi.offsets.len) return error.ParagraphTooLong;
            const entry = unicode.lookup(character.code);
            const index = count;
            count += 1;
            bidi.offsets[index] = character.offset;
            bidi.classes[index] = entry.bidi;
            bidi.types[index] = entry.bidi;
            bidi.partners[index] = none;
            seen.insert(entry.bidi);
            switch (entry.bidi) {
                .l, .r, .al => if (innermost == none) {
                    if (strong == null) strong = entry.bidi;
                } else if (bidi.types[innermost] == .fsi) {
                    bidi.types[innermost] = if (entry.bidi == .l) .lri else .rli;
                },
                .lri, .rli, .fsi => {
                    bidi.partners[index] = innermost;
                    innermost = index;
                },
                .pdi => if (innermost != none) {
                    const opening = innermost;
                    innermost = bidi.partners[opening];
                    bidi.partners[opening] = index;
                    bidi.partners[index] = opening;
                },
                .on => if (entry.bracket != .none) {
                    bidi.partners[index] = unicode.bracket_pair(character.code, entry.bracket);
                    if (entry.bracket == .open) bidi.partners[index] |= Sequence.opens;
                },
                // Both bytes of a CR LF end the same paragraph.
                .b => if (character.code != '\r' or !is_next(&reader, '\n')) break,
                else => {},
            }
        }
        while (innermost != none) {
            const opening = innermost;
            innermost = bidi.partners[opening];
            bidi.partners[opening] = none;
        }
        bidi.count = count;
        bidi.paragraph = .{ .size = reader.offset, .level = switch (direction) {
            .left_to_right => 0,
            .right_to_left => 1,
            .automatic => @intFromBool(strong == .r or strong == .al),
        } };
        return seen;
    }

    fn is_next(reader: *const Utf8, byte: u8) bool {
        return reader.offset < reader.bytes.len and reader.bytes[reader.offset] == byte;
    }

    const Status = struct { level: Level, override: ?BidiClass, isolate: bool };

    /// The directional status stack of rules X1 to X8.
    const Stack = struct {
        entries: [depth_max + 2]Status = undefined,
        count: u32 = 0,
        overflow_isolates: u32 = 0,
        overflow_embeddings: u32 = 0,
        valid_isolates: u32 = 0,

        fn last(stack: *const Stack) Status {
            return stack.entries[stack.count - 1];
        }

        fn push(stack: *Stack, status: Status) void {
            assert(stack.count < stack.entries.len);
            stack.entries[stack.count] = status;
            stack.count += 1;
        }

        /// Rules X2 to X5c.
        fn open(stack: *Stack, odd: bool, override: ?BidiClass, isolate: bool) void {
            const level = stack.last().level;
            const next = if (odd) (level + 1) | 1 else (level + 2) & ~@as(Level, 1);
            const is_full = stack.overflow_isolates > 0 or stack.overflow_embeddings > 0;
            if (next <= depth_max and !is_full) {
                if (isolate) stack.valid_isolates += 1;
                stack.push(.{ .level = next, .override = override, .isolate = isolate });
            } else if (isolate) {
                stack.overflow_isolates += 1;
            } else if (stack.overflow_isolates == 0) {
                stack.overflow_embeddings += 1;
            }
        }

        /// Rule X6a, for a PDI.
        fn close_isolate(stack: *Stack) void {
            if (stack.overflow_isolates > 0) {
                stack.overflow_isolates -= 1;
            } else if (stack.valid_isolates > 0) {
                stack.overflow_embeddings = 0;
                while (!stack.last().isolate) stack.count -= 1;
                stack.count -= 1;
                stack.valid_isolates -= 1;
                assert(stack.count > 0);
            }
        }

        /// Rule X7, for a PDF.
        fn close_embedding(stack: *Stack) void {
            if (stack.overflow_isolates > 0) return;
            if (stack.overflow_embeddings > 0) {
                stack.overflow_embeddings -= 1;
            } else if (!stack.last().isolate and stack.count >= 2) {
                stack.count -= 1;
            }
        }
    };

    /// Rules X1 to X8: levels and types, from the characters that say it explicitly.
    fn resolve_explicit(bidi: *Bidi) void {
        var stack: Stack = .{};
        stack.push(.{ .level = bidi.paragraph.level, .override = null, .isolate = false });
        const count = bidi.count;
        for (bidi.classes[0..count], bidi.types[0..count], bidi.levels[0..count]) |
            class,
            *kind,
            *level,
        | {
            if (class == .pdi) stack.close_isolate();
            const status = stack.last();
            level.* = status.level;
            switch (class) {
                .rle => stack.open(true, null, false),
                .lre => stack.open(false, null, false),
                .rlo => stack.open(true, .r, false),
                .lro => stack.open(false, .l, false),
                .pdf => stack.close_embedding(),
                .lri, .rli, .fsi => stack.open(kind.* == .rli, null, true),
                .b => level.* = bidi.paragraph.level,
                else => {},
            }
            if (is_removed(class)) {
                kind.* = .bn;
            } else if (class != .b) {
                kind.* = status.override orelse kind.*;
            }
        }
    }

    /// Rule X10: finds each isolating run sequence (BD13) and applies the other rules to it. Every
    /// character is in one sequence, so together they are not longer than the paragraph.
    fn resolve_sequences(bidi: *Bidi) void {
        var before: ?Level = null;
        for (0..bidi.count) |position| {
            const index: u32 = @intCast(position);
            if (bidi.types[index] == .bn) continue;
            const level = bidi.levels[index];
            const level_before = before;
            before = level;
            if (level_before == level) continue;
            // A level run starts here. If it goes on after an isolate, it was seen with the start.
            if (bidi.classes[index] == .pdi and bidi.partners[index] != none) continue;
            const outside = level_before orelse bidi.paragraph.level;
            bidi.resolve_sequence(index, outside);
        }
    }

    fn resolve_sequence(bidi: *Bidi, first: u32, outside: Level) void {
        const level = bidi.levels[first];
        var count: u32 = 0;
        var index = first;
        var last = first;
        while (true) {
            while (index < bidi.count) : (index += 1) {
                if (bidi.types[index] == .bn) continue;
                if (bidi.levels[index] != level) break;
                bidi.indexes[count] = index;
                count += 1;
                last = index;
            }
            if (!is_isolate(bidi.classes[last]) or bidi.partners[last] == none) break;
            // The level run ends by opening an isolate. The next one starts by closing it, and what
            // closes an isolate is always at its level.
            assert(bidi.partners[last] >= index);
            index = bidi.partners[last];
            // Otherwise this would never end.
            assert(bidi.levels[index] == level);
        }
        const is_open = is_isolate(bidi.classes[last]);
        const is_last = index == bidi.count or is_open;
        const after = if (is_last) bidi.paragraph.level else bidi.levels[index];
        const sequence: Sequence = .{
            .indexes = bidi.indexes[0..count],
            .pairs = bidi.pairs[0..count],
            .classes = bidi.classes,
            .types = bidi.types,
            .partners = bidi.partners,
            .embedding = direction_of(level),
            .start = direction_of(@max(level, outside)),
            .end = direction_of(@max(level, after)),
        };
        sequence.resolve();
    }

    fn direction_of(level: Level) BidiClass {
        return if (level % 2 == 0) .l else .r;
    }

    /// Rules I1 and I2.
    fn resolve_implicit(bidi: *Bidi) void {
        var before = bidi.paragraph.level;
        const count = bidi.count;
        for (bidi.types[0..count], bidi.levels[0..count]) |kind, *level| {
            const is_even = level.* % 2 == 0;
            level.* = switch (kind) {
                .bn => before,
                .l => if (is_even) level.* else level.* + 1,
                .r => if (is_even) level.* + 1 else level.*,
                .an, .en => if (is_even) level.* + 2 else level.* + 1,
                else => unreachable,
            };
            assert(level.* <= level_max);
            before = level.*;
        }
    }

    /// The part of rule L1 that does not depend on where a line ends: a tab, the end of the
    /// paragraph and the spaces before them go with the paragraph. The spaces at the end of a
    /// line do too, and whoever breaks the lines takes care of those.
    pub fn level_separators(bidi: *Bidi) void {
        if (bidi.is_level) return;
        const levels = bidi.levels[0..bidi.count];
        var is_trailing = true;
        var index = bidi.count;
        while (index > 0) {
            index -= 1;
            is_trailing = goes_with_paragraph(bidi.classes[index], is_trailing);
            if (is_trailing) levels[index] = bidi.paragraph.level;
        }
    }

    /// Rule L1, going backwards. `is_trailing` is about the character after this one.
    fn goes_with_paragraph(class: BidiClass, is_trailing: bool) bool {
        return switch (class) {
            .s, .b => true,
            .ws, .lri, .rli, .fsi, .pdi => is_trailing,
            .rle, .lre, .rlo, .lro, .pdf, .bn => is_trailing,
            else => false,
        };
    }

    /// The pieces with one level, in the order of the text. What to shape.
    pub fn level_runs(bidi: *const Bidi) LevelRuns {
        return .{ .bidi = bidi };
    }

    pub const LevelRuns = struct {
        bidi: *const Bidi,
        index: u32 = 0,

        pub fn next(runs: *LevelRuns) ?Run {
            const bidi = runs.bidi;
            const first = runs.index;
            if (first == bidi.count) return null;
            const level = bidi.levels[first];
            while (runs.index < bidi.count) : (runs.index += 1) {
                if (bidi.levels[runs.index] != level) break;
            }
            const offset = bidi.offsets[first];
            const end = bidi.offset_of(runs.index);
            return .{ .offset = offset, .size = end - offset, .level = level };
        }
    };

    fn offset_of(bidi: *const Bidi, index: u32) u32 {
        return if (index == bidi.count) bidi.paragraph.size else bidi.offsets[index];
    }

    /// The character that starts at `offset`, or the end.
    fn index_of(bidi: *const Bidi, offset: u32) u32 {
        const offsets = bidi.offsets[0..bidi.count];
        const index: u32 = @intCast(std.sort.lowerBound(u32, offsets, offset, order));
        assert(bidi.offset_of(index) == offset);
        return index;
    }

    fn order(wanted: u32, offset: u32) std.math.Order {
        return std.math.order(wanted, offset);
    }

    /// The pieces of the line between two offsets of the paragraph, from left to right as they are
    /// seen (rules L1 and L2). Inside a piece from right to left, the first character is at the
    /// right. Both offsets have to be between two characters, as the ones of `LineBreaks` are.
    pub fn visual_runs(
        bidi: *const Bidi,
        start: u32,
        end: u32,
        runs: []Run,
    ) error{TooManyRuns}![]Run {
        assert(start <= end);
        assert(end <= bidi.paragraph.size);
        const first = bidi.index_of(start);
        var index = bidi.index_of(end);
        var count: u32 = 0;
        var offset_after = end;
        // Spaces before this go with the paragraph (L1): at the end of the line, and before a tab.
        var is_trailing = true;
        while (index > first) {
            index -= 1;
            is_trailing = goes_with_paragraph(bidi.classes[index], is_trailing);
            const level = if (is_trailing) bidi.paragraph.level else bidi.levels[index];
            const offset = bidi.offsets[index];
            if (count == 0 or runs[count - 1].level != level) {
                if (count == runs.len) return error.TooManyRuns;
                runs[count] = .{ .offset = offset, .size = 0, .level = level };
                count += 1;
            }
            runs[count - 1].offset = offset;
            runs[count - 1].size += offset_after - offset;
            offset_after = offset;
        }
        std.mem.reverse(Run, runs[0..count]);
        reorder(runs[0..count]);
        return runs[0..count];
    }

    /// Rule L2, with pieces instead of characters.
    fn reorder(runs: []Run) void {
        var highest: Level = 0;
        var lowest_odd: Level = level_max + 1;
        for (runs) |run| {
            highest = @max(highest, run.level);
            if (run.is_right_to_left()) lowest_odd = @min(lowest_odd, run.level);
        }
        var level = highest;
        while (level >= lowest_odd) : (level -= 1) {
            var start: u32 = 0;
            for (0..runs.len + 1) |end| {
                if (end < runs.len and runs[end].level >= level) continue;
                std.mem.reverse(Run, runs[start..end]);
                start = @intCast(end + 1);
            }
        }
    }
};

/// Levels after rule L1, for one line that is the whole text.
fn expect_runs(expected: []const Run, bytes: []const u8, direction: Direction) !void {
    var bidi: Bidi = try .init(std.testing.allocator, 64);
    defer bidi.deinit(std.testing.allocator);
    const paragraph = try bidi.analyze(bytes, direction);
    try std.testing.expectEqual(bytes.len, paragraph.size);
    var storage: [8]Run = undefined;
    const runs = try bidi.visual_runs(0, paragraph.size, &storage);
    try std.testing.expectEqualSlices(Run, expected, runs);
}

test "bidi: an empty text is a paragraph with nothing in it" {
    var bidi: Bidi = try .init(std.testing.allocator, 1);
    defer bidi.deinit(std.testing.allocator);
    const paragraph = try bidi.analyze("", .right_to_left);
    try std.testing.expectEqual(Paragraph{ .size = 0, .level = 1 }, paragraph);
    var runs = bidi.level_runs();
    try std.testing.expectEqual(null, runs.next());
    try std.testing.expectEqual(0, (try bidi.visual_runs(0, 0, &.{})).len);
}

test "bidi: a paragraph that fits exactly, and one character more" {
    var bidi: Bidi = try .init(std.testing.allocator, 3);
    defer bidi.deinit(std.testing.allocator);
    try std.testing.expectEqual(6, (try bidi.analyze("אבג", .automatic)).size);
    // Only the first paragraph has to fit.
    try std.testing.expectEqual(3, (try bidi.analyze("ab\ncdefg", .automatic)).size);
    try std.testing.expectError(error.ParagraphTooLong, bidi.analyze("abcd", .automatic));
    var runs = bidi.level_runs();
    try std.testing.expectEqual(null, runs.next());
    try std.testing.expectEqual(3, (try bidi.analyze("abc", .automatic)).size);
}

test "bidi: the pieces of a line that fit exactly, and one more" {
    var bidi: Bidi = try .init(std.testing.allocator, 8);
    defer bidi.deinit(std.testing.allocator);
    const size = (try bidi.analyze("a א b", .automatic)).size;
    var runs: [3]Run = undefined;
    try std.testing.expectEqual(3, (try bidi.visual_runs(0, size, &runs)).len);
    try std.testing.expectError(error.TooManyRuns, bidi.visual_runs(0, size, runs[0..2]));
}

test "bidi: spaces at the end of a line go with the paragraph" {
    const letters: Run = .{ .offset = 0, .size = 2, .level = 1 };
    try expect_runs(&.{
        letters,
        .{ .offset = 2, .size = 1, .level = 0 },
    }, "א ", .left_to_right);
    try expect_runs(&.{.{ .offset = 0, .size = 3, .level = 1 }}, "א ", .automatic);
}

test "bidi: the deepest text has numbers at the last level" {
    const pairs_count = 70;
    var bytes: [6 * pairs_count + 1]u8 = undefined;
    for (0..pairs_count) |index| @memcpy(bytes[6 * index ..][0..6], "\u{202b}\u{202a}");
    bytes[bytes.len - 1] = '1';
    var bidi: Bidi = try .init(std.testing.allocator, 2 * pairs_count + 1);
    defer bidi.deinit(std.testing.allocator);
    _ = try bidi.analyze(&bytes, .right_to_left);
    try std.testing.expectEqual(level_max, bidi.levels[bidi.count - 1]);
}
