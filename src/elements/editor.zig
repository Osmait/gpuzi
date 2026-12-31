//! A text that somebody writes: its bytes, where the cursor is and what is selected. It knows
//! nothing of windows, so it can be tested with the keyboard of the tests and nothing else.
//!
//! The text is always UTF-8, whatever it is given, on one line unless it `has_lines`, and the
//! cursor is never in the middle of what a person takes for one character.

const std = @import("std");
const stdx = @import("stdx");
const text = @import("text");
const places = @import("places.zig");
const History = @import("history.zig").History;
const Step = @import("history.zig").Step;
const assert = stdx.assert;

pub const Motion = enum { left, right, word_left, word_right, start, end, line_start, line_end };

pub const Editor = struct {
    /// Reserved once. A text that does not fit is refused whole.
    room: []u8,
    size: u32 = 0,
    cursor: u32 = 0,
    /// The other end of what is selected. The same as the cursor when nothing is.
    anchor: u32 = 0,
    /// Without room, nothing can be undone.
    history: History = .{},
    /// Keeps line breaks, each as one `\n`. Without them, they become spaces.
    has_lines: bool = false,
    /// How the last press took hold of it, until the text changes.
    hold: places.Hold = .{},

    pub const Range = struct { start: u32, end: u32 };

    pub fn bytes(editor: *const Editor) []const u8 {
        return editor.room[0..editor.size];
    }

    pub fn selection(editor: *const Editor) ?Range {
        if (editor.cursor == editor.anchor) return null;
        return .{
            .start = @min(editor.cursor, editor.anchor),
            .end = @max(editor.cursor, editor.anchor),
        };
    }

    fn before_cursor(editor: *const Editor) []const u8 {
        return editor.room[0..editor.cursor];
    }

    pub fn selected(editor: *const Editor) []const u8 {
        const range = editor.selection() orelse return "";
        return editor.room[range.start..range.end];
    }

    /// Puts a text where the cursor is, instead of what is selected. Tabs become spaces, and so do
    /// line breaks unless it `has_lines`. Other control characters go away, and what is not UTF-8
    /// becomes U+FFFD.
    pub fn insert(editor: *Editor, given: []const u8) error{TooLong}!void {
        const range = editor.selection() orelse Range{
            .start = editor.cursor,
            .end = editor.cursor,
        };
        return editor.replace(range, given);
    }

    /// The text with what an input method is composing in it, and where that is.
    pub const Joined = struct { bytes: []const u8, start: u32, end: u32, caret: ?Range };

    /// As if it were written, but it is not. Null when there is nothing, and when it would not fit.
    /// `storage` is at least as long as `room`.
    pub fn join(editor: *const Editor, composed: stdx.Composed, storage: []u8) ?Joined {
        const range = editor.selection() orelse Range{
            .start = editor.cursor,
            .end = editor.cursor,
        };
        const left = editor.size - (range.end - range.start);
        const size: u32 = @intCast(clean_size(composed.text, editor.has_lines));
        if (size == 0 or size > editor.room.len - left) return null;
        const end = range.start + size;
        @memcpy(storage[0..range.start], editor.room[0..range.start]);
        write_clean(composed.text, storage[range.start..end], editor.has_lines);
        @memcpy(storage[end..][0 .. editor.size - range.end], editor.room[range.end..editor.size]);
        return .{
            .bytes = storage[0 .. left + size],
            .start = range.start,
            .end = end,
            .caret = if (composed.caret) |caret| .{
                .start = range.start + @min(size, editor.place_of(composed.text, caret.start)),
                .end = range.start + @min(size, editor.place_of(composed.text, caret.end)),
            } else null,
        };
    }

    /// Whether nothing of this would be written.
    pub fn leaves_nothing(editor: *const Editor, given: []const u8) bool {
        var cleaner: Cleaner = .{ .reader = .init(given), .has_lines = editor.has_lines };
        return cleaner.next() == null;
    }

    /// As it would be written, in `storage`. Null when it does not fit there.
    pub fn cleaned(editor: *const Editor, given: []const u8, storage: []u8) ?[]u8 {
        const size = clean_size(given, editor.has_lines);
        if (size > storage.len) return null;
        write_clean(given, storage[0..size], editor.has_lines);
        return storage[0..size];
    }

    /// Puts a text instead of a piece of this one. Undoing it selects again what is selected now,
    /// which may be another piece.
    pub fn replace(editor: *Editor, range: Range, given: []const u8) error{TooLong}!void {
        const left = editor.size - (range.end - range.start);
        const size_wanted = clean_size(given, editor.has_lines);
        if (size_wanted > editor.room.len - left) return error.TooLong;
        const size: u32 = @intCast(size_wanted);
        if (size == 0 and range.start == range.end) return;
        if (editor.starts_word(range, given)) editor.history.close();
        const kept = editor.history.add(.{
            .start = range.start,
            .removed_size = range.end - range.start,
            .inserted_size = size,
            .cursor = editor.cursor,
            .anchor = editor.anchor,
        }, editor.room[range.start..range.end]);
        // It may be a piece of this text, which moves to make room, so it is read before that.
        if (kept.len > 0) write_clean(given, kept, editor.has_lines);
        const room = editor.make_room(range, size);
        if (kept.len > 0) {
            @memcpy(room, kept);
        } else {
            assert(size == 0 or !stdx.overlap(given, editor.room));
            write_clean(given, room, editor.has_lines);
        }
        // Undoing goes word by word, and line by line.
        if (size > 0 and (room[size - 1] == ' ' or room[size - 1] == '\n')) editor.history.close();
        // A mark that was written may have joined the letter after it.
        editor.put_cursor(editor.boundary_from(range.start + size), false);
    }

    /// Whether what is written is another word right after the last one, as in the languages that
    /// have no spaces.
    fn starts_word(editor: *const Editor, range: Range, given: []const u8) bool {
        if (!editor.history.is_open or range.start != range.end or range.start == 0) return false;
        const written = editor.bytes()[0..range.start];
        // Between two letters of English there is never one.
        const is_plain = std.ascii.isAlphanumeric(written[written.len - 1]) and
            given.len > 0 and std.ascii.isAlphanumeric(given[0]);
        if (is_plain or needs_dictionary(given)) return false;
        // A few letters on each side say it.
        const side_max = 32;
        var room: [2 * side_max]u8 = undefined;
        var start = written.len - @min(written.len, side_max);
        while (start < written.len and written[start] & 0xc0 == 0x80) start += 1;
        const before = written[start..];
        const after = given[0..stdx.fitting(given, side_max)];
        @memcpy(room[0..before.len], before);
        @memcpy(room[before.len..][0..after.len], after);
        var words: text.Words = .init(room[0 .. before.len + after.len]);
        while (words.next()) |word| {
            if (word.offset < before.len) continue;
            return word.offset == before.len and text.is_word(after);
        }
        return false;
    }

    /// Changes the size of a piece of the text, and returns it for somebody to write.
    fn make_room(editor: *Editor, range: Range, size: u32) []u8 {
        editor.hold = .{};
        const rest = editor.room[range.end..editor.size];
        @memmove(editor.room[range.start + size ..][0..rest.len], rest);
        editor.size = editor.size - (range.end - range.start) + size;
        return editor.room[range.start..][0..size];
    }

    /// What was selected before is selected again. False when there was nothing to undo.
    pub fn undo(editor: *Editor) bool {
        const change = editor.history.undo() orelse return false;
        const step = change.step;
        const range: Range = .{ .start = step.start, .end = step.start + step.inserted_size };
        @memcpy(editor.make_room(range, step.removed_size), change.removed);
        editor.cursor = step.cursor;
        editor.anchor = step.anchor;
        return true;
    }

    /// Does again what was undone last. False when nothing was, or when something else was written
    /// after it.
    pub fn redo(editor: *Editor) bool {
        const change = editor.history.redo() orelse return false;
        const step = change.step;
        const range: Range = .{ .start = step.start, .end = step.start + step.removed_size };
        @memcpy(editor.make_room(range, step.inserted_size), change.inserted);
        if (step.cursor_after != Step.none) {
            editor.cursor = step.cursor_after;
            editor.anchor = step.anchor_after;
        } else editor.put_cursor(editor.boundary_from(step.start + step.inserted_size), false);
        return true;
    }

    /// Takes away what is selected, or from the cursor to where it would go. False when there was
    /// nothing.
    pub fn delete(editor: *Editor, motion: Motion) bool {
        // One letter after another is undone at once, and anything larger alone.
        const is_letter = editor.selection() == null and (motion == .left or motion == .right);
        if (!is_letter) editor.history.close();
        const target = editor.target_of(motion);
        const range = editor.selection() orelse Range{
            .start = @min(editor.cursor, target),
            .end = @max(editor.cursor, target),
        };
        if (range.start == range.end) return false;
        editor.replace(range, "") catch unreachable;
        if (!is_letter) editor.history.close();
        return true;
    }

    /// With `extends`, what is between the old place and the new one is selected too.
    pub fn move(editor: *Editor, motion: Motion, extends: bool) void {
        editor.history.close();
        if (!extends) if (editor.selection()) |range| switch (motion) {
            // To the edge of what was selected, as everywhere else.
            .left => return editor.put_cursor(range.start, false),
            .right => return editor.put_cursor(range.end, false),
            else => {},
        };
        editor.put_cursor(editor.target_of(motion), extends);
    }

    fn target_of(editor: *const Editor, motion: Motion) u32 {
        return switch (motion) {
            .left => editor.boundary_before(editor.cursor),
            .right => editor.boundary_after(editor.cursor),
            .word_left => editor.word_before(editor.cursor),
            .word_right => editor.word_after(editor.cursor),
            .start => 0,
            .end => editor.size,
            .line_start => if (std.mem.lastIndexOfScalar(u8, editor.before_cursor(), '\n')) |at|
                @intCast(at + 1)
            else
                0,
            .line_end => if (std.mem.indexOfScalarPos(u8, editor.bytes(), editor.cursor, '\n')) |at|
                @intCast(at)
            else
                editor.size,
        };
    }

    pub fn select_all(editor: *Editor) void {
        editor.history.close();
        editor.anchor = 0;
        editor.cursor = editor.size;
        editor.hold = .{ .by = .all, .first = .{ .start = 0, .end = editor.size } };
    }

    /// The mouse moved to another place with the button down.
    pub fn drag(editor: *Editor, offset: u32) void {
        editor.history.close();
        const at = @min(offset, editor.size);
        const ends = editor.hold.drag(editor.bytes(), editor.anchor, at);
        editor.anchor = ends.anchor;
        editor.cursor = ends.cursor;
    }

    /// Where the mouse pressed. Any byte, also one that is not there any more.
    pub fn press(editor: *Editor, offset: u32, extends: bool) void {
        editor.history.close();
        editor.hold = .{};
        editor.put_cursor(editor.boundary_from(@min(offset, editor.size)), extends);
    }

    /// What is between two places where a word may start or end.
    pub fn select_word(editor: *Editor, offset: u32) void {
        editor.history.close();
        const word = places.word_at(editor.bytes(), @min(offset, editor.size));
        editor.anchor = word.start;
        editor.cursor = word.end;
        editor.hold = .{ .by = .word, .first = .{ .start = word.start, .end = word.end } };
    }

    /// All of the line, without what ends it. In a text of one line, that is everything.
    pub fn select_line(editor: *Editor, offset: u32) void {
        editor.history.close();
        const written = editor.bytes();
        const at = @min(offset, editor.size);
        const before = std.mem.findScalarLast(u8, written[0..at], '\n');
        const after = std.mem.findScalarPos(u8, written, at, '\n');
        editor.anchor = if (before) |place| @intCast(place + 1) else 0;
        editor.cursor = if (after) |place| @intCast(place) else editor.size;
        const line: places.Range = .{ .start = editor.anchor, .end = editor.cursor };
        editor.hold = .{ .by = .all, .first = line };
    }

    /// Where this place is once the text is clean.
    fn place_of(editor: *const Editor, given: []const u8, offset: u32) u32 {
        var end = @min(offset, given.len);
        // Half of a letter would count as one that is no letter, which is another size.
        while (end < given.len and given[end] & 0xc0 == 0x80) end += 1;
        return @intCast(clean_size(given[0..end], editor.has_lines));
    }

    fn put_cursor(editor: *Editor, offset: u32, extends: bool) void {
        assert(offset <= editor.size);
        editor.cursor = offset;
        if (!extends) editor.anchor = offset;
    }

    fn boundary_from(editor: *const Editor, offset: u32) u32 {
        return places.boundary_from(editor.bytes(), offset);
    }

    fn boundary_after(editor: *const Editor, offset: u32) u32 {
        return if (offset == editor.size) offset else editor.boundary_from(offset + 1);
    }

    fn boundary_before(editor: *const Editor, offset: u32) u32 {
        return if (offset == 0) 0 else places.boundary_to(editor.bytes(), offset - 1);
    }

    /// The end of the next word, past spaces and signs.
    fn word_after(editor: *const Editor, offset: u32) u32 {
        const from = text.word_start_before(editor.bytes(), offset);
        var words: text.Words = .init(editor.bytes()[from..]);
        while (words.next()) |word| {
            const start = from + word.offset;
            const end = start + word.size;
            // Inside of a character, it is the end of that one.
            if (end > offset and text.is_word(editor.room[start..end])) {
                return editor.boundary_from(end);
            }
        }
        return editor.size;
    }

    /// The start of the word before, past spaces and signs.
    fn word_before(editor: *const Editor, offset: u32) u32 {
        var search: SearchBefore = .{ .bytes = editor.bytes(), .end = offset };
        return search.find();
    }
};

