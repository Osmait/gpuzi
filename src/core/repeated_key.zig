//! Finds elements of one view that have the same `key` where one of them is looked for by it. The
//! focus, the pointer and the scroll would find the first one instead of the other, and nobody
//! would say why. It is a mistake of the app, so only a debug build looks.

const std = @import("std");
const stdx = @import("stdx");
const builtin = @import("builtin");
const ElementId = @import("keys.zig").ElementId;
const Limits = @import("limits.zig").Limits;
const Tree = @import("tree.zig").Tree;
const Walk = @import("tree.zig").Walk;
const none = @import("tree.zig").none;

const looks = builtin.mode == .debug;

/// So many mistakes are enough to say.
const told_max = 16;

pub const RepeatedKeys = struct {
    /// The keys that something is looked for by, in the view that is looked at.
    named: []Named,
    /// What nobody has taken yet.
    found: ?ElementId = null,
    /// Each one is said once.
    told: [told_max]ElementId = undefined,
    told_count: u32 = 0,

    const Named = struct {
        key: u64,
        is_seen: bool = false,

        fn is_less(_: void, left: Named, right: Named) bool {
            return left.key < right.key;
        }

        fn order(key: u64, named: Named) std.math.Order {
            return std.math.order(key, named.key);
        }
    };

    pub fn init(allocator: std.mem.Allocator, limits: Limits) !RepeatedKeys {
        // An element that says nothing of keys may scroll, and the other way around.
        const count = if (looks) limits.keys + limits.scrolls else 0;
        return .{ .named = try stdx.reserve(allocator, Named, count) };
    }

    pub fn deinit(keys: *RepeatedKeys, allocator: std.mem.Allocator) void {
        stdx.release(allocator, keys.named);
        keys.* = undefined;
    }

    /// Looks at a view that was described.
    pub fn look(keys: *RepeatedKeys, tree: *const Tree, slot: u32) void {
        if (!looks or keys.told_count == told_max or keys.found != null) return;
        const key = keys.repeated_in(tree, slot) orelse return;
        const id: ElementId = .{ .view = tree.views[slot].handle, .key = key };
        for (keys.told[0..keys.told_count]) |told| if (std.meta.eql(told, id)) return;
        keys.told[keys.told_count] = id;
        keys.told_count += 1;
        keys.found = id;
    }

    fn repeated_in(keys: *RepeatedKeys, tree: *const Tree, slot: u32) ?u64 {
        const root = tree.views[slot].root;
        if (root == none) return null;
        const of_nodes = tree.nodes.items(.key);
        const mounted = tree.nodes.items(.mounted);
        var count: u32 = 0;
        var walk: Walk = .{ .tree = tree, .root = root };
        while (walk.next()) |node| {
            // What another view shows is never of this one.
            walk.skips = mounted[node] != none;
            if (of_nodes[node] == 0 or !is_looked_for(tree, node)) continue;
            keys.named[count] = .{ .key = of_nodes[node] };
            count += 1;
        }
        const named = keys.named[0..count];
        std.mem.sortUnstable(Named, named, {}, Named.is_less);
        for (named[0..count -| 1], 1..) |one, next| if (one.key == named[next].key) return one.key;
        // One that nobody looks for is in the way if it comes before the one that has to be found.
        walk = .{ .tree = tree, .root = root };
        while (walk.next()) |node| {
            walk.skips = mounted[node] != none;
            const at = std.sort.binarySearch(Named, named, of_nodes[node], Named.order) orelse
                continue;
            if (is_looked_for(tree, node)) named[at].is_seen = true;
            if (!named[at].is_seen) return named[at].key;
        }
        return null;
    }

    fn is_looked_for(tree: *const Tree, node: u32) bool {
        const nodes = tree.nodes;
        return nodes.items(.keys)[node] != none or nodes.items(.scroll)[node] != none;
    }
};
