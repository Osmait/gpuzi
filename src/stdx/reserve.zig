//! What a program reserves for its limits and mostly never writes.
//!
//! The allocator of Zig writes a mark in all that it gives and takes back when the program has
//! checks, also in `safe`. A page that is written is a page that the system has to give, so an app
//! would take the memory of its limits and not the memory that it uses (ADR 0147).

const std = @import("std");
const builtin = @import("builtin");
const assert = @import("assert.zig").assert;

const Allocator = std.mem.Allocator;
const Error = Allocator.Error;

/// The mark shows who reads what nobody wrote, and it is there where that is looked for.
const is_marked = builtin.mode == .debug or builtin.is_test;

/// As `alloc`, and nothing is written in it.
pub fn reserve(allocator: Allocator, comptime T: type, count: usize) Error![]T {
    return reserve_as(is_marked, allocator, T, .of(T), count);
}

/// As `alignedAlloc`, and nothing is written in it.
pub fn reserve_aligned(
    allocator: Allocator,
    comptime T: type,
    comptime alignment: std.mem.Alignment,
    count: usize,
) Error![]align(alignment.toByteUnits()) T {
    return reserve_as(is_marked, allocator, T, alignment, count);
}

/// What `reserve` gave, without writing in it either.
pub fn release(allocator: Allocator, memory: anytype) void {
    release_as(is_marked, allocator, memory);
}

fn reserve_as(
    comptime marks: bool,
    allocator: Allocator,
    comptime T: type,
    comptime alignment: std.mem.Alignment,
    count: usize,
) Error![]align(alignment.toByteUnits()) T {
    const size = std.math.mul(usize, @sizeOf(T), count) catch return error.OutOfMemory;
    if (marks or size == 0) return allocator.alignedAlloc(T, alignment, count);
    const bytes = allocator.rawAlloc(size, alignment, @returnAddress()) orelse
        return error.OutOfMemory;
    const items: [*]align(alignment.toByteUnits()) T = @ptrCast(@alignCast(bytes));
    return items[0..count];
}

fn release_as(comptime marks: bool, allocator: Allocator, memory: anytype) void {
    const about = @typeInfo(@TypeOf(memory)).pointer;
    // Also with marks, so that the tests do not take what a fast build refuses.
    if (about.size != .slice) @compileError("only a slice is released");
    if (marks) return allocator.free(memory);
    const bytes: []u8 = @ptrCast(@constCast(memory));
    if (bytes.len == 0) return;
    const alignment = about.attrs.@"align" orelse @alignOf(about.child);
    allocator.rawFree(bytes, .fromByteUnits(alignment), @returnAddress());
}

/// Gives always the same bytes, and says whether they were given back.
const OneRoom = struct {
    bytes: [256]u8 align(64) = @splat(7),
    is_free: bool = true,

    fn allocator(room: *OneRoom) Allocator {
        return .{ .ptr = room, .vtable = &.{
            .alloc = &alloc,
            .resize = &Allocator.noResize,
            .remap = &Allocator.noRemap,
            .free = &free,
        } };
    }

    fn alloc(context: *anyopaque, size: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
        const room: *OneRoom = @ptrCast(@alignCast(context));
        if (!room.is_free or size > room.bytes.len or alignment.toByteUnits() > 64) return null;
        room.is_free = false;
        return &room.bytes;
    }

    fn free(context: *anyopaque, bytes: []u8, _: std.mem.Alignment, _: usize) void {
        const room: *OneRoom = @ptrCast(@alignCast(context));
        assert(bytes.ptr == &room.bytes);
        room.is_free = true;
    }
};

test "reserve: nothing is written in what is reserved, nor in what is released" {
    var room: OneRoom = .{};
    const allocator = room.allocator();
    const words = try reserve_as(false, allocator, u32, .of(u32), 8);
    try std.testing.expectEqual(8, words.len);
    for (room.bytes) |byte| try std.testing.expectEqual(7, byte);
    release_as(false, allocator, words);
    for (room.bytes) |byte| try std.testing.expectEqual(7, byte);
    try std.testing.expect(room.is_free);

    const wide = try reserve_as(false, allocator, u8, .fromByteUnits(64), 100);
    try std.testing.expect(std.mem.isAligned(@intFromPtr(wide.ptr), 64));
    release_as(false, allocator, wide);
    try std.testing.expect(room.is_free);
}

test "reserve: too much is no memory, and nothing is nothing" {
    var room: OneRoom = .{};
    const allocator = room.allocator();
    const most = std.math.maxInt(usize);
    try std.testing.expectError(error.OutOfMemory, reserve(allocator, u64, most));
    try std.testing.expectError(error.OutOfMemory, reserve_as(false, allocator, u8, .of(u8), 257));
    release_as(false, allocator, try reserve_as(false, allocator, u64, .of(u64), 0));
    try std.testing.expect(room.is_free);
}

test "reserve: the marks are there where mistakes are looked for" {
    var room: OneRoom = .{};
    const allocator = room.allocator();
    const bytes = try reserve(allocator, u8, 8);
    if (std.debug.runtime_safety) for (bytes) |byte| try std.testing.expectEqual(0xaa, byte);
    release(allocator, bytes);
    try std.testing.expect(room.is_free);
}