/// Looks for the word before a place, from one place where a word starts to the one before.
const SearchBefore = struct {
    bytes: []const u8,
    /// What starts from here on is not looked for.
    end: u32,
    /// How many words and what is between them were read, for tests.
    looked_count: u32 = 0,

    fn find(search: *SearchBefore) u32 {
        var from = text.word_start_before(search.bytes, search.end);
        while (true) {
            if (search.last_of(from)) |found| return places.boundary_to(search.bytes, found);
            if (from == 0) return 0;
            // Only spaces and signs from here on, so they are not read again.
            search.end = from;
            from = text.word_start_before(search.bytes, from);
        }
    }

    /// The start of the last word between that place and the end.
    fn last_of(search: *SearchBefore, from: u32) ?u32 {
        var last: ?u32 = null;
        var words: text.Words = .init(search.bytes[from..]);
        while (words.next()) |word| {
            search.looked_count += 1;
            const start = from + word.offset;
            if (start >= search.end) break;
            if (text.is_word(search.bytes[start..][0..word.size])) last = start;
        }
        return last;
    }
};

/// Whether where its words end is known only with a dictionary. Without one each letter would be a
/// word. Thai and Lao, Burmese, and Khmer.
fn needs_dictionary(given: []const u8) bool {
    const size = std.unicode.utf8ByteSequenceLength(given[0]) catch return false;
    if (size != 3 or given.len < size) return false;
    const code = std.unicode.utf8Decode(given[0..size]) catch return false;
    return switch (code) {
        0x0e00...0x0eff, 0x1000...0x109f, 0x1780...0x17ff => true,
        else => false,
    };
}

