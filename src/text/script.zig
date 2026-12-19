//! Splits a text into pieces of one script, because HarfBuzz shapes one script at a time.
//!
//! UAX #24 gives the scripts of each character and advice instead of exact rules. Here:
//!
//! - What many scripts use, such as a space or a digit, goes with the text before it, and at the
//!   start with the text after it.
//! - What a few scripts use (Script_Extensions) goes on with the piece when it can, and leaves
//!   fewer choices for the rest of it.
//! - A bracket that closes goes with the text around the one that opened it.
//! - A mark never leaves the character under it.
//! - Characters without a script, such as icons in a private area, do not split anything.

const std = @import("std");
const stdx = @import("stdx");
const properties = @import("properties.zig");
const tables = @import("unicode_tables.zig");
const unicode = @import("unicode.zig");
const Utf8 = @import("utf8.zig").Utf8;
const assert = stdx.assert;

pub const Script = tables.Script;

/// With more brackets open at the same time, the ones inside go with the text before them.
pub const brackets_max = 64;

pub const ScriptRun = struct {
    /// In bytes.
    offset: u32,
    size: u32,
    /// `zyyy`, which means common, when nothing in the whole text has a script.
    script: Script,

    /// The four letters of ISO 15924 in one number, as `hb_script_from_iso15924_tag` takes them.
    pub fn tag(run: ScriptRun) u32 {
        const name = @tagName(run.script);
        const letters = [4]u8{ std.ascii.toUpper(name[0]), name[1], name[2], name[3] };
        return std.mem.readInt(u32, &letters, .big);
    }
};

/// The scripts that a piece could still have.
const Choices = struct {
    words: [3]u64,

    const all: Choices = .{ .words = @splat(std.math.maxInt(u64)) };

    /// What goes with any script gives all of them.
    fn of(entry: properties.Properties) Choices {
        if (entry.script_set > 0) return .{ .words = tables.script_sets[entry.script_set] };
        const script: Script = @fromBackingInt(entry.script);
        if (!is_real(script)) return all;
        return only(script);
    }

    fn only(script: Script) Choices {
        var choices: Choices = .{ .words = @splat(0) };
        const number: u8 = @backingInt(script);
        choices.words[number / 64] = @as(u64, 1) << @intCast(number % 64);
        return choices;
    }

    /// Null when they have nothing in common.
    fn narrow(left: Choices, right: Choices) ?Choices {
        var both: Choices = undefined;
        var any: u64 = 0;
        for (&both.words, left.words, right.words) |*word, one, other| {
            word.* = one & other;
            any |= word.*;
        }
        return if (any == 0) null else both;
    }

    fn is_all(choices: Choices) bool {
        return choices.words[0] == std.math.maxInt(u64);
    }

    fn first(choices: Choices) Script {
        assert(!choices.is_all());
        for (choices.words, 0..) |word, index| {
            if (word == 0) continue;
            return @fromBackingInt(@as(u8, @intCast(index * 64 + @ctz(word))));
        }
        unreachable;
    }
};

/// Common, inherited and unknown are not scripts that text can be in.
fn is_real(script: Script) bool {
    return switch (script) {
        .zyyy, .zinh, .zzzz => false,
        else => true,
    };
}

