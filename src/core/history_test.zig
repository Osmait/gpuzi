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

test "history: when there is no room the oldest ones leave, and the others stay as they were" {
    // Several sizes, so that the end of the room is anywhere in a moment.
    for (0..64) |more| {
        var store: core.Store = try .init(allocator, &.{.of(Note, 8)});
        defer store.deinit(allocator);
        const bytes_max: u32 = @intCast(200 + more);
        var history: core.History = try .init(allocator, .{ .bytes_max = bytes_max }, &store);
        defer history.deinit(allocator, &store);
        store.history = &history;
        var freed_count: u32 = 0;
        var notes: [8]core.Entity(Note) = @splat(.{ .handle = .{ .index = 0, .generation = 1 } });
        var note_count: u32 = 0;
        var prng: stdx.Prng = .init(more);
        for (0..200) |step| {
            const wanted = prng.next() % 7;
            while (note_count > wanted) {
                note_count -= 1;
                try expect(store.destroy(notes[note_count]));
            }
            while (note_count < wanted) : (note_count += 1) {
                notes[note_count] = try store.create(Note, .{
                    .state = .{ .value = 0 },
                    .data = .{ .freed_count = &freed_count },
                });
            }
            for (notes[0..note_count]) |note| {
                const lease = store.lease(note).?;
                defer lease.release();
                lease.value.state.value = @intCast(step);
            }
            history.remember(&store, step);
            try expect(history.count > 0);
            try expect_equal(0, history.lost_count);
            // Each one has what it had when it was the last.
            for (0..history.count) |index| {
                try expect(history.show(&store, @intCast(index)));
                const time = history.time_of(@intCast(index));
                for (notes) |note| if (store.read(note)) |found| {
                    try expect_equal(time, found.state.value);
                };
            }
            try expect(history.show(&store, history.count - 1));
            history.go_on(&store);
        }
    }
}

test "history: a full room keeps as many moments as fit in it, wherever the oldest one is" {
    var store: core.Store = try .init(allocator, &.{.of(Note, 1)});
    defer store.deinit(allocator);
    var history: core.History = try .init(allocator, .{ .bytes_max = 1_000 }, &store);
    defer history.deinit(allocator, &store);
    store.history = &history;
    var freed_count: u32 = 0;
    const note = try store.create(Note, .{
        .state = .{ .value = 0 },
        .data = .{ .freed_count = &freed_count },
    });
    var most: u32 = 0;
    for (0..500) |step| {
        {
            const lease = store.lease(note).?;
            defer lease.release();
            lease.value.state.value = @intCast(step);
        }
        history.remember(&store, step);
        most = @max(most, history.count);
        // One leaves for each one that comes, and one more where the room ends.
        if (history.count < step) try expect(history.count + 2 >= most);
    }
    try expect(most > 5);
}

test "history: with a full room, a moment that is like the last one makes nobody leave" {
    // One with a note takes 21 bytes.
    for ([_]struct { bytes_max: u32, kept: u32 }{
        .{ .bytes_max = 42, .kept = 2 }, .{ .bytes_max = 62, .kept = 2 },
        .{ .bytes_max = 32, .kept = 1 }, .{ .bytes_max = 21, .kept = 1 },
    }) |case| {
        var store: core.Store = try .init(allocator, &.{.of(Note, 1)});
        defer store.deinit(allocator);
        const options: core.History.Options = .{ .bytes_max = case.bytes_max };
        var history: core.History = try .init(allocator, options, &store);
        defer history.deinit(allocator, &store);
        store.history = &history;
        var freed_count: u32 = 0;
        const note = try create_note(&store, &freed_count);
        // Three of them, so that the last one is after the others and also around the end.
        for (1..5) |value| {
            {
                const lease = store.lease(note).?;
                defer lease.release();
                lease.value.state.value = @intCast(value);
            }
            history.remember(&store, value * 10);
            const count: u32 = @min(case.kept, @as(u32, @intCast(value)));
            for (0..3) |again| {
                try expect_equal(count, history.count);
                for (0..count) |index| {
                    const time_ns = (value - count + 1 + index) * 10;
                    try expect_equal(time_ns, history.time_of(@intCast(index)));
                }
                history.remember(&store, value * 10 + again + 1);
            }
        }
        try expect_equal(0, history.lost_count);
    }
}
