//! The shortcuts that a person wrote for an app, read while it runs (ADR 0123).
//!
//! One in each line: its keys, as in `shortcuts`, and the name of what they do.
//!
//! ```
//! // The ones of Ana.
//! ctrl+s save // And so is what goes after a space here.
//! ctrl+k ctrl+w close_all
//! ctrl+q -
//! ```
//!
//! The last one leaves those keys without what they usually do, also in the controls. A key alone
//! takes away the usual ones of two that begin with it, or it would wait for the second key of
//! something that whoever wrote it may not know of.

const std = @import("std");
const stdx = @import("stdx");
const shortcuts_zig = @import("shortcuts.zig");
const Action = stdx.Action;
const Shortcut = stdx.Shortcut;
const Stroke = stdx.Stroke;

/// What came out of a text.
pub const ReadShortcuts = struct {
    /// The ones of the text in its order, and then the usual ones whose keys it does not name. They
    /// are in the room that was given. A key that was left without an action is there with
    /// `Action.nothing`.
    list: []const Shortcut,
    /// The first line that is not one. It was left out, and the others were read.
    wrong: ?WrongShortcut = null,
    wrong_count: u32 = 0,
};

pub const WrongShortcut = struct {
    /// The first one is 1.
    line: u32,
    /// The part of the text that is wrong.
    word: []const u8,
    why: Why,

    pub const Why = enum {
        /// It has keys and nothing that they do.
        no_action,
        /// The app has nothing with that name.
        unknown_action,
        /// It has three keys or more, one after the other.
        too_many_keys,
        /// It is only what is held, such as "ctrl+".
        no_key,
        unknown_key,
        /// The same is held twice.
        repeated_modifier,
        /// Another line before has the same keys.
        repeated,
    };
};

/// What a line says in the place of an action to leave its keys without one. No name of Zig can be
/// this.
const nothing = "-";
/// Some editors begin a file with it.
const byte_order_mark = "\xef\xbb\xbf";

const Line = union(enum) {
    empty,
    shortcut: Shortcut,
    wrong: struct { word: []const u8, why: WrongShortcut.Why },
};

/// `usual` are the ones that the app has when nobody writes any. `room` needs a place for each line
/// and for each of them.
pub fn read_shortcuts(
    comptime Actions: type,
    text: []const u8,
    usual: []const Shortcut,
    room: []Shortcut,
) error{ShortcutsFull}!ReadShortcuts {
    var result: ReadShortcuts = .{ .list = &.{} };
    var count: usize = 0;
    var number: u32 = 0;
    const has_mark = std.mem.startsWith(u8, text, byte_order_mark);
    const written_text = text[if (has_mark) byte_order_mark.len else 0..];
    var lines = std.mem.splitScalar(u8, written_text, '\n');
    while (lines.next()) |bytes| {
        number +|= 1;
        const line = read_line(Actions, bytes, room[0..count]);
        switch (line) {
            .empty => {},
            .shortcut => |shortcut| {
                if (count == room.len) return error.ShortcutsFull;
                room[count] = shortcut;
                count += 1;
            },
            .wrong => |wrong| {
                result.wrong_count += 1;
                if (result.wrong != null) continue;
                result.wrong = .{ .line = number, .word = wrong.word, .why = wrong.why };
            },
        }
    }
    const written = count;
    for (usual) |shortcut| {
        if (is_named(room[0..written], shortcut)) continue;
        if (count == room.len) return error.ShortcutsFull;
        room[count] = shortcut;
        count += 1;
    }
    result.list = without_empty(room[0..count]);
    return result;
}

