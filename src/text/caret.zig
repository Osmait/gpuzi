//! Where each byte of a text is on its line, for the cursor, for what is selected and for the
//! mouse. Lengths are in em.

const std = @import("std");
const stdx = @import("stdx");
const glyph_store = @import("glyph_store.zig");
const lines_zig = @import("lines.zig");
const Glyph = glyph_store.Glyph;
const GlyphStore = glyph_store.GlyphStore;
const Line = lines_zig.Line;
const Lines = lines_zig.Lines;
const assert = stdx.assert;

/// The letters that one glyph, or several that cannot be told apart, stand for.
pub const Letters = struct {
    /// In bytes of the text.
    offset: u32,
    size: u32,
    /// From the start of the line.
    left: f32,
    width: f32,
    level: u8,

    fn is_right_to_left(letters: Letters) bool {
        return letters.level % 2 == 1;
    }

    /// The edge that has `offset` behind it. Inside of letters that are joined, such as "fi", it
    /// is as far as the bytes say.
    pub fn edge(letters: Letters, offset: u32) f32 {
        assert(offset >= letters.offset);
        const done: f32 = @floatFromInt(offset - letters.offset);
        const part = if (letters.size == 0) 0 else done / @as(f32, @floatFromInt(letters.size));
        const along = if (letters.is_right_to_left()) 1 - part else part;
        return letters.left + letters.width * along;
    }
};

pub const Storage = [lines_zig.line_glyphs_max]Letters;

/// The letters of a line from left to right, with the spaces at its end. Those go with the
/// paragraph (rule L1), and where it goes from right to left they are left of the line.
pub fn letters_of(line: Line, storage: []Letters) []const Letters {
    assert(storage.len >= line.count_whole);
    var count: u32 = 0;
    var cursor = line.start;
    var offset = line.offset;
    const level_of_paragraph: u8 = @intFromBool(line.is_right_to_left);
    var hanging: f32 = 0;
    for (0..line.count_whole) |index| {
        const glyph = cursor.next().?;
        const is_hyphen = line.has_hyphen and index + 1 == line.count;
        const advance = if (is_hyphen) glyph.shown_hyphen().advance else glyph.advance;
        // Those that draw the same letters go together: a mark has no place of its own.
        if (glyph.size == 0 and count > 0) {
            storage[count - 1].width += advance;
            continue;
        }
        storage[count] = .{
            .offset = offset,
            .size = glyph.size,
            .left = 0,
            .width = advance,
            .level = glyph.level,
        };
        if (index >= line.count) {
            storage[count].level = level_of_paragraph;
            hanging += advance;
        }
        offset += glyph.size;
        count += 1;
    }
    const letters = storage[0..count];
    lines_zig.reorder(Letters, letters);
    var left: f32 = if (line.is_right_to_left) -hanging else 0;
    for (letters) |*each| {
        each.left = left;
        left += each.width;
    }
    return letters;
}

/// Where the cursor goes for a byte of the text that this line has. At the end of the line it goes
/// after the last letter that is read, which may be on the left.
pub fn x_of(letters: []const Letters, offset: u32) f32 {
    var last: ?Letters = null;
    for (letters) |each| {
        if (offset >= each.offset and offset < each.offset + each.size) return each.edge(offset);
        if (last == null or each.offset > last.?.offset) last = each;
    }
    const each = last orelse return 0;
    return each.edge(each.offset + each.size);
}

/// The byte whose cursor is closest to `x`, only where a letter starts or ends. Whoever calls
/// decides if it is in the middle of what a person takes for one character.
pub fn offset_at(letters: []const Letters, x: f32) u32 {
    assert(letters.len > 0);
    const each = for (letters) |each| {
        if (x < each.left + each.width) break each;
    } else letters[letters.len - 1];
    const is_after = x > each.left + each.width / 2;
    return if (is_after != each.is_right_to_left()) each.offset + each.size else each.offset;
}

