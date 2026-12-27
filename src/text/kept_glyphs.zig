//! What HarfBuzz answered before, for when the same is asked again: a text that comes back to the
//! screen, or a word that is in many rows.
//!
//! It is a ring. Each answer goes after the last one, and what is oldest is written over, so
//! nothing has to be let go. To find one there is a table from a hash to the newest answer with it,
//! and each answer says where the one before it with the same place in the table is. Those are
//! always older, so the first one that is gone ends the search.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Everything in the ring takes a whole number of these bytes.
const unit = 16;
/// For each place of the table. A label of ten letters takes 13.
const units_per_place = 16;
/// The ring starts to count after it.
const nowhere = 0;

/// In units of its font.
pub const Glyph = extern struct {
    name: Name,
    advance: i32,
    x: i32,
    y: i32,

    /// The cluster is in bytes from the start of the piece.
    pub const Name = packed struct(u32) { index: u22, cluster: u10 };

    comptime {
        assert(@sizeOf(Glyph) == unit);
    }
};

/// Before the key, which is before the glyphs.
const Head = extern struct {
    /// Where the one before is, or was.
    previous: u64,
    key_size: u32,
    count: u32,

    comptime {
        assert(@sizeOf(Head) == unit);
    }
};

pub const KeptGlyphs = struct {
    memory: []align(unit) u8,
    /// The newest of each place of the table. All positions are in units since the start, and never
    /// go back: the place in the memory is what is left after dividing by its size.
    newest: []u64,
    end: u64,

    /// With less memory than an answer needs, that answer is not kept.
    pub fn init(
        allocator: std.mem.Allocator,
        size: u32,
    ) std.mem.Allocator.Error!KeptGlyphs {
        const units = size / unit;
        const memory = try stdx.reserve_aligned(allocator, u8, .fromByteUnits(unit), units * unit);
        errdefer stdx.release(allocator, memory);
        const places = std.math.floorPowerOfTwo(u32, @max(1, units / units_per_place));
        const newest = try stdx.reserve(allocator, u64, places);
        @memset(newest, nowhere);
        return .{ .memory = memory, .newest = newest, .end = units };
    }

    pub fn deinit(kept: *KeptGlyphs, allocator: std.mem.Allocator) void {
        stdx.release(allocator, kept.newest);
        stdx.release(allocator, kept.memory);
        kept.* = undefined;
    }

    /// The key has all that decides the answer. The glyphs are good until the next `add`.
    pub fn find(kept: *const KeptGlyphs, key: []const u8) ?[]const Glyph {
        var position = kept.newest[kept.place_of(key)];
        while (kept.is_there(position)) {
            const head = kept.head_at(position);
            assert(head.previous < position);
            const key_start = kept.offset_of(position) + unit;
            // The bytes and not a hash of them: nothing may ever show the letters of another text.
            if (std.mem.eql(u8, kept.memory[key_start..][0..head.key_size], key)) {
                return kept.glyphs_at(position);
            }
            position = head.previous;
        }
        return null;
    }

    /// Room for the glyphs of a key that is not there, for the caller to write them. Null when they
    /// never fit.
    pub fn add(kept: *KeptGlyphs, key: []const u8, count: u32) ?[]Glyph {
        assert(key.len > 0);
        const units = kept.units_count();
        const size = 1 + units_of(@intCast(key.len)) + count;
        if (size > units) return null;
        // None is in two pieces, so what is left at the end may stay empty.
        const left = units - kept.end % units;
        if (size > left) kept.end += left;
        const position = kept.end;
        kept.end += size;
        const newest = &kept.newest[kept.place_of(key)];
        kept.head_at(position).* = .{
            .previous = newest.*,
            .key_size = @intCast(key.len),
            .count = count,
        };
        newest.* = position;
        @memcpy(kept.memory[kept.offset_of(position) + unit ..][0..key.len], key);
        assert(kept.is_there(position));
        return kept.glyphs_at(position);
    }

    fn units_count(kept: *const KeptGlyphs) u64 {
        return kept.memory.len / unit;
    }

    /// Whether nothing was written over it.
    fn is_there(kept: *const KeptGlyphs, position: u64) bool {
        assert(position <= kept.end);
        return position != nowhere and kept.end - position <= kept.units_count();
    }

    fn place_of(kept: *const KeptGlyphs, key: []const u8) u32 {
        assert(std.math.isPowerOfTwo(kept.newest.len));
        return @intCast(std.hash.Wyhash.hash(0, key) & (kept.newest.len - 1));
    }

    fn offset_of(kept: *const KeptGlyphs, position: u64) u64 {
        return position % kept.units_count() * unit;
    }

    fn head_at(kept: *const KeptGlyphs, position: u64) *Head {
        return @ptrCast(@alignCast(kept.memory[kept.offset_of(position)..][0..unit]));
    }

    fn glyphs_at(kept: *const KeptGlyphs, position: u64) []Glyph {
        const head = kept.head_at(position);
        const start = kept.offset_of(position) + (1 + units_of(head.key_size)) * unit;
        const bytes = kept.memory[start..][0 .. @as(u64, head.count) * unit];
        return @ptrCast(@alignCast(bytes));
    }
};

