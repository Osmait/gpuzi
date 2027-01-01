//! Whole texts with the fonts of `tests/fonts`.

const std = @import("std");
const files = @import("test_fonts");
const stdx = @import("stdx");
const glyph_store = @import("glyph_store.zig");
const lines_zig = @import("lines.zig");
const Composer = @import("composer.zig").Composer;
const FontFile = @import("fonts.zig").FontFile;
const FontSource = @import("composer.zig").FontSource;
const Glyph = glyph_store.Glyph;
const Graphemes = @import("grapheme.zig").Graphemes;
const Written = @import("composer.zig").Written;
const LineBreaks = @import("line_break.zig").LineBreaks;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const TestFonts = struct {
    asked_count: u32 = 0,
    /// This one is in the list and its file is gone.
    lost: ?u32 = null,
    /// One more, before all the others, with the letters of ASCII.
    first: ?[]const u8 = null,

    const arabic = 1;
    const place_of_first: u32 = files.all.len;

    fn source(fonts: *TestFonts) FontSource {
        return .{ .context = fonts, .find = &find, .load = &load };
    }

    fn find(context: *anyopaque, wanted: FontSource.Wanted, previous: ?u32) ?u32 {
        const fonts: *TestFonts = @ptrCast(@alignCast(context));
        fonts.asked_count += 1;
        const has_first = fonts.first != null and wanted.code < 0x7f;
        if (has_first and previous == null) return place_of_first;
        const other = if (previous == place_of_first) null else previous;
        return files.find(wanted.code, wanted.is_emoji, other);
    }

    fn load(context: *anyopaque, candidate: u32) ?FontFile {
        const fonts: *const TestFonts = @ptrCast(@alignCast(context));
        if (fonts.lost == candidate) return null;
        if (candidate == place_of_first) return .{ .bytes = fonts.first.? };
        return .{ .bytes = files.all[candidate] };
    }
};

const Case = struct {
    fonts: TestFonts = .{},
    composer: Composer = undefined,
    storage: [4_096]Glyph = undefined,
    line: [lines_zig.line_glyphs_max]Glyph = undefined,

    fn init(case: *Case) !void {
        const source = case.fonts.source();
        try case.composer.init(std.testing.allocator, source, .{ .families = 1 });
    }

    fn deinit(case: *Case) void {
        case.composer.deinit(std.testing.allocator);
    }

    fn compose(case: *Case, text: []const u8) []Glyph {
        return case.compose_apart(text, 0);
    }

    fn compose_apart(case: *Case, text: []const u8, spacing: f32) []Glyph {
        const written: Written = .{ .bytes = text, .spacing = spacing };
        const count = case.composer.compose(written, &case.storage) catch unreachable;
        return case.storage[0..count];
    }

    fn width_of(case: *Case, text: []const u8, spacing: f32) f32 {
        var width: f32 = 0;
        for (case.compose_apart(text, spacing)) |glyph| width += glyph.advance;
        return width;
    }

    /// The fonts of the glyphs of one line, as they are seen, each change once.
    fn fonts_seen(case: *Case, text: []const u8, found: []u8) ![]u8 {
        const glyphs = case.compose(text);
        var store: glyph_store.GlyphStore = try .init(std.testing.allocator, 4_096);
        defer store.deinit(std.testing.allocator);
        const chain = store.add(glyphs);
        var lines: lines_zig.Lines = .init(store.cursor(chain), 1_000);
        const line = lines.next().?;
        try expect_equal(null, lines.next());
        var count: u32 = 0;
        for (lines_zig.visual(line, &case.line)) |glyph| {
            if (count > 0 and found[count - 1] == glyph.name.font) continue;
            found[count] = glyph.name.font;
            count += 1;
        }
        return found[0..count];
    }
};

test "composer: vietnamese is one glyph for each letter, and none is missing" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const glyphs = case.compose("tiếng Việt");
    try expect_equal(10, glyphs.len);
    for (glyphs, 0..) |glyph, index| {
        try expect(glyph.name.index != 0);
        try expect_equal(0, glyph.level);
        try expect_equal(index == 5, glyph.flags.is_space);
        try expect_equal(index == 5 or index == 9, glyph.flags.may_end);
    }
    // Written with the accents apart it is the same.
    const apart = case.compose("tie\u{302}\u{301}ng Vie\u{323}\u{302}t");
    try expect_equal(10, apart.len);
}

