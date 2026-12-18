//! Memory is reserved while starting up and released while shutting down. Asking for more in
//! between is a bug in our code, so it panics in every build mode.

const std = @import("std");
const assert = @import("assert.zig").assert;

pub const PhasedAllocator = struct {
    parent: std.mem.Allocator,
    phase: Phase = .init,

    const Phase = enum { init, running, deinit };

    pub fn start_running(phased: *PhasedAllocator) void {
        assert(phased.phase == .init);
        phased.phase = .running;
    }

    pub fn start_deinit(phased: *PhasedAllocator) void {
        assert(phased.phase != .deinit);
        phased.phase = .deinit;
    }

    pub fn allocator(phased: *PhasedAllocator) std.mem.Allocator {
        return .{ .ptr = phased, .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        } };
    }

    fn from(context: *anyopaque) *PhasedAllocator {
        return @ptrCast(@alignCast(context));
    }

    fn alloc(context: *anyopaque, size: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const phased = from(context);
        if (phased.phase != .init) @panic("allocation after init");
        return phased.parent.rawAlloc(size, alignment, ra);
    }

    fn resize(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        size: usize,
        ra: usize,
    ) bool {
        const phased = from(context);
        if (phased.phase != .init) @panic("resize after init");
        return phased.parent.rawResize(memory, alignment, size, ra);
    }

    fn remap(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        size: usize,
        ra: usize,
    ) ?[*]u8 {
        const phased = from(context);
        if (phased.phase != .init) @panic("remap after init");
        return phased.parent.rawRemap(memory, alignment, size, ra);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const phased = from(context);
        // Freeing during init is what `errdefer` does when a later step fails.
        if (phased.phase == .running) @panic("free while running");
        phased.parent.rawFree(memory, alignment, ra);
    }
};

test "phased allocator: reserve, run, release" {
    var phased: PhasedAllocator = .{ .parent = std.testing.allocator };
    const memory = try phased.allocator().alloc(u32, 4);
    phased.start_running();
    memory[3] = 1;
    phased.start_deinit();
    phased.allocator().free(memory);
}
