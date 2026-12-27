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
    /// As large as `bytes`. A moment that does not fit after the last one is written here first, to
    /// know whether it is another one before anything leaves.
    apart: []u8,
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
    /// The last moment that there was when whoever is in each place was created, so it is in the
    /// ones after that one. Zero for one that came back from a moment.
    created_after: []u64,
    /// The moment that is seen, counted from the oldest one. Null while the app runs.
    seen: ?u32 = null,
    /// A type whose entities are of who looks, and not of the app.
    left_out: ?TypeId,
    /// How many times everything was forgotten because something did not fit.
    lost_count: u32 = 0,
    /// How many entities of the moments were looked at, for tests and measurements.
    looked_count: u64 = 0,

    const Moment = struct {
        number: u64,
        time_ns: u64,
        offset: u32,
        /// Of the entities. The timers come after them.
        size: u32,
        timer_count: u32,
        /// What the timers count from.
        now_ns: u64,

        /// With a byte more, so that no two moments start at the same place.
        fn whole_size(moment: *const Moment) u32 {
            return moment.size + moment.timer_count * @sizeOf(Timers.Waiting) + 1;
        }
    };

    /// Before the state of an entity, and what its data wrote.
    const Head = extern struct { index: u32, generation: u32, state_size: u32, data_size: u32 };

    const Grave = struct {
        handle: stdx.Handle,
        offset: u32,
        size: u32,
        /// The last moment that has it. Zero while nobody has looked for it.
        last: u64,
        /// What was in it is gone. It leaves with `close_graves`.
        is_empty: bool = false,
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
        const bytes = try stdx.reserve(allocator, u8, options.bytes_max);
        errdefer stdx.release(allocator, bytes);
        const apart = try stdx.reserve(allocator, u8, options.bytes_max);
        errdefer stdx.release(allocator, apart);
        const moments = try stdx.reserve(allocator, Moment, options.moments_max);
        errdefer stdx.release(allocator, moments);
        const graves = try stdx.reserve(allocator, Grave, options.graves_max);
        errdefer stdx.release(allocator, graves);
        const alignment: std.mem.Alignment = comptime .fromByteUnits(alignment_max);
        const grave_size = options.grave_bytes_max;
        const grave_bytes = try stdx.reserve_aligned(allocator, u8, alignment, grave_size);
        errdefer stdx.release(allocator, grave_bytes);
        const highest = try stdx.reserve(allocator, u32, store.storage_of.len);
        errdefer stdx.release(allocator, highest);
        @memset(highest, 0);
        const created_after = try stdx.reserve(allocator, u64, store.storage_of.len);
        // Whoever lives already will be in the first moment.
        @memset(created_after, 0);
        return .{
            .bytes = bytes,
            .apart = apart,
            .moments = moments,
            .graves = graves,
            .grave_bytes = grave_bytes,
            .highest = highest,
            .created_after = created_after,
            .left_out = options.left_out,
        };
    }

    /// Before the store, whose code frees what is still here.
    pub fn deinit(history: *History, allocator: std.mem.Allocator, store: *Store) void {
        history.seen = null;
        history.forget_all(store);
        stdx.release(allocator, history.created_after);
        stdx.release(allocator, history.highest);
        stdx.release(allocator, history.grave_bytes);
        stdx.release(allocator, history.graves);
        stdx.release(allocator, history.moments);
        stdx.release(allocator, history.apart);
        stdx.release(allocator, history.bytes);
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
        for ([_]bool{ false, true }) |is_at_start| {
            // Then there is only one place.
            if (is_at_start and history.goes_around()) break;
            const space = history.space_after_last(is_at_start);
            var writer: Writer = .{ .room = history.bytes[space.start..space.end] };
            const size = history.write_moment(store, &writer) orelse continue;
            if (history.is_last(store, writer.room[0..size])) return;
            return history.add(store, time_ns, .{ .start = space.start, .size = size });
        }
        // The oldest ones have to leave, but only if this is another moment.
        var writer: Writer = .{ .room = history.apart };
        const size = history.write_moment(store, &writer) orelse {
            history.lost_count += 1;
            return history.forget_all(store);
        };
        if (history.is_last(store, writer.room[0..size])) return;
        const start = history.clear_room(store, writer.used);
        @memcpy(history.bytes[start..][0..writer.used], history.apart[0..writer.used]);
        history.add(store, time_ns, .{ .start = start, .size = size });
    }

    /// Whether everything is as in the last moment.
    fn is_last(history: *const History, store: *const Store, written: []const u8) bool {
        if (history.count == 0) return false;
        const last = history.moment_at(history.count - 1);
        return std.mem.eql(u8, history.contents(last), written) and
            history.has_timers(last, &store.timers);
    }

    /// Its bytes are already in their place, and stay there.
    fn add(
        history: *History,
        store: *Store,
        time_ns: u64,
        where: struct { start: u32, size: u32 },
    ) void {
        if (history.count == history.moments.len) history.forget_oldest(store);
        history.count += 1;
        history.number_last += 1;
        history.moment_at(history.count - 1).* = .{
            .number = history.number_last,
            .time_ns = time_ns,
            .offset = where.start,
            .size = where.size,
            .timer_count = store.timers.count,
            .now_ns = store.timers.now_ns,
        };
    }

    /// Where that many bytes fit, once enough of the oldest ones left.
    fn clear_room(history: *History, store: *Store, size: u32) u32 {
        assert(size <= history.bytes.len);
        while (true) : (history.forget_oldest(store)) {
            const after = history.space_after_last(false);
            if (after.end - after.start >= size) return after.start;
            // Around the end, and only the oldest ones have to leave room for it.
            const first = history.space_after_last(true);
            if (first.end - first.start >= size) return first.start;
        }
    }

    const Space = struct { start: u32, end: u32 };

    fn write_moment(history: *const History, store: *Store, writer: *Writer) ?u32 {
        const size = write_all(store, writer, history.left_out) orelse return null;
        return if (writer.add(&.{0})) size else null;
    }

    /// Whether the last moments are before the oldest one, because they came to the end.
    fn goes_around(history: *const History) bool {
        if (history.count < 2) return false;
        return history.moment_at(history.count - 1).offset < history.moment_at(0).offset;
    }

    /// Where the next moment may be written: after the last one, or `is_at_start` when it did not
    /// fit there. A moment is always in one piece.
    fn space_after_last(history: *const History, is_at_start: bool) Space {
        const size: u32 = @intCast(history.bytes.len);
        if (history.count == 0) return .{ .start = 0, .end = size };
        const oldest = history.moment_at(0).offset;
        const last = history.moment_at(history.count - 1);
        const after = last.offset + last.whole_size();
        if (history.goes_around()) return .{ .start = after, .end = oldest };
        if (is_at_start) return .{ .start = 0, .end = oldest };
        return .{ .start = after, .end = size };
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
        looked_count: *u64,

        const Kept = struct { head: Head, state: []const u8, data: []const u8 };

        fn next(reader: *Reader) ?Kept {
            if (reader.bytes.len == 0) return null;
            reader.looked_count.* += 1;
            const head = std.mem.bytesToValue(Head, reader.bytes[0..@sizeOf(Head)]);
            const state = reader.bytes[@sizeOf(Head)..][0..head.state_size];
            const data = reader.bytes[@sizeOf(Head) + state.len ..][0..head.data_size];
            reader.bytes = reader.bytes[@sizeOf(Head) + state.len + data.len ..];
            return .{ .head = head, .state = state, .data = data };
        }
    };

    fn read(history: *History, moment: *const Moment) Reader {
        return .{ .bytes = history.contents(moment), .looked_count = &history.looked_count };
    }

    /// Looks for entities in a moment. They are asked for in the order of their places, which is
    /// also the one of the moment, so asking for all of them goes over it once.
    const Search = struct {
        reader: Reader,
        /// The first one that is not before the last one that was asked for.
        head: ?Head,

        fn has(search: *Search, handle: stdx.Handle) bool {
            while (search.head) |head| {
                if (head.index > handle.index) return false;
                if (head.index == handle.index) return head.generation == handle.generation;
                search.advance();
            }
            return false;
        }

        fn advance(search: *Search) void {
            search.head = if (search.reader.next()) |kept| kept.head else null;
        }
    };

    fn search_in(history: *History, moment: *const Moment) Search {
        var search: Search = .{ .reader = history.read(moment), .head = null };
        search.advance();
        return search;
    }

    /// Somebody new is in a place, and no moment has it yet.
    pub fn note_created(history: *History, index: u32) void {
        history.created_after[index] = history.number_last;
    }

    /// Whether the newest moment has one that lives now. It has all that were created before it, so
    /// nobody has to look for it there.
    fn newest_has(history: *const History, store: *const Store, handle: stdx.Handle) bool {
        if (store.storage_for(handle).kind.id == history.left_out) return false;
        const newest = history.moment_at(history.count - 1);
        return history.created_after[handle.index] < newest.number;
    }

    /// An entity with data is about to leave the store. True when some moment has it, and then its
    /// value was copied here and nobody may free it.
    pub fn take_dead(history: *History, store: *Store, handle: stdx.Handle) bool {
        if (history.count == 0) return false;
        // One that was made after the newest moment is in none.
        if (!history.newest_has(store, handle)) return false;
        const newest = history.moment_at(history.count - 1);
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

    /// Gives the room of the empty ones back. The others move, and none of them is used meanwhile.
    fn close_graves(history: *History) void {
        var count: u32 = 0;
        var offset: u32 = 0;
        for (history.graves[0..history.grave_count]) |grave| {
            if (grave.is_empty) continue;
            const source = history.grave_bytes[grave.offset..][0..grave.size];
            @memmove(history.grave_bytes[offset..][0..grave.size], source);
            history.graves[count] = grave;
            history.graves[count].offset = offset;
            offset += padded(grave.size);
            count += 1;
        }
        history.grave_count = count;
    }

    /// Frees the data of one for good. It may point into itself, so it is where it lived while that
    /// runs, and whoever is there now waits in the grave. Nobody can see that: no other function
    /// runs meanwhile.
    fn bury(history: *History, store: *Store, grave: *Grave) void {
        assert(!grave.is_empty);
        const storage = store.storage_for(grave.handle);
        const place: [*]u8 = @ptrCast(storage.value_at(grave.handle.index - storage.first));
        const kept = history.grave_bytes[grave.offset..][0..grave.size];
        swap(place[0..grave.size], kept);
        storage.kind.deinit.?(place);
        swap(place[0..grave.size], kept);
        grave.is_empty = true;
    }

    fn swap(left: []u8, right: []u8) void {
        for (left, right) |*one, *other| std.mem.swap(u8, one, other);
    }

    fn forget_oldest(history: *History, store: *Store) void {
        const number = history.moment_at(0).number;
        history.first = @intCast((history.first + 1) % history.moments.len);
        history.count -= 1;
        if (history.count == 0) history.first = 0;
        for (history.graves[0..history.grave_count]) |*grave| {
            if (grave.last <= number) history.bury(store, grave);
        }
        history.close_graves();
    }

    /// For when nothing of it can be right any more.
    pub fn forget_all(history: *History, store: *Store) void {
        assert(history.seen == null);
        history.count = 0;
        history.first = 0;
        for (history.graves[0..history.grave_count]) |*grave| history.bury(store, grave);
        history.close_graves();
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
        var reader = history.read(moment);
        var grave_next: u32 = 0;
        while (reader.next()) |kept| history.revive(store, &kept, &grave_next);
        history.close_graves();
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

    fn has_room_without(history: *History, store: *const Store, moment: *const Moment) bool {
        var search = history.search_in(moment);
        var count: u64 = history.grave_count;
        var size: u64 = 0;
        for (history.graves[0..history.grave_count]) |grave| size += padded(grave.size);
        for (store.storages) |*storage| {
            if (storage.kind.deinit == null or storage.kind.id == history.left_out) continue;
            for (storage.slots.generations, storage.first..) |generation, index| {
                if (generation % 2 == 0) continue;
                const handle: stdx.Handle = .{ .index = @intCast(index), .generation = generation };
                if (search.has(handle)) continue;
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
        const dug_first = history.grave_count;
        var search = history.search_in(moment);
        for (store.storages) |*storage| {
            if (storage.kind.id == history.left_out) continue;
            for (storage.slots.generations, 0..) |*generation, local| {
                const index = storage.first + @as(u32, @intCast(local));
                const highest = &history.highest[index];
                highest.* = @max(highest.*, generation.*);
                if (generation.* % 2 == 0) continue;
                assert(!storage.slots.values[local].leased);
                const handle: stdx.Handle = .{ .index = index, .generation = generation.* };
                if (search.has(handle)) continue;
                if (storage.kind.deinit != null) {
                    const value: [*]const u8 = @ptrCast(storage.value_at(@intCast(local)));
                    const has_room = history.dig(handle, value[0..storage.kind.size], 0);
                    assert(has_room);
                }
                history.retire(store, index);
            }
        }
        history.find_last(history.graves[dug_first..history.grave_count]);
    }

    /// Says which is the last moment that has each of them. They are in the order of their places.
    fn find_last(history: *History, graves: []Grave) void {
        var left = graves.len;
        var index = history.count;
        while (left > 0 and index > 0) {
            index -= 1;
            const moment = history.moment_at(index);
            var search = history.search_in(moment);
            for (graves) |*grave| {
                if (grave.last != 0 or !search.has(grave.handle)) continue;
                grave.last = moment.number;
                left -= 1;
            }
        }
        // One that no moment has came after all of them, so going on from any of them frees it.
        const after = history.moment_at(history.count - 1).number + 1;
        for (graves) |*grave| if (grave.last == 0) {
            grave.last = after;
        };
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

    /// Those that went away together are in the order of their places, and are asked for in that
    /// order too, so it is nearly always at `next`: the place after the last one that was found.
    fn grave_of(history: *const History, handle: stdx.Handle, next: *u32) *Grave {
        for (0..history.grave_count) |_| {
            if (next.* >= history.grave_count) next.* = 0;
            const grave = &history.graves[next.*];
            next.* += 1;
            if (std.meta.eql(grave.handle, handle)) return grave;
        }
        unreachable;
    }

    fn revive(
        history: *History,
        store: *Store,
        kept: *const Reader.Kept,
        grave_next: *u32,
    ) void {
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
            history.created_after[handle.index] = 0;
            if (kind.deinit != null) {
                const grave = history.grave_of(handle, grave_next);
                @memcpy(value[0..kind.size], history.grave_bytes[grave.offset..][0..grave.size]);
                grave.is_empty = true;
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
        // Each one was in some moments that follow each other. If the last of them is after this
        // one, the others are too: an entity that this one has lives now.
        for (history.graves[0..history.grave_count]) |*grave| {
            if (grave.last > number) history.bury(store, grave);
        }
        history.close_graves();
    }
};
