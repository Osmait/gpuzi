//! Runs every case that Unicode publishes against `src/text`.
//!
//! Usage: conformance DIRECTORY --ledger FILE, where DIRECTORY has the files compressed with gzip.
//!
//! Each file has to give exactly the number of cases written here. So a file that changes, or a
//! line that this program does not understand, is a failure and not one case less.

const std = @import("std");
const gzip = @import("gzip");
const ledger = @import("ledger");
const test_fonts = @import("test_fonts");
const text = @import("text");

/// The longest case of any file is shorter.
const characters_max = 256;
const bytes_max = 4 * characters_max;
const failures_shown_max = 10;

/// What a file expects of a character that rule X9 takes away: nothing.
const anything = 255;

const Tally = struct {
    name: []const u8,
    cases: u32 = 0,
    failed: u32 = 0,

    fn count(tally: *Tally, passed: bool, line: []const u8) void {
        tally.cases += 1;
        if (passed) return;
        tally.failed += 1;
        if (tally.failed > failures_shown_max) return;
        std.debug.print("{s}: {s}\n", .{ tally.name, line[0..@min(line.len, 300)] });
    }

    fn finish(tally: *const Tally, expected: u32) !void {
        std.debug.print("{s}: {d} cases, {d} failed\n", .{
            tally.name,
            tally.cases,
            tally.failed,
        });
        if (tally.failed > 0) return error.CaseFailed;
        if (tally.cases != expected) return error.OtherNumberOfCases;
    }
};

/// Some characters and where each one starts.
const Subject = struct {
    bytes: [bytes_max]u8 = undefined,
    offsets: [characters_max + 1]u32 = undefined,
    size: u32 = 0,
    count: u32 = 0,

    fn add(subject: *Subject, code: u21) !void {
        if (subject.count == characters_max) return error.CaseTooLong;
        const size = try std.unicode.utf8Encode(code, subject.bytes[subject.size..]);
        subject.offsets[subject.count] = subject.size;
        subject.count += 1;
        subject.size += size;
        subject.offsets[subject.count] = subject.size;
    }

    fn slice(subject: *const Subject) []const u8 {
        return subject.bytes[0..subject.size];
    }

    fn index_of(subject: *const Subject, offset: u32) !u32 {
        const offsets = subject.offsets[0 .. subject.count + 1];
        const index = std.mem.indexOfScalar(u32, offsets, offset) orelse
            return error.InsideOfCharacter;
        return @intCast(index);
    }
};

const Numbers = struct {
    values: [characters_max]u8 = undefined,
    count: u32 = 0,

    /// Numbers with spaces between them, where `x` stands for anything.
    fn parse(line: []const u8) !Numbers {
        var numbers: Numbers = .{};
        var words = std.mem.tokenizeAny(u8, line, " \t\r");
        while (words.next()) |word| {
            const is_free = std.mem.eql(u8, word, "x");
            numbers.values[numbers.count] = if (is_free)
                anything
            else
                try std.fmt.parseInt(u8, word, 10);
            numbers.count += 1;
        }
        return numbers;
    }
};

/// One paragraph in one line, against the levels after rule L1 and the order after rule L2.
fn is_directed_right(
    bidi: *text.Bidi,
    subject: *const Subject,
    direction: text.Direction,
    paragraph_level: ?u8,
    levels: *const Numbers,
    order: *const Numbers,
) !bool {
    const paragraph = try bidi.analyze(subject.slice(), direction);
    if (paragraph.size != subject.size) return false;
    if (paragraph_level) |level| if (paragraph.level != level) return false;
    if (levels.count != subject.count) return error.CaseHasOtherLength;
    var storage: [characters_max]text.Run = undefined;
    const runs = try bidi.visual_runs(0, paragraph.size, &storage);
    return are_seen_right(subject, runs, levels, order);
}

/// The pieces from left to right, against the levels and the order that a case gives.
fn are_seen_right(
    subject: *const Subject,
    runs: []const text.Run,
    levels: *const Numbers,
    order: *const Numbers,
) !bool {
    var place: u32 = 0;
    var seen: u32 = 0;
    for (runs) |run| {
        const first = try subject.index_of(run.offset);
        const end = try subject.index_of(run.offset + run.size);
        for (first..end) |step| {
            const index = if (run.is_right_to_left()) first + end - 1 - step else step;
            seen += 1;
            if (levels.values[index] == anything) continue;
            if (levels.values[index] != run.level) return false;
            if (place == order.count or order.values[place] != index) return false;
            place += 1;
        }
    }
    return place == order.count and seen == subject.count;
}

