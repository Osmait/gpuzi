//! Which parts of a store are free, for things of any size that come and go in any order. What is
//! given back stays as a hole, and the next one goes to the first hole where it fits. So giving one
//! back costs nothing of what the others are.
//!
//! When there is enough free but not together, whoever has the store joins it with `join`.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const Room = struct {
    capacity: u32,
    /// From here on all is free.
    end: u32 = 0,
    /// Of all that is taken.
    used: u32 = 0,
    /// In order, and never two that touch. None touches `end` either.
    holes: []Span,
    hole_count: u32 = 0,
    /// How many there were before the last `join`.
    joined_count: u32 = 0,

    pub const Span = struct {
        start: u32,
        size: u32,

        fn end(span: Span) u32 {
            return span.start + span.size;
        }
    };

    /// `count_max` is how many things there may be. Each hole is before one of them, so there are
    /// never more holes.
    pub fn init(
        allocator: std.mem.Allocator,
        capacity: u32,
        count_max: u32,
    ) std.mem.Allocator.Error!Room {
        return .{ .capacity = capacity, .holes = try stdx.reserve(allocator, Span, count_max) };
    }

    pub fn deinit(room: *Room, allocator: std.mem.Allocator) void {
        stdx.release(allocator, room.holes);
        room.* = undefined;
    }

    pub fn free(room: *const Room) u32 {
        return room.capacity - room.used;
    }

    /// The first place for so much. Null when it is not free, or not together. It is still free
    /// until `take`.
    pub fn find(room: *const Room, size: u32) ?u32 {
        for (room.holes[0..room.hole_count]) |hole| if (hole.size >= size) return hole.start;
        return if (room.capacity - room.end >= size) room.end else null;
    }

    /// The most that is free together, for what is only known how large it is afterwards.
    pub fn largest(room: *const Room) Span {
        var most: Span = .{ .start = room.end, .size = room.capacity - room.end };
        for (room.holes[0..room.hole_count]) |hole| if (hole.size > most.size) {
            most = hole;
        };
        return most;
    }

    /// `start` is where something free starts.
    pub fn take(room: *Room, start: u32, size: u32) void {
        if (size == 0) return;
        room.used += size;
        if (start == room.end) {
            assert(size <= room.capacity - room.end);
            room.end += size;
            return;
        }
        const index = room.holes_before(start);
        assert(index < room.hole_count);
        const hole = &room.holes[index];
        assert(hole.start == start);
        assert(hole.size >= size);
        hole.start += size;
        hole.size -= size;
        if (hole.size == 0) room.remove(index);
    }

    pub fn give_back(room: *Room, start: u32, size: u32) void {
        if (size == 0) return;
        assert(size <= room.used);
        assert(start + size <= room.end);
        room.used -= size;
        const index = room.holes_before(start);
        const joins_last = index > 0 and room.holes[index - 1].end() == start;
        const joins_next = index < room.hole_count and room.holes[index].start == start + size;
        assert(index == 0 or room.holes[index - 1].end() <= start);
        assert(index == room.hole_count or start + size <= room.holes[index].start);
        if (start + size == room.end) {
            room.end = start;
            if (joins_last) {
                room.end = room.holes[index - 1].start;
                room.hole_count -= 1;
            }
        } else if (joins_last) {
            room.holes[index - 1].size += size;
            if (joins_next) {
                room.holes[index - 1].size += room.holes[index].size;
                room.remove(index);
            }
        } else if (joins_next) {
            room.holes[index].start = start;
            room.holes[index].size += size;
        } else {
            const after = room.holes[index..room.hole_count];
            @memmove(room.holes[index + 1 ..][0..after.len], after);
            room.holes[index] = .{ .start = start, .size = size };
            room.hole_count += 1;
        }
    }

    /// Moves all that is taken together, each thing once. `items` is the store. Whoever keeps where
    /// things are asks `joined` for each one, before anything else changes here.
    pub fn join(room: *Room, comptime Item: type, items: []Item) void {
        assert(items.len >= room.capacity);
        const holes = room.holes[0..room.hole_count];
        var moved: u32 = 0;
        for (holes, 0..) |*hole, index| {
            const next = if (index + 1 < holes.len) holes[index + 1].start else room.end;
            const some = items[hole.end()..next];
            moved += hole.size;
            @memmove(items[hole.end() - moved ..][0..some.len], some);
            // From now on it says how far what follows it went.
            hole.size = moved;
        }
        room.end -= moved;
        assert(room.end == room.used);
        room.joined_count = room.hole_count;
        room.hole_count = 0;
    }

    /// Where something is that started there before `join`.
    pub fn joined(room: *const Room, start: u32) u32 {
        assert(room.hole_count == 0);
        const holes = room.holes[0..room.joined_count];
        const index = before(holes, start);
        return if (index == 0) start else start - holes[index - 1].size;
    }

    fn remove(room: *Room, index: u32) void {
        const after = room.holes[index + 1 .. room.hole_count];
        @memmove(room.holes[index..][0..after.len], after);
        room.hole_count -= 1;
    }

    fn holes_before(room: *const Room, start: u32) u32 {
        return before(room.holes[0..room.hole_count], start);
    }

    /// How many start before this.
    fn before(holes: []const Span, start: u32) u32 {
        var low: u32 = 0;
        var high: u32 = @intCast(holes.len);
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (holes[middle].start < start) low = middle + 1 else high = middle;
        }
        return low;
    }
};

