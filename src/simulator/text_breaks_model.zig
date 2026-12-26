//! The rules of UAX #14 and #29, one after the other, as the standard writes them. Each rule looks
//! at the text again from the place in question, so this is slow and has nothing to remember.
//!
//! Nothing here comes from `src/text`.

const std = @import("std");
const Letter = @import("text_letters.zig").Letter;

/// Whether `class` is one of those.
fn is(class: anytype, comptime list: []const @TypeOf(class)) bool {
    return std.mem.indexOfScalar(@TypeOf(class), list, class) != null;
}

/// UAX #29, table 1c, between two characters of the text.
pub fn is_grapheme_break(text: []const Letter, at: usize) bool {
    if (at == 0 or at == text.len) return true;
    const left = text[at - 1];
    const right = text[at];
    // GB3, GB4 and GB5.
    if (left.grapheme == .cr and right.grapheme == .lf) return false;
    if (is(left.grapheme, &.{ .control, .cr, .lf })) return true;
    if (is(right.grapheme, &.{ .control, .cr, .lf })) return true;
    // GB6, GB7 and GB8.
    if (left.grapheme == .l and is(right.grapheme, &.{ .l, .v, .lv, .lvt })) return false;
    if (is(left.grapheme, &.{ .lv, .v }) and is(right.grapheme, &.{ .v, .t })) return false;
    if (is(left.grapheme, &.{ .lvt, .t }) and right.grapheme == .t) return false;
    // GB9, GB9a and GB9b.
    if (is(right.grapheme, &.{ .extend, .zwj, .spacing_mark })) return false;
    if (left.grapheme == .prepend) return false;
    // GB9c.
    if (right.conjunct == .consonant) {
        var index = at;
        var has_linker = false;
        while (index > 0) : (index -= 1) switch (text[index - 1].conjunct) {
            .extend => {},
            .linker => has_linker = true,
            .none, .consonant => break,
        };
        const has_consonant = index > 0 and text[index - 1].conjunct == .consonant;
        if (has_linker and has_consonant) return false;
    }
    // GB11.
    if (right.pictograph != .none and left.grapheme == .zwj) {
        var index = at - 1;
        while (index > 0 and text[index - 1].grapheme == .extend) index -= 1;
        if (index > 0 and text[index - 1].pictograph != .none) return false;
    }
    // GB12 and GB13.
    if (right.grapheme == .regional_indicator) {
        var index = at;
        while (index > 0 and text[index - 1].grapheme == .regional_indicator) index -= 1;
        if ((at - index) % 2 == 1) return false;
    }
    return true;
}

/// What WB4 takes away.
fn is_ignored(letter: Letter) bool {
    return is(letter.word, &.{ .extend, .format, .zwj });
}

/// The last character before `at` that WB4 leaves, with the ones that it keeps because they have
/// nothing to hang on.
fn word_before(text: []const Letter, at: usize) ?usize {
    var index = at;
    while (index > 0) {
        index -= 1;
        if (!is_ignored(text[index])) return index;
        if (index == 0 or is(text[index - 1].word, &.{ .cr, .lf, .newline })) return index;
    }
    return null;
}

fn word_after(text: []const Letter, at: usize) ?usize {
    for (at + 1..text.len) |index| if (!is_ignored(text[index])) return index;
    return null;
}

/// UAX #29, section 4.1.1.
pub fn is_word_break(text: []const Letter, at: usize) bool {
    if (at == 0 or at == text.len) return true;
    if (text[at - 1].word == .cr and text[at].word == .lf) return false;
    if (is(text[at - 1].word, &.{ .newline, .cr, .lf })) return true;
    if (is(text[at].word, &.{ .newline, .cr, .lf })) return true;
    if (text[at - 1].word == .zwj and text[at].pictograph != .none) return false;
    if (text[at - 1].word == .space and text[at].word == .space) return false;
    if (is_ignored(text[at])) return false;

    const left_index = word_before(text, at).?;
    const left = text[left_index].word;
    const right = text[at].word;
    const before = if (word_before(text, left_index)) |index| text[index].word else null;
    const after = if (word_after(text, at)) |index| text[index].word else null;
    const letters = [_]@TypeOf(left){ .a_letter, .hebrew_letter };
    const in_word = [_]@TypeOf(left){ .mid_letter, .mid_num_let, .single_quote };
    const in_number = [_]@TypeOf(left){ .mid_num, .mid_num_let, .single_quote };
    // WB5, WB6 and WB7.
    if (is(left, &letters) and is(right, &letters)) return false;
    if (after != null and is(left, &letters) and is(right, &in_word) and is(after.?, &letters)) {
        return false;
    }
    if (before != null and is(before.?, &letters) and is(left, &in_word) and is(right, &letters)) {
        return false;
    }
    // WB7a, WB7b and WB7c.
    if (left == .hebrew_letter and right == .single_quote) return false;
    if (left == .hebrew_letter and right == .double_quote and after == .hebrew_letter) return false;
    if (before == .hebrew_letter and left == .double_quote and right == .hebrew_letter) {
        return false;
    }
    // WB8, WB9 and WB10.
    if (left == .numeric and right == .numeric) return false;
    if (is(left, &letters) and right == .numeric) return false;
    if (left == .numeric and is(right, &letters)) return false;
    // WB11 and WB12.
    if (before == .numeric and is(left, &in_number) and right == .numeric) return false;
    if (left == .numeric and is(right, &in_number) and after == .numeric) return false;
    // WB13, WB13a and WB13b.
    if (left == .katakana and right == .katakana) return false;
    const joined = [_]@TypeOf(left){ .a_letter, .hebrew_letter, .numeric, .katakana };
    if ((is(left, &joined) or left == .extend_num_let) and right == .extend_num_let) return false;
    if (left == .extend_num_let and is(right, &joined)) return false;
    // WB15 and WB16.
    if (right == .regional_indicator) {
        var count: u32 = 0;
        var index = at;
        while (word_before(text, index)) |other| : (index = other) {
            if (text[other].word != .regional_indicator) break;
            count += 1;
        }
        if (count % 2 == 1) return false;
    }
    return true;
}

