//! Which glyph is where in one texture. It only keeps the books, so the simulator can drive it
//! without a GPU.
//!
//! The texture is a grid of tiles, and a glyph takes whole tiles. A free place is found by looking
//! at all of them, so "full" means that there is really no place.
//!
//! When there is no room, the glyphs that were used longest ago leave, one by one. A glyph that
//! some frame may still read never leaves (A10).
//!
//! The texture may start with less height than it may have. When what would leave is wanted again
//! and again, a taller one is asked for (ADR 0160). Nothing moves when it comes.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Small enough to waste little with letters of 14 pixels, which then take two by two.
pub const tile_side = 8;
/// Every device with Vulkan has images of this side.
pub const side_max = 4_096;
/// An index of a slot has to fit in the lower half of a bucket, after adding one.
pub const entries_max = std.math.maxInt(u16) - 1;

/// Something that several frames used, the last one of them not longer ago than this, will probably
/// be used again. Four seconds, on most screens.
const recent_frames = 240;

const tiles_max = side_max / tile_side;
/// One bit for each tile of a row, from left to right. Set when it is taken.
const Row = @Int(.unsigned, tiles_max);
const none = std.math.maxInt(u32);

/// Where a glyph is, in texels.
pub const Entry = struct {
    x: u16,
    y: u16,
    width: u16,
    height: u16,
    /// Kept for the caller, such as how far the glyph is from its origin.
    offset: [2]i16,

    /// Like a space. It has no pixels and nothing has to be drawn.
    pub fn is_empty(entry: Entry) bool {
        return entry.width == 0 or entry.height == 0;
    }

    /// For `scene.Glyph.source`.
    pub fn source(entry: Entry) scene.Rect {
        return .{
            .x = @floatFromInt(entry.x),
            .y = @floatFromInt(entry.y),
            .width = @floatFromInt(entry.width),
            .height = @floatFromInt(entry.height),
        };
    }
};

pub const Shape = struct { width: u32, height: u32, offset: [2]i16 = .{ 0, 0 } };

const Slot = struct {
    key: u128,
    /// The last frame that asked for it.
    used: u64,
    /// Since when it is there. Zero in one that was given back.
    life: u64,
    /// The first frame that asked for it.
    born: u64,
    entry: Entry,
    /// The neighbours in the order of use. In a free slot, `older` is the next free one.
    newer: u32,
    older: u32,
};

/// A glyph in its place, to use it again without looking for it. No two glyphs have the same
/// `life`, also when one takes the place of the other.
pub const Use = packed struct(u63) { life: u47, index: u16 };

const Tiles = struct {
    columns: u32,
    rows: u32,

    fn holding(width: u32, height: u32) Tiles {
        if (width == 0 or height == 0) return .{ .columns = 0, .rows = 0 };
        return .{
            .columns = std.math.divCeil(u32, width, tile_side) catch unreachable,
            .rows = std.math.divCeil(u32, height, tile_side) catch unreachable,
        };
    }
};

const Place = struct { column: u32, row: u32 };
/// Rows of tiles, the last one not included.
const Rows = struct { first: u32, end: u32 };

