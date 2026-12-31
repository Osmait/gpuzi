//! Keeps the rectangles of a tree up to date, with work that follows the change.
//!
//! In CSS the widths of boxes never depend on their heights, except with a column that wraps. So a
//! `compute` goes over the tree in a fixed order, each time only where something changed:
//!
//! 1. `collect` joins the marked nodes to the root. Those nodes and the paths to them are "dirty".
//! 2. `update_ranges`, upwards: how narrow and how wide each box could be. Only for the boxes
//!    whose parent asks, so a list does not measure its rows for nobody.
//! 3. `size_subtree`: widths downwards, then the heights of the contents upwards.
//! 4. `place`, downwards: final heights and positions.
//!
//! Going up stops mattering as soon as a box gives the same answer as before. Every remembered
//! number is a function of the current styles, so the result does not depend on the history.
//!
//! Each walk is a loop over a queue where parents come before their children. Nothing recurses.

const std = @import("std");
const stdx = @import("stdx");
const asks = @import("asks.zig");
const flex = @import("flex.zig");
const grid_zig = @import("grid.zig");
const PackedStyle = @import("packed_style.zig").PackedStyle;
const style_rules = @import("style.zig");
const tree_links = @import("tree.zig");
const assert = stdx.assert;

const AlignContent = style_rules.AlignContent;
const Axis = style_rules.Axis;
const Range = style_rules.Range;
const Rect = style_rules.Rect;
const Side = style_rules.Side;
const Size = style_rules.Size;
const Style = style_rules.Style;
const Tree = tree_links.Tree;
const none = tree_links.none;

const needs_range = asks.needs_range;
const takes_late_width = asks.takes_late_width;
const width_uses_content = asks.width_uses_content;
const height_uses_content = asks.height_uses_content;
const has_said_columns = asks.has_said_columns;
const fills_columns = asks.fills_columns;
const stands_on_line = asks.stands_on_line;
const place_alone = asks.place_alone;

const Flags = packed struct(u32) {
    /// It took part in a `compute` since the last `reset`.
    known: bool = false,
    /// On the list of `mark`.
    marked: bool = false,
    /// On the list of this `compute`: marked, or above something marked.
    dirty: bool = false,
    /// The widths of its children have to be worked out again.
    touched: bool = false,
    /// `range` is right for the current styles.
    range_known: bool = false,
    /// `range` was known, and what it was made of is no longer the same.
    range_outdated: bool = false,
    range_changed: bool = false,
    /// The height of a child that matters to this box changed.
    child_height_changed: bool = false,
    /// `arrange` ran in this walk.
    arranged: bool = false,
    /// The final rectangles of its children have to be worked out again.
    unplaced: bool = false,
    /// Percentages of its height mean something.
    definite_height: bool = false,
    /// Its items did not fit the last time, so their automatic minimums matter.
    shrunk: bool = false,
    /// Its style changed in something that its parent looks at, since the last `compute`.
    outside_changed: bool = false,
    /// See `keep_start`.
    keeps_left: bool = false,
    keeps_top: bool = false,
    /// Somebody above aligns by its first line of letters, so a change here matters to it even
    /// with the same height.
    baseline_used: bool = false,
    /// It needs another width or another place, and none of its siblings does. Its parent looks
    /// only at this one, unless something else of it changed too.
    moves_alone: bool = false,
    /// Of a grid: what one of its cells asks from the columns may be another than before.
    columns_outdated: bool = false,
    /// Of a row with a single line: some item goes where its letters meet the ones of the others.
    /// As old as `height`.
    has_letters: bool = false,
    /// `Tree.has_inside`, only of a box with an `aspect`.
    has_inside: bool = false,
    /// Of a grid: how many columns it has, with the ones that only its items asked for.
    columns_count: u5 = 0,
    unused: u7 = 0,
};

const Node = struct {
    flags: Flags = .{},
    first_dirty: u32 = none,
    next_dirty: u32 = none,
    /// Of the content, without its padding.
    range: Range = .{},
    /// What its parent last added to its own range for this box.
    contribution: Range = .{},
    /// The width that the parent gave it. In a column that wraps, stretching comes later and the
    /// final width can be another.
    width: f32 = 0,
    /// The width for which its children have theirs.
    width_arranged: f32 = 0,
    /// The height of the content at `width`, without the padding.
    height: f32 = 0,
    /// Of a row that aligns by the first lines: how far below the top of its content they stand.
    ascent: f32 = 0,
};

/// A list of nodes with room for all of them.
const Queue = struct {
    nodes: []u32,
    count: u32 = 0,

    fn push(queue: *Queue, node: u32) void {
        assert(queue.count < queue.nodes.len);
        queue.nodes[queue.count] = node;
        queue.count += 1;
    }
};

const queues_count = 5;
/// No box is this wide, so its children have to be worked out.
const width_unknown = -1;

