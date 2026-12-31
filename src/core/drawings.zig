//! The drawings that a window keeps between frames. Their words are together in one piece of
//! memory, and are moved when what is free is not in one place.
//!
//! The scene names them, and it may outlive them: when a change does not fit, what is on the screen
//! stays. So one that was in the last scene waits for the next one before its room is free. That is
//! why there is room for twice as many as may be held.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

const none = std.math.maxInt(u32);

/// What an element draws, as it is described.
pub const Drawing = struct {
    /// How much the padding box of the element measures in the numbers of the drawing, across and
    /// down. Null when they are points, from its corner.
    space: ?[2]f32 = null,
    /// In the words of the builder, or of the store.
    first: u32 = 0,
    count: u32 = 0,
    is_wrong: bool = false,
};

pub const Drawings = struct {
    words: []u32,
    entries: []Entry,
    /// By the elements that there are now, without those that wait.
    used_count: u32 = 0,
    words_used: u32 = 0,
    /// The same with them.
    words_kept: u32 = 0,
    /// What is before this one is taken, or was given back.
    end: u32 = 0,
    /// The oldest entry in the memory, and from there on.
    head: u32 = none,
    tail: u32 = none,
    /// The ones in use are those of the elements and those that wait.
    free: stdx.FreeList(Entry, "after") = .{},

    const Entry = struct {
        drawing: Drawing = .{},
        /// The last scene has it.
        is_seen: bool = false,
        /// Its element is gone, or draws something else.
        is_leaving: bool = false,
        /// The neighbours, in the order of the memory.
        before: u32 = none,
        after: u32 = none,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        entries_count: u32,
        words_count: u32,
    ) std.mem.Allocator.Error!Drawings {
        assert(entries_count > 0 and entries_count < none / 2);
        const words = try stdx.reserve(allocator, u32, 2 * words_count);
        errdefer stdx.release(allocator, words);
        const entries = try stdx.reserve(allocator, Entry, 2 * entries_count);
        return .{ .words = words, .entries = entries };
    }

    pub fn deinit(drawings: *Drawings, allocator: std.mem.Allocator) void {
        stdx.release(allocator, drawings.entries);
        stdx.release(allocator, drawings.words);
        drawings.* = undefined;
    }

    /// Whoever calls has counted before that there is room. `words` is the memory of the builder.
    pub fn add(drawings: *Drawings, drawing: Drawing, words: []const u32) u32 {
        const wanted = words[drawing.first..][0..drawing.count];
        assert(wanted.len <= drawings.words_max() - drawings.words_used);
        assert(wanted.len <= drawings.words.len - drawings.words_kept);
        if (wanted.len > drawings.words.len - drawings.end) drawings.gather();
        const slot = drawings.free.take(drawings.entries);
        const entry = &drawings.entries[slot];
        entry.* = .{
            .drawing = drawing,
            .before = drawings.tail,
        };
        entry.drawing.first = drawings.end;
        @memcpy(drawings.words[drawings.end..][0..wanted.len], wanted);
        drawings.end += drawing.count;
        drawings.words_used += drawing.count;
        drawings.words_kept += drawing.count;
        drawings.used_count += 1;
        if (drawings.tail == none) {
            drawings.head = slot;
        } else {
            drawings.entries[drawings.tail].after = slot;
        }
        drawings.tail = slot;
        return slot;
    }

    pub fn release(drawings: *Drawings, slot: u32) void {
        const entry = &drawings.entries[slot];
        assert(!entry.is_leaving);
        drawings.words_used -= entry.drawing.count;
        drawings.used_count -= 1;
        entry.is_leaving = true;
        if (!entry.is_seen) drawings.remove(slot);
    }

    /// There is another scene, with the ones that are held now and no others.
    pub fn publish(drawings: *Drawings) void {
        var slot = drawings.head;
        for (0..drawings.free.used) |_| {
            const entry = &drawings.entries[slot];
            const after = entry.after;
            entry.is_seen = true;
            if (entry.is_leaving) drawings.remove(slot);
            slot = after;
        }
        assert(slot == none);
        assert(drawings.free.used == drawings.used_count);
    }

    pub fn entries_max(drawings: *const Drawings) u32 {
        return @intCast(@divExact(drawings.entries.len, 2));
    }

    pub fn words_max(drawings: *const Drawings) u32 {
        return @intCast(@divExact(drawings.words.len, 2));
    }

    fn remove(drawings: *Drawings, slot: u32) void {
        const entry = &drawings.entries[slot];
        if (entry.before == none) {
            assert(drawings.head == slot);
            drawings.head = entry.after;
        } else {
            drawings.entries[entry.before].after = entry.after;
        }
        if (entry.after == none) {
            assert(drawings.tail == slot);
            drawings.tail = entry.before;
        } else {
            drawings.entries[entry.after].before = entry.before;
        }
        drawings.words_kept -= entry.drawing.count;
        drawings.free.give_back(drawings.entries, slot);
    }

    /// Puts all that is kept at the start, one after the other.
    fn gather(drawings: *Drawings) void {
        var end: u32 = 0;
        var slot = drawings.head;
        for (0..drawings.free.used) |_| {
            const drawing = &drawings.entries[slot].drawing;
            assert(drawing.first >= end);
            const old = drawings.words[drawing.first..][0..drawing.count];
            // It only goes towards the start, so what is not moved yet is never written over.
            @memmove(drawings.words[end..][0..drawing.count], old);
            drawing.first = end;
            end += drawing.count;
            slot = drawings.entries[slot].after;
        }
        assert(slot == none);
        assert(end == drawings.words_kept);
        drawings.end = end;
    }

    pub fn count_of(drawings: *const Drawings, slot: u32) u32 {
        return drawings.entries[slot].drawing.count;
    }

    pub fn space_of(drawings: *const Drawings, slot: u32) ?[2]f32 {
        return drawings.entries[slot].drawing.space;
    }

    pub fn shapes_of(drawings: *const Drawings, slot: u32) scene.drawing.Shapes {
        const drawing = drawings.entries[slot].drawing;
        return .{ .words = drawings.words[drawing.first..][0..drawing.count] };
    }
};