pub const Atlas = struct {
    side: u32,
    /// Which tiles are taken. Those beyond the right edge always are.
    rows: []Row,
    /// How many of the rows the texture has now, and how many it had at first.
    open: u32,
    first: u32,
    /// How many it should have. Never less than `open`.
    wanted: u32,
    slots: []Slot,
    /// Open addressing, at most half full. Zero is free. Otherwise the lower half is the index of
    /// the slot plus one, and the upper half some bits of the hash that avoid most comparisons.
    buckets: []u32,
    /// The first of the free ones. Those that were given back go before `fresh`, which is the last
    /// one that is linked.
    free: u32 = 0,
    /// From here on nobody ever had them, and nothing in them may be read. So a limit with room to
    /// spare takes no memory (ADR 0072).
    fresh: u32 = 0,
    newest: u32 = none,
    oldest: u32 = none,
    count: u32 = 0,
    /// The GPU is done with this frame and with all before it.
    finished: u64 = 0,
    can_grow: bool = true,
    /// How many glyphs ever got a place. It goes on when all are forgotten.
    life_last: u64 = 0,
    /// Since the start, for measuring.
    evicted_count: u64 = 0,
    /// What this frame or a later one used does not leave.
    spared_from: u64 = std.math.maxInt(u64),

    pub const Options = struct { side: u32, entries_max: u32 };

    pub fn init(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Atlas {
        assert(options.side > 0);
        assert(options.side <= side_max);
        assert(options.side % tile_side == 0);
        assert(options.entries_max > 0);
        assert(options.entries_max <= entries_max);
        const rows = try stdx.reserve(allocator, Row, options.side / tile_side);
        errdefer stdx.release(allocator, rows);
        const slots = try stdx.reserve(allocator, Slot, options.entries_max);
        errdefer stdx.release(allocator, slots);
        const bucket_count = std.math.ceilPowerOfTwoAssert(u32, options.entries_max * 2);
        const buckets = try stdx.reserve(allocator, u32, bucket_count);
        var atlas: Atlas = .{
            .side = options.side,
            .rows = rows,
            .open = @intCast(rows.len),
            .first = @intCast(rows.len),
            .wanted = @intCast(rows.len),
            .slots = slots,
            .buckets = buckets,
        };
        atlas.forget_all();
        return atlas;
    }

    pub fn deinit(atlas: *Atlas, allocator: std.mem.Allocator) void {
        stdx.release(allocator, atlas.buckets);
        stdx.release(allocator, atlas.slots);
        stdx.release(allocator, atlas.rows);
        atlas.* = undefined;
    }

    /// For a texture that may grow, before anything is there. The height is in texels.
    pub fn start_small(atlas: *Atlas, texels: u32) void {
        assert(texels > 0);
        assert(atlas.count == 0);
        const rows = std.math.divCeil(u32, texels, tile_side) catch unreachable;
        atlas.first = @min(rows, @as(u32, @intCast(atlas.rows.len)));
        atlas.open = atlas.first;
        atlas.wanted = atlas.first;
    }

    /// The height that the texture has now, in texels.
    pub fn height_now(atlas: *const Atlas) u32 {
        return atlas.open * tile_side;
    }

    /// The height that it may still have.
    pub fn height_most(atlas: *const Atlas) u32 {
        return if (atlas.can_grow) atlas.side else atlas.height_now();
    }

    /// The height that it should have before the next frame. Null when this one is enough.
    pub fn wanted_height(atlas: *const Atlas) ?u32 {
        return if (atlas.wanted > atlas.open) atlas.wanted * tile_side else null;
    }

    /// The texture has the height that was wanted, with all that was there in its place.
    pub fn grown(atlas: *Atlas) void {
        assert(atlas.wanted > atlas.open);
        atlas.open = atlas.wanted;
    }

    /// There is no memory for it, and nobody should ask again.
    pub fn cannot_grow(atlas: *Atlas) void {
        atlas.wanted = atlas.open;
        atlas.can_grow = false;
    }

    /// At least twice what there is, and room for `rows` more.
    fn want_more(atlas: *Atlas, rows: u32) void {
        const most: u32 = @intCast(atlas.rows.len);
        if (!atlas.can_grow or atlas.open == most) return;
        atlas.wanted = @max(atlas.wanted, @min(most, atlas.open + @max(atlas.open, rows)));
    }

    /// The texture is gone, and no frame reads it any more. The next one is as tall as the first.
    pub fn forget_all(atlas: *Atlas) void {
        const columns = atlas.side / tile_side;
        const inside = if (columns == tiles_max)
            std.math.maxInt(Row)
        else
            (@as(Row, 1) << @intCast(columns)) - 1;
        @memset(atlas.rows, ~inside);
        @memset(atlas.buckets, 0);
        for (atlas.slots[0..atlas.fresh], 1..) |*slot, next| {
            slot.older = atlas.free_or_none(@intCast(next));
            slot.life = 0;
        }
        atlas.open = atlas.first;
        atlas.wanted = atlas.first;
        atlas.can_grow = true;
        atlas.free = 0;
        atlas.newest = none;
        atlas.oldest = none;
        atlas.count = 0;
    }

    /// `frame` is the one being built. From now on it keeps the glyph in its place.
    pub fn find(atlas: *Atlas, key: u128, frame: u64) ?Entry {
        assert(frame > atlas.finished);
        const bucket = atlas.bucket_of(key) orelse return null;
        const index = slot_in(atlas.buckets[bucket]);
        const slot = &atlas.slots[index];
        atlas.note_use(index, frame);
        return slot.entry;
    }

    /// As `find`, and what `use_again` wants in the next frames.
    pub fn find_to_keep(atlas: *Atlas, key: u128, frame: u64) ?struct { Entry, Use } {
        assert(frame > atlas.finished);
        const bucket = atlas.bucket_of(key) orelse return null;
        const index = slot_in(atlas.buckets[bucket]);
        const slot = &atlas.slots[index];
        atlas.note_use(index, frame);
        return .{ slot.entry, .{ .life = @intCast(slot.life), .index = @intCast(index) } };
    }

    fn note_use(atlas: *Atlas, index: u32, frame: u64) void {
        const slot = &atlas.slots[index];
        // A text repeats its letters, so most of the time there is nothing to do.
        if (slot.used != frame) {
            atlas.unlink(index);
            atlas.link_newest(index, frame);
        }
    }

    /// Of one that is there, for `use_again`.
    pub fn use_of(atlas: *const Atlas, key: u128) Use {
        const index = slot_in(atlas.buckets[atlas.bucket_of(key).?]);
        return .{ .life = @intCast(atlas.slots[index].life), .index = @intCast(index) };
    }

    /// As `find`, for a glyph that was there before. False when it had to leave, also if it came
    /// back to another place.
    pub fn use_again(atlas: *Atlas, use: Use, frame: u64) bool {
        assert(frame > atlas.finished);
        assert(use.life > 0);
        // It may be of another atlas, which was there before this one.
        if (use.index >= atlas.fresh) return false;
        if (atlas.slots[use.index].life != use.life) return false;
        atlas.note_use(use.index, frame);
        return true;
    }

    /// Whether it is there, without using it.
    pub fn contains(atlas: *const Atlas, key: u128) bool {
        return atlas.bucket_of(key) != null;
    }

    /// Gives a place to a glyph that is not there. It fails if the frames that the GPU has not
    /// finished, and the one being built, leave no room. What was thrown away until then is gone.
    /// A shape without width or height takes no room, and is remembered like any other.
    pub fn reserve(
        atlas: *Atlas,
        key: u128,
        shape: Shape,
        frame: u64,
    ) error{AtlasFull}!Entry {
        assert(frame > atlas.finished);
        assert(!atlas.contains(key));
        // Before throwing anything away for something that can never fit.
        if (shape.width > atlas.side or shape.height > atlas.side) return error.AtlasFull;
        const tiles: Tiles = .holding(shape.width, shape.height);
        if (tiles.rows > atlas.open) {
            atlas.want_more(tiles.rows);
            return error.AtlasFull;
        }
        var place = atlas.find_room(tiles, .{ .first = 0, .end = atlas.open });
        // Each turn throws one away, so there are no more turns than slots.
        while (place == null or atlas.free == none) {
            const lacks_place = place == null;
            const freed = atlas.evict_oldest(lacks_place) orelse {
                // One more would be too many, however tall it is.
                if (lacks_place) atlas.want_more(tiles.rows);
                return error.AtlasFull;
            };
            // Any new room touches the rows that were freed.
            if (place == null) place = atlas.find_room(tiles, .{
                .first = freed.first -| (tiles.rows - 1),
                .end = freed.end,
            });
        }
        const entry: Entry = .{
            .x = @intCast(place.?.column * tile_side),
            .y = @intCast(place.?.row * tile_side),
            .width = @intCast(shape.width),
            .height = @intCast(shape.height),
            .offset = shape.offset,
        };
        atlas.set_taken(entry, true);
        const index = atlas.take_slot();
        atlas.slots[index].key = key;
        atlas.slots[index].entry = entry;
        atlas.life_last += 1;
        atlas.slots[index].life = atlas.life_last;
        atlas.slots[index].born = frame;
        atlas.link_newest(index, frame);
        atlas.insert_bucket(key, index);
        atlas.count += 1;
        return entry;
    }

    fn take_slot(atlas: *Atlas) u32 {
        const index = atlas.free;
        assert(index <= atlas.fresh);
        if (index == atlas.fresh) {
            atlas.fresh += 1;
            atlas.free = atlas.free_or_none(atlas.fresh);
        } else atlas.free = atlas.slots[index].older;
        return index;
    }

    fn free_or_none(atlas: *const Atlas, index: u32) u32 {
        return if (index == atlas.slots.len) none else index;
    }

    /// Neither this frame nor any before it is read by the GPU any more.
    pub fn frame_finished(atlas: *Atlas, frame: u64) void {
        assert(frame >= atlas.finished);
        atlas.finished = frame;
    }

    /// For a glyph that was given a place and never got its pixels.
    pub fn forget(atlas: *Atlas, key: u128) void {
        const bucket = atlas.bucket_of(key).?;
        atlas.remove(slot_in(atlas.buckets[bucket]));
    }

    /// The glyph that starts there, if this frame asked for it. It looks at one after another, so
    /// it is only for tests.
    pub fn used_at(atlas: *const Atlas, x: u32, y: u32, frame: u64) ?Entry {
        var index = atlas.newest;
        for (0..atlas.count) |_| {
            const slot = atlas.slots[index];
            if (slot.used != frame) return null;
            if (!slot.entry.is_empty() and slot.entry.x == x and slot.entry.y == y) {
                return slot.entry;
            }
            index = slot.older;
        }
        return null;
    }

    /// The one that holds a texel, if this frame asked for it.
    pub fn used_around(atlas: *const Atlas, x: f32, y: f32, frame: u64) ?Entry {
        var index = atlas.newest;
        for (0..atlas.count) |_| {
            const slot = atlas.slots[index];
            if (slot.used != frame) return null;
            const box = slot.entry.source();
            const is_across = x >= box.x and x < box.x + box.width;
            if (is_across and y >= box.y and y < box.y + box.height) return slot.entry;
            index = slot.older;
        }
        return null;
    }

    /// Whether something is there that this frame did not ask for.
    pub fn holds_others(atlas: *const Atlas, frame: u64) bool {
        if (atlas.oldest == none) return false;
        return atlas.slots[atlas.oldest].used != frame;
    }

    /// Returns the rows where there is room now. Null when all that is left is in use.
    fn evict_oldest(atlas: *Atlas, lacks_place: bool) ?Rows {
        if (atlas.oldest == none) return null;
        const slot = atlas.slots[atlas.oldest];
        if (slot.used > atlas.finished) return null;
        if (slot.used >= atlas.spared_from) return null;
        const is_recent = slot.used + recent_frames > atlas.finished;
        if (lacks_place and is_recent and slot.used > slot.born) atlas.want_more(0);
        atlas.remove(atlas.oldest);
        atlas.evicted_count += 1;
        const first = slot.entry.y / tile_side;
        const tiles: Tiles = .holding(slot.entry.width, slot.entry.height);
        return .{ .first = first, .end = first + tiles.rows };
    }

    fn remove(atlas: *Atlas, index: u32) void {
        const slot = &atlas.slots[index];
        atlas.remove_bucket(atlas.bucket_of(slot.key).?);
        atlas.set_taken(slot.entry, false);
        atlas.unlink(index);
        slot.life = 0;
        slot.older = atlas.free;
        atlas.free = index;
        atlas.count -= 1;
    }

    /// The first place from top to bottom whose upper row is one of `among`.
    fn find_room(atlas: *const Atlas, tiles: Tiles, among: Rows) ?Place {
        if (tiles.rows == 0) return .{ .column = 0, .row = 0 };
        const end = @min(among.end, atlas.open - (tiles.rows - 1));
        var row = among.first;
        while (row < end) : (row += 1) {
            var taken: Row = 0;
            for (atlas.rows[row..][0..tiles.rows]) |other| taken |= other;
            // Each bit says whether `columns` free tiles start there. One step doubles how many.
            var free = ~taken;
            var columns: u32 = 1;
            while (columns < tiles.columns and free != 0) {
                const step = @min(columns, tiles.columns - columns);
                free &= free >> @intCast(step);
                columns += step;
            }
            if (free != 0) return .{ .column = @ctz(free), .row = row };
        }
        return null;
    }

    fn set_taken(atlas: *Atlas, entry: Entry, is_taken: bool) void {
        const tiles: Tiles = .holding(entry.width, entry.height);
        if (tiles.rows == 0) return;
        const ones = @as(Row, std.math.maxInt(Row)) >> @intCast(tiles_max - tiles.columns);
        const mask = ones << @intCast(entry.x / tile_side);
        for (atlas.rows[entry.y / tile_side ..][0..tiles.rows]) |*row| {
            assert(row.* & mask == if (is_taken) 0 else mask);
            row.* ^= mask;
        }
    }

    fn link_newest(atlas: *Atlas, index: u32, frame: u64) void {
        const slot = &atlas.slots[index];
        slot.used = frame;
        slot.newer = none;
        slot.older = atlas.newest;
        if (atlas.newest == none) {
            atlas.oldest = index;
        } else {
            // This keeps the whole list in order.
            assert(atlas.slots[atlas.newest].used <= frame);
            atlas.slots[atlas.newest].newer = index;
        }
        atlas.newest = index;
    }

    fn unlink(atlas: *Atlas, index: u32) void {
        const slot = atlas.slots[index];
        if (slot.newer == none) {
            assert(atlas.newest == index);
            atlas.newest = slot.older;
        } else atlas.slots[slot.newer].older = slot.older;
        if (slot.older == none) {
            assert(atlas.oldest == index);
            atlas.oldest = slot.newer;
        } else atlas.slots[slot.older].newer = slot.newer;
    }

    fn bucket_of(atlas: *const Atlas, key: u128) ?u32 {
        const hash = hash_of(key);
        const mask: u32 = @intCast(atlas.buckets.len - 1);
        var bucket = @as(u32, @truncate(hash)) & mask;
        for (0..atlas.buckets.len) |_| {
            const value = atlas.buckets[bucket];
            if (value == 0) return null;
            if (value >> 16 == hash >> 48 and atlas.slots[slot_in(value)].key == key) return bucket;
            bucket = (bucket + 1) & mask;
        }
        // Half of them are free.
        unreachable;
    }

    fn insert_bucket(atlas: *Atlas, key: u128, index: u32) void {
        const hash = hash_of(key);
        const mask: u32 = @intCast(atlas.buckets.len - 1);
        var bucket = @as(u32, @truncate(hash)) & mask;
        while (atlas.buckets[bucket] != 0) bucket = (bucket + 1) & mask;
        atlas.buckets[bucket] = @as(u32, @intCast(hash >> 48)) << 16 | (index + 1);
    }

    /// Moves back what follows, so that a search never meets a hole.
    fn remove_bucket(atlas: *Atlas, removed: u32) void {
        const mask: u32 = @intCast(atlas.buckets.len - 1);
        var hole = removed;
        var bucket = removed;
        for (0..atlas.buckets.len) |_| {
            bucket = (bucket + 1) & mask;
            const value = atlas.buckets[bucket];
            if (value == 0) break;
            const home = @as(u32, @truncate(hash_of(atlas.slots[slot_in(value)].key))) & mask;
            // It cannot go before its own place.
            if ((bucket -% home) & mask < (bucket -% hole) & mask) continue;
            atlas.buckets[hole] = value;
            hole = bucket;
        }
        atlas.buckets[hole] = 0;
    }
};

fn slot_in(bucket: u32) u32 {
    return (bucket & 0xffff) - 1;
}

/// One wide multiplication mixes both halves of the key.
fn hash_of(key: u128) u64 {
    const low = @as(u64, @truncate(key)) ^ 0x9e3779b97f4a7c15;
    const high = @as(u64, @truncate(key >> 64)) ^ 0xd1b54a32d192ed03;
    const product = @as(u128, low) * high;
    const mixed = @as(u64, @truncate(product)) ^ @as(u64, @truncate(product >> 64));
    return mixed ^ (mixed >> 29);
}

fn square(side: u32) Shape {
    return .{ .width = side, .height = side };
}

test "atlas: empty, exactly full and one too many" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 32, .entries_max = 100 });
    defer atlas.deinit(allocator);
    try std.testing.expectEqual(null, atlas.find(0, 1));
    for (0..16) |key| _ = try atlas.reserve(key, square(8), 1);
    try std.testing.expectError(error.AtlasFull, atlas.reserve(16, square(1), 1));
    for (0..16) |key| try std.testing.expect(atlas.contains(key));
    atlas.forget_all();
    try std.testing.expectEqual(null, atlas.find(0, 1));
    _ = try atlas.reserve(0, square(32), 1);
    try std.testing.expectError(error.AtlasFull, atlas.reserve(1, square(1), 1));
}

