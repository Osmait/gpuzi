//! The shortcuts that a person writes, with every mistake that can be made in them. The model knows
//! what it wrote in each line, and never reads the text.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");

const Verb = enum { save, open, close, undo };
const lines_max = 24;
const usual_max = 6;
const room_max = lines_max + usual_max;

/// The usual ones have some of the keys that the lines may have.
const usual_all = core.shortcuts(Verb, .{
    .{ "ctrl+s", .save },
    .{ "F5", .open },
    .{ "ctrl+s ctrl+s", .close },
    .{ "ñ", .undo },
    .{ "ctrl+shift++", .open },
    .{ "ctrl+space", .undo },
});

const Key = struct {
    symbol: u8,
    ctrl: bool,
    shift: bool,

    const names = [_][]const u8{ "s", "f5", "ñ", "+", "space", "page_up", "中" };
    const symbols = [_]stdx.Symbol{
        .of('s'), .f5,
        .of('ñ'),
        .of('+'), .of(' '),
        .page_up,
        .of('中'),
    };

    fn random(prng: *stdx.Prng) Key {
        return .{
            .symbol = @intCast(prng.below(names.len)),
            .ctrl = prng.chance(60),
            .shift = prng.chance(20),
        };
    }

    fn stroke(key: Key) stdx.Stroke {
        return .{
            .symbol = symbols[key.symbol % symbols.len],
            .modifiers = .{ .ctrl = key.ctrl, .shift = key.shift },
        };
    }

    /// In another order than the one of who writes them in the library.
    fn write(key: Key, text: *std.Io.Writer) !void {
        if (key.shift) try text.writeAll("Shift+");
        if (key.ctrl) try text.writeAll("CTRL+");
        try text.writeAll(names[key.symbol % names.len]);
    }
};

const Line = struct {
    first: Key,
    then: ?Key = null,
    /// Null leaves the keys without an action.
    verb: ?Verb = .save,
    mistake: Mistake = .none,
    has_comment: bool = false,

    const Mistake = enum {
        none,
        comment,
        blank,
        no_action,
        unknown_action,
        too_many_keys,
        no_key,
        unknown_key,
        repeated_modifier,
    };

    fn write(line: Line, text: *std.Io.Writer) !void {
        switch (line.mistake) {
            .blank => return text.writeAll(" \t \n"),
            .comment => try text.writeAll("  // "),
            .no_key => return text.writeAll("shift+ save\n"),
            .unknown_key => return text.writeAll("ctrl+f13 save\n"),
            .repeated_modifier => return text.writeAll("ctrl+ctrl+s save\n"),
            .no_action => {
                try line.first.write(text);
                return text.writeAll("\r\n");
            },
            .none, .unknown_action, .too_many_keys => {},
        }
        try line.first.write(text);
        try text.writeByte(' ');
        if (line.mistake == .too_many_keys) try text.writeAll("a b ");
        if (line.then) |then| {
            try then.write(text);
            try text.writeAll(" \t");
        }
        const name = if (line.verb) |verb| @tagName(verb) else "-";
        try text.writeAll(if (line.mistake == .unknown_action) "jump" else name);
        if (line.has_comment) try text.writeAll("\t// ctrl+a save");
        try text.writeByte('\n');
    }

    fn has_keys_of(line: Line, other: Line) bool {
        return line.is_same(other.first.stroke(), if (other.then) |then| then.stroke() else null);
    }

    fn is_same(line: Line, stroke: stdx.Stroke, then: ?stdx.Stroke) bool {
        if (!std.meta.eql(line.first.stroke(), stroke)) return false;
        const own = if (line.then) |key| key.stroke() else null;
        return std.meta.eql(own, then);
    }
};

