//! The links of the tree, which belong to somebody else.

const std = @import("std");
const stdx = @import("stdx");
const Grid = @import("grid.zig").Grid;
const PackedStyle = @import("packed_style.zig").PackedStyle;
const Range = style_rules.Range;
const Style = style_rules.Style;
const style_rules = @import("style.zig");
const assert = stdx.assert;

/// The index that means "no node".
pub const none = std.math.maxInt(u32);

/// What the owner of the tree knows about some leaves. Null says that the style has the answer. The
/// answers may only change after `mark`.
pub const Leaves = struct {
    context: *const anyopaque,
    /// How narrow it can be, and how wide it wants to be.
    widths: *const fn (context: *const anyopaque, node: u32) ?Range,
    height: *const fn (context: *const anyopaque, node: u32, width: f32) ?f32,
    /// From the top of what it has inside to where its first line of letters stands. Null when it
    /// has no letters.
    baseline: *const fn (context: *const anyopaque, node: u32, width: f32) ?f32,
};

/// The nodes whose children go in rows and columns. They may only change with a `mark`.
pub const Grids = struct {
    /// For each node, which one of `all` it is, or `none`.
    slots: []const u32,
    all: []const Grid,
};

/// Borrowed from the owner of the nodes. Every slice has one item per slot, used or not.
pub const Tree = struct {
    parent: []const u32,
    first_child: []const u32,
    next_sibling: []const u32,
    style: []const PackedStyle,
    /// For leaves whose size depends on the width, as that of a text. Null when there are none.
    leaves: ?Leaves = null,
    /// Null when there are none.
    grids: ?Grids = null,

    /// Inline for the same reason as `PackedStyle.unpack`. The address of what it returns must not
    /// go to a function that is not inline, unless that one reads most of it: then all of it is
    /// unpacked, also when the call never happens. Give it the node.
    pub inline fn style_of(tree: Tree, node: u32) Style {
        return tree.style[node].unpack();
    }

    pub fn grid_of(tree: Tree, node: u32) ?*const Grid {
        const grids = tree.grids orelse return null;
        const slot = grids.slots[node];
        return if (slot == none) null else &grids.all[slot];
    }

    pub fn leaf_widths(tree: Tree, node: u32) Range {
        const known = if (tree.leaves) |leaves| leaves.widths(leaves.context, node) else null;
        const range = known orelse return style_rules.leaf_widths(&tree.style_of(node));
        assert(range.min >= 0);
        assert(range.max >= range.min);
        return .{ .min = style_rules.bounded(range.min), .max = style_rules.bounded(range.max) };
    }

    /// Whether there is something in it that asks for room: other boxes, or a text. An image has
    /// none, whatever its `content` says that it is by itself.
    pub fn has_inside(tree: Tree, node: u32) bool {
        if (tree.first_child[node] != none or tree.grid_of(node) != null) return true;
        const leaves = tree.leaves orelse return false;
        return leaves.widths(leaves.context, node) != null;
    }

    pub fn leaf_height(tree: Tree, node: u32, width: f32) f32 {
        assert(width >= 0);
        const known = if (tree.leaves) |leaves|
            leaves.height(leaves.context, node, width)
        else
            null;
        const height = known orelse return style_rules.leaf_height(&tree.style_of(node), width);
        assert(height >= 0);
        return style_rules.bounded(height);
    }

    pub fn leaf_baseline(tree: Tree, node: u32, width: f32) ?f32 {
        const leaves = tree.leaves orelse return null;
        const baseline = leaves.baseline(leaves.context, node, width) orelse return null;
        return style_rules.bounded(baseline);
    }

    pub fn first_in_flow(tree: Tree, parent: u32) u32 {
        return tree.in_flow_from(tree.first_child[parent]);
    }

    pub fn next_in_flow(tree: Tree, child: u32) u32 {
        return tree.in_flow_from(tree.next_sibling[child]);
    }

    fn in_flow_from(tree: Tree, start: u32) u32 {
        var child = start;
        while (child != none and tree.style[child].choices.position == .absolute) {
            child = tree.next_sibling[child];
        }
        return child;
    }
};
