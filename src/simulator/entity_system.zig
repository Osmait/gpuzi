//! Drives `core.Store` against a plain list that remembers every entity ever created: what it
//! should hold, whether it lives and whether it is marked. The list shares no code with the store.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");

/// Counts who has been freed, to notice a leak and also freeing twice.
const Freed = struct { count: u32 = 0, last: u32 = 0 };

/// As the builder keeps an element.
const KeptElement = @FieldType(std.meta.Child(@FieldType(core.Builder, "described")), "element");

/// A view with data.
const Note = struct {
    const Context = core.Context(Note);

    state: struct { value: u32, ordinal: u32 },
    data: struct {
        freed: *Freed,
        /// Always the value, in the memory that only goes back because the note says how.
        twin: u32,
    },

    pub fn deinit(note: *Note) void {
        note.data.freed.count += 1;
        note.data.freed.last = note.state.ordinal;
        // Whoever reads the memory afterwards must notice.
        note.* = undefined;
    }

    pub fn snapshot(note: *const Note, room: []u8) ?usize {
        if (room.len < 4) return null;
        std.mem.writeInt(u32, room[0..4], note.data.twin, .little);
        return 4;
    }

    pub fn restore(note: *Note, bytes: []const u8) void {
        note.data.twin = std.mem.readInt(u32, bytes[0..4], .little);
    }

    pub fn set(note: *Note, context: *Context, value: u32) void {
        note.state.value = value;
        note.data.twin = value;
        context.notify();
    }

    /// Changes itself after it is gone, as the button that closes a dialog may do.
    pub fn close(note: *Note, context: *Context) void {
        stdx.assert(context.destroy(context.entity));
        stdx.assert(!context.destroy(context.entity));
        stdx.assert(context.read(context.entity) == null);
        note.state.value += 1;
        context.notify();
    }

    /// Writes in another one while it runs.
    pub fn pass(_: *Note, context: *Context, target: core.Entity(Model)) void {
        const lease = context.lease(target) orelse return;
        defer lease.release();
        lease.value.state.value +%= 1;
    }

    pub fn describe(note: *const Note, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .key = note.state.value,
            .on_click = context.on_with(.set, note.state.value),
        });
    }
};

/// Neither a view nor an owner of memory, and of another size.
const Model = struct {
    state: struct { value: u32, padding: [3]u32 = @splat(0) },

    pub fn set(model: *Model, _: *core.Context(Model), value: u32) void {
        model.state.value = value;
    }
};