/// Where the letter at `x` starts. `end` is where the next line starts, if there is one: what is
/// right before it ends this line, and to the right of everything it is not the last letter.
pub fn letter_at(letters: []const Letters, x: f32, end: ?u32) u32 {
    assert(letters.len > 0);
    for (letters) |each| {
        if (x < each.left + each.width) return each.offset;
    }
    const last = letters[letters.len - 1];
    if (last.offset + last.size != end) return last.offset;
    var found: ?u32 = null;
    for (letters) |each| {
        if (each.offset < last.offset) found = @max(found orelse 0, each.offset);
    }
    return found orelse last.offset;
}

/// Whether its last glyph is a line break and not only the end of the text. After it there is
/// another line, even if nothing is written there yet.
pub fn ends_with_break(line: Line) bool {
    var cursor = line.start;
    var last: ?*const Glyph = null;
    for (0..line.count_whole) |_| last = cursor.next();
    return if (last) |glyph| glyph.flags.is_break else false;
}

const testing = std.testing;

/// Letters as wide as their number says, two bytes each. A capital one goes from right to left.
fn line_of(text: []const u8, store: *GlyphStore) !Line {
    var glyphs: [16]Glyph = undefined;
    for (text, glyphs[0..text.len], 1..) |letter, *glyph, number| glyph.* = .{
        .name = .{ .index = letter, .font = 0 },
        .advance = @floatFromInt(number),
        .x = 0,
        .y = 0,
        .flags = .{ .is_space = letter == ' ' },
        .level = if (std.ascii.isUpper(letter)) 1 else 0,
        .size = 2,
    };
    var lines: Lines = .init(store.cursor(store.add(glyphs[0..text.len])), 1_000);
    return lines.next().?;
}

test "caret: each letter has its place, and the spaces at the end too" {
    var store: GlyphStore = try .init(testing.allocator, 64);
    defer store.deinit(testing.allocator);
    var storage: Storage = undefined;
    const letters = letters_of(try line_of("ab ", &store), &storage);
    for ([_]f32{ 0, 0.5, 1, 2, 3, 4.5, 6 }, 0..) |x, offset| {
        try testing.expectEqual(x, x_of(letters, @intCast(offset)));
    }
    try testing.expectEqual(0, offset_at(letters, -5));
    try testing.expectEqual(0, offset_at(letters, 0.4));
    try testing.expectEqual(2, offset_at(letters, 0.6));
    try testing.expectEqual(2, offset_at(letters, 1.9));
    try testing.expectEqual(4, offset_at(letters, 2.1));
    try testing.expectEqual(6, offset_at(letters, 99));
}

test "caret: from right to left, the cursor is on the other side" {
    var store: GlyphStore = try .init(testing.allocator, 64);
    defer store.deinit(testing.allocator);
    var storage: Storage = undefined;
    // Seen as: a, then C of width 3, then B of width 2, then d of width 4.
    const letters = letters_of(try line_of("aBCd", &store), &storage);
    try testing.expectEqual(0, x_of(letters, 0));
    try testing.expectEqual(6, x_of(letters, 2));
    try testing.expectEqual(4, x_of(letters, 4));
    try testing.expectEqual(6, x_of(letters, 6));
    try testing.expectEqual(10, x_of(letters, 8));
    try testing.expectEqual(6, offset_at(letters, 1.5));
    try testing.expectEqual(4, offset_at(letters, 3.9));
    try testing.expectEqual(2, offset_at(letters, 5.9));
}

test "caret: from right to left, the spaces at the end hang to the left and move no letter" {
    var store: GlyphStore = try .init(testing.allocator, 64);
    defer store.deinit(testing.allocator);
    var storage: Storage = undefined;
    var line = try line_of("AB  ", &store);
    line.is_right_to_left = true;
    // B is seen at 0 and A at 2, as they are drawn. The spaces of widths 3 and 4 come after.
    const letters = letters_of(line, &storage);
    for ([_]f32{ 3, 2, 0, -3, -7 }, 0..) |x, index| {
        try testing.expectEqual(x, x_of(letters, @intCast(2 * index)));
    }
    try testing.expectEqual(0, offset_at(letters, 2.9));
    try testing.expectEqual(8, offset_at(letters, -9));
    // At the end of a line of a paragraph that goes from left to right they are on the right.
    var other = try line_of("aB ", &store);
    other.start = store.cursor(store.add(&seen_after_right));
    const mixed = letters_of(other, &storage);
    for ([_]f32{ 0, 3, 3, 6 }, 0..) |x, index| {
        try testing.expectEqual(x, x_of(mixed, @intCast(2 * index)));
    }
}

