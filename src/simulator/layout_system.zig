//! Drives `layout.Engine` with a tree that changes at random, and compares it with an engine that
//! has never seen the tree before.
//!
//! The tree frees slots as a careless owner would: the links of a removed node keep their old
//! values, and a node may be marked and removed in the same frame.

const std = @import("std");
const stdx = @import("stdx");
const layout = @import("layout");
const assert = stdx.assert;
const none = layout.none;

const nodes_limit = 16;
/// The root never leaves.
const root = 0;
/// How many times a cheap `compute` may look at each node that it has to look at. One step reads
/// a node at most twice, and there are fewer than six steps.
const looks_max = 12;

const points = [_]f32{ 0, 5, 12, 20, 30.5, 48, 70, 110 };
const percents = [_]f32{ 10, 25, 100.0 / 3.0, 50, 100, 130 };
const factors = [_]f32{ 0, 0.25, 0.5, 1, 2, 3 };
const small = [_]f32{ 0, 1.5, 3, 8 };
const aspects = [_]f32{ 0, 1, 16.0 / 9.0, 0.5, 3 };

pub const LayoutSystem = struct {
    pub const name = "layout";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "incremental_equals_rebuild",
        "changed_is_exact",
        "work_follows_change",
        "grid",
        "reversed_order",
        "aspect_kept",
        "aspect_grows",
        "column_width",
        "cells_apart",
        "aspect_in_row",
        "absolute_in_grid",
    };
    /// Nodes are slots. An event about a slot that does not fit the state does nothing.
    pub const Event = union(enum) {
        insert: struct { parent: u32, position: u32 },
        remove: u32,
        /// The subtree leaves the tree, but somebody keeps it for later.
        detach: u32,
        move: struct { node: u32, parent: u32, position: u32 },
        set: struct { node: u32, field: Field, choice: u32 },
        /// Marked, although nothing changed.
        touch: u32,
        resize: struct { width: u32, height: u32 },
        compute,
    };
    pub const Field = enum {
        direction,
        width,
        height,
        min_width,
        min_height,
        max_width,
        max_height,
        grow,
        shrink,
        basis,
        padding,
        margin,
        margin_auto,
        gap,
        wrap,
        justify_content,
        align_items,
        align_self,
        align_content,
        position,
        inset,
        content_width,
        content_height,
        /// Not in the style: the columns and rows of what is inside, or none.
        grid,
        justify_items,
        column,
        row,
        reverse,
        wrap_reverse,
        row_gap,
        aspect,
        /// Not in the style either: what does not fit in it is cut.
        cuts,
    };
    pub const Options = struct { capacity: u32 };
    pub const Situation = enum {
        tree_full,
        slot_reused,
        subtree_came_back,
        removed_while_marked,
        row_wrapped,
        column_wrapped,
        items_overflowed,
        /// One that is out of the flow and says nothing else took all the room that it had.
        absolute_wrapped,
        /// One in a column that is not stretched had less room than it wanted, and it has margins.
        column_child_wrapped,
        /// Two that follow each other in the tree and go the other way round.
        order_reversed,
        /// A height came from a width.
        height_followed,
        /// What is inside needed more than that.
        height_grew,
        /// A width came from the height of the row where it is, and one did not because it wraps.
        width_from_row,
        width_from_inside,
        /// One out of the flow of a grid, at one end of it, with a margin there.
        absolute_in_corner,
        /// A width came from a height, and the same.
        width_followed,
        width_grew,
        /// An image kept the shape that it was given, and so did a box that cuts what is inside.
        shape_kept,
        /// Something in a row stands on the line of the others.
        letters_met,
        /// Something in a grid takes several columns or rows.
        cells_joined,
        /// Something in a grid went after what was in its way.
        cell_avoided,
        /// One with margins in a row that is as high as what is in it, over another row.
        margins_in_row,
        /// The same for the columns.
        margins_in_column,
        /// Something changed, and most of the tree was left alone.
        part_changed,
        marked_for_nothing,
        nothing_marked,
    };

    const Place = enum { free, kept };

    capacity: u32,
    place: [nodes_limit]Place = @splat(.free),
    used_before: [nodes_limit]bool = @splat(false),
    came_back: bool = false,
    parent: [nodes_limit]u32 = @splat(none),
    first_child: [nodes_limit]u32 = @splat(none),
    next_sibling: [nodes_limit]u32 = @splat(none),
    style: [nodes_limit]layout.Style = @splat(.{}),
    /// The same ones as the engine reads them. The checks look at the others.
    packed_style: [nodes_limit]layout.PackedStyle = @splat(.from(&.{})),
    /// In `templates`, or `none`.
    grid: [nodes_limit]u32 = @splat(none),
    cuts: [nodes_limit]bool = @splat(false),
    /// Marked since the last `compute`.
    marked: [nodes_limit]bool = @splat(false),
    /// Marked because its style changed, while it was out of the flow all the time. Nobody around
    /// has to notice.
    apart: [nodes_limit]bool = @splat(false),
    /// Whether every mark since the last `compute` was for nothing, or of one of those.
    only_touched: bool = true,
    available: layout.Size = .{ .width = 100, .height = 100 },
    engine: layout.Engine,
    /// Memory for the engine that starts from nothing each time.
    scratch: []u8,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .capacity = prng.between(3, nodes_limit) };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !LayoutSystem {
        assert(options.capacity <= nodes_limit);
        var system: LayoutSystem = .{
            .capacity = options.capacity,
            .engine = try .init(arena, options.capacity),
            .scratch = try arena.alloc(u8, 1 << 16),
            .situations = situations,
        };
        system.place[root] = .kept;
        system.mark(root);
        system.only_touched = false;
        return system;
    }

    pub fn random_event(system: *const LayoutSystem, prng: *stdx.Prng) Event {
        // Often right after one change, so that others do not cover for it.
        if (prng.chance(if (system.is_anything_marked()) 35 else 1)) return .compute;
        const node = system.random_node(prng);
        const parent = system.random_node(prng);
        const position = prng.below(4);
        if (prng.chance(25)) {
            if (system.find_detached()) |lost| {
                return .{ .move = .{ .node = lost, .parent = parent, .position = position } };
            }
        }
        // A tree that is nearly empty says little.
        if (system.has_room() and prng.chance(25)) {
            return .{ .insert = .{ .parent = parent, .position = position } };
        }
        return switch (prng.below(100)) {
            0...3 => .{ .insert = .{ .parent = parent, .position = position } },
            4...6 => .{ .remove = node },
            7...8 => .{ .detach = node },
            9...14 => .{ .move = .{ .node = node, .parent = parent, .position = position } },
            15...20 => .{ .touch = node },
            21...25 => .{ .resize = .{
                .width = prng.below(points.len),
                .height = prng.below(points.len),
            } },
            else => .{ .set = .{
                .node = node,
                .field = prng_enum(Field, prng),
                .choice = prng.below(32),
            } },
        };
    }

    /// Mostly one of the tree, sometimes any slot.
    fn random_node(system: *const LayoutSystem, prng: *stdx.Prng) u32 {
        var node = prng.below(system.capacity);
        for (0..8) |_| {
            if (system.is_kept(node) and system.hangs_from(node, root)) break;
            node = prng.below(system.capacity);
        }
        return node;
    }

    fn is_anything_marked(system: *const LayoutSystem) bool {
        return std.mem.indexOfScalar(bool, &system.marked, true) != null;
    }

    fn has_room(system: *const LayoutSystem) bool {
        return std.mem.indexOfScalar(Place, system.place[0..system.capacity], .free) != null;
    }

    fn find_detached(system: *const LayoutSystem) ?u32 {
        for (1..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (system.is_kept(node) and system.parent[node] == none) return node;
        }
        return null;
    }

    fn prng_enum(comptime Enum: type, prng: *stdx.Prng) Enum {
        const values = std.enums.values(Enum);
        return values[prng.below(values.len)];
    }

    pub fn simpler(event: Event) ?Event {
        switch (event) {
            .set => |set| {
                if (set.choice == 0) return null;
                return .{ .set = .{
                    .node = set.node,
                    .field = set.field,
                    .choice = set.choice / 2,
                } };
            },
            .insert => |insert| {
                if (insert.position == 0) return null;
                return .{ .insert = .{ .parent = insert.parent, .position = insert.position / 2 } };
            },
            .remove, .detach, .move, .touch, .resize, .compute => return null,
        }
    }

    /// Returns a value that describes what was observed, for comparing runs.
    pub fn apply(system: *LayoutSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .insert => |insert| system.apply_insert(insert.parent, insert.position),
            .remove => |node| system.apply_remove(node),
            .detach => |node| if (system.is_kept(node) and node != root) {
                system.unlink(node);
                system.parent[node] = none;
            },
            .move => |move| system.apply_move(move.node, move.parent, move.position),
            .set => |set| if (!system.is_kept(set.node)) {} else if (set.field == .grid) {
                // Most of the choices are a grid: half of the fields say nothing without one.
                const template = set.choice % @as(u32, templates.len);
                system.grid[set.node] = if (set.choice == 0) none else template;
                system.only_touched = false;
                system.mark(set.node);
            } else {
                const before = system.packed_style[set.node];
                const was_absolute = system.style[set.node].position == .absolute;
                if (set.field == .cuts) {
                    system.cuts[set.node] = set.choice % 3 == 1;
                } else change(&system.style[set.node], set.field, set.choice);
                system.packed_style[set.node] = system.packed_of(set.node);
                if (was_absolute and system.style[set.node].position == .absolute) {
                    system.apart[set.node] = true;
                } else system.only_touched = false;
                system.marked[set.node] = true;
                system.engine.mark_style(system.links(), set.node, &before);
            },
            .touch => |node| if (system.is_kept(node)) system.mark(node),
            .resize => |size| {
                system.available = .{
                    .width = 2 * points[size.width % points.len],
                    .height = 2 * points[size.height % points.len],
                };
                system.only_touched = false;
            },
            .compute => return system.apply_compute(),
        }
        return 0;
    }

    fn is_kept(system: *const LayoutSystem, node: u32) bool {
        return node < system.capacity and system.place[node] == .kept;
    }

    fn links(system: *const LayoutSystem) layout.Tree {
        const count = system.capacity;
        return .{
            .parent = system.parent[0..count],
            .first_child = system.first_child[0..count],
            .next_sibling = system.next_sibling[0..count],
            .style = system.packed_style[0..count],
            .grids = .{ .slots = system.grid[0..count], .all = &templates },
            .leaves = .{
                .context = system,
                .widths = &widths_of,
                .height = &height_of,
                .baseline = &baseline_of,
            },
        };
    }

    fn packed_of(system: *const LayoutSystem, node: u32) layout.PackedStyle {
        const kept: layout.PackedStyle = .from(&system.style[node]);
        return kept.cutting(system.cuts[node]);
    }

    /// The others have a size of their own, as an image.
    fn is_text(node: u32) bool {
        return node % 3 != 0;
    }

    fn widths_of(context: *const anyopaque, node: u32) ?layout.Range {
        const system: *const LayoutSystem = @ptrCast(@alignCast(context));
        const width = system.style[node].content.width;
        return if (is_text(node)) .{ .min = width, .max = width } else null;
    }

    fn height_of(context: *const anyopaque, node: u32, _: f32) ?f32 {
        const system: *const LayoutSystem = @ptrCast(@alignCast(context));
        return if (is_text(node)) system.style[node].content.height else null;
    }

    /// The letters stand somewhere above the bottom.
    fn baseline_of(context: *const anyopaque, node: u32, _: f32) ?f32 {
        const system: *const LayoutSystem = @ptrCast(@alignCast(context));
        return if (is_text(node)) 0.75 * system.style[node].content.height else null;
    }

    fn mark(system: *LayoutSystem, node: u32) void {
        system.marked[node] = true;
        system.engine.mark(system.links(), node);
    }

    fn apply_insert(system: *LayoutSystem, parent: u32, position: u32) void {
        if (!system.is_kept(parent)) return;
        const node = for (0..system.capacity) |index| {
            if (system.place[index] == .free) break index;
        } else {
            system.situations.getPtr(.tree_full).* += 1;
            return;
        };
        const slot: u32 = @intCast(node);
        if (system.used_before[slot]) system.situations.getPtr(.slot_reused).* += 1;
        system.place[slot] = .kept;
        system.used_before[slot] = true;
        system.first_child[slot] = none;
        system.style[slot] = .{ .content = .{ .width = 10, .height = 10 } };
        system.cuts[slot] = false;
        system.packed_style[slot] = system.packed_of(slot);
        system.grid[slot] = none;
        system.engine.reset(slot);
        system.link(slot, parent, position);
    }

    fn link(system: *LayoutSystem, node: u32, parent: u32, position: u32) void {
        assert(system.is_kept(parent));
        assert(node != parent);
        var before: u32 = none;
        var after = system.first_child[parent];
        for (0..position) |_| {
            if (after == none) break;
            before = after;
            after = system.next_sibling[after];
        }
        system.parent[node] = parent;
        system.next_sibling[node] = after;
        if (before == none) {
            system.first_child[parent] = node;
        } else {
            system.next_sibling[before] = node;
        }
        system.only_touched = false;
        system.mark(parent);
    }

    fn unlink(system: *LayoutSystem, node: u32) void {
        const parent = system.parent[node];
        if (parent == none) return;
        const after = system.next_sibling[node];
        if (system.first_child[parent] == node) {
            system.first_child[parent] = after;
        } else {
            var before = system.first_child[parent];
            while (system.next_sibling[before] != node) before = system.next_sibling[before];
            system.next_sibling[before] = after;
        }
        system.only_touched = false;
        system.mark(parent);
    }

    fn apply_remove(system: *LayoutSystem, node: u32) void {
        if (!system.is_kept(node) or node == root) return;
        system.unlink(node);
        for (0..system.capacity) |index| {
            const other: u32 = @intCast(index);
            if (!system.is_kept(other) or !system.hangs_from(other, node)) continue;
            if (system.marked[other]) system.situations.getPtr(.removed_while_marked).* += 1;
            system.place[other] = .free;
        }
    }

    fn apply_move(system: *LayoutSystem, node: u32, parent: u32, position: u32) void {
        if (!system.is_kept(node) or !system.is_kept(parent) or node == root) return;
        if (system.hangs_from(parent, node)) return;
        if (system.parent[node] == none) system.came_back = true;
        system.unlink(node);
        system.link(node, parent, position);
    }

    fn hangs_from(system: *const LayoutSystem, start: u32, ancestor: u32) bool {
        var node = start;
        while (node != none) : (node = system.parent[node]) {
            if (node == ancestor) return true;
        }
        return false;
    }

    fn apply_compute(system: *LayoutSystem) !u64 {
        const tree = system.links();
        const engine = &system.engine;
        var before: [nodes_limit]layout.Rect = undefined;
        @memcpy(before[0..system.capacity], engine.rects);
        const allowed = system.work_allowed();
        const is_any_apart = std.mem.findScalar(bool, &system.apart, true) != null;
        engine.compute(tree, root, system.available);

        try system.check_changed(before[0..system.capacity]);
        var buffer: std.heap.FixedBufferAllocator = .init(system.scratch);
        var fresh: layout.Engine = try .init(buffer.allocator(), system.capacity);
        fresh.compute(tree, root, system.available);
        var digest: u64 = 0;
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            const expected = std.mem.asBytes(&fresh.rects[node]);
            const found = std.mem.asBytes(&engine.rects[node]);
            if (!std.mem.eql(u8, expected, found)) return error.IncrementalDiffers;
            digest = std.hash.Wyhash.hash(digest, found);
        }
        try system.check_cells();
        try system.check_lines();
        try system.check_absolutes();
        try system.check_columns();
        try system.check_rows();
        try system.check_corners();
        if (allowed) |limit| {
            if (engine.visited_count > limit) return error.WorkWithoutReason;
            if (engine.changed_count > 0 and !is_any_apart) return error.ChangedForNothing;
        }
        if (allowed != null and !is_any_apart) {
            const situation: Situation = if (allowed == 0) .nothing_marked else .marked_for_nothing;
            system.situations.getPtr(situation).* += 1;
        } else if (2 * engine.visited_count < fresh.visited_count and engine.changed_count > 0) {
            system.situations.getPtr(.part_changed).* += 1;
        }
        system.record_shapes();
        system.marked = @splat(false);
        system.apart = @splat(false);
        system.only_touched = true;
        return digest;
    }

    /// The list has each node that changed, once, and no other.
    fn check_changed(system: *const LayoutSystem, before: []const layout.Rect) !void {
        const engine = &system.engine;
        var listed: [nodes_limit]bool = @splat(false);
        if (engine.changed_count > system.capacity) return error.ChangedIsWrong;
        for (engine.changed[0..engine.changed_count]) |node| {
            if (listed[node]) return error.ChangedIsWrong;
            listed[node] = true;
        }
        for (before, engine.rects, 0..) |old, new, node| {
            const same = std.mem.eql(u8, std.mem.asBytes(&old), std.mem.asBytes(&new));
            if (same == listed[node]) return error.ChangedIsWrong;
        }
    }

    /// What starts in the same column starts at the same place, and what starts after another one
    /// ends is not before it. The same for the rows.
    fn check_cells(system: *LayoutSystem) !void {
        const rects = system.engine.rects;
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            if (system.grid[node] == none) continue;
            var cells: Cells = .{};
            cells.place(system, node);
            system.situations.getPtr(.cells_joined).* += @intFromBool(cells.has_joined);
            system.situations.getPtr(.cell_avoided).* += @intFromBool(cells.has_avoided);
            const items = cells.items[0..cells.count];
            try system.check_apart(node, items);
            const style = system.style[node];
            for (items) |one| for (items) |other| {
                const first = system.style[one.node];
                const second = system.style[other.node];
                if (is_at_start(style.justify_items, first.margin_auto.left) and
                    is_at_start(style.justify_items, second.margin_auto.left))
                {
                    try check_order(
                        .{ .first = one.column, .end = one.column + one.columns },
                        .{ .first = other.column, .end = other.column + other.columns },
                        rects[one.node].x - first.margin.left,
                        rects[other.node].x - second.margin.left,
                    );
                }
                const mode = first.align_self orelse style.align_items;
                const other_mode = second.align_self orelse style.align_items;
                if (is_at_start(mode, first.margin_auto.top) and
                    is_at_start(other_mode, second.margin_auto.top))
                {
                    try check_order(
                        .{ .first = one.row, .end = one.row + one.rows },
                        .{ .first = other.row, .end = other.row + other.rows },
                        rects[one.node].y - first.margin.top,
                        rects[other.node].y - second.margin.top,
                    );
                }
            };
        }
    }

    /// With its margins, what is in rows as high as what is in them ends before what is in the rows
    /// that follow. The same for the columns.
    fn check_apart(system: *LayoutSystem, node: u32, items: []const Cells.Item) !void {
        const rects = system.engine.rects;
        for (items) |one| for (items) |other| {
            const first = system.style[one.node];
            const second = system.style[other.node];
            const upper = rects[one.node];
            const lower = rects[other.node];
            const is_over = one.row + one.rows <= other.row;
            if (is_over and system.fits_rows(node, one) and system.fits_rows(node, other)) {
                const after = if (first.margin_auto.bottom) 0 else first.margin.bottom;
                const before = if (second.margin_auto.top) 0 else second.margin.top;
                if (upper.y + upper.height + after > lower.y - before + 0.01) {
                    return error.CellsOverlap;
                }
                system.situations.getPtr(.margins_in_row).* += @intFromBool(after + before != 0);
            }
            const is_left = one.column + one.columns <= other.column;
            if (is_left and system.fits_columns(node, one) and system.fits_columns(node, other)) {
                const after = if (first.margin_auto.right) 0 else first.margin.right;
                const before = if (second.margin_auto.left) 0 else second.margin.left;
                if (upper.x + upper.width + after > lower.x - before + 0.01) {
                    return error.CellsOverlap;
                }
                system.situations.getPtr(.margins_in_column).* += @intFromBool(after + before != 0);
            }
        };
    }

    /// Whether nothing says that it may be higher than its row, or that its row may be lower.
    fn fits_rows(system: *const LayoutSystem, grid: u32, item: Cells.Item) bool {
        const style = &system.style[item.node];
        const mode = style.align_self orelse system.style[grid].align_items;
        if (item.rows != 1 or mode == .baseline or style.aspect != 0) return false;
        if (system.cuts[item.node] or style.height == .percent) return false;
        if (style.min_height != .auto or style.max_height != .auto) return false;
        return templates[system.grid[grid]].track(.vertical, item.row) == .auto;
    }

    fn fits_columns(system: *const LayoutSystem, grid: u32, item: Cells.Item) bool {
        const style = &system.style[item.node];
        if (item.columns != 1 or style.aspect != 0) return false;
        if (system.cuts[item.node] or style.width == .percent) return false;
        if (style.min_width != .auto or style.max_width != .auto) return false;
        return templates[system.grid[grid]].track(.horizontal, item.column) == .auto;
    }

    /// In a line, each item is after the one before it in the tree, or before it when the line goes
    /// the other way. And what follows its other side does.
    fn check_lines(system: *LayoutSystem) !void {
        const rects = system.engine.rects;
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            if (system.grid[node] != none) continue;
            const style = &system.style[node];
            var before: u32 = none;
            var child = system.first_child[node];
            while (child != none) : (child = system.next_sibling[child]) {
                const item = &system.style[child];
                if (item.position == .absolute) continue;
                const mode = item.align_self orelse style.align_items;
                // One that stretches is as tall as its line, as in CSS.
                const fills = mode == .stretch and !item.margin_auto.top and
                    !item.margin_auto.bottom;
                if (style.direction == .row and !fills) try system.check_height(child);
                if (style.direction == .column and !style.wrap and mode != .stretch) {
                    try system.check_width(child);
                }
                const meets = style.direction == .row and mode == .baseline;
                system.situations.getPtr(.letters_met).* += @intFromBool(meets);
                // One that goes out of its place may pass over the others.
                const stays = item.margin.left >= 0 and !style.wrap;
                if (stays and before != none) {
                    const pair: [2]layout.Rect = if (style.reverse)
                        .{ rects[child], rects[before] }
                    else
                        .{ rects[before], rects[child] };
                    const end, const start = if (style.direction == .row)
                        .{ pair[0].x + pair[0].width, pair[1].x }
                    else
                        .{ pair[0].y + pair[0].height, pair[1].y };
                    if (end > start + 0.01) return error.WrongOrder;
                    system.situations.getPtr(.order_reversed).* += @intFromBool(style.reverse);
                }
                before = if (stays) child else none;
            }
        }
    }

    /// What is out of the flow and says neither where nor how wide stays inside of its parent, or
    /// is as narrow as it can be.
    fn check_absolutes(system: *LayoutSystem) !void {
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            const parent = system.parent[node];
            if (parent == none or system.grid[parent] != none) continue;
            const style = &system.style[node];
            if (style.position != .absolute or style.width != .auto) continue;
            if (style.inset.left != .auto or style.inset.right != .auto) continue;
            if (style.min_width != .auto or style.aspect != 0) continue;
            const rect = system.engine.rects[node];
            const range = system.engine.nodes[node].range;
            const least = range.min + style.padding.left + style.padding.right;
            if (rect.width <= least + 0.01) continue;
            // An automatic margin takes nothing without insets.
            const autos = style.margin_auto;
            const start = rect.x - if (autos.left) 0 else style.margin.left;
            const end = rect.x + rect.width + if (autos.right) 0 else style.margin.right;
            // The root is as wide as the window says, also when its padding is wider.
            const outer = system.style[parent].padding;
            const whole = @max(system.engine.rects[parent].width, outer.left + outer.right);
            if (start < -0.01 or end > whole + 0.01) return error.LeavesItsParent;
            const most = range.max + style.padding.left + style.padding.right;
            if (style.max_width != .auto or rect.width >= most - 0.01) continue;
            system.situations.getPtr(.absolute_wrapped).* += 1;
        }
    }

    /// What is not stretched in a column, and says nothing of its width, is as wide as it wants,
    /// or as the room that its margins leave when that is less. Never less than it can be.
    fn check_columns(system: *LayoutSystem) !void {
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            const parent = system.parent[node];
            if (parent == none or system.grid[parent] != none) continue;
            const outer = &system.style[parent];
            const style = &system.style[node];
            if (outer.direction != .column or outer.wrap or style.position == .absolute) continue;
            if (style.width != .auto or style.aspect != 0) continue;
            if (style.min_width != .auto or style.max_width != .auto) continue;
            const mode = style.align_self orelse outer.align_items;
            const autos = style.margin_auto;
            if (mode == .stretch and !autos.left and !autos.right) continue;
            const range = system.engine.nodes[node].range;
            const padding = style.padding.left + style.padding.right;
            const edges = outer.padding.left + outer.padding.right;
            const inside = @max(system.engine.rects[parent].width - edges, 0);
            // An automatic margin takes nothing from what is inside of it.
            const before = if (autos.left) 0 else style.margin.left;
            const margins = before + if (autos.right) 0 else style.margin.right;
            const least = range.min + padding;
            const expected = @min(range.max + padding, @max(least, inside - margins));
            const width = system.engine.rects[node].width;
            if (@abs(width - expected) > 0.01) return error.WrongWidth;
            const is_short = margins != 0 and width < range.max + padding - 0.01;
            system.situations.getPtr(.column_child_wrapped).* += @intFromBool(is_short);
        }
    }

    /// What has an `aspect` and says nothing more follows the height of its row, when that says one
    /// and has only one line. With several lines nobody knows the height of each one yet, so it is
    /// as wide as it wants.
    fn check_rows(system: *LayoutSystem) !void {
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            const parent = system.parent[node];
            if (parent == none or system.grid[parent] != none) continue;
            const outer = &system.style[parent];
            const style = &system.style[node];
            if (outer.direction != .row or outer.height != .points) continue;
            if (outer.min_height != .auto or outer.max_height != .auto) continue;
            if (style.position == .absolute or style.aspect == 0 or style.grow != 0) continue;
            if (style.width != .auto or style.height != .auto or style.basis != .auto) continue;
            if (style.min_width != .auto or style.max_width != .auto) continue;
            if (style.min_height != .auto or style.max_height != .auto) continue;
            const padding = style.padding.left + style.padding.right;
            const range = system.engine.nodes[node].range;
            const rect = system.engine.rects[node];
            if (outer.wrap) {
                if (rect.width > range.max + padding + 0.01) return error.WrongAspect;
                system.situations.getPtr(.width_from_inside).* += 1;
                continue;
            }
            const mode = style.align_self orelse outer.align_items;
            if (mode != .stretch or style.margin_auto.top or style.margin_auto.bottom) continue;
            // It may be another one than it says, when what is around stretches or shrinks it.
            const said = outer.height.points;
            if (@abs(system.engine.rects[parent].height - said) > 0.001) continue;
            const followed = @max(rect.height * style.aspect, padding);
            const inside = if (system.inside_counts(node)) range.min + padding else 0;
            const expected = @max(followed, inside);
            if (rect.width > expected + 0.05) return error.WrongAspect;
            // With no room for it, one that cuts what is inside gives way.
            const gives_way = system.cuts[node] and style.shrink != 0;
            if (!gives_way and rect.width < expected - 0.05) return error.WrongAspect;
            system.situations.getPtr(.width_from_row).* += 1;
        }
    }

    /// What is out of the flow of a grid and says no place is at one end of it, or in the middle,
    /// with the margin of that end between them.
    fn check_corners(system: *LayoutSystem) !void {
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            const parent = system.parent[node];
            if (parent == none or system.grid[parent] == none) continue;
            const outer = &system.style[parent];
            const style = &system.style[node];
            if (style.position != .absolute) continue;
            const rect = system.engine.rects[node];
            const autos = style.margin_auto;
            if (style.inset.left == .auto and style.inset.right == .auto and
                (outer.justify_items == .start or outer.justify_items == .stretch))
            {
                const margin = if (autos.left) 0 else style.margin.left;
                if (@abs(rect.x - margin) > 0.01) return error.WrongCorner;
                system.situations.getPtr(.absolute_in_corner).* += @intFromBool(margin != 0);
            }
            const mode = style.align_self orelse outer.align_items;
            if (style.inset.top == .auto and style.inset.bottom == .auto and
                (mode == .start or mode == .stretch))
            {
                const margin = if (autos.top) 0 else style.margin.top;
                if (@abs(rect.y - margin) > 0.01) return error.WrongCorner;
                system.situations.getPtr(.absolute_in_corner).* += @intFromBool(margin != 0);
            }
        }
    }

    /// The height that follows a width is what `aspect` says, or what the inside needs when that is
    /// more and nothing says that it does not count.
    fn check_height(system: *LayoutSystem, node: u32) !void {
        const style = &system.style[node];
        if (style.aspect == 0 or style.width == .auto or style.height != .auto) return;
        if (style.min_height != .auto or style.max_height != .auto) return;
        const rect = system.engine.rects[node];
        const least = style.padding.top + style.padding.bottom;
        const followed = @max(rect.width / style.aspect, least);
        const counts = system.inside_counts(node);
        var alone = style.*;
        alone.aspect = 0;
        alone.width = .{ .points = rect.width };
        alone.min_width = alone.width;
        alone.max_width = alone.width;
        const inside = if (counts) (try system.laid_out(node, &alone)).height else 0;
        if (@abs(rect.height - @max(followed, inside)) > 0.01) return error.WrongAspect;
        system.note_shape(node, .height_followed, .height_grew, inside > followed + 0.01);
    }

    /// The same for a width that follows a height in points.
    fn check_width(system: *LayoutSystem, node: u32) !void {
        const style = &system.style[node];
        if (style.aspect == 0 or style.width != .auto or style.height != .points) return;
        if (style.min_width != .auto or style.max_width != .auto) return;
        if (style.min_height != .auto or style.max_height != .auto) return;
        const rect = system.engine.rects[node];
        const height = @max(style.height.points, style.padding.top + style.padding.bottom);
        const least = style.padding.left + style.padding.right;
        const followed = @max(height * style.aspect, least);
        const counts = system.inside_counts(node);
        var alone = style.*;
        alone.aspect = 0;
        // There is no room at all, so it is as narrow as it can be. One in the flow would make a
        // parent wider that takes its width from what is inside.
        alone.position = .absolute;
        alone.inset = .{};
        alone.margin_auto = .{};
        alone.margin.left = 1e6;
        const inside = if (counts) (try system.laid_out(node, &alone)).width else 0;
        if (@abs(rect.width - @max(followed, inside)) > 0.01) return error.WrongAspect;
        system.note_shape(node, .width_followed, .width_grew, inside > followed + 0.01);
    }

    /// Whether it has boxes, a grid or a text inside, and does not cut them.
    fn inside_counts(system: *const LayoutSystem, node: u32) bool {
        if (system.cuts[node]) return false;
        return system.first_child[node] != none or system.grid[node] != none or is_text(node);
    }

    fn note_shape(
        system: *LayoutSystem,
        node: u32,
        followed: Situation,
        grew: Situation,
        has_grown: bool,
    ) void {
        system.situations.getPtr(if (has_grown) grew else followed).* += 1;
        const is_kept_so = !system.inside_counts(node);
        system.situations.getPtr(.shape_kept).* += @intFromBool(is_kept_so);
    }

    /// Where a new engine puts a box when it has another style.
    fn laid_out(system: *LayoutSystem, node: u32, style: *const layout.Style) !layout.Rect {
        const kept = system.packed_style[node];
        defer system.packed_style[node] = kept;
        system.packed_style[node] = .from(style);
        var buffer: std.heap.FixedBufferAllocator = .init(system.scratch);
        var engine: layout.Engine = try .init(buffer.allocator(), system.capacity);
        engine.compute(system.links(), root, system.available);
        return engine.rects[node];
    }

    /// When nothing really changed, the work that the marks justify: each marked node, its
    /// children and its ancestors. Null when something changed. A column that wraps looks at all
    /// its children whenever something below it is marked, so it has no such limit.
    fn work_allowed(system: *const LayoutSystem) ?u32 {
        if (!system.only_touched) return null;
        var reasons: u32 = 0;
        for (0..system.capacity) |index| {
            const marked: u32 = @intCast(index);
            if (!system.marked[marked]) continue;
            var child = system.first_child[marked];
            while (child != none) : (child = system.next_sibling[child]) reasons += 1;
            if (!system.hangs_from(marked, root)) continue;
            // It may have another size, and then all that is inside.
            if (system.apart[marked]) reasons += system.count_inside(marked);
            var node = marked;
            while (node != none) : (node = system.parent[node]) {
                const style = system.style[node];
                const is_grid = system.grid[node] != none;
                if (!is_grid and style.wrap and style.direction == .column) return null;
                reasons += 1;
                // The letters of one item say where all the others stand.
                if (system.meets_letters(node)) reasons += system.count_inside(node);
            }
        }
        return looks_max * reasons;
    }

    fn meets_letters(system: *const LayoutSystem, node: u32) bool {
        if (system.style[node].align_items == .baseline) return true;
        var child = system.first_child[node];
        while (child != none) : (child = system.next_sibling[child]) {
            if (system.style[child].align_self == .baseline) return true;
        }
        return false;
    }

    fn wraps_upwards(system: *const LayoutSystem, node: u32) bool {
        const style = &system.style[node];
        return system.grid[node] == none and style.wrap and style.reverse and
            style.direction == .column;
    }

    fn count_inside(system: *const LayoutSystem, start: u32) u32 {
        var count: u32 = 0;
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, start)) continue;
            count += 1;
            const parent = system.parent[node];
            // Whoever asks where its letters are looks for the item at the top among all of them.
            if (parent != none and system.wraps_upwards(parent)) count += 1;
        }
        return count;
    }

    fn record_shapes(system: *LayoutSystem) void {
        const rects = system.engine.rects;
        if (system.came_back) system.situations.getPtr(.subtree_came_back).* += 1;
        system.came_back = false;
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            // What is in a grid says it in `check_cells`.
            if (system.grid[node] != none) continue;
            const style = system.style[node];
            var child = system.first_child[node];
            while (child != none) : (child = system.next_sibling[child]) {
                const next = system.next_sibling[child];
                if (next == none) break;
                const rect = rects[child];
                const other = rects[next];
                if (system.style[child].position == .absolute) continue;
                if (system.style[next].position == .absolute) continue;
                if (style.reverse) continue;
                if (style.wrap and style.direction == .row and other.x + other.width <= rect.x) {
                    system.situations.getPtr(.row_wrapped).* += 1;
                }
                if (style.wrap and style.direction == .column and
                    other.y + other.height <= rect.y and other.x > rect.x)
                {
                    system.situations.getPtr(.column_wrapped).* += 1;
                }
                if (!style.wrap and style.direction == .row and
                    other.x + other.width > rects[node].width)
                {
                    system.situations.getPtr(.items_overflowed).* += 1;
                }
            }
        }
    }
};

