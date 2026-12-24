//! Which places of a store are free. The last one given back is the first one to be used again, and
//! one that nobody had comes only when there is no other: a large limit then takes no memory by
//! itself (ADR 0072).
//!
//! What links the free places is in the store, in the same field that links the ones in use, so
//! the list takes no memory of its own.

const std = @import("std");
const assert = @import("assert.zig").assert;

const none = std.math.maxInt(u32);

/// `link` is the field of an item that has the next one. Null when the item is the link itself.
pub fn FreeList(comptime Item: type, comptime link: ?[]const u8) type {
    return struct {
        const Self = @This();

        /// The last one that was given back, and through the links the ones before it.
        first: u32 = none,
        /// The first one that nobody had yet.
        fresh: u32 = 0,
        used: u32 = 0,

        /// Whoever calls has counted before that there is room. `items` is always the same store.
        pub fn take(list: *Self, items: []Item) u32 {
            list.used += 1;
            const place = list.first;
            if (place != none) {
                list.first = link_of(&items[place]).*;
                return place;
            }
            assert(list.fresh < items.len);
            defer list.fresh += 1;
            return list.fresh;
        }

        /// Writes over the link of that place, and nothing else of it.
        pub fn give_back(list: *Self, items: []Item, place: u32) void {
            assert(place < list.fresh);
            assert(list.used > 0);
            link_of(&items[place]).* = list.first;
            list.first = place;
            list.used -= 1;
        }

        fn link_of(item: *Item) *u32 {
            return if (link) |name| &@field(item, name) else item;
        }
    };
}

const Linked = struct { value: u8, next: u32 };

test "free list: the last one given back comes first, and then the ones that nobody had" {
    var items: [4]Linked = undefined;
    var list: FreeList(Linked, "next") = .{};
    for (0..3) |place| try std.testing.expectEqual(place, list.take(&items));
    list.give_back(&items, 0);
    list.give_back(&items, 2);
    try std.testing.expectEqual(1, list.used);
    for ([_]u32{ 2, 0, 3 }) |place| try std.testing.expectEqual(place, list.take(&items));
    try std.testing.expectEqual(items.len, list.used);
}

test "free list: what nobody took is not written" {
    var links: [3]u32 = @splat(7);
    var list: FreeList(u32, null) = .{};
    list.give_back(&links, list.take(&links));
    try std.testing.expectEqualSlices(u32, &.{ none, 7, 7 }, &links);
}