test "atlas: as many glyphs as it was told, and one too many" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 64, .entries_max = 3 });
    defer atlas.deinit(allocator);
    for (0..3) |key| _ = try atlas.reserve(key, square(1), 1);
    try std.testing.expectError(error.AtlasFull, atlas.reserve(3, square(1), 1));
    atlas.frame_finished(1);
    _ = try atlas.reserve(3, square(1), 2);
    try std.testing.expect(!atlas.contains(0));
    try std.testing.expect(atlas.contains(1));
}

test "atlas: what the last frame used stays when it is asked for" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 16, .entries_max = 8 });
    defer atlas.deinit(allocator);
    const tile: Shape = .{ .width = tile_side, .height = tile_side };
    for (0..4) |key| _ = try atlas.reserve(key, tile, 1);
    for (1..4) |key| _ = atlas.find(key, 2).?;
    atlas.frame_finished(2);
    atlas.spared_from = 2;
    // Nobody saw this one in the last frame.
    _ = try atlas.reserve(4, tile, 3);
    try std.testing.expect(!atlas.contains(0));
    try std.testing.expectError(error.AtlasFull, atlas.reserve(5, tile, 3));
    for (1..5) |key| try std.testing.expect(atlas.contains(key));
    atlas.spared_from = std.math.maxInt(u64);
    _ = try atlas.reserve(5, tile, 3);
    try std.testing.expect(!atlas.contains(1));
}