const templates = [_]layout.Grid{
    .from(.{}),
    .from(.{ .columns = &.{ .{ .share = 1 }, .{ .share = 2 } } }),
    .from(.{ .columns = &.{ .auto, .{ .points = 30.5 }, .{ .share = 0.25 } } }),
    .from(.{ .columns = &.{ .auto, .auto }, .rows = &.{ .{ .points = 12 }, .{ .share = 1 } } }),
    .from(.{ .rows = &.{ .auto, .{ .share = 0.5 } }, .other_rows = .{ .points = 20 } }),
    .from(.{ .columns = &.{ .{ .points = 0 }, .{ .share = 3 }, .auto, .auto } }),
    .from(.{ .columns = &.{.auto}, .other_rows = .{ .share = 1 } }),
    // Nothing in there says how wide the columns are.
    .from(.{ .columns = &.{ .{ .points = 20 }, .{ .points = 7.5 }, .{ .points = 40 } } }),
};

fn is_at_start(mode: layout.Align, has_auto_margin: bool) bool {
    return (mode == .start or mode == .stretch) and !has_auto_margin;
}

const Lanes = struct { first: u32, end: u32 };

fn check_order(one: Lanes, other: Lanes, one_at: f32, other_at: f32) !void {
    // Sums of many sizes do not end in the same last bits.
    const slack = 0.01;
    if (one.first == other.first and @abs(one_at - other_at) > slack) return error.WrongCell;
    if (one.end <= other.first and one_at > other_at + slack) return error.WrongCell;
}