test "composer: the space between letters goes once after each one, and nowhere else" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const Sample = struct { text: []const u8, letters: f32 };
    const samples = [_]Sample{
        .{ .text = "abc", .letters = 3 },
        .{ .text = "a b", .letters = 3 },
        // Each with its accents apart, and with one that no letter of the font has.
        .{ .text = "e\u{302}\u{301}x\u{323}\u{30a}", .letters = 2 },
        // From right to left, also with a mark.
        .{ .text = "אב\u{5b0}", .letters = 2 },
        .{ .text = "👨‍👩‍👧a", .letters = 2 },
        // The end of a line, and what nobody sees.
        .{ .text = "a\nb", .letters = 2 },
        .{ .text = "a\u{200b}b", .letters = 2 },
        .{ .text = "a\u{ad}b", .letters = 2 },
        // Its letters are joined.
        .{ .text = "مرحبا", .letters = 0 },
    };
    for ([_]bool{ false, true }) |avoids_plain| {
        case.composer.avoids_plain = avoids_plain;
        for (samples) |sample| for ([_]f32{ 0.5, -0.125 }) |spacing| {
            errdefer std.debug.print("{s} {d}\n", .{ sample.text, spacing });
            const more = case.width_of(sample.text, spacing) - case.width_of(sample.text, 0);
            try std.testing.expectApproxEqAbs(sample.letters * spacing, more, 0.001);
        };
    }
    // Letters that would be one shape are as many as were written.
    try expect_equal("office fjord ->".len, case.compose_apart("office fjord ->", 0.1).len);
    // However close they are asked to be, none goes back.
    for (case.compose_apart("abc", -9)) |glyph| try expect_equal(0, glyph.advance);
}

test "composer: arabic finds its font, goes from right to left and has no box" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const glyphs = case.compose("مرحبا");
    try expect(glyphs.len >= 5);
    for (glyphs) |glyph| {
        try expect(glyph.name.index != 0);
        try expect_equal(1, glyph.name.font);
        try expect_equal(1, glyph.level);
        try expect(glyph.flags.is_right_to_left);
    }
}

test "composer: a line that mixes both is seen in the right order" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    var found: [16]u8 = undefined;
    // The phrase is English, so the Arabic word goes in the middle.
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0, 1, 0 },
        try case.fonts_seen("say مرحبا to all", &found),
    );
    // The phrase is Arabic, so its first word is the one on the right.
    const glyphs = case.compose("مرحبا gpuzi");
    try expect(glyphs[0].flags.is_right_to_left);
    const mixed = try case.fonts_seen("مرحبا gpuzi", &found);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1 }, mixed);
}

test "composer: an emoji has its own font, also a whole family, and a digit does not" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const glyphs = case.compose("1 😀👨\u{200d}👩\u{200d}👧 ❤\u{fe0f}");
    try expect_equal(0, glyphs[0].name.font);
    const emoji = glyphs[2].name.font;
    try expect(emoji != 0);
    try expect_equal(emoji, glyphs[3].name.font);
    // The digit, two spaces and three pictures. A selector may have an empty glyph of its own.
    try expect(glyphs.len >= 6 and glyphs.len <= 7);
    const keycap = case.compose("1\u{fe0f}\u{20e3}");
    try expect_equal(emoji, keycap[0].name.font);
}

test "composer: lines end where they have to, and an empty one counts" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const glyphs = case.compose("a\n\nb c\r\n\td");
    var ends: u32 = 0;
    for (glyphs) |glyph| ends += @intFromBool(glyph.flags.must_end);
    try expect_equal(4, ends);
    // The tab takes the room of four spaces.
    const space = glyphs[4];
    try expect(space.flags.is_space);
    const tab = glyphs[glyphs.len - 2];
    try expect_equal(4 * space.advance, tab.advance);
}

