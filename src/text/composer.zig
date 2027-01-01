//! From bytes to glyphs: splits a text where the direction, the script or the font changes, gives
//! each piece to HarfBuzz, and writes down where its lines may end.
//!
//! Nothing that a text may contain is an error. What no font has is drawn as an empty box.

const std = @import("std");
const stdx = @import("stdx");
const fonts_zig = @import("fonts.zig");
const glyph_store = @import("glyph_store.zig");
const Bidi = @import("bidi.zig").Bidi;
const Feature = fonts_zig.Feature;
const FontFile = fonts_zig.FontFile;
const FontId = fonts_zig.FontId;
const Fonts = fonts_zig.Fonts;
const Glyph = glyph_store.Glyph;
const Grapheme = @import("grapheme.zig").Grapheme;
const Graphemes = @import("grapheme.zig").Graphemes;
const LineBreak = @import("line_break.zig").LineBreak;
const LineBreaks = @import("line_break.zig").LineBreaks;
const Measures = fonts_zig.Measures;
const Run = @import("bidi.zig").Run;
const ScriptRun = @import("script.zig").ScriptRun;
const Scripts = @import("script.zig").Scripts;
const Utf8 = @import("utf8.zig").Utf8;
const is_emoji = @import("emoji.zig").is_emoji;
const assert = stdx.assert;

/// A tab is this many spaces, wherever it is.
const spaces_per_tab = 4;

/// Answers about characters that the first font of a family lacks. They repeat a lot.
const answers_count = 1_024;

/// Fonts of the computer that cannot be used: their file is gone, or nothing can be drawn with it.
/// A Mac has its first font for Chinese eight times for each family.
const refused_max = 1_024;

/// Who knows the fonts of the computer. A candidate is a number that only it understands, and it
/// has to give the same answers until the end.
pub const FontSource = struct {
    context: *anyopaque,
    /// The best font for a character, after `previous` if there is one.
    find: *const fn (context: *anyopaque, wanted: Wanted, previous: ?u32) ?u32,
    /// The bytes have to stay. Null when the file is gone, and then nobody asks for it again.
    load: *const fn (context: *anyopaque, candidate: u32) ?FontFile,
    /// What the texts of a family ask of their fonts. Null when none asks for anything.
    features: ?*const fn (context: *anyopaque, family: u8) []const Feature = null,

    pub const Wanted = struct { family: u8, code: u21, is_emoji: bool };
};

pub const Limits = struct {
    fonts: fonts_zig.Limits = .{},
    /// Characters of one paragraph. A longer one is read in pieces: its lines end where they would,
    /// and only its direction is found again in each piece.
    characters: u32 = 16_384,
};

/// What each one takes.
pub const limit_rules = .{ .characters = stdx.LimitRule{ .least = fonts_zig.piece_size_max } };

/// Letters inside of a text that are of another family or of another size.
pub const Span = struct {
    /// In bytes of the text.
    start: u32,
    end: u32,
    family: u8,
    /// In times the size of the text.
    scale: f32,
};

/// What is turned into glyphs. The spans go in order and none starts inside another. A character
/// belongs to the span where it starts.
pub const Written = struct {
    bytes: []const u8,
    family: u8 = 0,
    spans: []const Span = &.{},
    /// Where the bytes start in the text that the spans are about.
    base: u32 = 0,
    /// After each letter, in em. Less than zero brings them together.
    spacing: f32 = 0,
};

const Look = struct { family: u8, scale: f32 = 1 };

/// Which look each letter has, going forwards.
const Looks = struct {
    plain: Look,
    spans: []const Span,
    /// Where the paragraph starts in the text.
    base: u32 = 0,

    fn at(looks: *Looks, offset: u32) Look {
        const place = looks.base + offset;
        while (looks.spans.len > 0 and looks.spans[0].end <= place) looks.spans = looks.spans[1..];
        if (looks.spans.len == 0 or looks.spans[0].start > place) return looks.plain;
        return .{ .family = looks.spans[0].family, .scale = looks.spans[0].scale };
    }
};

const Opened = struct { candidate: u32, font: FontId };
const Answer = struct { wanted: ?FontSource.Wanted = null, font: FontId = undefined };