pub const EntitySystem = struct {
    pub const name = "entities";
    /// Its fault is in `tests/faults.zon`.
    pub const checks = [_][]const u8{"goes_back"};
    const Type = enum { note, model };
    /// Entities are named by the order of their creation, so a trace still makes sense after
    /// removing events.
    pub const Event = union(enum) {
        create: struct { type: Type, value: u32 },
        destroy: u32,
        destroy_leased: u32,
        close: u32,
        update: struct { ordinal: u32, value: u32 },
        click: struct { ordinal: u32, value: u32 },
        pass: struct { ordinal: u32, target: u32 },
        notify: u32,
        take: u32,
        describe: u32,
        frame,
        /// Something ran, and the history looks at what changed.
        remember,
        /// To the moment that many before the last one.
        go_to: u32,
        go_on,
    };
    /// Without moments there is no history.
    pub const Options = struct { notes_max: u32, models_max: u32, moments_max: u32 = 0 };
    pub const Situation = enum {
        full,
        place_reused,
        stale_lease,
        stale_click,
        stale_notify,
        stale_describe,
        marked_twice,
        destroyed_marked,
        destroyed_leased,
        destroyed_twice,
        passed_to_the_dead,
        frame_with_many,
        frame_with_none,
        nothing_to_remember,
        forgot_the_oldest,
        went_back,
        went_forward,
        brought_the_dead_back,
        kept_the_dead,
        went_on_from_the_past,
    };

    /// What the model knows of a moment: every entity that there was, in the order of creation.
    const Moment = struct { values: []const ?u32 };

    const Record = struct {
        type: Type,
        handle: stdx.Handle,
        value: u32,
        live: bool = true,
        dirty: bool,
    };

    store: core.Store,
    builder: core.Builder,
    freed: *Freed,
    records: std.ArrayList(Record) = .empty,
    options: Options,
    stale_clicks: u32 = 0,
    history: ?*core.History = null,
    moments: std.ArrayList(Moment) = .empty,
    seen: ?u32 = null,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        // More than 64 in all, so the marks need a second word.
        const is_large = prng.chance(20);
        return .{
            .notes_max = if (is_large) prng.between(60, 70) else prng.between(1, 6),
            .models_max = prng.between(1, 6),
            .moments_max = if (prng.chance(60)) prng.between(2, 9) else 0,
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !EntitySystem {
        const freed = try arena.create(Freed);
        freed.* = .{};
        var store: core.Store = try .init(arena, &.{
            .of(Model, options.models_max),
            .of(Note, options.notes_max),
        });
        var history: ?*core.History = null;
        if (options.moments_max > 0) {
            history = try arena.create(core.History);
            // As small as it can be without any moment leaving for want of room, so that the end
            // of the room is often in the middle of them.
            const entity_bytes_max = 48;
            const moment_bytes_max = (options.notes_max + options.models_max) * entity_bytes_max;
            history.?.* = try .init(arena, .{
                .moments_max = options.moments_max,
                .bytes_max = (options.moments_max + 2) * moment_bytes_max,
                .graves_max = 512,
                .grave_bytes_max = 64 << 10,
            }, &store);
            store.history = history;
        }
        return .{
            .store = store,
            .history = history,
            .builder = try .init(arena, .{ .elements = 4 }),
            .freed = freed,
            .options = options,
            .situations = situations,
        };
    }

    pub fn random_event(system: *const EntitySystem, prng: *stdx.Prng) Event {
        const value: u32 = @truncate(prng.next());
        const count: u32 = @intCast(system.records.items.len);
        // Large stores have to fill up too.
        const create_percent: u32 = if (system.options.notes_max > 10) 45 else 25;
        if (count == 0 or prng.chance(create_percent)) {
            const kind: Type = if (prng.chance(75)) .note else .model;
            return .{ .create = .{ .type = kind, .value = value } };
        }
        const ordinal = system.random_ordinal(prng);
        if (system.history != null and prng.chance(if (system.seen == null) 30 else 70)) {
            if (system.seen == null and prng.chance(75)) return .remember;
            if (prng.chance(25)) return .go_on;
            return .{ .go_to = prng.below(10) };
        }
        return switch (prng.below(24)) {
            0, 1 => .{ .destroy = ordinal },
            2 => .{ .destroy_leased = ordinal },
            3 => .{ .close = ordinal },
            4...7 => .{ .update = .{ .ordinal = ordinal, .value = value } },
            8...12 => .{ .click = .{ .ordinal = ordinal, .value = value } },
            13...14 => .{ .pass = .{
                .ordinal = ordinal,
                .target = system.random_ordinal(prng),
            } },
            15...17 => .{ .notify = ordinal },
            18, 19 => .{ .take = ordinal },
            20, 21 => .{ .describe = ordinal },
            else => .frame,
        };
    }

    /// Mostly recent ones: the old ones are nearly always gone.
    fn random_ordinal(system: *const EntitySystem, prng: *stdx.Prng) u32 {
        const count: u32 = @intCast(system.records.items.len);
        const live_max = system.options.notes_max + system.options.models_max;
        const reach = @min(count, if (prng.chance(80)) 2 * live_max else count);
        return count - 1 - prng.below(reach);
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .frame, .remember, .go_on => return null,
            .create => |create| {
                if (create.value == 0) return null;
                return .{ .create = .{ .type = create.type, .value = create.value / 2 } };
            },
            inline .update, .click => |target, tag| {
                if (target.value == 0) return null;
                return @unionInit(Event, @tagName(tag), .{
                    .ordinal = target.ordinal,
                    .value = target.value / 2,
                });
            },
            .pass => |pass| {
                if (pass.target == 0) return null;
                return .{ .pass = .{ .ordinal = pass.ordinal, .target = pass.target / 2 } };
            },
            inline else => |ordinal, tag| {
                if (ordinal == 0) return null;
                return @unionInit(Event, @tagName(tag), ordinal / 2);
            },
        }
    }

    /// Returns a value that describes what was observed, for comparing runs.
    pub fn apply(system: *EntitySystem, arena: std.mem.Allocator, event: Event) !u64 {
        // The app is stopped while somebody looks at another moment. It is still described.
        const is_stopped = switch (event) {
            .take, .describe, .frame, .go_to, .go_on => false,
            else => system.seen != null,
        };
        if (is_stopped) {
            if (event != .click) return 0;
            // As a click in another window, which must not reach what is of the past.
            return system.click_while_stopped(event.click.ordinal, event.click.value);
        }
        const observed: u64 = switch (event) {
            .create => |create| try system.apply_create(arena, create.type, create.value),
            .destroy => |ordinal| try system.apply_destroy(ordinal),
            .destroy_leased => |ordinal| try system.apply_destroy_leased(ordinal),
            .close => |ordinal| try system.apply_close(ordinal),
            .update => |update| try system.apply_update(update.ordinal, update.value),
            .click => |click| try system.apply_click(click.ordinal, click.value),
            .pass => |pass| try system.apply_pass(pass.ordinal, pass.target),
            .notify => |ordinal| try system.apply_notify(ordinal),
            .take => |ordinal| try system.apply_take(ordinal),
            .describe => |ordinal| try system.apply_describe(ordinal),
            .frame => try system.apply_frame(),
            .remember => try system.apply_remember(arena),
            .go_to => |back| try system.apply_go_to(arena, back),
            .go_on => system.apply_go_on(),
        };
        try system.check();
        return observed;
    }

    /// Everything that the model knows, after every event.
    fn check(system: *EntitySystem) !void {
        var dirty_count: u32 = 0;
        for (system.records.items) |record| {
            dirty_count += @intFromBool(record.dirty);
            const value = system.read(record) orelse {
                if (record.live) return error.LiveEntityNotFound;
                continue;
            };
            if (!record.live) return error.DeadEntityAnswered;
            if (value != record.value) return error.StateChanged;
        }
        if (system.store.dirty_count != dirty_count) return error.DirtyCountDiffers;
        if (system.freed.count != system.count_freed()) return error.FreedCountDiffers;
        if (system.store.dropped_destroyed_count != system.stale_clicks) {
            return error.DroppedCountDiffers;
        }
        if (system.store.dropped_unknown_count != 0) return error.FunctionNotFound;
    }

    fn read(system: *const EntitySystem, record: Record) ?u32 {
        switch (record.type) {
            .note => {
                const note = system.store.read(note_of(record)) orelse return null;
                // Another number, so that `check` sees that they are not together.
                return if (note.data.twin == note.state.value) note.state.value else ~record.value;
            },
            .model => {
                const model = system.store.read(model_of(record)) orelse return null;
                return model.state.value;
            },
        }
    }

    fn note_of(record: Record) core.Entity(Note) {
        stdx.assert(record.type == .note);
        return .{ .handle = record.handle };
    }

    fn model_of(record: Record) core.Entity(Model) {
        stdx.assert(record.type == .model);
        return .{ .handle = record.handle };
    }

    fn find(system: *EntitySystem, ordinal: u32) ?*Record {
        if (ordinal >= system.records.items.len) return null;
        return &system.records.items[ordinal];
    }

    fn reached(system: *EntitySystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    fn apply_create(
        system: *EntitySystem,
        arena: std.mem.Allocator,
        kind: Type,
        value: u32,
    ) !u64 {
        var live_count: u32 = 0;
        for (system.records.items) |record| {
            live_count += @intFromBool(record.live and record.type == kind);
        }
        const limit = if (kind == .note) system.options.notes_max else system.options.models_max;
        const is_full = live_count == limit;
        const ordinal: u32 = @intCast(system.records.items.len);
        const handle = system.create_entity(kind, value, ordinal) catch {
            if (!is_full) return error.RefusedWithRoom;
            system.reached(.full);
            return 0;
        };
        if (is_full) return error.AcceptedWhenFull;
        for (system.records.items) |record| {
            if (record.handle.index != handle.index) continue;
            if (record.live) return error.LivePlaceReused;
            if (record.handle.generation == handle.generation) return error.HandleRepeated;
            system.reached(.place_reused);
        }
        try system.records.append(arena, .{
            .type = kind,
            .handle = handle,
            .value = value,
            .dirty = kind == .note,
        });
        return @as(u64, handle.generation) << 32 | handle.index;
    }

    fn create_entity(system: *EntitySystem, kind: Type, value: u32, ordinal: u32) !stdx.Handle {
        switch (kind) {
            .note => {
                const note = try system.store.create(Note, .{
                    .state = .{ .value = value, .ordinal = ordinal },
                    .data = .{ .freed = system.freed, .twin = value },
                });
                return note.handle;
            },
            .model => {
                const model = try system.store.create(Model, .{ .state = .{ .value = value } });
                return model.handle;
            },
        }
    }

    fn apply_destroy(system: *EntitySystem, ordinal: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        const destroyed = switch (record.type) {
            .note => system.store.destroy(note_of(record.*)),
            .model => system.store.destroy(model_of(record.*)),
        };
        if (destroyed != record.live) return error.DestroyAnsweredWrong;
        if (!destroyed) {
            system.reached(.destroyed_twice);
            return 0;
        }
        return system.bury(ordinal);
    }

    /// Updates the model. The data must be gone by now, and of the right entity.
    fn bury(system: *EntitySystem, ordinal: u32) !u64 {
        const record = &system.records.items[ordinal];
        if (record.dirty) system.reached(.destroyed_marked);
        record.live = false;
        record.dirty = false;
        if (record.type == .model) return 1;
        if (system.is_remembered(ordinal)) {
            system.reached(.kept_the_dead);
            return 3;
        }
        if (system.freed.last != ordinal) return error.FreedAnother;
        return 2;
    }

    /// Whether it lives in some moment.
    fn is_remembered(system: *const EntitySystem, ordinal: usize) bool {
        for (system.moments.items) |moment| {
            if (ordinal < moment.values.len and moment.values[ordinal] != null) return true;
        }
        return false;
    }

    /// The notes that are gone, and that no moment can bring back.
    fn count_freed(system: *const EntitySystem) u32 {
        var count: u32 = 0;
        for (system.records.items, 0..) |record, ordinal| {
            if (record.type != .note or record.live) continue;
            count += @intFromBool(!system.is_remembered(ordinal));
        }
        return count;
    }

    fn apply_remember(system: *EntitySystem, arena: std.mem.Allocator) !u64 {
        const history = system.history orelse return 0;
        history.remember(&system.store, 0);
        const values = try arena.alloc(?u32, system.records.items.len);
        for (system.records.items, values) |record, *value| {
            value.* = if (record.live) record.value else null;
        }
        const moments = &system.moments;
        if (moments.items.len > 0 and is_same(moments.getLast().values, values)) {
            system.reached(.nothing_to_remember);
        } else {
            if (moments.items.len == system.options.moments_max) {
                _ = moments.orderedRemove(0);
                system.reached(.forgot_the_oldest);
            }
            try moments.append(arena, .{ .values = values });
        }
        if (history.count != moments.items.len) return error.MomentsDiffer;
        return moments.items.len;
    }

    fn is_same(before: []const ?u32, after: []const ?u32) bool {
        for (after, 0..) |value, ordinal| {
            const old = if (ordinal < before.len) before[ordinal] else null;
            if (old != value) return false;
        }
        return true;
    }

    fn apply_go_to(system: *EntitySystem, arena: std.mem.Allocator, back: u32) !u64 {
        const history = system.history orelse return 0;
        // As whoever goes back does: the last moment is the one of now.
        if (system.seen == null) _ = try system.apply_remember(arena);
        const count: u32 = @intCast(system.moments.items.len);
        const index = count - 1 - back % count;
        const before = system.seen orelse count - 1;
        if (index < before) system.reached(.went_back);
        if (index > before) system.reached(.went_forward);
        if (!history.show(&system.store, index)) return error.NoRoomToGoBack;
        system.seen = index;
        const values = system.moments.items[index].values;
        for (system.records.items, 0..) |*record, ordinal| {
            const value = if (ordinal < values.len) values[ordinal] else null;
            if (value != null and !record.live) system.reached(.brought_the_dead_back);
            record.live = value != null;
            if (value) |some| record.value = some;
            record.dirty = record.live and record.type == .note;
        }
        return index;
    }

    fn apply_go_on(system: *EntitySystem) u64 {
        const seen = system.seen orelse return 0;
        if (seen + 1 < system.moments.items.len) system.reached(.went_on_from_the_past);
        system.history.?.go_on(&system.store);
        system.moments.items.len = seen + 1;
        system.seen = null;
        return 1;
    }

    /// Whoever leased it goes on using it, and only then its memory goes away.
    fn apply_destroy_leased(system: *EntitySystem, ordinal: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        if (record.type != .note) return 0;
        const note = note_of(record.*);
        const lease = system.store.lease(note) orelse return system.refused(record, .stale_lease);
        if (!record.live) return error.DeadEntityLeased;
        const freed_before = system.freed.count;
        if (!system.store.destroy(note)) return error.DestroyAnsweredWrong;
        if (system.store.lease(note) != null) return error.DeadEntityLeased;
        if (system.freed.count != freed_before) return error.FreedWhileLeased;
        if (lease.value.state.value != record.value) return error.StateChanged;
        lease.release();
        system.reached(.destroyed_leased);
        return system.bury(ordinal);
    }

    fn refused(system: *EntitySystem, record: *const Record, situation: Situation) !u64 {
        if (record.live) return error.LiveEntityNotFound;
        system.reached(situation);
        return 0;
    }

    fn apply_close(system: *EntitySystem, ordinal: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        if (record.type != .note) return 0;
        if (!try system.dispatch(record, note_of(record.*).on(.close))) return 0;
        return system.bury(ordinal);
    }

    /// False when the entity was gone, as the model expected.
    fn dispatch(system: *EntitySystem, record: *const Record, handler: core.Handler) !bool {
        switch (system.store.dispatch(handler)) {
            .ran => if (!record.live) return error.DeadEntityRan,
            .entity_destroyed => {
                if (record.live) return error.LiveEntityNotFound;
                system.stale_clicks += 1;
                system.reached(.stale_click);
            },
            .function_unknown => return error.FunctionNotFound,
            .stopped => return error.StoppedWithoutReason,
        }
        return record.live;
    }

    /// The rest of `check` then sees that nothing changed.
    fn click_while_stopped(system: *EntitySystem, ordinal: u32, value: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        const handler = switch (record.type) {
            .note => note_of(record.*).on_with(.set, value),
            .model => model_of(record.*).on_with(.set, value),
        };
        if (system.store.dispatch(handler) != .stopped) return error.RanInThePast;
        try system.check();
        return 0;
    }

    fn apply_update(system: *EntitySystem, ordinal: u32, value: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        switch (record.type) {
            .note => {
                var lease = system.store.lease(note_of(record.*)) orelse
                    return system.refused(record, .stale_lease);
                lease.value.state.value = value;
                lease.value.data.twin = value;
                lease.context.notify();
                lease.release();
                system.mark(record);
            },
            .model => {
                const lease = system.store.lease(model_of(record.*)) orelse
                    return system.refused(record, .stale_lease);
                lease.value.state.value = value;
                lease.release();
            },
        }
        if (!record.live) return error.DeadEntityLeased;
        record.value = value;
        return 1;
    }

    fn mark(system: *EntitySystem, record: *Record) void {
        if (record.dirty) system.reached(.marked_twice);
        record.dirty = true;
    }

    fn apply_click(system: *EntitySystem, ordinal: u32, value: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        const handler = switch (record.type) {
            .note => note_of(record.*).on_with(.set, value),
            .model => model_of(record.*).on_with(.set, value),
        };
        if (!try system.dispatch(record, handler)) return 0;
        record.value = value;
        if (record.type == .note) system.mark(record);
        return 1;
    }

    fn apply_pass(system: *EntitySystem, ordinal: u32, target_ordinal: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        const target = system.find(target_ordinal) orelse return 0;
        if (record.type != .note or target.type != .model) return 0;
        const handler = note_of(record.*).on_with(.pass, model_of(target.*));
        if (!try system.dispatch(record, handler)) return 0;
        if (!target.live) {
            system.reached(.passed_to_the_dead);
            return 1;
        }
        target.value +%= 1;
        return 2;
    }

    fn apply_notify(system: *EntitySystem, ordinal: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        if (record.type != .note) return 0;
        const count = system.store.notified_count;
        system.store.notify(note_of(record.*));
        const counted = system.store.notified_count - count;
        if (counted != @intFromBool(record.live)) return error.NotifiedCountDiffers;
        if (record.live) system.mark(record) else system.reached(.stale_notify);
        return counted;
    }

    fn apply_take(system: *EntitySystem, ordinal: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        const taken = system.store.take_dirty(record.handle);
        if (taken != record.dirty) return error.MarkAnsweredWrong;
        record.dirty = false;
        return @intFromBool(taken);
    }

    fn apply_describe(system: *EntitySystem, ordinal: u32) !u64 {
        const record = system.find(ordinal) orelse return 0;
        if (record.type != .note) return 0;
        const element = try system.describe(record.handle);
        if (!record.live) {
            system.reached(.stale_describe);
            const is_empty = element.key == 0 and element.on_click == null and
                element.view == null and element.text == null and element.fill.alpha == 0;
            if (!is_empty) return error.DeadViewDescribed;
            return 0;
        }
        if (element.key != record.value) return error.DescribedAnother;
        if (!std.meta.eql(element.on_click.?.entity, record.handle)) return error.DescribedAnother;
        return element.key;
    }

    fn describe(system: *EntitySystem, view: stdx.Handle) !KeptElement {
        system.builder.clear();
        const source = system.store.source();
        try source.describe(source.context, view, &system.builder);
        if (system.builder.count != 1) return error.DescribedAnother;
        return system.builder.described[0].element;
    }

    /// Visits every marked view once, in the same order every time.
    fn apply_frame(system: *EntitySystem) !u64 {
        var observed: u64 = 0;
        var count: u32 = 0;
        var previous: ?u32 = null;
        var views = system.store.dirty_views();
        while (views.next()) |view| {
            if (previous != null and view.index <= previous.?) return error.FrameOutOfOrder;
            previous = view.index;
            const record = for (system.records.items) |*record| {
                if (std.meta.eql(record.handle, view)) break record;
            } else return error.UnknownViewMarked;
            if (!record.dirty) return error.CleanViewMarked;
            const element = try system.describe(view);
            if (element.key != record.value) return error.DescribedAnother;
            if (!system.store.take_dirty(view)) return error.MarkAnsweredWrong;
            record.dirty = false;
            observed = observed *% 31 +% view.index;
            count += 1;
        }
        for (system.records.items) |record| if (record.dirty) return error.MarkForgotten;
        system.reached(if (count == 0) .frame_with_none else .frame_with_many);
        return observed;
    }
};
