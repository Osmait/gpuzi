//! Works out where every box goes. It owns no tree: whoever owns it passes the links and styles by
//! index, and reads the results back.
//!
//! Nothing here can fail or allocate after `init`, so a frame may lay out while it commits.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// The index that means "no node".
pub const none = std.math.maxInt(u32);

pub const Size = struct { width: f32 = 0, height: f32 = 0 };

/// Relative to the parent.
pub const Rect = struct { x: f32 = 0, y: f32 = 0, width: f32 = 0, height: f32 = 0 };

pub const Edges = struct {
    left: f32 = 0,
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,

    pub fn all(width: f32) Edges {
        return .{ .left = width, .top = width, .right = width, .bottom = width };
    }
};

pub const Length = union(enum) { auto, points: f32 };

pub const Direction = enum { row, column };

pub const Style = struct {
    direction: Direction = .column,
    width: Length = .auto,
    height: Length = .auto,
    padding: Edges = .{},
    gap: f32 = 0,
    /// What a leaf needs by itself, such as an icon. Text will need to ask by width in phase 3.
    content: Size = .{},
};

/// Borrowed from the owner of the nodes. Every slice has one item per slot, used or not.
pub const Tree = struct {
    parent: []const u32,
    first_child: []const u32,
    next_sibling: []const u32,
    style: []const Style,
};

pub const Engine = struct {
    rects: []Rect,
    /// Nodes whose rectangle changed in the last `compute`.
    changed: []u32,
    changed_count: u32 = 0,
    /// Nodes looked at by the last `compute`. Tests use it to see that work follows the change.
    visited_count: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, nodes_max: u32) std.mem.Allocator.Error!Engine {
        assert(nodes_max > 0);
        const rects = try allocator.alloc(Rect, nodes_max);
        errdefer allocator.free(rects);
        const changed = try allocator.alloc(u32, nodes_max);
        @memset(rects, .{});
        return .{ .rects = rects, .changed = changed };
    }

    pub fn deinit(engine: *Engine, allocator: std.mem.Allocator) void {
        allocator.free(engine.rects);
        allocator.free(engine.changed);
        engine.* = undefined;
    }

    /// The slot holds a new node. What was known about the old one is forgotten.
    pub fn reset(engine: *Engine, node: u32) void {
        engine.rects[node] = .{};
    }

    /// The style or the list of children of `node` changed. Call it after changing the links.
    pub fn mark(engine: *Engine, tree: Tree, node: u32) void {
        assert(node < engine.rects.len);
        assert(tree.style.len == engine.rects.len);
    }

    /// Updates `rects` for everything marked below `root`, which gets `available` as its size.
    pub fn compute(engine: *Engine, tree: Tree, root: u32, available: Size) void {
        engine.changed_count = 0;
        engine.visited_count = 0;
        var measure: Walk = .{ .tree = tree, .root = root };
        while (measure.next()) |step| {
            if (step == .leave) engine.measure_node(tree, step.leave);
        }
        engine.rects[root] = .{ .width = available.width, .height = available.height };
        var place: Walk = .{ .tree = tree, .root = root };
        while (place.next()) |step| {
            if (step == .enter) engine.place_children(tree, step.enter);
        }
    }

    fn measure_node(engine: *Engine, tree: Tree, node: u32) void {
        engine.visited_count += 1;
        const style = tree.style[node];
        var width = style.content.width;
        var height = style.content.height;
        var child = tree.first_child[node];
        var gap: f32 = 0;
        while (child != none) : (child = tree.next_sibling[child]) {
            const rect = engine.rects[child];
            switch (style.direction) {
                .row => {
                    width += rect.width + gap;
                    height = @max(height, rect.height);
                },
                .column => {
                    width = @max(width, rect.width);
                    height += rect.height + gap;
                },
            }
            gap = style.gap;
        }
        width += style.padding.left + style.padding.right;
        height += style.padding.top + style.padding.bottom;
        engine.rects[node].width = if (style.width == .points) style.width.points else width;
        engine.rects[node].height = if (style.height == .points) style.height.points else height;
    }

    fn place_children(engine: *Engine, tree: Tree, node: u32) void {
        // This version works everything out again, so it reports every node.
        engine.changed[engine.changed_count] = node;
        engine.changed_count += 1;
        const style = tree.style[node];
        var x = style.padding.left;
        var y = style.padding.top;
        var child = tree.first_child[node];
        while (child != none) : (child = tree.next_sibling[child]) {
            const rect = &engine.rects[child];
            rect.x = x;
            rect.y = y;
            switch (style.direction) {
                .row => x += rect.width + style.gap,
                .column => y += rect.height + style.gap,
            }
        }
    }
};

/// Visits a subtree in order, without recursion: `enter` before the children, `leave` after.
const Walk = struct {
    tree: Tree,
    root: u32,
    at: u32 = none,
    leaving: bool = false,

    const Step = union(enum) { enter: u32, leave: u32 };

    fn next(walk: *Walk) ?Step {
        if (walk.at == none) {
            walk.at = walk.root;
            return .{ .enter = walk.at };
        }
        const tree = walk.tree;
        if (!walk.leaving) {
            const child = tree.first_child[walk.at];
            if (child == none) {
                walk.leaving = true;
                return .{ .leave = walk.at };
            }
            walk.at = child;
            return .{ .enter = child };
        }
        if (walk.at == walk.root) return null;
        const sibling = tree.next_sibling[walk.at];
        walk.leaving = sibling == none;
        walk.at = if (sibling == none) tree.parent[walk.at] else sibling;
        return if (walk.leaving) .{ .leave = walk.at } else .{ .enter = walk.at };
    }
};

test "layout: a column of two rows" {
    var engine: Engine = try .init(std.testing.allocator, 4);
    defer engine.deinit(std.testing.allocator);
    const tree: Tree = .{
        .parent = &.{ none, 0, 0, 2 },
        .first_child = &.{ 1, none, 3, none },
        .next_sibling = &.{ none, 2, none, none },
        .style = &.{
            .{ .padding = .all(2), .gap = 3 },
            .{ .content = .{ .width = 10, .height = 5 } },
            .{ .direction = .row, .padding = .all(1) },
            .{ .width = .{ .points = 7 }, .content = .{ .width = 9, .height = 4 } },
        },
    };
    engine.mark(tree, 0);
    engine.compute(tree, 0, .{ .width = 100, .height = 50 });
    const expected = [_]Rect{
        .{ .x = 0, .y = 0, .width = 100, .height = 50 },
        .{ .x = 2, .y = 2, .width = 10, .height = 5 },
        .{ .x = 2, .y = 10, .width = 9, .height = 6 },
        .{ .x = 1, .y = 1, .width = 7, .height = 4 },
    };
    try std.testing.expectEqualSlices(Rect, &expected, engine.rects);
    try std.testing.expectEqual(4, engine.changed_count);
}