/// What goes to HarfBuzz in one call.
const Piece = struct {
    offset: u32,
    size: u32,
    level: u8,
    script: [4]u8,
    font: FontId,
    look: Look,
};

pub const Composer = struct {
    fonts: Fonts,
    source: FontSource,
    bidi: Bidi,
    /// The first font of each family.
    families: []FontId,
    /// The glyph of the space of each family, for what takes room and shows nothing.
    spaces: []Space,
    /// Which of them have every letter of a plain text.
    has_plain: []bool,
    /// For tests, which compare both paths.
    avoids_plain: bool = false,
    /// And how many bytes took the short one.
    plain_count: u64 = 0,
    opened: []Opened,
    opened_count: u32 = 0,
    /// The candidates that could not be opened. Each one is tried once.
    refused: []u32,
    refused_count: u32 = 0,
    answers: *[answers_count]Answer,

    pub const Error = error{ OutOfMemory, NoFont };
    pub const Options = struct { families: u8, limits: Limits = .{} };

    /// In place, because FreeType keeps pointers to it. Every family needs one font at least.
    pub fn init(
        composer: *Composer,
        allocator: std.mem.Allocator,
        source: FontSource,
        options: Options,
    ) Error!void {
        assert(options.families > 0);
        const limits = options.limits;
        assert(limits.characters >= fonts_zig.piece_size_max);
        composer.source = source;
        composer.opened_count = 0;
        composer.refused_count = 0;
        composer.avoids_plain = false;
        composer.plain_count = 0;
        try composer.fonts.init(allocator, limits.fonts);
        errdefer composer.fonts.deinit(allocator);
        composer.bidi = try .init(allocator, limits.characters);
        errdefer composer.bidi.deinit(allocator);
        composer.families = try stdx.reserve(allocator, FontId, options.families);
        errdefer stdx.release(allocator, composer.families);
        composer.spaces = try stdx.reserve(allocator, Space, options.families);
        errdefer stdx.release(allocator, composer.spaces);
        composer.has_plain = try stdx.reserve(allocator, bool, options.families);
        errdefer stdx.release(allocator, composer.has_plain);
        composer.opened = try stdx.reserve(allocator, Opened, limits.fonts.fonts);
        errdefer stdx.release(allocator, composer.opened);
        composer.refused = try stdx.reserve(allocator, u32, refused_max);
        errdefer stdx.release(allocator, composer.refused);
        composer.answers = try allocator.create([answers_count]Answer);
        errdefer allocator.destroy(composer.answers);
        @memset(composer.answers, .{});
        for (composer.families, 0..) |*font, family| {
            const wanted: FontSource.Wanted = .{
                .family = @intCast(family),
                .code = 'a',
                .is_emoji = false,
            };
            font.* = composer.open_for(wanted) orelse return error.NoFont;
            composer.spaces[family] = composer.read_space(font.*);
            composer.has_plain[family] = for (plain_first..plain_last + 1) |code| {
                if (!composer.fonts.has_character(font.*, @intCast(code))) break false;
            } else true;
        }
    }

    pub fn deinit(composer: *Composer, allocator: std.mem.Allocator) void {
        allocator.destroy(composer.answers);
        stdx.release(allocator, composer.refused);
        stdx.release(allocator, composer.opened);
        stdx.release(allocator, composer.has_plain);
        stdx.release(allocator, composer.spaces);
        stdx.release(allocator, composer.families);
        composer.bidi.deinit(allocator);
        composer.fonts.deinit(allocator);
        composer.* = undefined;
    }

    /// Of the lines of a family, also when a piece of one comes from another font.
    pub fn measures(composer: *const Composer, family: u8) Measures {
        return composer.fonts.measures(composer.first_font(family));
    }

    /// An app may name a family that it did not give. It gets the first one.
    fn first_font(composer: *const Composer, family: u8) FontId {
        return composer.families[composer.known_family(family)];
    }

    fn features_of(composer: *const Composer, family: u8) []const Feature {
        const features = composer.source.features orelse return &.{};
        return features(composer.source.context, composer.known_family(family));
    }

    fn known_family(composer: *const Composer, family: u8) u8 {
        return if (family < composer.families.len) family else 0;
    }

    /// Writes the glyphs in the order in which they are read, and returns how many.
    pub fn compose(
        composer: *Composer,
        written: Written,
        storage: []Glyph,
    ) error{GlyphsFull}!u32 {
        assert(written.bytes.len <= std.math.maxInt(u32));
        var writer: Writer = .init(written.bytes, storage);
        writer.spacing = written.spacing;
        var looks: Looks = .{
            .plain = .{ .family = written.family },
            .spans = written.spans,
            .base = written.base,
        };
        var rest = written.bytes;
        const may_be_plain = written.spans.len == 0 and !composer.avoids_plain and
            composer.has_plain[composer.known_family(written.family)];
        while (rest.len > 0) {
            const plain = if (may_be_plain) composer.plain_paragraph(rest) else null;
            const paragraph = plain orelse composer.next_paragraph(rest);
            if (plain == null) {
                try composer.compose_paragraph(paragraph, &looks, &writer);
            } else try composer.compose_plain(paragraph, looks.plain, &writer);
            rest = rest[paragraph.len..];
            looks.base += @intCast(paragraph.len);
        }
        assert(writer.break_next == null);
        if (writer.has_soft_hyphens) composer.give_hyphens(storage[0..writer.count]);
        return writer.count;
    }

    /// Each soft hyphen gets the hyphen of its font. HarfBuzz hides them, and only a line that ends
    /// in one shows it.
    fn give_hyphens(composer: *Composer, glyphs: []Glyph) void {
        var known: ?struct { font: u8, index: u32, advance: f32 } = null;
        for (glyphs) |*glyph| {
            if (!glyph.flags.is_soft_hyphen) continue;
            const font = glyph.name.font;
            if (known == null or known.?.font != font) {
                const shaped = composer.fonts.shape(@fromBackingInt(font), .{
                    .text = "-",
                    .offset = 0,
                    .size = 1,
                    .direction = .left_to_right,
                    .script = "Zyyy".*,
                }).glyph(0);
                known = .{ .font = font, .index = shaped.index, .advance = shaped.advance };
            }
            // A font without one would show an empty box.
            if (known.?.index == 0) {
                glyph.flags.is_soft_hyphen = false;
                glyph.x = 0;
                continue;
            }
            glyph.name.index = @intCast(known.?.index);
            const scale = @as(f32, @floatFromInt(glyph.x)) / glyph_store.parts_per_em;
            glyph.x = to_parts(known.?.advance * scale);
        }
    }

    /// The first paragraph, if it only has what is most common: letters, digits and signs that go
    /// from left to right, all in the first font of the family. Then there is nothing to ask the
    /// tables of Unicode.
    fn plain_paragraph(composer: *const Composer, bytes: []const u8) ?[]const u8 {
        const most = bytes[0..@min(bytes.len, composer.bidi.levels.len)];
        for (most, 1..) |byte, end| {
            if (byte == '\n') return bytes[0..end];
            if (byte < plain_first or byte > plain_last) return null;
        }
        if (most.len == bytes.len) return bytes;
        // One that is too long is cut where any other is.
        return bytes[0..piece_of(bytes, @intCast(most.len))];
    }

    /// Gives the same as `compose_paragraph`.
    fn compose_plain(
        composer: *Composer,
        paragraph: []const u8,
        look: Look,
        writer: *Writer,
    ) error{GlyphsFull}!void {
        composer.plain_count += paragraph.len;
        writer.start(paragraph, 0);
        const ends_line = paragraph[paragraph.len - 1] == '\n';
        const size: u32 = @intCast(paragraph.len - @intFromBool(ends_line));
        if (size > 0) {
            // Signs alone have no script. With a letter, they have its script.
            const has_letters = for (paragraph[0..size]) |byte| {
                if (std.ascii.isAlphabetic(byte)) break true;
            } else false;
            try composer.shape(paragraph, .{
                .offset = 0,
                .size = size,
                .level = 0,
                .script = if (has_letters) "Latn".* else "Zyyy".*,
                .font = composer.first_font(look.family),
                .look = look,
            }, writer);
        }
        if (ends_line) try writer.add_control(composer.space_of(look), .line_break, size, 0);
        writer.end();
    }

    /// What is drawn after a text that was cut.
    pub fn ellipsis(composer: *Composer, family: u8) Glyph {
        const bytes = "…";
        const whole: Grapheme = .{ .offset = 0, .size = bytes.len };
        const font = composer.choose(bytes, whole, family, null);
        const glyph = composer.fonts.shape(font, .{
            .text = bytes,
            .offset = 0,
            .size = bytes.len,
            .direction = .left_to_right,
            .script = "Zyyy".*,
            .features = composer.features_of(family),
        }).glyph(0);
        return .{
            .name = .{ .index = @intCast(glyph.index), .font = @backingInt(font) },
            .advance = glyph.advance,
            .x = to_parts(glyph.x),
            .y = to_parts(glyph.y),
            .flags = .{},
            .level = 0,
        };
    }

    /// The first paragraph, or as much of it as fits. `bidi` is then about it.
    fn next_paragraph(composer: *Composer, bytes: []const u8) []const u8 {
        if (composer.bidi.analyze(bytes, .automatic)) |paragraph| {
            return bytes[0..paragraph.size];
        } else |failure| switch (failure) {
            error.ParagraphTooLong => {},
        }
        // No more bytes than characters may be, so this always fits.
        const limit = @min(bytes.len, composer.bidi.levels.len);
        const cut = bytes[0..piece_of(bytes, @intCast(limit))];
        const paragraph = composer.bidi.analyze(cut, .automatic) catch unreachable;
        return cut[0..paragraph.size];
    }

    fn compose_paragraph(
        composer: *Composer,
        paragraph: []const u8,
        looks: *Looks,
        writer: *Writer,
    ) error{GlyphsFull}!void {
        composer.bidi.level_separators();
        var walk: Walk = .init(&composer.bidi, paragraph);
        writer.start(paragraph, composer.bidi.paragraph.level);
        var piece: ?Piece = null;
        while (walk.next()) |part| {
            const look = looks.at(part.grapheme.offset);
            const control = control_at(paragraph, part.grapheme.offset);
            if (control) |kind| {
                if (piece) |ended| try composer.shape(paragraph, ended, writer);
                piece = null;
                const space = composer.space_of(look);
                try writer.add_control(space, kind, part.grapheme.offset, part.level);
                continue;
            }
            const is_alike = if (piece) |open| std.meta.eql(open.look, look) else false;
            const before = if (is_alike) piece.?.font else null;
            const font = composer.choose(paragraph, part.grapheme, look.family, before);
            if (piece) |*open| {
                const size = open.size + part.grapheme.size;
                const goes_on = is_alike and open.font == font and open.level == part.level and
                    std.mem.eql(u8, &open.script, &part.script) and
                    size <= fonts_zig.piece_size_max;
                if (goes_on) {
                    open.size = size;
                    continue;
                }
                try composer.shape(paragraph, open.*, writer);
            }
            piece = .{
                .offset = part.grapheme.offset,
                .size = part.grapheme.size,
                .level = part.level,
                .script = part.script,
                .font = font,
                .look = look,
            };
        }
        if (piece) |ended| try composer.shape(paragraph, ended, writer);
        writer.end();
    }

    /// One character may have any number of marks, so a piece with only one may still be too long.
    fn shape(
        composer: *Composer,
        paragraph: []const u8,
        piece: Piece,
        writer: *Writer,
    ) error{GlyphsFull}!void {
        // Letters that are joined as they are written would be cut from each other.
        const spacing = if (is_joined(piece.script)) 0 else writer.spacing;
        const wanted = composer.features_of(piece.look.family);
        var room: [fonts_zig.piece_features_max]Feature = undefined;
        const features = if (spacing == 0) wanted else apart(&room, wanted);
        var offset = piece.offset;
        const end = piece.offset + piece.size;
        while (offset < end) {
            const limit = @min(end - offset, fonts_zig.piece_size_max);
            const size = whole_characters(paragraph[offset..end], limit);
            const is_right_to_left = piece.level % 2 == 1;
            const shaped = composer.fonts.shape(piece.font, .{
                .text = paragraph,
                .offset = offset,
                .size = size,
                .direction = if (is_right_to_left) .right_to_left else .left_to_right,
                .script = piece.script,
                .features = features,
            });
            const count = shaped.count();
            if (count == 0) {
                // Marks that nobody sees, in a font without a space. Their line exists anyway.
                const space = composer.space_of(piece.look);
                try writer.add_control(space, .invisible, offset, piece.level);
            }
            for (0..count) |index| {
                const position: u32 = @intCast(index);
                // They come as they are seen, and are kept as they are read.
                const seen = if (is_right_to_left) count - 1 - position else position;
                var glyph = shaped.glyph(seen);
                glyph.advance *= piece.look.scale;
                if (spacing != 0) if (width_of_letter(&shaped, seen)) |width| {
                    // None goes back to before the one that it follows.
                    glyph.advance += @max(spacing, -width * piece.look.scale);
                };
                try writer.add(glyph, piece);
            }
            offset += size;
        }
    }

    fn space_of(composer: *const Composer, look: Look) Space {
        var space = composer.spaces[composer.known_family(look.family)];
        space.advance *= look.scale;
        return space;
    }

    fn read_space(composer: *Composer, font: FontId) Space {
        const shaped = composer.fonts.shape(font, .{
            .text = " ",
            .offset = 0,
            .size = 1,
            .direction = .left_to_right,
            .script = "Zyyy".*,
        });
        // A font without a space gives an empty box, which is not drawn either.
        const glyph = shaped.glyph(0);
        return .{ .font = font, .index = glyph.index, .advance = glyph.advance };
    }

    // Which font draws a character.

    /// The first character decides: HarfBuzz joins a letter with its marks when the font can.
    fn choose(
        composer: *Composer,
        paragraph: []const u8,
        grapheme: Grapheme,
        family: u8,
        before: ?FontId,
    ) FontId {
        const bytes = paragraph[grapheme.offset..][0..grapheme.size];
        var reader: Utf8 = .init(bytes);
        const code = reader.next().?.code;
        // Spaces stay with what is before them, so that a phrase is one piece.
        if (is_space(code)) if (before) |font| {
            if (composer.fonts.has_character(font, code)) return font;
        };
        const wanted: FontSource.Wanted = .{
            .family = if (family < composer.families.len) family else 0,
            .code = code,
            .is_emoji = is_emoji(bytes),
        };
        const first = composer.first_font(family);
        if (!wanted.is_emoji and composer.fonts.has_character(first, code)) return first;

        const answer = &composer.answers[place_of(wanted)];
        if (answer.wanted) |known| if (std.meta.eql(known, wanted)) return answer.font;
        answer.* = .{ .wanted = wanted, .font = composer.open_for(wanted) orelse first };
        return answer.font;
    }

    /// Null when nobody has it, when the files cannot be read or when no more fonts fit.
    fn open_for(composer: *Composer, wanted: FontSource.Wanted) ?FontId {
        const source = composer.source;
        var previous: ?u32 = null;
        // A font that cannot be opened leaves its turn to the next one. There may be hundreds, and
        // the right one after all of them.
        while (source.find(source.context, wanted, previous)) |candidate| : (previous = candidate) {
            for (composer.opened[0..composer.opened_count]) |opened| {
                if (opened.candidate == candidate) return opened.font;
            }
            const refused = composer.refused[0..composer.refused_count];
            if (std.mem.findScalar(u32, refused, candidate) != null) continue;
            // Before its file is read, which would be for nothing with each new letter.
            if (composer.opened_count == composer.opened.len) return null;
            if (refused.len == composer.refused.len) return null;
            const font = composer.open_candidate(candidate) catch |failure| switch (failure) {
                error.BadFont => {
                    composer.refused[refused.len] = candidate;
                    composer.refused_count += 1;
                    continue;
                },
                error.TooManyFonts, error.OutOfMemory => return null,
            };
            composer.opened[composer.opened_count] = .{ .candidate = candidate, .font = font };
            composer.opened_count += 1;
            return font;
        }
        return null;
    }

    fn open_candidate(composer: *Composer, candidate: u32) fonts_zig.Error!FontId {
        const source = composer.source;
        const file = source.load(source.context, candidate) orelse return error.BadFont;
        return composer.fonts.open(file);
    }
};

