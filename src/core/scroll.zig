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
    axes: Axes = .vertical,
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

pub const Axes = enum(u8) {
    vertical,
    horizontal,
    both,

    fn has(axes: Axes, axis: Axis) bool {
        return switch (axes) {
            .vertical => axis == .down,
            .horizontal => axis == .across,
            .both => true,
        };
    }
};

pub const Axis = enum(u8) { down, across };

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
    down: Track = .{},
    across: Track = .{},
    /// The closest one around it, as of the last time it was painted.
    outer: Ref = .nobody,

    pub fn track(entry: *Entry, axis: Axis) *Track {
        return switch (axis) {
            .down => &entry.down,
            .across => &entry.across,
        };
    }

    /// After the layout, with what there is on each axis. True when the content has to be painted
    /// somewhere else.
    pub fn settle(entry: *Entry, down: Extent, across: Extent, pixels_per_unit: f32) bool {
        const axes = entry.scroll.axes;
        const above = if (entry.scroll.rows) |rows| rows.top_of(rows.first) else 0;
        const extent_down: Extent = if (axes.has(.down)) down else .{};
        const extent_across: Extent = if (axes.has(.across)) across else .{};
        const moves_down = entry.down.settle(extent_down, above, pixels_per_unit);
        const moves_across = entry.across.settle(extent_across, 0, pixels_per_unit);
        return moves_down or moves_across;
    }

    /// A list inside of something that scrolls may be taller than the window.
    pub fn tallest(entry: *const Entry, window: f32) f32 {
        return @max(entry.down.viewport, window);
    }

    /// Whether some row that may be seen is not described.
    pub fn lacks_rows(entry: *const Entry, window: f32) bool {
        const rows = entry.scroll.rows orelse return false;
        const wanted = rows_for(rows.count, rows.height, entry.down.offset, entry.tallest(window));
        return wanted.first < rows.first or wanted.end > rows.end;
    }

    /// Where the thumb of one axis goes in a box: at its right edge or at its bottom. Null when
    /// everything can be seen that way.
    pub fn thumb(entry: *Entry, axis: Axis, box: scene.Rect) ?scene.Rect {
        const moved = entry.track(axis);
        moved.travel = 0;
        if (entry.scroll.thumb.alpha == 0 or !moved.is_longer()) return null;
        const other = entry.track(if (axis == .down) .across else .down);
        const length = if (axis == .down) box.height else box.width;
        const thickness = if (axis == .down) box.width else box.height;
        // With two of them, the corner is of nobody.
        const corner: f32 = if (other.is_longer()) thumb_strip else 0;
        const room = length - 2 * thumb_margin - corner;
        if (room < 8 or thickness < thumb_strip) return null;
        const part: f32 = @floatCast(moved.viewport / moved.content);
        const size = std.math.clamp(room * part, @min(24, room / 2), room);
        const done: f32 = @floatCast(@min(1, moved.painted / moved.offset_max()));
        moved.travel = room - size;
        const along = thumb_margin + moved.travel * done;
        const beside = thickness - thumb_width - thumb_margin;
        return switch (axis) {
            .down => .{
                .x = box.x + beside,
                .y = box.y + along,
                .width = thumb_width,
                .height = size,
            },
            .across => .{
                .x = box.x + along,
                .y = box.y + beside,
                .width = size,
                .height = thumb_width,
            },
        };
    }
};

pub const thumb_width = 4;
/// Around it. It is grabbed there too.
pub const thumb_margin = 2;
const thumb_strip = thumb_width + 2 * thumb_margin;

/// How much of something is seen at once, and how much there is.
pub const Extent = struct { viewport: f32 = 0, content: f64 = 0 };

