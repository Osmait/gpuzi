//! Characters for the simulated system `text`, with what the files of Unicode 18 say about each.
//!
//! It is written here again, apart from the tables of `src/text`, so that a wrong table or a wrong
//! way to look something up is noticed too. There is at least one character for each class that a
//! rule of UAX #9, #14 or #29 mentions.

const std = @import("std");

// zig fmt: off
const Bidi = enum {
    l, r, al, en, es, et, an, cs, nsm, bn, b, s, ws, on,
    lre, lro, rle, rlo, pdf, lri, rli, fsi, pdi,
};
/// After rule LB1 of UAX #14.
const Line = enum {
    ak, al, ap, as, b2, ba, bb, bk, cb, cl, cm, cp, cr, eb, em, ex, gl, h2, h3, hh, hl, hy, id, in,
    is, jl, jt, jv, lf, nl, ns, nu, op, po, pr, qu, ri, sp, sy, vf, vi, wj, zw, zwj,
};
const Grapheme = enum {
    other, cr, lf, control, extend, zwj, regional_indicator, prepend, spacing_mark,
    l, v, t, lv, lvt,
};
const Word = enum {
    other, cr, lf, newline, extend, zwj, regional_indicator, format, katakana, hebrew_letter,
    a_letter, single_quote, double_quote, mid_num_let, mid_letter, mid_num, numeric,
    extend_num_let, space,
};
/// In alphabetical order.
const script_names = [_][]const u8{
    "Arab", "Bali", "Batk", "Beng", "Bopo", "Brah", "Cakm", "Cher", "Copt", "Cyrl", "Deva",
    "Diak", "Dogr", "Gara", "Gong", "Gonm", "Gran", "Grek", "Gujr", "Guru", "Hang", "Hani",
    "Hebr", "Hira", "Kana", "Kawi", "Knda", "Latn", "Mahj", "Mlym", "Mong", "Mymr", "Nand",
    "Nkoo", "Onao", "Orya", "Osge", "Perm", "Rohg", "Sind", "Sinh", "Sunu", "Sylo", "Syrc",
    "Takr", "Tale", "Taml", "Telu", "Thaa", "Thai", "Tibt", "Tirh", "Todr", "Yezi", "Yiii",
    "Zanb",
};
// zig fmt: on

/// One bit for each name of `script_names`.
pub const Scripts = u64;
pub const any_script: Scripts = std.math.maxInt(Scripts);

/// The four letters of the first one. They are not for text that could be in any script.
pub fn name_of(scripts: Scripts) []const u8 {
    return script_names[@ctz(scripts)];
}

pub const Letter = struct {
    bytes: [4]u8,
    size: u32,
    code: u21,
    bidi: Bidi,
    line: Line,
    grapheme: Grapheme,
    word: Word,
    scripts: Scripts,
    /// The Script property, when it is a script. It is one of `scripts`.
    own_script: ?Scripts,
    /// East_Asian_Width is F, W or H.
    wide: bool,
    quote: Quote,
    mark: bool,
    conjunct: Conjunct,
    pictograph: Pictograph,
    emoji: Emoji,
    modifier: Modifier,
    bracket: i8,

    const Quote = enum { none, opens, closes };
    const Conjunct = enum { none, consonant, extend, linker };
    /// Extended_Pictographic. The reserved ones have no character yet.
    const Pictograph = enum { none, assigned, reserved };
    /// How it looks when nothing else is said.
    const Emoji = enum { none, text, color };
    const Modifier = enum { none, accepts, follows };

    const Options = struct {
        /// Empty for what belongs to no script, although only some use it.
        own_script: ?[]const u8 = null,
        wide: bool = false,
        quote: Quote = .none,
        mark: bool = false,
        conjunct: Conjunct = .none,
        pictograph: Pictograph = .none,
        emoji: Emoji = .none,
        modifier: Modifier = .none,
        /// Both of a pair have the same number, and the one that closes has it negative.
        bracket: i8 = 0,
    };

    fn of(
        code: u21,
        bidi: Bidi,
        line: Line,
        grapheme: Grapheme,
        word: Word,
        comptime scripts: []const u8,
        options: Options,
    ) Letter {
        @setEvalBranchQuota(100_000);
        const is_any = std.mem.eql(u8, scripts, "any");
        const own = options.own_script orelse if (is_any) "" else scripts;
        var bytes: [4]u8 = @splat(0);
        return .{
            .size = std.unicode.utf8Encode(code, &bytes) catch unreachable,
            .bytes = bytes,
            .code = code,
            .bidi = bidi,
            .line = line,
            .grapheme = grapheme,
            .word = word,
            .scripts = if (is_any) any_script else mask_of(scripts),
            .own_script = if (own.len == 0) null else mask_of(own),
            .wide = options.wide,
            .quote = options.quote,
            .mark = options.mark,
            .conjunct = options.conjunct,
            .pictograph = options.pictograph,
            .emoji = options.emoji,
            .modifier = options.modifier,
            .bracket = options.bracket,
        };
    }

    /// Bytes that are not UTF-8 and count as one U+FFFD.
    fn wrong(bytes: [4]u8, size: u32) Letter {
        var letter: Letter = .of(0xfffd, .on, .al, .other, .other, "any", .{});
        letter.bytes = bytes;
        letter.size = size;
        return letter;
    }

    fn mask_of(comptime scripts: []const u8) Scripts {
        var mask: Scripts = 0;
        var names = std.mem.tokenizeScalar(u8, scripts, ' ');
        while (names.next()) |name| {
            for (script_names, 0..) |other, index| {
                if (std.mem.eql(u8, name, other)) mask |= @as(Scripts, 1) << index;
            }
        }
        if (mask == 0) @compileError("no script is called " ++ scripts);
        return mask;
    }
};

