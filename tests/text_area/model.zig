//! What a text area has to do, written again as simply as it can be: a small text of letters that
//! are all as wide, looked at whole each time.

const std = @import("std");
const Action = @import("text_area.zig").Action;

pub const columns = 10;
pub const rows_seen = 3;
pub const letter_width = 5;
pub const row_height = 10;
pub const bytes_max = 96;
/// Each action changes the text once at most, and there is the one before them all.
pub const states_max = 1 + @import("text_area.zig").actions_per_seed;

/// The rules of `text.Lines` and of the caret, for these letters only.
pub const Model = struct {
    bytes: [bytes_max]u8 = undefined,
    size: u32 = 0,
    cursor: u32 = 0,
    anchor: u32 = 0,
    /// The column that up and down keep until anything else is pressed.
    goal: ?struct { column: f32, offset: u32, text: u64 } = null,
    /// What was copied last.
    kept: [bytes_max]u8 = undefined,
    kept_size: u32 = 0,
    /// Null when a drag chooses by letters.
    hold: ?Hold = null,
    states: States = .{},
    /// What the app keeps of the area, to go back to it.
    saved: ?Saved = null,
    /// How many times the text changed.
    changes: u32 = 0,

    const Saved = struct {
        bytes: [bytes_max]u8,
        size: u32,
        cursor: u32,
        anchor: u32,
        changes: u32,
    };
    const Row = struct { start: u32, end: u32, has_break: bool };
    const Rows = struct { items: [bytes_max + 1]Row = undefined, count: u32 = 0, real: u32 = 0 };

    pub fn text(model: *const Model) []const u8 {
        return model.bytes[0..model.size];
    }

    fn hash(model: *const Model) u64 {
        return std.hash.Wyhash.hash(0, model.text());
    }

    /// Words go to the next row when they do not fit, and a word longer than a row is broken.
    /// After a line break at the end there is an empty row, and an empty text has one too.
    pub fn rows(model: *const Model) Rows {
        var result: Rows = .{};
        const bytes = model.text();
        var start: u32 = 0;
        while (start < bytes.len) {
            var width: u32 = 0;
            var ended: ?u32 = null;
            var index = start;
            const row: Row = while (true) {
                if (index == bytes.len) break .{ .start = start, .end = index, .has_break = false };
                const byte = bytes[index];
                width += 1;
                index += 1;
                if (byte != ' ' and byte != '\n' and width > columns) {
                    const end = ended orelse index - 1;
                    break .{ .start = start, .end = end, .has_break = false };
                }
                if (byte == '\n') break .{ .start = start, .end = index, .has_break = true };
                if (byte == ' ') ended = index;
            };
            result.items[result.count] = row;
            result.count += 1;
            start = row.end;
        }
        result.real = result.count;
        const is_open = bytes.len == 0 or bytes[bytes.len - 1] == '\n';
        if (is_open) {
            const size = model.size;
            result.items[result.count] = .{ .start = size, .end = size, .has_break = false };
            result.count += 1;
        }
        return result;
    }

    pub fn row_of(all: *const Rows, offset: u32) u32 {
        var found: u32 = 0;
        for (all.items[0..all.count], 0..) |row, index| {
            if (row.start <= offset) found = @intCast(index);
        }
        return found;
    }

    /// As `Texts.offset_at` inside one row, with `column` in letters from its left.
    fn offset_in(model: *const Model, all: *const Rows, index: u32, column: f32) u32 {
        const row = all.items[index];
        const count = row.end - row.start;
        if (count == 0) return row.start;
        const x = column * letter_width;
        var letter: u32 = count - 1;
        for (0..count) |each| {
            if (x < @as(f32, @floatFromInt((each + 1) * letter_width))) {
                letter = @intCast(each);
                break;
            }
        }
        const middle = (@as(f32, @floatFromInt(letter)) + 0.5) * letter_width;
        var found = row.start + letter + @intFromBool(x > middle);
        const is_next = row.has_break or row.end < model.size;
        if (found == row.end and is_next) found -= 1;
        return found;
    }

    fn move_rows(model: *Model, step: i32, extends: bool) void {
        const all = model.rows();
        const from = row_of(&all, model.cursor);
        var column: f32 = @floatFromInt(model.cursor - all.items[from].start);
        if (model.goal) |goal| {
            if (goal.offset == model.cursor and goal.text == model.hash()) column = goal.column;
        }
        const target = @as(i64, from) + step;
        const offset = if (target < 0)
            0
        else if (target >= all.real)
            model.size
        else
            model.offset_in(&all, @intCast(target), column);
        model.goal = .{ .column = column, .offset = offset, .text = model.hash() };
        model.put(offset, extends);
    }

    pub fn put(model: *Model, offset: u32, extends: bool) void {
        model.cursor = offset;
        if (!extends) model.anchor = offset;
    }

    pub fn selection(model: *const Model) ?[2]u32 {
        if (model.cursor == model.anchor) return null;
        return .{ @min(model.cursor, model.anchor), @max(model.cursor, model.anchor) };
    }

    fn replace(model: *Model, start: u32, end: u32, given: []const u8) void {
        if (model.size - (end - start) + given.len > bytes_max) return;
        if (start == end and given.len == 0) return;
        model.states.leave(model);
        const tail_size = model.size - end;
        const new_end: u32 = @intCast(start + given.len);
        // The rest moves to either side, over itself.
        const tail = model.bytes[end..model.size];
        const moved = model.bytes[new_end..][0..tail_size];
        if (new_end > end) {
            std.mem.copyBackwards(u8, moved, tail);
        } else {
            std.mem.copyForwards(u8, moved, tail);
        }
        @memcpy(model.bytes[start..new_end], given);
        model.size = new_end + tail_size;
        model.put(new_end, false);
        model.states.add(model);
        model.changes += 1;
    }

    fn write(model: *Model, given: []const u8) void {
        const range = model.selection() orelse .{ model.cursor, model.cursor };
        model.replace(range[0], range[1], given);
    }

    fn delete(model: *Model, forward: bool) void {
        if (model.selection()) |range| return model.replace(range[0], range[1], "");
        const at = model.cursor;
        if (forward and at < model.size) model.replace(at, at + 1, "");
        if (!forward and at > 0) model.replace(at - 1, at, "");
    }

    /// The ends of the row that the cursor is in. The end of one that another one follows is before
    /// its last letter, which is a space or a break unless a word was broken.
    fn row_start(model: *const Model) u32 {
        const all = model.rows();
        return all.items[row_of(&all, model.cursor)].start;
    }

    fn row_end(model: *const Model) u32 {
        const all = model.rows();
        const row = all.items[row_of(&all, model.cursor)];
        return row.end - @intFromBool(row.has_break or row.end < model.size);
    }

    fn side(model: *Model, forward: bool, extends: bool) void {
        if (!extends) if (model.selection()) |range| {
            return model.put(if (forward) range[1] else range[0], false);
        };
        const target = if (forward) @min(model.cursor + 1, model.size) else model.cursor -| 1;
        model.put(target, extends);
    }

    pub fn act(model: *Model, action: Action) void {
        switch (action) {
            .up, .down, .select_up, .select_down => {},
            else => model.goal = null,
        }
        switch (action) {
            .letter_a => model.write("a"),
            .letter_b => model.write("b"),
            .space => model.write(" "),
            .enter => model.write("\n"),
            .backspace => model.delete(false),
            .delete => model.delete(true),
            .left => model.side(false, false),
            .right => model.side(true, false),
            .select_left => model.side(false, true),
            .select_right => model.side(true, true),
            .home => model.put(model.row_start(), false),
            .end => model.put(model.row_end(), false),
            .select_home => model.put(model.row_start(), true),
            .select_end => model.put(model.row_end(), true),
            .up => model.move_rows(-1, false),
            .down => model.move_rows(1, false),
            .select_up => model.move_rows(-1, true),
            .select_down => model.move_rows(1, true),
            .text_start => model.put(0, false),
            .text_end => model.put(model.size, false),
            .select_all => {
                model.anchor = 0;
                model.cursor = model.size;
            },
        }
    }

    /// The place that a press takes, with `x` and `y` in points from the start of the text.
    fn offset_at(model: *const Model, x: f32, y: f32) u32 {
        const all = model.rows();
        if (all.real == 0) return 0;
        const row: u32 = @trunc(y / row_height);
        const column = x / letter_width;
        if (row < all.real) return model.offset_in(&all, row, column);
        if (all.count > all.real) return model.size;
        return model.offset_in(&all, all.real - 1, column);
    }

    /// The letter that is there. To the right of a row it is its last one, and not what ends it.
    fn letter_at(model: *const Model, x: f32, y: f32) u32 {
        const all = model.rows();
        if (all.real == 0) return 0;
        const row: u32 = @trunc(y / row_height);
        // Below a break at the very end nothing is written.
        if (row >= all.real and all.count > all.real) return model.size;
        const found = all.items[@min(row, all.real - 1)];
        const column: u32 = @trunc(x / letter_width);
        const is_next = found.has_break or found.end < model.size;
        const last = found.end - 1;
        if (found.start + column <= last) return found.start + column;
        return if (is_next and last > found.start) last - 1 else last;
    }

    /// Letters are one word, and the spaces between two words are another.
    fn word_at(model: *const Model, offset: u32) Range {
        const bytes = model.text();
        if (bytes.len == 0) return .{ .start = 0, .end = 0 };
        const is_end = offset == bytes.len;
        const at = if (is_end) offset - 1 else offset;
        if (bytes[at] == '\n') return .{ .start = offset, .end = offset };
        var start = at;
        while (start > 0 and kind_of(bytes[start - 1]) == kind_of(bytes[at])) start -= 1;
        var end = at;
        while (end < bytes.len and kind_of(bytes[end]) == kind_of(bytes[at])) end += 1;
        return .{ .start = start, .end = end };
    }

    fn kind_of(byte: u8) enum { letter, space, line } {
        return switch (byte) {
            ' ' => .space,
            '\n' => .line,
            else => .letter,
        };
    }

    /// `y` counts from the top of the text, and not from the top of what is seen.
    pub fn press(model: *Model, x: f32, y: f32, presses: Presses, extends: bool) void {
        model.goal = null;
        if (presses == .one) {
            model.hold = null;
            return model.put(model.offset_at(x, y), extends);
        }
        const letter = model.letter_at(x, y);
        const by_words = presses == .two;
        model.hold = .{
            .by_words = by_words,
            .first = if (by_words) model.word_at(letter) else model.line_at(letter),
        };
        model.anchor = model.hold.?.first.start;
        model.cursor = model.hold.?.first.end;
    }

    pub fn drag(model: *Model, x: f32, y: f32) void {
        const hold = model.hold orelse return model.put(model.offset_at(x, y), true);
        model.anchor = hold.first.start;
        model.cursor = hold.first.end;
        if (!hold.by_words) return;
        const word = model.word_at(model.letter_at(x, y));
        if (word.start < hold.first.start) {
            model.anchor = hold.first.end;
            model.cursor = word.start;
        } else model.cursor = @max(word.end, hold.first.end);
    }

    /// How far it is scrolled once the row of the cursor is seen, when it was scrolled to `top`.
    pub fn revealed(model: *const Model, top: u32) u32 {
        const all = model.rows();
        const row = row_of(&all, model.cursor) * row_height;
        return @min(row, @max(top, (row + row_height) -| rows_seen * row_height));
    }

    fn line_at(model: *const Model, offset: u32) Range {
        const bytes = model.text();
        const before = std.mem.lastIndexOfScalar(u8, bytes[0..offset], '\n');
        const after = std.mem.indexOfScalarPos(u8, bytes, offset, '\n');
        return .{
            .start = if (before) |at| @intCast(at + 1) else 0,
            .end = if (after) |at| @intCast(at) else model.size,
        };
    }

    pub fn copy(model: *Model) void {
        const range = model.selection() orelse return;
        model.keep(model.bytes[range[0]..range[1]]);
    }

    /// Something that another program copied.
    pub fn keep(model: *Model, given: []const u8) void {
        @memcpy(model.kept[0..given.len], given);
        model.kept_size = @intCast(given.len);
    }

    pub fn paste(model: *Model) void {
        model.goal = null;
        if (model.kept_size > 0) model.write(model.kept[0..model.kept_size]);
    }

    /// Puts the mark on both sides of what is selected, or takes it away when it is there.
    pub fn surround(model: *Model, mark: []const u8) error{TooLong}!void {
        const range = model.selection() orelse .{ model.cursor, model.cursor };
        const width: u32 = @intCast(mark.len);
        const is_backward = model.cursor < model.anchor;
        const is_there = std.mem.endsWith(u8, model.bytes[0..range[0]], mark) and
            std.mem.startsWith(u8, model.bytes[range[1]..model.size], mark);
        var room: [bytes_max]u8 = undefined;
        const size = range[1] - range[0];
        const inside = room[0..size];
        @memcpy(inside, model.bytes[range[0]..range[1]]);
        var start = range[0];
        if (is_there) {
            start -= width;
            model.replace(start, range[1] + width, inside);
        } else {
            if (model.size + 2 * width > bytes_max) return error.TooLong;
            model.goal = null;
            const before = range[0];
            var whole: [bytes_max]u8 = undefined;
            const joined = whole[0 .. size + 2 * width];
            @memcpy(joined[0..width], mark);
            @memcpy(joined[width..][0..size], inside);
            @memcpy(joined[width + size ..], mark);
            model.replace(before, range[1], joined);
            start += width;
        }
        model.goal = null;
        model.anchor = if (is_backward) start + size else start;
        model.cursor = if (is_backward) start else start + size;
        model.states.arrive(model);
    }

    /// The app puts another text, and nothing before it can be undone.
    pub fn set(model: *Model, given: []const u8) void {
        @memcpy(model.bytes[0..given.len], given);
        model.size = @intCast(given.len);
        model.put(model.size, false);
        model.goal = null;
        model.hold = null;
        model.states = .{};
        model.states.add(model);
        model.changes += 1;
    }

    pub fn save(model: *Model) void {
        model.saved = .{
            .bytes = model.bytes,
            .size = model.size,
            .cursor = model.cursor,
            .anchor = model.anchor,
            .changes = model.changes,
        };
    }

    /// When the text changed after it, also when it is the same again, nothing can be undone.
    pub fn go_back(model: *Model) void {
        const saved = model.saved.?;
        const written = saved.bytes[0..saved.size];
        if (model.changes != saved.changes) model.set(written);
        model.cursor = saved.cursor;
        model.anchor = saved.anchor;
        model.goal = null;
        model.hold = null;
    }

    /// Goes to what the area says that it undid, or did again. It has to be the text of a moment
    /// that there was, with what was selected then. How many letters are one step is its business.
    pub fn go(model: *Model, way: Way, written: []const u8, cursor: u32, anchor: u32) !void {
        model.goal = null;
        const found = try model.states.find(way, written, cursor, anchor) orelse return;
        const state = &model.states.all[found];
        model.states.current = found;
        model.changes += 1;
        model.size = state.size;
        @memcpy(model.bytes[0..state.size], state.bytes[0..state.size]);
        model.cursor = cursor;
        model.anchor = anchor;
    }
};