/// Where each item of a grid should be, found by trying one cell after another.
const Cells = struct {
    const columns_max = 16;
    const rows_max = 512;
    const Item = struct { node: u32, column: u32, columns: u32, row: u32, rows: u32 };

    taken: [rows_max][columns_max]bool = @splat(@splat(false)),
    items: [nodes_limit]Item = undefined,
    count: u32 = 0,
    columns: u32 = 1,
    has_joined: bool = false,
    has_avoided: bool = false,

    fn place(cells: *Cells, system: *const LayoutSystem, node: u32) void {
        cells.columns = @max(1, templates[system.grid[node]].columns_count);
        var child = system.first_child[node];
        while (child != none) : (child = system.next_sibling[child]) {
            const style = &system.style[child];
            if (style.position == .absolute) continue;
            const item: Item = .{
                .node = child,
                .column = style.column.at orelse 0,
                .columns = style.column.span,
                .row = style.row.at orelse 0,
                .rows = style.row.span,
            };
            cells.items[cells.count] = item;
            cells.count += 1;
            cells.columns = @max(cells.columns, item.column + item.columns);
            cells.has_joined = cells.has_joined or item.columns > 1 or item.rows > 1;
        }
        const items = cells.items[0..cells.count];
        for (items) |*item| {
            const style = &system.style[item.node];
            if (style.row.at != null and style.column.at != null) cells.take(item);
        }
        var ends: [columns_max]u32 = @splat(0);
        for (items) |*item| {
            const style = &system.style[item.node];
            if (style.row.at == null or style.column.at != null) continue;
            item.column = ends[item.row];
            while (!cells.is_free(item)) item.column += 1;
            ends[item.row] = item.column + item.columns;
            cells.columns = @max(cells.columns, item.column + item.columns);
            cells.take(item);
        }
        // Counts cells from the first one, row after row.
        var at: u32 = 0;
        for (items) |*item| {
            const style = &system.style[item.node];
            if (style.row.at != null) continue;
            const first = at;
            while (true) : (at += 1) {
                item.row = at / cells.columns;
                const column = at % cells.columns;
                if (style.column.at) |wanted| if (wanted != column) continue;
                item.column = column;
                if (column + item.columns <= cells.columns and cells.is_free(item)) break;
            }
            cells.has_avoided = cells.has_avoided or (style.column.at == null and at > first + 1);
            cells.take(item);
        }
    }

    fn is_free(cells: *const Cells, item: *const Item) bool {
        for (cells.taken[item.row..][0..item.rows]) |*row| {
            for (row[item.column..][0..item.columns]) |is_taken| if (is_taken) return false;
        }
        return true;
    }

    fn take(cells: *Cells, item: *const Item) void {
        for (cells.taken[item.row..][0..item.rows]) |*row| {
            @memset(row[item.column..][0..item.columns], true);
        }
    }
};

