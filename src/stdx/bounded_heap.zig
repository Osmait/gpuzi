//! Memory for the C libraries that ask for pieces of any size while the app runs. All of it is
//! reserved once, so what they can use has a limit, and reaching it is an error that they report.
//!
//! The sizes are rounded up to powers of two. A piece that is too large is split in halves, and two
//! halves that are free again are joined, so a small piece never takes the place of a large one.
//! Either takes one step for each size that there is.

const std = @import("std");
const reserve_aligned = @import("reserve.zig").reserve_aligned;
const release = @import("reserve.zig").release;
const assert = @import("assert.zig").assert;

const none = std.math.maxInt(u32);
/// What C expects of a piece that may hold anything.
const alignment = 16;
const size_min = 32;
const classes_count = 27;

const Header = extern struct {
    class: u32,
    is_taken: u32,
    /// The free ones of the same size around it.
    next: u32,
    previous: u32,

    comptime {
        assert(@sizeOf(Header) == alignment);
    }
};

pub const BoundedHeap = struct {
    memory: []align(alignment) u8,
    free: [classes_count]u32 = @splat(none),
    taken_count: u32 = 0,

    pub const size_least = size_min;
    pub const size_most = size_min << (classes_count - 1);

    /// What is left after the last multiple of the smallest piece is never used.
    pub fn init(allocator: std.mem.Allocator, size: u32) std.mem.Allocator.Error!BoundedHeap {
        assert(size >= size_least);
        assert(size <= size_most);
        const memory = try reserve_aligned(allocator, u8, .fromByteUnits(alignment), size);
        var heap: BoundedHeap = .{ .memory = memory };
        // The largest one first, so that each one starts at a multiple of its size.
        var start: u32 = 0;
        var class: u32 = classes_count;
        while (class > 0) {
            class -= 1;
            if (size - start < size_at(class)) continue;
            heap.put(start, class);
            start += size_at(class);
        }
        return heap;
    }

    /// Whatever was taken stops being valid.
    pub fn deinit(heap: *BoundedHeap, allocator: std.mem.Allocator) void {
        release(allocator, heap.memory);
        heap.* = undefined;
    }

    pub fn take(heap: *BoundedHeap, size: u64) ?[]align(alignment) u8 {
        const wanted = class_of(size) orelse return null;
        var class = for (heap.free[wanted..], wanted..) |first, class| {
            if (first != none) break @as(u32, @intCast(class));
        } else return null;
        const start = heap.free[class];
        heap.remove(start);
        while (class > wanted) {
            class -= 1;
            heap.put(start + size_at(class), class);
        }
        const header = heap.header_at(start);
        header.* = .{ .class = wanted, .is_taken = 1, .next = none, .previous = none };
        heap.taken_count += 1;
        return @alignCast(heap.memory[start + @sizeOf(Header) .. start + size_at(wanted)]);
    }

    /// `piece` is the address that `take` gave.
    pub fn give_back(heap: *BoundedHeap, piece: *anyopaque) void {
        var start = heap.start_of(piece);
        const header = heap.header_at(start);
        if (header.is_taken != 1) @panic("a piece of memory was given back twice");
        header.is_taken = 0;
        heap.taken_count -= 1;
        var class = header.class;
        while (heap.other_half(start, class)) |other| : (class += 1) {
            heap.remove(other);
            start = @min(start, other);
        }
        heap.put(start, class);
    }

    /// The one that it can be joined with, when it is there, whole and free.
    fn other_half(heap: *BoundedHeap, start: u32, class: u32) ?u32 {
        const other = start ^ size_at(class);
        if (other >= heap.memory.len or heap.memory.len - other < size_at(class)) return null;
        // Something always starts there: whoever split them wrote both.
        const header = heap.header_at(other);
        return if (header.is_taken == 0 and header.class == class) other else null;
    }

    fn put(heap: *BoundedHeap, start: u32, class: u32) void {
        const next = heap.free[class];
        if (next != none) heap.header_at(next).previous = start;
        const header = heap.header_at(start);
        header.* = .{ .class = class, .is_taken = 0, .next = next, .previous = none };
        heap.free[class] = start;
    }

    fn remove(heap: *BoundedHeap, start: u32) void {
        const header = heap.header_at(start);
        assert(header.is_taken == 0);
        if (header.next != none) heap.header_at(header.next).previous = header.previous;
        if (header.previous == none) {
            assert(heap.free[header.class] == start);
            heap.free[header.class] = header.next;
        } else heap.header_at(header.previous).next = header.next;
    }

    /// How much fits in a piece that is taken. At least what was asked for.
    pub fn size_of(heap: *BoundedHeap, piece: *anyopaque) u32 {
        const header = heap.header_at(heap.start_of(piece));
        assert(header.is_taken == 1);
        return size_at(header.class) - @sizeOf(Header);
    }

    fn start_of(heap: *BoundedHeap, piece: *anyopaque) u32 {
        const distance = @intFromPtr(piece) - @intFromPtr(heap.memory.ptr);
        assert(distance >= @sizeOf(Header));
        assert(distance < heap.memory.len);
        assert(distance % size_min == @sizeOf(Header));
        return @intCast(distance - @sizeOf(Header));
    }

    fn header_at(heap: *BoundedHeap, start: u32) *Header {
        assert(start < heap.memory.len);
        return @ptrCast(@alignCast(heap.memory[start..][0..@sizeOf(Header)]));
    }
};