/// What a plain text may have, besides the end of a line.
const plain_first = ' ';
const plain_last = '~';

/// Among the answers. Others may have the same one.
pub fn place_of(wanted: FontSource.Wanted) u32 {
    const number = @as(u32, wanted.code) << 1 | @intFromBool(wanted.is_emoji);
    return (number ^ @as(u32, wanted.family) << 24) *% 0x9e37_79b1 >> 16 & (answers_count - 1);
}

/// How much of a paragraph that is too long goes in one piece: up to the last place where a line
/// may end, because letters are not joined there. Without any, no character that a person sees is
/// cut, unless it does not fit alone.
fn piece_of(bytes: []const u8, limit: u32) u32 {
    const size = whole_characters(bytes, limit);
    if (size == bytes.len) return size;
    var last: u32 = 0;
    var breaks: LineBreaks = .init(bytes[0..size]);
    while (breaks.next()) |found| if (found.offset < size) {
        last = found.offset;
    };
    if (last > 0) return last;
    var graphemes: Graphemes = .init(bytes[0..size]);
    while (graphemes.next()) |grapheme| last = grapheme.offset;
    return if (last > 0) last else size;
}

/// As many bytes as possible, at least one character, and none cut in two.
fn whole_characters(bytes: []const u8, limit: u32) u32 {
    assert(bytes.len > 0);
    assert(limit >= 4 or limit == bytes.len);
    if (limit == bytes.len) return limit;
    var size = limit;
    // At most three bytes follow the first one of a character. If there are more, it is not text.
    for (0..3) |_| {
        if (bytes[size] & 0xc0 != 0x80) return size;
        size -= 1;
    }
    return if (bytes[size] & 0xc0 != 0x80) size else limit;
}

