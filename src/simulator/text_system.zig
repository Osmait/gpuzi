//! Writes texts that nobody would write, and compares what `src/text` says of them with the rules
//! of Unicode written a second time, slowly, in `text_bidi_model.zig` and `text_breaks_model.zig`.
//!
//! The text is a list of letters of `text_letters.zig`. Some of them are bytes that are not UTF-8.

const std = @import("std");
const stdx = @import("stdx");
const text = @import("text");
const bidi_model = @import("text_bidi_model.zig");
const breaks_model = @import("text_breaks_model.zig");
const text_letters = @import("text_letters.zig");
const assert = stdx.assert;

const Letter = text_letters.Letter;
const letters = &text_letters.letters;

/// More than the levels and the brackets that the rules allow at the same time.
const length_max = 400;
const bytes_max = 4 * length_max;
const noise_size = 64;
/// From here on, `random_event_long` decides.
const long = 40;
/// So many pairs of isolates reach the deepest level, and so many brackets fill their list.
const near_limits = [2]u32{ 60, 66 };

pub const TextSystem = struct {
    pub const name = "text";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "directions_follow_unicode",
        "line_breaks_follow_unicode",
        "graphemes_follow_unicode",
        "words_follow_unicode",
        "scripts_are_whole",
        "emoji_follow_unicode",
    };
    /// Places and choices that do not fit the state wrap around, so any event is right.
    pub const Event = union(enum) {
        insert: struct { place: u32, choice: u32 },
        remove: u32,
        /// Adds the same two letters many times: long runs, and deep nesting.
        repeat: struct { choices: [2]u32, count: u32 },
        clear,
        /// The line is between two places, and `room` is for how many runs.
        directions: struct { direction: u32, places: [2]u32, room: u32 },
        line_breaks,
        pieces,
        /// Bytes that mean nothing, read by everything.
        noise: u64,
    };
    pub const Options = struct {
        /// How long a paragraph may be.
        characters_max: u32,
        /// The letters that this run uses, so that they meet often: some neighbors of the list,
        /// which are often of the same script, and a few others.
        choice_first: u32,
        choice_count: u32,
        choices_other: [4]u32,
    };
    pub const Situation = enum {
        empty,
        wrong_bytes,
        right_to_left,
        several_levels,
        two_paragraphs,
        too_deep,
        too_many_brackets,
        exactly_full,
        one_too_many,
        runs_exactly_full,
        runs_one_too_many,
        mandatory_break,
        long_grapheme,
        long_word,
        script_after_bracket,
        emoji,
    };

    options: Options,
    content: [length_max]u32 = undefined,
    count: u32 = 0,
    bidi: text.Bidi,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        const is_mixed = prng.chance(50);
        const count: u32 = if (is_mixed) letters.len else prng.between(2, 12);
        var others: [4]u32 = undefined;
        for (&others) |*other| other.* = prng.below(letters.len);
        return .{
            .choices_other = others,
            .characters_max = if (prng.chance(50)) length_max else prng.between(1, 24),
            .choice_first = prng.below(letters.len),
            .choice_count = count,
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !TextSystem {
        assert(options.characters_max <= length_max);
        return .{
            .options = options,
            .bidi = try .init(arena, options.characters_max),
            .situations = situations,
        };
    }

    pub fn random_event(system: *const TextSystem, prng: *stdx.Prng) Event {
        const place = prng.below(length_max);
        if (system.count > long) return system.random_event_long(prng);
        return switch (prng.below(100)) {
            0...59 => .{ .insert = .{ .place = place, .choice = system.random_choice(prng) } },
            60...66 => .{ .remove = place },
            67 => .clear,
            68...69 => .{ .repeat = .{
                .choices = random_pair(system, prng),
                .count = if (prng.chance(50))
                    prng.between(near_limits[0], near_limits[1])
                else
                    prng.between(2, length_max * 2 / 5),
            } },
            70...71 => .{ .noise = prng.next() },
            72...81 => .line_breaks,
            82...89 => .pieces,
            else => .{ .directions = .{
                .direction = prng.below(3),
                .places = .{ place, prng.below(length_max) },
                .room = if (prng.chance(80)) length_max else prng.below(6),
            } },
        };
    }

    /// A long text takes much longer to check, so it does not stay for long. What is interesting
    /// is how it ends: for example, what closes everything that was opened.
    fn random_event_long(system: *const TextSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...9 => .clear,
            10...12 => .line_breaks,
            13...15 => .pieces,
            16...39 => .{ .directions = .{
                .direction = prng.below(3),
                .places = .{ 0, prng.below(length_max) },
                .room = length_max,
            } },
            40...54 => .{ .repeat = .{
                .choices = closing[prng.below(closing.len)],
                .count = prng.between(1, 4),
            } },
            else => .{ .insert = .{
                .place = system.count,
                .choice = letters_directing[prng.below(letters_directing.len)],
            } },
        };
    }

    fn random_choice(system: *const TextSystem, prng: *stdx.Prng) u32 {
        // What decides directions, also in runs that do not have it among their letters.
        if (prng.chance(10)) return letters_directing[prng.below(letters_directing.len)];
        if (prng.chance(30)) return system.options.choices_other[prng.below(4)];
        return (system.options.choice_first + prng.below(system.options.choice_count)) %
            @as(u32, letters.len);
    }

    fn random_pair(system: *const TextSystem, prng: *stdx.Prng) [2]u32 {
        if (prng.chance(50)) return .{ system.random_choice(prng), system.random_choice(prng) };
        // These go deeper each time.
        return nesting[prng.below(nesting.len)];
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .repeat => |repeat| {
                if (repeat.count <= 1) return null;
                return .{ .repeat = .{ .choices = repeat.choices, .count = repeat.count - 1 } };
            },
            .insert => |insert| {
                if (insert.place == 0) return null;
                return .{ .insert = .{ .place = insert.place / 2, .choice = insert.choice } };
            },
            .remove, .clear, .directions, .line_breaks, .pieces, .noise => return null,
        }
    }

    /// Returns a value that describes what was observed, for comparing runs.
    pub fn apply(system: *TextSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .insert => |insert| system.add(insert.place, insert.choice),
            .remove => |place| if (system.count > 0) {
                const index = place % system.count;
                const rest = system.content[index + 1 .. system.count];
                @memmove(system.content[index..][0..rest.len], rest);
                system.count -= 1;
            },
            .repeat => |repeat| for (0..repeat.count) |_| {
                for (repeat.choices) |choice| system.add(system.count, choice);
            },
            .clear => system.count = 0,
            .directions => |wanted| {
                const subject = system.spell();
                return system.check_directions(
                    &subject,
                    @fromBackingInt(@intCast(wanted.direction % 3)),
                    wanted.places,
                    @min(wanted.room, length_max),
                );
            },
            .line_breaks => return system.check_line_breaks(&system.spell()),
            .pieces => {
                const subject = system.spell();
                var digest = try system.check_graphemes(&subject);
                digest = mix(digest, try system.check_words(&subject));
                return mix(digest, try system.check_scripts(&subject));
            },
            .noise => |seed| return check_noise(&system.bidi, seed),
        }
        return 0;
    }

    fn add(system: *TextSystem, place: u32, choice: u32) void {
        if (system.count == length_max) return;
        const index = place % (system.count + 1);
        const rest = system.content[index..system.count];
        @memmove(system.content[index + 1 ..][0..rest.len], rest);
        system.content[index] = choice % @as(u32, letters.len);
        system.count += 1;
    }

    fn count_situation(system: *TextSystem, situation: Situation, reached: bool) void {
        if (reached) system.situations.getPtr(situation).* += 1;
    }

    const Subject = struct {
        letters: [length_max]Letter = undefined,
        count: u32 = 0,
        bytes: [bytes_max]u8 = undefined,
        /// One for each letter, and the end.
        offsets: [length_max + 1]u32 = undefined,

        fn all(subject: *const Subject) []const Letter {
            return subject.letters[0..subject.count];
        }

        fn slice(subject: *const Subject) []const u8 {
            return subject.bytes[0..subject.offsets[subject.count]];
        }

        fn index_of(subject: *const Subject, offset: u32) !u32 {
            const offsets = subject.offsets[0 .. subject.count + 1];
            const index = std.mem.indexOfScalar(u32, offsets, offset) orelse
                return error.CutsCharacter;
            return @intCast(index);
        }
    };

    fn spell(system: *TextSystem) Subject {
        var subject: Subject = .{ .count = system.count };
        var size: u32 = 0;
        for (system.content[0..system.count], 0..) |choice, index| {
            const letter = letters[choice];
            subject.letters[index] = letter;
            subject.offsets[index] = size;
            @memcpy(subject.bytes[size..][0..letter.size], letter.bytes[0..letter.size]);
            size += letter.size;
            system.count_situation(.wrong_bytes, letter.code == 0xfffd);
        }
        subject.offsets[system.count] = size;
        system.count_situation(.empty, system.count == 0);
        return subject;
    }

    /// Each paragraph of the text, whole and then one line of it.
    fn check_directions(
        system: *TextSystem,
        subject: *const Subject,
        direction: text.Direction,
        places: [2]u32,
        room: u32,
    ) !u64 {
        var digest: u64 = 0;
        var first: u32 = 0;
        while (first < subject.count) {
            const end = paragraph_end(subject.all(), first);
            const bytes = subject.slice()[subject.offsets[first]..];
            const is_long = end - first > system.options.characters_max;
            system.count_situation(.exactly_full, end - first == system.options.characters_max);
            system.count_situation(.one_too_many, end - first == system.options.characters_max + 1);
            system.count_situation(.two_paragraphs, first > 0);
            if (system.bidi.analyze(bytes, direction)) |paragraph| {
                if (is_long) return error.LongParagraphAccepted;
                const size = subject.offsets[end] - subject.offsets[first];
                if (paragraph.size != size) return error.WrongParagraph;
                digest = mix(digest, paragraph.level);
                const line = [2]u32{
                    @min(places[0] % (end - first + 1), places[1] % (end - first + 1)),
                    @max(places[0] % (end - first + 1), places[1] % (end - first + 1)),
                };
                var model: bidi_model.Model = .{};
                model.resolve(subject.letters[first..end], switch (direction) {
                    .automatic => null,
                    .left_to_right => 0,
                    .right_to_left => 1,
                });
                digest = mix(digest, try system.check_levels(subject, first, &model));
                digest = mix(digest, try system.check_line(subject, first, &model, line, room));
            } else |_| {
                if (!is_long) return error.ShortParagraphRefused;
                if (system.bidi.level_runs().bidi.count != 0) return error.RefusedButFull;
            }
            first = end;
        }
        return digest;
    }

    /// P1, where a CR and the LF after it are one separator.
    fn paragraph_end(content: []const Letter, first: u32) u32 {
        for (content[first..], first..) |letter, index| {
            const end: u32 = @intCast(index + 1);
            if (letter.bidi != .b) continue;
            if (letter.code == '\r' and end < content.len and content[end].code == '\n') continue;
            return end;
        }
        return @intCast(content.len);
    }

    fn check_levels(
        system: *TextSystem,
        subject: *const Subject,
        first: u32,
        model: *const bidi_model.Model,
    ) !u64 {
        if (system.bidi.paragraph.level != model.level) return error.WrongParagraphLevel;
        const start = subject.offsets[first];
        var runs = system.bidi.level_runs();
        var index = first;
        var digest: u64 = 0;
        var before: ?text.Level = null;
        while (runs.next()) |run| {
            if (run.offset + start != subject.offsets[index]) return error.PiecesDoNotMeet;
            if (run.size == 0 or before == run.level) return error.RunSplit;
            if (run.level > text.level_max) return error.TooDeep;
            before = run.level;
            digest = mix(digest, run.level);
            const end = try subject.index_of(start + run.offset + run.size);
            while (index < end) : (index += 1) {
                const class = subject.letters[index].bidi;
                if (bidi_model.Model.is_removed(class)) continue;
                if (model.levels[index - first] != run.level) return error.WrongLevel;
            }
        }
        if (index - first != model.text.len) return error.PieceLost;
        system.count_situation(.right_to_left, model.level == 1);
        system.count_situation(.several_levels, before != null and before != model.level);
        system.count_situation(.too_deep, model.overflowed);
        system.count_situation(.too_many_brackets, model.brackets_overflowed);
        return digest;
    }

    fn check_line(
        system: *TextSystem,
        subject: *const Subject,
        first: u32,
        model: *const bidi_model.Model,
        line: [2]u32,
        room: u32,
    ) !u64 {
        const start = subject.offsets[first];
        const from = subject.offsets[first + line[0]] - start;
        const to = subject.offsets[first + line[1]] - start;
        var storage: [length_max]text.Run = undefined;
        const runs = try system.bidi.visual_runs(from, to, &storage);
        var fewer: [length_max]text.Run = undefined;
        if (system.bidi.visual_runs(from, to, fewer[0..room])) |_| {
            if (runs.len > room) return error.RunsDoNotFit;
            system.count_situation(.runs_exactly_full, runs.len == room);
        } else |_| {
            if (runs.len <= room) return error.RefusedWithRoom;
            system.count_situation(.runs_one_too_many, runs.len == room + 1);
        }
        var seen: [length_max]u32 = undefined;
        var levels: [length_max]u8 = undefined;
        const count = model.order(line[0], line[1], &seen, &levels);
        var place: u32 = 0;
        var covered: u32 = 0;
        var digest: u64 = 0;
        for (runs) |run| {
            const begin = try subject.index_of(start + run.offset) - first;
            const end = try subject.index_of(start + run.offset + run.size) - first;
            digest = mix(digest, run.offset);
            covered += run.size;
            for (begin..end) |step| {
                const index = if (run.is_right_to_left()) begin + end - 1 - step else step;
                if (bidi_model.Model.is_removed(model.text[index].bidi)) continue;
                if (place == count or seen[place] != index) return error.WrongOrder;
                if (levels[index] != run.level) return error.WrongLevelInLine;
                place += 1;
            }
        }
        if (place != count or covered != to - from) return error.PieceLost;
        return digest;
    }

    fn check_line_breaks(system: *TextSystem, subject: *const Subject) !u64 {
        var breaks: text.LineBreaks = .init(subject.slice());
        var lines: breaks_model.Lines = .{};
        lines.fill(subject.all());
        var digest: u64 = 0;
        for (1..subject.count + 1) |index| {
            const expected = breaks_model.line_break(subject.all(), &lines, index);
            if (expected == .none) continue;
            const found = breaks.next() orelse return error.LineBreakMissing;
            if (found.offset > subject.offsets[index]) return error.LineBreakMissing;
            if (found.offset < subject.offsets[index]) return error.LineBreakTooMany;
            if (found.mandatory != (expected == .mandatory)) return error.WrongKindOfBreak;
            const is_end = index == subject.count;
            system.count_situation(.mandatory_break, found.mandatory and !is_end);
            digest = mix(digest, found.offset);
        }
        if (breaks.next() != null) return error.LineBreakTooMany;
        return digest;
    }

    fn check_graphemes(system: *TextSystem, subject: *const Subject) !u64 {
        var graphemes: text.Graphemes = .init(subject.slice());
        var digest: u64 = 0;
        var first: u32 = 0;
        for (1..subject.count + 1) |index| {
            if (!breaks_model.is_grapheme_break(subject.all(), index)) continue;
            const found = graphemes.next() orelse return error.WrongGrapheme;
            const offset = subject.offsets[first];
            const size = subject.offsets[index] - offset;
            if (found.offset != offset or found.size != size) return error.WrongGrapheme;
            const bytes = subject.slice()[offset..][0..size];
            const is_emoji = is_drawn_as_emoji(subject.letters[first..index]);
            if (text.is_emoji(bytes) != is_emoji) return error.WrongEmoji;
            system.count_situation(.emoji, is_emoji);
            system.count_situation(.long_grapheme, index - first > 2);
            digest = mix(digest, size << 1 | @intFromBool(is_emoji));
            first = @intCast(index);
        }
        if (graphemes.next() != null) return error.WrongGrapheme;
        return digest;
    }

    /// The definitions of UTS #51, for one grapheme.
    fn is_drawn_as_emoji(content: []const Letter) bool {
        if (content[0].emoji == .none) return false;
        // ED-8a, ED-9a and ED-13.
        if (content.len > 1 and content[1].code == 0xfe0e) return false;
        if (content.len > 1 and content[1].code == 0xfe0f) return true;
        const takes_modifier = content[0].modifier == .accepts;
        if (content.len > 1 and takes_modifier and content[1].modifier == .follows) return true;
        // ED-16.
        for (1..@max(content.len, 2) - 1) |index| {
            if (content[index].code == 0x200d and content[index + 1].emoji != .none) return true;
        }
        return content[0].emoji == .color;
    }

    fn check_words(system: *TextSystem, subject: *const Subject) !u64 {
        var words: text.Words = .init(subject.slice());
        var digest: u64 = 0;
        var first: u32 = 0;
        for (1..subject.count + 1) |index| {
            if (!breaks_model.is_word_break(subject.all(), index)) continue;
            const found = words.next() orelse return error.WrongWord;
            const offset = subject.offsets[first];
            const size = subject.offsets[index] - offset;
            if (found.offset != offset or found.size != size) return error.WrongWord;
            system.count_situation(.long_word, index - first > 3);
            digest = mix(digest, size);
            first = @intCast(index);
        }
        if (words.next() != null) return error.WrongWord;
        return digest;
    }

    /// The pieces are the longest ones where all the characters could have the same script.
    fn check_scripts(system: *TextSystem, subject: *const Subject) !u64 {
        var runs: text.Scripts = .init(subject.slice());
        // The script of each letter whose piece has ended.
        var settled: [length_max]text_letters.Scripts = undefined;
        var digest: u64 = 0;
        var first: u32 = 0;
        while (first < subject.count) {
            var scripts = text_letters.any_script;
            var own: ?text_letters.Scripts = null;
            var end = first;
            while (end < subject.count) : (end += 1) {
                const letter = subject.letters[end];
                const opening = opening_of(subject.letters[0..end], letter.bracket);
                const allowed = if (opening) |index|
                    if (index < first) settled[index] else text_letters.any_script
                else
                    letter.scripts;
                if (opening != null and opening.? < first) {
                    system.count_situation(.script_after_bracket, true);
                }
                if (scripts & allowed == 0 and !letter.mark) break;
                if (scripts & allowed != 0) scripts &= allowed;
                if (own == null) own = letter.own_script;
            }
            if (own != null and own.? & scripts != 0) scripts = own.?;
            @memset(settled[first..end], scripts & (~scripts +% 1));
            const found = runs.next() orelse return error.WrongScriptRun;
            const size = subject.offsets[end] - subject.offsets[first];
            if (found.offset != subject.offsets[first]) return error.WrongScriptRun;
            if (found.size != size) return error.WrongScriptRun;
            const is_common = scripts == text_letters.any_script;
            const expected = if (is_common) "Zyyy" else text_letters.name_of(scripts);
            var tag: [4]u8 = undefined;
            std.mem.writeInt(u32, &tag, found.tag(), .big);
            if (!std.mem.eql(u8, &tag, expected)) return error.WrongScript;
            digest = mix(digest, found.tag());
            first = end;
        }
        if (runs.next() != null) return error.WrongScriptRun;
        return digest;
    }

    /// The bracket that the next letter closes, reading all the text again.
    fn opening_of(before: []const Letter, bracket: i8) ?u32 {
        if (bracket >= 0) return null;
        const open_max = 64;
        var open: [open_max]u32 = undefined;
        var count: u32 = 0;
        for (before, 0..) |letter, index| {
            if (letter.bracket > 0 and count < open_max) {
                open[count] = @intCast(index);
                count += 1;
            }
            if (letter.bracket < 0) count = find_open(before, open[0..count], letter.bracket) orelse
                continue;
        }
        return open[find_open(before, open[0..count], bracket) orelse return null];
    }

    fn find_open(content: []const Letter, open: []const u32, bracket: i8) ?u32 {
        var index: u32 = @intCast(open.len);
        while (index > 0) {
            index -= 1;
            if (content[open[index]].bracket == -bracket) return index;
        }
        return null;
    }
};