test "atlas: what leaves is what was used longest ago, and never what a frame may read" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 16, .entries_max = 8 });
    defer atlas.deinit(allocator);
    for (0..4) |key| _ = try atlas.reserve(key, square(8), 1);
    const kept = atlas.find(0, 2).?;
    try std.testing.expectError(error.AtlasFull, atlas.reserve(9, square(8), 2));
    atlas.frame_finished(1);
    const taken = try atlas.reserve(9, square(8), 2);
    try std.testing.expect(!atlas.contains(1));
    try std.testing.expectEqual(8, taken.x);
    try std.testing.expectEqual(0, taken.y);
    try std.testing.expectEqual(kept, atlas.find(0, 2).?);
    // The four of them may be read by the frame being built now.
    _ = atlas.find(2, 2);
    _ = atlas.find(3, 2);
    try std.testing.expect(!atlas.holds_others(2));
    try std.testing.expectError(error.AtlasFull, atlas.reserve(10, square(1), 2));
}

test "atlas: a glyph without pixels takes no room, and one too large throws nothing away" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 8, .entries_max = 4 });
    defer atlas.deinit(allocator);
    _ = try atlas.reserve(0, square(8), 1);
    const space = try atlas.reserve(1, .{ .width = 0, .height = 5, .offset = .{ -3, 7 } }, 1);
    try std.testing.expect(space.is_empty());
    try std.testing.expectEqual(space, atlas.find(1, 1).?);
    try std.testing.expectEqual([2]i16{ -3, 7 }, space.offset);
    atlas.frame_finished(1);
    const wide: Shape = .{ .width = 9, .height = 1 };
    try std.testing.expectError(error.AtlasFull, atlas.reserve(2, wide, 2));
    try std.testing.expect(atlas.contains(0));
    atlas.forget(0);
    try std.testing.expectEqual(1, atlas.count);
    try std.testing.expectEqual(0, (try atlas.reserve(0, square(8), 2)).x);
}