/// What makes one shape of several letters, or changes one because of the next one.
fn apart(room: *[fonts_zig.piece_features_max]Feature, wanted: []const Feature) []const Feature {
    const off = [_]Feature{
        .{ .tag = "liga".*, .value = 0 },
        .{ .tag = "clig".*, .value = 0 },
        .{ .tag = "calt".*, .value = 0 },
    };
    @memcpy(room[0..wanted.len], wanted);
    // The last ones are the ones that count.
    room[wanted.len..][0..off.len].* = off;
    return room[0 .. wanted.len + off.len];
}

fn is_joined(script: [4]u8) bool {
    const joined = [_]*const [4]u8{
        "Arab", "Syrc", "Mong", "Mand", "Nkoo", "Phag", "Adlm", "Rohg",
    };
    return for (joined) |one| {
        if (std.mem.eql(u8, one, &script)) break true;
    } else false;
}

/// Of the letter that ends in this glyph, the last one of it from the left. The space goes there,
/// as its marks are placed from where its other glyphs end. Null for any other glyph, and for what
/// takes no room.
fn width_of_letter(shaped: *const fonts_zig.Shaped, last: u32) ?f32 {
    const cluster = shaped.glyph(last).cluster;
    if (last + 1 < shaped.count() and shaped.glyph(last + 1).cluster == cluster) return null;
    var width: f32 = 0;
    var index = last + 1;
    while (index > 0) : (index -= 1) {
        const glyph = shaped.glyph(index - 1);
        if (glyph.cluster != cluster) break;
        width += glyph.advance;
    }
    return if (width > 0) width else null;
}