test "composer: two characters that share the place of their answers do not share the font" {
    const place_of = @import("composer.zig").place_of;
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const arabic: FontSource.Wanted = .{ .family = 0, .code = 0x645, .is_emoji = false };
    // Nobody has Chinese here, so it has to be the box of the first font.
    var other = arabic;
    for (0x4e00..0x9fff) |code| {
        other.code = @intCast(code);
        if (place_of(other) == place_of(arabic)) break;
    } else return error.NoneShares;
    var text: [6]u8 = "م".* ++ "漢1".*;
    _ = try std.unicode.utf8Encode(other.code, text[2..5]);
    const glyphs = case.compose(text[0..5]);
    try expect(glyphs[0].name.font != 0);
    try expect_equal(0, glyphs[glyphs.len - 1].name.font);
}

test "composer: a line with nothing but marks that nobody sees is a line" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    // The end of a flag made of tags, alone. Only the font of emoji has it, and it has no space.
    for (case.compose("a\n\u{e007f}\nb"), [_]bool{ false, true, false, true, true }) |glyph, ends| {
        try expect_equal(ends, glyph.flags.must_end);
    }
}

test "composer: fonts are asked once for each character, and a lost file is skipped" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const before = case.fonts.asked_count;
    _ = case.compose("ممممم");
    _ = case.compose("مم");
    try expect_equal(before + 1, case.fonts.asked_count);

    var other: Case = .{ .fonts = .{ .lost = TestFonts.arabic } };
    try other.init();
    defer other.deinit();
    // Nobody else has it: a box, from the first font.
    const glyphs = other.compose("م");
    try expect_equal(0, glyphs[0].name.index);
    try expect_equal(0, glyphs[0].name.font);
}

test "composer: a font without outlines nor colors leaves its turn to one that is seen" {
    var case: Case = .{ .fonts = .{ .first = files.bits } };
    try case.init();
    defer case.deinit();
    const glyphs = case.compose("Save");
    try expect_equal(4, glyphs.len);
    for (glyphs) |glyph| {
        const bitmap = case.composer.fonts.draw(@fromBackingInt(glyph.name.font), .{
            .glyph = glyph.name.index,
            .size_64 = 16 * 64,
            .step = 0,
        });
        try expect(bitmap != null);
    }
}

test "composer: exactly full and one too many" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    try expect_equal(5, try case.composer.compose(.{ .bytes = "gpuzi" }, case.storage[0..5]));
    const result = case.composer.compose(.{ .bytes = "gpuzi!" }, case.storage[0..5]);
    try std.testing.expectError(error.GlyphsFull, result);
    try expect_equal(0, try case.composer.compose(.{ .bytes = "" }, case.storage[0..0]));
}

test "composer: a paragraph longer than the limit is cut, and nothing of it is lost" {
    var fonts: TestFonts = .{};
    var composer: Composer = undefined;
    const options: Composer.Options = .{ .families = 1, .limits = .{ .characters = 1_024 } };
    try composer.init(std.testing.allocator, fonts.source(), options);
    defer composer.deinit(std.testing.allocator);
    const text: [5_000]u8 = @splat('x');
    var storage: [5_000]Glyph = undefined;
    try expect_equal(5_000, try composer.compose(.{ .bytes = &text }, &storage));
}

