//! What a key of Windows means: its place on the keyboard, the stroke that a shortcut compares and
//! the text that it writes. Nothing here calls the system, so all of it is tested with numbers.

const std = @import("std");
const stdx = @import("stdx");
const Key = @import("../input.zig").Key;
const strokes = @import("../strokes.zig");

/// What the long number of a message of a key says.
pub const Place = packed struct(u32) {
    repeated: u16,
    scan: u8,
    is_extended: bool,
    _: u4,
    has_alt: bool,
    was_down: bool,
    is_up: bool,
};

/// The keyboards of the first computers gave these numbers, and Linux kept them. Those that came
/// later have the same ones with a mark, and Linux gave them others.
pub fn key_of(place: Place) ?Key {
    const scan = place.scan;
    if (!place.is_extended) {
        const pause = 0x45;
        if (scan == pause) return @fromBackingInt(119);
        const known = (scan >= 1 and scan <= 0x53) or (scan >= 0x56 and scan <= 0x58);
        return if (known) @fromBackingInt(scan) else null;
    }
    const pairs = [_][2]u8{
        .{ 0x1c, 96 },  .{ 0x1d, 97 },  .{ 0x35, 98 },  .{ 0x37, 99 },  .{ 0x38, 100 },
        .{ 0x45, 69 },  .{ 0x47, 102 }, .{ 0x48, 103 }, .{ 0x49, 104 }, .{ 0x4b, 105 },
        .{ 0x4d, 106 }, .{ 0x4f, 107 }, .{ 0x50, 108 }, .{ 0x51, 109 }, .{ 0x52, 110 },
        .{ 0x53, 111 }, .{ 0x5b, 125 }, .{ 0x5c, 126 }, .{ 0x5d, 127 }, .{ 0x20, 113 },
        .{ 0x2e, 114 }, .{ 0x30, 115 },
    };
    for (pairs) |pair| if (pair[0] == scan) return @fromBackingInt(pair[1]);
    return null;
}

/// The keys that no layout changes, by what Windows calls them.
fn named(virtual: usize) ?stdx.Symbol {
    return switch (virtual) {
        0x08 => .backspace,
        0x09 => .tab,
        0x0d => .enter,
        0x1b => .escape,
        0x21 => .page_up,
        0x22 => .page_down,
        0x23 => .end,
        0x24 => .home,
        0x25 => .left,
        0x26 => .up,
        0x27 => .right,
        0x28 => .down,
        0x2d => .insert,
        0x2e => .delete,
        0x5d => .menu,
        0x70...0x7b => {
            const first = @backingInt(stdx.Symbol.f1);
            return @fromBackingInt(first + @as(u32, @intCast(virtual - 0x70)));
        },
        else => null,
    };
}

/// The names that Windows gives to the keys with letters, in every layout.
pub const letter_first = 'A';
pub const letter_count = 26;

/// Whether a layout has Latin letters, by what these keys write alone.
pub fn has_latin(codes: *const [letter_count]?u21) bool {
    for (codes) |code| {
        const own = code orelse continue;
        if (own < 0x80 and std.ascii.isAlphabetic(@intCast(own))) return true;
    }
    return false;
}

/// `alone` is what the key writes with nothing held, and `shifted` with shift if it is held. Null
/// for a dead key that is pressed alone, and for a key without a name.
pub fn stroke_of(
    virtual: usize,
    alone: ?u21,
    shifted: ?u21,
    held: stdx.Modifiers,
    layout_has_latin: bool,
) ?stdx.Stroke {
    if (named(virtual)) |symbol| return .{ .symbol = symbol, .modifiers = held };
    const latin = if (layout_has_latin) null else latin_of(virtual, held.shift);
    const own = alone orelse {
        // In a shortcut it has the name of the key, whatever it writes: several letters, or none.
        if (!held.ctrl and !held.alt and !held.super) return null;
        return strokes.stroke_of(latin orelse return null, null, held);
    };
    if (is_control(own)) return null;
    const written: strokes.Written = .{ .alone = own, .shifted = shifted orelse own };
    return strokes.stroke_of(written, latin, held);
}

/// The name that Windows gives to a key is the one that it has in a layout of Latin letters, also
/// in Russian, and every program copies with the one that is called "C".
fn latin_of(virtual: usize, with_shift: bool) ?strokes.Written {
    const sign: u8 = switch (virtual) {
        '0'...'9', 'A'...'Z' => @intCast(virtual),
        0xba => ';',
        0xbb => '=',
        0xbc => ',',
        0xbd => '-',
        0xbe => '.',
        0xbf => '/',
        0xc0 => '`',
        0xdb => '[',
        0xdc => '\\',
        0xdd => ']',
        0xde => '\'',
        else => return null,
    };
    return strokes.of_first_keyboard(sign, with_shift);
}

/// A key with ctrl gives one of these, and it writes nothing.
pub fn is_control(code: u21) bool {
    return code < 0x20 or (code >= 0x7f and code < 0xa0);
}

