//! The rules of UAX #9 that look at what is around a character: W1 to W7 for numbers and marks, N0
//! to N2 for brackets, spaces and punctuation. They work on one isolating run sequence, which is
//! the characters that see each other: what is inside an isolate does not see what is around it.

const std = @import("std");
const stdx = @import("stdx");
const properties = @import("properties.zig");
const assert = stdx.assert;

const BidiClass = properties.BidiClass;

const none = std.math.maxInt(u32);
/// BD16 gives this number. With more open at the same time, no bracket of the sequence has a pair.
const brackets_max = 63;

pub const Sequence = struct {
    /// Marks a bracket that opens, in `partners`.
    pub const opens = 1 << 16;
    /// So that a position fits in `Pair`.
    pub const length_max = 1 << 30;

    /// What an opening bracket knows of the text up to the one that closes it.
    pub const Pair = packed struct(u32) {
        /// 0 when nothing closes it, because no bracket closes at the start.
        closing: u30,
        has_left: bool,
        has_right: bool,
    };

    /// The characters of the sequence, in order. Positions refer to this list.
    indexes: []const u32,
    pairs: []Pair,
    classes: []const BidiClass,
    types: []BidiClass,
    partners: []const u32,
    /// `l` or `r`, all three of them.
    embedding: BidiClass,
    start: BidiClass,
    end: BidiClass,

    /// Leaves only `l`, `r`, `en` and `an` in the types.
    pub fn resolve(sequence: Sequence) void {
        assert(sequence.indexes.len > 0);
        assert(sequence.pairs.len == sequence.indexes.len);
        sequence.resolve_strong();
        sequence.resolve_separators();
        sequence.resolve_numbers();
        if (sequence.find_pairs()) sequence.resolve_brackets();
        sequence.resolve_neutrals();
    }

    fn at(sequence: Sequence, position: usize) *BidiClass {
        return &sequence.types[sequence.indexes[position]];
    }

    /// W1 to W3: marks follow what they are on, and numbers after Arabic letters are Arabic.
    fn resolve_strong(sequence: Sequence) void {
        var before = sequence.start;
        var strong = sequence.start;
        for (sequence.indexes) |index| {
            const kind = &sequence.types[index];
            if (kind.* == .nsm) {
                kind.* = switch (before) {
                    .lri, .rli, .fsi, .pdi => .on,
                    else => before,
                };
            }
            before = kind.*;
            switch (kind.*) {
                .l, .r => strong = kind.*,
                .al => {
                    strong = .al;
                    kind.* = .r;
                },
                .en => if (strong == .al) {
                    kind.* = .an;
                },
                else => {},
            }
        }
    }

    /// W4: one separator between two numbers of the same kind is part of them.
    fn resolve_separators(sequence: Sequence) void {
        const count = sequence.indexes.len;
        if (count < 3) return;
        for (1..count - 1) |position| {
            const kind = sequence.at(position);
            if (kind.* != .es and kind.* != .cs) continue;
            const before = sequence.at(position - 1).*;
            if (before != sequence.at(position + 1).*) continue;
            if (before == .en or (before == .an and kind.* == .cs)) kind.* = before;
        }
    }

    /// W5 to W7: signs such as `%` next to a number are part of it, the others are neutral, and
    /// numbers after a letter from left to right are like that letter.
    fn resolve_numbers(sequence: Sequence) void {
        const count = sequence.indexes.len;
        var strong = sequence.start;
        var after_number = false;
        var position: usize = 0;
        while (position < count) {
            const first = position;
            const kind = sequence.at(position).*;
            position += 1;
            if (kind == .et) {
                while (position < count and sequence.at(position).* == .et) position += 1;
                const before_number = position < count and sequence.at(position).* == .en;
                after_number = after_number or before_number;
            } else {
                after_number = kind == .en;
            }
            const number: BidiClass = if (strong == .l) .l else .en;
            const resolved: BidiClass = switch (kind) {
                .et => if (after_number) number else .on,
                .en => number,
                .es, .cs => .on,
                else => kind,
            };
            if (resolved == .l or resolved == .r) strong = resolved;
            for (first..position) |each| sequence.at(each).* = resolved;
        }
    }

    const Open = struct { pair: u32, position: u32, has_left: bool, has_right: bool };

    /// BD16: which bracket closes which. It also finds out what is inside each pair, so nothing
    /// is read again for each of them. False when there are no pairs.
    fn find_pairs(sequence: Sequence) bool {
        var stack: [brackets_max]Open = undefined;
        var depth: u32 = 0;
        var found = false;
        for (sequence.indexes, 0..) |index, position| {
            switch (sequence.types[index]) {
                .l => if (depth > 0) {
                    stack[depth - 1].has_left = true;
                },
                .r, .en, .an => if (depth > 0) {
                    stack[depth - 1].has_right = true;
                },
                else => {},
            }
            const bracket = sequence.bracket_at(index) orelse continue;
            if (bracket & opens != 0) {
                if (depth == brackets_max) return false;
                sequence.pairs[position] = .{ .closing = 0, .has_left = false, .has_right = false };
                stack[depth] = .{
                    .pair = bracket & ~@as(u32, opens),
                    .position = @intCast(position),
                    .has_left = false,
                    .has_right = false,
                };
                depth += 1;
                continue;
            }
            const match = for (0..depth) |distance| {
                if (stack[depth - 1 - distance].pair == bracket) break depth - 1 - distance;
            } else continue;
            var inside = stack[match];
            for (stack[match + 1 .. depth]) |open| {
                inside.has_left = inside.has_left or open.has_left;
                inside.has_right = inside.has_right or open.has_right;
            }
            sequence.pairs[inside.position] = .{
                .closing = @intCast(position),
                .has_left = inside.has_left,
                .has_right = inside.has_right,
            };
            found = true;
            depth = @intCast(match);
            if (depth == 0) continue;
            const around = &stack[depth - 1];
            around.has_left = around.has_left or inside.has_left;
            around.has_right = around.has_right or inside.has_right;
        }
        return found;
    }

    /// Null for what is not a bracket, or was one until its type changed (BD14 and BD15).
    fn bracket_at(sequence: Sequence, index: u32) ?u32 {
        if (sequence.types[index] != .on or sequence.classes[index] != .on) return null;
        const partner = sequence.partners[index];
        return if (partner == none) null else partner;
    }

    /// N0. The pairs go in the order of the brackets that open them. All that comes before one is
    /// already resolved when its turn comes.
    fn resolve_brackets(sequence: Sequence) void {
        var strong = sequence.start;
        for (sequence.indexes, 0..) |index, position| {
            if (sequence.bracket_at(index)) |bracket| {
                const pair = sequence.pairs[position];
                if (bracket & opens != 0 and pair.closing > 0) {
                    const is_left = sequence.embedding == .l;
                    const has_same = if (is_left) pair.has_left else pair.has_right;
                    const has_other = if (is_left) pair.has_right else pair.has_left;
                    if (has_same) {
                        sequence.set_pair(position, sequence.embedding);
                    } else if (has_other) {
                        sequence.set_pair(position, strong);
                    }
                }
            }
            strong = strong_of(sequence.types[index]) orelse strong;
        }
    }

    fn set_pair(sequence: Sequence, opening: usize, direction: BidiClass) void {
        assert(direction == .l or direction == .r);
        for ([_]usize{ opening, sequence.pairs[opening].closing }) |bracket| {
            sequence.at(bracket).* = direction;
            // The marks on a bracket go with it.
            for (sequence.indexes[bracket + 1 ..]) |index| {
                if (sequence.classes[index] != .nsm) break;
                sequence.types[index] = direction;
            }
        }
    }

    /// Numbers count as text from right to left, for what is around them.
    fn strong_of(kind: BidiClass) ?BidiClass {
        return switch (kind) {
            .l => .l,
            .r, .en, .an => .r,
            else => null,
        };
    }

    /// N1 and N2: neutrals follow the text on both sides when it agrees.
    fn resolve_neutrals(sequence: Sequence) void {
        var before = sequence.start;
        var first: usize = 0;
        for (sequence.indexes, 0..) |index, position| {
            const strong = strong_of(sequence.types[index]) orelse continue;
            sequence.set_neutrals(first, position, before, strong);
            before = strong;
            first = position + 1;
        }
        sequence.set_neutrals(first, sequence.indexes.len, before, sequence.end);
    }

    fn set_neutrals(
        sequence: Sequence,
        first: usize,
        end: usize,
        before: BidiClass,
        after: BidiClass,
    ) void {
        const direction = if (before == after) before else sequence.embedding;
        for (first..end) |position| sequence.at(position).* = direction;
    }
};