/// What a letter becomes, or nothing.
fn clean(code: u21, has_lines: bool) ?u21 {
    return switch (code) {
        '\n', '\r', 0x2028, 0x2029, 0x85 => if (has_lines) '\n' else ' ',
        '\t' => ' ',
        0...8, 0xb, 0xc, 0xe...0x1f, 0x7f...0x84, 0x86...0x9f => null,
        else => code,
    };
}

/// Goes over the letters that stay. A line break of two letters is one.
const Cleaner = struct {
    reader: text.Utf8,
    has_lines: bool,
    after_return: bool = false,

    fn next(cleaner: *Cleaner) ?u21 {
        while (cleaner.reader.next()) |character| {
            const is_second = cleaner.after_return and character.code == '\n';
            cleaner.after_return = character.code == '\r';
            if (is_second) continue;
            return clean(character.code, cleaner.has_lines) orelse continue;
        }
        return null;
    }
};

fn clean_size(given: []const u8, has_lines: bool) usize {
    var cleaner: Cleaner = .{ .reader = .init(given), .has_lines = has_lines };
    var size: usize = 0;
    while (cleaner.next()) |code| size += std.unicode.utf8CodepointSequenceLength(code) catch
        unreachable;
    return size;
}

fn write_clean(given: []const u8, target: []u8, has_lines: bool) void {
    var cleaner: Cleaner = .{ .reader = .init(given), .has_lines = has_lines };
    var size: usize = 0;
    while (cleaner.next()) |code| size += std.unicode.utf8Encode(code, target[size..]) catch
        unreachable;
    assert(size == target.len);
}

