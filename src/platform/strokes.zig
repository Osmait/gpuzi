//! Which stroke a key is, by what it writes. It is decided here for every system, so `ctrl+c` works
//! in Russian in all of them (ADR 0020). What a key writes in a layout, each system says.

const std = @import("std");
const stdx = @import("stdx");

/// What a key writes alone, and with shift if it is held.
pub const Written = struct { alone: u21, shifted: u21 };

/// `latin` is what the same key writes in a layout with Latin letters. Null when the one in use has
/// them, as AZERTY and Dvorak do, and when there is no other.
pub fn stroke_of(own: Written, latin: ?Written, held: stdx.Modifiers) stdx.Stroke {
    const stroke, const code = stroke_in(own, held);
    const other, const other_code = stroke_in(latin orelse return stroke, held);
    return if (gives_way(code, other_code, held)) other else stroke;
}

/// Whether a key of a layout without Latin letters is called as in another one that has them.
pub fn gives_way(own: u32, latin: u32, held: stdx.Modifiers) bool {
    if (own >= 0x80) return true;
    const is_letter = latin < 0x80 and std.ascii.isAlphabetic(@intCast(latin));
    // A sign that everybody can write is its own. But ";" of Greek is where others have the "q",
    // and there `ctrl+q` is that one.
    const is_command = held.ctrl or held.alt or held.super;
    return is_command and is_letter and own >= 0x20;
}

fn stroke_in(written: Written, held: stdx.Modifiers) struct { stdx.Stroke, u21 } {
    const own = stdx.small_of(written.alone);
    // Which small letter these have depends on the language, and here the key says it.
    const is_turkish = (own == 'i' and written.shifted == 'İ') or
        (own == 'ı' and written.shifted == 'I');
    if (is_turkish or written.shifted == own or stdx.small_of(written.shifted) == own) {
        return .{ .{ .symbol = .of(own), .modifiers = held }, own };
    }
    // Shift was needed to write it, so it is not part of the shortcut: "ctrl++".
    var used = held;
    used.shift = false;
    return .{ .{ .symbol = .of(written.shifted), .modifiers = used }, written.shifted };
}

/// What a key writes that has the letter of the first keyboards, those of the United States, or
/// one of their signs. Null for one that is not there.
pub fn of_first_keyboard(sign: u8, with_shift: bool) ?Written {
    const small = std.ascii.toLower(sign);
    if (std.ascii.isLower(small)) return .{
        .alone = small,
        .shifted = if (with_shift) std.ascii.toUpper(small) else small,
    };
    const signs = "0123456789;=,-./`[\\]'";
    const above = ")!@#$%^&*(:+<_>?~{|}\"";
    const place = std.mem.findScalar(u8, signs, sign) orelse return null;
    return .{ .alone = sign, .shifted = if (with_shift) above[place] else sign };
}

const expect_equal = std.testing.expectEqual;
const ctrl: stdx.Modifiers = .{ .ctrl = true };
const ctrl_shift: stdx.Modifiers = .{ .ctrl = true, .shift = true };

test "strokes: a stroke has the letter without its capital, and shift only when it counts" {
    const parse = stdx.Stroke.parse;
    const own: Written = .{ .alone = 'ñ', .shifted = 'Ñ' };
    try expect_equal(try parse("ctrl+shift+ñ"), stroke_of(own, null, ctrl_shift));
    // Both letters of Turkish that look like an i, and one of Romanian.
    for ([_]Written{
        .{ .alone = 'i', .shifted = 'İ' },
        .{ .alone = 'ı', .shifted = 'I' },
        .{ .alone = 'ș', .shifted = 'Ș' },
    }, [_][]const u8{ "ctrl+shift+i", "ctrl+shift+ı", "ctrl+shift+ș" }) |written, text| {
        try expect_equal(try parse(text), stroke_of(written, null, ctrl_shift));
    }
    const plus: Written = .{ .alone = '=', .shifted = '+' };
    try expect_equal(try parse("ctrl++"), stroke_of(plus, null, ctrl_shift));
    // Without a layout with Latin letters it is what it writes.
    try expect_equal(try parse("ctrl+ж"), stroke_of(.{ .alone = 'ж', .shifted = 'ж' }, null, ctrl));
}

test "strokes: a layout without Latin letters has the shortcuts of one that has them" {
    const Case = struct { own: [2]u21, sign: u8, held: stdx.Modifiers, wanted: []const u8 };
    const cases = [_]Case{
        .{ .own = .{ 'с', 'с' }, .sign = 'c', .held = ctrl, .wanted = "ctrl+c" },
        .{ .own = .{ 'с', 'С' }, .sign = 'c', .held = ctrl_shift, .wanted = "ctrl+shift+c" },
        .{ .own = .{ 'с', 'с' }, .sign = 'c', .held = .{}, .wanted = "c" },
        .{ .own = .{ 'ж', 'ж' }, .sign = ';', .held = ctrl, .wanted = "ctrl+;" },
        .{ .own = .{ 'ж', 'Ж' }, .sign = ';', .held = ctrl_shift, .wanted = "ctrl+:" },
        // The number is of everybody, and what is above it is not.
        .{ .own = .{ '3', '3' }, .sign = '3', .held = ctrl, .wanted = "ctrl+3" },
        .{ .own = .{ '3', '№' }, .sign = '3', .held = ctrl_shift, .wanted = "ctrl+#" },
        // A sign that it has itself in another place.
        .{ .own = .{ '.', '.' }, .sign = '/', .held = ctrl, .wanted = "ctrl+." },
        // The "q" of Greek, and the "w" of Hebrew.
        .{ .own = .{ ';', ';' }, .sign = 'q', .held = ctrl, .wanted = "ctrl+q" },
        .{ .own = .{ ';', ':' }, .sign = 'q', .held = ctrl_shift, .wanted = "ctrl+shift+q" },
        .{ .own = .{ ';', ';' }, .sign = 'q', .held = .{}, .wanted = ";" },
        .{ .own = .{ '\'', '\'' }, .sign = 'w', .held = ctrl, .wanted = "ctrl+w" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.wanted});
        const own: Written = .{ .alone = case.own[0], .shifted = case.own[1] };
        const latin = of_first_keyboard(case.sign, case.held.shift).?;
        const wanted = try stdx.Stroke.parse(case.wanted);
        try expect_equal(wanted, stroke_of(own, latin, case.held));
    }
}