const letters_directing = [_]u32{
    text_letters.index_of('a'),    text_letters.index_of(0x5d0),
    text_letters.index_of(0x627),  text_letters.index_of('0'),
    text_letters.index_of(' '),    text_letters.index_of('('),
    text_letters.index_of(')'),    text_letters.index_of(0x202a),
    text_letters.index_of(0x202b), text_letters.index_of(0x202e),
    text_letters.index_of(0x2067), text_letters.index_of(0x2068),
    text_letters.index_of(0x2069), text_letters.index_of(0x202c),
};

const nesting = [_][2]u32{
    .{ text_letters.index_of(0x202a), text_letters.index_of(0x202b) },
    .{ text_letters.index_of(0x2066), text_letters.index_of(0x2067) },
    .{ text_letters.index_of(0x2068), text_letters.index_of(0x5d0) },
    .{ text_letters.index_of('('), text_letters.index_of('a') },
    .{ text_letters.index_of('['), text_letters.index_of(0x3008) },
};

const closing = [_][2]u32{
    .{ text_letters.index_of(0x2069), text_letters.index_of('a') },
    .{ text_letters.index_of(0x202c), text_letters.index_of(0x5d0) },
    .{ text_letters.index_of(')'), text_letters.index_of('0') },
};

fn mix(digest: u64, observed: u64) u64 {
    const words = [2]u64{ digest, observed };
    return std.hash.Wyhash.hash(0, std.mem.asBytes(&words));
}

