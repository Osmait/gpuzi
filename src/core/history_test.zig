//! Going from moment to moment. That everything is as it was then is checked by the system
//! `entities` of the simulator. Here is what that costs.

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
