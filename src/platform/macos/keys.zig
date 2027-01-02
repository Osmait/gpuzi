//! What a key of a Mac means: its place on the keyboard, the stroke that a shortcut compares and
//! the text that it writes. The system does the layouts; here its answers get the names of gpuzi.
//!
//! Nothing here calls the system, so all of it is tested with numbers.

const std = @import("std");
const stdx = @import("stdx");
const Key = @import("../input.zig").Key;
const KeyText = @import("../input.zig").KeyText;
const Pinch = @import("../input.zig").Pinch;
const Push = @import("../input.zig").Push;
const strokes = @import("../strokes.zig");
const assert = stdx.assert;

/// The bits of `NSEventModifierFlags`.
pub const Flags = packed struct(u64) {
    /// Which of the two keys with the same name it is. The headers of the system name them, and
    /// the documentation of AppKit does not.
    left_ctrl: bool = false,
    left_shift: bool = false,
    right_shift: bool = false,
    left_super: bool = false,
    right_super: bool = false,
    left_alt: bool = false,
    right_alt: bool = false,
    _: u6 = 0,
    right_ctrl: bool = false,
    __: u2 = 0,
    caps_lock: bool = false,
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    super: bool = false,
    ___: u43 = 0,

    pub fn held(flags: Flags) stdx.Modifiers {
        return .{
            .ctrl = flags.ctrl,
            .shift = flags.shift,
            .alt = flags.alt,
            .super = flags.super,
        };
    }
};

/// What an `NSEventPhase` says of a pinch. Null for a finger that is still, and for one that only
/// may begin it.
pub fn pinch_of(phase: usize) ?Pinch.What {
    return switch (phase) {
        1 << 0 => .begin,
        1 << 2 => .change,
        1 << 3 => .end,
        1 << 4 => .cancel,
        else => null,
    };
}

/// What an `NSEventPhase` of the wheel says of the fingers. Null while they only move.
pub fn slide_of(phase: usize) ?stdx.Slide {
    return switch (phase) {
        1 << 0 => .begin,
        1 << 3 => .lift,
        1 << 4 => .cancel,
        else => null,
    };
}

/// What the system calls the stage of a press. It may have more of them one day.
pub fn depth_of(stage: isize) Push.Depth {
    if (stage <= 0) return .none;
    return if (stage == 1) .click else .deep;
}

test "keys: how deep a press is" {
    const depths = [_]Push.Depth{ .none, .none, .click, .deep, .deep };
    for (depths, 0..) |depth, index| {
        try std.testing.expectEqual(depth, depth_of(@as(isize, @intCast(index)) - 1));
    }
}

test "keys: the phases of two fingers that slide" {
    for ([_]?stdx.Slide{ .begin, null, null, .lift, .cancel, null }, 0..) |expected, bit| {
        try std.testing.expectEqual(expected, slide_of(@as(usize, 1) << @intCast(bit)));
    }
    try std.testing.expectEqual(null, slide_of(0));
}

test "keys: the phases of a pinch" {
    for ([_]?Pinch.What{ .begin, null, .change, .end, .cancel, null }, 0..) |expected, bit| {
        try std.testing.expectEqual(expected, pinch_of(@as(usize, 1) << @intCast(bit)));
    }
    try std.testing.expectEqual(null, pinch_of(0));
}

comptime {
    assert(@as(u64, @bitCast(Flags{ .shift = true })) == 1 << 17);
    assert(@as(u64, @bitCast(Flags{ .super = true })) == 1 << 20);
    assert(@as(u64, @bitCast(Flags{ .right_ctrl = true })) == 0x2000);
}

const none = 0xffff;

