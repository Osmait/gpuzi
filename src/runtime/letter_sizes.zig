//! How large the letters are that found no room in the atlas of a window, or that no frame may
//! bring. Otherwise each frame would draw every one of them again, only to know that there is still
//! no room for it.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const LetterSizes = struct {
    buckets: []Bucket,
    /// Nobody wrote in the buckets yet, so nothing in them may be read. A window whose letters fit
    /// never touches their memory (ADR 0072).
    is_empty: bool = true,
    /// How many letters were drawn for the atlas, since the start, for measuring.
    drawn_count: u64 = 0,
    /// The last one that is not seen, because it is too large for a frame and cannot be painted as
    /// a drawing either.
    left_out: ?[2]u32 = null,

    const buckets_max = 1_024;
    const ways = 8;
    const Bucket = [ways]Size;

    /// A height of zero is a free one. The mark tells one letter from another: two with the same
    /// one would only leave a letter without its own picture in an atlas that is full.
    const Size = packed struct(u64) { mark: u40, width: u12, height: u12 };

    pub fn init(
        allocator: std.mem.Allocator,
        shapes_max: u32,
    ) std.mem.Allocator.Error!LetterSizes {
        const count = std.math.clamp(shapes_max / ways, 1, buckets_max);
        const power = std.math.floorPowerOfTwo(u32, count);
        return .{ .buckets = try stdx.reserve(allocator, Bucket, power) };
    }

    pub fn deinit(sizes: *LetterSizes, allocator: std.mem.Allocator) void {
        stdx.release(allocator, sizes.buckets);
        sizes.* = undefined;
    }

    fn bucket_of(sizes: *const LetterSizes, hash: u64) *Bucket {
        return &sizes.buckets[@as(u32, @truncate(hash)) & (sizes.buckets.len - 1)];
    }

    /// Null for one that always had room, or whose place another one took.
    pub fn find(sizes: *const LetterSizes, key: u128) ?[2]u32 {
        if (sizes.is_empty) return null;
        const hash = hash_of(key);
        for (sizes.bucket_of(hash)) |size| {
            if (size.height == 0) return null;
            if (size.mark == @as(u40, @truncate(hash >> 24))) return .{ size.width, size.height };
        }
        return null;
    }

    pub fn remember(sizes: *LetterSizes, key: u128, width: u32, height: u32) void {
        // One without pixels is not drawn with any work.
        if (width == 0 or height == 0) return;
        const side_max = std.math.maxInt(u12);
        if (width > side_max or height > side_max) return;
        if (sizes.is_empty) @memset(sizes.buckets, @splat(@bitCast(@as(u64, 0))));
        sizes.is_empty = false;
        const hash = hash_of(key);
        const mark: u40 = @truncate(hash >> 24);
        const bucket = sizes.bucket_of(hash);
        const place = for (bucket) |*size| {
            if (size.height == 0 or size.mark == mark) break size;
        } else &bucket[mark % ways];
        place.* = .{ .mark = mark, .width = @intCast(width), .height = @intCast(height) };
        assert(sizes.find(key) != null);
    }
};

fn hash_of(key: u128) u64 {
    return std.hash.Wyhash.hash(0, std.mem.asBytes(&key));
}

test "letter sizes: each one is found until another one needs its place" {
    const allocator = std.testing.allocator;
    var sizes: LetterSizes = try .init(allocator, 100);
    defer sizes.deinit(allocator);
    try std.testing.expectEqual(8, sizes.buckets.len);
    try std.testing.expectEqual(null, sizes.find(1));
    sizes.remember(1, 0, 9);
    sizes.remember(1, 9, 1 << 12);
    try std.testing.expect(sizes.is_empty);
    sizes.remember(1, 20, 30);
    try std.testing.expectEqual([2]u32{ 20, 30 }, sizes.find(1).?);
    try std.testing.expectEqual(null, sizes.find(2));
    sizes.remember(1, 21, 31);
    try std.testing.expectEqual([2]u32{ 21, 31 }, sizes.find(1).?);
    // Many more than there is room for. The last one is always there.
    var known_count: u32 = 0;
    for (0..1_000) |key| sizes.remember(key, 1 + @as(u32, @intCast(key)), 7);
    for (0..1_000) |key| {
        const size = sizes.find(key) orelse continue;
        try std.testing.expectEqual(1 + @as(u32, @intCast(key)), size[0]);
        known_count += 1;
    }
    try std.testing.expectEqual(8 * 8, known_count);
}
