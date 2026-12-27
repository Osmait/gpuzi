//! The glyphs of every text that is kept between frames, in blocks of a fixed size. As with the
//! shapes of a view (ADR 0014), only how many blocks there are matters, and never where.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const none = std.math.maxInt(u32);
pub const glyphs_per_block = 16;

/// Which glyph of which font.
pub const Name = packed struct(u32) { index: u24, font: u8 };

/// A glyph of a text, in the order in which it is read. Lengths are in em.
pub const Glyph = extern struct {
    name: Name,
    advance: f32,
    /// From where it would be, to the right and up, in parts of an em.
    x: i16,
    y: i16,
    flags: Flags,
    /// Of the rules for directions: odd is from right to left.
    level: u8,
    /// How many bytes of the text it stands for. When several glyphs draw the same letters, the
    /// first one has all of them and the others none. Together they are the whole text.
    size: u16 = 0,

    comptime {
        assert(@sizeOf(Glyph) == 16);
    }

    /// While a soft hyphen is not seen, `x` says how wide it would be.
    pub fn shown_hyphen(glyph: Glyph) Glyph {
        assert(glyph.flags.is_soft_hyphen);
        var shown = glyph;
        shown.advance = @as(f32, @floatFromInt(glyph.x)) / parts_per_em;
        shown.x = 0;
        shown.flags.is_soft_hyphen = false;
        return shown;
    }
};

pub const Flags = packed struct(u8) {
    /// Takes room, and shows nothing at the end of a line.
    is_space: bool = false,
    /// A line may end after it.
    may_end: bool = false,
    /// The line ends after it, whatever the width.
    must_end: bool = false,
    /// Its paragraph is read from right to left.
    is_right_to_left: bool = false,
    /// Somebody wrote a line break here. After the last one there is one more line.
    is_break: bool = false,
    /// Says that its word may be cut here. It is a hyphen that takes no room and is not seen,
    /// unless its line ends in it: see `Glyph.shown_hyphen`.
    is_soft_hyphen: bool = false,
    _: u2 = 0,
};

/// Parts of an em in `Glyph.x` and `Glyph.y`. It reaches 8 em away, more than any mark needs.
pub const parts_per_em = 4_096;

const Block = struct { glyphs: [glyphs_per_block]Glyph };

/// The glyphs of one text.
pub const Chain = struct { block_first: u32 = none, count: u32 = 0 };

pub const GlyphStore = struct {
    blocks: []Block,
    next: []u32,
    /// Linked by `next` too.
    free: stdx.FreeList(u32, null) = .{},

    pub fn init(allocator: std.mem.Allocator, glyphs_max: u32) std.mem.Allocator.Error!GlyphStore {
        const count = blocks_for(glyphs_max);
        assert(count > 0);
        assert(count < none);
        const blocks = try stdx.reserve(allocator, Block, count);
        errdefer stdx.release(allocator, blocks);
        const next = try stdx.reserve(allocator, u32, count);
        return .{ .blocks = blocks, .next = next };
    }

    pub fn deinit(store: *GlyphStore, allocator: std.mem.Allocator) void {
        stdx.release(allocator, store.blocks);
        stdx.release(allocator, store.next);
        store.* = undefined;
    }

    /// Whoever calls has counted before that there is room.
    pub fn add(store: *GlyphStore, glyphs: []const Glyph) Chain {
        const count: u32 = @intCast(glyphs.len);
        assert(blocks_for(count) <= store.blocks.len - store.free.used);
        var chain: Chain = .{ .count = count };
        var link: *u32 = &chain.block_first;
        var done: u32 = 0;
        while (done < count) : (done += glyphs_per_block) {
            const block = store.free.take(store.next);
            link.* = block;
            link = &store.next[block];
            link.* = none;
            const part = glyphs[done..@min(done + glyphs_per_block, count)];
            @memcpy(store.blocks[block].glyphs[0..part.len], part);
        }
        return chain;
    }

    pub fn release(store: *GlyphStore, chain: Chain) void {
        var block = chain.block_first;
        for (0..blocks_for(chain.count)) |_| {
            const next = store.next[block];
            store.free.give_back(store.next, block);
            block = next;
        }
        assert(block == none);
    }

    pub fn cursor(store: *const GlyphStore, chain: Chain) Cursor {
        return .{ .store = store, .block = chain.block_first, .left = chain.count };
    }
};

pub fn blocks_for(count: u32) u32 {
    return std.math.divCeil(u32, count, glyphs_per_block) catch unreachable;
}

/// Reads a chain from start to end. A copy of it remembers the place.
pub const Cursor = struct {
    store: *const GlyphStore,
    block: u32,
    /// Inside the block.
    index: u32 = 0,
    left: u32,

    pub fn next(cursor: *Cursor) ?*const Glyph {
        if (cursor.left == 0) return null;
        if (cursor.index == glyphs_per_block) {
            cursor.block = cursor.store.next[cursor.block];
            cursor.index = 0;
        }
        assert(cursor.block != none);
        defer {
            cursor.index += 1;
            cursor.left -= 1;
        }
        return &cursor.store.blocks[cursor.block].glyphs[cursor.index];
    }
};

fn numbered(index: u32) Glyph {
    return .{
        .name = .{ .index = @intCast(index), .font = 0 },
        .advance = 1,
        .x = 0,
        .y = 0,
        .flags = .{},
        .level = 0,
    };
}

test "glyph store: empty, exactly full and one block too many" {
    var glyphs: [3 * glyphs_per_block]Glyph = undefined;
    for (&glyphs, 0..) |*glyph, index| glyph.* = numbered(@intCast(index));
    var store: GlyphStore = try .init(std.testing.allocator, glyphs.len);
    defer store.deinit(std.testing.allocator);
    const nothing = store.add(&.{});
    var cursor = store.cursor(nothing);
    try std.testing.expectEqual(null, cursor.next());
    store.release(nothing);
    const all = store.add(&glyphs);
    try std.testing.expectEqual(3, store.free.used);
    store.release(all);
    try std.testing.expectEqual(0, store.free.used);
    try std.testing.expectEqual(4, blocks_for(glyphs.len + 1));
}

test "glyph store: texts of any length come back whole while others come and go" {
    var glyphs: [100]Glyph = undefined;
    for (&glyphs, 0..) |*glyph, index| glyph.* = numbered(@intCast(index));
    var store: GlyphStore = try .init(std.testing.allocator, 1_000);
    defer store.deinit(std.testing.allocator);
    var chains: [12]Chain = @splat(.{});
    var prng: stdx.Prng = .init(7);
    for (0..5_000) |_| {
        const chain = &chains[prng.below(chains.len)];
        store.release(chain.*);
        chain.* = .{};
        const count = prng.below(glyphs.len + 1);
        if (blocks_for(count) > store.blocks.len - store.free.used) continue;
        chain.* = store.add(glyphs[0..count]);
        for (chains) |each| {
            var cursor = store.cursor(each);
            for (0..each.count) |index| {
                try std.testing.expectEqual(index, cursor.next().?.name.index);
            }
            try std.testing.expectEqual(null, cursor.next());
        }
    }
    for (chains) |chain| store.release(chain);
    try std.testing.expectEqual(0, store.free.used);
}