/// The letters of what Windows gives, which comes in halves when they are far away in Unicode.
pub const Letters = struct {
    first_half: ?u16 = null,
    bytes: [64]u8 = undefined,
    size: u8 = 0,

    /// Control characters are left out, and also half of a letter whose other half does not come.
    pub fn add(letters: *Letters, unit: u16) void {
        const first = letters.first_half;
        letters.first_half = null;
        if (std.unicode.utf16IsHighSurrogate(unit)) {
            letters.first_half = unit;
            return;
        }
        const code: u21 = if (std.unicode.utf16IsLowSurrogate(unit))
            std.unicode.utf16DecodeSurrogatePair(&.{ first orelse return, unit }) catch return
        else
            unit;
        if (is_control(code)) return;
        const room = letters.bytes[letters.size..];
        const wanted = std.unicode.utf8CodepointSequenceLength(code) catch return;
        if (wanted > room.len) return;
        letters.size += @intCast(std.unicode.utf8Encode(code, room) catch return);
    }

    pub fn slice(letters: *const Letters) []const u8 {
        return letters.bytes[0..letters.size];
    }
};

const expect_equal = std.testing.expectEqual;

test "windows keys: the places are the ones of Linux, and no two keys share one" {
    const enter: Place = @bitCast(@as(u32, 0x001c0001));
    try expect_equal(28, @backingInt(key_of(enter).?));
    var seen: std.StaticBitSet(256) = .empty;
    for (0..512) |number| {
        var place: Place = @bitCast(@as(u32, 1));
        place.scan = @intCast(number & 0xff);
        place.is_extended = number > 0xff;
        const key = key_of(place) orelse continue;
        try std.testing.expect(!seen.isSet(@backingInt(key)));
        seen.set(@backingInt(key));
    }
    // Shift, ctrl, alt and the arrow up.
    for ([_]usize{ 42, 54, 29, 97, 56, 100, 103 }) |key| try std.testing.expect(seen.isSet(key));
}

test "windows keys: a stroke has the letter without its capital, and shift only when it counts" {
    const ctrl: stdx.Modifiers = .{ .ctrl = true };
    const both: stdx.Modifiers = .{ .ctrl = true, .shift = true };
    const parse = stdx.Stroke.parse;
    try expect_equal(try parse("ctrl+s"), stroke_of('S', 's', null, ctrl, true).?);
    try expect_equal(try parse("ctrl+shift+ñ"), stroke_of(0xc0, 'ñ', 'Ñ', both, true).?);
    try expect_equal(try parse("ctrl++"), stroke_of(0xbb, '=', '+', both, true).?);
    try expect_equal(try parse("ctrl+f12"), stroke_of(0x7b, null, null, ctrl, false).?);
    for ([_]bool{ false, true }) |is_latin| {
        try expect_equal(null, stroke_of(0xde, null, null, .{}, is_latin));
        try expect_equal(null, stroke_of(0x10, null, null, .{ .shift = true }, is_latin));
    }
}

test "windows keys: in a layout without Latin letters a shortcut has the name of the key" {
    const ctrl: stdx.Modifiers = .{ .ctrl = true };
    const both: stdx.Modifiers = .{ .ctrl = true, .shift = true };
    const parse = stdx.Stroke.parse;
    try expect_equal(try parse("ctrl+c"), stroke_of('C', 'с', 'с', ctrl, false).?);
    try expect_equal(try parse("ctrl+shift+c"), stroke_of('C', 'с', 'С', both, false).?);
    try expect_equal(try parse("ctrl+["), stroke_of(0xdb, 'х', 'х', ctrl, false).?);
    // One that writes two letters, as in Arabic, or none, has no name of its own.
    try expect_equal(try parse("ctrl+b"), stroke_of('B', null, null, ctrl, false).?);
    try expect_equal(try parse("ctrl+shift+b"), stroke_of('B', null, null, both, false).?);
    try expect_equal(null, stroke_of('B', null, null, .{}, false));
    try expect_equal(null, stroke_of('B', null, null, ctrl, true));
    try expect_equal(try parse("ctrl+q"), stroke_of('Q', ';', ';', ctrl, false).?);
    // The keys that Windows has no name for keep what they write.
    try expect_equal(try parse("ctrl+ё"), stroke_of(0xe2, 'ё', 'ё', ctrl, false).?);
}

test "windows keys: which layouts have Latin letters" {
    var codes: [letter_count]?u21 = @splat(null);
    try std.testing.expect(!has_latin(&codes));
    var russian = (try std.unicode.Utf8View.init("фисвуапршолдьтщзйкыегмцчня")).iterator();
    for (&codes) |*code| code.* = russian.nextCodepoint().?;
    try std.testing.expect(!has_latin(&codes));
    // The signs of Greek and of Hebrew are no letters.
    codes['Q' - letter_first] = ';';
    try std.testing.expect(!has_latin(&codes));
    codes['Z' - letter_first] = 'z';
    try std.testing.expect(has_latin(&codes));
}

test "windows keys: letters in halves are joined, and what writes nothing is left out" {
    var letters: Letters = .{};
    for ([_]u16{ 'a', 0x13, 0xd83d, 0xde00, 0xde00, 0xd83d, 'ñ' }) |unit| letters.add(unit);
    try std.testing.expectEqualStrings("a😀ñ", letters.slice());
    var full: Letters = .{};
    for (0..100) |_| full.add(0x6f22);
    try expect_equal(63, full.size);
}