/// Choice zero is always the default.
fn cells_of(choice: u32) layout.Cells {
    return .{
        .at = if (choice % 3 == 0) null else @intCast(choice / 3 % 4),
        .span = @intCast(1 + choice / 4 % 3),
    };
}

/// Choice zero is always the default.
fn length_of(choice: u32) layout.Length {
    if (choice == 0) return .auto;
    if (choice % 3 == 0) return .{ .percent = percents[choice / 3 % percents.len] };
    return .{ .points = points[choice % points.len] };
}

fn sides_of(choice: u32) layout.Sides {
    return .{
        .left = choice & 1 != 0,
        .top = choice & 2 != 0,
        .right = choice & 4 != 0,
        .bottom = choice & 8 != 0,
    };
}

fn edges_of(choice: u32) layout.Edges {
    return .{
        .left = small[choice % small.len],
        .top = small[choice / 2 % small.len],
        .right = small[choice / 3 % small.len],
        .bottom = small[choice / 4 % small.len],
    };
}

fn inset_of(choice: u32) layout.Insets {
    const sides = sides_of(choice);
    const distance: layout.Length = if (choice >= 16) .{ .percent = 10 } else .{ .points = -4 };
    return .{
        .left = if (sides.left) distance else .auto,
        .top = if (sides.top) .{ .points = 6 } else .auto,
        .right = if (sides.right) distance else .auto,
        .bottom = if (sides.bottom) .{ .points = 9 } else .auto,
    };
}

