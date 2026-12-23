//! The moments that an app went through, to see one of them again and to go on from there (ADR
//! 0066).
//!
//! A moment is the state of every entity, which has no pointers, and the timers. What an entity
//! has in `data` only goes back when its type says how, with `snapshot` and `restore`. Otherwise it
//! stays as it is now. An entity that was destroyed keeps its data here while some moment has it.

const std = @import("std");
const stdx = @import("stdx");
const Store = @import("entity.zig").Store;
const Timers = @import("timers.zig").Timers;
const TypeId = @import("entity_kind.zig").TypeId;
const alignment_max = @import("entity_kind.zig").alignment_max;
const assert = stdx.assert;

pub const History = struct {
    /// Every moment, one after the other.
    bytes: []u8,
    moments: []Moment,
    first: u32 = 0,
    count: u32 = 0,
    number_last: u64 = 0,
    /// What was destroyed and some moment still has.
    graves: []Grave,
    grave_count: u32 = 0,
    grave_bytes: []align(alignment_max) u8,
    /// The largest generation that each place had, so that no handle is ever of two entities.
    highest: []u32,
    /// The moment that is seen, counted from the oldest one. Null while the app runs.
    seen: ?u32 = null,
    /// A type whose entities are of who looks, and not of the app.
    left_out: ?TypeId,
    /// How many times everything was forgotten because something did not fit.
    lost_count: u32 = 0,

    const Moment = struct {
        number: u64,
        time_ns: u64,
        offset: u32,
        /// Of the entities. The timers come after them.
        size: u32,
        timer_count: u32,
        timer_number_last: u64,
        /// What the timers count from.
        now_ns: u64,

        fn whole_size(moment: *const Moment) u32 {
            return moment.size + moment.timer_count * @sizeOf(Timers.Waiting);
        }
    };

    /// Before the state of an entity, and what its data wrote.
    const Head = extern struct { index: u32, generation: u32, state_size: u32, data_size: u32 };

    const Grave = struct {
        handle: stdx.Handle,
        offset: u32,
        size: u32,
        /// The last moment that has it.
        last: u64,
    };

    pub const Options = struct {
        /// The oldest one leaves when there are more, or when they do not fit.
        moments_max: u32 = 1_024,
        bytes_max: u32 = 4 << 20,
        /// Entities with data that were destroyed, and how much all of them take.
        graves_max: u32 = 1_024,
        grave_bytes_max: u32 = 1 << 20,
        left_out: ?TypeId = null,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        options: Options,
        store: *const Store,
    ) std.mem.Allocator.Error!History {
        assert(options.moments_max >= 2);
        const bytes = try allocator.alloc(u8, options.bytes_max);
        errdefer allocator.free(bytes);
        const moments = try allocator.alloc(Moment, options.moments_max);
        errdefer allocator.free(moments);
        const graves = try allocator.alloc(Grave, options.graves_max);
        errdefer allocator.free(graves);
        const alignment: std.mem.Alignment = comptime .fromByteUnits(alignment_max);
        const grave_bytes = try allocator.alignedAlloc(u8, alignment, options.grave_bytes_max);
        errdefer allocator.free(grave_bytes);
        const highest = try allocator.alloc(u32, store.storage_of.len);
        @memset(highest, 0);
        return .{
            .bytes = bytes,
            .moments = moments,
            .graves = graves,
            .grave_bytes = grave_bytes,
            .highest = highest,
            .left_out = options.left_out,
        };
    }

    /// Before the store, whose code frees what is still here.
    pub fn deinit(history: *History, allocator: std.mem.Allocator, store: *Store) void {
        history.seen = null;
        history.forget_all(store);
        allocator.free(history.highest);
        allocator.free(history.grave_bytes);
        allocator.free(history.graves);
        allocator.free(history.moments);
        allocator.free(history.bytes);
        history.* = undefined;
    }

    /// Counted from the oldest one.
    fn moment_at(history: *const History, index: u32) *Moment {
        assert(index < history.count);
        return &history.moments[(history.first + index) % history.moments.len];
    }

    fn contents(history: *const History, moment: *const Moment) []const u8 {
        return history.bytes[moment.offset..][0..moment.size];
    }

    pub fn time_of(history: *const History, index: u32) u64 {
        return history.moment_at(index).time_ns;
    }

    /// After something ran. Nothing is kept when everything is as in the last moment. No handler
    /// may be running.
    pub fn remember(history: *History, store: *Store, time_ns: u64) void {
        if (history.seen != null) return;
        while (true) {
            const offset = history.end();
            var writer: Writer = .{ .room = history.bytes[offset..] };
            const size = write_all(store, &writer, history.left_out) orelse {
                if (history.compact()) continue;
                if (history.count == 0) {
                    history.lost_count += 1;
                    return history.forget_all(store);
                }
                history.forget_oldest(store);
                continue;
            };
            if (history.count > 0) {
                const last = history.moment_at(history.count - 1);
                const is_same = std.mem.eql(u8, history.contents(last), writer.room[0..size]);
                if (is_same and history.has_timers(last, &store.timers)) return;
            }
            // What was just written stays where it is.
            if (history.count == history.moments.len) history.forget_oldest(store);
            history.count += 1;
            history.number_last += 1;
            history.moment_at(history.count - 1).* = .{
                .number = history.number_last,
                .time_ns = time_ns,
                .offset = offset,
                .size = size,
                .timer_count = store.timers.count,
                .timer_number_last = store.timers.number_last,
                .now_ns = store.timers.now_ns,
            };
            return;
        }
    }

    fn end(history: *const History) u32 {
        if (history.count == 0) return 0;
        const last = history.moment_at(history.count - 1);
        return last.offset + last.whole_size();
    }

    fn timer_at(history: *const History, moment: *const Moment, index: u32) Timers.Waiting {
        const size = @sizeOf(Timers.Waiting);
        const start = moment.offset + moment.size + index * size;
        return std.mem.bytesToValue(Timers.Waiting, history.bytes[start..][0..size]);
    }

    /// The same ones wait, whenever they are due: a timer that only passes is not another moment.
    fn has_timers(history: *const History, moment: *const Moment, timers: *const Timers) bool {
        if (moment.timer_count != timers.count) return false;
        for (timers.waiting[0..timers.count], 0..) |waiting, index| {
            if (history.timer_at(moment, @intCast(index)).timer != waiting.timer) return false;
        }
        return true;
    }

    /// Puts the oldest one at the start. False when it was there.
    fn compact(history: *History) bool {
        if (history.count == 0) return false;
        const start = history.moment_at(0).offset;
        if (start == 0) return false;
        const size = history.end() - start;
        std.mem.copyForwards(u8, history.bytes[0..size], history.bytes[start..][0..size]);
        for (0..history.count) |index| history.moment_at(@intCast(index)).offset -= start;
        return true;
    }

    const Writer = struct {
        room: []u8,
        used: u32 = 0,

        fn add(writer: *Writer, bytes: []const u8) bool {
            if (bytes.len > writer.room.len - writer.used) return false;
            @memcpy(writer.room[writer.used..][0..bytes.len], bytes);
            writer.used += @intCast(bytes.len);
            return true;
        }
    };

    /// Every entity that lives, in the order of the places, and then the timers. Returns the size
    /// of the entities, or null when something does not fit.
    fn write_all(store: *Store, writer: *Writer, left_out: ?TypeId) ?u32 {
        for (store.storages) |*storage| {
            const kind = &storage.kind;
            if (kind.id == left_out) continue;
            for (storage.slots.generations, 0..) |generation, local| {
                if (generation % 2 == 0) continue;
                const value: [*]const u8 = @ptrCast(storage.value_at(@intCast(local)));
                const start = writer.used;
                var head: Head = .{
                    .index = storage.first + @as(u32, @intCast(local)),
                    .generation = generation,
                    .state_size = kind.state_size,
                    .data_size = 0,
                };
                if (!writer.add(std.mem.asBytes(&head))) return null;
                if (!writer.add(value[kind.state_offset..][0..kind.state_size])) return null;
                if (kind.snapshot) |snapshot| {
                    const size = snapshot(value, writer.room[writer.used..]);
                    if (size == std.math.maxInt(usize)) return null;
                    writer.used += @intCast(size);
                    head.data_size = @intCast(size);
                    @memcpy(writer.room[start..][0..@sizeOf(Head)], std.mem.asBytes(&head));
                }
            }
        }
        const size = writer.used;
        const waiting = store.timers.waiting[0..store.timers.count];
        return if (writer.add(std.mem.sliceAsBytes(waiting))) size else null;
    }

    const Reader = struct {
        bytes: []const u8,

        const Kept = struct { head: Head, state: []const u8, data: []const u8 };

        fn next(reader: *Reader) ?Kept {
            if (reader.bytes.len == 0) return null;
            const head = std.mem.bytesToValue(Head, reader.bytes[0..@sizeOf(Head)]);
            const state = reader.bytes[@sizeOf(Head)..][0..head.state_size];
            const data = reader.bytes[@sizeOf(Head) + state.len ..][0..head.data_size];
            reader.bytes = reader.bytes[@sizeOf(Head) + state.len + data.len ..];
            return .{ .head = head, .state = state, .data = data };
        }
    };

    fn has(history: *const History, moment: *const Moment, handle: stdx.Handle) bool {
        var reader: Reader = .{ .bytes = history.contents(moment) };
        while (reader.next()) |kept| {
            if (kept.head.index != handle.index) continue;
            return kept.head.generation == handle.generation;
        }
        return false;
    }

    /// An entity with data is about to leave the store. True when some moment has it, and then its
    /// value was copied here and nobody may free it.
    pub fn take_dead(history: *History, store: *Store, handle: stdx.Handle) bool {
        if (history.count == 0) return false;
        const newest = history.moment_at(history.count - 1);
        // One that was made after it is in no moment.
        if (!history.has(newest, handle)) return false;
        const storage = store.storage_for(handle);
        const value: [*]const u8 = @ptrCast(storage.value_at(handle.index - storage.first));
        if (history.dig(handle, value[0..storage.kind.size], newest.number)) return true;
        // Without room for it, no moment can be seen again.
        history.lost_count += 1;
        history.forget_all(store);
        return false;
    }

    fn dig(history: *History, handle: stdx.Handle, value: []const u8, last: u64) bool {
        if (history.grave_count == history.graves.len) return false;
        const offset = if (history.grave_count == 0) 0 else after: {
            const before = history.graves[history.grave_count - 1];
            break :after before.offset + padded(before.size);
        };
        if (offset > history.grave_bytes.len) return false;
        if (value.len > history.grave_bytes.len - offset) return false;
        @memcpy(history.grave_bytes[offset..][0..value.len], value);
        history.graves[history.grave_count] = .{
            .handle = handle,
            .offset = offset,
            .size = @intCast(value.len),
            .last = last,
        };
        history.grave_count += 1;
        return true;
    }

    /// Gives the room of one back. The others move, and none of them is used meanwhile.
    fn close_grave(history: *History, index: u32) void {
        var offset = history.graves[index].offset;
        for (index + 1..history.grave_count) |at| {
            const grave = history.graves[at];
            const source = history.grave_bytes[grave.offset..][0..grave.size];
            std.mem.copyForwards(u8, history.grave_bytes[offset..][0..grave.size], source);
            history.graves[at - 1] = grave;
            history.graves[at - 1].offset = offset;
            offset += padded(grave.size);
        }
        history.grave_count -= 1;
    }

    /// Frees the data of one for good.
    fn bury(history: *History, store: *Store, index: u32) void {
        const grave = history.graves[index];
        const value: *anyopaque = history.grave_bytes[grave.offset..].ptr;
        store.storage_for(grave.handle).kind.deinit.?(value);
        history.close_grave(index);
    }

    fn forget_oldest(history: *History, store: *Store) void {
        const number = history.moment_at(0).number;
        history.first = @intCast((history.first + 1) % history.moments.len);
        history.count -= 1;
        if (history.count == 0) history.first = 0;
        var index: u32 = 0;
        while (index < history.grave_count) {
            if (history.graves[index].last <= number) history.bury(store, index) else index += 1;
        }
    }

    /// For when nothing of it can be right any more.
    pub fn forget_all(history: *History, store: *Store) void {
        assert(history.seen == null);
        history.count = 0;
        history.first = 0;
        while (history.grave_count > 0) history.bury(store, history.grave_count - 1);
    }

    /// Shows a moment, counted from the oldest one. The app stops until `go_on`. No handler may be
    /// running, and the last moment has to be the one that the app is in. False when there is no
    /// room to keep what is not in that moment, and then nothing changes.
    pub fn show(history: *History, store: *Store, index: u32) bool {
        assert(index < history.count);
        const moment = history.moment_at(index);
        if (!history.has_room_without(store, moment)) return false;
        history.seen = index;
        const now_ns = store.timers.now_ns;
        history.empty(store, moment);
        var reader: Reader = .{ .bytes = history.contents(moment) };
        while (reader.next()) |kept| history.revive(store, &kept);
        for (store.storages) |*storage| storage.slots.collect_free();
        store.timers.count = moment.timer_count;
        store.timers.now_ns = moment.now_ns;
        for (store.timers.waiting[0..moment.timer_count], 0..) |*waiting, at| {
            waiting.* = history.timer_at(moment, @intCast(at));
        }
        store.timers.move_to(now_ns);
        store.start_again();
        return true;
    }

    fn has_room_without(history: *const History, store: *const Store, moment: *const Moment) bool {
        var count: u64 = history.grave_count;
        var size: u64 = 0;
        for (history.graves[0..history.grave_count]) |grave| size += padded(grave.size);
        for (store.storages) |*storage| {
            if (storage.kind.deinit == null or storage.kind.id == history.left_out) continue;
            for (storage.slots.generations, storage.first..) |generation, index| {
                if (generation % 2 == 0) continue;
                const handle: stdx.Handle = .{ .index = @intCast(index), .generation = generation };
                if (history.has(moment, handle)) continue;
                count += 1;
                size += padded(storage.kind.size);
            }
        }
        return count <= history.graves.len and size <= history.grave_bytes.len;
    }

    fn padded(size: u32) u32 {
        return std.mem.alignForward(u32, size, alignment_max);
    }

    /// The ones that are not in this moment leave their places.
    fn empty(history: *History, store: *Store, moment: *const Moment) void {
        for (store.storages) |*storage| {
            if (storage.kind.id == history.left_out) continue;
            for (storage.slots.generations, 0..) |*generation, local| {
                const index = storage.first + @as(u32, @intCast(local));
                const highest = &history.highest[index];
                highest.* = @max(highest.*, generation.*);
                if (generation.* % 2 == 0) continue;
                assert(!storage.slots.values[local].leased);
                const handle: stdx.Handle = .{ .index = index, .generation = generation.* };
                if (history.has(moment, handle)) continue;
                if (storage.kind.deinit != null) {
                    const value: [*]const u8 = @ptrCast(storage.value_at(@intCast(local)));
                    const last = history.last_with(handle);
                    const has_room = history.dig(handle, value[0..storage.kind.size], last);
                    assert(has_room);
                }
                history.retire(store, index);
            }
        }
    }

    /// A place that is free gets a generation that nobody had, or a handle of a moment that was
    /// forgotten would name whoever comes next.
    pub fn retire(history: *History, store: *Store, index: u32) void {
        const storage = store.storage_for(.{ .index = index, .generation = 1 });
        const generation = &storage.slots.generations[index - storage.first];
        const highest = &history.highest[index];
        highest.* = @max(highest.*, generation.*);
        highest.* += highest.* % 2;
        generation.* = highest.*;
    }

    /// Whether what is of this type hears nothing now: only the inspector does.
    pub fn stops(history: *const History, id: TypeId) bool {
        return history.seen != null and history.left_out != id;
    }

    /// One that no moment has is of the newest one, which is where the app was.
    fn last_with(history: *const History, handle: stdx.Handle) u64 {
        var index = history.count;
        while (index > 0) {
            index -= 1;
            const moment = history.moment_at(index);
            if (history.has(moment, handle)) return moment.number;
        }
        return history.moment_at(history.count - 1).number;
    }

    fn revive(history: *History, store: *Store, kept: *const Reader.Kept) void {
        const handle: stdx.Handle = .{
            .index = kept.head.index,
            .generation = kept.head.generation,
        };
        const storage = store.storage_for(handle);
        const kind = &storage.kind;
        const local = handle.index - storage.first;
        const value: [*]u8 = @ptrCast(storage.value_at(local));
        if (storage.slots.generations[local] != handle.generation) {
            assert(storage.slots.generations[local] % 2 == 0);
            storage.slots.generations[local] = handle.generation;
            storage.slots.values[local] = .{};
            if (kind.deinit != null) {
                const index = for (history.graves[0..history.grave_count], 0..) |grave, at| {
                    if (std.meta.eql(grave.handle, handle)) break at;
                } else unreachable;
                const grave = history.graves[index];
                @memcpy(value[0..kind.size], history.grave_bytes[grave.offset..][0..grave.size]);
                history.close_grave(@intCast(index));
            }
        }
        assert(kept.state.len == kind.state_size);
        @memcpy(value[kind.state_offset..][0..kind.state_size], kept.state);
        if (kind.restore) |restore| restore(value, kept.data);
    }

    /// The app runs again, from the moment that is seen. What came after it is forgotten.
    pub fn go_on(history: *History, store: *Store) void {
        const seen = history.seen orelse return;
        history.seen = null;
        const number = history.moment_at(seen).number;
        history.count = seen + 1;
        var index: u32 = 0;
        while (index < history.grave_count) {
            const grave = &history.graves[index];
            grave.last = @min(grave.last, number);
            const is_known = for (0..history.count) |at| {
                if (history.has(history.moment_at(@intCast(at)), grave.handle)) break true;
            } else false;
            if (is_known) index += 1 else history.bury(store, index);
        }
    }
};
