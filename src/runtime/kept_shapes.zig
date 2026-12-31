//! The strips of the shapes that were painted last, by their key. When there is no room, the ones
//! that were used longest ago leave, one by one, so what is on the screen stays there while there
//! is room for all of it. When there is not, the last one that came leaves: if the oldest did, each
//! one would leave just before it is asked for, and all of them would be worked out every time.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Strip = scene.strips.Strip;
const assert = stdx.assert;

const none = std.math.maxInt(u32);

pub const KeptShapes = struct {
    /// In blocks, so that a place is never too small for what comes to it.
    strips: []Strip,
    /// For each block, the next one of the same shape. Of a free one, the next free one.
    links: []u32,
    shapes: []Shape,
    /// The first shape of each chain. The keys are already hashes.
    buckets: []u32,
    free_block: u32 = none,
    free_blocks_count: u32 = 0,
    free_shape: u32 = none,
    newest: u32 = none,
    oldest: u32 = none,
    /// The number of the image that is being painted, of any window. Zero before the first one.
    image: u64 = 0,
    /// What was used from this image on is still on the screen.
    seen_from: u64 = 0,
    /// The last image that wanted more than there is room for.
    full_image: u64 = 0,

    const block_len = 16;

    pub const Shape = struct {
        key: u128 = 0,
        first_block: u32 = none,
        count: u32 = 0,
        /// The last image that it was used for.
        image: u64 = 0,
        /// It has more than the limits, so working it out again would show nothing again.
        is_refused: bool = false,
        /// The next one in its bucket. Of a free one, the next free one.
        next: u32 = none,
        /// Its neighbours in the order of use.
        newer: u32 = none,
        older: u32 = none,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        shapes_max: u32,
        strips_max: u32,
    ) std.mem.Allocator.Error!KeptShapes {
        assert(shapes_max > 0 and shapes_max < none / 2);
        assert(strips_max > 0 and strips_max < none - block_len);
        const blocks_count = blocks_of(strips_max);
        const strips = try stdx.reserve(allocator, Strip, blocks_count * block_len);
        errdefer stdx.release(allocator, strips);
        const links = try stdx.reserve(allocator, u32, blocks_count);
        errdefer stdx.release(allocator, links);
        const shapes = try stdx.reserve(allocator, Shape, shapes_max);
        errdefer stdx.release(allocator, shapes);
        const buckets_count = std.math.ceilPowerOfTwoAssert(u32, shapes_max);
        const buckets = try stdx.reserve(allocator, u32, buckets_count);
        @memset(buckets, none);
        const kept: KeptShapes = .{
            .strips = strips,
            .links = links,
            .shapes = shapes,
            .buckets = buckets,
            .free_block = 0,
            .free_blocks_count = blocks_count,
            .free_shape = 0,
        };
        for (kept.links, 1..) |*link, next| {
            link.* = if (next < blocks_count) @intCast(next) else none;
        }
        for (kept.shapes, 1..) |*shape, next| {
            shape.* = .{ .next = if (next < shapes_max) @intCast(next) else none };
        }
        return kept;
    }

    pub fn deinit(kept: *KeptShapes, allocator: std.mem.Allocator) void {
        stdx.release(allocator, kept.buckets);
        stdx.release(allocator, kept.shapes);
        stdx.release(allocator, kept.links);
        stdx.release(allocator, kept.strips);
        kept.* = undefined;
    }

    /// Another image starts, of one of so many windows. What the last one of each shows is on the
    /// screen, if they take turns.
    pub fn start_image(kept: *KeptShapes, windows_count: u32) void {
        assert(windows_count > 0);
        kept.image += 1;
        kept.seen_from = kept.image -| (windows_count - 1);
    }

    /// Good until the next `keep` or `refuse`. From now on it is the last one that leaves.
    pub fn find(kept: *KeptShapes, key: u128) ?*const Shape {
        const index = kept.index_of(key) orelse return null;
        if (kept.newest != index) {
            kept.unlink(index);
            kept.link_newest(index);
        }
        kept.shapes[index].image = kept.image;
        return &kept.shapes[index];
    }

    /// Without using it, so that several threads may look at once.
    pub fn peek(kept: *const KeptShapes, key: u128) ?*const Shape {
        return &kept.shapes[kept.index_of(key) orelse return null];
    }

    /// Remembers the strips of a shape. Those of any other may leave for it.
    pub fn keep(kept: *KeptShapes, key: u128, strips: []const Strip) *const Shape {
        assert(strips.len <= kept.strips.len);
        const shape = kept.renew(key);
        const blocks_count = blocks_of(@intCast(strips.len));
        // The new one is the newest, and has no blocks yet: all the others leave before it.
        while (kept.free_blocks_count < blocks_count) kept.forget(kept.next_out(shape.older));
        var rest = strips;
        var last: *u32 = &shape.first_block;
        while (rest.len > 0) {
            const block = kept.free_block;
            kept.free_block = kept.links[block];
            kept.free_blocks_count -= 1;
            const count = @min(rest.len, block_len);
            @memcpy(kept.strips[block * block_len ..][0..count], rest[0..count]);
            rest = rest[count..];
            last.* = block;
            last = &kept.links[block];
            last.* = none;
        }
        shape.count = @intCast(strips.len);
        return shape;
    }

    /// Remembers that a shape has nothing to show.
    pub fn refuse(kept: *KeptShapes, key: u128) void {
        kept.renew(key).is_refused = true;
    }

    /// The strips of one, in pieces.
    pub fn walk(kept: *const KeptShapes, shape: *const Shape) Walk {
        return .{ .kept = kept, .block = shape.first_block, .count = shape.count };
    }

    pub const Walk = struct {
        kept: *const KeptShapes,
        block: u32,
        count: u32,

        pub fn next(steps: *Walk) ?[]const Strip {
            if (steps.count == 0) return null;
            const count = @min(steps.count, block_len);
            const piece = steps.kept.strips[steps.block * block_len ..][0..count];
            steps.block = steps.kept.links[steps.block];
            steps.count -= count;
            return piece;
        }
    };

    /// An empty one with this key, as the newest.
    fn renew(kept: *KeptShapes, key: u128) *Shape {
        if (kept.index_of(key)) |index| kept.forget(index);
        if (kept.free_shape == none) kept.forget(kept.next_out(kept.newest));
        const index = kept.free_shape;
        const shape = &kept.shapes[index];
        kept.free_shape = shape.next;
        const bucket = kept.bucket_of(key);
        shape.* = .{ .key = key, .next = bucket.*, .image = kept.image };
        bucket.* = index;
        kept.link_newest(index);
        return shape;
    }

    /// The one that was used longest ago, or `last` when that one is on the screen too.
    fn next_out(kept: *KeptShapes, last: u32) u32 {
        const is_seen = kept.shapes[kept.oldest].image >= kept.seen_from;
        if (kept.image == 0 or !is_seen) return kept.oldest;
        kept.full_image = kept.image;
        return last;
    }

    fn forget(kept: *KeptShapes, index: u32) void {
        const shape = &kept.shapes[index];
        var link = kept.bucket_of(shape.key);
        while (link.* != index) link = &kept.shapes[link.*].next;
        link.* = shape.next;
        kept.unlink(index);
        var block = shape.first_block;
        while (block != none) {
            const next = kept.links[block];
            kept.links[block] = kept.free_block;
            kept.free_block = block;
            kept.free_blocks_count += 1;
            block = next;
        }
        shape.* = .{ .next = kept.free_shape };
        kept.free_shape = index;
    }

    fn index_of(kept: *const KeptShapes, key: u128) ?u32 {
        var index = kept.bucket_of(key).*;
        while (index != none) : (index = kept.shapes[index].next) {
            if (kept.shapes[index].key == key) return index;
        }
        return null;
    }

    fn bucket_of(kept: *const KeptShapes, key: u128) *u32 {
        return &kept.buckets[@as(u32, @truncate(key)) & (kept.buckets.len - 1)];
    }

    fn unlink(kept: *KeptShapes, index: u32) void {
        const shape = &kept.shapes[index];
        const newer = if (shape.newer == none) &kept.newest else &kept.shapes[shape.newer].older;
        const older = if (shape.older == none) &kept.oldest else &kept.shapes[shape.older].newer;
        assert(newer.* == index and older.* == index);
        newer.* = shape.older;
        older.* = shape.newer;
    }

    fn link_newest(kept: *KeptShapes, index: u32) void {
        const shape = &kept.shapes[index];
        shape.newer = none;
        shape.older = kept.newest;
        if (kept.newest == none) kept.oldest = index else kept.shapes[kept.newest].newer = index;
        kept.newest = index;
    }

    fn blocks_of(count: u32) u32 {
        return std.math.divCeil(u32, count, block_len) catch unreachable;
    }
};