fn enum_of(comptime Enum: type, choice: u32) Enum {
    const values = std.enums.values(Enum);
    return values[choice % values.len];
}

fn change(style: *layout.Style, field: LayoutSystem.Field, choice: u32) void {
    switch (field) {
        .direction => style.direction = if (choice % 2 == 0) .column else .row,
        .width => style.width = length_of(choice),
        .height => style.height = length_of(choice),
        .min_width => style.min_width = length_of(choice),
        .min_height => style.min_height = length_of(choice),
        .max_width => style.max_width = length_of(choice),
        .max_height => style.max_height = length_of(choice),
        .grow => style.grow = factors[choice % factors.len],
        .shrink => style.shrink = factors[choice % factors.len],
        .basis => style.basis = length_of(choice),
        .padding => style.padding = edges_of(choice),
        .margin => {
            style.margin = edges_of(choice);
            if (choice % 5 == 4) style.margin.left = -3;
        },
        .margin_auto => style.margin_auto = sides_of(choice),
        .gap => style.gap = small[choice % small.len],
        .wrap => style.wrap = choice % 2 != 0,
        .justify_content => style.justify_content = enum_of(layout.Justify, choice),
        .align_items => style.align_items = enum_of(layout.Align, choice),
        .align_self => style.align_self = if (choice % 5 == 0)
            null
        else
            enum_of(layout.Align, choice),
        .align_content => style.align_content = enum_of(layout.AlignContent, choice),
        .position => style.position = if (choice % 4 == 3) .absolute else .flow,
        .inset => style.inset = inset_of(choice),
        .content_width => style.content.width = points[choice % points.len],
        .content_height => style.content.height = points[choice % points.len],
        .grid => unreachable,
        .justify_items => style.justify_items = enum_of(layout.Align, choice),
        .column => style.column = cells_of(choice),
        .row => style.row = cells_of(choice),
        .reverse => style.reverse = choice % 2 != 0,
        .wrap_reverse => style.wrap_reverse = choice % 2 != 0,
        .row_gap => style.row_gap = if (choice == 0) null else small[choice % small.len],
        .aspect => style.aspect = aspects[choice % aspects.len],
        .cuts => unreachable,
    }
}