pub const Way = enum { undo, redo };
pub const Presses = enum { one, two, three };
const Range = struct { start: u32, end: u32 };
const Hold = struct { by_words: bool, first: Range };

/// Every text that there was since the app put one, to know where undoing may go.
const States = struct {
    all: [states_max]State = undefined,
    count: u32 = 0,
    current: u32 = 0,

    const Place = struct { cursor: u32, anchor: u32 };
    const State = struct {
        bytes: [bytes_max]u8,
        size: u32,
        /// Where the change that made it left the cursor, and where the next one found it.
        first: Place,
        last: Place,

        fn is(state: *const State, written: []const u8, place: Place, at: Place) bool {
            return std.mem.eql(u8, state.bytes[0..state.size], written) and
                std.meta.eql(place, at);
        }
    };

    fn add(states: *States, model: *const Model) void {
        if (states.count > 0) states.count = states.current + 1;
        const place: Place = .{ .cursor = model.cursor, .anchor = model.anchor };
        states.all[states.count] = .{
            .bytes = undefined,
            .size = model.size,
            .first = place,
            .last = place,
        };
        @memcpy(states.all[states.count].bytes[0..model.size], model.text());
        states.current = states.count;
        states.count += 1;
    }

    fn arrive(states: *States, model: *const Model) void {
        states.all[states.current].first = .{ .cursor = model.cursor, .anchor = model.anchor };
    }

    fn leave(states: *States, model: *const Model) void {
        states.all[states.current].last = .{ .cursor = model.cursor, .anchor = model.anchor };
    }

    /// Null when nothing changed, because there is nothing to undo or to do again.
    fn find(
        states: *const States,
        way: Way,
        written: []const u8,
        cursor: u32,
        anchor: u32,
    ) error{ NothingUndone, NeverThere }!?u32 {
        const place: Place = .{ .cursor = cursor, .anchor = anchor };
        switch (way) {
            .undo => {
                var index = states.current;
                while (index > 0) {
                    index -= 1;
                    const state = &states.all[index];
                    if (state.is(written, state.last, place)) return index;
                }
            },
            .redo => for (states.current + 1..states.count) |index| {
                const state = &states.all[index];
                if (state.is(written, state.first, place)) return @intCast(index);
            },
        }
        const now = &states.all[states.current];
        if (!std.mem.eql(u8, now.bytes[0..now.size], written)) return error.NeverThere;
        const has_more = switch (way) {
            // The oldest ones are forgotten, but never the last one.
            .undo => states.current > 0 and states.current + 1 == states.count,
            .redo => states.current + 1 < states.count,
        };
        return if (has_more) error.NothingUndone else null;
    }
};