const Control = enum { tab, line_break, invisible };

/// What has no shape: the end of a line, a tab, and marks that only give orders.
fn control_at(paragraph: []const u8, offset: u32) ?Control {
    var reader: Utf8 = .init(paragraph[offset..]);
    return switch (reader.next().?.code) {
        '\t' => .tab,
        '\n', 0xb, 0xc, '\r', 0x85, 0x2028, 0x2029 => .line_break,
        0...8, 0xe...0x1f, 0x7f...0x84, 0x86...0x9f => .invisible,
        0x200b, 0x202a...0x202e, 0x2066...0x2069 => .invisible,
        else => null,
    };
}

/// Whether it starts with a space that has nothing on it. With a mark it is how that mark is
/// written alone, and that is seen.
fn is_empty(bytes: []const u8) bool {
    // Nothing of these goes on a space.
    if (bytes[0] < 0x80 and (bytes.len == 1 or bytes[1] < 0x80)) return is_space(bytes[0]);
    var reader: Utf8 = .init(bytes);
    if (!is_space(reader.next().?.code)) return false;
    const near = near_space(bytes);
    var graphemes: Graphemes = .init(near);
    return graphemes.next().?.size == reader.offset;
}

/// The space and whatever says if something is on it.
fn near_space(bytes: []const u8) []const u8 {
    var reader: Utf8 = .init(bytes);
    // The one after it says if they go together. There may be thousands more.
    for (0..2) |_| _ = reader.next();
    return bytes[0..reader.offset];
}

