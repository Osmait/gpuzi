//! Where a line may end, and where it has to: UAX #14, with the rules and the order that it gives.
//!
//! `LineBreaks` reads the text once, from the start, and keeps only a few characters. So a break
//! can be used before the rest is read, and no text makes it slow or makes it ask for memory.
//!
//! Thai, Lao, Khmer and Burmese have no spaces and need a dictionary, which is not here: their
//! words are only broken at spaces. The rules of CSS `word-break` and `line-break` are not here.

const std = @import("std");
const properties = @import("properties.zig");
const unicode = @import("unicode.zig");
const Utf8 = @import("utf8.zig").Utf8;

const Classes = std.EnumSet(properties.LineClass);

pub const LineBreak = struct {
    /// Bytes from the start of the text. The next line starts here.
    offset: u32,
    /// After a character that ends the line, and at the end of the text.
    mandatory: bool,
};

const dotted_circle = 0x25cc;

/// A character with the marks on it. Rule LB9 treats both as that character, and so do all the
/// rules after it. It is one word, because it moves from place to place for each character.
const Unit = packed struct(u64) {
    class: properties.LineClass,
    offset: u32,
    /// Not a character but the start or the end of the text.
    is_edge: bool = false,
    east_asian: bool = false,
    initial_quote: bool = false,
    final_quote: bool = false,
    pictograph_reserved: bool = false,
    dotted_circle: bool = false,
    ends_with_joiner: bool = false,
    _: u19 = 0,

    /// No rule asks whether there is a letter next to what it looks at, so only the rules about
    /// the start and the end of the text have to ask for `is_edge`.
    const edge: Unit = .{ .class = .al, .offset = 0, .is_edge = true };

    fn is_letter(unit: Unit) bool {
        return unit.class == .al or unit.class == .hl;
    }

    fn is_hyphen(unit: Unit) bool {
        return unit.class == .hy or unit.class == .hh;
    }

    /// What a syllable of LB28a is built on.
    fn is_aksara(unit: Unit) bool {
        return unit.class == .ak or unit.class == .as or unit.dotted_circle;
    }
};

/// Where the last characters are in a number, for LB25.
const Number = enum { outside, inside, closed };

const ends_line: Classes = .initMany(&.{ .bk, .cr, .lf, .nl });
const breaks_marks: Classes = .initMany(&.{ .bk, .cr, .lf, .nl, .sp, .zw });
const ideographs: Classes = .initMany(&.{ .id, .eb, .em });
const hangul: Classes = .initMany(&.{ .jl, .jv, .jt, .h2, .h3 });
/// After these, LB15a takes a quotation mark as one that opens.
const before_opening: Classes = .initMany(&.{ .bk, .cr, .lf, .nl, .op, .qu, .gl, .sp, .zw });
/// Before these, LB15b takes a quotation mark as one that closes.
const after_closing: Classes = .initMany(&.{
    .sp, .gl, .wj, .cl, .qu, .cp, .ex, .is, .sy, .bk, .cr, .lf, .nl, .zw,
});
/// After these, LB20a takes a hyphen as the start of a word.
const before_word: Classes = .initMany(&.{ .bk, .cr, .lf, .nl, .sp, .zw, .cb, .gl });