const testing = std.testing;

fn editor_of(room: []u8, given: []const u8) Editor {
    var editor: Editor = .{ .room = room };
    editor.insert(given) catch unreachable;
    return editor;
}

fn expect(editor: *const Editor, written: []const u8, cursor: u32) !void {
    try testing.expectEqualStrings(written, editor.bytes());
    try testing.expectEqual(cursor, editor.cursor);
}

test "editor: letters go where the cursor is, and instead of what is selected" {
    var room: [32]u8 = undefined;
    var editor = editor_of(&room, "ac");
    editor.move(.left, false);
    try editor.insert("b");
    try expect(&editor, "abc", 2);
    editor.move(.start, true);
    try testing.expectEqualStrings("ab", editor.selected());
    try editor.insert("xyz");
    try expect(&editor, "xyzc", 3);
    editor.select_all();
    try editor.insert("");
    try expect(&editor, "", 0);
}

test "editor: exactly full, and one too many changes nothing" {
    var room: [4]u8 = undefined;
    var editor = editor_of(&room, "abcd");
    try testing.expectError(error.TooLong, editor.insert("e"));
    try expect(&editor, "abcd", 4);
    editor.move(.left, true);
    try editor.insert("e");
    try testing.expectError(error.TooLong, editor.insert("ñ"));
    try expect(&editor, "abce", 4);
}

test "editor: the cursor never stops inside of a character" {
    var room: [64]u8 = undefined;
    const family = "👨\u{200d}👩\u{200d}👧";
    var editor = editor_of(&room, "e\u{301}" ++ family ++ "z");
    for ([_]u32{ 3 + family.len, 3, 0, 0 }) |place| {
        editor.move(.left, false);
        try testing.expectEqual(place, editor.cursor);
    }
    for (0..family.len) |inside| {
        editor.press(@intCast(3 + inside), false);
        try testing.expect(editor.cursor == 3 or editor.cursor == 3 + family.len);
    }
    // All of it goes at once.
    editor.press(3, false);
    try testing.expect(editor.delete(.right));
    try expect(&editor, "e\u{301}z", 3);
    // A mark joins the letter before it.
    editor.press(4, false);
    try editor.insert("\u{301}");
    try testing.expectEqual(6, editor.cursor);
}

test "editor: words go past spaces and signs" {
    var room: [64]u8 = undefined;
    var editor = editor_of(&room, "one, two  niño");
    for ([_]u32{ 10, 5, 0, 0 }) |place| {
        editor.move(.word_left, false);
        try testing.expectEqual(place, editor.cursor);
    }
    for ([_]u32{ 3, 8, 15, 15 }) |place| {
        editor.move(.word_right, false);
        try testing.expectEqual(place, editor.cursor);
    }
    try testing.expect(editor.delete(.word_left));
    try expect(&editor, "one, two  ", 10);
    editor.select_word(6);
    try testing.expectEqualStrings("two", editor.selected());
    editor.select_word(99);
    try testing.expectEqualStrings("  ", editor.selected());
}

test "editor: a word starts and ends between two characters, also in Thai" {
    var room: [32]u8 = undefined;
    // Two characters, of 6 and 9 bytes. The rules of words cut both.
    var editor = editor_of(&room, "ทำน้ำ");
    for ([_]Motion{ .word_left, .word_right }) |motion| {
        for (0..6) |_| {
            const before = editor.cursor;
            editor.move(motion, false);
            const cursor = editor.cursor;
            try testing.expect(cursor == 0 or cursor == 6 or cursor == 15);
            const is_end = cursor == @as(u32, if (motion == .word_left) 0 else 15);
            try testing.expect(cursor != before or is_end);
        }
    }
    try testing.expectEqual(15, editor.cursor);
    try testing.expect(editor.delete(.word_left));
    try testing.expect(std.mem.startsWith(u8, "ทำ", editor.bytes()));
    editor = editor_of(&room, "ทำน้ำ");
    for (0..16) |place| {
        editor.select_word(@intCast(place));
        const range = editor.selection().?;
        try testing.expect(range.start == 0 or range.start == 6);
        try testing.expect(range.end == 6 or range.end == 15);
    }
}

test "editor: moving without selecting goes to the edge of what was selected" {
    var room: [16]u8 = undefined;
    var editor = editor_of(&room, "abcdef");
    editor.press(2, false);
    editor.press(5, true);
    try testing.expectEqualStrings("cde", editor.selected());
    editor.move(.left, false);
    try testing.expectEqual(2, editor.cursor);
    try testing.expectEqual(null, editor.selection());
    try testing.expect(!editor.delete(.start) == false);
    try expect(&editor, "cdef", 0);
    try testing.expect(!editor.delete(.left));
}

test "editor: what is pasted is one line of good text" {
    var room: [64]u8 = undefined;
    const editor = editor_of(&room, "a\r\nb\tc\x00\x1b[d\xff\u{2028}e");
    try testing.expectEqualStrings("a b c[d\u{fffd} e", editor.bytes());
}