test "composer: what comes right after a space says whether something is on it" {
    const expect_equal = std.testing.expectEqual;
    var marks: [1 + 2 * 1_000]u8 = undefined;
    marks[0] = ' ';
    for (0..1_000) |index| marks[1 + 2 * index ..][0..2].* = "\u{301}".*;
    try std.testing.expect(!is_empty(&marks));
    // The others may be thousands, and each of their glyphs asks.
    try expect_equal(3, near_space(&marks).len);
    try expect_equal(1, near_space(" ").len);
    // Whatever goes after it, the answer is the one of the whole character.
    for ([_][]const u8{ " ", "\u{2003}", "\u{3000}" }) |space| {
        var code: u21 = 0;
        while (code < 0xe1000) : (code += 1) {
            if (code >= 0xd800 and code < 0xe000) continue;
            // There are only ideographs between these two.
            if (code == 0x20000) code = 0xe0000;
            var room: [16]u8 = undefined;
            @memcpy(room[0..space.len], space);
            var size = space.len;
            size += std.unicode.utf8Encode(code, room[size..]) catch unreachable;
            @memcpy(room[size..][0..2], "\u{301}");
            const bytes = room[0 .. size + 2];
            var graphemes: Graphemes = .init(bytes);
            const is_alone = graphemes.next().?.size == space.len;
            try expect_equal(is_alone, is_empty(bytes));
        }
    }
}