/// How far one axis has moved.
pub const Track = struct {
    /// What was asked for. `settle` brings it inside the limits.
    offset: f64 = 0,
    viewport: f32 = 0,
    content: f64 = 0,
    /// How far back the described content is painted.
    shift: f32 = 0,
    /// The offset as it is painted, in whole pixels. The thumb follows it, so both move at once.
    painted: f64 = 0,
    /// How far the thumb can go, as of the last time it was painted. Zero without one.
    travel: f32 = 0,

    pub fn offset_max(track: *const Track) f64 {
        return @max(0, track.content - track.viewport);
    }

    /// Less than this is what a layout rounds, and nobody would see a difference by moving.
    fn is_longer(track: *const Track) bool {
        return track.offset_max() >= 0.5;
    }

    /// False when it is there already.
    pub fn move_to(track: *Track, offset: f64) bool {
        const target = std.math.clamp(offset, 0, track.offset_max());
        defer track.offset = target;
        return target != track.offset;
    }

    /// Moves as little as possible to show what is between two places of the content. False when it
    /// could already be seen.
    pub fn reveal(track: *Track, start: f64, end: f64) bool {
        const before = track.offset;
        if (end > track.offset + track.viewport) track.offset = end - track.viewport;
        // If not all of it fits, its start is what matters.
        if (start < track.offset) track.offset = start;
        return track.offset != before;
    }

    /// `missing` is what comes before the content and was not described.
    fn settle(track: *Track, extent: Extent, missing: f64, pixels_per_unit: f32) bool {
        // The thumb has another size.
        const is_resized = track.viewport != extent.viewport or track.content != extent.content;
        track.viewport = extent.viewport;
        track.content = extent.content;
        track.offset = std.math.clamp(track.offset, 0, track.offset_max());
        // Before taking away the rows that are not here, or a row would jump a part of a pixel when
        // the first one changes.
        track.painted = @round(track.offset * pixels_per_unit) / pixels_per_unit;
        const shift: f32 = @floatCast(track.painted - missing);
        defer track.shift = shift;
        return is_resized or shift != track.shift;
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
    pub fn move(scrolls: *Scrolls, innermost: Ref, axis: Axis, distance: f64) ?*Entry {
        var ref = innermost;
        // They are inside each other, so there are no more turns than entries.
        for (0..scrolls.entries.len) |_| {
            const entry = scrolls.get(ref) orelse return null;
            const track = entry.track(axis);
            if (track.move_to(track.offset + distance)) return entry;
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
    var track: Track = .{ .viewport = 100, .content = 1_000, .offset = 200 };
    try std.testing.expect(!track.reveal(250, 260));
    try expect_equal(200, track.offset);
    try std.testing.expect(track.reveal(310, 330));
    try expect_equal(230, track.offset);
    try std.testing.expect(track.reveal(50, 70));
    try expect_equal(50, track.offset);
    // Taller than what can be seen: its start.
    try std.testing.expect(track.reveal(400, 900));
    try expect_equal(400, track.offset);
}

test "scroll: at its end, the one around it moves" {
    var scrolls: Scrolls = try .init(std.testing.allocator, 2);
    defer scrolls.deinit(std.testing.allocator);
    const id: ElementId = .{ .view = .{ .index = 0, .generation = 1 }, .key = 1 };
    const outer = scrolls.acquire(id, 0);
    const inner = scrolls.acquire(id, 1);
    for (scrolls.entries) |*entry| {
        entry.down = .{ .viewport = 10, .content = 30 };
    }
    scrolls.entries[inner].outer = scrolls.ref_of(outer);
    const ref = scrolls.ref_of(inner);
    try expect_equal(&scrolls.entries[inner], scrolls.move(ref, .down, 15).?);
    try expect_equal(&scrolls.entries[inner], scrolls.move(ref, .down, 15).?);
    try expect_equal(20, scrolls.entries[inner].down.offset);
    try expect_equal(&scrolls.entries[outer], scrolls.move(ref, .down, 15).?);
    try expect_equal(null, scrolls.move(.nobody, .down, 15));
    // Nothing goes sideways.
    try expect_equal(null, scrolls.move(ref, .across, 15));
    scrolls.release(inner);
    _ = scrolls.acquire(id, 1);
    // The same place, for somebody else.
    try expect_equal(null, scrolls.move(ref, .down, 15));
}
