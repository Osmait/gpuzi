//! One key with what is held at the same time, as a person would write it: "ctrl+shift+p".

const std = @import("std");
const builtin = @import("builtin");

/// What a key means with the layout of the keyboard, numbered as X11 and Wayland do. A character
/// of Latin-1 is its own number, and any other is its code with a one above it.
pub const Symbol = enum(u32) {
    backspace = 0xff08,
    tab = 0xff09,
    enter = 0xff0d,
    escape = 0xff1b,
    home = 0xff50,
    left = 0xff51,
    up = 0xff52,
    right = 0xff53,
    down = 0xff54,
    page_up = 0xff55,
    page_down = 0xff56,
    end = 0xff57,
    insert = 0xff63,
    menu = 0xff67,
    f1 = 0xffbe,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    delete = 0xffff,
    _,

    pub fn of(code: u21) Symbol {
        const number: u32 = code;
        const is_latin = (code >= 0x20 and code < 0x7f) or (code >= 0xa0 and code < 0x100);
        return @fromBackingInt(if (is_latin) number else number | 1 << 24);
    }
};

pub const Modifiers = packed struct(u8) {
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    /// The key of Windows, and command on macOS.
    super: bool = false,
    _: u4 = 0,

    /// What "primary" says in a shortcut: the key that most shortcuts of a system use.
    pub const primary = primary_of(builtin.os.tag);

    fn primary_of(system: std.Target.Os.Tag) []const u8 {
        return if (system.isDarwin()) "super" else "ctrl";
    }

    fn with(modifiers: Modifiers, said: []const u8) Stroke.ParseError!Modifiers {
        var result = modifiers;
        const name = if (std.ascii.eqlIgnoreCase(said, "primary")) primary else said;
        inline for (.{ "ctrl", "shift", "alt", "super" }) |known| {
            if (std.ascii.eqlIgnoreCase(name, known)) {
                if (@field(modifiers, known)) return error.RepeatedModifier;
                @field(result, known) = true;
                return result;
            }
        }
        return error.UnknownKey;
    }
};

pub const Stroke = struct {
    /// Never a capital letter: `shift` says that.
    symbol: Symbol,
    modifiers: Modifiers = .{},

    pub const ParseError = error{ NoKey, UnknownKey, RepeatedModifier };

    /// Modifiers in any order, and then one key. Capital letters are the same as small ones.
    pub fn parse(text: []const u8) ParseError!Stroke {
        var rest = text;
        var modifiers: Modifiers = .{};
        // The plus is also a key, so it only separates after something: "ctrl++".
        while (std.mem.indexOfScalarPos(u8, rest, @min(1, rest.len), '+')) |end| {
            modifiers = try modifiers.with(rest[0..end]);
            rest = rest[end + 1 ..];
        }
        return .{ .symbol = try symbol_of(rest), .modifiers = modifiers };
    }

    /// What `write` needs at most.
    pub const text_max = "ctrl+shift+alt+super+".len + 16;

    /// As `parse` reads it, to show it to the person or to keep it in a file. Null for a key that
    /// has no name, such as one of a keyboard with music.
    pub fn write(stroke: Stroke, room: *[text_max]u8) ?[]const u8 {
        var text: std.Io.Writer = .fixed(room);
        inline for (.{ "ctrl", "shift", "alt", "super" }) |known| {
            if (@field(stroke.modifiers, known)) text.writeAll(known ++ "+") catch unreachable;
        }
        if (std.enums.tagName(Symbol, stroke.symbol)) |known| {
            text.writeAll(known) catch unreachable;
            return text.buffered();
        }
        const number = @backingInt(stroke.symbol);
        const code = if (number < 0x100) number else number ^ 1 << 24;
        if (code < ' ' or code > std.math.maxInt(u21)) return null;
        if (code == ' ') {
            text.writeAll("space") catch unreachable;
            return text.buffered();
        }
        var letter: [4]u8 = undefined;
        const size = std.unicode.utf8Encode(@intCast(code), &letter) catch return null;
        text.writeAll(letter[0..size]) catch unreachable;
        return text.buffered();
    }

    /// The part that is not a modifier, for a message about it.
    pub fn key_name(text: []const u8) []const u8 {
        var rest = text;
        while (std.mem.indexOfScalarPos(u8, rest, @min(1, rest.len), '+')) |end| {
            rest = rest[end + 1 ..];
        }
        return rest;
    }

    fn symbol_of(name: []const u8) ParseError!Symbol {
        if (name.len == 0) return error.NoKey;
        inline for (@typeInfo(Symbol).@"enum".field_names) |known| {
            if (std.ascii.eqlIgnoreCase(name, known)) return @field(Symbol, known);
        }
        if (std.ascii.eqlIgnoreCase(name, "space")) return .of(' ');
        const size = std.unicode.utf8ByteSequenceLength(name[0]) catch return error.UnknownKey;
        if (size != name.len) return error.UnknownKey;
        const code = std.unicode.utf8Decode(name) catch return error.UnknownKey;
        if (code <= ' ') return error.UnknownKey;
        return .of(small_of(code));
    }
};