pub const Line = enum { none, allowed, mandatory };

const Class = @FieldType(Letter, "line");
const ends_line = [_]Class{ .bk, .cr, .lf, .nl };
const ends_marks = ends_line ++ [_]Class{ .sp, .zw };

/// The text as LB9 and LB10 leave it: one for each character with its marks.
pub const Lines = struct {
    const length_max = 1_024;

    units: [length_max]Letter = undefined,
    /// Where each one starts in the text.
    starts: [length_max]u32 = undefined,
    count: u32 = 0,

    pub fn fill(lines: *Lines, text: []const Letter) void {
        lines.count = 0;
        for (text, 0..) |letter, index| {
            const is_mark = letter.line == .cm or letter.line == .zwj;
            if (is_mark and index > 0 and !is(text[index - 1].line, &ends_marks)) continue;
            var unit = letter;
            if (is_mark) {
                unit.line = .al;
                unit.wide = false;
                unit.pictograph = .none;
            }
            lines.units[lines.count] = unit;
            lines.starts[lines.count] = @intCast(index);
            lines.count += 1;
        }
    }

    /// The class of the unit at that distance from the first one at the right. Null outside.
    fn class(lines: *const Lines, right: usize, distance: isize) ?Class {
        const index = @as(isize, @intCast(right)) + distance;
        if (index < 0 or index >= lines.count) return null;
        return lines.units[@intCast(index)].line;
    }

    /// The place before the spaces that end at `right`.
    fn skip_spaces(lines: *const Lines, right: usize) usize {
        var index = right;
        while (index > 0 and lines.units[index - 1].line == .sp) index -= 1;
        return index;
    }

    fn is_aksara(lines: *const Lines, right: usize, distance: isize) bool {
        const found = lines.class(right, distance) orelse return false;
        const index = @as(isize, @intCast(right)) + distance;
        return is(found, &.{ .ak, .as }) or lines.units[@intCast(index)].code == 0x25cc;
    }
};

/// Whether a line may end before the character `at`. `lines` was filled with the same text.
pub fn line_break(text: []const Letter, lines: *const Lines, at: usize) Line {
    if (at == 0) return .none;
    if (at == text.len) return .mandatory;
    const before = text[at - 1].line;
    const after = text[at].line;
    // LB4 to LB7.
    if (before == .cr and after == .lf) return .none;
    if (is(before, &ends_line)) return .mandatory;
    if (is(after, &ends_line) or is(after, &.{ .sp, .zw })) return .none;
    // LB8 and LB8a.
    var index = at;
    while (index > 0 and text[index - 1].line == .sp) index -= 1;
    if (index > 0 and text[index - 1].line == .zw) return .allowed;
    if (before == .zwj) return .none;
    // LB9.
    const right = std.mem.indexOfScalar(u32, lines.starts[0..lines.count], @intCast(at)) orelse
        return .none;
    if (across_spaces(lines, right)) |is_allowed| return if (is_allowed) .allowed else .none;
    if (around_quotes(lines, right)) |is_allowed| return if (is_allowed) .allowed else .none;
    if (is_number(lines, right)) return .none;
    return if (is_joined(lines, right)) .none else .allowed;
}

/// LB11 to LB18. Null when none of them says anything.
fn across_spaces(lines: *const Lines, right: usize) ?bool {
    const left = lines.class(right, -1).?;
    const next = lines.class(right, 0).?;
    if (left == .wj or next == .wj) return false;
    if (left == .gl) return false;
    if (next == .gl and !is(left, &.{ .sp, .hy, .hh })) return false;
    if (is(next, &.{ .cl, .cp, .ex, .sy })) return false;
    const solid = lines.skip_spaces(right);
    const reached = lines.class(solid, -1);
    if (reached == .op) return false;
    if (reached == .qu and lines.units[solid - 1].quote == .opens) {
        const around = lines.class(solid, -2) orelse return false;
        if (is(around, &(ends_line ++ [_]Class{ .op, .qu, .gl, .sp, .zw }))) return false;
    }
    if (next == .qu and lines.units[right].quote == .closes) {
        const around = lines.class(right, 1) orelse return false;
        const list = [_]Class{ .sp, .gl, .wj, .cl, .qu, .cp, .ex, .is, .sy, .zw };
        if (is(around, &(ends_line ++ list))) return false;
    }
    if (left == .sp and next == .is and lines.class(right, 1) == .nu) return true;
    if (next == .is) return false;
    if (next == .ns and (reached == .cl or reached == .cp)) return false;
    if (next == .b2 and reached == .b2) return false;
    if (left == .sp) return true;
    return null;
}