/// The way of an app: glyphs with a font, in lines, and then the letters of a line as the caret
/// and the mouse find them. The paragraph says its own direction there, so this takes only the
/// cases that say the same.
const Page = struct {
    composer: text.Composer = undefined,
    store: text.GlyphStore = undefined,
    glyphs: [bytes_max]text.Glyph = undefined,
    letters: text.LettersStorage = undefined,

    fn init(page: *Page, allocator: std.mem.Allocator) !void {
        const source: text.FontSource = .{ .context = page, .find = &find, .load = &load };
        try page.composer.init(allocator, source, .{ .families = 1 });
        page.store = try .init(allocator, bytes_max);
    }

    fn find(_: *anyopaque, wanted: text.FontSource.Wanted, previous: ?u32) ?u32 {
        return test_fonts.find(wanted.code, wanted.is_emoji, previous);
    }

    fn load(_: *anyopaque, candidate: u32) ?text.FontFile {
        return .{ .bytes = test_fonts.all[candidate] };
    }

    fn is_directed_right(
        page: *Page,
        subject: *const Subject,
        levels: *const Numbers,
        order: *const Numbers,
    ) !bool {
        const written: text.Written = .{ .bytes = subject.slice() };
        const count = try page.composer.compose(written, &page.glyphs);
        const chain = page.store.add(page.glyphs[0..count]);
        defer page.store.release(chain);
        var lines: text.Lines = .init(page.store.cursor(chain), std.math.floatMax(f32));
        const line = lines.next().?;
        // A few cases have a line break inside, and then each line has its own order.
        if (lines.next() != null) return error.SeveralLines;
        var storage: [characters_max]text.Run = undefined;
        const letters = text.letters_of(line, &page.letters);
        for (letters, storage[0..letters.len]) |each, *run| run.* = .{
            .offset = each.offset,
            .size = each.size,
            .level = each.level,
        };
        return are_seen_right(subject, storage[0..letters.len], levels, order);
    }
};

/// One character for each Bidi_Class. None of them is a bracket.
fn character_of(class: []const u8) !u21 {
    const characters = .{
        .L = 'a',
        .R = 0x5d0,
        .AL = 0x627,
        .EN = '0',
        .ES = '+',
        .ET = '%',
        .AN = 0x661,
        .CS = ',',
        .NSM = 0x300,
        .BN = 0xad,
        .B = 0x2029,
        .S = '\t',
        .WS = ' ',
        .ON = '!',
        .LRE = 0x202a,
        .RLE = 0x202b,
        .PDF = 0x202c,
        .LRO = 0x202d,
        .RLO = 0x202e,
        .LRI = 0x2066,
        .RLI = 0x2067,
        .FSI = 0x2068,
        .PDI = 0x2069,
    };
    inline for (@typeInfo(@TypeOf(characters)).@"struct".field_names) |name| {
        if (std.mem.eql(u8, name, class)) return @field(characters, name);
    }
    return error.UnknownClass;
}

fn run_bidi_test(bidi: *text.Bidi, page: *Page, file: []const u8) !void {
    const cases_expected = 770_241;
    var tally: Tally = .{ .name = "BidiTest" };
    var tally_page: Tally = .{ .name = "BidiTest in lines" };
    var levels: Numbers = .{};
    var order: Numbers = .{};
    var lines = std.mem.splitScalar(u8, file, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        const levels_key = "@Levels:";
        const order_key = "@Reorder:";
        if (std.mem.startsWith(u8, line, levels_key)) {
            levels = try .parse(line[levels_key.len..]);
            continue;
        }
        if (std.mem.startsWith(u8, line, order_key)) {
            order = try .parse(line[order_key.len..]);
            continue;
        }
        var fields = std.mem.splitScalar(u8, line, ';');
        var subject: Subject = .{};
        var classes = std.mem.tokenizeAny(u8, fields.first(), " \t");
        while (classes.next()) |class| try subject.add(try character_of(class));
        const bits = std.mem.trim(u8, fields.next() orelse return error.WrongLine, " \r");
        const directions = try std.fmt.parseInt(u3, bits, 16);
        for ([_]text.Direction{ .automatic, .left_to_right, .right_to_left }, 0..) |each, bit| {
            if (directions >> @intCast(bit) & 1 == 0) continue;
            const passed = try is_directed_right(bidi, &subject, each, null, &levels, &order);
            tally.count(passed, line);
        }
        if (directions & 1 == 0) continue;
        tally_page.count(try page.is_directed_right(&subject, &levels, &order), line);
    }
    try tally.finish(cases_expected);
    try tally_page.finish(256_747);
}

fn run_bidi_character_test(bidi: *text.Bidi, page: *Page, file: []const u8) !void {
    const cases_expected = 91_707;
    var tally: Tally = .{ .name = "BidiCharacterTest" };
    var tally_page: Tally = .{ .name = "BidiCharacterTest in lines" };
    var lines = std.mem.splitScalar(u8, file, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var fields: [5][]const u8 = undefined;
        var parts = std.mem.splitScalar(u8, line, ';');
        for (&fields) |*field| field.* = parts.next() orelse return error.WrongLine;
        var subject: Subject = .{};
        var codes = std.mem.tokenizeScalar(u8, fields[0], ' ');
        while (codes.next()) |code| try subject.add(try std.fmt.parseInt(u21, code, 16));
        const direction: text.Direction = switch (try std.fmt.parseInt(u8, fields[1], 10)) {
            0 => .left_to_right,
            1 => .right_to_left,
            2 => .automatic,
            else => return error.WrongLine,
        };
        const level = try std.fmt.parseInt(u8, fields[2], 10);
        const levels: Numbers = try .parse(fields[3]);
        const order: Numbers = try .parse(fields[4]);
        tally.count(
            try is_directed_right(bidi, &subject, direction, level, &levels, &order),
            line,
        );
        if ((try bidi.analyze(subject.slice(), .automatic)).level != level) continue;
        tally_page.count(try page.is_directed_right(&subject, &levels, &order), line);
    }
    try tally.finish(cases_expected);
    try tally_page.finish(45_832);
}

