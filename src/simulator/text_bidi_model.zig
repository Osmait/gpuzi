//! UAX #9 one rule after the other, as the standard writes it. Each rule goes over the text again
//! and searches from the start, so this is slow and easy to compare with the standard.
//!
//! Nothing here comes from `src/text`.

const std = @import("std");
const stdx = @import("stdx");
const Letter = @import("text_letters.zig").Letter;
const assert = stdx.assert;

pub const length_max = 1_024;
const depth_max = 125;

const Class = @FieldType(Letter, "bidi");

fn is(class: Class, comptime list: []const Class) bool {
    return std.mem.indexOfScalar(Class, list, class) != null;
}

const Status = struct { level: u8, override: ?Class, isolate: bool };

pub const Model = struct {
    text: []const Letter = &.{},
    /// As the rules change them.
    types: [length_max]Class = undefined,
    levels: [length_max]u8 = undefined,
    level: u8 = 0,
    /// What X9 leaves of one isolating run sequence.
    sequence: [length_max]u32 = undefined,
    count: u32 = 0,
    start: Class = .l,
    end: Class = .l,
    /// Whether X5 ever refused to go deeper.
    overflowed: bool = false,
    /// Whether BD16 ever ran out of room.
    brackets_overflowed: bool = false,

    /// `level` is null when the text decides.
    pub fn resolve(model: *Model, text: []const Letter, level: ?u8) void {
        assert(text.len <= length_max);
        model.* = .{ .text = text };
        model.level = level orelse model.first_strong(0, text.len);
        for (text, 0..) |letter, index| model.types[index] = letter.bidi;
        model.resolve_explicit();
        // X10: the level after the explicit rules decides the sequences, so it is kept apart.
        const explicit = model.levels;
        for (0..text.len) |index| {
            if (!model.starts_sequence(&explicit, index)) continue;
            model.find_sequence(&explicit, index);
            model.resolve_weak();
            model.resolve_brackets(explicit[index]);
            model.resolve_neutral(explicit[index]);
        }
        for (0..text.len) |index| {
            if (is_removed(text[index].bidi)) continue;
            const is_odd = explicit[index] % 2 == 1;
            const up: u8 = switch (model.types[index]) {
                .l => if (is_odd) 1 else 0,
                .r => if (is_odd) 0 else 1,
                .an, .en => if (is_odd) 1 else 2,
                else => unreachable,
            };
            model.levels[index] = explicit[index] + up;
        }
    }

    pub fn is_removed(class: Class) bool {
        return is(class, &.{ .rle, .lre, .rlo, .lro, .pdf, .bn });
    }

    fn is_isolate(class: Class) bool {
        return is(class, &.{ .lri, .rli, .fsi });
    }

    /// BD9. The end of the text when nothing closes it.
    fn closing_of(model: *const Model, opening: usize) usize {
        var depth: u32 = 1;
        for (opening + 1..model.text.len) |index| {
            if (is_isolate(model.text[index].bidi)) depth += 1;
            if (model.text[index].bidi == .pdi) depth -= 1;
            if (depth == 0) return index;
        }
        return model.text.len;
    }

    /// The isolate that this PDI closes.
    fn opening_of(model: *const Model, closing: usize) ?usize {
        var depth: u32 = 1;
        var index = closing;
        while (index > 0) {
            index -= 1;
            if (model.text[index].bidi == .pdi) depth += 1;
            if (is_isolate(model.text[index].bidi)) depth -= 1;
            if (depth == 0) return index;
        }
        return null;
    }

    /// P2 and P3.
    fn first_strong(model: *const Model, first: usize, end: usize) u8 {
        var index = first;
        while (index < end) : (index += 1) {
            const class = model.text[index].bidi;
            if (class == .l) return 0;
            if (class == .r or class == .al) return 1;
            if (is_isolate(class)) index = model.closing_of(index);
        }
        return 0;
    }

    /// X1 to X8.
    fn resolve_explicit(model: *Model) void {
        var stack: [depth_max + 2]Status = undefined;
        stack[0] = .{ .level = model.level, .override = null, .isolate = false };
        var depth: u32 = 1;
        var overflow_isolates: u32 = 0;
        var overflow_embeddings: u32 = 0;
        var valid_isolates: u32 = 0;
        for (model.text, 0..) |letter, index| {
            var class = letter.bidi;
            if (class == .fsi) {
                const is_right = model.first_strong(index + 1, model.closing_of(index)) == 1;
                class = if (is_right) .rli else .lri;
            }
            if (class == .pdi) {
                if (overflow_isolates > 0) {
                    overflow_isolates -= 1;
                } else if (valid_isolates > 0) {
                    overflow_embeddings = 0;
                    while (!stack[depth - 1].isolate) depth -= 1;
                    depth -= 1;
                    valid_isolates -= 1;
                }
            }
            const last = stack[depth - 1];
            model.levels[index] = if (class == .b) model.level else last.level;
            if (!is_removed(class) and class != .b) {
                if (last.override) |override| model.types[index] = override;
            }
            if (class == .pdf and overflow_isolates == 0) {
                if (overflow_embeddings > 0) {
                    overflow_embeddings -= 1;
                } else if (!last.isolate and depth >= 2) {
                    depth -= 1;
                }
            }
            if (!is(class, &.{ .rle, .lre, .rlo, .lro, .rli, .lri })) continue;
            const goes_right = is(class, &.{ .rle, .rlo, .rli });
            const isolates = is_isolate(class);
            var level = last.level + 1;
            if ((level % 2 == 1) != goes_right) level += 1;
            if (level <= depth_max and overflow_isolates == 0 and overflow_embeddings == 0) {
                if (isolates) valid_isolates += 1;
                stack[depth] = .{ .level = level, .isolate = isolates, .override = switch (class) {
                    .rlo => .r,
                    .lro => .l,
                    else => null,
                } };
                depth += 1;
            } else {
                model.overflowed = true;
                if (isolates) {
                    overflow_isolates += 1;
                } else if (overflow_isolates == 0) {
                    overflow_embeddings += 1;
                }
            }
        }
    }

    /// The next or the previous character that X9 leaves.
    fn neighbor(model: *const Model, from: usize, forwards: bool) ?usize {
        var index = from;
        while (if (forwards) index + 1 < model.text.len else index > 0) {
            index = if (forwards) index + 1 else index - 1;
            if (!is_removed(model.text[index].bidi)) return index;
        }
        return null;
    }

    /// BD13: a level run that does not start by closing an isolate.
    fn starts_sequence(model: *const Model, levels: []const u8, index: usize) bool {
        if (is_removed(model.text[index].bidi)) return false;
        if (model.neighbor(index, false)) |before| {
            if (levels[before] == levels[index]) return false;
        }
        return model.text[index].bidi != .pdi or model.opening_of(index) == null;
    }

    fn find_sequence(model: *Model, levels: []const u8, first: usize) void {
        const level = levels[first];
        var last = first;
        model.count = 0;
        while (true) {
            model.sequence[model.count] = @intCast(last);
            model.count += 1;
            if (model.neighbor(last, true)) |next| {
                if (levels[next] == level) {
                    last = next;
                    continue;
                }
            }
            if (!is_isolate(model.text[last].bidi)) break;
            const closing = model.closing_of(last);
            if (closing == model.text.len) break;
            last = closing;
        }
        const before = if (model.neighbor(first, false)) |index| levels[index] else model.level;
        var after = if (model.neighbor(last, true)) |index| levels[index] else model.level;
        if (is_isolate(model.text[last].bidi)) after = model.level;
        model.start = if (@max(before, level) % 2 == 0) .l else .r;
        model.end = if (@max(after, level) % 2 == 0) .l else .r;
    }

    fn at(model: *Model, position: usize) *Class {
        return &model.types[model.sequence[position]];
    }

    /// The first of `list` before that position, or the start of the sequence.
    fn search_back(model: *Model, from: usize, comptime list: []const Class) Class {
        var position = from;
        while (position > 0) {
            position -= 1;
            if (is(model.at(position).*, list)) return model.at(position).*;
        }
        return model.start;
    }

    /// W1 to W7, each one over the whole sequence before the next.
    fn resolve_weak(model: *Model) void {
        const count = model.count;
        for (0..count) |position| {
            if (model.at(position).* != .nsm) continue;
            const before = if (position == 0) model.start else model.at(position - 1).*;
            model.at(position).* = if (is_isolate(before) or before == .pdi) .on else before;
        }
        for (0..count) |position| {
            if (model.at(position).* != .en) continue;
            if (model.search_back(position, &.{ .r, .l, .al }) == .al) model.at(position).* = .an;
        }
        for (0..count) |position| {
            if (model.at(position).* == .al) model.at(position).* = .r;
        }
        for (1..@max(count, 2) - 1) |position| {
            const before = model.at(position - 1).*;
            const after = model.at(position + 1).*;
            const kind = model.at(position);
            if (kind.* == .es and before == .en and after == .en) kind.* = .en;
            if (kind.* == .cs and before == .en and after == .en) kind.* = .en;
            if (kind.* == .cs and before == .an and after == .an) kind.* = .an;
        }
        for (0..count) |position| {
            if (model.at(position).* != .et) continue;
            var end = position;
            while (end < count and model.at(end).* == .et) end += 1;
            const is_after = position > 0 and model.at(position - 1).* == .en;
            const is_before = end < count and model.at(end).* == .en;
            if (is_after or is_before) model.at(position).* = .en;
        }
        for (0..count) |position| {
            if (is(model.at(position).*, &.{ .es, .et, .cs })) model.at(position).* = .on;
        }
        for (0..count) |position| {
            if (model.at(position).* != .en) continue;
            if (model.search_back(position, &.{ .r, .l }) == .l) model.at(position).* = .l;
        }
    }

    const Pair = struct { opening: u32, closing: u32 };

    /// BD16. Empty when more than 63 are open at the same time.
    fn find_pairs(model: *Model, storage: []Pair) []Pair {
        var stack: [63]struct { bracket: i8, position: u32 } = undefined;
        var depth: usize = 0;
        var count: u32 = 0;
        for (0..model.count) |position| {
            const bracket = model.text[model.sequence[position]].bracket;
            if (model.at(position).* != .on or bracket == 0) continue;
            if (bracket > 0) {
                if (depth == stack.len) {
                    model.brackets_overflowed = true;
                    return storage[0..0];
                }
                stack[depth] = .{ .bracket = bracket, .position = @intCast(position) };
                depth += 1;
                continue;
            }
            var below = depth;
            while (below > 0) : (below -= 1) {
                if (stack[below - 1].bracket != -bracket) continue;
                const opening = stack[below - 1].position;
                storage[count] = .{ .opening = opening, .closing = @intCast(position) };
                count += 1;
                depth = below - 1;
                break;
            }
        }
        std.mem.sort(Pair, storage[0..count], {}, struct {
            fn less_than(_: void, left: Pair, right: Pair) bool {
                return left.opening < right.opening;
            }
        }.less_than);
        return storage[0..count];
    }

    fn strong(class: Class) ?Class {
        if (class == .l) return .l;
        return if (is(class, &.{ .r, .en, .an })) .r else null;
    }

    /// N0.
    fn resolve_brackets(model: *Model, level: u8) void {
        var storage: [length_max / 2]Pair = undefined;
        const embedding: Class = if (level % 2 == 0) .l else .r;
        for (model.find_pairs(&storage)) |pair| {
            var has_same = false;
            var has_other = false;
            for (pair.opening + 1..pair.closing) |position| {
                const inside = strong(model.at(position).*) orelse continue;
                if (inside == embedding) has_same = true else has_other = true;
            }
            if (!has_same and !has_other) continue;
            var direction = embedding;
            if (!has_same) {
                const before = model.search_back(pair.opening, &.{ .l, .r, .en, .an });
                direction = strong(before).?;
            }
            for ([_]usize{ pair.opening, pair.closing }) |bracket| {
                model.at(bracket).* = direction;
                for (bracket + 1..model.count) |position| {
                    if (model.text[model.sequence[position]].bidi != .nsm) break;
                    model.at(position).* = direction;
                }
            }
        }
    }

    /// N1 and N2.
    fn resolve_neutral(model: *Model, level: u8) void {
        for (0..model.count) |position| {
            if (strong(model.at(position).*) != null) continue;
            const before = strong(model.search_back(position, &.{ .l, .r, .en, .an })).?;
            const after = for (position + 1..model.count) |next| {
                if (strong(model.at(next).*)) |found| break found;
            } else model.end;
            const embedding: Class = if (level % 2 == 0) .l else .r;
            model.at(position).* = if (before == after) before else embedding;
        }
    }

    /// L1 and L2 for the characters from `first` to `end`: what is seen, from left to right. What
    /// X9 removes is left out. Returns how many there are.
    pub fn order(model: *const Model, first: usize, end: usize, seen: []u32, levels: []u8) u32 {
        for (first..end) |index| {
            levels[index] = model.levels[index];
            const goes_back = for (index..end) |next| {
                const class = model.text[next].bidi;
                if (is(class, &.{ .s, .b })) break true;
                if (is_removed(class)) continue;
                if (!is(class, &.{ .ws, .fsi, .lri, .rli, .pdi })) break false;
            } else true;
            if (goes_back) levels[index] = model.level;
        }
        var count: u32 = 0;
        var highest: u8 = 0;
        var lowest_odd: u8 = std.math.maxInt(u8);
        for (first..end) |index| {
            if (is_removed(model.text[index].bidi)) continue;
            seen[count] = @intCast(index);
            count += 1;
            highest = @max(highest, levels[index]);
            if (levels[index] % 2 == 1) lowest_odd = @min(lowest_odd, levels[index]);
        }
        var level = highest;
        while (level >= lowest_odd) : (level -= 1) {
            var start: usize = 0;
            while (start < count) : (start += 1) {
                var stop = start;
                while (stop < count and levels[seen[stop]] >= level) stop += 1;
                if (stop == start) continue;
                std.mem.reverse(u32, seen[start..stop]);
                start = stop;
            }
        }
        return count;
    }
};