fn size_at(class: u32) u32 {
    return @as(u32, size_min) << @intCast(class);
}

/// Null when no heap could have it.
fn class_of(size: u64) ?u32 {
    const total = std.math.add(u64, size, @sizeOf(Header)) catch return null;
    if (total > size_min << (classes_count - 1)) return null;
    const rounded = std.math.ceilPowerOfTwoAssert(u64, @max(total, size_min));
    return std.math.log2_int(u64, rounded) - std.math.log2_int(u64, size_min);
}

const expect_equal = std.testing.expectEqual;

test "bounded heap: empty, exactly full and one too many" {
    var heap: BoundedHeap = try .init(std.testing.allocator, 4 * size_min);
    defer heap.deinit(std.testing.allocator);
    var pieces: [4][]align(alignment) u8 = undefined;
    for (&pieces) |*piece| piece.* = heap.take(16).?;
    try expect_equal(null, heap.take(0));
    heap.give_back(pieces[2].ptr);
    try expect_equal(pieces[2].ptr, heap.take(1).?.ptr);
    try expect_equal(null, heap.take(1));
    try expect_equal(4, heap.taken_count);
}

test "bounded heap: no size can break it, and a small piece leaves the rest to others" {
    var heap: BoundedHeap = try .init(std.testing.allocator, 1024);
    defer heap.deinit(std.testing.allocator);
    for ([_]u64{ 1009, 1 << 31, 1 << 40, std.math.maxInt(u64) }) |size| {
        try expect_equal(null, heap.take(size));
    }
    const whole = heap.take(1008).?;
    try expect_equal(1008, whole.len);
    heap.give_back(whole.ptr);
    const small = heap.take(5).?;
    try expect_equal(whole.ptr, small.ptr);
    try expect_equal(16, heap.size_of(small.ptr));
    // The other half is free, and the first one is whole again when the small one comes back.
    const half = heap.take(496).?;
    try expect_equal(null, heap.take(497));
    heap.give_back(small.ptr);
    heap.give_back(half.ptr);
    try expect_equal(1008, heap.take(1008).?.len);
}

test "bounded heap: small pieces that stay do not use up the memory of a large one" {
    var heap: BoundedHeap = try .init(std.testing.allocator, 4 << 20);
    defer heap.deinit(std.testing.allocator);
    for (0..2) |_| {
        heap.give_back(heap.take(1_900_000).?.ptr);
        _ = heap.take(16).?;
    }
    try std.testing.expect(heap.take(100_000) != null);
    try std.testing.expect(heap.take(1_900_000) != null);
}

test "bounded heap: pieces never touch each other, whatever the order" {
    const Prng = @import("prng.zig").Prng;
    for (0..200) |seed| {
        var prng: Prng = .init(seed);
        var heap: BoundedHeap = try .init(std.testing.allocator, 1 << 14);
        defer heap.deinit(std.testing.allocator);
        var pieces: [32]?[]align(alignment) u8 = @splat(null);
        for (0..400) |_| {
            const index = prng.below(pieces.len);
            const mark: u8 = @intCast(index + 1);
            if (pieces[index]) |piece| {
                // Nobody else wrote here.
                for (piece) |byte| try expect_equal(mark, byte);
                heap.give_back(piece.ptr);
                pieces[index] = null;
                continue;
            }
            const size = prng.below(@as(u32, 1) << @intCast(1 + prng.below(11)));
            const piece = heap.take(size) orelse continue;
            try std.testing.expect(piece.len >= size);
            @memset(piece, mark);
            pieces[index] = piece;
        }
        var count: u32 = 0;
        for (pieces) |piece| count += @intFromBool(piece != null);
        try expect_equal(count, heap.taken_count);
        // Everything is joined again, whatever the order was.
        for (pieces) |piece| if (piece) |left| heap.give_back(left.ptr);
        try expect_equal((1 << 14) - @sizeOf(Header), heap.take((1 << 14) - 16).?.len);
    }
}
