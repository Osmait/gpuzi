//! What the system is told about the memory that the app reserves for gpuzi.

const std = @import("std");
const stdx = @import("stdx");

const system = @import("system.zig");
const assert = stdx.assert;

/// Pieces that are smaller share their pages with others.
const piece_min = 64 << 10;

/// Reserves in another allocator, and asks the system for small pages in what is large. Everything
/// is reserved for the limits and most of it is never written, and a system that gives pages of
/// 2 MB counts 2 MB for the first byte of each (ADR 0084). What was reserved here is freed in the
/// other one, so this one may be gone by then.
pub const SmallPages = struct {
    inner: std.mem.Allocator,

    pub fn allocator(pages: *SmallPages) std.mem.Allocator {
        return .{ .ptr = pages, .vtable = &.{
            .alloc = &alloc,
            .resize = &resize,
            .remap = &remap,
            .free = &free,
        } };
    }

    fn alloc(context: *anyopaque, size: usize, alignment: std.mem.Alignment, from: usize) ?[*]u8 {
        const pages: *SmallPages = @ptrCast(@alignCast(context));
        const bytes = pages.inner.rawAlloc(size, alignment, from) orelse return null;
        if (system.advice_small_pages) |advice| {
            if (size >= piece_min) advise(bytes[0..size], advice);
        }
        return bytes;
    }

    fn resize(
        context: *anyopaque,
        bytes: []u8,
        alignment: std.mem.Alignment,
        size: usize,
        from: usize,
    ) bool {
        const pages: *SmallPages = @ptrCast(@alignCast(context));
        return pages.inner.rawResize(bytes, alignment, size, from);
    }

    fn remap(
        context: *anyopaque,
        bytes: []u8,
        alignment: std.mem.Alignment,
        size: usize,
        from: usize,
    ) ?[*]u8 {
        const pages: *SmallPages = @ptrCast(@alignCast(context));
        return pages.inner.rawRemap(bytes, alignment, size, from);
    }

    fn free(context: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, from: usize) void {
        const pages: *SmallPages = @ptrCast(@alignCast(context));
        pages.inner.rawFree(bytes, alignment, from);
    }
};

/// Nobody needs what is written there any more. It stays reserved, and takes no memory until
/// somebody writes in it again.
pub fn give_back(bytes: []u8) void {
    advise(bytes, system.advice_give_back);
}

/// Only for the pages that are whole inside, because the others belong to somebody else too.
fn advise(bytes: []u8, advice: u32) void {
    const inside = whole_pages(bytes);
    if (inside.len == 0) return;
    // It is only advice: without it there is more memory in use, and nothing else changes.
    _ = std.c.madvise(inside.ptr, inside.len, advice);
}

/// The pages are the ones that the system has now, which may be larger than the smallest ones of
/// this kind of processor.
fn whole_pages(bytes: []u8) []align(std.heap.page_size_min) u8 {
    const page_size = std.heap.pageSize();
    const start = std.mem.alignForward(usize, @intFromPtr(bytes.ptr), page_size);
    const end = std.mem.alignBackward(usize, @intFromPtr(bytes.ptr) + bytes.len, page_size);
    if (end <= start) return &.{};
    const inside = bytes[start - @intFromPtr(bytes.ptr) ..][0 .. end - start];
    assert(inside.len % page_size == 0);
    return @alignCast(inside);
}

test "memory: only whole pages are given back, and they can be written again" {
    const expect_equal = std.testing.expectEqual;
    const page_size = std.heap.pageSize();
    var pages: SmallPages = .{ .inner = std.testing.allocator };
    const bytes = try pages.allocator().alloc(u8, 5 * page_size + 100);
    // In the one below, as the parts of an app do.
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 7);
    const some = bytes[10 .. bytes.len - 10];
    const inside = whole_pages(some);
    try expect_equal(0, @intFromPtr(inside.ptr) % page_size);
    try std.testing.expect(inside.len >= 4 * page_size);
    give_back(some);
    // The system gives zeros for what it took, and nobody else lost anything.
    if (system.gives_zeros) for (inside) |byte| try expect_equal(0, byte);
    for (bytes[0..10]) |byte| try expect_equal(7, byte);
    for (bytes[bytes.len - 10 ..]) |byte| try expect_equal(7, byte);
    @memset(bytes, 8);
    try expect_equal(8, inside[0]);
    try expect_equal(0, whole_pages(bytes[1..100]).len);
}
