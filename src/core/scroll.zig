//! Things whose content is taller than they are (ADR 0021). Positions are in units of the app from
//! the top of the content, in 64 bits.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const ElementId = @import("keys.zig").ElementId;
const measured_zig = @import("measured.zig");
const Block = measured_zig.Block;
const RowPlace = measured_zig.RowPlace;
const group = measured_zig.group;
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
    /// Of each one, or of the lowest one when each has its own.
    height: f32,
    /// The first one that is described.
    first: u32 = 0,
    end: u32 = 0,
    /// Of the list, above its rows and below them. It scrolls with them, so a row is seen under it
    /// until it has left the box.
    padding: Padding = .{},
    /// Null when all of them are as tall.
    own: ?measured_zig.Own = null,

    pub const Padding = struct {
        top: f32 = 0,
        bottom: f32 = 0,

        /// One that makes no sense is refused later, with the rest of the style.
        pub fn of(style: *const layout.Style) Padding {
            const padding = style.padding;
            return .{ .top = length_of(padding.top), .bottom = length_of(padding.bottom) };
        }

        fn length_of(value: f32) f32 {
            return if (std.math.isFinite(value)) @max(0, value) else 0;
        }
    };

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
};

/// Apart from `Axes`, which apps use and know nothing of `Axis`.
pub fn goes_along(axes: Axes, axis: Axis) bool {
    return switch (axes) {
        .vertical => axis == .down,
        .horizontal => axis == .across,
        .both => true,
    };
}

pub const Axis = enum(u8) { down, across };