/// The small letter of a capital one, or the same. Of Latin, Greek, Cyrillic, Armenian, Adlam and
/// Osage, which are the alphabets with capitals that keyboards have. Not of the I with a dot,
/// whose small one is another in Turkish.
pub fn small_of(code: u21) u21 {
    return switch (code) {
        'A'...'Z', 0xc0...0xd6, 0xd8...0xde => code + 0x20,
        0x391...0x3a1, 0x3a3...0x3ab, 0x410...0x42f => code + 0x20,
        0x400...0x40f => code + 0x50,
        0x531...0x556 => code + 0x30,
        // Those of Greek with an accent.
        0x386 => 0x3ac,
        0x388...0x38a => code + 0x25,
        0x38c => 0x3cc,
        0x38e...0x38f => code + 0x3f,
        // Pairs, where the capital one is even.
        0x100...0x12f, 0x132...0x137, 0x14a...0x177, 0x48a...0x4bf, 0x4d0...0x52f => code | 1,
        // And where it is odd.
        0x139...0x148, 0x179...0x17e, 0x4c1...0x4ce => code + code % 2,
        0x178 => 0xff,
        // Of Vietnamese, Romanian, Sami and languages of Africa.
        0x1a0...0x1a5, 0x1de...0x1ef, 0x1f8...0x21f, 0x222...0x233, 0x246...0x24f => code | 1,
        0x1e00...0x1e95, 0x1ea0...0x1eff => code | 1,
        0x1af...0x1b0, 0x1b3...0x1b6, 0x1cd...0x1dc => code + code % 2,
        0x182...0x185, 0x198...0x199, 0x1ac...0x1ad, 0x1b8...0x1b9, 0x1bc...0x1bd => code | 1,
        0x187...0x188, 0x18b...0x18c, 0x191...0x192, 0x1a7...0x1a8 => code + code % 2,
        // Whose small one is among the letters of phonetics.
        0x181 => 0x253,
        0x186 => 0x254,
        0x189...0x18a => code + 0xcd,
        0x18e => 0x1dd,
        0x18f => 0x259,
        0x190 => 0x25b,
        0x193 => 0x260,
        0x194 => 0x263,
        0x196 => 0x269,
        0x197 => 0x268,
        0x19c => 0x26f,
        0x19d => 0x272,
        0x19f => 0x275,
        0x1a6 => 0x280,
        0x1a9 => 0x283,
        0x1ae => 0x288,
        0x1b1...0x1b2 => code + 0xd9,
        0x1b7 => 0x292,
        0x241 => 0x242,
        0x243 => 0x180,
        0x244 => 0x289,
        0x245 => 0x28c,
        0x1e900...0x1e921 => code + 0x22,
        0x104b0...0x104d3 => code + 0x28,
        else => code,
    };
}

fn expect_stroke(expected: Stroke, text: []const u8) !void {
    try std.testing.expectEqual(expected, try Stroke.parse(text));
}

test "stroke: modifiers in any order, and then one key" {
    const both: Modifiers = .{ .ctrl = true, .shift = true };
    try expect_stroke(.{ .symbol = .of('p'), .modifiers = both }, "ctrl+shift+p");
    try expect_stroke(.{ .symbol = .of('p'), .modifiers = both }, "Shift+Ctrl+P");
    try expect_stroke(.{ .symbol = .page_up }, "page_up");
    try expect_stroke(.{ .symbol = .f12, .modifiers = .{ .alt = true } }, "alt+f12");
    try expect_stroke(.{ .symbol = .of(' '), .modifiers = .{ .super = true } }, "super+space");
    try expect_stroke(.{ .symbol = .of('+') }, "+");
    try expect_stroke(.{ .symbol = .of('+'), .modifiers = .{ .ctrl = true } }, "ctrl++");
    try expect_stroke(.{ .symbol = .of('-'), .modifiers = .{ .ctrl = true } }, "ctrl+-");
    try expect_stroke(.{ .symbol = .of('ñ'), .modifiers = .{ .ctrl = true } }, "ctrl+ñ");
}