test "atlas: a key is found after many others came and went" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 64, .entries_max = 13 });
    defer atlas.deinit(allocator);
    for (1..2_000) |frame| {
        const key = @as(u128, frame) << 64 | frame % 7;
        _ = try atlas.reserve(key, .{ .width = 0, .height = 0 }, frame);
        atlas.frame_finished(frame - 1);
        for (frame -| 12..frame + 1) |other| {
            if (other == 0) continue;
            try std.testing.expect(atlas.contains(@as(u128, other) << 64 | other % 7));
        }
    }
    try std.testing.expectEqual(13, atlas.count);
}

test "atlas: a glyph is used again only while it keeps its place" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 16, .entries_max = 8 });
    defer atlas.deinit(allocator);
    for (0..4) |key| _ = try atlas.reserve(key, square(8), 1);
    const first = atlas.use_of(0);
    const second = atlas.use_of(1);
    atlas.frame_finished(1);
    // As with `find`, the frame that is being built keeps it.
    try std.testing.expect(atlas.use_again(first, 2));
    _ = try atlas.reserve(9, square(8), 2);
    try std.testing.expect(!atlas.use_again(second, 2));
    try std.testing.expect(atlas.use_again(first, 2));
    // It comes back to the same place, and it is not the same any more.
    atlas.forget(0);
    try std.testing.expect(!atlas.use_again(first, 2));
    _ = try atlas.reserve(0, square(8), 2);
    try std.testing.expectEqual(first.index, atlas.use_of(0).index);
    try std.testing.expect(!atlas.use_again(first, 2));
    const again = atlas.use_of(0);
    atlas.forget_all();
    try std.testing.expect(!atlas.use_again(again, 3));
}

