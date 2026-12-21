//! A small tree that owns its links, for the tests of this layer.

const std = @import("std");
const stdx = @import("stdx");
const Grid = @import("grid.zig").Grid;
const Template = @import("grid.zig").Template;
const PackedStyle = @import("packed_style.zig").PackedStyle;
const Style = @import("style.zig").Style;
const Tree = @import("tree.zig").Tree;
const none = @import("tree.zig").none;
const assert = stdx.assert;

pub fn Sample(comptime capacity: u32) type {
    return struct {
        const Self = @This();

        parent: [capacity]u32 = @splat(none),
        first_child: [capacity]u32 = @splat(none),
        last_child: [capacity]u32 = @splat(none),
        next_sibling: [capacity]u32 = @splat(none),
        style: [capacity]PackedStyle = @splat(.from(&.{})),
        grid: [capacity]u32 = @splat(none),
        grids: [capacity]Grid = undefined,
        count: u32 = 0,

        /// Adds a node as the last child of `parent`, and returns its index.
        pub fn add(sample: *Self, parent: u32, style: Style) u32 {
            assert(sample.count < capacity);
            const node = sample.count;
            sample.count += 1;
            sample.style[node] = .from(&style);
            sample.append(parent, node);
            return node;
        }

        /// Its children go in rows and columns.
        pub fn set_grid(sample: *Self, node: u32, template: Template) void {
            sample.grid[node] = node;
            sample.grids[node] = .from(template);
        }

        pub fn append(sample: *Self, parent: u32, node: u32) void {
            sample.parent[node] = parent;
            sample.next_sibling[node] = none;
            if (parent == none) return;
            const last = sample.last_child[parent];
            if (last == none) {
                sample.first_child[parent] = node;
            } else {
                sample.next_sibling[last] = node;
            }
            sample.last_child[parent] = node;
        }

        /// Leaves the old links in `node`, as a pool that frees slots would.
        pub fn remove(sample: *Self, node: u32) void {
            const parent = sample.parent[node];
            assert(parent != none);
            var before: u32 = none;
            var child = sample.first_child[parent];
            while (child != node) : (child = sample.next_sibling[child]) before = child;
            const after = sample.next_sibling[node];
            if (before == none) {
                sample.first_child[parent] = after;
            } else {
                sample.next_sibling[before] = after;
            }
            if (after == none) sample.last_child[parent] = before;
        }

        pub fn tree(sample: *const Self) Tree {
            return .{
                .parent = &sample.parent,
                .first_child = &sample.first_child,
                .next_sibling = &sample.next_sibling,
                .style = &sample.style,
                .grids = .{ .slots = &sample.grid, .all = &sample.grids },
            };
        }
    };
}
