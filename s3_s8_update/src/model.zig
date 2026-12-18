//! The application side: rows owned by the app, plus what changed since the last published frame.

const std = @import("std");
const stdx = @import("stdx.zig");
const assert = stdx.assert;

pub const label_size_max = 24;

pub const Row = struct {
    label: [label_size_max]u8,
    label_size: u8,
    value: u32,
    color: u32,
    has_badge: bool,

    pub fn text(row: *const Row) []const u8 {
        assert(row.label_size <= label_size_max);
        return row.label[0..row.label_size];
    }
};

pub const Window = struct { start: u32, count: u32 };

pub const Model = struct {
    rows: []Row,
    slots: stdx.SlotPool,
    order: []u32,
    order_count: u32,
    /// Only this range of `order` is on screen; null shows every row.
    window: ?Window,
    column_width: i32,

    dirty: []u32,
    dirty_count: u32,
    dirty_set: []bool,
    list_dirty: bool,
    width_dirty: bool,

    pub fn init(arena: std.mem.Allocator, rows_max: u32) !Model {
        assert(rows_max > 0);
        const rows = try arena.alloc(Row, rows_max);
        const slots = try stdx.SlotPool.init(arena, rows_max);
        const order = try arena.alloc(u32, rows_max);
        const dirty = try arena.alloc(u32, rows_max);
        const dirty_set = try arena.alloc(bool, rows_max);
        @memset(dirty_set, false);
        return .{
            .rows = rows,
            .slots = slots,
            .order = order,
            .order_count = 0,
            .window = null,
            .column_width = 400,
            .dirty = dirty,
            .dirty_count = 0,
            .dirty_set = dirty_set,
            .list_dirty = true,
            .width_dirty = false,
        };
    }

    pub fn insert(model: *Model, index: u32, row: Row) void {
        assert(index <= model.order_count);
        assert(model.order_count < model.order.len);
        const entity = model.slots.acquire();
        model.rows[entity] = row;
        const tail = model.order[index..model.order_count];
        @memmove(model.order[index + 1 ..][0..tail.len], tail);
        model.order[index] = entity;
        model.order_count += 1;
        model.list_dirty = true;
    }

    /// The slot is reusable only after the tree unmounts it, so the caller releases it later.
    pub fn remove(model: *Model, index: u32) u32 {
        assert(index < model.order_count);
        const entity = model.order[index];
        const tail = model.order[index + 1 .. model.order_count];
        @memmove(model.order[index..][0..tail.len], tail);
        model.order_count -= 1;
        model.list_dirty = true;
        return entity;
    }

    pub fn move(model: *Model, options: struct { from: u32, to: u32 }) void {
        assert(options.from < model.order_count);
        assert(options.to < model.order_count);
        const entity = model.order[options.from];
        const tail = model.order[options.from + 1 .. model.order_count];
        @memmove(model.order[options.from..][0..tail.len], tail);
        const rest = model.order[options.to .. model.order_count - 1];
        @memmove(model.order[options.to + 1 ..][0..rest.len], rest);
        model.order[options.to] = entity;
        model.list_dirty = true;
    }

    pub fn notify(model: *Model, entity: u32) void {
        assert(entity < model.rows.len);
        if (model.dirty_set[entity]) return;
        model.dirty_set[entity] = true;
        model.dirty[model.dirty_count] = entity;
        model.dirty_count += 1;
    }

    pub fn visible(model: *const Model) []const u32 {
        const window = model.window orelse return model.order[0..model.order_count];
        assert(window.start + window.count <= model.order_count);
        return model.order[window.start..][0..window.count];
    }

    pub fn clear_dirty(model: *Model) void {
        for (model.dirty[0..model.dirty_count]) |entity| model.dirty_set[entity] = false;
        model.dirty_count = 0;
        model.list_dirty = false;
        model.width_dirty = false;
    }
};

pub fn random_row(random: std.Random) Row {
    var row: Row = .{
        .label = @splat(' '),
        .label_size = random.intRangeAtMost(u8, 6, 14),
        .value = random.uintLessThan(u32, 10_000),
        .color = random.int(u32),
        .has_badge = random.boolean(),
    };
    for (row.label[0..row.label_size]) |*byte| byte.* = random.intRangeAtMost(u8, 'a', 'z');
    return row;
}