fn units_of(size: u32) u64 {
    return std.math.divCeil(u64, size, unit) catch unreachable;
}

const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// Glyphs that can be told from those of another number.
fn glyph_of(number: u32, index: u32) Glyph {
    return .{
        .name = .{ .index = @intCast(number), .cluster = @intCast(index) },
        .advance = @intCast(number + index),
        .x = -@as(i32, @intCast(index)),
        .y = 7,
    };
}

test "kept_glyphs: what was not written over is found, and nothing else is" {
    const allocator = std.testing.allocator;
    // Two places in the table, so that most of them share one.
    const units = 40;
    var kept: KeptGlyphs = try .init(allocator, units * unit + 5);
    defer kept.deinit(allocator);
    try expect_equal(2, kept.newest.len);
    const Added = struct { position: u64, count: u32 };
    var model: [60]?Added = @splat(null);
    var prng: stdx.Prng = .init(149);
    var found_count: u32 = 0;
    var gone_count: u32 = 0;
    for (0..20_000) |_| {
        const number = prng.below(model.len);
        // Some are the start of others, and some take more than a unit.
        var bytes: [60]u8 = @splat('k');
        const key = bytes[0 .. number + 1];
        const added = model[number];
        const is_there = added != null and kept.end - added.?.position <= units;
        if (kept.find(key)) |glyphs| {
            try expect(is_there);
            try expect_equal(added.?.count, glyphs.len);
            for (glyphs, 0..) |glyph, index| {
                try expect_equal(glyph_of(number, @intCast(index)), glyph);
            }
            found_count += 1;
            continue;
        }
        try expect(!is_there);
        gone_count += @intFromBool(added != null);
        const count = prng.below(9);
        const glyphs = kept.add(key, count).?;
        try expect_equal(count, glyphs.len);
        for (glyphs, 0..) |*glyph, index| glyph.* = glyph_of(number, @intCast(index));
        const size = 1 + units_of(@intCast(key.len)) + count;
        model[number] = .{ .position = kept.end - size, .count = count };
    }
    try expect(found_count > 1_000);
    try expect(gone_count > 1_000);
}

test "kept_glyphs: one that is as large as the ring fits, and a larger one leaves it as it was" {
    const allocator = std.testing.allocator;
    var kept: KeptGlyphs = try .init(allocator, 10 * unit);
    defer kept.deinit(allocator);
    try expect_equal(1, kept.add("small", 1).?.len);
    try expect_equal(null, kept.add("large", 9));
    try expect(kept.find("small") != null);
    try expect_equal(8, kept.add("whole", 8).?.len);
    try expect(kept.find("whole") != null);
    try expect_equal(null, kept.find("small"));

    var none: KeptGlyphs = try .init(allocator, 0);
    defer none.deinit(allocator);
    try expect_equal(null, none.add("small", 0));
    try expect_equal(null, none.find("small"));
}
