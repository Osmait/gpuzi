//! The links of the tree, which belong to somebody else.

const std = @import("std");
const PackedStyle = @import("packed_style.zig").PackedStyle;
const Style = @import("style.zig").Style;

/// The index that means "no node".
pub const none = std.math.maxInt(u32);

/// Borrowed from the owner of the nodes. Every slice has one item per slot, used or not.
pub const Tree = struct {
    parent: []const u32,
    first_child: []const u32,
    next_sibling: []const u32,
    style: []const PackedStyle,

    pub fn style_of(tree: Tree, node: u32) Style {
        return tree.style[node].unpack();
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