test "stroke: a capital letter of any alphabet with them is the small one" {
    const ctrl: Modifiers = .{ .ctrl = true };
    for ([_][2][]const u8{
        .{ "ctrl+Ñ", "ñ" },
        .{ "ctrl+Я", "я" },
        .{ "ctrl+Ё", "ё" },
        .{ "ctrl+Ω", "ω" },
        .{ "ctrl+Ç", "ç" },
        .{ "ctrl+Ł", "ł" },
        .{ "ctrl+Ž", "ž" },
        .{ "ctrl+Ğ", "ğ" },
        .{ "ctrl+Ÿ", "ÿ" },
        .{ "ctrl+Ś", "ś" },
        .{ "ctrl+Ґ", "ґ" },
        .{ "ctrl+Ա", "ա" },
        .{ "ctrl+Ά", "ά" },
        .{ "ctrl+Ό", "ό" },
        .{ "ctrl+Ώ", "ώ" },
        .{ "ctrl+Ў", "ў" },
        // These have no other one.
        .{ "ctrl+×", "×" },
        .{ "ctrl+ß", "ß" },
        .{ "ctrl+中", "中" },
        .{ "ctrl+ĸ", "ĸ" },
    }) |pair| {
        const small = try std.unicode.utf8Decode(pair[1]);
        try expect_stroke(.{ .symbol = .of(small), .modifiers = ctrl }, pair[0]);
        var room: [16]u8 = undefined;
        const again = try std.fmt.bufPrint(&room, "ctrl+{s}", .{pair[1]});
        try expect_stroke(.{ .symbol = .of(small), .modifiers = ctrl }, again);
    }
}

test "stroke: the first and the last letter of each alphabet, as Unicode pairs them" {
    const capitals =
        "AZÀÖØÞĀĮĲĶĹŇŊŶŸŹŽƁƂƄƆƇƉƊƋƎ" ++
        "ƏƐƑƓƔƖƗƘƜƝƟƠƤƦƧƩƬƮƯƱƲƳƵƷƸƼ" ++
        "ǍǛǞǮǸȞȢȲɁɃɄɅɆɎΆΈΊΌΎΏΑΡΣΫЀЏ" ++
        "АЯҊҾӁӍӐԮԱՖḀẔẠỾ𐒰𐓓𞤀𞤡";
    const smalls =
        "azàöøþāįĳķĺňŋŷÿźžɓƃƅɔƈɖɗƌǝ" ++
        "əɛƒɠɣɩɨƙɯɲɵơƥʀƨʃƭʈưʊʋƴƶʒƹƽ" ++
        "ǎǜǟǯǹȟȣȳɂƀʉʌɇɏάέίόύώαρσϋѐџ" ++
        "аяҋҿӂӎӑԯաֆḁẕạỿ𐓘𐓻𞤢𞥃";
    var small: std.unicode.Utf8Iterator = .{ .bytes = smalls, .i = 0 };
    var capital: std.unicode.Utf8Iterator = .{ .bytes = capitals, .i = 0 };
    while (capital.nextCodepoint()) |code| {
        errdefer std.debug.print("{x}\n", .{code});
        const expected = small.nextCodepoint().?;
        try std.testing.expectEqual(expected, small_of(code));
        try std.testing.expectEqual(expected, small_of(expected));
    }
    try std.testing.expectEqual(null, small.nextCodepoint());
}

test "stroke: primary is the key that most shortcuts of the system use" {
    try std.testing.expectEqualStrings("ctrl", Modifiers.primary_of(.linux));
    try std.testing.expectEqualStrings("ctrl", Modifiers.primary_of(.windows));
    try std.testing.expectEqualStrings("super", Modifiers.primary_of(.macos));
    const usual = try Stroke.parse(Modifiers.primary ++ "+shift+s");
    try std.testing.expectEqual(usual, try Stroke.parse("Primary+shift+s"));
    const twice = Stroke.parse("primary+" ++ Modifiers.primary ++ "+s");
    try std.testing.expectError(error.RepeatedModifier, twice);
}

test "stroke: it is written as it is read" {
    var room: [Stroke.text_max]u8 = undefined;
    for ([_][]const u8{
        "ctrl+shift+alt+super+page_down", "a", "ctrl++", "space",
        "shift+ñ",
        "ctrl+中",
        "f12",
    }) |text| {
        const stroke: Stroke = try .parse(text);
        try std.testing.expectEqualStrings(text, stroke.write(&room).?);
    }
    // The key that makes the sound louder.
    const loud: Stroke = .{ .symbol = @fromBackingInt(@as(u32, 0x1008ff13)) };
    try std.testing.expectEqual(null, loud.write(&room));
}

test "stroke: what is not one is an error that says why" {
    for ([_][]const u8{ "", "ctrl+" }) |text| {
        try std.testing.expectError(error.NoKey, Stroke.parse(text));
    }
    for ([_][]const u8{ "entr", "ctrl+qq", "hyper+a", "a+b", "\xff", " ", "\n" }) |text| {
        try std.testing.expectError(error.UnknownKey, Stroke.parse(text));
    }
    try std.testing.expectError(error.RepeatedModifier, Stroke.parse("ctrl+ctrl+a"));
    try std.testing.expectEqualStrings("entr", Stroke.key_name("ctrl+entr"));
    try std.testing.expectEqualStrings("+", Stroke.key_name("ctrl++"));
}

test "stroke: a letter has the number that the keyboard gives it" {
    try std.testing.expectEqual(0x61, @backingInt(Symbol.of('a')));
    try std.testing.expectEqual(0xf1, @backingInt(Symbol.of('ñ')));
    try std.testing.expectEqual(0x1000436, @backingInt(Symbol.of('ж')));
}
