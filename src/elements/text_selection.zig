//! What somebody selects with the mouse in the texts that are only read, such as the messages of a
//! chat (ADR 0080). The app keeps one for all of them, and each text has a tag.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const places = @import("places.zig");

pub const TextSelection = struct {
    /// Which text it is, as `context.on_point` said it.
    tag: u28 = 0,
    /// Where the button went down, and where it is now, in bytes from the start of the text.
    anchor: u32 = 0,
    cursor: u32 = 0,
    hold: Hold = .{},

    pub const Range = places.Range;
    pub const Hold = places.Hold;

    /// For the function that `on_point` runs, with the text that has that tag. A double press takes
    /// a word, and a triple one all of the text.
    pub fn point(selection: *TextSelection, pointed: core.Pointed, bytes: []const u8) void {
        // The text may be another one since it was painted.
        const offset = places.boundary_from(bytes, @min(pointed.offset, size_of(bytes)));
        const is_same = selection.tag == pointed.tag;
        selection.tag = pointed.tag;
        switch (pointed.what) {
            .press => {
                selection.hold = .{};
                selection.cursor = offset;
                if (!is_same or !pointed.extends) selection.anchor = offset;
            },
            .drag => {
                // The text may be shorter than when it was pressed.
                if (!is_same or selection.hold.first.end > bytes.len) selection.hold = .{};
                if (!is_same) selection.anchor = offset;
                const ends = selection.hold.drag(bytes, selection.anchor, offset);
                selection.anchor = ends.anchor;
                selection.cursor = ends.cursor;
            },
            .double_press => {
                const word = places.word_at(bytes, offset);
                selection.anchor = word.start;
                selection.cursor = word.end;
                selection.hold = .{ .by = .word, .first = word };
            },
            .triple_press => {
                selection.anchor = 0;
                selection.cursor = size_of(bytes);
                const all: places.Range = .{ .start = 0, .end = selection.cursor };
                selection.hold = .{ .by = .all, .first = all };
            },
        }
    }

    pub fn is_empty(selection: *const TextSelection) bool {
        return selection.anchor == selection.cursor;
    }

    pub fn clear(selection: *TextSelection) void {
        selection.* = .{};
    }

    /// Which part is selected of the text with that tag, or null. It is always of whole letters,
    /// also when the text changed since then.
    pub fn range(selection: *const TextSelection, tag: u28, bytes: []const u8) ?Range {
        if (selection.tag != tag or selection.is_empty()) return null;
        const size = size_of(bytes);
        const first = @min(selection.anchor, selection.cursor, size);
        const last = @min(@max(selection.anchor, selection.cursor), size);
        const start = places.boundary_from(bytes, first);
        const end = places.boundary_from(bytes, last);
        return if (start == end) null else .{ .start = start, .end = end };
    }

    /// For the `marks` of the text with that tag.
    pub fn marks(
        selection: *const TextSelection,
        tag: u28,
        bytes: []const u8,
        color: scene.Color,
    ) core.Text.Marks {
        const part = selection.range(tag, bytes) orelse return .{};
        return .{ .selection = .{ .start = part.start, .end = part.end, .color = color } };
    }

    /// What to copy from the text with that tag. Empty when nothing of it is selected.
    pub fn selected(selection: *const TextSelection, tag: u28, bytes: []const u8) []const u8 {
        const part = selection.range(tag, bytes) orelse return "";
        return bytes[part.start..part.end];
    }

    fn size_of(bytes: []const u8) u32 {
        return @intCast(bytes.len);
    }
};

const testing = std.testing;

fn pointed_at(tag: u28, offset: u32, what: core.Pointed.What) core.Pointed {
    return .{ .tag = tag, .offset = offset, .what = what, .extends = what == .drag };
}

test "text selection: a drag, in both ways, and only in its own text" {
    var selection: TextSelection = .{};
    try testing.expectEqualStrings("", selection.selected(0, "hello there"));
    selection.point(pointed_at(3, 6, .press), "hello there");
    try testing.expectEqual(null, selection.range(3, "hello there"));
    selection.point(pointed_at(3, 9, .drag), "hello there");
    try testing.expectEqualStrings("the", selection.selected(3, "hello there"));
    selection.point(pointed_at(3, 1, .drag), "hello there");
    try testing.expectEqualStrings("ello ", selection.selected(3, "hello there"));
    try testing.expectEqualStrings("", selection.selected(4, "hello there"));
    try testing.expectEqual(null, selection.marks(4, "hello there", .transparent).selection);
    // With shift, from another text, there is nothing to grow from.
    var extended = pointed_at(4, 2, .press);
    extended.extends = true;
    selection.point(extended, "other");
    try testing.expect(selection.is_empty());
    extended.offset = 4;
    selection.point(extended, "other");
    try testing.expectEqualStrings("he", selection.selected(4, "other"));
}

test "text selection: a word, all of it, and whole letters in a text that changed" {
    var selection: TextSelection = .{};
    selection.point(pointed_at(1, 7, .double_press), "one\ntwo three");
    try testing.expectEqualStrings(" ", selection.selected(1, "one\ntwo three"));
    selection.point(pointed_at(1, 5, .double_press), "one\ntwo three");
    try testing.expectEqualStrings("two", selection.selected(1, "one\ntwo three"));
    selection.point(pointed_at(1, 0, .triple_press), "one\ntwo three");
    try testing.expectEqualStrings("one\ntwo three", selection.selected(1, "one\ntwo three"));
    // Shorter now, and then with a letter of two bytes where the end was.
    try testing.expectEqualStrings("one", selection.selected(1, "one"));
    selection.point(pointed_at(1, 0, .press), "ab");
    selection.point(pointed_at(1, 1, .drag), "ab");
    try testing.expectEqualStrings("ñ", selection.selected(1, "ñu"));
    selection.point(pointed_at(1, 99, .press), "");
    try testing.expectEqualStrings("", selection.selected(1, ""));
    selection.clear();
    try testing.expect(selection.is_empty());
}

test "text selection: after a double press it grows by words, and after a triple one it stays" {
    const written = "one two three";
    var selection: TextSelection = .{};
    selection.point(pointed_at(1, 5, .double_press), written);
    for ([_]struct { u32, []const u8 }{
        .{ 5, "two" }, .{ 9, "two three" }, .{ 1, "one two" }, .{ 6, "two" },
    }) |step| {
        selection.point(pointed_at(1, step[0], .drag), written);
        try testing.expectEqualStrings(step[1], selection.selected(1, written));
    }
    selection.point(pointed_at(1, 5, .triple_press), written);
    selection.point(pointed_at(1, 2, .drag), written);
    try testing.expectEqualStrings(written, selection.selected(1, written));
    // A drag that comes from another text goes by letters there.
    selection.point(pointed_at(1, 5, .double_press), written);
    selection.point(pointed_at(2, 9, .drag), written);
    try testing.expect(selection.is_empty());
    selection.point(pointed_at(2, 11, .drag), written);
    try testing.expectEqualStrings("hr", selection.selected(2, written));
    // The text is another one while the button is held.
    selection.point(pointed_at(1, 9, .double_press), written);
    selection.point(pointed_at(1, 1, .drag), "ab");
    _ = selection.selected(1, "ab");
}