pub const Engine = struct {
    rects: []Rect,
    /// The nodes before this one have something in `rects`, `nodes` and `items`.
    written: u32 = 0,
    /// Nodes whose rectangle changed in the last `compute`.
    changed: []u32,
    changed_count: u32 = 0,
    /// How many times the last `compute` looked at a node. A node counts once for each step that
    /// reads it. Tests use it to see that work follows the change.
    visited_count: u32 = 0,

    nodes: []Node,
    items: []flex.Item,
    /// The columns or the rows of one grid, only while they are worked out.
    lanes: []grid_zig.Lane,
    occupied: []u16,
    queue_memory: []u32,
    marked: Queue,
    /// Parents come before their children.
    dirty: Queue,
    ranging: Queue,
    sizing: Queue,
    placing: Queue,

    /// Every node can be used at once.
    pub fn init(allocator: std.mem.Allocator, nodes_max: u32) std.mem.Allocator.Error!Engine {
        var engine: Engine = try .init_unwritten(allocator, nodes_max);
        engine.write_until(nodes_max);
        return engine;
    }

    /// Each node needs a `reset` before it is in the tree. A large limit then takes no memory by
    /// itself.
    pub fn init_unwritten(
        allocator: std.mem.Allocator,
        nodes_max: u32,
    ) std.mem.Allocator.Error!Engine {
        assert(nodes_max > 0);
        assert(nodes_max < none);
        const rects = try stdx.reserve(allocator, Rect, nodes_max);
        errdefer stdx.release(allocator, rects);
        const changed = try stdx.reserve(allocator, u32, nodes_max);
        errdefer stdx.release(allocator, changed);
        const nodes = try stdx.reserve(allocator, Node, nodes_max);
        errdefer stdx.release(allocator, nodes);
        const items = try stdx.reserve(allocator, flex.Item, nodes_max);
        errdefer stdx.release(allocator, items);
        const lanes = try stdx.reserve(allocator, grid_zig.Lane, grid_zig.rows_max);
        errdefer stdx.release(allocator, lanes);
        const occupied = try stdx.reserve(allocator, u16, grid_zig.rows_max);
        errdefer stdx.release(allocator, occupied);
        const count: usize = nodes_max;
        const memory = try stdx.reserve(allocator, u32, count * queues_count);
        return .{
            .rects = rects,
            .changed = changed,
            .nodes = nodes,
            .items = items,
            .lanes = lanes,
            .occupied = occupied,
            .queue_memory = memory,
            .marked = .{ .nodes = memory[0 * count ..][0..count] },
            .dirty = .{ .nodes = memory[1 * count ..][0..count] },
            .ranging = .{ .nodes = memory[2 * count ..][0..count] },
            .sizing = .{ .nodes = memory[3 * count ..][0..count] },
            .placing = .{ .nodes = memory[4 * count ..][0..count] },
        };
    }

    pub fn deinit(engine: *Engine, allocator: std.mem.Allocator) void {
        stdx.release(allocator, engine.rects);
        stdx.release(allocator, engine.changed);
        stdx.release(allocator, engine.nodes);
        stdx.release(allocator, engine.items);
        stdx.release(allocator, engine.lanes);
        stdx.release(allocator, engine.occupied);
        stdx.release(allocator, engine.queue_memory);
        engine.* = undefined;
    }

    fn write_until(engine: *Engine, end: u32) void {
        if (end <= engine.written) return;
        @memset(engine.rects[engine.written..end], .{});
        @memset(engine.nodes[engine.written..end], .{});
        @memset(engine.items[engine.written..end], .{});
        engine.written = end;
    }

    /// The slot holds a new node. What was known about the old one is forgotten.
    pub fn reset(engine: *Engine, node: u32) void {
        assert(node < engine.rects.len);
        engine.write_until(node + 1);
        engine.rects[node] = .{};
        // The list of marked nodes may already have this slot.
        engine.nodes[node] = .{ .flags = .{ .marked = engine.nodes[node].flags.marked } };
        engine.enlist(node);
    }

    /// The list of children of `node` changed. Call it after changing the links. For its style
    /// there is `mark_style`.
    ///
    /// It only writes the node down: `compute` finds out how far the change reaches. The parent
    /// that loses or gains a child is the one to mark, not the child. Removing a marked node is
    /// fine. While a node is outside the tree, do not mark it unless its topmost parent is `none`.
    pub fn mark(engine: *Engine, tree: Tree, node: u32) void {
        assert(node < engine.rects.len);
        assert(tree.style.len == engine.rects.len);
        engine.enlist(node);
    }

    /// As `mark`, when the style of `node` is already the new one and it was `before`. Each of
    /// several changes may have its own call.
    ///
    /// Asking for the old one avoids a copy of every style. Whoever replaces it has both.
    pub fn mark_style(engine: *Engine, tree: Tree, node: u32, before: *const PackedStyle) void {
        engine.mark(tree, node);
        const old = before.unpack();
        const looks_same = style_rules.looks_same_outside(&old, &tree.style_of(node));
        if (looks_same and before.grows_as(&tree.style[node])) return;
        const flags = &engine.nodes[node].flags;
        // It takes no room, neither before nor now.
        if (old.position == .absolute and tree.style_of(node).position == .absolute) {
            flags.moves_alone = true;
        } else flags.outside_changed = true;
    }

    /// On which axes what does not fit in this box goes out of it only at the end, whatever its
    /// style says, as `safe` does in CSS. Nobody could scroll to what is before the start.
    /// Whether it is another answer than before, so `compute` has something to do.
    pub fn keep_start(engine: *Engine, tree: Tree, node: u32, axes: Kept) bool {
        const flags = &engine.nodes[node].flags;
        const is_same = flags.keeps_left == axes.horizontal and flags.keeps_top == axes.vertical;
        if (is_same) return false;
        flags.keeps_left = axes.horizontal;
        flags.keeps_top = axes.vertical;
        engine.mark(tree, node);
        return true;
    }

    pub const Kept = struct { horizontal: bool = false, vertical: bool = false };

    /// The room that is left in a box along one axis, or less than zero when something goes out.
    fn free_in(engine: *const Engine, node: u32, axis: Axis, left: f32) f32 {
        const flags = engine.nodes[node].flags;
        const keeps = if (axis == .horizontal) flags.keeps_left else flags.keeps_top;
        return if (keeps) @max(left, 0) else left;
    }

    fn enlist(engine: *Engine, node: u32) void {
        const flags = &engine.nodes[node].flags;
        if (flags.marked) return;
        flags.marked = true;
        engine.marked.push(node);
    }

    /// Updates `rects` for everything marked below `root`, which gets `available` as its size.
    pub fn compute(engine: *Engine, tree: Tree, root: u32, available: Size) void {
        assert(root < engine.rects.len);
        assert(tree.parent.len == engine.rects.len);
        assert(tree.style.len == engine.rects.len);
        assert(std.math.isFinite(available.width) and available.width >= 0);
        assert(std.math.isFinite(available.height) and available.height >= 0);
        engine.changed_count = 0;
        engine.visited_count = 0;
        if (!engine.nodes[root].flags.known) engine.enlist(root);

        engine.collect(tree, root);
        engine.update_ranges(tree, root);
        const node = &engine.nodes[root];
        const width = @min(available.width, style_rules.extent_max);
        const height = @min(available.height, style_rules.extent_max);
        if (node.flags.dirty or node.width_arranged != width) {
            node.width = width;
            engine.size_subtree(tree, root, .assigned);
        }
        engine.write_rect(root, .{ .width = width, .height = height }, true);
        if (node.flags.dirty or node.flags.unplaced) engine.place_subtree(tree, root);
        engine.forget_changes();
    }

    /// Fills `dirty` with the marked nodes that hang from `root` and with their ancestors.
    fn collect(engine: *Engine, tree: Tree, root: u32) void {
        assert(engine.dirty.count == 0);
        // The list grows while it is read: new children count as marked too.
        var index: u32 = 0;
        while (index < engine.marked.count) : (index += 1) {
            const node = engine.marked.nodes[index];
            if (!engine.hangs_from(tree, node, root)) {
                // Nor does anything below it, so its children are not worth a look.
                engine.forget_path(tree, node);
                continue;
            }
            engine.add_dirty_path(tree, node, root);
            var child = tree.first_child[node];
            while (child != none) : (child = tree.next_sibling[child]) {
                engine.visited_count += 1;
                if (!engine.nodes[child].flags.known) engine.enlist(child);
            }
        }
    }

    /// What was removed in this frame may still have its old parent. That does no harm: the parent
    /// is marked, so it goes over its real children and never reaches the removed one.
    fn hangs_from(engine: *const Engine, tree: Tree, start: u32, root: u32) bool {
        var node = start;
        for (0..engine.nodes.len) |_| {
            if (node == root or engine.nodes[node].flags.dirty) return true;
            node = tree.parent[node];
            if (node == none) return false;
            assert(node < engine.nodes.len);
        }
        @panic("the links between nodes form a cycle");
    }

    fn add_dirty_path(engine: *Engine, tree: Tree, start: u32, root: u32) void {
        const first = engine.dirty.count;
        var node = start;
        while (!engine.nodes[node].flags.dirty) {
            engine.visited_count += 1;
            engine.nodes[node].flags.dirty = true;
            engine.dirty.push(node);
            if (node == root) break;
            const parent = tree.parent[node];
            engine.nodes[node].next_dirty = engine.nodes[parent].first_dirty;
            engine.nodes[parent].first_dirty = node;
            node = parent;
        }
        std.mem.reverse(u32, engine.dirty.nodes[first..engine.dirty.count]);
    }

    /// If these nodes ever come back, everything about them is worked out again.
    fn forget_path(engine: *Engine, tree: Tree, start: u32) void {
        var node = start;
        for (0..engine.nodes.len) |_| {
            engine.nodes[node].flags.known = false;
            node = tree.parent[node];
            if (node == none) return;
        }
        @panic("the links between nodes form a cycle");
    }

    fn forget_changes(engine: *Engine) void {
        for (engine.marked.nodes[0..engine.marked.count]) |node| {
            engine.nodes[node].flags.marked = false;
            engine.nodes[node].flags.outside_changed = false;
            engine.nodes[node].flags.moves_alone = false;
        }
        for (engine.dirty.nodes[0..engine.dirty.count]) |index| {
            const node = &engine.nodes[index];
            assert(!node.flags.unplaced);
            assert(!node.flags.arranged);
            node.flags.known = true;
            node.flags.dirty = false;
            node.flags.touched = false;
            assert(!node.flags.range_outdated);
            node.flags.range_changed = false;
            node.flags.moves_alone = false;
            node.flags.columns_outdated = false;
            node.first_dirty = none;
            node.next_dirty = none;
        }
        engine.marked.count = 0;
        engine.dirty.count = 0;
    }

    fn update_ranges(engine: *Engine, tree: Tree, root: u32) void {
        var index = engine.dirty.count;
        while (index > 0) {
            index -= 1;
            const node = engine.dirty.nodes[index];
            engine.visited_count += 1;
            const same_outside = engine.update_range(tree, node);
            if (node != root) engine.report_width(tree, node, same_outside);
        }
    }

    /// Returns whether the style shows no difference to the parent.
    fn update_range(engine: *Engine, tree: Tree, index: u32) bool {
        const node = &engine.nodes[index];
        const style = &tree.style_of(index);
        // Its children look at widths that depend on their heights, so nothing can be skipped.
        const wraps_column = style.wrap and style.direction == .column;
        if (wraps_column and tree.grid_of(index) == null) node.flags.touched = true;
        if (!node.flags.marked) {
            if (node.flags.range_outdated) engine.update_known_range(tree, index);
            return true;
        }
        style_rules.check(style);
        const has_inside = style.aspect > 0 and tree.has_inside(index);
        const is_absolute = style.position == .absolute;
        const same_inside = node.flags.has_inside == has_inside;
        const same_outside = node.flags.known and !node.flags.outside_changed and
            (same_inside or is_absolute);
        if (is_absolute and !same_inside) node.flags.moves_alone = true;
        node.flags.has_inside = has_inside;
        node.flags.touched = true;
        if (node.flags.range_known) engine.update_known_range(tree, index);
        return same_outside;
    }

    fn update_known_range(engine: *Engine, tree: Tree, index: u32) void {
        const node = &engine.nodes[index];
        assert(node.flags.range_known);
        const before = node.range;
        engine.measure_range(tree, index);
        node.flags.range_outdated = false;
        // It may have changed already, if only one child did.
        if (!std.meta.eql(before, node.range)) node.flags.range_changed = true;
    }

    /// Tells the parent of a dirty node about what it asks from that node.
    fn report_width(engine: *Engine, tree: Tree, index: u32, same_outside: bool) void {
        const node = &engine.nodes[index];
        const parent = &engine.nodes[tree.parent[index]];
        const style = &tree.style_of(index);
        const parent_style = &tree.style_of(tree.parent[index]);
        if (!same_outside) {
            parent.flags.touched = true;
            if (parent.flags.range_known) parent.flags.range_outdated = true;
            return;
        }
        if (!node.flags.range_changed) return;
        const is_fixed = style.width == .points and !tree.style[index].may_widen();
        if (style.position == .flow) if (tree.grid_of(tree.parent[index])) |grid| {
            if (!is_fixed) engine.report_to_columns(tree, index, grid);
            return;
        };
        if (tree.style[index].may_widen() or
            width_uses_content(parent_style, style, parent.flags.shrunk))
        {
            // In a column each one has its own width. Of the ones with an aspect, the height
            // follows it.
            const is_apart = style.position == .absolute or
                (parent_style.direction == .column and !parent_style.wrap and style.aspect == 0);
            if (is_apart) node.flags.moves_alone = true else parent.flags.touched = true;
        }
        if (!parent.flags.range_known or parent.flags.marked) return;
        if (style.position == .absolute or is_fixed) return;
        const before = node.contribution;
        const after = engine.contribution_of(tree, tree.parent[index], index);
        if (std.meta.eql(before, after)) return;
        node.contribution = after;
        // A sum of floats depends on the order, so it is made again from the start.
        const range: ?Range = if (parent_style.direction == .row) null else blk: {
            const min = max_after(parent.range.min, before.min, after.min) orelse break :blk null;
            const max = max_after(parent.range.max, before.max, after.max) orelse break :blk null;
            break :blk .{ .min = min, .max = max };
        };
        if (range) |new| {
            if (std.meta.eql(new, parent.range)) return;
            parent.range = new;
            parent.flags.range_changed = true;
        } else parent.flags.range_outdated = true;
    }

    /// A cell of a grid is asked for another width than before.
    fn report_to_columns(
        engine: *Engine,
        tree: Tree,
        index: u32,
        grid: *const grid_zig.Grid,
    ) void {
        const parent = &engine.nodes[tree.parent[index]];
        const is_plain = !parent.flags.marked and !tree.style[index].may_widen();
        if (is_plain) {
            const cell = engine.items[index].rest.cell;
            const end = @as(u32, cell.column) + cell.columns;
            // Then nothing in there changes how wide they are.
            if (has_said_columns(grid, cell.column, end)) {
                const style = &tree.style_of(index);
                if (fills_columns(&tree.style_of(tree.parent[index]), style)) return;
                const is_all = parent.flags.columns_count == grid.columns_count and
                    has_said_columns(grid, 0, grid.columns_count);
                if (is_all) {
                    engine.nodes[index].flags.moves_alone = true;
                    return;
                }
            }
            parent.flags.columns_outdated = true;
        } else parent.flags.touched = true;
        if (parent.flags.range_known) parent.flags.range_outdated = true;
    }

    /// The range of the content, worked out now if nobody had asked for it.
    fn range_of(engine: *Engine, tree: Tree, node: u32) Range {
        if (!engine.nodes[node].flags.range_known) engine.measure_range(tree, node);
        assert(engine.nodes[node].flags.range_known);
        return engine.nodes[node].range;
    }

    fn measure_range(engine: *Engine, tree: Tree, start: u32) void {
        engine.ranging.count = 0;
        engine.ranging.push(start);
        var index: u32 = 0;
        while (index < engine.ranging.count) : (index += 1) {
            var child = tree.first_in_flow(engine.ranging.nodes[index]);
            while (child != none) : (child = tree.next_in_flow(child)) {
                engine.visited_count += 1;
                if (!needs_range(tree, child)) continue;
                if (!engine.nodes[child].flags.range_known) engine.ranging.push(child);
            }
        }
        while (index > 0) {
            index -= 1;
            const node = engine.ranging.nodes[index];
            engine.nodes[node].range = engine.sum_range(tree, node);
            engine.nodes[node].flags.range_known = true;
        }
    }

    fn sum_range(engine: *Engine, tree: Tree, node: u32) Range {
        const style = &tree.style_of(node);
        // Its rows and columns take room without anything in them, so a grid is never a leaf.
        if (tree.grid_of(node)) |grid| return .{
            .min = engine.size_columns(tree, node, grid, .least).length(),
            .max = engine.size_columns(tree, node, grid, .most).length(),
        };
        if (tree.first_child[node] == none) return tree.leaf_widths(node);
        const gap = style_rules.gap_along(style, .horizontal);
        var range: Range = .{};
        var min_row: f32 = 0;
        var count: u32 = 0;
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            const part = engine.contribution_of(tree, node, child);
            engine.nodes[child].contribution = part;
            range.min = @max(range.min, part.min);
            if (style.direction == .row) {
                if (count > 0) range.max += gap;
                if (count > 0) min_row += gap;
                range.max += part.max;
                min_row += part.min;
            } else range.max = @max(range.max, part.max);
            count += 1;
        }
        if (style.direction == .row) {
            // A negative margin may take more from all of them in one line than from the widest
            // one alone, which still needs its place. Whoever asks counts on the order of the two.
            if (style.wrap) range.max = @max(range.max, range.min) else range.min = min_row;
        }
        return .{
            .min = std.math.clamp(range.min, 0, style_rules.extent_max),
            .max = std.math.clamp(range.max, 0, style_rules.extent_max),
        };
    }

    /// What a child adds to the range of its parent. Percentages of a width that is being looked
    /// for count as `auto`. The parent is said, because one that was removed may still point to
    /// what has no parent any more.
    fn contribution_of(engine: *Engine, tree: Tree, parent: u32, child: u32) Range {
        const style = &tree.style_of(child);
        const side: Side = .of(style, .horizontal);
        const margins = side.margins();
        const asked = if (style.aspect == 0)
            style.width
        else
            engine.width_asked(tree, parent, child);
        if (asked == .points) {
            const width = side.clamp(style_rules.bounded(asked.points), null) + margins;
            return .{ .min = width, .max = width };
        }
        assert(engine.nodes[child].flags.range_known);
        const range = engine.nodes[child].range;
        return .{
            .min = side.clamp(range.min + side.padding, null) + margins,
            .max = side.clamp(range.max + side.padding, null) + margins,
        };
    }

    /// `assigned` takes the width that the parent gave. `stretched` takes the one that the caller
    /// wrote in `width_arranged`, after the parent already used the height at the other one.
    const Pass = enum { assigned, stretched };

    /// Widths downwards and heights upwards, for `start` and whatever changes below it.
    fn size_subtree(engine: *Engine, tree: Tree, start: u32, pass: Pass) void {
        engine.sizing.count = 0;
        engine.sizing.push(start);
        var index: u32 = 0;
        while (index < engine.sizing.count) : (index += 1) {
            engine.visited_count += 1;
            const queued = engine.sizing.nodes[index];
            const node = &engine.nodes[queued];
            const stretched = index == 0 and pass == .stretched;
            // The one that its height gave it is still right, or its parent gives it another.
            const is_late = node.width_arranged != width_unknown and
                node.width_arranged != node.width and takes_late_width(tree, queued);
            const width = if (stretched or is_late) node.width_arranged else node.width;
            const is_new = stretched or node.flags.touched or node.width_arranged != width;
            const has_moved = !is_new and node.flags.columns_outdated and
                engine.arrange_grid(tree, queued, tree.grid_of(queued).?, width);
            if (is_new or has_moved) {
                node.width_arranged = width;
                node.flags.arranged = true;
                node.flags.unplaced = true;
                engine.arrange(tree, queued, width, has_moved);
            } else {
                var child = node.first_dirty;
                while (child != none) : (child = engine.nodes[child].next_dirty) {
                    if (engine.nodes[child].flags.moves_alone) {
                        engine.widen_apart(tree, queued, child, width);
                    }
                    engine.sizing.push(child);
                }
                engine.loosen_items(tree, queued);
            }
        }
        while (index > 0) {
            index -= 1;
            engine.visited_count += 1;
            const node = engine.sizing.nodes[index];
            engine.update_height(tree, node, index == 0, index == 0 and pass == .stretched);
        }
    }

    /// The width that `arrange` would give to this child, when all of the others keep theirs.
    fn widen_apart(engine: *Engine, tree: Tree, node: u32, child: u32, width: f32) void {
        engine.visited_count += 1;
        if (tree.style[child].choices.position == .absolute) {
            return engine.give_width(child, engine.absolute_width(tree, child, width));
        }
        const style = &tree.style_of(node);
        const space = inner_space(style, .horizontal, width);
        const grid = tree.grid_of(node) orelse {
            return engine.give_width(child, engine.column_child_width(tree, style, child, space));
        };
        // The columns gave it one already.
        if (engine.nodes[node].flags.columns_outdated) return;
        assert(grid.columns_count == engine.nodes[node].flags.columns_count);
        var sizing = engine.start_sizing(tree, node, grid, .horizontal, grid.columns_count, .{
            .points = space,
        });
        // Nobody in there changes them.
        sizing.first = none;
        sizing.run();
        engine.place_columns(tree, node, sizing, space);
        engine.give_width(child, engine.fit_in_columns(tree, node, child, sizing));
    }

    fn update_height(
        engine: *Engine,
        tree: Tree,
        index: u32,
        is_start: bool,
        is_stretched: bool,
    ) void {
        const node = &engine.nodes[index];
        const outdated = node.flags.arranged or node.flags.child_height_changed;
        node.flags.arranged = false;
        node.flags.child_height_changed = false;
        // The parent already decided with the height at the width that it gave.
        if (!outdated or is_stretched) return;
        const before = node.height;
        node.height = engine.content_height(tree, index);
        if (is_start) return;
        const parent = &engine.nodes[tree.parent[index]];
        const parent_style = &tree.style_of(tree.parent[index]);
        // Whoever asks for it puts it back when it places its line again.
        const baseline_used = node.flags.baseline_used and engine.asks_for_letters(tree, index);
        node.flags.baseline_used = false;
        if (node.flags.known and before == node.height and !baseline_used) return;
        const style = &tree.style_of(index);
        const is_in_grid = tree.grid_of(tree.parent[index]) != null and style.position == .flow;
        const is_used = baseline_used or if (is_in_grid)
            style.height != .points
        else
            height_uses_content(parent_style, style, parent.flags.shrunk);
        if (!is_used) return;
        // It takes no room, so only its own place depends on it.
        if (style.position == .absolute) {
            assert(node.flags.dirty or parent.flags.unplaced);
            if (node.flags.dirty) node.flags.moves_alone = true;
            return;
        }
        parent.flags.child_height_changed = true;
        parent.flags.unplaced = true;
    }

    /// Whether the parent still looks at where the letters of this one stand. It may have left the
    /// row that did, or the row aligns by them no more.
    fn asks_for_letters(engine: *const Engine, tree: Tree, index: u32) bool {
        const parent = tree.parent[index];
        if (engine.nodes[parent].flags.baseline_used) return true;
        const is_row = tree.style_of(parent).direction == .row and tree.grid_of(parent) == null;
        return is_row and stands_on_line(tree, parent, index);
    }

    /// Gives every child its width.
    /// `has_columns` says that the ones of a grid are worked out for this width.
    fn arrange(engine: *Engine, tree: Tree, node: u32, width: f32, has_columns: bool) void {
        const style = &tree.style_of(node);
        const side: Side = .of(style, .horizontal);
        const space = @max(width - side.padding, 0);
        const grid = tree.grid_of(node);
        const wraps_column = grid == null and style.wrap and style.direction == .column;
        if (grid) |rows_and_columns| {
            if (!has_columns) _ = engine.arrange_grid(tree, node, rows_and_columns, width);
        } else if (style.direction == .row) {
            engine.arrange_row(tree, node, space);
            var items = engine.items_on_line(tree, node);
            while (items.next()) |item| _ = engine.loosen(tree, item);
        }
        var child = tree.first_child[node];
        while (child != none) : (child = tree.next_sibling[child]) {
            engine.visited_count += 1;
            const child_style = &tree.style_of(child);
            const child_width = if (child_style.position == .absolute)
                engine.absolute_width(tree, child, width)
            else if (grid != null)
                engine.items[child].limits.max
            else if (style.direction == .row)
                engine.items[child].target
            else
                engine.column_child_width(tree, style, child, space);
            const given = &engine.nodes[child];
            // A column that wraps stretches its items later, when it places them. But when somebody
            // around looks for letters in there, they are where the first width leaves them.
            const waits = wraps_column and !engine.nodes[node].flags.baseline_used;
            const is_outdated = given.flags.dirty or given.width != child_width or
                !(waits or given.width_arranged == child_width or
                    takes_late_width(tree, child));
            if (is_outdated) engine.sizing.push(child);
            engine.give_width(child, child_width);
        }
    }

    fn give_width(engine: *Engine, child: u32, width: f32) void {
        assert(std.math.isFinite(width));
        assert(width >= 0);
        const node = &engine.nodes[child];
        if (node.width == width) return;
        node.width = width;
        // `height` belongs to the old width, also when its children were already stretched to the
        // new one.
        node.width_arranged = width_unknown;
    }

    /// Of a row whose own widths stay: some item may change its height, and then all of them meet
    /// again.
    fn loosen_items(engine: *Engine, tree: Tree, row: u32) void {
        var items = engine.items_on_line(tree, row);
        while (items.next()) |item| {
            // The dirty ones are in the queue.
            if (engine.loosen(tree, item) and !engine.nodes[item].flags.dirty) {
                engine.sizing.push(item);
            }
        }
    }

    /// The items of a row whose letters meet. None in any other box.
    const ItemsOnLine = struct {
        engine: *Engine,
        tree: Tree,
        row: u32,
        item: u32,

        fn next(items: *ItemsOnLine) ?u32 {
            while (items.item != none) {
                items.engine.visited_count += 1;
                const item = items.item;
                items.item = items.tree.next_in_flow(item);
                if (stands_on_line(items.tree, items.row, item)) return item;
            }
            return null;
        }
    };

    fn items_on_line(engine: *Engine, tree: Tree, row: u32) ItemsOnLine {
        const style = &tree.style_of(row);
        const is_row = style.direction == .row and tree.grid_of(row) == null;
        // Of several lines only the last one is remembered.
        const may_have = engine.nodes[row].flags.has_letters or style.wrap or
            style.align_items == .baseline or engine.nodes[row].flags.touched;
        return .{
            .engine = engine,
            .tree = tree,
            .row = row,
            .item = if (is_row and may_have) tree.first_in_flow(row) else none,
        };
    }

    /// The letters of an item of a row are where the first widths leave them. When a column that
    /// wraps in there stretched what it has since then, the boxes down to it get their widths
    /// again. Says whether there is one.
    fn loosen(engine: *Engine, tree: Tree, item: u32) bool {
        var is_stretched = false;
        for ([_]bool{ false, true }) |is_marking| {
            if (is_marking and !is_stretched) return false;
            var node = item;
            // As `baseline_of` goes down.
            for (0..engine.nodes.len) |_| {
                engine.visited_count += 1;
                if (is_marking) {
                    engine.nodes[node].width_arranged = width_unknown;
                    engine.nodes[node].flags.baseline_used = true;
                }
                if (tree.first_child[node] == none) break;
                const style = &tree.style_of(node);
                const is_grid = tree.grid_of(node) != null;
                const is_row = style.direction == .row and !is_grid;
                if (is_row and engine.nodes[node].ascent > 0) break;
                if (!is_marking and !is_row and !is_grid and style.wrap) {
                    is_stretched = is_stretched or engine.has_stretched(tree, node);
                }
                node = engine.top_item(tree, node, style, is_row);
                if (node == none) break;
            }
        }
        return true;
    }

    fn has_stretched(engine: *Engine, tree: Tree, column: u32) bool {
        var child = tree.first_in_flow(column);
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            if (engine.nodes[child].width_arranged != engine.nodes[child].width) return true;
        }
        return false;
    }

    fn arrange_row(engine: *Engine, tree: Tree, node: u32, space: f32) void {
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            engine.set_item(tree, child, .horizontal, space);
        }
        engine.share_lines(tree, node, space);
    }

    fn share_lines(engine: *Engine, tree: Tree, node: u32, space: f32) void {
        const style = &tree.style_of(node);
        const axis: Axis = .main(style.direction);
        const reference = if (axis == .horizontal) space else engine.height_reference(node, space);
        const gap = style_rules.gap_along(style, axis);
        var first = tree.first_in_flow(node);
        flex.break_lines(tree, engine.items, first, space, gap, style.wrap);
        engine.nodes[node].flags.shrunk = false;
        while (first != none) {
            const line: flex.Line = .{
                .tree = tree,
                .items = engine.items,
                .first = first,
                .space = space,
                .gap = gap,
            };
            const used = line.length();
            if (!style_rules.fits(used, space)) {
                engine.nodes[node].flags.shrunk = true;
                var child = first;
                while (child != none) : (child = line.next(child)) {
                    const item = &engine.items[child];
                    if (!item.rest.minimum_is_late) continue;
                    item.limits.min = engine.automatic_minimum(tree, child, axis, reference);
                }
            }
            // Those minimums only make it longer, and it was too long already.
            line.share(used);
            first = if (style.wrap) line.end() else none;
        }
    }

    fn height_reference(engine: *const Engine, node: u32, space: f32) ?f32 {
        return if (engine.nodes[node].flags.definite_height) space else null;
    }

    fn set_item(
        engine: *Engine,
        tree: Tree,
        child: u32,
        // Whoever asks knows which one, and then nothing of the other one is read.
        comptime axis: Axis,
        reference: ?f32,
    ) void {
        const style = &tree.style_of(child);
        var side: Side = .of(style, axis);
        if (axis == .horizontal and style.aspect > 0) {
            side.size = engine.width_asked(tree, tree.parent[child], child);
        }
        const base = style_rules.resolve(style.basis, reference) orelse
            (if (style.basis == .auto) style_rules.resolve(side.size, reference) else null) orelse
            engine.content_size(tree, child, axis).max;
        var limits = side.limits(reference);
        const automatic = side.min == .auto;
        const late = automatic and style.basis == .auto;
        if (automatic and !late) {
            limits.min = engine.automatic_minimum(tree, child, axis, reference);
        }
        const inner = @max(base, side.padding) - side.padding;
        engine.items[child] = .{
            .base = @max(base, side.padding),
            .limits = limits,
            .margins = side.margins(),
            .shrink = style_rules.bounded(style.shrink) * inner,
            .rest = .{ .minimum_is_late = late },
        };
    }

    /// The size of the content with its padding, along `axis`.
    fn content_size(engine: *Engine, tree: Tree, child: u32, axis: Axis) Range {
        const padding = Side.of(&tree.style_of(child), axis).padding;
        if (axis == .vertical) {
            const height = engine.nodes[child].height + padding;
            return .{ .min = height, .max = height };
        }
        const range = engine.range_of(tree, child);
        return .{ .min = range.min + padding, .max = range.max + padding };
    }

    /// The width that a child asks for. The one that follows its height is no less than what is
    /// inside needs, as with `min-width: auto` in CSS.
    /// The styles are not asked for from whoever has them at hand: their address would make all of
    /// both be unpacked, also when there is no `aspect`.
    fn width_asked(engine: *Engine, tree: Tree, parent: u32, child: u32) style_rules.Length {
        const asked = style_rules.width_in(&tree.style_of(parent), &tree.style_of(child));
        if (asked != .points) return asked;
        return .{ .points = @max(asked.points, engine.least_width(tree, child)) };
    }

    /// Of a box whose width follows its height: what is inside needs it, with the padding. Zero
    /// when that does not count.
    fn least_width(engine: *Engine, tree: Tree, node: u32) f32 {
        if (!tree.style[node].may_widen() or !engine.nodes[node].flags.has_inside) return 0;
        return engine.content_size(tree, node, .horizontal).min;
    }

    /// `min-width: auto` of CSS: an item does not shrink below its content, nor below its size
    /// when that is smaller. One that follows its other side does not shrink at all, or it would
    /// lose its shape.
    fn automatic_minimum(
        engine: *Engine,
        tree: Tree,
        child: u32,
        axis: Axis,
        reference: ?f32,
    ) f32 {
        const style = &tree.style_of(child);
        var side: Side = .of(style, axis);
        const max = side.limits(reference).max;
        if (axis == .horizontal and style.aspect > 0) {
            const asked = engine.width_asked(tree, tree.parent[child], child);
            const keeps = asked == .points and tree.style[child].may_widen();
            if (keeps) return @max(@min(asked.points, max), side.padding);
            // What cuts may shrink, but what is inside does not make it wider than its shape.
            side.size = asked;
        }
        const content = engine.content_size(tree, child, axis).min;
        const stated = style_rules.resolve(side.size, reference) orelse content;
        return @max(@min(content, stated, max), side.padding);
    }

    // This one, `absolute_width`, `place_item` and `place_absolute` are asked for every child, and
    // also for one alone. With two callers the compiler left them out of the loops, which cost 13%
    // more when a window changes its size (`tests/limits.zon`).

    inline fn column_child_width(
        engine: *Engine,
        tree: Tree,
        parent_style: *const Style,
        child: u32,
        space: f32,
    ) f32 {
        const style = &tree.style_of(child);
        const side: Side = .of(style, .horizontal);
        // With several lines, the space of a line is not known until the heights are.
        if (!parent_style.wrap and style_rules.stretches(parent_style, style)) {
            return side.stretched(space, space);
        }
        const asked = if (style.aspect == 0)
            side.size
        else
            engine.width_asked(tree, tree.parent[child], child);
        if (style_rules.resolve(asked, space)) |width| return side.clamp(width, space);
        return side.clamp(engine.fitting_width(tree, child, space - side.margins()), space);
    }

    /// As wide as the content wants, unless there is less room.
    fn fitting_width(engine: *Engine, tree: Tree, child: u32, space: f32) f32 {
        const content = engine.content_size(tree, child, .horizontal);
        return @min(content.max, @max(content.min, space));
    }

    /// An absolute box refers to its parent with the padding included.
    inline fn absolute_width(engine: *Engine, tree: Tree, child: u32, whole: f32) f32 {
        const side: Side = .of(&tree.style_of(child), .horizontal);
        const asked = if (tree.style[child].may_widen())
            engine.width_asked(tree, tree.parent[child], child)
        else
            side.size;
        if (style_rules.resolve(asked, whole)) |width| return side.clamp(width, whole);
        const before = style_rules.resolve(side.inset_before, whole);
        const after = style_rules.resolve(side.inset_after, whole);
        const space = if (before == null and after == null)
            room_alone(tree, child, whole)
        else
            whole - (before orelse 0) - (after orelse 0);
        if (before != null and after != null) return side.stretched(space, whole);
        return side.clamp(engine.fitting_width(tree, child, space - side.margins()), whole);
    }

    /// The width that an absolute box without insets may take, from where it is placed to the edge
    /// of its parent. In the middle, twice what there is to the closest edge.
    fn room_alone(tree: Tree, child: u32, whole: f32) f32 {
        const parent = tree.parent[child];
        if (tree.grid_of(parent) != null) return whole;
        const parent_style = &tree.style_of(parent);
        const side: Side = .of(parent_style, .horizontal);
        const start = side.padding_before;
        const end = start + @max(whole - side.padding, 0);
        return switch (place_alone(parent_style, &tree.style_of(child), .horizontal)) {
            .start => whole - start,
            .end => end,
            .center => 2 * @min((start + end) / 2, whole - (start + end) / 2),
        };
    }

    /// How tall the content is when nothing outside limits it, without the padding.
    fn content_height(engine: *Engine, tree: Tree, node: u32) f32 {
        const height = if (tree.grid_of(node)) |grid|
            engine.size_rows(tree, node, grid, .most).length()
        else if (tree.first_child[node] == none)
            tree.leaf_height(node, engine.inner_width(tree, node))
        else if (tree.style[node].choices.direction == .row)
            engine.row_height(tree, node)
        else
            engine.column_height(tree, node);
        // Only now, so that nothing of the style is kept while what is inside is worked out.
        const style = &tree.style_of(node);
        if (!style_rules.follows_width(style)) return height;
        const whole = engine.nodes[node].width_arranged / style.aspect;
        const padding = Side.of(style, .vertical).padding;
        const followed = std.math.clamp(whole - padding, 0, style_rules.extent_max);
        const counts = tree.style[node].may_heighten() and engine.nodes[node].flags.has_inside;
        return if (counts) @max(followed, height) else followed;
    }

    fn inner_width(engine: *const Engine, tree: Tree, node: u32) f32 {
        const style = &tree.style_of(node);
        const padding = Side.of(style, .horizontal).padding;
        return @max(engine.nodes[node].width_arranged - padding, 0);
    }

    fn column_height(engine: *Engine, tree: Tree, node: u32) f32 {
        const style = &tree.style_of(node);
        const gap = style_rules.gap_along(style, .vertical);
        var sum: f32 = 0;
        const first = tree.first_in_flow(node);
        var child = first;
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            engine.set_item(tree, child, .vertical, null);
            const item = engine.items[child];
            if (child != first) sum += gap;
            sum += style_rules.clamp_to(item.limits, item.base) + item.margins;
        }
        return std.math.clamp(sum, 0, style_rules.extent_max);
    }

    /// Also leaves in `ascent` where the letters of the first line stand, and in `has_letters`
    /// whether some item of the last one goes by them.
    fn row_height(engine: *Engine, tree: Tree, node: u32) f32 {
        const style = &tree.style_of(node);
        const gap = style_rules.gap_along(style, .vertical);
        var sum: f32 = 0;
        var line: Extent = .{};
        var is_top_line = true;
        const first = tree.first_in_flow(node);
        var child = first;
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            if (child != first and engine.items[child].rest.starts_line) {
                if (is_top_line) engine.nodes[node].ascent = line.ascent;
                is_top_line = style.wrap_reverse;
                sum += line.height() + gap;
                line = .{};
            }
            engine.add_to_line(tree, node, child, null, &line);
        }
        engine.nodes[node].flags.has_letters = line.has_letters;
        if (is_top_line) engine.nodes[node].ascent = line.ascent;
        // There the last line is the one at the top, and what is left over goes above the letters.
        if (style.wrap and style.wrap_reverse and line.ascent > 0) {
            engine.nodes[node].ascent = line.height() - line.descent;
        }
        return std.math.clamp(sum + line.height(), 0, style_rules.extent_max);
    }

    /// What the items of a line of a row need across it.
    const Extent = struct {
        whole: f32 = 0,
        /// Above and below where the letters stand, only for the items that align by it.
        ascent: f32 = 0,
        descent: f32 = 0,
        has_letters: bool = false,

        fn height(extent: Extent) f32 {
            return @max(extent.whole, extent.ascent + extent.descent);
        }
    };

    fn add_to_line(
        engine: *Engine,
        tree: Tree,
        row: u32,
        child: u32,
        reference: ?f32,
        line: *Extent,
    ) void {
        const style = &tree.style_of(child);
        const side: Side = .of(style, .vertical);
        const height = engine.own_height(tree, child, reference);
        if (!stands_on_line(tree, row, child)) {
            line.whole = @max(line.whole, height + side.margins());
            return;
        }
        line.has_letters = true;
        const baseline = engine.baseline_of(tree, child, height);
        line.ascent = @max(line.ascent, side.margin_before + baseline);
        line.descent = @max(line.descent, height - baseline + side.margin_after);
    }

    /// From the top of a box of this height to where its first letters stand, or to its bottom
    /// when it has none. It goes down by the item at the top of each box, as in CSS.
    fn baseline_of(engine: *Engine, tree: Tree, start: u32, start_height: f32) f32 {
        var node = start;
        var height = start_height;
        var above: f32 = 0;
        for (0..engine.nodes.len) |_| {
            engine.visited_count += 1;
            engine.nodes[node].flags.baseline_used = true;
            const style = &tree.style_of(node);
            const side: Side = .of(style, .vertical);
            if (tree.first_child[node] == none) {
                const letters = tree.leaf_baseline(node, engine.inner_width(tree, node));
                return above + if (letters) |at| side.padding_before + at else height;
            }
            const is_row = style.direction == .row and tree.grid_of(node) == null;
            const space = @max(height - side.padding, 0);
            if (is_row and engine.nodes[node].ascent > 0) {
                const lines = if (style.wrap) engine.top_line(tree, node, style, space) else 0;
                return above + side.padding_before + lines + engine.nodes[node].ascent;
            }
            const child = engine.top_item(tree, node, style, is_row);
            if (child == none) return above + height;
            const child_style = &tree.style_of(child);
            const child_side: Side = .of(child_style, .vertical);
            const is_stretched = is_row and !style.wrap and
                style_rules.stretches(style, child_style);
            height = if (is_stretched)
                child_side.stretched(space, space)
            else
                engine.own_height(tree, child, null);
            above += side.padding_before + engine.top_of(tree, node, child, height, space);
            node = child;
        }
        @panic("the links between nodes form a cycle");
    }

    /// From the start of the content of a box to its first item, which has this height.
    fn top_of(
        engine: *Engine,
        tree: Tree,
        node: u32,
        child: u32,
        height: f32,
        space: f32,
    ) f32 {
        const style = &tree.style_of(node);
        const child_style = &tree.style_of(child);
        const side: Side = .of(child_style, .vertical);
        if (tree.grid_of(node) != null) return side.margin_before;
        if (style.direction == .row) {
            if (style.wrap) return side.margin_before + engine.top_line(tree, node, style, space);
            const free = engine.free_in(node, .vertical, space - height - side.margins());
            const mode = style_rules.align_of(style, child_style);
            return side.margin_before + cross_offset(mode, side, free);
        }
        return side.margin_before + engine.space_above(tree, node, style, space);
    }

    /// The item at the top of a box: the first one, or the last one of what goes the other way.
    fn top_item(
        engine: *Engine,
        tree: Tree,
        node: u32,
        style: *const Style,
        is_row: bool,
    ) u32 {
        const first = tree.first_in_flow(node);
        const is_turned = if (is_row) style.wrap and style.wrap_reverse else style.reverse;
        if (!is_turned or tree.grid_of(node) != null) return first;
        var top = first;
        var child = first;
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            if (!is_row or engine.items[child].rest.starts_line) top = child;
        }
        return top;
    }

    /// From the start of the content of a row that wraps to its line at the top.
    fn top_line(engine: *Engine, tree: Tree, node: u32, style: *const Style, space: f32) f32 {
        const free = engine.free_in(node, .vertical, space - engine.nodes[node].height);
        if (style.align_content == .stretch and free > 0) return 0;
        var count: u32 = 0;
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            count += @intFromBool(engine.items[child].rest.starts_line);
        }
        const before = style_rules.distribute(style.align_content, free, @max(count, 1)).before;
        return if (style.wrap_reverse) free - before else before;
    }

    /// What `justify_content` leaves above the item at the top of a column. When the column wraps,
    /// of the line that this item is in.
    fn space_above(engine: *Engine, tree: Tree, node: u32, style: *const Style, space: f32) f32 {
        if (style.justify_content == .start and !style.reverse) return 0;
        const gap = style_rules.gap_along(style, .vertical);
        var count: u32 = 0;
        var used: f32 = 0;
        var grows = false;
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            const item_style = &tree.style_of(child);
            const margins = Side.of(item_style, .vertical).margins();
            const height = engine.own_height(tree, child, null) + margins;
            if (style.wrap and count > 0 and !style_rules.fits(used + gap + height, space)) {
                if (!style.reverse) break;
                count = 0;
                grows = false;
            }
            used = if (count == 0) height else used + gap + height;
            count += 1;
            grows = grows or item_style.grow > 0;
        }
        const left = space - if (style.wrap) used else engine.nodes[node].height;
        const free = engine.free_in(node, .vertical, left);
        // What grows takes what is free.
        if (free == 0 or (free > 0 and grows)) return 0;
        const before = style_rules.justify(style.justify_content, free, count).before;
        return if (style.reverse) free - before else before;
    }

    /// The height of a box that nobody stretches or flexes.
    fn own_height(engine: *const Engine, tree: Tree, child: u32, reference: ?f32) f32 {
        const side: Side = .of(&tree.style_of(child), .vertical);
        const height = style_rules.resolve(side.size, reference) orelse
            engine.nodes[child].height + side.padding;
        return side.clamp(height, reference);
    }

    fn place_subtree(engine: *Engine, tree: Tree, root: u32) void {
        engine.placing.count = 0;
        engine.placing.push(root);
        var index: u32 = 0;
        while (index < engine.placing.count) : (index += 1) {
            engine.visited_count += 1;
            const queued = engine.placing.nodes[index];
            const node = &engine.nodes[queued];
            if (node.flags.unplaced) {
                node.flags.unplaced = false;
                engine.place_children(tree, queued);
                continue;
            }
            if (node.flags.marked) {
                // It went over its children, and has none. What still hangs from it was removed.
                assert(tree.first_child[queued] == none);
                continue;
            }
            var child = node.first_dirty;
            while (child != none) : (child = engine.nodes[child].next_dirty) {
                if (engine.nodes[child].flags.moves_alone) engine.place_apart(tree, queued, child);
                engine.placing.push(child);
            }
        }
    }

    /// Where `place_children` would put this child, when all of the others stay where they are.
    fn place_apart(engine: *Engine, tree: Tree, node: u32, child: u32) void {
        engine.visited_count += 1;
        if (tree.style[child].choices.position == .absolute) {
            return engine.place_absolute(tree, node, child);
        }
        const before = engine.rects[child];
        if (tree.grid_of(node) != null) {
            return engine.write_rect(child, .{
                .x = engine.items[child].target,
                .y = before.y,
                .width = engine.nodes[child].width,
                .height = before.height,
            }, engine.nodes[child].flags.definite_height);
        }
        const style = &tree.style_of(node);
        assert(style.direction == .column and !style.wrap);
        const inside = engine.inside_of(tree, node);
        engine.place_item(tree, node, child, inside, .{
            .at = before.y,
            .size = before.height,
            .band = .{
                .cross_at = Side.of(style, .horizontal).padding_before,
                .cross = inside.cross,
                .is_plain = true,
                .letters = 0,
            },
        });
    }

    fn place_children(engine: *Engine, tree: Tree, node: u32) void {
        const style = &tree.style_of(node);
        const height = inner_space(style, .vertical, engine.rects[node].height);
        const grid = tree.grid_of(node);
        if (grid) |rows_and_columns| {
            engine.place_grid(tree, node, rows_and_columns, height);
        } else if (style.direction == .column) {
            const reference = engine.height_reference(node, height);
            var child = tree.first_in_flow(node);
            while (child != none) : (child = tree.next_in_flow(child)) {
                engine.visited_count += 1;
                engine.set_item(tree, child, .vertical, reference);
            }
            engine.share_lines(tree, node, height);
        }
        var items = engine.items_on_line(tree, node);
        while (items.next()) |item| {
            if (engine.loosen(tree, item)) engine.size_subtree(tree, item, .assigned);
        }
        if (grid == null) engine.place_lines(tree, node, engine.inside_of(tree, node));
        var child = tree.first_child[node];
        while (child != none) : (child = tree.next_sibling[child]) {
            engine.visited_count += 1;
            const is_absolute = tree.style[child].choices.position == .absolute;
            if (is_absolute) engine.place_absolute(tree, node, child);
            const flags = &engine.nodes[child].flags;
            // A leaf has nothing inside to place.
            if (tree.first_child[child] == none) flags.unplaced = false;
            if (flags.dirty or flags.unplaced) engine.placing.push(child);
        }
    }

    /// The inside of a box while its children get their places.
    const Inside = struct {
        axis: Axis,
        space: f32,
        cross: f32,
        /// With the padding, along both.
        whole: f32,
        cross_whole: f32,
        /// For percentages of the height.
        reference: ?f32,
    };

    fn inside_of(engine: *const Engine, tree: Tree, node: u32) Inside {
        const style = &tree.style_of(node);
        const rect = engine.rects[node];
        const main: Axis = .main(style.direction);
        const width = inner_space(style, .horizontal, rect.width);
        const height = inner_space(style, .vertical, rect.height);
        return .{
            .axis = main,
            .space = if (main == .horizontal) width else height,
            .cross = if (main == .horizontal) height else width,
            .whole = if (main == .horizontal) rect.width else rect.height,
            .cross_whole = if (main == .horizontal) rect.height else rect.width,
            .reference = engine.height_reference(node, height),
        };
    }

    fn place_lines(engine: *Engine, tree: Tree, node: u32, asked: Inside) void {
        const style = &tree.style_of(node);
        const first = tree.first_in_flow(node);
        if (first == none) return;
        var inside = asked;
        const gap = style_rules.gap_along(style, inside.axis.other());
        var line: flex.Line = .{
            .tree = tree,
            .items = engine.items,
            .first = first,
            .space = inside.space,
            .gap = style_rules.gap_along(style, inside.axis),
        };
        var spacing: style_rules.Spacing = .{};
        var extra: f32 = 0;
        if (style.wrap) {
            var free = inside.cross + gap;
            var count: u32 = 0;
            while (line.first != none) : (line.first = line.end()) {
                free -= engine.line_extent(line, node, inside).height() + gap;
                count += 1;
            }
            const kept = engine.free_in(node, inside.axis.other(), free);
            spacing = style_rules.distribute(style.align_content, kept, count);
            const number: f32 = @floatFromInt(count);
            if (style.align_content == .stretch) extra = @max(free, 0) / number;
            // The lines that start at the other side.
            inside.cross_whole += kept - free;
        }
        const is_turned = style.wrap and style.wrap_reverse;
        const side = Side.of(style, inside.axis.other()).turned(is_turned);
        var at = side.padding_before + spacing.before;
        const has_letters = style.direction == .row and engine.nodes[node].flags.has_letters;
        line.first = first;
        // The only line of a box ends where its items do.
        while (line.first != none) : (line.first = if (style.wrap) line.end() else none) {
            // The only line of a box takes all of it.
            const extent: Extent = if (style.wrap or has_letters)
                engine.line_extent(line, node, inside)
            else
                .{};
            const cross = if (style.wrap) extent.height() + extra else inside.cross;
            engine.place_line(node, line, inside, .{
                .cross_at = at,
                .cross = cross,
                .is_plain = !is_turned and !extent.has_letters,
                .letters = if (is_turned) extent.descent else extent.ascent,
            });
            at += cross + gap + spacing.between;
        }
    }

    /// The space that a line needs across the direction of its items.
    fn line_extent(
        engine: *Engine,
        line: flex.Line,
        node: u32,
        inside: Inside,
    ) Extent {
        var extent: Extent = .{};
        var child = line.first;
        while (child != none) : (child = line.next(child)) {
            engine.visited_count += 1;
            if (inside.axis == .horizontal) {
                engine.add_to_line(line.tree, node, child, inside.reference, &extent);
                continue;
            }
            const side: Side = .of(&line.tree.style_of(child), .horizontal);
            extent.whole = @max(extent.whole, engine.nodes[child].width + side.margins());
        }
        return extent;
    }

    /// Where a line is across its box, seen from where its lines start.
    const Band = struct {
        cross_at: f32,
        cross: f32,
        /// Its items only have to be aligned: no letters meet, and it does not go the other way.
        is_plain: bool,
        letters: f32,
    };

    fn place_line(
        engine: *Engine,
        node: u32,
        line: flex.Line,
        inside: Inside,
        band: Band,
    ) void {
        const style = &line.tree.style_of(node);
        var free = line.space + line.gap;
        var count: u32 = 0;
        var autos: f32 = 0;
        var child = line.first;
        while (child != none) : (child = line.next(child)) {
            const side: Side = .of(&line.tree.style_of(child), inside.axis);
            free -= engine.main_size(child, inside.axis) + side.margins() + line.gap;
            autos += @floatFromInt(@intFromBool(side.auto_before));
            autos += @floatFromInt(@intFromBool(side.auto_after));
            count += 1;
        }
        const auto_margin = if (autos > 0) @max(free, 0) / autos else 0;
        if (autos > 0 and free > 0) free = 0;
        const kept = engine.free_in(node, inside.axis, free);
        // For the items that start at the other side.
        const whole = inside.whole + (kept - free);
        const spacing = style_rules.justify(style.justify_content, kept, count);
        const box = Side.of(style, inside.axis).turned(style.reverse);
        var at = box.padding_before + spacing.before;
        child = line.first;
        while (child != none) : (child = line.next(child)) {
            engine.visited_count += 1;
            const side = Side.of(&line.tree.style_of(child), inside.axis).turned(style.reverse);
            at += side.margin_before + if (side.auto_before) auto_margin else 0;
            const size = engine.main_size(child, inside.axis);
            engine.place_item(line.tree, node, child, inside, .{
                .at = if (style.reverse) whole - at - size else at,
                .size = size,
                .band = band,
            });
            at += size + side.margin_after + if (side.auto_after) auto_margin else 0;
            at += line.gap + spacing.between;
        }
    }

    fn main_size(engine: *const Engine, child: u32, axis: Axis) f32 {
        return if (axis == .horizontal) engine.nodes[child].width else engine.items[child].target;
    }

    /// Where an item goes along its line, and the line across it.
    const Slot = struct { at: f32, size: f32, band: Band };

    inline fn place_item(
        engine: *Engine,
        tree: Tree,
        parent: u32,
        child: u32,
        inside: Inside,
        slot: Slot,
    ) void {
        const parent_style = &tree.style_of(parent);
        const style = &tree.style_of(child);
        const side: Side = .of(style, inside.axis.other());
        const stretched = style_rules.stretches(parent_style, style);
        const reference = if (inside.axis == .horizontal) inside.reference else inside.cross;
        const size = if (stretched)
            side.stretched(slot.band.cross, reference)
        else if (inside.axis == .horizontal)
            engine.own_height(tree, child, reference)
        else
            engine.nodes[child].width;
        const cross_at = if (slot.band.is_plain) at: {
            const left = slot.band.cross - size - side.margins();
            const free = engine.free_in(parent, inside.axis.other(), left);
            const mode = style_rules.align_of(parent_style, style);
            break :at slot.band.cross_at + side.margin_before + cross_offset(mode, side, free);
        } else engine.cross_of(tree, parent, child, inside, slot.band, size);
        if (inside.axis == .horizontal) {
            const definite = stretched or style.aspect > 0 or
                is_definite(style.height, inside.reference);
            const rect: Rect = .{ .x = slot.at, .y = cross_at, .width = slot.size, .height = size };
            engine.write_rect(child, rect, definite);
            return;
        }
        if (engine.nodes[child].width_arranged != size) {
            engine.nodes[child].width_arranged = size;
            engine.size_subtree(tree, child, .stretched);
        }
        // An item takes a share of its parent, so it is as definite as its parent is.
        const definite = inside.reference != null or style.height == .points or
            style.basis == .points or style.aspect > 0;
        const rect: Rect = .{ .x = cross_at, .y = slot.at, .width = size, .height = slot.size };
        engine.write_rect(child, rect, definite);
    }

    /// Where an item starts across its line, from the edge of the box, when the line is not plain.
    fn cross_of(
        engine: *Engine,
        tree: Tree,
        parent: u32,
        child: u32,
        inside: Inside,
        band: Band,
        size: f32,
    ) f32 {
        const parent_style = &tree.style_of(parent);
        const style = &tree.style_of(child);
        const is_turned = parent_style.wrap and parent_style.wrap_reverse;
        const side = Side.of(style, inside.axis.other()).turned(is_turned);
        var at = band.cross_at;
        if (inside.axis == .horizontal and stands_on_line(tree, parent, child)) {
            const baseline = engine.baseline_of(tree, child, size);
            at += band.letters - if (is_turned) size - baseline else baseline;
        } else {
            const left = band.cross - size - side.margins();
            const free = engine.free_in(parent, inside.axis.other(), left);
            const mode = style_rules.align_of(parent_style, style);
            // Without letters to meet, it goes to the first side of the page.
            const is_end = is_turned and mode == .baseline;
            at += side.margin_before + cross_offset(if (is_end) .end else mode, side, free);
        }
        return if (is_turned) inside.cross_whole - at - size else at;
    }

    inline fn place_absolute(engine: *Engine, tree: Tree, parent: u32, child: u32) void {
        const style = &tree.style_of(child);
        const whole = engine.rects[parent];
        const side: Side = .of(style, .vertical);
        const before = style_rules.resolve(side.inset_before, whole.height);
        const after = style_rules.resolve(side.inset_after, whole.height);
        const is_between = style.height == .auto and before != null and after != null;
        const is_late = takes_late_width(tree, child);
        const fills = is_between and (style.aspect == 0 or is_late);
        const height = if (fills)
            side.stretched(whole.height - before.? - after.?, whole.height)
        else
            engine.own_height(tree, child, whole.height);
        // Only now is there a height to follow, when it depends on the one of the parent.
        if (is_late) {
            const across: Side = .of(style, .horizontal);
            const followed = style_rules.bounded(height * style.aspect);
            const wanted = @max(followed, engine.least_width(tree, child));
            const width = across.clamp(wanted, whole.width);
            if (engine.nodes[child].width_arranged != width) {
                engine.nodes[child].width_arranged = width;
                engine.size_subtree(tree, child, .stretched);
            }
        }
        const width = engine.nodes[child].width_arranged;
        const parent_style = &tree.style_of(parent);
        const is_grid = tree.grid_of(parent) != null;
        engine.write_rect(child, .{
            .x = engine.absolute_at(parent, parent_style, style, is_grid, .horizontal, width),
            .y = engine.absolute_at(parent, parent_style, style, is_grid, .vertical, height),
            .width = width,
            .height = height,
        }, fills or style.height != .auto or style.aspect > 0);
    }

    /// The position of an absolute box along one axis. Inline, so that nothing is unpacked again,
    /// nor what no axis reads.
    inline fn absolute_at(
        engine: *const Engine,
        parent_node: u32,
        parent: *const Style,
        child: *const Style,
        is_grid: bool,
        axis: Axis,
        size: f32,
    ) f32 {
        const box = engine.rects[parent_node];
        const whole = if (axis == .horizontal) box.width else box.height;
        const side: Side = .of(child, axis);
        const before = style_rules.resolve(side.inset_before, whole);
        const after = style_rules.resolve(side.inset_after, whole);
        if (before) |inset| {
            // Insets that cross each other leave no room, instead of a negative one.
            const room = @max(whole - inset - (after orelse 0), 0);
            const free = room - size - side.margins();
            const offset = if (after != null) auto_margin_before(side, axis, free) else 0;
            return inset + side.margin_before + offset;
        }
        if (after) |inset| return whole - inset - side.margin_after - size;
        if (is_grid) {
            // Browsers count from the padding here, and not from the content as in a row or in a
            // column.
            const free = engine.free_in(parent_node, axis, whole - size - side.margins());
            const mode = if (axis == .horizontal)
                parent.justify_items
            else
                style_rules.align_of(parent, child);
            return side.margin_before + align_offset(mode, free);
        }
        // Without insets it goes where it would if it were the only item of its parent.
        const parent_side: Side = .of(parent, axis);
        const left = @max(whole - parent_side.padding, 0) - size - side.margins();
        const free = engine.free_in(parent_node, axis, left);
        const offset = switch (place_alone(parent, child, axis)) {
            .start => 0,
            .end => free,
            .center => free / 2,
        };
        return parent_side.padding_before + side.margin_before + offset;
    }

    // Grids. The columns depend only on widths and the rows only on heights, as all of this.

    /// Which cell each item takes, and how wide the columns are.
    fn size_columns(
        engine: *Engine,
        tree: Tree,
        node: u32,
        grid: *const grid_zig.Grid,
        room: grid_zig.Room,
    ) grid_zig.Sizing {
        var placer: grid_zig.Placer = .{
            .tree = tree,
            .items = engine.items,
            .occupied = engine.occupied,
        };
        const extent = placer.run(node, grid);
        engine.nodes[node].flags.columns_count = @intCast(extent.columns);
        const sizing = engine.start_sizing(tree, node, grid, .horizontal, extent.columns, room);
        var child = sizing.first;
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            const part = engine.contribution_of(tree, node, child);
            engine.set_part(tree, child, sizing, part);
        }
        sizing.run();
        return sizing;
    }

    /// The columns have been worked out for these items, so each one has its cell and its height.
    fn size_rows(
        engine: *Engine,
        tree: Tree,
        node: u32,
        grid: *const grid_zig.Grid,
        room: grid_zig.Room,
    ) grid_zig.Sizing {
        var count: u32 = grid.rows_count;
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            const cell = engine.items[child].rest.cell;
            count = @max(count, @as(u32, cell.row) + cell.rows);
        }
        var sizing = engine.start_sizing(tree, node, grid, .vertical, count, room);
        sizing.stretches = tree.style_of(node).align_content == .stretch;
        child = sizing.first;
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            const side: Side = .of(&tree.style_of(child), .vertical);
            const height = engine.own_height(tree, child, null) + side.margins();
            engine.set_part(tree, child, sizing, .{ .min = height, .max = height });
        }
        sizing.run();
        return sizing;
    }

    fn start_sizing(
        engine: *Engine,
        tree: Tree,
        node: u32,
        grid: *const grid_zig.Grid,
        axis: Axis,
        count: u32,
        room: grid_zig.Room,
    ) grid_zig.Sizing {
        const lanes = engine.lanes[0..count];
        for (lanes, 0..) |*lane, index| lane.* = .from(grid.track(axis, index));
        return .{
            .tree = tree,
            .items = engine.items,
            .lanes = lanes,
            .first = tree.first_in_flow(node),
            .axis = axis,
            .gap = style_rules.gap_along(&tree.style_of(node), axis),
            .room = room,
        };
    }

    /// `part` goes from its narrowest content to its widest, with its margins. What it cannot do
    /// without is less when it says a minimum of its own, or when it shares several columns.
    fn set_part(
        engine: *Engine,
        tree: Tree,
        child: u32,
        sizing: grid_zig.Sizing,
        part: Range,
    ) void {
        const side: Side = .of(&tree.style_of(child), sizing.axis);
        const cell = engine.items[child].rest.cell;
        const span = cell.span(sizing.axis);
        const lanes = sizing.lanes[cell.first(sizing.axis)..][0..span];
        const is_shared = span > 1 and grid_zig.crosses_share(lanes);
        const needs_content = side.size == .points or (side.min == .auto and !is_shared);
        const item = &engine.items[child];
        item.base = if (needs_content) part.min else side.clamp(0, null) + side.margins();
        item.limits = part;
    }

    /// Where each lane starts, from the edge of the box. `free` is what the lanes leave.
    fn set_places(sizing: grid_zig.Sizing, padding: f32, free: f32, mode: AlignContent) void {
        const count: u32 = @intCast(sizing.lanes.len);
        if (count == 0) return;
        const spacing = style_rules.distribute(mode, free, count);
        var at = padding + spacing.before;
        for (sizing.lanes) |*lane| {
            lane.at = at;
            at += lane.base + sizing.gap + spacing.between;
        }
    }

    /// The part of an axis that a cell takes, with the space between its lanes.
    const Stretch = struct { at: f32, length: f32 };

    fn stretch_of(sizing: grid_zig.Sizing, cell: grid_zig.Cell) Stretch {
        const first = sizing.lanes[cell.first(sizing.axis)];
        const last = sizing.lanes[cell.first(sizing.axis) + cell.span(sizing.axis) - 1];
        return .{ .at = first.at, .length = last.at + last.base - first.at };
    }

    /// Leaves in each item its width, in `limits.max`, and where it starts, in `target`. Says
    /// whether some of them has others and does not know it yet. The dirty ones are looked at
    /// anyway, so they only get theirs.
    fn arrange_grid(
        engine: *Engine,
        tree: Tree,
        node: u32,
        grid: *const grid_zig.Grid,
        width: f32,
    ) bool {
        // Before the columns, because a grid inside this one uses the same memory.
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            if (needs_range(tree, child)) _ = engine.range_of(tree, child);
        }
        const space = inner_space(&tree.style_of(node), .horizontal, width);
        const sizing = engine.size_columns(tree, node, grid, .{ .points = space });
        engine.place_columns(tree, node, sizing, space);
        var has_moved = false;
        child = sizing.first;
        while (child != none) : (child = tree.next_in_flow(child)) {
            const target = engine.items[child].target;
            const child_width = engine.fit_in_columns(tree, node, child, sizing);
            engine.items[child].limits.max = child_width;
            const given = &engine.nodes[child];
            if (given.width == child_width and engine.items[child].target == target) continue;
            if (given.flags.dirty) {
                // When the whole grid is arranged again, all of them get their place anyway.
                if (engine.nodes[node].flags.columns_outdated) given.flags.moves_alone = true;
                engine.give_width(child, child_width);
            } else has_moved = true;
        }
        return has_moved;
    }

    fn place_columns(
        engine: *const Engine,
        tree: Tree,
        node: u32,
        sizing: grid_zig.Sizing,
        space: f32,
    ) void {
        const style = &tree.style_of(node);
        const padding = Side.of(style, .horizontal).padding_before;
        const room = engine.free_in(node, .horizontal, space - sizing.length());
        set_places(sizing, padding, room, style_rules.as_content(style.justify_content));
    }

    /// How wide an item is in its columns. Leaves where it starts in `target`.
    fn fit_in_columns(
        engine: *Engine,
        tree: Tree,
        node: u32,
        child: u32,
        sizing: grid_zig.Sizing,
    ) f32 {
        const style = &tree.style_of(node);
        const child_style = &tree.style_of(child);
        const side: Side = .of(child_style, .horizontal);
        const part = stretch_of(sizing, engine.items[child].rest.cell);
        const asked = if (tree.style[child].may_widen())
            engine.width_asked(tree, node, child)
        else
            side.size;
        const width = if (style_rules.resolve(asked, part.length)) |width|
            side.clamp(width, part.length)
        else if (fills_columns(style, child_style))
            side.stretched(part.length, part.length)
        else blk: {
            const most = part.length - side.margins();
            break :blk side.clamp(engine.fitting_width(tree, child, most), part.length);
        };
        const free = engine.free_in(node, .horizontal, part.length - width - side.margins());
        engine.items[child].target = part.at + side.margin_before +
            cross_offset(style.justify_items, side, free);
        return width;
    }

    fn place_grid(
        engine: *Engine,
        tree: Tree,
        node: u32,
        grid: *const grid_zig.Grid,
        height: f32,
    ) void {
        const style = &tree.style_of(node);
        // Without a height of its own, the rows say it, and they stay as they are even when a
        // maximum cuts it. A minimum gives them more, and shares are of the height that came out.
        var sizing = if (engine.nodes[node].flags.definite_height)
            engine.size_rows(tree, node, grid, .{ .points = height })
        else
            engine.size_rows(tree, node, grid, .most);
        const is_open = sizing.room == .most;
        if (is_open and (sizing.length() < height or grid_zig.crosses_share(sizing.lanes))) {
            sizing = engine.size_rows(tree, node, grid, .{ .points = height });
        }
        const room = engine.free_in(node, .vertical, height - sizing.length());
        set_places(sizing, Side.of(style, .vertical).padding_before, room, style.align_content);
        var child = sizing.first;
        while (child != none) : (child = tree.next_in_flow(child)) {
            engine.visited_count += 1;
            const child_style = &tree.style_of(child);
            const side: Side = .of(child_style, .vertical);
            const part = stretch_of(sizing, engine.items[child].rest.cell);
            const mode = style_rules.align_of(style, child_style);
            const fills = mode == .stretch and side.size == .auto and
                !side.has_auto_margin() and child_style.aspect == 0;
            const size = if (fills)
                side.stretched(part.length, part.length)
            else
                engine.own_height(tree, child, part.length);
            const free = engine.free_in(node, .vertical, part.length - size - side.margins());
            engine.write_rect(child, .{
                .x = engine.items[child].target,
                .y = part.at + side.margin_before + cross_offset(mode, side, free),
                .width = engine.nodes[child].width,
                .height = size,
            }, fills or side.size != .auto or child_style.aspect > 0);
        }
    }

    fn write_rect(engine: *Engine, index: u32, rect: Rect, definite: bool) void {
        const node = &engine.nodes[index];
        const before = engine.rects[index];
        // Adding zero turns a negative zero into a plain one. `@max` may return either of them, and
        // then the same tree would not always give the same bits.
        const after: Rect = .{
            .x = rect.x + 0.0,
            .y = rect.y + 0.0,
            .width = rect.width + 0.0,
            .height = rect.height + 0.0,
        };
        assert(std.math.isFinite(after.x) and std.math.isFinite(after.y));
        assert(after.width >= 0 and after.height >= 0);
        if (before.width != after.width or before.height != after.height) {
            node.flags.unplaced = true;
        }
        if (node.flags.definite_height != definite) node.flags.unplaced = true;
        node.flags.definite_height = definite;
        if (std.meta.eql(before, after)) return;
        engine.rects[index] = after;
        engine.changed[engine.changed_count] = index;
        engine.changed_count += 1;
    }
};