/// The place of each key of a Mac, with the number that Linux gives to the same place. `Key` says
/// that its numbers are those, and the state of the input looks for shift by its number.
const places = table: {
    var all: [128]u16 = @splat(none);
    const letters_and_digits = [_]u16{
        30, 31, 32, 33, 35, 34, 44, 45, 46, 47, 86, 48, 16, 17, 18, 19, 21, 20, 2,  3,  4,  5,
        7,  6,  13, 10, 8,  12, 9,  11, 27, 24, 22, 26, 23, 25, 28, 38, 36, 40, 37, 39, 43, 51,
        53, 49, 50, 52, 15, 57, 41, 14,
    };
    for (letters_and_digits, 0..) |place, code| all[code] = place;
    const others = [_][2]u16{
        .{ 53, 1 },    .{ 54, 126 },  .{ 55, 125 },  .{ 56, 42 },   .{ 57, 58 },   .{ 58, 56 },
        .{ 59, 29 },   .{ 60, 54 },   .{ 61, 100 },  .{ 62, 97 },   .{ 63, 464 },  .{ 64, 187 },
        .{ 65, 83 },   .{ 67, 55 },   .{ 69, 78 },   .{ 71, 69 },   .{ 75, 98 },   .{ 76, 96 },
        .{ 78, 74 },   .{ 79, 188 },  .{ 80, 189 },  .{ 81, 117 },  .{ 82, 82 },   .{ 83, 79 },
        .{ 84, 80 },   .{ 85, 81 },   .{ 86, 75 },   .{ 87, 76 },   .{ 88, 77 },   .{ 89, 71 },
        .{ 90, 190 },  .{ 91, 72 },   .{ 92, 73 },   .{ 96, 63 },   .{ 97, 64 },   .{ 98, 65 },
        .{ 99, 61 },   .{ 100, 66 },  .{ 101, 67 },  .{ 103, 87 },  .{ 105, 183 }, .{ 106, 186 },
        .{ 107, 184 }, .{ 109, 68 },  .{ 110, 127 }, .{ 111, 88 },  .{ 113, 185 }, .{ 114, 110 },
        .{ 115, 102 }, .{ 116, 104 }, .{ 117, 111 }, .{ 118, 62 },  .{ 119, 107 }, .{ 120, 60 },
        .{ 121, 109 }, .{ 122, 59 },  .{ 123, 105 }, .{ 124, 106 }, .{ 125, 108 }, .{ 126, 103 },
    };
    for (others) |pair| {
        assert(all[pair[0]] == none);
        all[pair[0]] = pair[1];
    }
    break :table all;
};

/// Null for a key that gpuzi has no number for, which then is not heard.
pub fn key_of(code: u16) ?Key {
    if (code >= places.len or places[code] == none) return null;
    return @fromBackingInt(places[code]);
}

/// Whether a modifier is down, by the number of its key. Null for a key that is none.
pub fn is_down(code: u16, flags: Flags) ?bool {
    return switch (code) {
        54 => flags.right_super,
        55 => flags.left_super,
        56 => flags.left_shift,
        58 => flags.left_alt,
        59 => flags.left_ctrl,
        60 => flags.right_shift,
        61 => flags.right_alt,
        62 => flags.right_ctrl,
        else => null,
    };
}

/// What a key gives, asked twice to the system: as if nothing was held, and with shift if it is.
pub const Given = struct { alone: []const u8, shifted: []const u8 };

/// `latin` is what the key gives with command, in a layout without Latin letters. There every
/// layout of the system has them, for the shortcuts. Null for what has no name. A dead key has none
/// alone, nor has one that writes several letters, but in a shortcut it is what `latin` says.
pub fn stroke_of(code: u16, own: Given, latin: ?Given, held: stdx.Modifiers) ?stdx.Stroke {
    if (named(code)) |symbol| return .{ .symbol = symbol, .modifiers = held };
    const other = if (latin) |given| written_of(given) else null;
    const written = written_of(own) orelse {
        if (!held.ctrl and !held.alt and !held.super) return null;
        return strokes.stroke_of(other orelse return null, null, held);
    };
    return strokes.stroke_of(written, other, held);
}

/// The key that has the "c" in the first keyboards. All of the letters are where they were with
/// command, or none is.
pub const code_of_c = 8;

/// What a layout does while command is held.
pub const Layout = enum {
    /// It has the Latin letters, and with command a few keys may be others.
    latin,
    /// It has them, and with command they are in other places: all of its keys are.
    latin_moved,
    /// It has none, and with command it has them, for the shortcuts.
    other,
};

/// The stroke of a key in a layout. `command` is what the key gives with command, which every app
/// of a Mac goes by.
pub fn stroke_in(
    layout: Layout,
    code: u16,
    own: Given,
    command: Given,
    held: stdx.Modifiers,
) ?stdx.Stroke {
    switch (layout) {
        .other => return stroke_of(code, own, command, held),
        .latin, .latin_moved => if (!held.super) return stroke_of(code, own, null, held),
    }
    if (layout == .latin_moved) return stroke_of(code, command, null, held);
    const is_same = std.mem.eql(u8, own.alone, command.alone);
    return stroke_of(code, own, if (is_same) null else command, held);
}

fn written_of(given: Given) ?strokes.Written {
    const alone = one_letter(given.alone) orelse return null;
    if (is_unwritten(alone)) return null;
    return .{ .alone = alone, .shifted = one_letter(given.shifted) orelse alone };
}

