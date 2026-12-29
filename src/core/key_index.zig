//! Where the elements of one view are by their key. A view may ask for the size of each of its
//! rows, and also of many that are not there. Going through the view for each one is work that
//! grows with one times the other.
//!
//! While views are described the tree does not change, so the second question about the same view
//! goes through it once more and remembers all of its keys. One question alone only looks.

const std = @import("std");
const stdx = @import("stdx");
const builtin = @import("builtin");
const Tree = @import("tree.zig").Tree;
const Walk = @import("tree.zig").Walk;
const none = @import("tree.zig").none;
const assert = stdx.assert;

const places_max = 1 << 10;
/// With more, the ones that are together would take long to go through.
const keys_max = places_max / 4 * 3;

pub const KeyIndex = struct {
    /// The view that was asked about last, and the change of the tree after which it was.
    slot: u32 = none,
    version: u64 = 0,
    state: enum { asked, indexed } = .asked,
    /// It has all of the keys of the view, and not only the first ones.
    is_whole: bool = false,
    /// How many times it went through a view, for the tests.
    walks_count: u64 = 0,
    /// Nodes, each one at the place of its key or after it.
    places: [places_max]u32 = undefined,

    /// The first node of the view with that key. `version` is another one after each change.
    pub fn find(index: *KeyIndex, tree: *const Tree, slot: u32, version: u64, key: u64) ?u32 {
        assert(key != 0);
        if (index.slot != slot or index.version != version) {
            index.slot = slot;
            index.version = version;
            index.state = .asked;
            index.walks_count += 1;
            return walk_to(tree, slot, key);
        }
        if (index.state == .asked) index.fill(tree, slot);
        const place = index.place_of(tree, key);
        const node = index.places[place];
        if (node == none and !index.is_whole) {
            index.walks_count += 1;
            return walk_to(tree, slot, key);
        }
        const found = if (node == none) null else node;
        if (builtin.mode == .debug) assert(found == walk_to(tree, slot, key));
        return found;
    }

    fn fill(index: *KeyIndex, tree: *const Tree, slot: u32) void {
        index.state = .indexed;
        index.walks_count += 1;
        index.is_whole = false;
        @memset(&index.places, none);
        const keys = tree.nodes.items(.key);
        var count: u32 = 0;
        var walk = walk_of(tree, slot);
        while (next_own(&walk)) |node| {
            if (keys[node] == 0) continue;
            const place = index.place_of(tree, keys[node]);
            // Of two with the same key, the first one counts.
            if (index.places[place] != none) continue;
            if (count == keys_max) return;
            index.places[place] = node;
            count += 1;
        }
        index.is_whole = true;
    }

    /// Where the key is, or the free place where it would be.
    fn place_of(index: *const KeyIndex, tree: *const Tree, key: u64) u32 {
        const keys = tree.nodes.items(.key);
        // The keys of an app are often numbers in a row, and the upper bits are the mixed ones.
        const hash = key *% 0x9e37_79b9_7f4a_7c15;
        var place: u32 = @intCast(hash >> (64 - std.math.log2(places_max)));
        // There is always a free one.
        while (index.places[place] != none) : (place = (place + 1) % places_max) {
            if (keys[index.places[place]] == key) break;
        }
        return place;
    }
};

fn walk_to(tree: *const Tree, slot: u32, key: u64) ?u32 {
    const keys = tree.nodes.items(.key);
    var walk = walk_of(tree, slot);
    while (next_own(&walk)) |node| if (keys[node] == key) return node;
    return null;
}

fn walk_of(tree: *const Tree, slot: u32) Walk {
    return .{ .tree = tree, .root = tree.views[slot].root };
}

/// What another view shows is never of this one.
fn next_own(walk: *Walk) ?u32 {
    const node = walk.next() orelse return null;
    walk.skips = walk.tree.nodes.items(.mounted)[node] != none;
    return node;
}