pub const ShortcutsSystem = struct {
    pub const name = "shortcuts";
    pub const checks = [_][]const u8{"read_as_written"};
    pub const Event = union(enum) {
        line: Line,
        clear,
        /// With so many of the usual ones, and room for so many.
        read: struct { usual: u8, room: u8, has_mark: bool = false },
    };
    pub const Options = struct {};
    pub const Situation = enum { full, wrong, repeated, removed, usual_kept, usual_replaced };
    const Situations = std.EnumArray(Situation, u64);

    lines: [lines_max]Line = undefined,
    count: u32 = 0,
    situations: *Situations,

    pub fn random_options(_: *stdx.Prng) Options {
        return .{};
    }

    pub fn init(_: std.mem.Allocator, _: Options, situations: *Situations) !ShortcutsSystem {
        return .{ .situations = situations };
    }

    pub fn random_event(_: *const ShortcutsSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...64 => .{ .line = .{
                .first = .random(prng),
                .then = if (prng.chance(30)) .random(prng) else null,
                .verb = if (prng.chance(80)) prng_verb(prng) else null,
                .mistake = if (prng.chance(70)) .none else @fromBackingInt(@as(
                    std.meta.Tag(Line.Mistake),
                    @intCast(prng.between(1, 8)),
                )),
                .has_comment = prng.chance(20),
            } },
            65...69 => .clear,
            else => .{ .read = .{
                .usual = @intCast(prng.between(0, usual_max)),
                .room = @intCast(if (prng.chance(80)) room_max else prng.between(0, 12)),
                .has_mark = prng.chance(20),
            } },
        };
    }

    fn prng_verb(prng: *stdx.Prng) Verb {
        return @fromBackingInt(@as(std.meta.Tag(Verb), @intCast(prng.below(4))));
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .line => |line| {
                var result = line;
                if (line.then != null) {
                    result.then = null;
                } else if (line.first.shift) {
                    result.first.shift = false;
                } else if (line.first.symbol > 0) {
                    result.first.symbol = 0;
                } else if (line.has_comment) {
                    result.has_comment = false;
                } else return null;
                return .{ .line = result };
            },
            .clear => return null,
            .read => |read| {
                var result = read;
                if (read.has_mark) {
                    result.has_mark = false;
                } else if (read.usual > 0) {
                    result.usual -= 1;
                } else return null;
                return .{ .read = result };
            },
        }
    }

    pub fn apply(system: *ShortcutsSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .line => |line| {
                if (system.count == lines_max) return 0;
                system.lines[system.count] = line;
                system.count += 1;
                return system.count;
            },
            .clear => {
                system.count = 0;
                return 0;
            },
            .read => |read| return system.read_all(
                usual_all[0..@min(read.usual, usual_max)],
                @min(read.room, room_max),
                read.has_mark,
            ),
        }
    }

    const Expected = struct {
        lines: [lines_max]Line = undefined,
        count: u32 = 0,
        wrong_line: ?u32 = null,
        wrong: core.WrongShortcut.Why = undefined,
        wrong_count: u32 = 0,

        fn refuse(expected: *Expected, line: usize, why: core.WrongShortcut.Why) void {
            expected.wrong_count += 1;
            if (expected.wrong_line != null) return;
            expected.wrong_line = @intCast(line + 1);
            expected.wrong = why;
        }
    };

    fn expect(system: *ShortcutsSystem) Expected {
        var expected: Expected = .{};
        for (system.lines[0..system.count], 0..) |line, index| {
            switch (line.mistake) {
                .comment, .blank => {},
                .no_action => expected.refuse(index, .no_action),
                .unknown_action => expected.refuse(index, .unknown_action),
                .too_many_keys => expected.refuse(index, .too_many_keys),
                .no_key => expected.refuse(index, .no_key),
                .unknown_key => expected.refuse(index, .unknown_key),
                .repeated_modifier => expected.refuse(index, .repeated_modifier),
                .none => {
                    const is_repeated = for (expected.lines[0..expected.count]) |other| {
                        if (other.has_keys_of(line)) break true;
                    } else false;
                    if (is_repeated) {
                        system.situations.getPtr(.repeated).* += 1;
                        expected.refuse(index, .repeated);
                        continue;
                    }
                    expected.lines[expected.count] = line;
                    expected.count += 1;
                },
            }
        }
        return expected;
    }

    fn read_all(
        system: *ShortcutsSystem,
        usual: []const core.Shortcut,
        room_size: usize,
        has_mark: bool,
    ) !u64 {
        var bytes: [3 + lines_max * 80]u8 = undefined;
        var text: std.Io.Writer = .fixed(&bytes);
        if (has_mark) try text.writeAll("\u{feff}");
        for (system.lines[0..system.count]) |line| try line.write(&text);
        const expected = system.expect();
        var kept: [usual_max]core.Shortcut = undefined;
        var kept_count: u32 = 0;
        for (usual) |shortcut| {
            const is_replaced = for (expected.lines[0..expected.count]) |line| {
                if (line.is_same(shortcut.stroke, shortcut.then)) break true;
                // It would wait for a second key that whoever wrote this one did not ask for.
                if (line.is_same(shortcut.stroke, null)) break true;
            } else false;
            const situation: Situation = if (is_replaced) .usual_replaced else .usual_kept;
            system.situations.getPtr(situation).* += 1;
            if (is_replaced) continue;
            kept[kept_count] = shortcut;
            kept_count += 1;
        }

        var room: [room_max]core.Shortcut = undefined;
        const fits = expected.count + kept_count <= room_size;
        const got = core.read_shortcuts(Verb, text.buffered(), usual, room[0..room_size]) catch {
            if (fits) return error.RefusedWithRoom;
            system.situations.getPtr(.full).* += 1;
            return 1;
        };
        if (!fits) return error.AcceptedWithoutRoom;
        try system.compare_wrong(&expected, &got);
        return system.compare_list(&expected, kept[0..kept_count], got.list);
    }

    fn compare_wrong(
        system: *ShortcutsSystem,
        expected: *const Expected,
        got: *const core.ReadShortcuts,
    ) !void {
        if (got.wrong_count != expected.wrong_count) return error.WrongLinesDiffer;
        const line = expected.wrong_line orelse {
            return if (got.wrong != null) error.RightLineRefused;
        };
        const wrong = got.wrong orelse return error.WrongLineNotTold;
        if (wrong.line != line) return error.AnotherLineTold;
        if (wrong.why != expected.wrong) return error.AnotherReasonTold;
        if (wrong.word.len == 0) return error.NoWordTold;
        system.situations.getPtr(.wrong).* += 1;
    }

    fn compare_list(
        system: *ShortcutsSystem,
        expected: *const Expected,
        usual: []const core.Shortcut,
        list: []const core.Shortcut,
    ) !u64 {
        var digest: u64 = expected.wrong_count;
        var at: usize = 0;
        for (expected.lines[0..expected.count]) |line| {
            if (line.verb == null) system.situations.getPtr(.removed).* += 1;
            // One key is there to say that it does nothing. Two are only not there.
            if (line.verb == null and line.then != null) continue;
            if (at == list.len) return error.ShortcutLost;
            const found = list[at];
            if (!line.is_same(found.stroke, found.then)) return error.AnotherKey;
            if (found.action.as(Verb) != line.verb) return error.AnotherAction;
            const does_nothing = std.meta.eql(found.action, .nothing);
            if (does_nothing != (line.verb == null)) return error.AnotherAction;
            try check_text(found.stroke);
            digest = digest *% 31 +% @backingInt(found.stroke.symbol) +% found.action.value;
            at += 1;
        }
        if (list.len - at != usual.len) return error.UsualOnesDiffer;
        for (usual, list[at..]) |wanted, found| {
            if (!std.meta.eql(wanted, found)) return error.UsualOneChanged;
        }
        return digest *% 31 +% list.len;
    }

    /// What is shown of a key is read as the same key.
    fn check_text(stroke: stdx.Stroke) !void {
        var room: [stdx.Stroke.text_max]u8 = undefined;
        const text = stroke.write(&room) orelse return error.KeyWithoutName;
        const again = stdx.Stroke.parse(text) catch return error.NameNotRead;
        if (!std.meta.eql(stroke, again)) return error.NameOfAnotherKey;
    }
};