/// Pieces that follow each other and cover the bytes.
fn check_cover(comptime Pieces: type, bytes: []const u8) !u64 {
    var pieces: Pieces = .init(bytes);
    var end: u32 = 0;
    var digest: u64 = 0;
    while (pieces.next()) |piece| {
        if (piece.offset != end) return error.PiecesDoNotMeet;
        if (piece.size == 0) return error.EmptyPiece;
        end += piece.size;
        digest = mix(digest, end);
    }
    if (end != bytes.len) return error.PieceLost;
    return digest;
}

/// Half of the bytes start characters of any plane, so all the tables are read. No rule says what
/// to expect here, except that nothing is lost and nothing stops.
fn check_noise(bidi: *text.Bidi, seed: u64) !u64 {
    var prng: stdx.Prng = .init(seed);
    var bytes: [noise_size + 4]u8 = undefined;
    var size: u32 = 0;
    while (size < noise_size) {
        if (prng.chance(50)) {
            bytes[size] = @truncate(prng.next());
            size += 1;
            continue;
        }
        const limit: u32 = if (prng.chance(50)) 0x3000 else 0x110000;
        const code: u21 = @intCast(prng.below(limit));
        size += std.unicode.utf8Encode(code, bytes[size..]) catch 0;
    }
    const noise = bytes[0..size];
    var digest = try check_cover(text.Graphemes, noise);
    digest = mix(digest, try check_cover(text.Words, noise));
    digest = mix(digest, try check_cover(text.Scripts, noise));
    var breaks: text.LineBreaks = .init(noise);
    var last: u32 = 0;
    while (breaks.next()) |each| {
        if (each.offset <= last) return error.PiecesDoNotMeet;
        last = each.offset;
        digest = mix(digest, last);
    }
    if (last != noise.len) return error.PieceLost;

    var rest: []const u8 = noise;
    while (rest.len > 0) {
        const paragraph = bidi.analyze(rest, .automatic) catch break;
        if (paragraph.size == 0) return error.EmptyPiece;
        var runs: [noise_size + 4]text.Run = undefined;
        var covered: u32 = 0;
        for (try bidi.visual_runs(0, paragraph.size, &runs)) |run| {
            if (run.level > text.level_max) return error.TooDeep;
            covered += run.size;
            digest = mix(digest, run.level);
        }
        if (covered != paragraph.size) return error.PieceLost;
        rest = rest[paragraph.size..];
    }
    return digest;
}