test "editor: whatever is done, the text is good and the cursor is between two characters" {
    const parts = [_][]const u8{
        "a",
        "ñ",
        " ",
        "e\u{301}",
        "👍🏽",
        "م",
        "\u{200d}",
        "\u{301}",
        "\n",
        "\xff",
        "🇩🇴",
        "漢",
        "\u{0}",
        "word",
        ", ",
        "\u{202e}",
        // The last vowel is of the letter before it for characters, and not for words.
        "น้ำ",
        "ทำ",
        // This one is of the letter after it.
        "\u{600}",
    };
    for (0..300) |seed| {
        var prng: stdx.Prng = .init(seed);
        var room: [48]u8 = undefined;
        var editor: Editor = .{ .room = &room };
        for (0..200) |_| {
            const motion: Motion = @fromBackingInt(@as(u3, @intCast(prng.below(6))));
            switch (prng.below(8)) {
                // One that does not fit changes nothing.
                0...2 => editor.insert(parts[prng.below(parts.len)]) catch {},
                3 => _ = editor.delete(motion),
                4, 5 => editor.move(motion, prng.chance(40)),
                6 => editor.press(prng.below(60), prng.chance(40)),
                else => editor.select_word(prng.below(60)),
            }
            try testing.expect(std.unicode.utf8ValidateSlice(editor.bytes()));
            try testing.expectEqual(editor.cursor, editor.boundary_from(editor.cursor));
            try testing.expect(editor.anchor <= editor.size);
            try testing.expectEqual(editor.anchor, editor.boundary_from(editor.anchor));
        }
    }
}

test "editor: starting near a place finds the same as starting at the start" {
    const parts = [_][]const u8{
        "a",        " ",       "\n",   "\n\n",
        "👍🏽",
        "🇩🇴",
        "\u{200d}", "\u{301}", "word", ", ",
        "漢",
        "\t",       "9",
        "é",
        ".",        "'",       "_",    "-",
        "(",        "\u{600}",
        "ทำ",

        "カ",
    };
    for (0..1_000) |seed| {
        var prng: stdx.Prng = .init(seed);
        var room: [64]u8 = undefined;
        var editor: Editor = .{ .room = &room, .has_lines = true };
        for (0..30) |_| editor.insert(parts[prng.below(parts.len)]) catch break;
        for (0..editor.size + 1) |place| {
            const offset: u32 = @intCast(place);
            var from = editor.size;
            var before: u32 = 0;
            var graphemes: text.Graphemes = .init(editor.bytes());
            while (graphemes.next()) |grapheme| {
                if (grapheme.offset < offset) before = grapheme.offset;
                if (grapheme.offset >= offset) from = @min(from, grapheme.offset);
            }
            try testing.expectEqual(from, editor.boundary_from(offset));
            try testing.expectEqual(before, editor.boundary_before(offset));
            var word_from = editor.size;
            var word_back: u32 = 0;
            var words: text.Words = .init(editor.bytes());
            while (words.next()) |word| {
                const end = word.offset + word.size;
                if (!text.is_word(editor.room[word.offset..end])) continue;
                // Neither is inside of a character.
                const start = places.boundary_to(editor.bytes(), word.offset);
                if (word.offset < offset) word_back = start;
                if (end > offset) word_from = @min(word_from, editor.boundary_from(end));
            }
            try testing.expectEqual(word_from, editor.word_after(offset));
            try testing.expectEqual(word_back, editor.word_before(offset));
        }
    }
}

/// The texts that an editor had, one after another.
const Seen = struct {
    texts: [256][40]u8 = undefined,
    sizes: [256]u32 = undefined,
    count: u32 = 0,

    fn add(seen: *Seen, editor: *const Editor) void {
        @memcpy(seen.texts[seen.count][0..editor.size], editor.bytes());
        seen.sizes[seen.count] = editor.size;
        seen.count += 1;
    }

    fn at(seen: *const Seen, index: u32) []const u8 {
        return seen.texts[index][0..seen.sizes[index]];
    }
};

/// Goes back to the start, always to a text that was there before, and to the end again.
fn undo_all(editor: *Editor, seen: *const Seen) !void {
    var count: u32 = 0;
    var place = seen.count;
    while (editor.undo()) : (count += 1) {
        while (place > 0) {
            place -= 1;
            if (std.mem.eql(u8, seen.at(place), editor.bytes())) break;
        } else return error.NeverSeen;
        try testing.expectEqual(editor.cursor, editor.boundary_from(editor.cursor));
        try testing.expectEqual(editor.anchor, editor.boundary_from(editor.anchor));
    }
    for (0..count) |_| try testing.expect(editor.redo());
    try testing.expect(!editor.redo());
    try testing.expectEqualStrings(seen.at(seen.count - 1), editor.bytes());
}

test "editor: looking for the word before reads nothing again, however many lines have none" {
    const room = try testing.allocator.alloc(u8, 64 << 10);
    defer testing.allocator.free(room);
    // Each one with how many pieces it has: a line break is one, and so is each sign.
    for ([_]struct { line: []const u8, pieces: u32 }{
        .{ .line = "\n", .pieces = 1 },
        .{ .line = "- - -\n", .pieces = 6 },
        .{ .line = "---------------\n", .pieces = 16 },
    }) |each| for ([_]usize{ 1 << 10, room.len }) |room_size| {
        // A short one first, so that reading again fails here and not after minutes.
        const first = "word";
        @memcpy(room[0..first.len], first);
        const count = (room_size - first.len) / each.line.len;
        for (0..count) |index| {
            @memcpy(room[first.len + index * each.line.len ..][0..each.line.len], each.line);
        }
        const size: u32 = @intCast(first.len + count * each.line.len);
        var search: SearchBefore = .{ .bytes = room[0..size], .end = size };
        try testing.expectEqual(0, search.find());
        // Each line sees where the one after it starts.
        try testing.expect(search.looked_count <= count * (each.pieces + 1) + 1);
    };
}