fn read_line(comptime Actions: type, bytes: []const u8, before: []const Shortcut) Line {
    var words: [3][]const u8 = undefined;
    var count: usize = 0;
    var rest = std.mem.tokenizeAny(u8, bytes, blanks);
    while (rest.next()) |word| : (count += 1) {
        // No key has this name, and neither has an action.
        if (std.mem.startsWith(u8, word, "//")) break;
        if (count == words.len) return .{ .wrong = .{ .word = word, .why = .too_many_keys } };
        words[count] = word;
    }
    if (count == 0) return .empty;
    if (count == 1) return .{ .wrong = .{ .word = words[0], .why = .no_action } };
    var strokes: [2]?Stroke = @splat(null);
    for (words[0 .. count - 1], strokes[0 .. count - 1]) |word, *stroke| {
        stroke.* = Stroke.parse(word) catch |failure| return .{ .wrong = .{
            .word = word,
            .why = switch (failure) {
                error.NoKey => .no_key,
                error.UnknownKey => .unknown_key,
                error.RepeatedModifier => .repeated_modifier,
            },
        } };
    }
    const name = words[count - 1];
    const action: Action = if (std.mem.eql(u8, name, nothing))
        .nothing
    else if (std.meta.stringToEnum(Actions, name)) |known|
        .of(known)
    else
        return .{ .wrong = .{ .word = name, .why = .unknown_action } };
    const shortcut: Shortcut = .{ .stroke = strokes[0].?, .then = strokes[1], .action = action };
    if (has_keys(before, shortcut)) return .{ .wrong = .{ .word = words[0], .why = .repeated } };
    return .{ .shortcut = shortcut };
}

const blanks = " \t\r";

fn has_keys(list: []const Shortcut, wanted: Shortcut) bool {
    for (list) |shortcut| {
        if (!std.meta.eql(shortcut.stroke, wanted.stroke)) continue;
        if (std.meta.eql(shortcut.then, wanted.then)) return true;
    }
    return false;
}

/// Whether the text says what the keys of a usual one do.
fn is_named(written: []const Shortcut, usual: Shortcut) bool {
    if (has_keys(written, usual)) return true;
    if (usual.then == null) return false;
    return has_keys(written, .{ .stroke = usual.stroke, .action = usual.action });
}

/// Two keys that do nothing are only not there. One stays, so that no control answers it.
fn without_empty(list: []Shortcut) []const Shortcut {
    var kept: usize = 0;
    for (list) |shortcut| {
        if (shortcut.then != null and std.meta.eql(shortcut.action, .nothing)) continue;
        list[kept] = shortcut;
        kept += 1;
    }
    return list[0..kept];
}

const Sample = enum { save, open, close };
const samples = shortcuts_zig.shortcuts(Sample, .{
    .{ "ctrl+s", .save },
    .{ "ctrl+o", .open },
    .{ "ctrl+q", .close },
});

test "read shortcuts: those of the person go first, and the usual ones keep the other keys" {
    var room: [8]Shortcut = undefined;
    const read = try read_shortcuts(Sample,
        \\// Mine.
        \\f2 save
        \\  Ctrl+K   ctrl+c  close
        \\
        \\ctrl+o save
        \\ctrl+q -
        \\ctrl+x ctrl+q -
    , samples, &room);
    try std.testing.expectEqual(null, read.wrong);
    const expected = shortcuts_zig.shortcuts(Sample, .{
        .{ "f2", .save },
        .{ "ctrl+k ctrl+c", .close },
        .{ "ctrl+o", .save },
        .{ "ctrl+s", .save },
    });
    // The one without an action is still there, so that nobody else answers those keys. One of two
    // keys has nobody else.
    try std.testing.expectEqual(expected.len + 1, read.list.len);
    const left: Shortcut = .{ .stroke = .{
        .symbol = .of('q'),
        .modifiers = .{ .ctrl = true },
    }, .action = .nothing };
    try std.testing.expectEqual(left, read.list[3]);
    try std.testing.expectEqual(null, read.list[3].action.as(Sample));
    for (expected[0..3], read.list[0..3]) |wanted, found| {
        try std.testing.expectEqual(wanted, found);
    }
    try std.testing.expectEqual(expected[3], read.list[4]);
}