const expect_equal = std.testing.expectEqual;

/// Strips that say of which shape they are, and which one of it each is.
fn strips_of(buffer: []Strip, name: u32, count: u32) []const Strip {
    for (buffer[0..count], 0..) |*strip, index| {
        strip.* = std.mem.zeroes(Strip);
        strip.x = @intCast(name);
        strip.y = @intCast(index);
    }
    return buffer[0..count];
}

test "kept shapes: the one used longest ago leaves first, and the others keep their strips" {
    const allocator = std.testing.allocator;
    const names_count = 40;
    var kept: KeptShapes = try .init(allocator, 9, 160);
    defer kept.deinit(allocator);
    var buffer: [160]Strip = undefined;
    var prng: std.Random.DefaultPrng = .init(87);
    const random = prng.random();
    // The names from the one used last to the first one, and how many strips each has.
    var order: [names_count + 1]u32 = undefined;
    var order_count: usize = 0;
    var counts: [names_count]u32 = undefined;
    for (0..20_000) |_| {
        const name = random.uintLessThan(u32, names_count);
        // Many in the same bucket.
        const key = @as(u128, name) << 3 | 1 << 127;
        const place = std.mem.findScalar(u32, order[0..order_count], name);
        const found = kept.find(key);
        try expect_equal(place != null, found != null);
        if (place) |at| {
            std.mem.copyBackwards(u32, order[1 .. at + 1], order[0..at]);
        } else {
            const is_large = random.uintLessThan(u32, 20) == 0;
            counts[name] = if (is_large) 160 else random.uintLessThan(u32, 50);
            _ = kept.keep(key, strips_of(&buffer, name, counts[name]));
            std.mem.copyBackwards(u32, order[1 .. order_count + 1], order[0..order_count]);
            order_count += 1;
        }
        order[0] = name;
        while (order_count > 9 or blocks_in(order[0..order_count], &counts) > 10) order_count -= 1;
        // What is there is whole, looked at without using it.
        for (order[0..order_count]) |each| {
            const index = kept.index_of(@as(u128, each) << 3 | 1 << 127).?;
            var steps = kept.walk(&kept.shapes[index]);
            var seen: u32 = 0;
            while (steps.next()) |piece| for (piece) |strip| {
                try expect_equal(each, @as(u32, @intCast(strip.x)));
                try expect_equal(seen, @as(u32, @intCast(strip.y)));
                seen += 1;
            };
            try expect_equal(counts[each], seen);
        }
    }
}

fn blocks_in(names: []const u32, counts: []const u32) u32 {
    var total: u32 = 0;
    for (names) |name| total += KeptShapes.blocks_of(counts[name]);
    return total;
}
