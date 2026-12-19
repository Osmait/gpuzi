//! Memory for the C libraries that ask for pieces of any size while the app runs. All of it is
//! reserved once, so what they can use has a limit, and reaching it is an error that they report.
//!
//! The sizes are rounded up to powers of two, and a piece that comes back waits for another request
//! of its size. Nothing is joined or split, so taking and giving back cost the same every time.

const std = @import("std");
const assert = @import("assert.zig").assert;

const none = std.math.maxInt(u32);
/// What C expects of a piece that may hold anything.
const alignment = 16;
const size_min = 32;
const classes_count = 27;

const Header = extern struct {
    class: u32,
    is_taken: u32,
    /// The next free one of the same size.
    next: u32,
    reserved: u32 = 0,

    comptime {
        assert(@sizeOf(Header) == alignment);
    }
};

pub const BoundedHeap = struct {
    memory: []align(alignment) u8,
    /// What was never given yet starts here.
    fresh: u32 = 0,
    free: [classes_count]u32 = @splat(none),
    taken_count: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, size: u32) std.mem.Allocator.Error!BoundedHeap {
        assert(size >= size_min);
        assert(size <= size_min << (classes_count - 1));
        return .{ .memory = try allocator.alignedAlloc(u8, .fromByteUnits(alignment), size) };
    }

    /// Whatever was taken stops being valid.
    pub fn deinit(heap: *BoundedHeap, allocator: std.mem.Allocator) void {
        allocator.free(heap.memory);
        heap.* = undefined;
    }

    pub fn take(heap: *BoundedHeap, size: u64) ?[]align(alignment) u8 {
        const wanted = class_of(size) orelse return null;
        // A larger piece also works. It keeps its size, so it goes back to its own list.
        for (heap.free[wanted..], wanted..) |*first, class| {
            if (first.* == none) continue;
            const start = first.*;
            const header = heap.header_at(start);
            assert(header.class == class);
            assert(header.is_taken == 0);
            first.* = header.next;
            return heap.give(start, @intCast(class));
        }
        const total = @as(u32, size_min) << @intCast(wanted);
        if (total > heap.memory.len - heap.fresh) return null;
        const start = heap.fresh;
        heap.fresh += total;
        return heap.give(start, wanted);
    }

    fn give(heap: *BoundedHeap, start: u32, class: u32) []align(alignment) u8 {
        heap.header_at(start).* = .{ .class = class, .is_taken = 1, .next = none };
        heap.taken_count += 1;
        const total = @as(u32, size_min) << @intCast(class);
        return @alignCast(heap.memory[start + @sizeOf(Header) .. start + total]);
    }

    /// `piece` is the address that `take` gave.
    pub fn give_back(heap: *BoundedHeap, piece: *anyopaque) void {
        const start = heap.start_of(piece);
        const header = heap.header_at(start);
        if (header.is_taken != 1) @panic("a piece of memory was given back twice");
        header.is_taken = 0;
        header.next = heap.free[header.class];
        heap.free[header.class] = start;
        heap.taken_count -= 1;
    }

    /// How much fits in a piece that is taken. At least what was asked for.
    pub fn size_of(heap: *BoundedHeap, piece: *anyopaque) u32 {
        const header = heap.header_at(heap.start_of(piece));
        assert(header.is_taken == 1);
        return (@as(u32, size_min) << @intCast(header.class)) - @sizeOf(Header);
    }

    fn start_of(heap: *BoundedHeap, piece: *anyopaque) u32 {
        const distance = @intFromPtr(piece) - @intFromPtr(heap.memory.ptr);
        assert(distance >= @sizeOf(Header));
        assert(distance < heap.fresh);
        assert(distance % alignment == 0);
        return @intCast(distance - @sizeOf(Header));
    }

    fn header_at(heap: *BoundedHeap, start: u32) *Header {
        assert(start < heap.memory.len);
        return @ptrCast(@alignCast(heap.memory[start..][0..@sizeOf(Header)]));
    }
};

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

test "bounded heap: no size can break it, and a larger piece serves a smaller request" {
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
    try expect_equal(1008, heap.size_of(small.ptr));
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
    }
}