test "composer: a line does not end where a long paragraph is cut, nor is a character" {
    var fonts: TestFonts = .{};
    var composer: Composer = undefined;
    const options: Composer.Options = .{ .families = 1, .limits = .{ .characters = 1_024 } };
    try composer.init(std.testing.allocator, fonts.source(), options);
    defer composer.deinit(std.testing.allocator);
    // With room for all of it, to compare.
    var whole: Composer = undefined;
    try whole.init(std.testing.allocator, fonts.source(), .{ .families = 1 });
    defer whole.deinit(std.testing.allocator);
    var bytes: [4_096]u8 = undefined;
    const family = "👨‍👩‍👧‍👦";
    for ([_]struct { before: u32, part: []const u8 }{
        .{ .before = 0, .part = "The quick brown fox. " },
        .{ .before = 0, .part = "漢字" },
        // Its letters are joined, and change where a word is cut.
        .{ .before = 4, .part = "بسم " },
        // In several places of the limit, without any other place for a line to end.
        .{ .before = 1_010, .part = family },
        .{ .before = 1_022, .part = family },
        .{ .before = 1_023, .part = "e\u{301}" },
        .{ .before = 0, .part = "one\u{1e}two" },
    }) |case| {
        @memset(bytes[0..case.before], 'x');
        var size = case.before;
        while (size + case.part.len <= 3_000) : (size += @intCast(case.part.len)) {
            @memcpy(bytes[size..][0..case.part.len], case.part);
        }
        const text = bytes[0..size];
        var storage: [4_096]Glyph = undefined;
        const glyphs = storage[0..try composer.compose(.{ .bytes = text }, &storage)];
        for (glyphs[0 .. glyphs.len - 1]) |glyph| try expect(!glyph.flags.must_end);
        try expect(glyphs[glyphs.len - 1].flags.must_end);
        var others: [4_096]Glyph = undefined;
        const uncut = others[0..try whole.compose(.{ .bytes = text }, &others)];
        try expect_equal(uncut.len, glyphs.len);
        for (uncut, glyphs) |expected, glyph| try expect_equal(expected.name, glyph.name);
        // Every place where a line may end is the one of the whole text.
        var breaks: LineBreaks = .init(text);
        var graphemes: Graphemes = .init(text);
        var grapheme_end: u32 = 0;
        var offset: u32 = 0;
        var break_next = breaks.next();
        for (glyphs) |glyph| {
            offset += glyph.size;
            while (grapheme_end < offset) {
                const grapheme = graphemes.next().?;
                grapheme_end = grapheme.offset + grapheme.size;
            }
            try expect_equal(offset, grapheme_end);
            const is_break = break_next != null and break_next.?.offset == offset;
            // Several glyphs may draw one character, and the last one says it.
            if (glyph.size > 0) try expect(is_break or !glyph.flags.may_end);
            if (is_break and glyph.flags.may_end) break_next = breaks.next();
        }
        try expect_equal(null, break_next);
    }
}

test "composer: any bytes become glyphs" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const parts = [_][]const u8{
        "a",        " ",        "\xff",     "\xe2\x82",
        "م",
        "ế",
        "\n",       "\u{301}",  "\u{202e}", "\u{2067}",
        "\u{2069}", "(",        ")",        "12",
        "😀",
        "\u{200d}", "\u{fe0f}",
        "漢",
        "\u{0}",    "\t",       "\u{2028}", "\u{feff}",
        "\u{e000}",
        "🇩🇴",
    };
    for (0..400) |seed| {
        var prng: stdx.Prng = .init(seed);
        var bytes: [256]u8 = undefined;
        var size: u32 = 0;
        while (size + 8 < bytes.len) {
            const part = parts[prng.below(parts.len)];
            @memcpy(bytes[size..][0..part.len], part);
            size += @intCast(part.len);
        }
        const glyphs = case.compose(bytes[0..size]);
        for (glyphs) |glyph| try expect(std.math.isFinite(glyph.advance));
        try expect(glyphs[glyphs.len - 1].flags.must_end);
    }
}

test "composer: a letter with two thousand marks is cut, and not refused" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    var text: [1 + 2 * 2_000]u8 = undefined;
    text[0] = 'a';
    for (0..2_000) |index| text[1 + 2 * index ..][0..2].* = "\u{301}".*;
    const glyphs = case.compose(&text);
    try expect(glyphs.len >= 1 and glyphs.len <= 2_001);
}

test "composer: a line ends after what separates two paragraphs of a text in sections" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    for ([_][]const u8{ "\n", "\r", "\r\n", "\u{85}", "\u{2029}" }) |separator| {
        var room: [8]u8 = undefined;
        const glyphs = case.compose(try std.fmt.bufPrint(&room, "a{s}b", .{separator}));
        try expect(glyphs[glyphs.len - 2].flags.must_end);
        try expect(!glyphs[0].flags.must_end);
    }
}

test "composer: a space with a mark on it is seen, also at the end of a line" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    for (case.compose("a \u{301}")) |glyph| try expect(!glyph.flags.is_space);
    const alone = case.compose("a ");
    try expect(alone[1].flags.is_space);
}

test "composer: tabs between hebrew columns keep the order of the paragraph" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    // It starts with a letter from left to right, so the first column is the one on the left. The
    // spaces before the tab go with it.
    const glyphs = case.compose("a א \tב");
    try expect_equal(0, glyphs[0].level);
    try expect_equal(1, glyphs[2].level);
    try expect_equal(0, glyphs[3].level);
    try expect_equal(0, glyphs[4].level);
    try expect_equal(1, glyphs[5].level);
}