fn seen_letter(advance: f32, flags: glyph_store.Flags, level: u8) Glyph {
    const name: glyph_store.Name = .{ .index = 1, .font = 0 };
    return .{
        .name = name,
        .advance = advance,
        .x = 0,
        .y = 0,
        .flags = flags,
        .level = level,
        .size = 2,
    };
}

test "caret: the hyphen of a word that is cut takes its room, on the side where it is seen" {
    var store: GlyphStore = try .init(testing.allocator, 64);
    defer store.deinit(testing.allocator);
    var storage: Storage = undefined;
    for ([_]bool{ false, true }) |is_right_to_left| {
        const level: u8 = @intFromBool(is_right_to_left);
        const flags: glyph_store.Flags = .{ .is_right_to_left = is_right_to_left };
        var hyphen_flags = flags;
        hyphen_flags.is_soft_hyphen = true;
        hyphen_flags.may_end = true;
        // Not seen it takes no room, and seen it takes half an em.
        var hyphen = seen_letter(0, hyphen_flags, level);
        hyphen.x = glyph_store.parts_per_em / 2;
        const glyphs = [_]Glyph{
            seen_letter(1, flags, level),
            seen_letter(2, flags, level),
            hyphen,
            seen_letter(3, flags, level),
        };
        const chain = store.add(&glyphs);
        defer store.release(chain);
        var lines: Lines = .init(store.cursor(chain), 4);
        const cut = lines.next().?;
        try testing.expect(cut.has_hyphen);
        const letters = letters_of(cut, &storage);
        // The first letter, the second one, the hyphen and what comes after it.
        const places: [4]f32 = if (is_right_to_left) .{ 3.5, 2.5, 0.5, 0 } else .{ 0, 1, 3, 3.5 };
        for (places, 0..) |x, index| {
            try testing.expectEqual(x, x_of(letters, @intCast(2 * index)));
        }
        const middle: f32 = if (is_right_to_left) 1.4 else 2.1;
        try testing.expectEqual(2, letter_at(letters, middle, null));

        // In the middle of a line nobody sees it.
        lines = .init(store.cursor(chain), 10);
        const whole = letters_of(lines.next().?, &storage);
        const end: f32 = if (is_right_to_left) 0 else 6;
        try testing.expectEqual(end, x_of(whole, 8));
        try testing.expectEqual(x_of(whole, 4), x_of(whole, 6));
    }
}

/// "aB " in the middle of a paragraph, where the rules give the space the level of what is around.
const seen_after_right = [_]Glyph{
    seen_letter(1, .{}, 0),
    seen_letter(2, .{}, 1),
    seen_letter(3, .{ .is_space = true }, 1),
};

test "caret: going to a letter and looking what is there gives the same letter" {
    var store: GlyphStore = try .init(testing.allocator, 256);
    defer store.deinit(testing.allocator);
    var storage: Storage = undefined;
    for ([_][]const u8{ "abc", "ABC", "abCDef", "ABcdEF", "a", "Z" }) |text| {
        const letters = letters_of(try line_of(text, &store), &storage);
        for (letters) |each| {
            const inside = each.edge(each.offset + each.size / 2);
            const near_start = std.math.lerp(inside, each.edge(each.offset), 0.5);
            const near_end = std.math.lerp(inside, each.edge(each.offset + each.size), 0.5);
            try testing.expectEqual(each.offset, offset_at(letters, near_start));
            try testing.expectEqual(each.offset + each.size, offset_at(letters, near_end));
        }
    }
}