/// At the end of a line they take no room.
fn is_space(code: u21) bool {
    return switch (code) {
        ' ', 0x1680, 0x2000...0x2006, 0x2008...0x200a, 0x205f, 0x3000 => true,
        else => false,
    };
}

/// Goes over what a person takes for characters, with the direction and the script of each one.
const Walk = struct {
    graphemes: Graphemes,
    levels: Bidi.LevelRuns,
    level: ?Run,
    scripts: Scripts,
    script: ?ScriptRun,

    const Part = struct { grapheme: Grapheme, level: u8, script: [4]u8 };

    fn init(bidi: *const Bidi, paragraph: []const u8) Walk {
        var walk: Walk = .{
            .graphemes = .init(paragraph),
            .levels = bidi.level_runs(),
            .level = null,
            .scripts = .init(paragraph),
            .script = null,
        };
        walk.level = walk.levels.next();
        walk.script = walk.scripts.next();
        return walk;
    }

    fn next(walk: *Walk) ?Part {
        const grapheme = walk.graphemes.next() orelse return null;
        while (walk.level.?.offset + walk.level.?.size <= grapheme.offset) {
            walk.level = walk.levels.next();
        }
        while (walk.script.?.offset + walk.script.?.size <= grapheme.offset) {
            walk.script = walk.scripts.next();
        }
        var script: [4]u8 = undefined;
        std.mem.writeInt(u32, &script, walk.script.?.tag(), .big);
        return .{ .grapheme = grapheme, .level = walk.level.?.level, .script = script };
    }
};

const Space = struct { font: FontId, index: u32, advance: f32 };