/// The rows to describe when nobody knows yet how tall the list will be, apart from that it is not
/// more than `tallest`.
pub fn rows_for(
    count: u32,
    height: f32,
    offset: f64,
    tallest: f32,
    padding: Rows.Padding,
) Rows {
    assert(height > 0);
    var rows: Rows = .{ .count = count, .height = height, .padding = padding };
    if (count == 0) return rows;
    const total = rows.total();
    // If the list is that tall, it cannot go further than this. If it is lower, it can, up to the
    // end.
    const top = std.math.clamp(offset, 0, @max(0, total - tallest));
    // It is painted on whole pixels, so a little of one more may be seen on each side.
    const more = 1;
    const bottom = @min(@max(offset, top) + tallest + more, total);
    const first: u32 = @intFromFloat(@floor(@max(0, top - padding.top - more) / height));
    const end: u32 = @intFromFloat(@min(@ceil(bottom / height), @as(f64, @floatFromInt(count))));
    rows.first = @min(first, count - 1) / group * group;
    rows.end = @min(std.mem.alignForward(u64, @max(end, rows.first + 1), group), count);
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
    /// Only of a list whose rows have any height.
    measured: measured_zig.Measured = .{},
    /// How many times in a row it was exactly as tall as the rows that are described.
    grown_count: u8 = 0,
    /// Whether somebody heard that it has no end.
    is_told: bool = false,
    /// How many frames in a row it asked for by itself, while it was this tall.
    asked_count: u8 = 0,
    asked_height: f32 = 0,
    /// What a view was told of its place, until that is no longer so.
    told: ?Told = null,
    /// How many times in a row a layout alone changed it.
    told_count: u8 = 0,

    const Told = struct { number: i64, is_at_end: bool };

    /// A view that says something else at the end of a list may move that end, and so on for ever.
    const told_max = 8;

    /// Two or three are enough for any list whose rows are as tall as it says.
    const asked_max = 16;

    /// Once may be a coincidence. The next time what is described is taller than the list was, so
    /// if they are equal again, it is because the list grows with them.
    const grown_max = 2;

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
        const above = entry.block_top();
        const extent_down: Extent = if (goes_along(axes, .down)) down else .{};
        const extent_across: Extent = if (goes_along(axes, .across)) across else .{};
        const moves_down = entry.down.settle(extent_down, above, pixels_per_unit);
        const moves_across = entry.across.settle(extent_across, 0, pixels_per_unit);
        return moves_down or moves_across;
    }

    /// A list inside of something that scrolls may be taller than the window.
    pub fn tallest(entry: *const Entry, window: f32) f32 {
        const padding: Rows.Padding = if (entry.scroll.rows) |rows| rows.padding else .{};
        return @max(entry.down.viewport + padding.top + padding.bottom, window);
    }

    /// Whether some row that may be seen is not described.
    pub fn lacks_rows(entry: *const Entry, window: f32) bool {
        const rows = entry.scroll.rows orelse return false;
        if (rows.own != null) return entry.lacks_measured(rows, window);
        const height = entry.tallest(window);
        const wanted = rows_for(rows.count, rows.height, entry.down.offset, height, rows.padding);
        return wanted.first < rows.first or wanted.end > rows.end;
    }

    /// After a layout. Another frame would describe the rows that this one lacks.
    pub fn ask(entry: *Entry, window: f32) enum { rests, asks, never_rests } {
        const is_as_tall = entry.asked_height == entry.down.viewport;
        entry.asked_height = entry.down.viewport;
        if (!is_as_tall or !entry.lacks_rows(window)) entry.asked_count = 0;
        if (!entry.lacks_rows(window)) return .rests;
        if (entry.asked_count == asked_max) return .never_rests;
        entry.asked_count += 1;
        return .asks;
    }

    /// After a layout. True when the list is as tall as its rows, and then no number of them would
    /// ever be enough.
    pub fn is_endless(entry: *Entry) bool {
        const rows = entry.scroll.rows orelse return false;
        const height = if (rows.own != null)
            entry.measured.block_height
        else
            @as(f64, @floatFromInt(rows.end - rows.first)) * rows.height;
        const is_as_tall = rows.end < rows.count and @abs(height - entry.down.viewport) < 0.5;
        entry.grown_count = if (is_as_tall) @min(entry.grown_count + 1, grown_max) else 0;
        return entry.grown_count == grown_max;
    }

    fn lacks_measured(entry: *const Entry, rows: Rows, window: f32) bool {
        const measured = &entry.measured;
        if (rows.count == 0) return false;
        if (measured.aim != null) return true;
        const top = entry.down.offset;
        // It is painted on whole pixels, so a little of one more may be seen on each side.
        const margin = 1;
        const highest = top - rows.padding.top - margin;
        if (rows.first > 0 and highest < measured.block_top) return true;
        const bottom = measured.block_top + measured.block_height;
        return rows.end < rows.count and top + entry.tallest(window) + margin > bottom;
    }

    /// Where the content that is described starts. The rest of a list is before it and after it.
    pub fn block_top(entry: *const Entry) f64 {
        const rows = entry.scroll.rows orelse return 0;
        return if (rows.own != null) entry.measured.block_top else rows.top_of(rows.first);
    }

    /// How far down this list goes, as of the last layout. A list that does not have all of its
    /// rows here goes on without anybody knowing how far.
    pub fn extent_of(entry: *const Entry, rows: Rows, viewport: f32) Extent {
        if (rows.own == null) return .{ .viewport = viewport, .end = rows.total() };
        const endless = std.math.inf(f64);
        const top = entry.measured.block_top;
        return .{
            .viewport = viewport,
            .start = if (rows.first == 0) top else -endless,
            .end = if (rows.end == rows.count) top + entry.measured.block_height else endless,
        };
    }

    /// Null when nobody can tell how far it is from its start.
    pub fn distance(entry: *const Entry) ?[2]f64 {
        if (entry.scroll.rows) |rows| if (rows.own != null) return null;
        return .{ entry.across.painted, entry.down.painted };
    }

    /// Which row is the first one that is seen. Null for what has no rows.
    pub fn row_place(entry: *const Entry, block: *const Block) ?RowPlace {
        const rows = entry.scroll.rows orelse return null;
        if (rows.own) |own| return entry.measured.place_seen(block, own, entry.down.offset);
        if (rows.count == 0) return null;
        const offset = entry.down.offset;
        const row = @floor((offset + 0.5) / rows.height);
        // Until the next frame it may be past the end, by more rows than a list can have.
        const last: f64 = @floatFromInt(rows.count - 1);
        const number: u32 = @intFromFloat(@min(row, last));
        return .{
            .number = number,
            .hidden = @max(0, offset - rows.top_of(number)),
            .is_at_end = offset >= entry.down.last() - 0.5,
        };
    }

    /// From here on `has_new_place` says when this is not so any more.
    pub fn tell_place(entry: *Entry, place: RowPlace) void {
        entry.told = .{ .number = place.number, .is_at_end = place.is_at_end };
    }

    /// True once for each time that it was told, and never for a part of a row.
    pub fn has_new_place(
        entry: *Entry,
        place: ?RowPlace,
        cause: enum { layout, move },
    ) bool {
        if (cause == .move) entry.told_count = 0;
        const told = entry.told orelse return false;
        if (place) |now| if (now.number == told.number and now.is_at_end == told.is_at_end) {
            if (cause == .layout) entry.told_count = 0;
            return false;
        };
        if (entry.told_count == told_max) return false;
        if (cause == .layout) entry.told_count += 1;
        entry.told = null;
        return true;
    }

    /// Holds on to a row that is seen, now that the list moved or that its rows were measured.
    pub fn hold(entry: *Entry, block: *const Block, window: f32) void {
        const own = entry.scroll.rows.?.own.?;
        const down = &entry.down;
        entry.measured.hold(
            block,
            own.numbered_from,
            down.offset,
            entry.tallest(window),
            down.viewport,
        );
        entry.measured.is_at_end = down.offset >= down.last() - 0.5;
    }

    /// At its start a list is on a whole pixel, as any other thing that scrolls. Where it starts is
    /// only known when its first row is here, and then all of it moves by a part of a pixel.
    pub fn straighten(entry: *Entry, pixels_per_unit: f32) void {
        const top = entry.measured.block_top;
        const moved = @round(top * pixels_per_unit) / pixels_per_unit - top;
        entry.measured.block_top += moved;
        entry.down.offset += moved;
    }

    /// The rows that it will show have not been measured, so the next layout says where they are.
    pub fn aim(entry: *Entry, block: *const Block, wanted: measured_zig.Aim) void {
        entry.measured.aim_at(block, entry.scroll.rows.?.own.?, wanted, .{
            .offset = entry.down.offset,
            .height = entry.down.viewport,
        });
        entry.down.start = -std.math.inf(f64);
        entry.down.end = std.math.inf(f64);
    }

    /// False when it is at its end already.
    fn move(entry: *Entry, axis: Axis, by: f64) bool {
        const moved = entry.track(axis);
        const has_moved = moved.move_to(moved.offset + by);
        // It goes on from the guess of where the aim was.
        if (axis == .down and has_moved) entry.measured.aim = null;
        return has_moved;
    }

    /// Which part of everything is seen, and how much of it is before that.
    fn part_seen(entry: *Entry, axis: Axis) struct { seen: f64, done: f64 } {
        const moved = entry.track(axis);
        const measured = &entry.measured;
        if (!moved.is_known()) return .{ .seen = measured.seen, .done = measured.done };
        const done = (moved.painted - moved.start) / (moved.last() - moved.start);
        return .{ .seen = moved.viewport / (moved.end - moved.start), .done = @min(1, done) };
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
        const part = entry.part_seen(axis);
        const wanted = room * @as(f32, @floatCast(part.seen));
        const size = std.math.clamp(wanted, @min(24, room / 2), room);
        moved.travel = room - size;
        const along = thumb_margin + moved.travel * @as(f32, @floatCast(part.done));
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

/// How much of something is seen at once, and where all that there is starts and ends.
pub const Extent = struct { viewport: f32 = 0, start: f64 = 0, end: f64 = 0 };

/// What a layout may add or take away by rounding.
const rounds_max = 0.5;

/// How far one axis has moved.
pub const Track = struct {
    /// What was asked for. `settle` brings it inside the limits.
    offset: f64 = 0,
    viewport: f32 = 0,
    /// Where the content starts and ends. Without an end when some rows were never measured.
    start: f64 = 0,
    end: f64 = 0,
    /// How far back the described content is painted.
    shift: f32 = 0,
    /// The offset as it is painted, in whole pixels. The thumb follows it, so both move at once.
    painted: f64 = 0,
    /// How far the thumb can go, as of the last time it was painted. Zero without one.
    travel: f32 = 0,

    /// As far as the offset may go. What only seems longer does not move, or it would keep the
    /// first turn of the wheel from what is around it.
    pub fn last(track: *const Track) f64 {
        return if (track.is_longer()) track.end - track.viewport else track.start;
    }

    pub fn is_known(track: *const Track) bool {
        return std.math.isFinite(track.end - track.start);
    }

    /// Less than this is what a layout rounds, and nobody would see a difference by moving.
    fn is_longer(track: *const Track) bool {
        return track.end - track.start - track.viewport >= rounds_max;
    }

    /// False when it is there already.
    pub fn move_to(track: *Track, offset: f64) bool {
        const target = std.math.clamp(offset, track.start, track.last());
        defer track.offset = target;
        return target != track.offset;
    }

    fn can_move(track: *const Track, by: f64) bool {
        return std.math.clamp(track.offset + by, track.start, track.last()) != track.offset;
    }

    /// Moves as little as possible to show what is between two places of the content. False when it
    /// could already be seen.
    pub fn reveal(track: *Track, start: f64, end: f64) bool {
        const before = track.offset;
        // Of content that is all seen, what seems to be out of sight is what the layout rounds. The
        // next turn of the wheel would go to it, and not to what is around, as `last` says. What
        // ends after the content is of something that came and is not here yet.
        const is_seen = !track.is_longer() and end < track.end + rounds_max;
        const is_cut = end > track.offset + track.viewport and !is_seen;
        if (is_cut) track.offset = end - track.viewport;
        // If not all of it fits, its start is what matters.
        if (start < track.offset) track.offset = start;
        return track.offset != before;
    }

    /// `missing` is where the content that is described starts.
    fn settle(track: *Track, extent: Extent, missing: f64, pixels_per_unit: f32) bool {
        // The thumb has another size.
        const is_resized = track.viewport != extent.viewport or
            track.end - track.start != extent.end - extent.start;
        track.viewport = extent.viewport;
        track.start = extent.start;
        track.end = extent.end;
        track.offset = std.math.clamp(track.offset, track.start, track.last());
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
        const entries = try stdx.reserve(allocator, Entry, capacity);
        @memset(entries, .{});
        return .{ .entries = entries };
    }

    pub fn deinit(scrolls: *Scrolls, allocator: std.mem.Allocator) void {
        stdx.release(allocator, scrolls.entries);
        scrolls.* = undefined;
    }

    /// Whoever calls has counted before that there is room.
    pub fn acquire(scrolls: *Scrolls, id: ElementId, node: u32) u32 {
        for (scrolls.entries, 0..) |*entry, slot| {
            if (entry.is_live) continue;
            const generation = entry.generation +% 1;
            const told = scrolls.take_told(id);
            entry.* = .{ .is_live = true, .generation = generation, .id = id, .node = node };
            entry.told = told;
            scrolls.used_count += 1;
            return @intCast(slot);
        }
        unreachable;
    }

    /// What the view was told of the same element before it was made again, as when it goes inside
    /// of another one. It is somewhere else now, and the view has to hear it.
    fn take_told(scrolls: *Scrolls, id: ElementId) ?Entry.Told {
        for (scrolls.entries) |*gone| {
            if (gone.is_live or gone.told == null or !std.meta.eql(gone.id, id)) continue;
            defer gone.told = null;
            return gone.told;
        }
        return null;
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

    /// Whether `move` would move one.
    pub fn can_move(scrolls: *Scrolls, innermost: Ref, end: Ref, axis: Axis, distance: f64) bool {
        var at = innermost;
        for (0..scrolls.entries.len) |_| {
            if (at == end) return false;
            const entry = scrolls.get(at) orelse return false;
            if (entry.track(axis).can_move(distance)) return true;
            at = entry.outer;
        }
        return false;
    }

    /// From the innermost one outwards, the first one that can still move that way.
    /// None from `end` outwards.
    pub fn move(
        scrolls: *Scrolls,
        innermost: Ref,
        end: Ref,
        axis: Axis,
        distance: f64,
    ) ?*Entry {
        var ref = innermost;
        // They are inside each other, so there are no more turns than entries.
        for (0..scrolls.entries.len) |_| {
            if (ref == end) return null;
            const entry = scrolls.get(ref) orelse return null;
            if (entry.move(axis, distance)) return entry;
            ref = entry.outer;
        }
        return null;
    }
};

const expect_equal = std.testing.expectEqual;

test "scroll: what is longer only because of a rounding does not move" {
    // Three rows of 33.3 as the layout adds them, and in the box that is as tall as them.
    var track: Track = .{ .viewport = 99.89999, .end = 99.9 };
    try std.testing.expect(!track.move_to(50));
    try expect_equal(0, track.last());
    track.end = 101;
    try std.testing.expect(track.move_to(50));
    track.end = std.math.inf(f64);
    try std.testing.expect(track.move_to(500));
}

test "scroll: rows cover the window from any place, and few more" {
    for ([_]u32{ 0, 1, 7, 8, 9, 100, 100_000 }) |count| {
        for ([_]f32{ 1, 24, 33.3, 500 }) |height| {
            const total = @as(f64, height) * @as(f64, @floatFromInt(count));
            for ([_]f64{ 0, 0.5, total / 3, total - 50, total, total + 900 }) |offset| {
                const window = 300;
                const rows = rows_for(count, height, offset, window, .{});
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
    var track: Track = .{ .viewport = 100, .end = 1_000, .offset = 200 };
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
        entry.down = .{ .viewport = 10, .end = 30 };
    }
    scrolls.entries[inner].outer = scrolls.ref_of(outer);
    const ref = scrolls.ref_of(inner);
    try expect_equal(&scrolls.entries[inner], scrolls.move(ref, .nobody, .down, 15).?);
    try expect_equal(&scrolls.entries[inner], scrolls.move(ref, .nobody, .down, 15).?);
    try expect_equal(20, scrolls.entries[inner].down.offset);
    // Up to the outer one there is only the inner one, which is at its end.
    try expect_equal(null, scrolls.move(ref, scrolls.entries[inner].outer, .down, 15));
    try expect_equal(null, scrolls.move(ref, ref, .down, -15));
    try expect_equal(&scrolls.entries[outer], scrolls.move(ref, .nobody, .down, 15).?);
    try expect_equal(null, scrolls.move(.nobody, .nobody, .down, 15));
    // Nothing goes sideways.
    try expect_equal(null, scrolls.move(ref, .nobody, .across, 15));
    scrolls.release(inner);
    _ = scrolls.acquire(id, 1);
    // The same place, for somebody else.
    try expect_equal(null, scrolls.move(ref, .nobody, .down, 15));
}