pub const LineBreaks = struct {
    reader: Utf8,
    /// The first character that is not in a unit yet.
    pending: ?Character,

    /// The two units before the place in question.
    before: Unit = .edge,
    left: Unit = .edge,
    /// And the three after it. LB25 looks that far: `$(.5`.
    right: Unit = .edge,
    after: Unit = .edge,
    after_next: Unit = .edge,

    /// The last class that is not a space, for the rules that reach across spaces.
    solid: properties.LineClass = .sp,
    /// `solid` is a quotation mark that opens (LB15a).
    solid_opens: bool = false,
    number: Number = .outside,
    /// Whether an odd number of regional indicators ends at `left`.
    flag_is_open: bool = false,

    const Character = struct { code: u21, offset: u32, properties: properties.Properties };

    pub fn init(bytes: []const u8) LineBreaks {
        var breaks: LineBreaks = .{
            .reader = .init(bytes),
            .pending = null,
        };
        breaks.pending = breaks.read_character();
        breaks.right = breaks.read_unit();
        breaks.after = breaks.read_unit();
        breaks.after_next = breaks.read_unit();
        return breaks;
    }

    /// The last one is at the end of the text and is mandatory (LB3). An empty text has none.
    pub fn next(breaks: *LineBreaks) ?LineBreak {
        while (!breaks.right.is_edge) {
            const right = breaks.right;
            const is_first = breaks.left.is_edge;
            const mandatory = !is_first and breaks.is_mandatory(right);
            const is_break = !is_first and (mandatory or breaks.is_allowed(right));
            breaks.advance(right);
            if (is_break) return .{ .offset = right.offset, .mandatory = mandatory };
        }
        if (breaks.left.is_edge) return null;
        breaks.left = .edge;
        return .{ .offset = breaks.reader.offset, .mandatory = true };
    }

    fn read_character(breaks: *LineBreaks) ?Character {
        const character = breaks.reader.next() orelse return null;
        return .{
            .code = character.code,
            .offset = character.offset,
            .properties = unicode.lookup(character.code),
        };
    }

    /// LB9, and LB10 for a mark that has nothing under it.
    fn read_unit(breaks: *LineBreaks) Unit {
        const first = breaks.pending orelse return .edge;
        const entry = first.properties;
        const is_mark = entry.line == .cm or entry.line == .zwj;
        var unit: Unit = if (is_mark) .{
            .class = .al,
            .offset = first.offset,
            .ends_with_joiner = entry.line == .zwj,
        } else .{
            .class = entry.line,
            .offset = first.offset,
            .east_asian = entry.east_asian,
            .initial_quote = entry.initial_quote,
            .final_quote = entry.final_quote,
            .pictograph_reserved = entry.pictograph_reserved,
            .dotted_circle = first.code == dotted_circle,
        };
        breaks.pending = breaks.read_character();
        if (breaks_marks.contains(unit.class)) return unit;
        while (breaks.pending) |mark| {
            const class = mark.properties.line;
            if (class != .cm and class != .zwj) break;
            unit.ends_with_joiner = class == .zwj;
            breaks.pending = breaks.read_character();
        }
        return unit;
    }

    /// Moves one unit, and remembers of it what the rules will ask.
    fn advance(breaks: *LineBreaks, unit: Unit) void {
        if (unit.class != .sp) {
            const opens = breaks.left.is_edge or before_opening.contains(breaks.left.class);
            breaks.solid_opens = unit.class == .qu and unit.initial_quote and opens;
            breaks.solid = unit.class;
        }
        breaks.number = switch (unit.class) {
            .nu => .inside,
            .sy, .is => if (breaks.number == .inside) .inside else .outside,
            .cl, .cp => if (breaks.number == .inside) .closed else .outside,
            else => .outside,
        };
        breaks.flag_is_open = unit.class == .ri and !breaks.flag_is_open;
        breaks.before = breaks.left;
        breaks.left = unit;
        breaks.right = breaks.after;
        breaks.after = breaks.after_next;
        breaks.after_next = breaks.read_unit();
    }

    /// LB4 and LB5.
    fn is_mandatory(breaks: *const LineBreaks, right: Unit) bool {
        const left = breaks.left.class;
        if (left == .cr) return right.class != .lf;
        return ends_line.contains(left);
    }

    /// LB6 to LB18: spaces, and what holds on to the text across them.
    fn is_allowed(breaks: *const LineBreaks, right: Unit) bool {
        const left = breaks.left;
        // LB28, which is most of the text. No rule before it says anything of two letters.
        if (left.class == .al and right.class == .al) return false;
        if (ends_line.contains(right.class)) return false;
        if (right.class == .sp or right.class == .zw) return false;
        const solid = breaks.solid;
        if (solid == .zw) return true;
        if (left.ends_with_joiner) return false;
        if (right.class == .wj or left.class == .wj) return false;
        if (left.class == .gl) return false;
        const is_spaced = left.class == .sp;
        if (right.class == .gl and !is_spaced and !left.is_hyphen()) return false;
        switch (right.class) {
            .cl, .cp, .ex, .sy => return false,
            else => {},
        }
        if (solid == .op) return false;
        if (breaks.solid_opens) return false;
        if (right.class == .qu and right.final_quote) {
            if (breaks.after.is_edge or after_closing.contains(breaks.after.class)) return false;
        }
        if (right.class == .is) {
            return is_spaced and breaks.after.class == .nu;
        }
        if (right.class == .ns and (solid == .cl or solid == .cp)) return false;
        if (right.class == .b2 and solid == .b2) return false;
        if (is_spaced) return true;
        return breaks.is_allowed_inside(left, right);
    }

    /// LB19 to LB24, for two units with no space between them.
    fn is_allowed_inside(breaks: *const LineBreaks, left: Unit, right: Unit) bool {
        if (breaks.is_quoted(left, right)) return false;
        if (left.class == .cb or right.class == .cb) return true;
        const starts_word = breaks.before.is_edge or before_word.contains(breaks.before.class);
        if (left.is_hyphen() and starts_word and right.is_letter()) return false;
        switch (right.class) {
            .ba, .hh, .hy, .ns => return false,
            else => {},
        }
        if (left.class == .bb) return false;
        if (left.is_hyphen() and breaks.before.class == .hl) {
            if (right.class != .hl) return false;
        }
        if (left.class == .sy and right.class == .hl) return false;
        if (right.class == .in) return false;
        if (left.is_letter() and right.class == .nu) return false;
        if (left.class == .nu and right.is_letter()) return false;
        const is_left_sign = left.class == .pr or left.class == .po;
        const is_right_sign = right.class == .pr or right.class == .po;
        if (left.class == .pr and ideographs.contains(right.class)) return false;
        if (ideographs.contains(left.class) and right.class == .po) return false;
        if (is_left_sign and right.is_letter()) return false;
        if (left.is_letter() and is_right_sign) return false;
        if (breaks.is_number(left, right)) return false;
        return breaks.is_allowed_between_letters(left, right);
    }

    /// LB19 and LB19a. A quotation mark between two wide characters is the only one that does not
    /// hold on to them, because Chinese and Japanese have no spaces around it.
    fn is_quoted(breaks: *const LineBreaks, left: Unit, right: Unit) bool {
        if (right.class == .qu) {
            if (!right.initial_quote) return true;
            if (!left.east_asian or !breaks.after.east_asian) return true;
        }
        if (left.class == .qu) {
            if (!left.final_quote) return true;
            if (!right.east_asian or !breaks.before.east_asian) return true;
        }
        return false;
    }

    /// LB25.
    fn is_number(breaks: *const LineBreaks, left: Unit, right: Unit) bool {
        const is_left_sign = left.class == .pr or left.class == .po;
        const is_right_sign = right.class == .pr or right.class == .po;
        if (is_right_sign and breaks.number != .outside) return true;
        if (is_left_sign and right.class == .op) {
            if (breaks.after.class == .nu) return true;
            return breaks.after.class == .is and breaks.after_next.class == .nu;
        }
        if (right.class != .nu) return false;
        if (is_left_sign or left.class == .hy or left.class == .is) return true;
        return breaks.number == .inside;
    }

    /// LB26 to LB31: syllables, letters, flags and emoji.
    fn is_allowed_between_letters(breaks: *const LineBreaks, left: Unit, right: Unit) bool {
        const is_syllable = switch (left.class) {
            .jl => switch (right.class) {
                .jl, .jv, .h2, .h3 => true,
                else => false,
            },
            .jv, .h2 => right.class == .jv or right.class == .jt,
            .jt, .h3 => right.class == .jt,
            else => false,
        };
        if (is_syllable) return false;
        if (hangul.contains(left.class) and right.class == .po) return false;
        if (left.class == .pr and hangul.contains(right.class)) return false;
        if (left.is_letter() and right.is_letter()) return false;

        if (left.class == .ap and right.is_aksara()) return false;
        if (left.is_aksara()) {
            if (right.class == .vf or right.class == .vi) return false;
            if (right.is_aksara() and breaks.after.class == .vf) return false;
        }
        if (left.class == .vi and breaks.before.is_aksara()) {
            if (right.class == .ak or right.dotted_circle) return false;
        }

        if (left.class == .is and right.is_letter()) return false;
        const left_is_text = left.is_letter() or left.class == .nu;
        const right_is_text = right.is_letter() or right.class == .nu;
        if (left_is_text and right.class == .op and !right.east_asian) return false;
        if (left.class == .cp and !left.east_asian and right_is_text) return false;
        if (right.class == .ri and breaks.flag_is_open) return false;
        const is_emoji = left.class == .eb or left.pictograph_reserved;
        return !(is_emoji and right.class == .em);
    }
};

fn expect_breaks(expected: []const LineBreak, bytes: []const u8) !void {
    var breaks: LineBreaks = .init(bytes);
    for (expected) |each| try std.testing.expectEqual(each, breaks.next());
    try std.testing.expectEqual(null, breaks.next());
    try std.testing.expectEqual(null, breaks.next());
}

test "line_break: an empty text has no lines, and any other has one" {
    try expect_breaks(&.{}, "");
    try expect_breaks(&.{.{ .offset = 1, .mandatory = true }}, "a");
    try expect_breaks(&.{.{ .offset = 1, .mandatory = true }}, "\xff");
}

test "line_break: which ones are mandatory" {
    try expect_breaks(&.{
        .{ .offset = 3, .mandatory = false },
        .{ .offset = 7, .mandatory = true },
        .{ .offset = 8, .mandatory = true },
        .{ .offset = 9, .mandatory = true },
    }, "to be\r\n\nx");
}

test "line_break: a mark with nothing under it is a letter and not a wide character" {
    // This one is wide. Next to a wide character, the quotation mark would let the line end.
    try expect_breaks(&.{.{ .offset = 9, .mandatory = true }}, "\u{302f}“漢");
}