test "room: exactly full, one too many, and holes that touch are one" {
    const allocator = std.testing.allocator;
    var room: Room = try .init(allocator, 40, 4);
    defer room.deinit(allocator);
    for (0..4) |index| {
        try std.testing.expectEqual(@as(u32, @intCast(index * 10)), room.find(10));
        room.take(room.find(10).?, 10);
    }
    try std.testing.expectEqual(null, room.find(1));
    room.give_back(0, 10);
    room.give_back(20, 10);
    try std.testing.expectEqual(2, room.hole_count);
    try std.testing.expectEqual(null, room.find(11));
    room.give_back(10, 10);
    try std.testing.expectEqual(1, room.hole_count);
    try std.testing.expectEqual(0, room.find(30));
    // What is left of a hole is still one, and the last thing takes the hole before it along.
    room.take(0, 25);
    try std.testing.expectEqual(25, room.find(5));
    room.give_back(30, 10);
    try std.testing.expectEqual(0, room.hole_count);
    try std.testing.expectEqual(25, room.end);
    room.give_back(0, 25);
    try std.testing.expectEqual(0, room.used + room.end);
}

test "room: things come and go against a store that knows who has each place" {
    const allocator = std.testing.allocator;
    const count_max = 9;
    var room: Room = try .init(allocator, 64, count_max);
    defer room.deinit(allocator);
    var store: [64]u8 = @splat(0);
    var spans: [count_max]Room.Span = @splat(.{ .start = 0, .size = 0 });
    var prng: stdx.Prng = .init(148);
    var join_count: u32 = 0;
    for (0..20_000) |_| {
        const index = prng.below(count_max);
        const name: u8 = @intCast(index + 1);
        const span = &spans[index];
        if (span.size > 0) {
            const own = store[span.start..][0..span.size];
            try std.testing.expect(std.mem.allEqual(u8, own, name));
            @memset(own, 0);
            room.give_back(span.start, span.size);
            span.size = 0;
        } else {
            const size = prng.between(1, 20);
            const start = room.find(size) orelse start: {
                if (size > room.free()) continue;
                room.join(u8, &store);
                for (&spans) |*other| if (other.size > 0) {
                    other.start = room.joined(other.start);
                };
                @memset(store[room.end..], 0);
                join_count += 1;
                break :start room.find(size).?;
            };
            try std.testing.expect(std.mem.allEqual(u8, store[start..][0..size], 0));
            room.take(start, size);
            @memset(store[start..][0..size], name);
            span.* = .{ .start = start, .size = size };
        }
        const taken = store.len - std.mem.countScalar(u8, &store, 0);
        try std.testing.expectEqual(taken, room.used);
    }
    try std.testing.expect(join_count > 100);
}
