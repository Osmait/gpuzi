//! A text that somebody writes: its bytes, where the cursor is and what is selected. It knows
//! nothing of windows, so it can be tested with the keyboard of the tests and nothing else.
//!
//! The text is always UTF-8 on one line, whatever it is given, and the cursor is never in the
//! middle of what a person takes for one character.

const std = @import("std");
const stdx = @import("stdx");
const text = @import("text");
const assert = stdx.assert;

pub const Motion = enum { left, right, word_left, word_right, start, end };

pub const Editor = struct {
    /// Reserved once. A text that does not fit is refused whole.
    room: []u8,
    size: u32 = 0,
    cursor: u32 = 0,
    /// The other end of what is selected. The same as the cursor when nothing is.
    anchor: u32 = 0,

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

    pub fn selected(editor: *const Editor) []const u8 {
        const range = editor.selection() orelse return "";
        return editor.room[range.start..range.end];
    }

    /// Puts a text where the cursor is, instead of what is selected. Line breaks and tabs become
    /// spaces, other control characters go away, and what is not UTF-8 becomes U+FFFD.
    pub fn insert(editor: *Editor, given: []const u8) error{TooLong}!void {
        const range = editor.selection() orelse Range{
            .start = editor.cursor,
            .end = editor.cursor,
        };
        const left = editor.size - (range.end - range.start);
        const size_wanted = clean_size(given);
        if (size_wanted > editor.room.len - left) return error.TooLong;
        const size: u32 = @intCast(size_wanted);
        const rest = editor.room[range.end..editor.size];
        const target = editor.room[range.start + size ..][0..rest.len];
        if (range.start + size > range.end) {
            std.mem.copyBackwards(u8, target, rest);
        } else {
            std.mem.copyForwards(u8, target, rest);
        }
        write_clean(given, editor.room[range.start..][0..size]);
        editor.size = left + size;
        // A mark that was written may have joined the letter after it.
        editor.put_cursor(editor.boundary_from(range.start + size), false);
    }

    /// Takes away what is selected, or from the cursor to where it would go. False when there was
    /// nothing.
    pub fn delete(editor: *Editor, motion: Motion) bool {
        if (editor.selection() == null) editor.move(motion, true);
        if (editor.selection() == null) return false;
        editor.insert("") catch unreachable;
        return true;
    }

    /// With `extends`, what is between the old place and the new one is selected too.
    pub fn move(editor: *Editor, motion: Motion, extends: bool) void {
        if (!extends) if (editor.selection()) |range| switch (motion) {
            // To the edge of what was selected, as everywhere else.
            .left => return editor.put_cursor(range.start, false),
            .right => return editor.put_cursor(range.end, false),
            else => {},
        };
        const target = switch (motion) {
            .left => editor.boundary_before(editor.cursor),
            .right => editor.boundary_after(editor.cursor),
            .word_left => editor.word_before(editor.cursor),
            .word_right => editor.word_after(editor.cursor),
            .start => 0,
            .end => editor.size,
        };
        editor.put_cursor(target, extends);
    }

    pub fn select_all(editor: *Editor) void {
        editor.anchor = 0;
        editor.cursor = editor.size;
    }

    /// Where the mouse pressed. Any byte, also one that is not there any more.
    pub fn press(editor: *Editor, offset: u32, extends: bool) void {
        editor.put_cursor(editor.boundary_from(@min(offset, editor.size)), extends);
    }

    /// What is between two places where a word may start or end.
    pub fn select_word(editor: *Editor, offset: u32) void {
        const place = @min(offset, editor.size);
        var words: text.Words = .init(editor.bytes());
        while (words.next()) |word| {
            const end = word.offset + word.size;
            if (end <= place and end < editor.size) continue;
            editor.anchor = word.offset;
            editor.cursor = end;
            return;
        }
    }

    fn put_cursor(editor: *Editor, offset: u32, extends: bool) void {
        assert(offset <= editor.size);
        editor.cursor = offset;
        if (!extends) editor.anchor = offset;
    }

    // Where characters and words start. Each question reads the text from its start, which takes
    // a few microseconds for each thousand letters.

    /// The first place that is not before `offset`.
    fn boundary_from(editor: *const Editor, offset: u32) u32 {
        var graphemes: text.Graphemes = .init(editor.bytes());
        while (graphemes.next()) |grapheme| {
            if (grapheme.offset >= offset) return grapheme.offset;
        }
        return editor.size;
    }

    fn boundary_after(editor: *const Editor, offset: u32) u32 {
        return if (offset == editor.size) offset else editor.boundary_from(offset + 1);
    }

    fn boundary_before(editor: *const Editor, offset: u32) u32 {
        var before: u32 = 0;
        var graphemes: text.Graphemes = .init(editor.bytes());
        while (graphemes.next()) |grapheme| {
            if (grapheme.offset >= offset) break;
            before = grapheme.offset;
        }
        return before;
    }

    /// The end of the next word, past spaces and signs.
    fn word_after(editor: *const Editor, offset: u32) u32 {
        var words: text.Words = .init(editor.bytes());
        while (words.next()) |word| {
            const end = word.offset + word.size;
            if (end > offset and is_word(editor.room[word.offset..end])) return end;
        }
        return editor.size;
    }

    /// The start of the word before, past spaces and signs.
    fn word_before(editor: *const Editor, offset: u32) u32 {
        var before: u32 = 0;
        var words: text.Words = .init(editor.bytes());
        while (words.next()) |word| {
            if (word.offset >= offset) break;
            const end = word.offset + word.size;
            if (is_word(editor.room[word.offset..end])) before = word.offset;
        }
        return before;
    }
};

/// Between two words there are pieces too: spaces, commas. Any letter beyond ASCII counts as one.
fn is_word(piece: []const u8) bool {
    return for (piece) |byte| {
        if (std.ascii.isAlphanumeric(byte) or byte == '_' or byte >= 0x80) break true;
    } else false;
}

/// What a letter becomes on one line, or nothing.
fn clean(code: u21) ?u21 {
    return switch (code) {
        '\t', '\n', '\r', 0x2028, 0x2029, 0x85 => ' ',
        0...8, 0xb, 0xc, 0xe...0x1f, 0x7f...0x84, 0x86...0x9f => null,
        else => code,
    };
}

/// Goes over the letters that stay. A line break of two letters is one space.
const Cleaner = struct {
    reader: text.Utf8,
    after_return: bool = false,

    fn next(cleaner: *Cleaner) ?u21 {
        while (cleaner.reader.next()) |character| {
            const is_second = cleaner.after_return and character.code == '\n';
            cleaner.after_return = character.code == '\r';
            if (is_second) continue;
            return clean(character.code) orelse continue;
        }
        return null;
    }
};

fn clean_size(given: []const u8) usize {
    var cleaner: Cleaner = .{ .reader = .init(given) };
    var size: usize = 0;
    while (cleaner.next()) |code| size += std.unicode.utf8CodepointSequenceLength(code) catch
        unreachable;
    return size;
}

fn write_clean(given: []const u8, target: []u8) void {
    var cleaner: Cleaner = .{ .reader = .init(given) };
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
    const places = [_]u32{ 3 + family.len, 3, 0, 0 };
    for (places) |place| {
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