/// Reads each character once. It remembers the brackets that are open and nothing else.
pub const Scripts = struct {
    reader: Utf8,
    /// The first character of the next piece, which was already read to end the one before.
    first: ?Character,
    brackets: [brackets_max]Bracket = undefined,
    brackets_count: u32 = 0,
    /// The brackets below this one opened in a piece that ended, so their scripts are known.
    brackets_settled: u32 = 0,

    const Character = struct { code: u21, offset: u32, properties: properties.Properties };
    const Bracket = struct { pair: u16, choices: Choices };

    pub fn init(bytes: []const u8) Scripts {
        var scripts: Scripts = .{ .reader = .init(bytes), .first = null };
        scripts.first = scripts.read();
        return scripts;
    }

    /// Pieces come in order and cover all the text. Two neighbors never have the same script.
    pub fn next(scripts: *Scripts) ?ScriptRun {
        const first = scripts.first orelse return null;
        var choices: Choices = .all;
        // The script that the first character belongs to. It matters when several are left.
        var preferred: ?Script = null;
        while (scripts.first) |character| {
            const entry = character.properties;
            const allowed = scripts.resolve(character);
            if (choices.narrow(allowed)) |narrowed| {
                choices = narrowed;
            } else if (!entry.mark) break;
            const script: Script = @fromBackingInt(entry.script);
            if (preferred == null and is_real(script)) preferred = script;
            switch (entry.bracket) {
                .none => {},
                .open => scripts.open(character.code),
                .close => scripts.close(character.code),
            }
            scripts.first = scripts.read();
        }
        const script = decide(choices, preferred);
        assert(scripts.brackets_settled <= scripts.brackets_count);
        for (scripts.brackets[scripts.brackets_settled..scripts.brackets_count]) |*bracket| {
            bracket.choices = .only(script);
        }
        scripts.brackets_settled = scripts.brackets_count;
        const end = if (scripts.first) |character| character.offset else scripts.reader.offset;
        return .{ .offset = first.offset, .size = end - first.offset, .script = script };
    }

    fn decide(choices: Choices, preferred: ?Script) Script {
        if (choices.is_all()) return .zyyy;
        const script = preferred orelse return choices.first();
        return if (choices.narrow(.only(script)) == null) choices.first() else script;
    }

    fn read(scripts: *Scripts) ?Character {
        const character = scripts.reader.next() orelse return null;
        return .{
            .code = character.code,
            .offset = character.offset,
            .properties = unicode.lookup(character.code),
        };
    }

    /// The scripts that the character accepts. A closing bracket accepts what is around its pair.
    fn resolve(scripts: *const Scripts, character: Character) Choices {
        if (character.properties.bracket == .close) {
            if (scripts.find(character.code)) |index| {
                // Opened in this very piece, so it fits whatever the piece turns out to be.
                if (index >= scripts.brackets_settled) return .all;
                return scripts.brackets[index].choices;
            }
        }
        return .of(character.properties);
    }

    fn find(scripts: *const Scripts, code: u21) ?u32 {
        const pair = unicode.bracket_pair(code, .close);
        var index = scripts.brackets_count;
        while (index > 0) {
            index -= 1;
            if (scripts.brackets[index].pair == pair) return index;
        }
        return null;
    }

    fn open(scripts: *Scripts, code: u21) void {
        if (scripts.brackets_count == brackets_max) return;
        scripts.brackets[scripts.brackets_count] = .{
            .pair = unicode.bracket_pair(code, .open),
            .choices = .all,
        };
        scripts.brackets_count += 1;
    }

    /// Also forgets what opened inside and was never closed.
    fn close(scripts: *Scripts, code: u21) void {
        scripts.brackets_count = scripts.find(code) orelse return;
        scripts.brackets_settled = @min(scripts.brackets_settled, scripts.brackets_count);
    }
};

fn expect_runs(expected: []const struct { []const u8, Script }, bytes: []const u8) !void {
    var scripts: Scripts = .init(bytes);
    for (expected) |piece| {
        const run = scripts.next() orelse return error.TooFew;
        try std.testing.expectEqualStrings(piece[0], bytes[run.offset..][0..run.size]);
        try std.testing.expectEqual(piece[1], run.script);
    }
    try std.testing.expectEqual(null, scripts.next());
}

test "script: nothing, and text without a script" {
    try expect_runs(&.{}, "");
    try expect_runs(&.{.{ "1 + \xff", .zyyy }}, "1 + \xff");
}

test "script: brackets go with the text around them" {
    try expect_runs(&.{
        .{ "(a (", .latn },
        .{ "б, в", .cyrl },
        .{ ") c)", .latn },
    }, "(a (б, в) c)");
}

test "script: a mark used by several scripts leaves the ones that it has" {
    // The sound mark belongs to two scripts, and the letter after it decides.
    try expect_runs(&.{.{ "ーア", .kana }}, "ーア");
    try expect_runs(&.{ .{ "ーあ", .hira }, .{ "ア", .kana } }, "ーあア");
}

/// An `a`, that many open brackets, a letter of another script and as many that close.
fn expect_nested(comptime count: u32) !void {
    const opening: [count]u8 = @splat('(');
    const closing: [count]u8 = @splat(')');
    try expect_runs(&.{
        .{ "a" ++ opening, .latn },
        .{ "б", .cyrl },
        .{ &closing, .latn },
    }, "a" ++ opening ++ "б" ++ closing);
}

test "script: exactly as many open brackets as it remembers, and one more" {
    try expect_nested(brackets_max);
    // The innermost one was not remembered. The last one to close has nothing to close, and goes
    // with what is before it.
    try expect_nested(brackets_max + 1);
}

test "script: a tag is what HarfBuzz expects" {
    const run: ScriptRun = .{ .offset = 0, .size = 1, .script = .latn };
    try std.testing.expectEqual(0x4c61746e, run.tag());
}
