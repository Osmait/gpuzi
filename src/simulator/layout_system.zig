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

pub const LayoutSystem = struct {
    pub const name = "layout";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "incremental_equals_rebuild",
        "changed_is_exact",
        "work_follows_change",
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
    /// Marked since the last `compute`.
    marked: [nodes_limit]bool = @splat(false),
    /// Whether every mark since the last `compute` was for nothing.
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
            .scratch = try arena.alloc(u8, 1 << 14),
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
            .set => |set| if (system.is_kept(set.node)) {
                const before = system.packed_style[set.node];
                change(&system.style[set.node], set.field, set.choice);
                system.packed_style[set.node] = .from(&system.style[set.node]);
                system.only_touched = false;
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
        };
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
        system.packed_style[slot] = .from(&system.style[slot]);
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
        if (allowed) |limit| {
            if (engine.visited_count > limit) return error.WorkWithoutReason;
            if (engine.changed_count > 0) return error.ChangedForNothing;
        }
        if (allowed != null) {
            const situation: Situation = if (allowed == 0) .nothing_marked else .marked_for_nothing;
            system.situations.getPtr(situation).* += 1;
        } else if (2 * engine.visited_count < fresh.visited_count and engine.changed_count > 0) {
            system.situations.getPtr(.part_changed).* += 1;
        }
        system.record_shapes();
        system.marked = @splat(false);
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
            var node = marked;
            while (node != none) : (node = system.parent[node]) {
                const style = system.style[node];
                if (style.wrap and style.direction == .column) return null;
                reasons += 1;
            }
        }
        return looks_max * reasons;
    }

    fn record_shapes(system: *LayoutSystem) void {
        const rects = system.engine.rects;
        if (system.came_back) system.situations.getPtr(.subtree_came_back).* += 1;
        system.came_back = false;
        for (0..system.capacity) |index| {
            const node: u32 = @intCast(index);
            if (!system.is_kept(node) or !system.hangs_from(node, root)) continue;
            const style = system.style[node];
            var child = system.first_child[node];
            while (child != none) : (child = system.next_sibling[child]) {
                const next = system.next_sibling[child];
                if (next == none) break;
                const rect = rects[child];
                const other = rects[next];
                if (system.style[child].position == .absolute) continue;
                if (system.style[next].position == .absolute) continue;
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
    }
}
