//! The few helpers the experiment shares.

const std = @import("std");

/// Active in every build mode, unlike `std.debug.assert`: a library cannot choose how it is built.
pub inline fn assert(ok: bool) void {
    if (!ok) assert_failed();
}

fn assert_failed() noreturn {
    @branchHint(.cold);
    @panic("assertion failed");
}

pub const none: u32 = std.math.maxInt(u32);

/// Free list of fixed slots. The caller checks `free_count` first; `acquire` cannot fail.
pub const SlotPool = struct {
    free: []u32,
    free_count: u32,

    pub fn init(arena: std.mem.Allocator, capacity: u32) !SlotPool {
        assert(capacity > 0);
        var pool: SlotPool = .{ .free = try arena.alloc(u32, capacity), .free_count = 0 };
        pool.reset();
        return pool;
    }

    pub fn reset(pool: *SlotPool) void {
        const capacity: u32 = @intCast(pool.free.len);
        for (pool.free, 0..) |*slot, index| slot.* = capacity - 1 - @as(u32, @intCast(index));
        pool.free_count = capacity;
    }

    pub fn acquire(pool: *SlotPool) u32 {
        assert(pool.free_count > 0);
        pool.free_count -= 1;
        return pool.free[pool.free_count];
    }

    pub fn release(pool: *SlotPool, slot: u32) void {
        assert(slot < pool.free.len);
        assert(pool.free_count < pool.free.len);
        pool.free[pool.free_count] = slot;
        pool.free_count += 1;
    }

    pub fn used(pool: *const SlotPool) u32 {
        assert(pool.free_count <= pool.free.len);
        return @as(u32, @intCast(pool.free.len)) - pool.free_count;
    }
};
