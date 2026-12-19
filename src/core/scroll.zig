//! Things whose content is taller than they are (ADR 0021). Positions are in units of the app from
//! the top of the content, in 64 bits.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const ElementId = @import("keys.zig").ElementId;
const assert = stdx.assert;

pub const none = std.math.maxInt(u32);

/// For the field `scroll` of an element.
pub const Scroll = struct {
    /// Shows how far one is, at the right edge. Transparent for nothing.
    thumb: scene.Color = .transparent,
    /// `Builder.open_rows` writes it.
    rows: ?Rows = null,
};

/// Of a list that only has some of its rows.
pub const Rows = struct {
    count: u32,
    height: f32,
    /// The first one that is described.
    first: u32 = 0,
    end: u32 = 0,

    pub fn top_of(rows: Rows, row: u32) f64 {
        return @as(f64, rows.height) * @as(f64, @floatFromInt(row));
    }

    pub fn total(rows: Rows) f64 {
        return rows.top_of(rows.count);
    }
};

/// Rows are described in groups, so that most steps of a wheel describe nothing.
const group = 8;

/// The rows to describe when nobody knows yet how tall the list will be, apart from that it is not
/// more than `tallest`.
pub fn rows_for(count: u32, height: f32, offset: f64, tallest: f32) Rows {
    assert(height > 0);
    var rows: Rows = .{ .count = count, .height = height };
    if (count == 0) return rows;
    const total = rows.total();
    // If the list is that tall, it cannot go further than this. If it is lower, it can, up to the
    // end.
    const top = std.math.clamp(offset, 0, @max(0, total - tallest));
    // It is painted on whole pixels, so a little of one more may be seen on each side.
    const more = 1;
    const bottom = @min(@max(offset, top) + tallest + more, total);
    const first: u32 = @intFromFloat(@floor(@max(0, top - more) / height));
    const end: u32 = @intFromFloat(@min(@ceil(bottom / height), @as(f64, @floatFromInt(count))));
    rows.first = @min(first, count - 1) / group * group;
    rows.end = @min(std.mem.alignForward(u32, @max(end, rows.first + 1), group), count);
    return rows;
}

/// Names an entry that may have been given to another element since.
pub const Ref = packed struct(u32) {
    slot: u16,
    generation: u16,

    pub const nobody: Ref = @bitCast(@as(u32, none));
};

pub const Entry = struct {
    is_live: bool = false,
    generation: u16 = 0,
    id: ElementId = undefined,
    node: u32 = undefined,
    scroll: Scroll = .{},
    /// What was asked for. `settle` brings it inside the limits.
    offset: f64 = 0,
    viewport: f32 = 0,
    content: f64 = 0,
    /// How far up the described content is painted.
    shift: f32 = 0,
    /// The closest one around it, as of the last time it was painted.
    outer: Ref = .nobody,

    fn offset_max(entry: *const Entry) f64 {
        return @max(0, entry.content - entry.viewport);
    }

    /// Moves as little as possible to show what is between two places of the content. False when it
    /// could already be seen.
    pub fn reveal(entry: *Entry, top: f64, bottom: f64) bool {
        const before = entry.offset;
        if (bottom > entry.offset + entry.viewport) entry.offset = bottom - entry.viewport;
        // If not all of it fits, its start is what matters.
        if (top < entry.offset) entry.offset = top;
        return entry.offset != before;
    }

    /// After the layout. True when the content has to be painted somewhere else.
    pub fn settle(entry: *Entry, viewport: f32, content: f64, pixels_per_unit: f32) bool {
        entry.viewport = viewport;
        entry.content = content;
        entry.offset = std.math.clamp(entry.offset, 0, entry.offset_max());
        const above = if (entry.scroll.rows) |rows| rows.top_of(rows.first) else 0;
        // Before taking away the rows that are not here, or a row would jump a part of a pixel when
        // the first one changes.
        const whole = @round(entry.offset * pixels_per_unit) / pixels_per_unit;
        const shift: f32 = @floatCast(whole - above);
        defer entry.shift = shift;
        return shift != entry.shift;
    }

    /// A list inside of something that scrolls may be taller than the window.
    pub fn tallest(entry: *const Entry, window: f32) f32 {
        return @max(entry.viewport, window);
    }

    /// Whether some row that may be seen is not described.
    pub fn lacks_rows(entry: *const Entry, window: f32) bool {
        const rows = entry.scroll.rows orelse return false;
        const wanted = rows_for(rows.count, rows.height, entry.offset, entry.tallest(window));
        return wanted.first < rows.first or wanted.end > rows.end;
    }

    /// Where the thumb goes in a box, or null when everything can be seen.
    pub fn thumb(entry: *const Entry, box: scene.Rect) ?scene.Rect {
        if (entry.scroll.thumb.alpha == 0 or entry.content <= entry.viewport) return null;
        const width = 4;
        const margin = 2;
        const room = box.height - 2 * margin;
        if (room < 8 or box.width < width + 2 * margin) return null;
        const part: f32 = @floatCast(entry.viewport / entry.content);
        const height = std.math.clamp(room * part, @min(24, room / 2), room);
        const done: f32 = @floatCast(entry.offset / entry.offset_max());
        return .{
            .x = box.x + box.width - width - margin,
            .y = box.y + margin + (room - height) * done,
            .width = width,
            .height = height,
        };
    }
};