test "editor: a space of any language is between two words" {
    // The one that does not break a line, the wide one of Japanese, a thin one, and the usual one.
    for ([_][]const u8{ "\u{a0}", "\u{3000}", "\u{2009}", "\u{a0} \u{2007}", " " }) |space| {
        var room: [32]u8 = undefined;
        var editor = editor_of(&room, "one");
        try editor.insert(space);
        try editor.insert("two");
        const second: u32 = @intCast(3 + space.len);
        for ([_]u32{ second, 0 }) |place| {
            editor.move(.word_left, false);
            try testing.expectEqual(place, editor.cursor);
        }
        for ([_]u32{ 3, second + 3 }) |place| {
            editor.move(.word_right, false);
            try testing.expectEqual(place, editor.cursor);
        }
        editor.move(.start, false);
        editor.move(.word_right, false);
        try testing.expect(editor.delete(.word_right));
        try expect(&editor, "one", 3);
    }
    // What is not a letter nor a space goes on being somewhere to stop.
    var room: [32]u8 = undefined;
    var editor = editor_of(&room, "one \u{1f44d} \u{6f22}");
    for ([_]u32{ 9, 4, 0 }) |place| {
        editor.move(.word_left, false);
        try testing.expectEqual(place, editor.cursor);
    }
}

test "editor: going back by words reads each one a few times, whatever is between them" {
    const parts = [_][]const u8{
        "a",        "1", ",", ".",
        ":",        "'", "_", "\"",
        " ",        "-",
        "я",
        "e\u{301}",
        "ア",
        "漢",
        "א",
        "\u{a0}",
    };
    var room: [3 * 8 * 200]u8 = undefined;
    for (parts) |first| for (parts) |second| for (parts) |third| {
        var size: u32 = 0;
        for (0..200) |_| for ([_][]const u8{ first, second, third }) |part| {
            @memcpy(room[size..][0..part.len], part);
            size += @intCast(part.len);
        };
        var at = size;
        var looked: u32 = 0;
        while (at > 0) {
            var search: SearchBefore = .{ .bytes = room[0..size], .end = at };
            at = search.find();
            looked += search.looked_count;
        }
        if (looked > 6 * size) {
            std.debug.print("\"{s}{s}{s}\": {d} for {d}\n", .{
                first, second, third, looked, size,
            });
            return error.ReadAgain;
        }
    };
}

test "editor: in a long line, a letter, a word and a press read only what is near" {
    const size = 1 << 20;
    const room = try testing.allocator.alloc(u8, size);
    defer testing.allocator.free(room);
    for ([_][]const u8{ "a", "word (", "ñ " }) |piece| {
        const count: u32 = @intCast(size / piece.len);
        for (0..count) |index| @memcpy(room[index * piece.len ..][0..piece.len], piece);
        const end: u32 = @intCast(count * piece.len);
        const written = room[0..end];
        try testing.expect(end - text.grapheme_start_before(written, end) <= 4);
        if (piece.len > 3) try testing.expect(end - text.word_start_before(written, end) <= 16);
        // A thousand million letters if each one read the line.
        var editor: Editor = .{ .room = room, .size = end, .cursor = end, .anchor = end };
        for (0..1_000) |_| {
            try testing.expect(editor.delete(.left));
            editor.press(editor.size - 2, false);
            editor.press(editor.size, false);
        }
    }
}

test "editor: undoing goes word by word, and redoing too" {
    var room: [64]u8 = undefined;
    var editor: Editor = .{ .room = &room, .history = try .init(testing.allocator, 64) };
    defer editor.history.deinit(testing.allocator);
    for ("one two three") |letter| try editor.insert(&.{letter});
    for ([_][]const u8{ "one two ", "one ", "" }) |written| {
        try testing.expect(editor.undo());
        try testing.expectEqualStrings(written, editor.bytes());
    }
    try testing.expect(!editor.undo());
    try testing.expect(editor.redo());
    try testing.expect(editor.redo());
    try expect(&editor, "one two ", 8);
    // Writing something else forgets what was undone.
    try editor.insert("x");
    try testing.expect(!editor.redo());
    try testing.expectEqualStrings("one two x", editor.bytes());
}

test "editor: undoing selects again what was selected" {
    var room: [64]u8 = undefined;
    var editor: Editor = .{ .room = &room, .history = try .init(testing.allocator, 64) };
    defer editor.history.deinit(testing.allocator);
    try editor.insert("one two");
    editor.select_word(0);
    try editor.insert("a");
    try editor.insert("b");
    try expect(&editor, "ab two", 2);
    try testing.expect(editor.undo());
    try testing.expectEqualStrings("one two", editor.bytes());
    try testing.expectEqualStrings("one", editor.selected());
    // Letters that are erased one by one come back at once, from either side.
    editor.move(.end, false);
    for (0..3) |_| _ = editor.delete(.left);
    editor.move(.start, false);
    for (0..3) |_| _ = editor.delete(.right);
    try testing.expectEqualStrings(" ", editor.bytes());
    try testing.expect(editor.undo());
    try testing.expectEqualStrings("one ", editor.bytes());
    try testing.expect(editor.undo());
    try expect(&editor, "one two", 7);
}