test "atlas: two keys that look alike in the table are not the same" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 8, .entries_max = 1 });
    defer atlas.deinit(allocator);
    // The same bits in the bucket, and the same one of the two buckets.
    const seen = 0xffff << 48 | 1;
    const twin = for (1..1 << 20) |key| {
        if ((hash_of(key) ^ hash_of(0)) & seen == 0) break key;
    } else return error.NoTwin;
    _ = try atlas.reserve(0, square(8), 1);
    try std.testing.expect(atlas.contains(0));
    try std.testing.expectEqual(null, atlas.find(twin, 1));
}

test "atlas: the largest one is filled to its last tile" {
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = side_max, .entries_max = 3 });
    defer atlas.deinit(allocator);
    const half: Shape = .{ .width = side_max / 2, .height = side_max };
    try std.testing.expectEqual(0, (try atlas.reserve(0, half, 1)).x);
    try std.testing.expectEqual(side_max / 2, (try atlas.reserve(1, half, 1)).x);
    try std.testing.expectError(error.AtlasFull, atlas.reserve(2, square(1), 1));
}

test "atlas: a slot that no glyph had is not written" {
    // Only with the checks of Zig what is reserved and not written holds a byte that says so.
    if (!std.debug.runtime_safety) return;
    const allocator = std.testing.allocator;
    var atlas: Atlas = try .init(allocator, .{ .side = 64, .entries_max = 100 });
    defer atlas.deinit(allocator);
    const is_new = struct {
        fn all(slots: []const Slot) bool {
            return std.mem.allEqual(u8, std.mem.sliceAsBytes(slots), 0xaa);
        }
    }.all;
    try std.testing.expect(is_new(atlas.slots));
    for (0..3) |key| _ = try atlas.reserve(key, square(8), 1);
    const old = atlas.use_of(2);
    // One that was given back goes before those that nobody had.
    atlas.forget(1);
    _ = try atlas.reserve(3, square(8), 1);
    try std.testing.expectEqual(1, atlas.use_of(3).index);
    try std.testing.expect(is_new(atlas.slots[3..]));
    atlas.forget_all();
    try std.testing.expect(!atlas.use_again(old, 1));
    for (0..3) |key| _ = try atlas.reserve(key, square(8), 1);
    try std.testing.expect(!atlas.use_again(old, 1));
    try std.testing.expect(is_new(atlas.slots[3..]));
}
