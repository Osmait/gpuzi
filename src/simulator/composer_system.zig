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
const spans_max = 3 * parts_max;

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
        "styles",
        "short_path",
        "kept_glyphs",
        "letters_are_where_they_are_drawn",
        "each_file_is_opened_once",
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
        /// For the glyphs that are remembered. Older recordings do not say it.
        kept_size: u32 = 1 << 20,
    };
    pub const Situation = enum {
        right_to_left,
        second_font,
        missing_glyph,
        empty,
        several_paragraphs,
        paragraph_too_long,
        composed_again,
        letters_of_another_size,
        letters_of_another_family,
        glyphs_kept,
        cut_at_a_soft_hyphen,
        cut_from_right_to_left,
    };

    const Shelf = struct {
        /// How many of the files can be read.
        count: u32,
        opened: [files.all.len]u32 = @splat(0),
    };

    composer: *text.Composer,
    arena: std.mem.Allocator,
    options: Options,
    shelf: *Shelf,
    remembered: [remembered_max]?Remembered = @splat(null),
    remembered_next: u32 = 0,
    situations: *std.EnumArray(Situation, u64),
    bytes: [bytes_max]u8 = undefined,
    glyphs: []text.Glyph,
    others: []text.Glyph,
    /// For the lines of one text.
    store: text.GlyphStore,
    line: *[text.line_glyphs_max]text.Glyph,
    letters: *text.LettersStorage,
    spans: [spans_max]text.Span = undefined,
    spans_count: u32 = 0,

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{
            .files_count = prng.between(1, 3),
            // The least that it accepts is shorter than many of these texts.
            .characters = if (prng.chance(50)) 4_096 else 1_024,
            // The small one has room for a few words, and forgets all the time.
            .kept_size = if (prng.chance(50)) 1 << 20 else 4 << 10,
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !ComposerSystem {
        const shelf = try arena.create(Shelf);
        shelf.* = .{ .count = options.files_count };
        const composer = try arena.create(text.Composer);
        try composer.init(arena, .{ .context = shelf, .find = &find, .load = &load }, .{
            .families = 2,
            .limits = .{
                .characters = options.characters,
                .fonts = .{ .kept_size = options.kept_size },
            },
        });
        return .{
            .composer = composer,
            .arena = arena,
            .options = options,
            .shelf = shelf,
            .situations = situations,
            .glyphs = try arena.alloc(text.Glyph, glyphs_max),
            .others = try arena.alloc(text.Glyph, glyphs_max),
            .store = try .init(arena, glyphs_max),
            .line = try arena.create([text.line_glyphs_max]text.Glyph),
            .letters = try arena.create(text.LettersStorage),
        };
    }

    /// HarfBuzz keeps memory that the arena does not know.
    pub fn deinit(system: *ComposerSystem) void {
        system.composer.deinit(system.arena);
    }

    fn find(_: *anyopaque, wanted: text.FontSource.Wanted, previous: ?u32) ?u32 {
        // The second family has the same files in another order.
        return files.find(wanted.code, wanted.is_emoji or wanted.family == 1, previous);
    }

    fn load(context: *anyopaque, candidate: u32) ?text.FontFile {
        const shelf: *Shelf = @ptrCast(@alignCast(context));
        shelf.opened[candidate] += 1;
        if (candidate >= shelf.count) return null;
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
        const digest = try system.act(event);
        // Also one that cannot be read, however many letters are looked for in it.
        for (system.shelf.opened) |times| if (times > 1) return error.FileOpenedAgain;
        return digest;
    }

    fn act(system: *ComposerSystem, event: Event) !u64 {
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
        system.spans_count = 0;
        for (0..written.parts) |index| {
            const start = size;
            size += write(system.bytes[size..], &prng, index + 1 < written.parts);
            const part = system.bytes[start..size];
            const spans = system.write_spans(part.len, &prng);
            // Where they are in the whole text.
            for (spans) |*span| {
                span.start += start;
                span.end += start;
            }
            const part_glyphs = try system.composer.compose(
                .{ .bytes = part, .spans = spans, .base = start },
                system.others[count..],
            );
            try system.check_lines(part, system.others[count..][0..part_glyphs]);
            count += part_glyphs;
        }
        const whole: text.Written = .{
            .bytes = system.bytes[0..size],
            .spans = system.spans[0..system.spans_count],
        };
        try system.check_kept(whole);
        try system.check_paths(whole.bytes);
        const glyphs = system.glyphs[0..count];
        // Exactly as many as there is room for, and one less.
        const result = system.composer.compose(whole, glyphs) catch return error.OtherCount;
        if (result != count) return error.OtherCount;
        if (!std.mem.eql(u8, bytes_of(glyphs), bytes_of(system.others[0..count]))) {
            return error.ParagraphsMix;
        }
        if (count > 0) {
            const short = system.others[0 .. count - 1];
            const written_short = system.composer.compose(whole, short);
            if (written_short != error.GlyphsFull) return error.WroteTooMuch;
        }
        try system.check_glyphs(glyphs);
        try system.check_styles(whole, glyphs);
        for ([_]f32{ 1, 3, 8 }) |width| try system.check_letters(glyphs, width);
        // Each byte belongs to one glyph, and no letter is cut between two.
        var bytes_count: u32 = 0;
        for (glyphs) |glyph| {
            if (glyph.size > 0 and whole.bytes[bytes_count] & 0xc0 == 0x80) {
                if (std.unicode.utf8ValidateSlice(whole.bytes)) return error.LetterCut;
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

    /// What is remembered has to be what HarfBuzz says now.
    fn check_kept(system: *ComposerSystem, whole: text.Written) !void {
        const fonts = &system.composer.fonts;
        const missed = fonts.pieces_count;
        const wanted = fonts.wanted_count;
        const kept = try system.composer.compose(whole, system.glyphs);
        if (fonts.pieces_count - missed < fonts.wanted_count - wanted) system.note(.glyphs_kept);
        const digest = std.hash.Wyhash.hash(kept, bytes_of(system.glyphs[0..kept]));
        fonts.avoids_kept = true;
        defer fonts.avoids_kept = false;
        const new = try system.composer.compose(whole, system.glyphs);
        const other = std.hash.Wyhash.hash(new, bytes_of(system.glyphs[0..new]));
        if (kept != new or digest != other) return error.KeptGlyphsDiffer;
    }

    /// A plain text skips most of the way. It may not be noticed.
    fn check_paths(system: *ComposerSystem, bytes: []const u8) !void {
        const composer = system.composer;
        const short = try composer.compose(.{ .bytes = bytes }, system.glyphs);
        composer.avoids_plain = true;
        defer composer.avoids_plain = false;
        const kept = std.hash.Wyhash.hash(short, bytes_of(system.glyphs[0..short]));
        const long = try composer.compose(.{ .bytes = bytes }, system.glyphs);
        const other = std.hash.Wyhash.hash(long, bytes_of(system.glyphs[0..long]));
        if (short != long or kept != other) return error.PathsDiffer;
    }

    /// Up to three in each paragraph. They may start anywhere, also inside a letter.
    fn write_spans(system: *ComposerSystem, size: usize, prng: *stdx.Prng) []text.Span {
        const first = system.spans_count;
        const scales = [_]f32{ 1, 0.5, 1.5, 3 };
        var end: u32 = 0;
        for (0..prng.below(4)) |_| {
            const start = end + prng.below(12);
            end = start + prng.between(1, 40);
            if (end > size) break;
            system.spans[system.spans_count] = .{
                .start = start,
                .end = end,
                .family = @intCast(prng.below(2)),
                .scale = scales[prng.below(scales.len)],
            };
            system.spans_count += 1;
        }
        return system.spans[first..system.spans_count];
    }

    fn span_at(spans: []const text.Span, offset: u32) ?text.Span {
        return for (spans) |span| {
            if (offset >= span.start and offset < span.end) break span;
        } else null;
    }

    /// The same text again with every size almost the same: the fonts and the glyphs have to be the
    /// same ones, and each advance is as much larger as its letter is.
    fn check_styles(
        system: *ComposerSystem,
        whole: text.Written,
        glyphs: []const text.Glyph,
    ) !void {
        var spans: [spans_max]text.Span = undefined;
        for (whole.spans, spans[0..whole.spans.len]) |span, *flat| {
            flat.* = span;
            // Still another size, so that the text is cut into the same pieces.
            if (span.scale != 1) flat.scale = 1 + span.scale * 1e-5;
        }
        const flat = system.others[0..glyphs.len];
        const count = system.composer.compose(.{
            .bytes = whole.bytes,
            .spans = spans[0..whole.spans.len],
        }, flat) catch return error.OtherCount;
        if (count != glyphs.len) return error.OtherCount;
        var offset: u32 = 0;
        var scale: f32 = 1;
        var graphemes: text.Graphemes = .init(whole.bytes);
        var end: u32 = 0;
        // A paragraph that is too long may be cut inside a character, which then has two styles.
        const is_cut = whole.bytes.len > system.options.characters;
        for (glyphs, flat) |glyph, other| {
            if (!std.meta.eql(glyph.name, other.name)) return error.WrongStyle;
            if (glyph.size != other.size) return error.WrongStyle;
            // All of a character looks as its start, whatever is in it.
            if (offset == end and glyph.size > 0) {
                const grapheme = graphemes.next().?;
                end = grapheme.offset + grapheme.size;
                const span = span_at(whole.spans, grapheme.offset);
                scale = if (span) |known| known.scale else 1;
                if (scale != 1) system.note(.letters_of_another_size);
                if (span != null and span.?.family == 1) system.note(.letters_of_another_family);
            }
            offset += glyph.size;
            // One glyph may draw several characters.
            while (end < offset) end += graphemes.next().?.size;
            const expected = other.advance * scale;
            if (!is_cut and @abs(glyph.advance - expected) > 1e-3) return error.WrongStyle;
        }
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
        // It is read in pieces, and that is not seen in its lines.
        if (part.len > system.options.characters) system.note(.paragraph_too_long);
        var breaks: text.LineBreaks = .init(part);
        var expected: u32 = 0;
        while (breaks.next()) |found| expected += @intFromBool(found.mandatory);
        var ends: u32 = 0;
        for (glyphs) |glyph| ends += @intFromBool(glyph.flags.must_end);
        if (ends != expected) return error.LineEndsElsewhere;
    }

    /// What says where the caret goes takes the same place as what is drawn, up to the spaces at
    /// the end of each line.
    fn check_letters(system: *ComposerSystem, glyphs: []const text.Glyph, width: f32) !void {
        const chain = system.store.add(glyphs);
        defer system.store.release(chain);
        var lines: text.Lines = .init(system.store.cursor(chain), width);
        while (lines.next()) |line| {
            var end = line.offset;
            var cursor = line.start;
            for (0..line.count) |_| end += cursor.next().?.size;
            var drawn: f32 = 0;
            for (text.visual(line, system.line)) |glyph| drawn += glyph.advance;
            var reached: f32 = 0;
            for (text.letters_of(line, system.letters)) |each| {
                if (each.offset >= end) continue;
                if (@abs(each.left - reached) > 1e-3) return error.LettersElsewhere;
                reached = each.left + each.width;
            }
            if (@abs(reached - drawn) > 1e-3) return error.LettersElsewhere;
            if (!line.has_hyphen) continue;
            system.note(.cut_at_a_soft_hyphen);
            if (line.is_right_to_left) system.note(.cut_from_right_to_left);
        }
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