test "editor: what is being composed goes where it would be written, and nothing is written" {
    const Case = struct {
        composed: stdx.Composed,
        bytes: []const u8 = "",
        end: u32 = 0,
        caret: ?Editor.Range = null,
    };
    var room: [8]u8 = undefined;
    var editor = editor_of(&room, "abcd");
    editor.press(1, false);
    editor.press(3, true);
    for ([_]Case{
        .{ .composed = .{} },
        .{
            .composed = .{ .text = "漢", .caret = .{ .start = 0, .end = 3 } },
            .bytes = "a漢d",
            .end = 4,
            .caret = .{ .start = 1, .end = 4 },
        },
        .{ .composed = .{ .text = "xyzuvw", .caret = null }, .bytes = "axyzuvwd", .end = 7 },
        .{ .composed = .{ .text = "xyzuvwt", .caret = null } },
        // Clean as anything else that is written, and the caret is where it was between them.
        .{
            .composed = .{ .text = "\x01x\r\ny", .caret = .{ .start = 4, .end = 900 } },
            .bytes = "ax yd",
            .end = 4,
            .caret = .{ .start = 3, .end = 4 },
        },
        // In the middle of a letter.
        .{
            .composed = .{ .text = "漢", .caret = .{ .start = 1, .end = 2 } },
            .bytes = "a漢d",
            .end = 4,
            .caret = .{ .start = 4, .end = 4 },
        },
        // Of one that is shorter than what stands for half of it.
        .{
            .composed = .{ .text = "ñxy", .caret = .{ .start = 0, .end = 1 } },
            .bytes = "añxyd",
            .end = 5,
            .caret = .{ .start = 1, .end = 3 },
        },
    }) |case| {
        var storage: [8]u8 = undefined;
        const joined = editor.join(case.composed, &storage) orelse {
            try testing.expectEqualStrings("", case.bytes);
            continue;
        };
        try testing.expectEqualStrings(case.bytes, joined.bytes);
        try testing.expectEqual(1, joined.start);
        try testing.expectEqual(case.end, joined.end);
        try testing.expectEqual(case.caret, joined.caret);
    }
    try testing.expectEqualStrings("abcd", editor.bytes());
    try testing.expectEqualStrings("bc", editor.selected());
}

test "editor: a piece of the text itself is written as it was" {
    for ([_]struct { select: u32, from: u32, to: u32, after: []const u8 }{
        .{ .select = 0, .from = 2, .to = 5, .after = "añdbñde" },
        // Instead of what is around it, and of what is before it.
        .{ .select = 4, .from = 2, .to = 4, .after = "añe" },
        .{ .select = 1, .from = 4, .to = 6, .after = "adeñde" },
        .{ .select = 0, .from = 0, .to = 6, .after = "aabñdebñde" },
    }) |case| {
        var room: [32]u8 = undefined;
        var editor: Editor = .{ .room = &room, .history = try .init(testing.allocator, 32) };
        defer editor.history.deinit(testing.allocator);
        try editor.insert("abñde");
        editor.put_cursor(1, false);
        editor.put_cursor(1 + case.select, true);
        try editor.insert(editor.bytes()[case.from..case.to]);
        try testing.expectEqualStrings(case.after, editor.bytes());
        try testing.expect(editor.undo());
        try testing.expectEqualStrings("abñde", editor.bytes());
        try testing.expect(editor.redo());
        try testing.expectEqualStrings(case.after, editor.bytes());
    }
}

test "editor: writing at the end of a long line does not read the line" {
    const allocator = testing.allocator;
    const room = try allocator.alloc(u8, 4 << 20);
    defer allocator.free(room);
    @memset(room, 'a');
    // Reading this line for every letter is more than 10,000 times this work.
    var editor: Editor = .{ .room = room, .size = (4 << 20) - 10_000 };
    editor.put_cursor(editor.size, false);
    for (0..10_000) |_| try editor.insert("b");
    try testing.expectEqual(room.len, editor.cursor);
}

test "editor: erasing and then writing are two steps" {
    var room: [64]u8 = undefined;
    var editor: Editor = .{ .room = &room, .history = try .init(testing.allocator, 64) };
    defer editor.history.deinit(testing.allocator);
    try editor.insert("abc");
    _ = editor.delete(.left);
    try editor.insert("x");
    try testing.expect(editor.undo());
    try testing.expectEqualStrings("ab", editor.bytes());
    try testing.expect(editor.undo());
    try testing.expectEqualStrings("abc", editor.bytes());
}

test "editor: when there is no more room, only the oldest steps are forgotten" {
    var room: [64]u8 = undefined;
    for ([_]struct { steps: u32, bytes: u32 }{
        .{ .steps = 5, .bytes = 64 }, .{ .steps = 64, .bytes = 10 },
    }) |limits| {
        var steps: [64]Step = undefined;
        var bytes: [64]u8 = undefined;
        var editor: Editor = .{ .room = &room, .history = .{
            .steps = steps[0..limits.steps],
            .bytes = bytes[0..limits.bytes],
        } };
        // Each one is a step of two bytes.
        for (0..12) |_| for ("a ") |letter| try editor.insert(&.{letter});
        for (0..5) |_| try testing.expect(editor.undo());
        try testing.expect(!editor.undo());
        try testing.expectEqual(2 * (12 - 5), editor.size);
    }
}

test "editor: whatever is done can be undone, also when it is full" {
    const parts = [_][]const u8{
        "a",
        "ñ",
        " ",
        "e\u{301}",
        "\u{301}",
        "👍🏽",
        "\n",
        "word",
        "漢漢漢漢",
    };
    for (0..200) |seed| {
        var prng: stdx.Prng = .init(seed);
        var room: [40]u8 = undefined;
        var steps: [64]Step = undefined;
        var bytes: [80]u8 = undefined;
        var editor: Editor = .{
            .room = &room,
            .history = .{
                // So that sometimes the steps run out first, and sometimes the bytes.
                .steps = if (prng.chance(50)) steps[0..8] else &steps,
                .bytes = &bytes,
            },
        };
        var seen: Seen = .{};
        seen.add(&editor);
        for (0..100) |_| {
            const motion: Motion = @fromBackingInt(@as(u3, @intCast(prng.below(6))));
            switch (prng.below(8)) {
                // One that does not fit changes nothing.
                0...2 => editor.insert(parts[prng.below(parts.len)]) catch {},
                3, 4 => _ = editor.delete(motion),
                5 => editor.move(motion, prng.chance(40)),
                6 => editor.select_word(prng.below(50)),
                else => _ = if (prng.chance(50)) editor.undo() else editor.redo(),
            }
            seen.add(&editor);
        }
        while (editor.redo()) seen.add(&editor);
        try undo_all(&editor, &seen);
    }
}