test "composer: a plain text gives the same glyphs by the short path and by the long one" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    try expect(case.composer.has_plain[0]);
    const long = try std.testing.allocator.create(Case);
    defer std.testing.allocator.destroy(long);
    long.* = .{};
    try long.init();
    defer long.deinit();
    long.composer.avoids_plain = true;
    // What is not plain comes too, so that a text goes from one path to the other.
    const rare = [_][]const u8{ "\t", "\r\n", "é", "م", "😀", "\u{301}", "\u{7f}" };
    for (0..2_000) |seed| {
        var prng: stdx.Prng = .init(seed);
        var bytes: [2_600]u8 = undefined;
        // Some are longer than what goes to HarfBuzz in one call.
        const wanted = 1 + prng.below(if (seed % 40 == 0) bytes.len - 8 else 300);
        const has_rare = prng.below(4) == 0;
        const only_signs = prng.below(4) == 0;
        var size: u32 = 0;
        while (size < wanted) {
            const kind = prng.below(40);
            if (kind == 0 and has_rare) {
                const part = rare[prng.below(rare.len)];
                @memcpy(bytes[size..][0..part.len], part);
                size += @intCast(part.len);
                continue;
            }
            const codes: u32 = if (only_signs) 32 else 95;
            const code: u8 = @intCast(' ' + prng.below(codes));
            bytes[size] = if (kind == 1) '\n' else if (kind < 8) ' ' else code;
            size += 1;
        }
        const short = case.compose(bytes[0..size]);
        const other = long.compose(bytes[0..size]);
        try expect_equal(other.len, short.len);
        for (other, short) |expected, found| try expect_equal(expected, found);
    }
}

test "composer: a long paragraph takes the short path in every piece that is plain" {
    var fonts: TestFonts = .{};
    var composers: [2]Composer = undefined;
    const options: Composer.Options = .{ .families = 1, .limits = .{ .characters = 1_024 } };
    try composers[0].init(std.testing.allocator, fonts.source(), options);
    defer composers[0].deinit(std.testing.allocator);
    try composers[1].init(std.testing.allocator, fonts.source(), options);
    defer composers[1].deinit(std.testing.allocator);
    composers[1].avoids_plain = true;
    const rare = [_][]const u8{ "\n", "é", "م", "\u{301}", "\u{2029}", "\t" };
    for (0..200) |seed| {
        var prng: stdx.Prng = .init(seed);
        var bytes: [3_500]u8 = undefined;
        // Some have no place for a line to end, as what is written in base64.
        const has_spaces = prng.below(3) > 0;
        for (&bytes) |*byte| {
            const is_space = has_spaces and prng.below(7) == 0;
            byte.* = if (is_space) ' ' else @intCast('a' + prng.below(26));
        }
        // After the first piece, around the place where it is cut, or nowhere.
        const place = ([_]u32{ 1_015 + prng.below(20), 1_030 + prng.below(2_400), 0 })[seed % 3];
        const part = rare[prng.below(rare.len)];
        if (place > 0) @memcpy(bytes[place..][0..part.len], part);
        var storage: [2][3_600]Glyph = undefined;
        var counts: [2]u32 = undefined;
        for (&composers, &storage, &counts) |*composer, *glyphs, *count| {
            composer.plain_count = 0;
            count.* = try composer.compose(.{ .bytes = &bytes }, glyphs);
        }
        try expect_equal(counts[1], counts[0]);
        const long = storage[1][0..counts[1]];
        for (long, storage[0][0..counts[0]]) |expected, found| try expect_equal(expected, found);
        try expect_equal(0, composers[1].plain_count);
        // All of it, or at least the first piece, which is longer when it can be cut anywhere.
        const least: u32 = if (place == 0) bytes.len else if (has_spaces) 950 else 1_000;
        try expect(composers[0].plain_count >= least);
    }
}

test "composer: a text with many lines does not ask for the space of each one" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const asked = case.composer.fonts.wanted_count;
    var bytes: [300]u8 = @splat('\n');
    for (0..100) |index| bytes[3 * index] = '\t';
    try expect_equal(300, case.compose(&bytes).len);
    try expect_equal(asked, case.composer.fonts.wanted_count);
}