test "read shortcuts: a key alone takes the usual ones that begin with it" {
    const usual = shortcuts_zig.shortcuts(Sample, .{
        .{ "ctrl+k ctrl+w", .close },
        .{ "ctrl+k ctrl+s", .save },
        .{ "ctrl+w ctrl+k", .open },
    });
    var room: [8]Shortcut = undefined;
    for ([_]struct { []const u8, []const usize }{
        .{ "ctrl+k open", &.{2} },
        .{ "ctrl+k -", &.{2} },
        .{ "ctrl+k ctrl+w open", &.{ 1, 2 } },
        .{ "ctrl+k open\nctrl+k ctrl+s save", &.{2} },
        .{ "f2 open", &.{ 0, 1, 2 } },
    }) |case| {
        const read = try read_shortcuts(Sample, case[0], usual, &room);
        const kept = read.list[read.list.len - case[1].len ..];
        for (case[1], kept) |place, found| try std.testing.expectEqual(usual[place], found);
        for (read.list[0 .. read.list.len - kept.len]) |found| {
            for (usual) |other| if (std.meta.eql(other, found)) {
                try std.testing.expectEqual(usual[1], found);
            };
        }
    }
}

test "read shortcuts: a comment after a shortcut and a mark at the start lose nothing" {
    var room: [8]Shortcut = undefined;
    const read = try read_shortcuts(Sample, "\xef\xbb\xbfctrl+s open // mine\r\n" ++
        "ctrl+/ save\t// the one of others\n" ++
        "ctrl+k // save //\n" ++
        "// ctrl+o save // no\n" ++
        "f2 save//\n" ++
        "/ close //", samples, &room);
    // What is cut off leaves a key without what it does, and only the space tells a comment.
    try std.testing.expectEqual(3, read.wrong.?.line);
    try std.testing.expectEqual(.no_action, read.wrong.?.why);
    try std.testing.expectEqual(2, read.wrong_count);
    const expected = shortcuts_zig.shortcuts(Sample, .{
        .{ "ctrl+s", .open },
        .{ "ctrl+/", .save },
        .{ "/", .close },
        .{ "ctrl+o", .open },
        .{ "ctrl+q", .close },
    });
    try std.testing.expectEqual(expected.len, read.list.len);
    for (expected, read.list) |wanted, found| try std.testing.expectEqual(wanted, found);
}

test "read shortcuts: a wrong line is told and left out" {
    var room: [8]Shortcut = undefined;
    const Case = struct { []const u8, u32, []const u8, WrongShortcut.Why };
    for ([_]Case{
        .{ "ctrl+a", 1, "ctrl+a", .no_action },
        .{ "f2 save\r\nf3 jump\r\n", 2, "jump", .unknown_action },
        .{ "a b c save", 1, "save", .too_many_keys },
        .{ "\nctrl+ save", 2, "ctrl+", .no_key },
        .{ "f2 hyper+a save", 1, "hyper+a", .unknown_key },
        .{ "ctrl+ctrl+a save", 1, "ctrl+ctrl+a", .repeated_modifier },
        .{ "f2 save\nF2 open\nf4 jump", 2, "F2", .repeated },
    }) |case| {
        const read = try read_shortcuts(Sample, case[0], samples, &room);
        const wrong = read.wrong.?;
        try std.testing.expectEqual(case[1], wrong.line);
        try std.testing.expectEqualStrings(case[2], wrong.word);
        try std.testing.expectEqual(case[3], wrong.why);
        // The usual ones are there all the same.
        try std.testing.expect(has_keys(read.list, samples[2]));
    }
}

test "read shortcuts: without room for all nothing is lost in silence" {
    var room: [3]Shortcut = undefined;
    const same = try read_shortcuts(Sample, "ctrl+s open", samples, &room);
    try std.testing.expectEqual(3, same.list.len);
    const more = read_shortcuts(Sample, "f2 open", samples, &room);
    try std.testing.expectError(error.ShortcutsFull, more);
}