test "editor: with lines, every kind of line break is one, and a tab is a space" {
    var room: [32]u8 = undefined;
    var editor: Editor = .{ .room = &room, .has_lines = true };
    try editor.insert("a\r\nb\rc\u{2028}d\te\x01");
    try expect(&editor, "a\nb\nc\nd e", 9);
    // Without lines, the same as always.
    var flat: Editor = .{ .room = &room };
    try flat.insert("a\nb");
    try expect(&flat, "a b", 3);
}

test "editor: home and end stay in their line, and the start and the end are of all" {
    var room: [32]u8 = undefined;
    var editor: Editor = .{
        .room = &room,
        .history = try .init(testing.allocator, 64),
        .has_lines = true,
    };
    defer editor.history.deinit(testing.allocator);
    try editor.insert("one\ntwo\nthree");
    editor.press(5, false);
    editor.move(.line_start, false);
    try testing.expectEqual(4, editor.cursor);
    editor.move(.line_end, true);
    try testing.expectEqualStrings("two", editor.selected());
    // At the end of a line already, it stays.
    editor.move(.line_end, false);
    try testing.expectEqual(7, editor.cursor);
    editor.move(.start, false);
    try testing.expectEqual(0, editor.cursor);
    editor.move(.line_start, false);
    try testing.expectEqual(0, editor.cursor);
    editor.move(.end, false);
    try testing.expectEqual(13, editor.cursor);
    editor.move(.line_start, false);
    try testing.expectEqual(8, editor.cursor);
    // Undo brings back a line break like any letter.
    editor.move(.end, false);
    try editor.insert("\n");
    try expect(&editor, "one\ntwo\nthree\n", 14);
    try testing.expect(editor.undo());
    try expect(&editor, "one\ntwo\nthree", 13);
}

test "editor: what is written without spaces is undone word by word, and Thai at once" {
    var room: [128]u8 = undefined;
    var editor: Editor = .{ .room = &room, .history = try .init(testing.allocator, 128) };
    defer editor.history.deinit(testing.allocator);
    for ([_][]const u8{ "a", "b", "漢", "字" }) |letter| try editor.insert(letter);
    for ([_][]const u8{ "ab漢", "ab", "" }) |written| {
        try testing.expect(editor.undo());
        try testing.expectEqualStrings(written, editor.bytes());
    }
    for ([_][]const u8{ "ก", "ข", "ค" }) |letter| try editor.insert(letter);
    try testing.expect(editor.undo());
    try testing.expectEqualStrings("", editor.bytes());
}

test "editor: the cursor never stops between a linker that is no mark and its consonant" {
    for ([_][]const u8{ "\u{1cf5}\u{915}", "\u{1cf6}\u{92a}", "\u{11a3a}\u{11a0b}" }) |bytes| {
        var room: [16]u8 = undefined;
        var editor: Editor = .{ .room = &room };
        try editor.insert(bytes);
        editor.move(.left, false);
        try testing.expectEqual(0, editor.cursor);
        editor.move(.end, false);
        try testing.expect(editor.delete(.left));
        try testing.expectEqual(0, editor.size);
    }
}

test "editor: what is near is enough in a long line of any language" {
    const room = try testing.allocator.alloc(u8, 1 << 16);
    defer testing.allocator.free(room);
    for ([_][]const u8{ "слово слово, ", "汉字汉字，", "한국어 단어 " }) |piece| {
        const count = room.len / piece.len;
        for (0..count) |index| @memcpy(room[index * piece.len ..][0..piece.len], piece);
        const end: u32 = @intCast(count * piece.len);
        const written = room[0..end];
        try testing.expect(end - text.grapheme_start_before(written, end) <= 32);
        try testing.expect(end - text.word_start_before(written, end) <= 32);
    }
}

test "editor: a sign of any language is between two words" {
    const signs = [_][]const u8{
        "\"",       "...",
        "“",
        "”",
        "„",
        "«",
        "»",
        "‘",
        "…",
        "–",
        "—",
        "¿",
        "¡",
        "。",
        "、",
        "，",
        "「",
        "」",
        "！",
        "،",
        "؟",
        "।",
        "״",
        "\u{2011}",
    };
    for (signs) |sign| {
        var room: [32]u8 = undefined;
        var editor: Editor = .{ .room = &room };
        try editor.insert("one ");
        try editor.insert(sign);
        try editor.insert("two");
        try editor.insert(sign);
        try editor.insert(" six");
        editor.move(.start, false);
        for ([_][]const u8{ "one", "two", "six" }) |word| {
            editor.move(.word_right, false);
            errdefer std.debug.print("after {s}: at {d}\n", .{ sign, editor.cursor });
            try testing.expect(std.mem.endsWith(u8, editor.bytes()[0..editor.cursor], word));
        }
        for ([_][]const u8{ "six", "two", "one" }) |word| {
            editor.move(.word_left, false);
            errdefer std.debug.print("before {s}: at {d}\n", .{ sign, editor.cursor });
            try testing.expect(std.mem.startsWith(u8, editor.bytes()[editor.cursor..], word));
        }
    }
}