test "composer: a word that is cut at a soft hyphen shows a hyphen, and only there" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const hyphen = case.compose("-")[0];
    const Stored = struct {
        store: glyph_store.GlyphStore,
        chain: glyph_store.Chain,

        fn init(glyphs: []const Glyph) !@This() {
            var store: glyph_store.GlyphStore = try .init(std.testing.allocator, 64);
            return .{ .store = store, .chain = store.add(glyphs) };
        }

        fn width(stored: *@This()) f32 {
            defer stored.store.deinit(std.testing.allocator);
            return lines_zig.widths(stored.store.cursor(stored.chain), false).max;
        }
    };
    var plain: Stored = try .init(case.compose("Donaudampfschiff"));
    const width_plain = plain.width();
    var start: Stored = try .init(case.compose("Donaudampf"));
    const width_start = start.width();

    var stored: Stored = try .init(case.compose("Donau\u{ad}dampf\u{ad}schiff"));
    const cursor = stored.store.cursor(stored.chain);
    var lines: lines_zig.Lines = .init(cursor, 4);
    var count: u32 = 0;
    while (lines.next()) |line| : (count += 1) {
        const glyphs = lines_zig.visual(line, &case.line);
        const last = glyphs[glyphs.len - 1];
        try expect_equal(count < 2, line.has_hyphen);
        try expect_equal(line.has_hyphen, last.name == hyphen.name);
        if (line.has_hyphen) {
            try std.testing.expectApproxEqAbs(hyphen.advance, last.advance, 0.001);
        }
        var width: f32 = 0;
        for (glyphs) |glyph| width += glyph.advance;
        try std.testing.expectApproxEqAbs(line.width, width, 0.001);
        try expect(width <= 4.001);
    }
    try expect_equal(3, count);
    // With room for the letters and not for the hyphen, the word is cut before.
    lines = .init(cursor, width_start + hyphen.advance / 2);
    try expect(lines.next().?.has_hyphen);
    try expect_equal("Donau\u{ad}".len, lines.offset);
    // In one line none is seen, and it is as wide as without them.
    try std.testing.expectApproxEqAbs(width_plain, stored.width(), 0.001);
}

/// Before the font with Arabic there are some that nothing can be drawn with.
const Refused = struct {
    fonts: TestFonts = .{},
    count: u32,
    /// Whether they have a file, which is not one of a font that is seen.
    has_files: bool,
    loads: u32 = 0,

    const first = 1_000;

    fn find(context: *anyopaque, wanted: FontSource.Wanted, previous: ?u32) ?u32 {
        const refused: *Refused = @ptrCast(@alignCast(context));
        const end = first + refused.count;
        const is_past = wanted.code < 0x600 or if (previous) |last| last < first else false;
        const next = if (previous) |last| last + 1 else first;
        if (!is_past and next < end) return next;
        const other = if (is_past) previous else null;
        return TestFonts.find(&refused.fonts, wanted, other);
    }

    fn load(context: *anyopaque, candidate: u32) ?FontFile {
        const refused: *Refused = @ptrCast(@alignCast(context));
        if (candidate < first) return TestFonts.load(&refused.fonts, candidate);
        refused.loads += 1;
        return if (refused.has_files) .{ .bytes = files.bits } else null;
    }
};

test "composer: a font that is refused is opened once, and the ones after it have their turn" {
    for ([_]bool{ false, true }) |has_files| for ([_]u32{ 1, 8, 40, 2_000 }) |count| {
        var refused: Refused = .{ .count = count, .has_files = has_files };
        const source: FontSource = .{
            .context = &refused,
            .find = &Refused.find,
            .load = &Refused.load,
        };
        var composer: Composer = undefined;
        try composer.init(std.testing.allocator, source, .{ .families = 1 });
        defer composer.deinit(std.testing.allocator);
        var storage: [16]Glyph = undefined;
        // More than there are places to remember, so the last ones are not seen, and nobody goes
        // on opening files for each letter.
        const is_too_many = count == 2_000;
        for (0x627..0x63b) |code| {
            var room: [4]u8 = undefined;
            const size = try std.unicode.utf8Encode(@intCast(code), &room);
            const made = try composer.compose(.{ .bytes = room[0..size] }, &storage);
            for (storage[0..made]) |glyph| try expect_equal(is_too_many, glyph.name.index == 0);
        }
        try expect(refused.loads <= count);
        if (!is_too_many) try expect_equal(count, refused.loads);
    };
}