pub const Scrolls = struct {
    entries: []Entry,
    used_count: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!Scrolls {
        assert(capacity < std.math.maxInt(u16));
        const entries = try allocator.alloc(Entry, capacity);
        @memset(entries, .{});
        return .{ .entries = entries };
    }

    pub fn deinit(scrolls: *Scrolls, allocator: std.mem.Allocator) void {
        allocator.free(scrolls.entries);
        scrolls.* = undefined;
    }

    /// Whoever calls has counted before that there is room.
    pub fn acquire(scrolls: *Scrolls, id: ElementId, node: u32) u32 {
        for (scrolls.entries, 0..) |*entry, slot| {
            if (entry.is_live) continue;
            const generation = entry.generation +% 1;
            entry.* = .{ .is_live = true, .generation = generation, .id = id, .node = node };
            scrolls.used_count += 1;
            return @intCast(slot);
        }
        unreachable;
    }

    pub fn release(scrolls: *Scrolls, slot: u32) void {
        assert(scrolls.entries[slot].is_live);
        scrolls.entries[slot].is_live = false;
        scrolls.used_count -= 1;
    }

    pub fn ref_of(scrolls: *const Scrolls, slot: u32) Ref {
        return .{ .slot = @intCast(slot), .generation = scrolls.entries[slot].generation };
    }

    /// Null when that element is gone, which is normal for what the user still sees.
    pub fn get(scrolls: *Scrolls, ref: Ref) ?*Entry {
        if (ref == Ref.nobody) return null;
        const entry = &scrolls.entries[ref.slot];
        return if (entry.is_live and entry.generation == ref.generation) entry else null;
    }

    pub fn find(scrolls: *const Scrolls, id: ElementId) ?*Entry {
        if (scrolls.used_count == 0) return null;
        for (scrolls.entries) |*entry| {
            if (entry.is_live and std.meta.eql(entry.id, id)) return entry;
        }
        return null;
    }

    /// From the innermost one outwards, the first one that can still move that way.
    pub fn move(scrolls: *Scrolls, innermost: Ref, distance: f64) ?*Entry {
        var ref = innermost;
        // They are inside each other, so there are no more turns than entries.
        for (0..scrolls.entries.len) |_| {
            const entry = scrolls.get(ref) orelse return null;
            const target = std.math.clamp(entry.offset + distance, 0, entry.offset_max());
            if (target != entry.offset) {
                entry.offset = target;
                return entry;
            }
            ref = entry.outer;
        }
        return null;
    }
};

const expect_equal = std.testing.expectEqual;

test "scroll: rows cover the window from any place, and few more" {
    for ([_]u32{ 0, 1, 7, 8, 9, 100, 100_000 }) |count| {
        for ([_]f32{ 1, 24, 33.3, 500 }) |height| {
            const total = @as(f64, height) * @as(f64, @floatFromInt(count));
            for ([_]f64{ 0, 0.5, total / 3, total - 50, total, total + 900 }) |offset| {
                const window = 300;
                const rows = rows_for(count, height, offset, window);
                try std.testing.expect(rows.end <= count);
                try std.testing.expect(rows.first <= rows.end);
                // Whatever height below the window the list has, what it shows is there.
                for ([_]f32{ 10, 120, window }) |viewport| {
                    const top = std.math.clamp(offset, 0, @max(0, total - viewport));
                    try std.testing.expect(rows.top_of(rows.first) <= top);
                    const bottom = @min(top + viewport, total);
                    try std.testing.expect(rows.top_of(rows.end) >= bottom - 0.01);
                }
                const enough = 2 * (window / height + 1) + 2 * group;
                const described: f32 = @floatFromInt(rows.end - rows.first);
                try std.testing.expect(described <= enough);
            }
        }
    }
}

test "scroll: it shows what is asked for and moves as little as possible" {
    var entry: Entry = .{ .viewport = 100, .content = 1_000, .offset = 200 };
    try std.testing.expect(!entry.reveal(250, 260));
    try expect_equal(200, entry.offset);
    try std.testing.expect(entry.reveal(310, 330));
    try expect_equal(230, entry.offset);
    try std.testing.expect(entry.reveal(50, 70));
    try expect_equal(50, entry.offset);
    // Taller than what can be seen: its start.
    try std.testing.expect(entry.reveal(400, 900));
    try expect_equal(400, entry.offset);
}

test "scroll: at its end, the one around it moves" {
    var scrolls: Scrolls = try .init(std.testing.allocator, 2);
    defer scrolls.deinit(std.testing.allocator);
    const id: ElementId = .{ .view = .{ .index = 0, .generation = 1 }, .key = 1 };
    const outer = scrolls.acquire(id, 0);
    const inner = scrolls.acquire(id, 1);
    for (scrolls.entries) |*entry| {
        entry.viewport = 10;
        entry.content = 30;
    }
    scrolls.entries[inner].outer = scrolls.ref_of(outer);
    const ref = scrolls.ref_of(inner);
    try expect_equal(&scrolls.entries[inner], scrolls.move(ref, 15).?);
    try expect_equal(&scrolls.entries[inner], scrolls.move(ref, 15).?);
    try expect_equal(20, scrolls.entries[inner].offset);
    try expect_equal(&scrolls.entries[outer], scrolls.move(ref, 15).?);
    try expect_equal(null, scrolls.move(.nobody, 15));
    scrolls.release(inner);
    _ = scrolls.acquire(id, 1);
    // The same place, for somebody else.
    try expect_equal(null, scrolls.move(ref, 15));
}