/// What a key writes. Nothing with ctrl or command. With option it does write: on a Mac that is how
/// "@" is reached in many layouts.
pub fn text_of(characters: []const u8, held: stdx.Modifiers) []const u8 {
    if (held.ctrl or held.super) return "";
    const view = std.unicode.Utf8View.init(characters) catch return "";
    var codes = view.iterator();
    while (codes.nextCodepoint()) |code| if (is_unwritten(code)) return "";
    return characters;
}

fn one_letter(text: []const u8) ?u21 {
    const view = std.unicode.Utf8View.init(text) catch return null;
    var codes = view.iterator();
    const code = codes.nextCodepoint() orelse return null;
    return if (codes.nextCodepoint() == null) code else null;
}

/// Control characters, and those that AppKit uses for the keys that write nothing.
fn is_unwritten(code: u21) bool {
    return code < 0x20 or (code >= 0x7f and code < 0xa0) or (code >= 0xf700 and code <= 0xf8ff);
}

/// The keys that no layout changes, as `Events.h` of the system lists them. Not by what they give:
/// that is one thing in `characters` and another one when the system is asked without modifiers.
fn named(code: u16) ?stdx.Symbol {
    return switch (code) {
        36, 76 => .enter,
        48 => .tab,
        51 => .backspace,
        53 => .escape,
        110 => .menu,
        // The one that says help is where others say insert.
        114 => .insert,
        115 => .home,
        116 => .page_up,
        117 => .delete,
        119 => .end,
        121 => .page_down,
        123 => .left,
        124 => .right,
        125 => .down,
        126 => .up,
        else => {
            // From F1 to F12.
            const functions = [_]u16{ 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 };
            const place = std.mem.indexOfScalar(u16, &functions, code) orelse return null;
            return @fromBackingInt(@backingInt(stdx.Symbol.f1) + @as(u32, @intCast(place)));
        },
    };
}

const expect_equal = std.testing.expectEqual;

test "keys: the places are the ones of Linux, and no two keys share one" {
    try expect_equal(30, @backingInt(key_of(0).?));
    try expect_equal(42, @backingInt(key_of(56).?));
    try expect_equal(54, @backingInt(key_of(60).?));
    try expect_equal(43, @backingInt(key_of(42).?));
    try expect_equal(103, @backingInt(key_of(126).?));
    try expect_equal(null, key_of(52));
    try expect_equal(null, key_of(128));
    for (places, 0..) |place, index| {
        if (place == none) continue;
        for (places[index + 1 ..]) |other| try std.testing.expect(place != other);
    }
}

fn usual(code: u16, alone: []const u8, shifted: []const u8, held: stdx.Modifiers) ?stdx.Stroke {
    return stroke_of(code, .{ .alone = alone, .shifted = shifted }, null, held);
}

test "keys: in a layout without Latin letters a shortcut has what the key gives with command" {
    const command: stdx.Modifiers = .{ .super = true };
    const both: stdx.Modifiers = .{ .super = true, .shift = true };
    const parse = stdx.Stroke.parse;
    const own: Given = .{ .alone = "с", .shifted = "с" };
    const latin: Given = .{ .alone = "c", .shifted = "c" };
    try expect_equal(try parse("super+c"), stroke_of(8, own, latin, command).?);
    const capital: Given = .{ .alone = "с", .shifted = "С" };
    // With command some layouts give the small letter also with shift, and others the capital one.
    try expect_equal(try parse("super+shift+c"), stroke_of(8, capital, latin, both).?);
    const large: Given = .{ .alone = "c", .shifted = "C" };
    try expect_equal(try parse("super+shift+c"), stroke_of(8, capital, large, both).?);
    // A dead key is none alone, and with command no key is dead. One that writes two letters has
    // no name of its own either. One that gives nothing with command keeps its own.
    const nothing: Given = .{ .alone = "", .shifted = "" };
    try expect_equal(null, stroke_of(8, nothing, latin, .{}));
    try expect_equal(null, stroke_of(8, nothing, null, command));
    try expect_equal(try parse("super+c"), stroke_of(8, nothing, latin, command).?);
    const two: Given = .{ .alone = "لا", .shifted = "لا" };
    try expect_equal(null, stroke_of(8, two, latin, .{}));
    try expect_equal(try parse("super+c"), stroke_of(8, two, latin, command).?);
    try expect_equal(try parse("super+с"), stroke_of(8, own, nothing, command).?);
}

