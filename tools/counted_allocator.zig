//! Counts the bytes that are asked for and given back.

const std = @import("std");
const Alignment = std.mem.Alignment;

pub const Counted = struct {
    inner: std.mem.Allocator,
    now: u64 = 0,
    most: u64 = 0,

    pub fn allocator(counted: *Counted) std.mem.Allocator {
        return .{ .ptr = counted, .vtable = &.{
            .alloc = &alloc,
            .resize = &resize,
            .remap = &remap,
            .free = &free,
        } };
    }

    fn changed(counted: *Counted, before: usize, after: usize) void {
        counted.now = counted.now - before + after;
        counted.most = @max(counted.most, counted.now);
    }

    fn alloc(context: *anyopaque, size: usize, alignment: Alignment, from: usize) ?[*]u8 {
        const counted: *Counted = @ptrCast(@alignCast(context));
        const bytes = counted.inner.rawAlloc(size, alignment, from) orelse return null;
        counted.changed(0, size);
        return bytes;
    }

    fn resize(context: *anyopaque, old: []u8, alignment: Alignment, size: usize, from: usize) bool {
        const counted: *Counted = @ptrCast(@alignCast(context));
        if (!counted.inner.rawResize(old, alignment, size, from)) return false;
        counted.changed(old.len, size);
        return true;
    }

    fn remap(
        context: *anyopaque,
        old: []u8,
        alignment: Alignment,
        size: usize,
        from: usize,
    ) ?[*]u8 {
        const counted: *Counted = @ptrCast(@alignCast(context));
        const bytes = counted.inner.rawRemap(old, alignment, size, from) orelse return null;
        counted.changed(old.len, size);
        return bytes;
    }

    fn free(context: *anyopaque, old: []u8, alignment: Alignment, from: usize) void {
        const counted: *Counted = @ptrCast(@alignCast(context));
        counted.inner.rawFree(old, alignment, from);
        counted.changed(old.len, 0);
    }
};

test "counted_allocator: what grows, shrinks and is given back is counted, and the most stays" {
    var counted: Counted = .{ .inner = std.testing.allocator };
    const gpa = counted.allocator();
    var bytes = try gpa.alloc(u8, 100);
    try std.testing.expectEqual(100, counted.now);
    bytes = try gpa.realloc(bytes, 300);
    try std.testing.expectEqual(300, counted.now);
    bytes = try gpa.realloc(bytes, 50);
    try std.testing.expectEqual(50, counted.now);
    const more = try gpa.alloc(u32, 10);
    gpa.free(more);
    gpa.free(bytes);
    try std.testing.expectEqual(0, counted.now);
    // A block may move, and then both are there for a moment.
    try std.testing.expect(counted.most == 300 or counted.most == 400);
}
