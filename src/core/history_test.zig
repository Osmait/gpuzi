//! Going from moment to moment. That everything is as it was then is checked by the system
//! `entities` of the simulator. Here is what that costs, and where the data of the dead is freed.

const std = @import("std");
const core = @import("core.zig");
const stdx = @import("stdx");
const allocator = std.testing.allocator;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const Note = struct {
    state: struct { value: u32 },
    data: struct { freed_count: *u32 },

    pub fn deinit(note: *Note) void {
        note.data.freed_count.* += 1;
        note.* = undefined;
    }
};

const notes_max = 1_000;

test "history: going to another moment looks at each entity a few times, however many there are" {
    var store: core.Store = try .init(allocator, &.{.of(Note, notes_max)});
    defer store.deinit(allocator);
    var history: core.History = try .init(allocator, .{ .graves_max = notes_max }, &store);
    defer history.deinit(allocator, &store);
    store.history = &history;
    var freed_count: u32 = 0;
    var notes: [notes_max]core.Entity(Note) = undefined;

    // Without any, with all of them, with other values, and without them again.
    history.remember(&store, 0);
    for (&notes, 0..) |*note, value| note.* = try store.create(Note, .{
        .state = .{ .value = @intCast(value) },
        .data = .{ .freed_count = &freed_count },
    });
    history.remember(&store, 0);
    for (notes) |note| {
        const lease = store.lease(note).?;
        defer lease.release();
        lease.value.state.value += 1;
    }
    history.remember(&store, 0);
    for (notes) |note| try expect(store.destroy(note));
    history.remember(&store, 0);
    try expect_equal(4, history.count);

    for ([_]u32{ 3, 2, 1, 2, 0, 1, 3, 0, 2, 3 }) |index| {
        const before = history.looked_count;
        try expect(history.show(&store, index));
        try expect(history.looked_count - before <= 8 * notes_max);
        for (notes, 0..) |note, value| {
            const read = store.read(note);
            try expect_equal(index == 1 or index == 2, read != null);
            if (read) |found| try expect_equal(value + index - 1, found.state.value);
        }
        try expect_equal(0, freed_count);
    }

    // What came after the moment that is seen is forgotten, with all that only it had.
    try expect(history.show(&store, 0));
    const before = history.looked_count;
    history.go_on(&store);
    try expect(history.looked_count - before <= 8 * notes_max);
    try expect_equal(notes_max, freed_count);
    try expect_equal(0, history.grave_count);
}

test "history: one that was made after every moment is freed when the app goes on from the last" {
    var store: core.Store = try .init(allocator, &.{.of(Note, 1)});
    defer store.deinit(allocator);
    var history: core.History = try .init(allocator, .{}, &store);
    defer history.deinit(allocator, &store);
    store.history = &history;
    var freed_count: u32 = 0;
    history.remember(&store, 0);
    const note = try store.create(Note, .{
        .state = .{ .value = 1 },
        .data = .{ .freed_count = &freed_count },
    });
    try expect(history.show(&store, 0));
    try expect_equal(null, store.read(note));
    try expect_equal(0, freed_count);
    history.go_on(&store);
    try expect_equal(1, freed_count);
}

/// Its data points into itself, as an allocator over its own memory does.
const Knot = struct {
    state: struct { value: u32 },
    data: struct { counts: *Counts, room: [40]u8 = undefined, end: ?*u8 = null },

    const Counts = struct { freed: u32 = 0, freed_elsewhere: u32 = 0 };

    pub fn deinit(knot: *Knot) void {
        const is_elsewhere = knot.data.end != &knot.data.room[39] or knot.data.room[39] != 7;
        knot.data.counts.freed_elsewhere += @intFromBool(is_elsewhere);
        knot.data.counts.freed += 1;
        knot.* = undefined;
    }

    fn tie(store: *core.Store, counts: *Counts, value: u32) !core.Entity(Knot) {
        const knot = try store.create(Knot, .{
            .state = .{ .value = value },
            .data = .{ .counts = counts },
        });
        const lease = store.lease(knot).?;
        defer lease.release();
        lease.value.data.end = &lease.value.data.room[39];
        lease.value.data.end.?.* = 7;
        return knot;
    }
};

