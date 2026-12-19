//! Whole texts with real fonts, one after another, in one composer. The fonts are the ones of
//! `tests/fonts`, so many characters have none and become boxes.
//!
//! What HarfBuzz says is not judged here. What has to be true whatever it says is.

const std = @import("std");
const files = @import("test_fonts");
const stdx = @import("stdx");
const text = @import("text");
const letters = &@import("text_letters.zig").letters;

const parts_max = 4;
const part_letters_max = 60;
/// Enough to pass the shortest limit of a paragraph.
const repeats_max = 4;
const part_size_max = part_letters_max * 8;
const bytes_max = parts_max * (repeats_max * part_size_max + 1);
/// A letter may give several glyphs.
const glyphs_max = 4 * bytes_max;
const remembered_max = 16;

/// Pieces of real words, because the letters of the other list almost never join.
const words = [_][]const u8{
    "tiếng ",
    "Việt",
    "مرحبا",
    " العالم",
    "affix ",
    "AVATAR",
    "To-do ",
    "12,345.67",
    "(",
    ")",
    "👨\u{200d}👩\u{200d}👧",
    "👍🏽",
    "🇩🇴",
    "1\u{fe0f}\u{20e3}",
    "e\u{302}\u{301}",
    "\t",
    "\u{200b}",
    "\u{202e}",
};

/// A text that can be made again from a number.
const Written = struct { seed: u32, parts: u32 };

const Remembered = struct { written: Written, digest: u64, count: u32 };