/// LB19 to LB22.
fn around_quotes(lines: *const Lines, right: usize) ?bool {
    const left = lines.class(right, -1).?;
    const next = lines.class(right, 0).?;
    const units = &lines.units;
    if (next == .qu and units[right].quote != .opens) return false;
    if (left == .qu and units[right - 1].quote != .closes) return false;
    if (next == .qu) {
        if (!units[right - 1].wide) return false;
        if (right + 1 == lines.count or !units[right + 1].wide) return false;
    }
    if (left == .qu) {
        if (!units[right].wide) return false;
        if (right == 1 or !units[right - 2].wide) return false;
    }
    if (left == .cb or next == .cb) return true;
    const letters = [_]Class{ .al, .hl };
    const before = lines.class(right, -2);
    if (is(left, &.{ .hy, .hh }) and is(next, &letters)) {
        const starts = ends_line ++ [_]Class{ .sp, .zw, .cb, .gl };
        if (before == null or is(before.?, &starts)) return false;
    }
    if (is(next, &.{ .ba, .hh, .hy, .ns }) or left == .bb) return false;
    if (before == .hl and is(left, &.{ .hy, .hh }) and next != .hl) return false;
    if (left == .sy and next == .hl) return false;
    if (next == .in) return false;
    return null;
}

/// LB23 to LB25.
fn is_number(lines: *const Lines, right: usize) bool {
    const left = lines.class(right, -1).?;
    const next = lines.class(right, 0).?;
    const letters = [_]Class{ .al, .hl };
    const signs = [_]Class{ .pr, .po };
    const ideographs = [_]Class{ .id, .eb, .em };
    if (is(left, &letters) and next == .nu) return true;
    if (left == .nu and is(next, &letters)) return true;
    if (left == .pr and is(next, &ideographs)) return true;
    if (is(left, &ideographs) and next == .po) return true;
    if (is(left, &signs) and is(next, &letters)) return true;
    if (is(left, &letters) and is(next, &signs)) return true;

    const after_number = ends_number(lines, right);
    const closes = is(left, &.{ .cl, .cp });
    if (is(next, &signs) and (after_number or (closes and ends_number(lines, right - 1)))) {
        return true;
    }
    if (is(left, &signs) and next == .op) {
        if (lines.class(right, 1) == .nu) return true;
        if (lines.class(right, 1) == .is and lines.class(right, 2) == .nu) return true;
    }
    return next == .nu and (after_number or is(left, &.{ .po, .pr, .hy, .is }));
}

/// `NU (SY | IS)*` before that place.
fn ends_number(lines: *const Lines, right: usize) bool {
    var index = right;
    while (index > 0 and is(lines.units[index - 1].line, &.{ .sy, .is })) index -= 1;
    return index > 0 and lines.units[index - 1].line == .nu;
}

/// LB26 to LB30b.
fn is_joined(lines: *const Lines, right: usize) bool {
    const left = lines.class(right, -1).?;
    const next = lines.class(right, 0).?;
    const letters = [_]Class{ .al, .hl };
    const syllables = [_]Class{ .jl, .jv, .jt, .h2, .h3 };
    if (left == .jl and is(next, &.{ .jl, .jv, .h2, .h3 })) return true;
    if (is(left, &.{ .jv, .h2 }) and is(next, &.{ .jv, .jt })) return true;
    if (is(left, &.{ .jt, .h3 }) and next == .jt) return true;
    if (is(left, &syllables) and next == .po) return true;
    if (left == .pr and is(next, &syllables)) return true;
    if (is(left, &letters) and is(next, &letters)) return true;

    const left_aksara = lines.is_aksara(right, -1);
    if (left == .ap and lines.is_aksara(right, 0)) return true;
    if (left_aksara and is(next, &.{ .vf, .vi })) return true;
    const next_is_base = lines.is_aksara(right, 0) and next != .as;
    if (lines.is_aksara(right, -2) and left == .vi and next_is_base) return true;
    if (left_aksara and lines.is_aksara(right, 0) and lines.class(right, 1) == .vf) return true;

    if (left == .is and is(next, &letters)) return true;
    const in_text = letters ++ [_]Class{.nu};
    if (is(left, &in_text) and next == .op and !lines.units[right].wide) return true;
    if (left == .cp and !lines.units[right - 1].wide and is(next, &in_text)) return true;
    if (next == .ri) {
        var index = right;
        while (index > 0 and lines.units[index - 1].line == .ri) index -= 1;
        if ((right - index) % 2 == 1) return true;
    }
    const is_base = left == .eb or lines.units[right - 1].pictograph == .reserved;
    return is_base and next == .em;
}