/// Where a piece ends, for each of the three that split a text.
const Breaks = std.StaticBitSet(characters_max + 1);

fn line_breaks(subject: *const Subject) !Breaks {
    var found: Breaks = .empty;
    var breaks: text.LineBreaks = .init(subject.slice());
    while (breaks.next()) |each| found.set(try subject.index_of(each.offset));
    return found;
}

fn piece_breaks(comptime Pieces: type, subject: *const Subject) !Breaks {
    var found: Breaks = .empty;
    found.set(0);
    var pieces: Pieces = .init(subject.slice());
    while (pieces.next()) |each| found.set(try subject.index_of(each.offset + each.size));
    return found;
}

/// Lines such as `÷ 0061 × 0308 ÷`, where `÷` is a break and `×` is not.
fn run_break_test(
    name: []const u8,
    file: []const u8,
    cases_expected: u32,
    find_breaks: *const fn (*const Subject) anyerror!Breaks,
) !void {
    var tally: Tally = .{ .name = name };
    var lines = std.mem.splitScalar(u8, file, '\n');
    while (lines.next()) |line| {
        const data = line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
        var words = std.mem.tokenizeAny(u8, data, " \t\r");
        var subject: Subject = .{};
        var expected: Breaks = .empty;
        var signs: u32 = 0;
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, "÷")) {
                expected.set(subject.count);
                signs += 1;
            } else if (std.mem.eql(u8, word, "×")) {
                signs += 1;
            } else {
                try subject.add(try std.fmt.parseInt(u21, word, 16));
            }
        }
        if (signs == 0) continue;
        if (signs != subject.count + 1) return error.WrongLine;
        tally.count(expected.eql(try find_breaks(&subject)), line);
    }
    try tally.finish(cases_expected);
}

/// The list of every emoji that keyboards offer. Each one is one grapheme, and is drawn as emoji.
/// Of the ones that the list calls unqualified, only those with a joiner say what they want.
fn run_emoji_test(file: []const u8) !void {
    const cases_expected = 5_244;
    var tally: Tally = .{ .name = "emoji-test" };
    var lines = std.mem.splitScalar(u8, file, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, line, ';');
        var subject: Subject = .{};
        var has_joiner = false;
        var codes = std.mem.tokenizeScalar(u8, fields.first(), ' ');
        while (codes.next()) |word| {
            const code = try std.fmt.parseInt(u21, word, 16);
            has_joiner = has_joiner or code == 0x200d;
            try subject.add(code);
        }
        const status = std.mem.trimStart(u8, fields.next() orelse return error.WrongLine, " ");
        const is_vague = std.mem.startsWith(u8, status, "unqualified");
        const expected = !is_vague or has_joiner;
        var graphemes: text.Graphemes = .init(subject.slice());
        const is_whole = graphemes.next().?.size == subject.size;
        tally.count(is_whole and text.is_emoji(subject.slice()) == expected, line);
    }
    try tally.finish(cases_expected);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 4) return error.WrongArguments;
    if (!std.mem.eql(u8, arguments[2], "--ledger")) return error.WrongArguments;
    const names = [_][]const u8{
        "BidiTest.txt",      "BidiCharacterTest.txt", "LineBreakTest.txt", "GraphemeBreakTest.txt",
        "WordBreakTest.txt", "emoji-test.txt",
    };
    var files: [names.len][]const u8 = undefined;
    for (&files, names) |*file, name| file.* = try gzip.read(arena, init.io, arguments[1], name);
    var bidi: text.Bidi = try .init(arena, characters_max);
    const page = try arena.create(Page);
    page.* = .{};
    try page.init(arena);
    try run_bidi_test(&bidi, page, files[0]);
    try run_bidi_character_test(&bidi, page, files[1]);
    const Graphemes = struct {
        fn find(subject: *const Subject) anyerror!Breaks {
            return piece_breaks(text.Graphemes, subject);
        }
    };
    const Words = struct {
        fn find(subject: *const Subject) anyerror!Breaks {
            return piece_breaks(text.Words, subject);
        }
    };
    try run_break_test("LineBreakTest", files[2], 19_346, line_breaks);
    try run_break_test("GraphemeBreakTest", files[3], 853, Graphemes.find);
    try run_break_test("WordBreakTest", files[4], 1_944, Words.find);
    try run_emoji_test(files[5]);
    try ledger.write(init.io, arguments[3], &.{ "text.unicode", "text.emoji" });
}