pub const ComposerSystem = struct {
    pub const name = "composer";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it. That
    /// a text is the same after others is checked too, but every fault that breaks it also makes
    /// the paragraphs of one text differ, and that is seen first.
    pub const checks = [_][]const u8{
        "paragraphs_do_not_mix",
        "lines_end_where_they_must",
        "room_is_counted_right",
    };
    /// Each one shapes hundreds of letters, twice.
    pub const events_divisor = 20;
    pub const Event = union(enum) {
        compose: Written,
        /// One of the texts before, once more.
        again: u32,
    };
    pub const Options = struct {
        /// How many of the three files can be read.
        files_count: u32,
        characters: u32,
    };
    pub const Situation = enum {
        right_to_left,
        second_font,
        missing_glyph,
        empty,
        several_paragraphs,
        paragraph_too_long,
        composed_again,
    };

    composer: *text.Composer,
    arena: std.mem.Allocator,
    options: *const Options,
    remembered: [remembered_max]?Remembered = @splat(null),
    remembered_next: u32 = 0,
    situations: *std.EnumArray(Situation, u64),
    bytes: [bytes_max]u8 = undefined,
    glyphs: []text.Glyph,
    others: []text.Glyph,

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{
            .files_count = prng.between(1, 3),
            // The least that it accepts is shorter than many of these texts.
            .characters = if (prng.chance(50)) 4_096 else 1_024,
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !ComposerSystem {
        const kept = try arena.create(Options);
        kept.* = options;
        const composer = try arena.create(text.Composer);
        try composer.init(arena, .{ .context = kept, .find = &find, .load = &load }, .{
            .families = 1,
            .limits = .{ .characters = options.characters },
        });
        return .{
            .composer = composer,
            .arena = arena,
            .options = kept,
            .situations = situations,
            .glyphs = try arena.alloc(text.Glyph, glyphs_max),
            .others = try arena.alloc(text.Glyph, glyphs_max),
        };
    }

    /// HarfBuzz keeps memory that the arena does not know.
    pub fn deinit(system: *ComposerSystem) void {
        system.composer.deinit(system.arena);
    }

    fn find(_: *anyopaque, wanted: text.FontSource.Wanted, previous: ?u32) ?u32 {
        return files.find(wanted.code, wanted.is_emoji, previous);
    }

    fn load(context: *anyopaque, candidate: u32) ?text.FontFile {
        const options: *const Options = @ptrCast(@alignCast(context));
        if (candidate >= options.files_count) return null;
        return .{ .bytes = files.all[candidate] };
    }

    pub fn random_event(_: *const ComposerSystem, prng: *stdx.Prng) Event {
        if (prng.chance(30)) return .{ .again = prng.below(remembered_max) };
        return .{ .compose = .{
            .seed = @truncate(prng.next()),
            .parts = prng.between(1, parts_max),
        } };
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .compose => |written| if (written.parts > 1)
                .{ .compose = .{ .seed = written.seed, .parts = written.parts - 1 } }
            else
                null,
            .again => |index| if (index > 0) .{ .again = index / 2 } else null,
        };
    }

    fn note(system: *ComposerSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    pub fn apply(system: *ComposerSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .compose => |written| {
                const result = try system.compose(written);
                system.remembered[system.remembered_next % remembered_max] = result;
                system.remembered_next += 1;
                return result.digest;
            },
            .again => |index| {
                const before = system.remembered[index % remembered_max] orelse return 0;
                const now = try system.compose(before.written);
                if (now.digest != before.digest) return error.TextChangedByItself;
                system.note(.composed_again);
                return now.digest;
            },
        }
    }

    fn compose(system: *ComposerSystem, written: Written) !Remembered {
        // Paragraphs one by one, each one alone.
        var prng: stdx.Prng = .init(written.seed);
        var size: u32 = 0;
        var count: u32 = 0;
        for (0..written.parts) |index| {
            const start = size;
            size += write(system.bytes[size..], &prng, index + 1 < written.parts);
            const part = system.bytes[start..size];
            const part_glyphs = try system.composer.compose(part, 0, system.others[count..]);
            try system.check_lines(part, system.others[count..][0..part_glyphs]);
            count += part_glyphs;
        }
        const whole = system.bytes[0..size];
        const glyphs = system.glyphs[0..count];
        // Exactly as many as there is room for, and one less.
        const result = system.composer.compose(whole, 0, glyphs) catch return error.OtherCount;
        if (result != count) return error.OtherCount;
        if (!std.mem.eql(u8, bytes_of(glyphs), bytes_of(system.others[0..count]))) {
            return error.ParagraphsMix;
        }
        if (count > 0) {
            const short = system.others[0 .. count - 1];
            const refused = if (system.composer.compose(whole, 0, short)) |_| false else |_| true;
            if (!refused) return error.WroteTooMuch;
        }
        try system.check_glyphs(glyphs);
        // Each byte belongs to one glyph, and no letter is cut between two.
        var bytes_count: u32 = 0;
        for (glyphs) |glyph| {
            if (glyph.size > 0 and whole[bytes_count] & 0xc0 == 0x80) {
                if (std.unicode.utf8ValidateSlice(whole)) return error.LetterCut;
            }
            bytes_count += glyph.size;
        }
        if (bytes_count != size) return error.BytesWithoutGlyph;
        if (written.parts > 1) system.note(.several_paragraphs);
        if (size == 0) system.note(.empty);
        return .{
            .written = written,
            .digest = std.hash.Wyhash.hash(count, bytes_of(glyphs)),
            .count = count,
        };
    }

    fn bytes_of(glyphs: []const text.Glyph) []const u8 {
        return std.mem.sliceAsBytes(glyphs);
    }

    /// One paragraph. Only the last one may have no line break at its end.
    fn write(bytes: []u8, prng: *stdx.Prng, is_ended: bool) u32 {
        var size: u32 = 0;
        // Letters that are near in the list often share a script.
        const first = prng.below(letters.len);
        for (0..prng.below(part_letters_max + 1)) |_| {
            const part: []const u8 = if (prng.chance(30))
                words[prng.below(words.len)]
            else part: {
                const letter = &letters[(first + prng.below(12)) % letters.len];
                // It would be another paragraph.
                if (letter.bidi == .b) continue;
                break :part letter.bytes[0..letter.size];
            };
            if (size + part.len > part_size_max) break;
            @memcpy(bytes[size..][0..part.len], part);
            size += @intCast(part.len);
        }
        if (prng.chance(5)) {
            for (1..repeats_max) |index| @memcpy(bytes[index * size ..][0..size], bytes[0..size]);
            size *= repeats_max;
        }
        if (is_ended) {
            bytes[size] = '\n';
            size += 1;
        }
        return size;
    }

    /// Every place where the line has to end is after some glyph, and there are no others.
    fn check_lines(system: *ComposerSystem, part: []const u8, glyphs: []const text.Glyph) !void {
        if (part.len > system.options.characters) {
            // It was cut, so it has one more end for each piece.
            system.note(.paragraph_too_long);
            return;
        }
        var breaks: text.LineBreaks = .init(part);
        var expected: u32 = 0;
        while (breaks.next()) |found| expected += @intFromBool(found.mandatory);
        var ends: u32 = 0;
        for (glyphs) |glyph| ends += @intFromBool(glyph.flags.must_end);
        if (ends != expected) return error.LineEndsElsewhere;
    }

    fn check_glyphs(system: *ComposerSystem, glyphs: []const text.Glyph) !void {
        for (glyphs) |glyph| {
            if (!std.math.isFinite(glyph.advance)) return error.WrongAdvance;
            if (glyph.level > text.level_max) return error.WrongLevel;
            if (glyph.name.font >= system.options.files_count) return error.UnknownFont;
            if (glyph.level % 2 == 1) system.note(.right_to_left);
            if (glyph.name.font > 0) system.note(.second_font);
            if (glyph.name.index == 0) system.note(.missing_glyph);
        }
    }
};