/// Adds glyphs in order, and marks the ones after which a line may end.
const Writer = struct {
    storage: []Glyph,
    count: u32 = 0,
    /// Of the first glyph of the paragraph.
    first: u32 = 0,
    paragraph: []const u8 = "",
    /// Where the paragraph starts in the text.
    base: u32 = 0,
    /// Of the whole text: a paragraph may end where no line does.
    breaks: LineBreaks,
    break_next: ?LineBreak,
    is_right_to_left: bool = false,
    /// Where the letters of the last glyph start, and which one has them.
    cluster: u32 = 0,
    cluster_glyph: u32 = 0,
    has_soft_hyphens: bool = false,
    spacing: f32 = 0,

    fn init(text: []const u8, storage: []Glyph) Writer {
        var breaks: LineBreaks = .init(text);
        const first = breaks.next();
        return .{ .storage = storage, .breaks = breaks, .break_next = first };
    }

    fn start(writer: *Writer, paragraph: []const u8, level: u8) void {
        writer.first = writer.count;
        writer.base += @intCast(writer.paragraph.len);
        writer.paragraph = paragraph;
        writer.is_right_to_left = level % 2 == 1;
    }

    /// Its advance has the size of the piece already.
    fn add(writer: *Writer, shaped: fonts_zig.Glyph, piece: Piece) error{GlyphsFull}!void {
        assert(shaped.cluster < writer.paragraph.len);
        const is_first = writer.count == writer.first or shaped.cluster > writer.cluster;
        const is_soft_hyphen = std.mem.startsWith(u8, writer.paragraph[shaped.cluster..], "\u{ad}");
        // A mark that follows it is seen.
        if (is_first and is_soft_hyphen) {
            writer.has_soft_hyphens = true;
            return writer.put(shaped.cluster, .{
                .name = .{ .index = @intCast(shaped.index), .font = @backingInt(piece.font) },
                .advance = 0,
                // How large it is, until `give_hyphens` knows how wide.
                .x = to_parts(piece.look.scale),
                .y = 0,
                .flags = .{ .is_soft_hyphen = true },
                .level = piece.level,
            });
        }
        try writer.put(shaped.cluster, .{
            .name = .{ .index = @intCast(shaped.index), .font = @backingInt(piece.font) },
            .advance = shaped.advance,
            .x = to_parts(shaped.x * piece.look.scale),
            .y = to_parts(shaped.y * piece.look.scale),
            .flags = .{ .is_space = is_empty(writer.paragraph[shaped.cluster..]) },
            .level = piece.level,
        });
    }

    fn add_control(
        writer: *Writer,
        space: Space,
        control: Control,
        offset: u32,
        level: u8,
    ) error{GlyphsFull}!void {
        try writer.put(offset, .{
            .name = .{ .index = @intCast(space.index), .font = @backingInt(space.font) },
            .advance = if (control == .tab) space.advance * spaces_per_tab else 0,
            .x = 0,
            .y = 0,
            .flags = .{ .is_space = true, .is_break = control == .line_break },
            .level = level,
        });
    }

    fn put(writer: *Writer, offset: u32, glyph: Glyph) error{GlyphsFull}!void {
        writer.pass_breaks(offset);
        if (writer.count == writer.storage.len) return error.GlyphsFull;
        writer.storage[writer.count] = glyph;
        writer.storage[writer.count].flags.is_right_to_left = writer.is_right_to_left;
        if (writer.count == writer.first) {
            writer.cluster_glyph = writer.count;
            writer.cluster = 0;
        } else if (offset > writer.cluster) {
            writer.end_cluster(offset);
            writer.cluster_glyph = writer.count;
            writer.cluster = offset;
        }
        writer.count += 1;
    }

    /// What is between two glyphs belongs to the first one.
    fn end_cluster(writer: *Writer, offset: u32) void {
        const size = offset - writer.cluster;
        writer.storage[writer.cluster_glyph].size = @intCast(size);
    }

    /// What starts at `offset` starts a line if there is a break there. A break inside of what one
    /// glyph draws is lost, unless the line has to end.
    fn pass_breaks(writer: *Writer, offset: u32) void {
        while (writer.break_next) |found| {
            if (found.offset > writer.base + offset) return;
            writer.break_next = writer.breaks.next();
            if (writer.count == writer.first) continue;
            const flags = &writer.storage[writer.count - 1].flags;
            if (found.mandatory) flags.must_end = true;
            if (found.offset == writer.base + offset) flags.may_end = true;
        }
    }

    fn end(writer: *Writer) void {
        writer.pass_breaks(@intCast(writer.paragraph.len));
        assert(writer.count > writer.first);
        writer.end_cluster(@intCast(writer.paragraph.len));
    }
};

fn to_parts(em: f32) i16 {
    const parts = @round(em * glyph_store.parts_per_em);
    return @intFromFloat(std.math.clamp(parts, std.math.minInt(i16), std.math.maxInt(i16)));
}