const dandas = "Beng Deva Dogr Gong Gonm Gran Gujr Guru Knda Mahj Mlym Nand Onao Orya Sind Sinh " ++
    "Sylo Takr Taml Telu Tirh";

pub const letters = [_]Letter{
    .wrong(.{ 0xff, 0, 0, 0 }, 1),
    .wrong(.{ 0xe2, 0x82, 0, 0 }, 2),
    .wrong(.{ 0xf0, 0x9f, 0x98, 0 }, 3),
    .of(0x9, .s, .ba, .control, .other, "any", .{}),
    .of(0xa, .b, .lf, .lf, .lf, "any", .{}),
    .of(0xb, .s, .bk, .control, .newline, "any", .{}),
    .of(0xc, .ws, .bk, .control, .newline, "any", .{}),
    .of(0xd, .b, .cr, .cr, .cr, "any", .{}),
    .of(0x20, .ws, .sp, .other, .space, "any", .{}),
    .of(0x21, .on, .ex, .other, .other, "any", .{}),
    .of(0x22, .on, .qu, .other, .double_quote, "any", .{}),
    .of(0x23, .et, .al, .other, .other, "any", .{ .emoji = .text }),
    .of(0x24, .et, .pr, .other, .other, "any", .{}),
    .of(0x25, .et, .po, .other, .other, "any", .{}),
    .of(0x27, .on, .qu, .other, .single_quote, "any", .{}),
    .of(0x28, .on, .op, .other, .other, "any", .{ .bracket = 1 }),
    .of(0x29, .on, .cp, .other, .other, "any", .{ .bracket = -1 }),
    .of(0x2b, .es, .pr, .other, .other, "any", .{}),
    .of(0x2c, .cs, .is, .other, .mid_num, "any", .{}),
    .of(0x2d, .es, .hy, .other, .other, "any", .{}),
    .of(0x2e, .cs, .is, .other, .mid_num_let, "any", .{}),
    .of(0x2f, .cs, .sy, .other, .other, "any", .{}),
    .of(0x30, .en, .nu, .other, .numeric, "any", .{ .emoji = .text }),
    .of(0x3a, .cs, .is, .other, .mid_letter, "any", .{}),
    .of(0x5b, .on, .op, .other, .other, "any", .{ .bracket = 2 }),
    .of(0x5d, .on, .cp, .other, .other, "any", .{ .bracket = -2 }),
    .of(0x5f, .on, .al, .other, .extend_num_let, "any", .{}),
    .of(0x61, .l, .al, .other, .a_letter, "Latn", .{}),
    .of(0x7d, .on, .cl, .other, .other, "any", .{ .bracket = -5 }),
    .of(0x85, .b, .nl, .control, .newline, "any", .{}),
    .of(0xa0, .cs, .gl, .other, .other, "any", .{}),
    .of(0xad, .bn, .hh, .control, .format, "any", .{}),
    .of(0xb4, .on, .bb, .other, .other, "any", .{}),
    .of(0x300, .nsm, .cm, .extend, .extend, "Cher Copt Cyrl Grek Latn Perm Sunu Tale", .{
        .own_script = "",
        .mark = true,
        .conjunct = .extend,
    }),
    .of(0x301, .nsm, .cm, .extend, .extend, "Cher Cyrl Grek Latn Osge Sunu Tale Todr", .{
        .own_script = "",
        .mark = true,
        .conjunct = .extend,
    }),
    .of(0x3b1, .l, .al, .other, .a_letter, "Grek", .{}),
    .of(0x430, .l, .al, .other, .a_letter, "Cyrl", .{}),
    .of(0x5bc, .nsm, .cm, .extend, .extend, "Hebr", .{ .mark = true, .conjunct = .extend }),
    .of(0x5d0, .r, .hl, .other, .hebrew_letter, "Hebr", .{}),
    .of(0x600, .an, .nu, .prepend, .numeric, "Arab", .{}),
    .of(0x60c, .cs, .is, .other, .mid_num, "Arab Gara Nkoo Rohg Syrc Thaa Yezi", .{
        .own_script = "",
    }),
    .of(0x627, .al, .al, .other, .a_letter, "Arab", .{}),
    .of(0x661, .an, .nu, .other, .numeric, "Arab Thaa Yezi", .{ .own_script = "Arab" }),
    .of(0x903, .l, .cm, .spacing_mark, .extend, "Deva", .{ .mark = true }),
    .of(0x915, .l, .al, .other, .a_letter, "Deva", .{ .conjunct = .consonant }),
    .of(0x94d, .nsm, .cm, .extend, .extend, "Deva", .{ .mark = true, .conjunct = .linker }),
    .of(0x964, .l, .ba, .other, .other, dandas, .{
        .own_script = "",
    }),
    .of(0xe01, .l, .al, .other, .other, "Thai", .{}),
    .of(0xe31, .nsm, .cm, .extend, .extend, "Thai", .{ .mark = true, .conjunct = .extend }),
    // The first of its scripts is not its own.
    .of(0x1040, .l, .nu, .other, .numeric, "Cakm Mymr Tale", .{ .own_script = "Mymr" }),
    .of(0x1100, .l, .jl, .l, .a_letter, "Hang", .{ .wide = true }),
    .of(0x1161, .l, .jv, .v, .a_letter, "Hang", .{}),
    .of(0x11a8, .l, .jt, .t, .a_letter, "Hang", .{}),
    .of(0x1b05, .l, .ak, .other, .a_letter, "Bali", .{}),
    .of(0x1b44, .l, .vi, .extend, .extend, "Bali", .{ .mark = true, .conjunct = .linker }),
    .of(0x1bc0, .l, .as, .other, .a_letter, "Batk", .{}),
    .of(0x1bf2, .l, .vf, .extend, .extend, "Batk", .{ .mark = true, .conjunct = .extend }),
    .of(0x1cf5, .l, .al, .other, .a_letter, "Beng", .{ .own_script = "", .conjunct = .linker }),
    .of(0x200b, .bn, .zw, .control, .other, "any", .{}),
    .of(0x200c, .bn, .cm, .extend, .extend, "any", .{}),
    .of(0x200d, .bn, .zwj, .zwj, .zwj, "any", .{ .conjunct = .extend }),
    .of(0x200e, .l, .cm, .control, .format, "any", .{}),
    .of(0x200f, .r, .cm, .control, .format, "any", .{}),
    .of(0x2010, .on, .hh, .other, .other, "any", .{}),
    .of(0x2013, .on, .ba, .other, .other, "any", .{}),
    .of(0x2014, .on, .b2, .other, .other, "any", .{}),
    .of(0x2019, .on, .qu, .other, .mid_num_let, "any", .{ .quote = .closes }),
    .of(0x201c, .on, .qu, .other, .other, "any", .{ .quote = .opens }),
    .of(0x201d, .on, .qu, .other, .other, "any", .{ .quote = .closes }),
    .of(0x2026, .on, .in, .other, .other, "any", .{}),
    .of(0x2028, .ws, .bk, .control, .newline, "any", .{}),
    .of(0x2029, .b, .bk, .control, .newline, "any", .{}),
    .of(0x202a, .lre, .cm, .control, .format, "any", .{}),
    .of(0x202b, .rle, .cm, .control, .format, "any", .{}),
    .of(0x202c, .pdf, .cm, .control, .format, "any", .{}),
    .of(0x202d, .lro, .cm, .control, .format, "any", .{}),
    .of(0x202e, .rlo, .cm, .control, .format, "any", .{}),
    .of(0x2060, .bn, .wj, .control, .format, "any", .{}),
    .of(0x2066, .lri, .cm, .control, .format, "any", .{}),
    .of(0x2067, .rli, .cm, .control, .format, "any", .{}),
    .of(0x2068, .fsi, .cm, .control, .format, "any", .{}),
    .of(0x2069, .pdi, .cm, .control, .format, "any", .{}),
    .of(0x20e3, .nsm, .cm, .extend, .extend, "any", .{ .mark = true, .conjunct = .extend }),
    .of(0x2329, .on, .op, .other, .other, "any", .{ .wide = true, .bracket = 3 }),
    .of(0x232a, .on, .cl, .other, .other, "any", .{ .wide = true, .bracket = -3 }),
    .of(0x25cc, .on, .al, .other, .other, "any", .{}),
    .of(0x261d, .on, .eb, .other, .other, "any", .{
        .pictograph = .assigned,
        .emoji = .text,
        .modifier = .accepts,
    }),
    .of(0x2642, .on, .al, .other, .other, "any", .{ .pictograph = .assigned, .emoji = .text }),
    .of(0x2764, .on, .id, .other, .other, "any", .{ .pictograph = .assigned, .emoji = .text }),
    .of(0x3008, .on, .op, .other, .other, "Bopo Hang Hani Hira Kana Mong Tibt Yiii", .{
        .own_script = "",
        .wide = true,
        .bracket = 3,
    }),
    .of(0x3009, .on, .cl, .other, .other, "Bopo Hang Hani Hira Kana Mong Tibt Yiii", .{
        .own_script = "",
        .wide = true,
        .bracket = -3,
    }),
    .of(0x300c, .on, .op, .other, .other, "Bopo Hang Hani Hira Kana Yiii", .{
        .own_script = "",
        .wide = true,
        .bracket = 4,
    }),
    .of(0x300d, .on, .cl, .other, .other, "Bopo Hang Hani Hira Kana Yiii", .{
        .own_script = "",
        .wide = true,
        .bracket = -4,
    }),
    .of(0x302f, .l, .cm, .extend, .extend, "Hang", .{
        .wide = true,
        .mark = true,
        .conjunct = .extend,
    }),
    .of(0x3041, .l, .ns, .other, .other, "Hira", .{ .wide = true }),
    .of(0x30a2, .l, .id, .other, .katakana, "Kana", .{ .wide = true }),
    .of(0x30fc, .l, .ns, .other, .katakana, "Hira Kana", .{ .own_script = "", .wide = true }),
    .of(0x6f22, .l, .id, .other, .other, "Hani", .{ .wide = true }),
    .of(0xac00, .l, .h2, .lv, .a_letter, "Hang", .{ .wide = true }),
    .of(0xac01, .l, .h3, .lvt, .a_letter, "Hang", .{ .wide = true }),
    .of(0xe000, .l, .al, .other, .other, "any", .{}),
    .of(0xfe0e, .nsm, .cm, .extend, .extend, "any", .{ .mark = true, .conjunct = .extend }),
    .of(0xfe0f, .nsm, .cm, .extend, .extend, "any", .{ .mark = true, .conjunct = .extend }),
    .of(0xfffc, .on, .cb, .other, .other, "any", .{}),
    .of(0xfffd, .on, .al, .other, .other, "any", .{}),
    .of(0x11003, .l, .ap, .other, .a_letter, "Brah", .{}),
    .of(0x1193f, .l, .ap, .prepend, .a_letter, "Diak", .{}),
    .of(0x11a3a, .l, .al, .other, .a_letter, "Zanb", .{ .conjunct = .linker }),
    .of(0x11f02, .l, .ap, .prepend, .a_letter, "Kawi", .{}),
    .of(0x1f1e6, .l, .ri, .regional_indicator, .regional_indicator, "any", .{ .emoji = .color }),
    .of(0x1f1fa, .l, .ri, .regional_indicator, .regional_indicator, "any", .{ .emoji = .color }),
    .of(0x1f3f4, .on, .id, .other, .other, "any", .{
        .wide = true,
        .pictograph = .assigned,
        .emoji = .color,
    }),
    .of(0x1f3fd, .on, .em, .extend, .extend, "any", .{
        .wide = true,
        .conjunct = .extend,
        .emoji = .color,
        .modifier = .follows,
    }),
    .of(0x1f44b, .on, .eb, .other, .other, "any", .{
        .wide = true,
        .pictograph = .assigned,
        .emoji = .color,
        .modifier = .accepts,
    }),
    .of(0x1f600, .on, .id, .other, .other, "any", .{
        .wide = true,
        .pictograph = .assigned,
        .emoji = .color,
    }),
    .of(0x1fffd, .l, .id, .other, .other, "any", .{ .pictograph = .reserved }),
    .of(0xe0067, .bn, .cm, .extend, .extend, "any", .{ .conjunct = .extend }),
    .of(0xe007f, .bn, .cm, .extend, .extend, "any", .{ .conjunct = .extend }),
};

/// Where the letter with this code is in the list.
pub fn index_of(comptime code: u21) u32 {
    return comptime for (letters, 0..) |letter, index| {
        if (letter.code == code and letter.bytes[0] != 0xff) break index;
    } else @compileError("this letter is not in the list");
}