test "keys: with command a layout with Latin letters has the keys that it says" {
    const command: stdx.Modifiers = .{ .super = true };
    const both: stdx.Modifiers = .{ .super = true, .shift = true };
    const parse = stdx.Stroke.parse;
    const Case = struct { Layout, [2][]const u8, [2][]const u8, stdx.Modifiers, []const u8 };
    for ([_]Case{
        // Dvorak, which with command is QWERTY.
        .{ .latin_moved, .{ "j", "j" }, .{ "c", "c" }, command, "super+c" },
        .{ .latin_moved, .{ "w", "w" }, .{ ",", "," }, command, "super+," },
        .{ .latin_moved, .{ "[", "[" }, .{ "-", "-" }, command, "super+-" },
        .{ .latin_moved, .{ "j", "J" }, .{ "c", "C" }, both, "super+shift+c" },
        .{ .latin_moved, .{ "j", "j" }, .{ "c", "c" }, .{ .ctrl = true }, "ctrl+j" },
        // The numbers of Lithuanian, and the plus of Estonian, which it writes itself.
        .{ .latin, .{ "ą", "ą" }, .{ "1", "1" }, command, "super+1" },
        .{ .latin, .{ "+", "+" }, .{ "-", "-" }, command, "super++" },
        .{ .latin, .{ "ą", "ą" }, .{ "1", "1" }, .{ .alt = true }, "alt+ą" },
        // With shift too, when the key is the same one.
        .{ .latin, .{ "=", "+" }, .{ "=", "=" }, both, "super++" },
        .{ .latin, .{ "¡", "¿" }, .{ "¡", "¡" }, both, "super+¿" },
        .{ .latin, .{ "s", "S" }, .{ "s", "s" }, both, "super+shift+s" },
    }) |case| {
        const layout, const own, const given, const held, const wanted = case;
        errdefer std.debug.print("{s}\n", .{wanted});
        const heard = stroke_in(
            layout,
            8,
            .{ .alone = own[0], .shifted = own[1] },
            .{ .alone = given[0], .shifted = given[1] },
            held,
        );
        try expect_equal(try parse(wanted), heard.?);
    }
}

test "keys: a stroke has the letter without its capital, and shift only when it counts" {
    const shift: stdx.Modifiers = .{ .shift = true };
    const command: stdx.Modifiers = .{ .super = true };
    try expect_equal(try stdx.Stroke.parse("super+s"), usual(1, "s", "s", command).?);
    try expect_equal(try stdx.Stroke.parse("shift+ñ"), usual(41, "ñ", "Ñ", shift).?);
    try expect_equal(try stdx.Stroke.parse("shift+ž"), usual(41, "ž", "Ž", shift).?);
    try expect_equal(try stdx.Stroke.parse("+"), usual(24, "=", "+", shift).?);
    try expect_equal(try stdx.Stroke.parse("shift+space"), usual(49, " ", " ", shift).?);
    try expect_equal(try stdx.Stroke.parse("shift+tab"), usual(48, "\t", "\x19", shift).?);
    try expect_equal(try stdx.Stroke.parse("page_down"), usual(121, "\x0c", "\x0c", .{}).?);
    try expect_equal(try stdx.Stroke.parse("f12"), usual(111, "\x10", "\x10", .{}).?);
    // The system gives the arrow up as 0x1e, and both of these as 0x7f or 0x08.
    try expect_equal(try stdx.Stroke.parse("up"), usual(126, "\x1e", "\x1e", .{}).?);
    try expect_equal(try stdx.Stroke.parse("backspace"), usual(51, "\x08", "\x08", .{}).?);
    try expect_equal(try stdx.Stroke.parse("delete"), usual(117, "\x7f", "\x7f", .{}).?);
    try expect_equal(null, usual(33, "", "", .{}));
    try expect_equal(null, usual(0, "\xff", "", .{}));
}

test "keys: what is written, and what only does something" {
    const text = std.testing.expectEqualStrings;
    try text("a", text_of("a", .{}));
    try text("@", text_of("@", .{ .alt = true }));
    try text("", text_of("a", .{ .super = true }));
    try text("", text_of("\x01", .{ .ctrl = true }));
    try text("", text_of("\r", .{}));
    try text("", text_of("\u{f700}", .{}));
}

test "keys: which of the two keys of a modifier is down" {
    const flags: Flags = .{ .shift = true, .right_shift = true };
    try expect_equal(false, is_down(56, flags));
    try expect_equal(true, is_down(60, flags));
    try expect_equal(null, is_down(0, flags));
    try expect_equal(stdx.Modifiers{ .shift = true }, flags.held());
}