test "history: the data of the dead is freed where it was, also when another one is there now" {
    var store: core.Store = try .init(allocator, &.{.of(Knot, 2)});
    defer store.deinit(allocator);
    var history: core.History = try .init(allocator, .{ .moments_max = 2 }, &store);
    defer history.deinit(allocator, &store);
    store.history = &history;
    var counts: Knot.Counts = .{};
    const first = try Knot.tie(&store, &counts, 1);
    const second = try Knot.tie(&store, &counts, 2);
    history.remember(&store, 0);
    try expect(store.destroy(first));
    try expect(store.destroy(second));
    // Only one of the two places is taken again.
    const third = try Knot.tie(&store, &counts, 3);
    try expect_equal(0, counts.freed);
    history.remember(&store, 0);
    const lease = store.lease(third).?;
    lease.value.state.value = 4;
    lease.release();
    // The oldest moment leaves, and with it the two that only it had.
    history.remember(&store, 0);
    try expect_equal(2, counts.freed);
    try expect_equal(4, store.read(third).?.state.value);
    try expect(store.destroy(third));
    history.forget_all(&store);
    try expect_equal(3, counts.freed);
    try expect_equal(0, counts.freed_elsewhere);
}

test "history: destroying many looks at none of the others" {
    var store: core.Store = try .init(allocator, &.{.of(Note, 2 * notes_max)});
    defer store.deinit(allocator);
    var history: core.History = try .init(allocator, .{ .graves_max = notes_max }, &store);
    defer history.deinit(allocator, &store);
    store.history = &history;
    var freed_count: u32 = 0;
    var notes: [2 * notes_max]core.Entity(Note) = undefined;
    for (&notes) |*note| note.* = try create_note(&store, &freed_count);
    history.remember(&store, 0);
    const before = history.looked_count;
    // They live after others, which is where they would be found last.
    for (notes[notes_max..]) |note| try expect(store.destroy(note));
    try expect_equal(before, history.looked_count);
    try expect_equal(0, freed_count);
    try expect_equal(notes_max, history.grave_count);
}

fn create_note(store: *core.Store, freed_count: *u32) !core.Entity(Note) {
    return store.create(Note, .{
        .state = .{ .value = 1 },
        .data = .{ .freed_count = freed_count },
    });
}

test "history: the data of the dead is kept only when some moment has them" {
    var store: core.Store = try .init(allocator, &.{.of(Note, 1)});
    defer store.deinit(allocator);
    var history: core.History = try .init(allocator, .{}, &store);
    defer history.deinit(allocator, &store);
    store.history = &history;
    var freed_count: u32 = 0;
    // Before the first moment, and between two of them.
    try expect(store.destroy(try create_note(&store, &freed_count)));
    try expect_equal(1, freed_count);
    const first = try create_note(&store, &freed_count);
    history.remember(&store, 0);
    try expect(store.destroy(first));
    try expect_equal(1, freed_count);
    try expect(store.destroy(try create_note(&store, &freed_count)));
    try expect_equal(2, freed_count);
    // Another one takes its place, and then it comes back to it and goes away again.
    history.remember(&store, 0);
    _ = try create_note(&store, &freed_count);
    history.remember(&store, 0);
    try expect_equal(3, history.count);
    try expect(history.show(&store, 0));
    history.go_on(&store);
    try expect_equal(3, freed_count);
    try expect(store.destroy(first));
    try expect_equal(3, freed_count);
    // The numbers go on, and one that is made now is still in no moment.
    try expect(store.destroy(try create_note(&store, &freed_count)));
    try expect_equal(4, freed_count);
    history.forget_all(&store);
    try expect_equal(5, freed_count);
}

test "history: what is left out of the moments is freed at once" {
    var store: core.Store = try .init(allocator, &.{.of(Note, 1)});
    defer store.deinit(allocator);
    var history: core.History = try .init(allocator, .{ .left_out = .of(Note) }, &store);
    defer history.deinit(allocator, &store);
    store.history = &history;
    var freed_count: u32 = 0;
    const note = try create_note(&store, &freed_count);
    history.remember(&store, 0);
    try expect(store.destroy(note));
    try expect_equal(1, freed_count);
    try expect_equal(0, history.grave_count);
}