/// The largest of several numbers after one of them changed. Null when they must all be read.
fn max_after(max: f32, before: f32, after: f32) ?f32 {
    assert(max >= 0);
    if (after >= max) return @min(after, style_rules.extent_max);
    return if (before < max) max else null;
}

fn is_definite(height: style_rules.Length, reference: ?f32) bool {
    return switch (height) {
        .auto => false,
        .points => true,
        .percent => reference != null,
    };
}

/// How far an item moves from the start of its line because of its margins or its alignment.
fn cross_offset(mode: style_rules.Align, side: Side, free: f32) f32 {
    if (!side.has_auto_margin()) return align_offset(mode, free);
    if (free <= 0 or !side.auto_before) return 0;
    return if (side.auto_after) free / 2 else free;
}

fn align_offset(mode: style_rules.Align, free: f32) f32 {
    return switch (mode) {
        .start, .stretch, .baseline => 0,
        .end => free,
        .center => free / 2,
    };
}

/// What the padding leaves of a box that is so wide or so tall.
fn inner_space(style: *const Style, axis: Axis, size: f32) f32 {
    return @max(size - Side.of(style, axis).padding, 0);
}

/// Between two insets, automatic margins center the box or push it to one side. One that does not
/// fit stays at the left, but is still centered from top to bottom: CSS 2, sections 10.3.7 and
/// 10.6.4.
fn auto_margin_before(side: Side, axis: Axis, free: f32) f32 {
    if (!side.auto_before) return 0;
    if (!side.auto_after) return free;
    return if (free < 0 and axis == .horizontal) 0 else free / 2;
}