test "drawings: what is left moves together when there is no other room" {
    const allocator = std.testing.allocator;
    // With room for twice as much, because of what may be on the screen.
    var drawings: Drawings = try .init(allocator, 4, 5);
    defer drawings.deinit(allocator);
    const words = [_]u32{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
    const a = drawings.add(.{ .first = 0, .count = 3 }, &words);
    const b = drawings.add(.{ .first = 3, .count = 2 }, &words);
    drawings.publish();
    drawings.release(a);
    const c = drawings.add(.{ .first = 5, .count = 3 }, &words);
    // Nobody sees it any more, but it is still on the screen.
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, drawings.shapes_of(a).words);
    drawings.release(c);
    drawings.publish();
    try std.testing.expectEqual(2, drawings.words_kept);
    drawings.release(b);
    const d = drawings.add(.{ .first = 5, .count = 5 }, &words);
    try std.testing.expectEqualSlices(u32, &.{ 4, 5 }, drawings.shapes_of(b).words);
    try std.testing.expectEqualSlices(u32, &.{ 6, 7, 8, 9, 10 }, drawings.shapes_of(d).words);
    drawings.publish();
    drawings.release(d);
    // All of them can be taken again.
    for (0..4) |_| _ = drawings.add(.{ .first = 0, .count = 1 }, &words);
    try std.testing.expectEqual(4, drawings.used_count);
    try std.testing.expectEqual(9, drawings.words_kept);
}

test "drawings: what nobody uses yet is reserved and not written" {
    // Only with the checks of Zig what is reserved and not written holds a byte that says so.
    if (!std.debug.runtime_safety) return;
    const allocator = std.testing.allocator;
    var drawings: Drawings = try .init(allocator, 64, 64);
    defer drawings.deinit(allocator);
    _ = drawings.add(.{ .count = 1 }, &.{1});
    try std.testing.expect(std.mem.allEqual(u8, std.mem.sliceAsBytes(drawings.entries[1..]), 0xaa));
}
