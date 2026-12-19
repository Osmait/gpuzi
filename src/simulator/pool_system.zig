//! Drives `stdx.Pool` against a plain list that remembers everything ever created. The list shares
//! no code with the pool, so a mistake in one does not hide in the other.

const std = @import("std");
const stdx = @import("stdx");

pub const PoolSystem = struct {
    pub const name = "pool";
    pub const checks = [_][]const u8{};
    /// Events refer to the n-th creation, so a trace still makes sense after removing events.
    pub const Event = union(enum) {
        create: u32,
        destroy: u32,
        get: u32,
    };
    pub const Options = struct { capacity: u32 };
    /// A run that never reaches one of these proves little, so the simulator demands all of them.
    pub const Situation = enum { exhausted, slot_reused, stale_get, stale_destroy };

    const Record = struct { handle: stdx.Handle, value: u32, live: bool };

    pool: stdx.Pool(u32),
    records: std.ArrayList(Record),
    live_count: u32 = 0,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .capacity = prng.between(1, 16) };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !PoolSystem {
        return .{
            .pool = try .init(arena, options.capacity),
            .records = .empty,
            .situations = situations,
        };
    }

    pub fn random_event(system: *const PoolSystem, prng: *stdx.Prng) Event {
        const count: u32 = @intCast(system.records.items.len);
        if (count == 0 or prng.chance(40)) return .{ .create = @truncate(prng.next()) };
        // Mostly recent ones: old handles are nearly always stale.
        const reach = @min(count, if (prng.chance(80)) @as(u32, 20) else count);
        const ordinal = count - 1 - prng.below(reach);
        return if (prng.chance(50)) .{ .destroy = ordinal } else .{ .get = ordinal };
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .create => |value| if (value == 0) null else .{ .create = value / 2 },
            .destroy => |ordinal| if (ordinal == 0) null else .{ .destroy = ordinal / 2 },
            .get => |ordinal| if (ordinal == 0) null else .{ .get = ordinal / 2 },
        };
    }

    /// Returns a value that describes what was observed, for comparing runs.
    pub fn apply(system: *PoolSystem, arena: std.mem.Allocator, event: Event) !u64 {
        const observed = switch (event) {
            .create => |value| try system.apply_create(arena, value),
            .destroy => |ordinal| try system.apply_destroy(ordinal),
            .get => |ordinal| try system.apply_get(ordinal),
        };
        const used = system.pool.values.len - system.pool.free_count;
        if (used != system.live_count) return error.LiveCountDiffers;
        return observed;
    }

    fn apply_create(system: *PoolSystem, arena: std.mem.Allocator, value: u32) !u64 {
        const full = system.live_count == system.pool.values.len;
        const handle = system.pool.create(value) catch {
            if (!full) return error.RefusedWithRoom;
            system.situations.getPtr(.exhausted).* += 1;
            return 0;
        };
        if (full) return error.AcceptedWhenFull;
        for (system.records.items) |record| {
            if (record.handle.index != handle.index) continue;
            if (record.live) return error.LiveSlotReused;
            if (record.handle.generation == handle.generation) return error.HandleRepeated;
            system.situations.getPtr(.slot_reused).* += 1;
        }
        try system.records.append(arena, .{ .handle = handle, .value = value, .live = true });
        system.live_count += 1;
        return @as(u64, handle.generation) << 32 | handle.index;
    }

    fn apply_destroy(system: *PoolSystem, ordinal: u32) !u64 {
        if (ordinal >= system.records.items.len) return 0;
        const record = &system.records.items[ordinal];
        const destroyed = system.pool.destroy(record.handle);
        if (destroyed != record.live) return error.DestroyAnsweredWrong;
        if (destroyed) system.live_count -= 1 else system.situations.getPtr(.stale_destroy).* += 1;
        record.live = false;
        return @intFromBool(destroyed);
    }

    fn apply_get(system: *PoolSystem, ordinal: u32) !u64 {
        if (ordinal >= system.records.items.len) return 0;
        const record = system.records.items[ordinal];
        const value = system.pool.get(record.handle) orelse {
            if (record.live) return error.LiveHandleNotFound;
            system.situations.getPtr(.stale_get).* += 1;
            return 1;
        };
        if (!record.live) return error.StaleHandleRevived;
        if (value.* != record.value) return error.ValueChanged;
        return value.*;
    }
};
