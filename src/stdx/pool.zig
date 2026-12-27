//! Fixed slots with generations. A handle to something destroyed is a normal situation, so `get`
//! answers null instead of failing.

const std = @import("std");
const reserve = @import("reserve.zig").reserve;
const release = @import("reserve.zig").release;
const assert = @import("assert.zig").assert;

pub const Handle = struct {
    index: u32,
    generation: u32,
};

pub fn Pool(comptime T: type) type {
    return struct {
        const Self = @This();

        values: []T,
        /// Odd while the slot is live, even while it is free.
        generations: []u32,
        free: []u32,
        free_count: u32,

        pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!Self {
            assert(capacity > 0);
            const values = try reserve(allocator, T, capacity);
            errdefer release(allocator, values);
            const generations = try reserve(allocator, u32, capacity);
            errdefer release(allocator, generations);
            const free = try reserve(allocator, u32, capacity);

            @memset(generations, 0);
            for (free, 0..) |*slot, position| slot.* = capacity - 1 - @as(u32, @intCast(position));
            return .{
                .values = values,
                .generations = generations,
                .free = free,
                .free_count = capacity,
            };
        }

        pub fn deinit(pool: *Self, allocator: std.mem.Allocator) void {
            release(allocator, pool.values);
            release(allocator, pool.generations);
            release(allocator, pool.free);
            pool.* = undefined;
        }

        pub fn create(pool: *Self, value: T) error{PoolExhausted}!Handle {
            if (pool.free_count == 0) return error.PoolExhausted;
            pool.free_count -= 1;
            const index = pool.free[pool.free_count];
            assert(pool.generations[index] % 2 == 0);
            pool.generations[index] += 1;
            pool.values[index] = value;
            return .{ .index = index, .generation = pool.generations[index] };
        }

        /// The pointer is valid until the next `create` or `destroy`.
        pub fn get(pool: *const Self, handle: Handle) ?*T {
            assert(handle.index < pool.values.len);
            assert(handle.generation % 2 == 1);
            if (pool.generations[handle.index] != handle.generation) return null;
            return &pool.values[handle.index];
        }

        /// After somebody wrote the generations: the free places are the ones that are not live,
        /// and the first one is taken first.
        pub fn collect_free(pool: *Self) void {
            pool.free_count = 0;
            var index: u32 = @intCast(pool.generations.len);
            while (index > 0) {
                index -= 1;
                if (pool.generations[index] % 2 == 1) continue;
                pool.free[pool.free_count] = index;
                pool.free_count += 1;
            }
        }

        /// False when the handle was already stale.
        pub fn destroy(pool: *Self, handle: Handle) bool {
            if (pool.get(handle) == null) return false;
            pool.generations[handle.index] +%= 1;
            // After the last generation the slot is retired: reusing it would revive old handles.
            if (pool.generations[handle.index] == 0) return true;
            assert(pool.free_count < pool.free.len);
            pool.free[pool.free_count] = handle.index;
            pool.free_count += 1;
            return true;
        }
    };
}

test "pool: empty, exactly full and one too many" {
    var pool = try Pool(u8).init(std.testing.allocator, 2);
    defer pool.deinit(std.testing.allocator);
    const first = try pool.create(1);
    const second = try pool.create(2);
    try std.testing.expectError(error.PoolExhausted, pool.create(3));
    try std.testing.expectEqual(1, pool.get(first).?.*);
    try std.testing.expectEqual(2, pool.get(second).?.*);
}

test "pool: a stale handle answers null after its slot is reused" {
    var pool = try Pool(u8).init(std.testing.allocator, 1);
    defer pool.deinit(std.testing.allocator);
    const old = try pool.create(1);
    try std.testing.expect(pool.destroy(old));
    const new = try pool.create(2);
    try std.testing.expectEqual(old.index, new.index);
    try std.testing.expectEqual(null, pool.get(old));
    try std.testing.expect(!pool.destroy(old));
    try std.testing.expectEqual(2, pool.get(new).?.*);
}

test "pool: a slot out of generations is retired" {
    var pool = try Pool(u8).init(std.testing.allocator, 1);
    defer pool.deinit(std.testing.allocator);
    pool.generations[0] = std.math.maxInt(u32) - 1;
    try std.testing.expect(pool.destroy(try pool.create(1)));
    try std.testing.expectError(error.PoolExhausted, pool.create(2));
}

test "pool: every failed allocation of init is reported and leaks nothing" {
    const attempt = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var pool = try Pool(u64).init(allocator, 8);
            pool.deinit(allocator);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, attempt.run, .{});
}
