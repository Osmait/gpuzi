//! The retained tree under test.
//!
//! A frame is `prepare` and `validate`, which can fail and change nothing visible, then `commit`,
//! which returns void: everything it needs was counted first. Nodes keep a stable slot and are
//! linked by index; primitives live in blocks owned by one view, in that view's coordinates.

const std = @import("std");
const stdx = @import("stdx.zig");
const Model = @import("model.zig").Model;
const Row = @import("model.zig").Row;
const assert = stdx.assert;
const none = stdx.none;

const depth_max = 4;
const nodes_per_row_max = 8;
const glyphs_per_row_max = 40;
pub const primitives_per_block = 16;
const line_height = 16;
pub const row_height = 24;
const gap = 4;

pub const Error = error{ NodesExhausted, BlocksExhausted, FrameArenaExhausted, AtlasExhausted };

pub const Limits = struct {
    entities: u32,
    nodes: u32,
    blocks: u32,
    /// Described nodes in one frame.
    descriptions: u32,
    glyphs_atlas: u32,
};

const Kind = enum(u8) { row, stack, quad, text };

const Node = struct {
    kind: Kind,
    /// Only row nodes have one.
    entity: u32,
    parent: u32,
    first_child: u32,
    next: u32,
    previous: u32,
    color: u32,
    text_width: i32,
    primitive_count: u32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
};

pub const Primitive = extern struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    color: u32,
    glyph: u32,
};

const Description = struct {
    kind: Kind,
    depth: u8,
    color: u32,
    text_width: i32,
    /// Range in `Frame.glyphs`; quads have one primitive and no glyphs.
    glyph_first: u32,
    primitive_count: u32,
};

const DescribedView = struct { entity: u32, first: u32, count: u32, primitive_count: u32 };

const Frame = struct {
    descriptions: std.ArrayList(Description),
    glyphs: std.ArrayList(u8),
    views: std.ArrayList(DescribedView),
    mounts: u32,
};

const View = struct {
    root: u32,
    node_count: u32,
    block_first: u32,
    block_count: u32,
    primitive_count: u32,
};

pub const Tree = struct {
    limits: Limits,
    nodes: std.MultiArrayList(Node),
    node_slots: stdx.SlotPool,
    primitives: []Primitive,
    block_next: []u32,
    block_slots: stdx.SlotPool,
    views: []View,
    first_row: u32,
    frame: Frame,
    /// Scratch: the last list change that listed each entity. Lets a frame find who leaves.
    listed: []u32,
    list_change: u32,
    /// A cache: an entry added by a frame that is later dropped is still valid.
    atlas: std.StaticBitSet(256),
    stack_dirty: bool,
    /// What the GPU would have to receive, reported by the benchmark.
    blocks_written: u32,

    /// Takes an arena: the experiment never frees a tree on its own.
    pub fn init(arena: std.mem.Allocator, limits: Limits) !Tree {
        var nodes: std.MultiArrayList(Node) = .empty;
        try nodes.resize(arena, limits.nodes);
        const views = try arena.alloc(View, limits.entities);
        @memset(views, view_unmounted);
        const listed = try arena.alloc(u32, limits.entities);
        @memset(listed, 0);
        return .{
            .limits = limits,
            .nodes = nodes,
            .node_slots = try .init(arena, limits.nodes),
            .primitives = try arena.alloc(Primitive, limits.blocks * primitives_per_block),
            .block_next = try arena.alloc(u32, limits.blocks),
            .block_slots = try .init(arena, limits.blocks),
            .views = views,
            .first_row = none,
            .listed = listed,
            .list_change = 0,
            .frame = .{
                .descriptions = try .initCapacity(arena, limits.descriptions),
                .glyphs = try .initCapacity(arena, limits.descriptions * glyphs_per_row_max),
                .views = try .initCapacity(arena, limits.descriptions),
                .mounts = 0,
            },
            .atlas = .empty,
            .stack_dirty = false,
            .blocks_written = 0,
        };
    }

    const view_unmounted: View = .{
        .root = none,
        .node_count = 0,
        .block_first = none,
        .block_count = 0,
        .primitive_count = 0,
    };

    /// Forgets everything, as the rebuild-every-frame design would.
    pub fn reset(tree: *Tree) void {
        tree.node_slots.reset();
        tree.block_slots.reset();
        @memset(tree.views, view_unmounted);
        tree.first_row = none;
    }

    pub fn update(tree: *Tree, model: *Model) Error!void {
        try tree.prepare(model);
        try tree.validate(model);
        tree.commit(model);
        model.clear_dirty();
    }

    // ---- prepare: reads the tree, writes only the frame arena and the atlas cache.

    pub fn prepare(tree: *Tree, model: *const Model) Error!void {
        tree.frame.descriptions.clearRetainingCapacity();
        tree.frame.glyphs.clearRetainingCapacity();
        tree.frame.views.clearRetainingCapacity();
        tree.frame.mounts = 0;
        if (model.list_dirty) {
            tree.list_change += 1;
            for (model.visible()) |entity| {
                assert(tree.listed[entity] != tree.list_change);
                tree.listed[entity] = tree.list_change;
                if (tree.views[entity].root != none) continue;
                try tree.describe(entity, &model.rows[entity]);
                tree.frame.mounts += 1;
            }
        }
        for (model.dirty[0..model.dirty_count]) |entity| {
            if (tree.views[entity].root == none) continue;
            try tree.describe(entity, &model.rows[entity]);
        }
    }

    fn describe(tree: *Tree, entity: u32, row: *const Row) Error!void {
        const frame = &tree.frame;
        const first: u32 = @intCast(frame.descriptions.items.len);
        if (first + nodes_per_row_max > frame.descriptions.capacity) {
            return error.FrameArenaExhausted;
        }
        assert(frame.glyphs.items.len + glyphs_per_row_max <= frame.glyphs.capacity);
        assert(frame.views.items.len < frame.views.capacity);

        var value_buffer: [12]u8 = undefined;
        const value = std.fmt.bufPrint(&value_buffer, "{d}", .{row.value}) catch unreachable;
        frame.descriptions.appendAssumeCapacity(describe_box(.row, 0, row.color));
        frame.descriptions.appendAssumeCapacity(describe_box(.quad, 1, row.color ^ 0xff));
        if (row.has_badge) frame.descriptions.appendAssumeCapacity(describe_box(.quad, 1, 0xaa));
        frame.descriptions.appendAssumeCapacity(describe_box(.stack, 1, 0));
        try tree.describe_text(2, row.text());
        try tree.describe_text(1, value);

        const count: u32 = @as(u32, @intCast(frame.descriptions.items.len)) - first;
        var primitive_count: u32 = 0;
        for (frame.descriptions.items[first..]) |item| primitive_count += item.primitive_count;
        assert(count <= nodes_per_row_max);
        frame.views.appendAssumeCapacity(.{
            .entity = entity,
            .first = first,
            .count = count,
            .primitive_count = primitive_count,
        });
    }

    fn describe_box(kind: Kind, depth: u8, color: u32) Description {
        return .{
            .kind = kind,
            .depth = depth,
            .color = color,
            .text_width = 0,
            .glyph_first = 0,
            .primitive_count = if (kind == .stack) 0 else 1,
        };
    }

    /// Stands in for shaping: it is the only step whose output size depends on the text.
    fn describe_text(tree: *Tree, depth: u8, text: []const u8) Error!void {
        const glyph_first: u32 = @intCast(tree.frame.glyphs.items.len);
        var width: i32 = 0;
        for (text) |byte| {
            if (!tree.atlas.isSet(byte)) {
                if (tree.atlas.count() >= tree.limits.glyphs_atlas) return error.AtlasExhausted;
                tree.atlas.set(byte);
            }
            width += advance(byte);
        }
        tree.frame.glyphs.appendSliceAssumeCapacity(text);
        tree.frame.descriptions.appendAssumeCapacity(.{
            .kind = .text,
            .depth = depth,
            .color = 0xffffff,
            .text_width = width,
            .glyph_first = glyph_first,
            .primitive_count = @intCast(text.len),
        });
    }

    // ---- validate: replays the slot traffic of commit, in the same order, only counting.

    pub fn validate(tree: *Tree, model: *const Model) Error!void {
        var nodes_free = tree.node_slots.free_count;
        var blocks_free = tree.block_slots.free_count;
        if (model.list_dirty) {
            var row = tree.first_row;
            while (row != none) : (row = tree.nodes.items(.next)[row]) {
                const entity = tree.nodes.items(.entity)[row];
                if (tree.listed[entity] == tree.list_change) continue;
                nodes_free += tree.views[entity].node_count;
                blocks_free += tree.views[entity].block_count;
            }
            if (tree.frame.mounts > nodes_free) return error.NodesExhausted;
            nodes_free -= tree.frame.mounts;
        }
        for (tree.frame.views.items) |view| {
            const retained = tree.views[view.entity];
            const mounted = retained.root != none;
            // Leaves in this same frame: commit skips it.
            if (mounted and model.list_dirty) {
                if (tree.listed[view.entity] != tree.list_change) continue;
            }
            const node_count = if (mounted) retained.node_count else 1;
            const created = if (mounted)
                tree.reconcile(.count, view, retained.root)
            else
                view.count - 1;
            if (created > nodes_free) return error.NodesExhausted;
            nodes_free = nodes_free + node_count - view.count;
            blocks_free += retained.block_count;
            const blocks = blocks_for(view.primitive_count);
            if (blocks > blocks_free) return error.BlocksExhausted;
            blocks_free -= blocks;
        }
    }

    // ---- commit: cannot fail.

    pub fn commit(tree: *Tree, model: *const Model) void {
        tree.blocks_written = 0;
        if (model.list_dirty) tree.commit_list(model.visible());
        // The window may have moved over the same rows, so a list change always restacks.
        if (model.list_dirty) tree.stack_dirty = true;
        for (tree.frame.views.items) |view| {
            const root = tree.views[view.entity].root;
            // Described as dirty, then removed from the list in this same frame.
            if (root == none) continue;
            _ = tree.reconcile(.apply, view, root);
            tree.views[view.entity].node_count = view.count;
            tree.resize_blocks(view.entity, view.primitive_count);
            tree.paint(view);
            tree.layout_row(view.entity, model);
        }
        if (model.width_dirty) tree.commit_width(model);
        if (tree.stack_dirty) tree.stack_rows(model);
        tree.stack_dirty = false;
    }

    fn commit_width(tree: *Tree, model: *const Model) void {
        for (model.visible()) |entity| tree.layout_row(entity, model);
    }

    /// Frees before it allocates, so a full pool can still swap one row for another.
    fn commit_list(tree: *Tree, entities: []const u32) void {
        var row = tree.first_row;
        while (row != none) {
            const following = tree.nodes.items(.next)[row];
            const entity = tree.nodes.items(.entity)[row];
            if (tree.listed[entity] != tree.list_change) tree.unmount(entity);
            row = following;
        }
        tree.commit_list_order(entities);
    }

    /// Everything before `cursor` already matches `entities`.
    fn commit_list_order(tree: *Tree, entities: []const u32) void {
        const next = tree.nodes.items(.next);
        var cursor = tree.first_row;
        var last: u32 = none;
        for (entities) |entity| {
            const root = tree.views[entity].root;
            if (root == none) {
                const mounted = tree.acquire_node(.row, none);
                tree.nodes.items(.entity)[mounted] = entity;
                tree.views[entity].root = mounted;
                tree.views[entity].node_count = 1;
                tree.link(mounted, .{ .parent = none, .previous = last, .next = cursor });
                last = mounted;
                tree.stack_dirty = true;
            } else if (root == cursor) {
                cursor = next[cursor];
                last = root;
            } else {
                tree.unlink(root);
                tree.link(root, .{ .parent = none, .previous = last, .next = cursor });
                last = root;
                tree.stack_dirty = true;
            }
        }
        assert(cursor == none);
    }

    fn unmount(tree: *Tree, entity: u32) void {
        const view = tree.views[entity];
        assert(view.root != none);
        tree.release_subtree(view.root);
        tree.resize_blocks(entity, 0);
        tree.views[entity] = view_unmounted;
    }

    const Mode = enum { count, apply };

    /// Matches a description against the retained children in order. Returns how many nodes it
    /// creates. One body for both modes, so `validate` cannot disagree with `commit`.
    fn reconcile(tree: *Tree, comptime mode: Mode, view: DescribedView, root: u32) u32 {
        const descriptions = tree.frame.descriptions.items[view.first..][0..view.count];
        assert(descriptions[0].depth == 0);
        var parents: [depth_max]u32 = @splat(none);
        var cursors: [depth_max]u32 = @splat(none);
        var lasts: [depth_max]u32 = @splat(none);
        var created: u32 = 0;
        var depth_previous: u8 = 0;
        parents[0] = root;
        cursors[0] = tree.first_child(root);
        if (mode == .apply) tree.nodes.items(.color)[root] = descriptions[0].color;

        for (descriptions[1..]) |item| {
            assert(item.depth >= 1);
            assert(item.depth <= depth_previous + 1);
            while (depth_previous > item.depth) : (depth_previous -= 1) {
                if (mode == .apply) tree.release_siblings(cursors[depth_previous - 1]);
            }
            depth_previous = item.depth;
            const level = item.depth - 1;
            var node = cursors[level];
            if (node != none and tree.nodes.items(.kind)[node] == item.kind) {
                cursors[level] = tree.nodes.items(.next)[node];
            } else {
                created += 1;
                node = none;
                if (mode == .apply) {
                    node = tree.acquire_node(item.kind, parents[level]);
                    tree.link(node, .{
                        .parent = parents[level],
                        .previous = lasts[level],
                        .next = cursors[level],
                    });
                }
            }
            lasts[level] = node;
            if (mode == .apply) tree.write_description(node, item);
            parents[level + 1] = node;
            cursors[level + 1] = if (node == none) none else tree.first_child(node);
            lasts[level + 1] = none;
        }
        while (depth_previous > 0) : (depth_previous -= 1) {
            if (mode == .apply) tree.release_siblings(cursors[depth_previous - 1]);
        }
        return created;
    }

    fn write_description(tree: *Tree, node: u32, item: Description) void {
        tree.nodes.items(.color)[node] = item.color;
        tree.nodes.items(.text_width)[node] = item.text_width;
        tree.nodes.items(.primitive_count)[node] = item.primitive_count;
    }

    fn resize_blocks(tree: *Tree, entity: u32, primitive_count: u32) void {
        const view = &tree.views[entity];
        const target = blocks_for(primitive_count);
        while (view.block_count < target) : (view.block_count += 1) {
            const block = tree.block_slots.acquire();
            tree.block_next[block] = view.block_first;
            view.block_first = block;
        }
        while (view.block_count > target) : (view.block_count -= 1) {
            const block = view.block_first;
            view.block_first = tree.block_next[block];
            tree.block_slots.release(block);
        }
        view.primitive_count = primitive_count;
    }

    /// Writes what each primitive is; `layout_row` writes where it goes.
    fn paint(tree: *Tree, view: DescribedView) void {
        var writer = tree.primitive_iterator(view.entity);
        const items = tree.frame.descriptions.items[view.first..][0..view.count];
        for (items) |item| {
            if (item.kind == .text) {
                const glyphs_all = tree.frame.glyphs.items;
                const glyphs = glyphs_all[item.glyph_first..][0..item.primitive_count];
                for (glyphs) |glyph| {
                    const primitive = writer.next();
                    primitive.color = item.color;
                    primitive.glyph = glyph;
                }
            } else if (item.primitive_count > 0) {
                const primitive = writer.next();
                primitive.color = item.color;
                primitive.glyph = 0;
            }
        }
        assert(writer.remaining == 0);
    }

    // ---- layout: a stand-in for flex. Icon, badge, growing column, value.

    fn layout_row(tree: *Tree, entity: u32, model: *const Model) void {
        const root = tree.views[entity].root;
        const slice = tree.nodes.slice();
        var fixed: i32 = gap;
        var child = slice.items(.first_child)[root];
        while (child != none) : (child = slice.items(.next)[child]) {
            fixed += gap + switch (slice.items(.kind)[child]) {
                .quad => line_height,
                .text => slice.items(.text_width)[child],
                .stack, .row => 0,
            };
        }
        const grow = @max(model.column_width - fixed, line_height);
        var writer = tree.primitive_iterator(entity);
        const background = writer.next();
        var x: i32 = gap;
        var height: i32 = row_height;
        child = slice.items(.first_child)[root];
        while (child != none) : (child = slice.items(.next)[child]) {
            var width: i32 = line_height;
            if (slice.items(.kind)[child] == .text) width = slice.items(.text_width)[child];
            if (slice.items(.kind)[child] == .stack) width = grow;
            const is_stack = slice.items(.kind)[child] == .stack;
            const leaf = if (is_stack) tree.first_child(child) else child;
            const wrap = model.window == null and leaf != child;
            const bottom = tree.place_leaf(leaf, &writer, .{
                .x = x,
                .width = width,
                .wrap = wrap,
            });
            if (leaf != child) tree.write_bounds(child, .{ x, gap, width, bottom - gap });
            height = @max(height, bottom + gap);
            x += width + gap;
        }
        assert(writer.remaining == 0);
        if (slice.items(.height)[root] != height) tree.stack_dirty = true;
        slice.items(.width)[root] = model.column_width;
        slice.items(.height)[root] = height;
        background.x = 0;
        background.y = 0;
        background.width = model.column_width;
        background.height = height;
        tree.blocks_written += tree.views[entity].block_count;
    }

    const LeafPlacement = struct { x: i32, width: i32, wrap: bool };

    /// Returns the bottom edge. Wrapping moves glyphs but never changes how many there are.
    fn place_leaf(tree: *Tree, node: u32, writer: *PrimitiveIterator, at: LeafPlacement) i32 {
        var pen_x: i32 = at.x;
        var pen_y: i32 = gap;
        const count = tree.nodes.items(.primitive_count)[node];
        if (tree.nodes.items(.kind)[node] == .quad) {
            assert(count == 1);
            const primitive = writer.next();
            primitive.x = at.x;
            primitive.y = gap;
            primitive.width = at.width;
            primitive.height = line_height;
        } else {
            for (0..count) |_| {
                const primitive = writer.next();
                const width = advance(@intCast(primitive.glyph));
                if (at.wrap and pen_x > at.x and pen_x + width > at.x + at.width) {
                    pen_x = at.x;
                    pen_y += line_height;
                }
                primitive.x = pen_x;
                primitive.y = pen_y;
                primitive.width = width;
                primitive.height = line_height;
                pen_x += width;
            }
        }
        const bottom = pen_y + line_height;
        tree.write_bounds(node, .{ at.x, gap, at.width, bottom - gap });
        return bottom;
    }

    fn write_bounds(tree: *Tree, node: u32, bounds: [4]i32) void {
        const slice = tree.nodes.slice();
        slice.items(.x)[node] = bounds[0];
        slice.items(.y)[node] = bounds[1];
        slice.items(.width)[node] = bounds[2];
        slice.items(.height)[node] = bounds[3];
    }

    /// Only the row's offset changes. Its primitives are relative to it and stay untouched.
    fn stack_rows(tree: *Tree, model: *const Model) void {
        const slice = tree.nodes.slice();
        const start: u32 = if (model.window) |window| window.start else 0;
        var y: i32 = @as(i32, @intCast(start)) * row_height;
        var row = tree.first_row;
        while (row != none) : (row = slice.items(.next)[row]) {
            slice.items(.y)[row] = y;
            y += slice.items(.height)[row];
        }
    }

    // ---- nodes

    fn first_child(tree: *const Tree, node: u32) u32 {
        return tree.nodes.items(.first_child)[node];
    }

    fn acquire_node(tree: *Tree, kind: Kind, parent: u32) u32 {
        const node = tree.node_slots.acquire();
        tree.nodes.set(node, .{
            .kind = kind,
            .entity = none,
            .parent = parent,
            .first_child = none,
            .next = none,
            .previous = none,
            .color = 0,
            .text_width = 0,
            .primitive_count = 0,
            .x = 0,
            .y = 0,
            .width = 0,
            .height = 0,
        });
        return node;
    }

    const Links = struct { parent: u32, previous: u32, next: u32 };

    fn link(tree: *Tree, node: u32, links: Links) void {
        const slice = tree.nodes.slice();
        slice.items(.parent)[node] = links.parent;
        slice.items(.previous)[node] = links.previous;
        slice.items(.next)[node] = links.next;
        if (links.next != none) slice.items(.previous)[links.next] = node;
        if (links.previous != none) {
            slice.items(.next)[links.previous] = node;
        } else if (links.parent != none) {
            slice.items(.first_child)[links.parent] = node;
        } else {
            tree.first_row = node;
        }
    }

    fn unlink(tree: *Tree, node: u32) void {
        const slice = tree.nodes.slice();
        const previous = slice.items(.previous)[node];
        const next = slice.items(.next)[node];
        const parent = slice.items(.parent)[node];
        if (next != none) slice.items(.previous)[next] = previous;
        if (previous != none) {
            slice.items(.next)[previous] = next;
        } else if (parent != none) {
            slice.items(.first_child)[parent] = next;
        } else {
            assert(tree.first_row == node);
            tree.first_row = next;
        }
    }

    fn release_siblings(tree: *Tree, first: u32) void {
        var node = first;
        while (node != none) {
            const next = tree.nodes.items(.next)[node];
            tree.release_subtree(node);
            node = next;
        }
    }

    /// Depth first without recursion: always releases a leaf, then continues from its parent.
    fn release_subtree(tree: *Tree, root: u32) void {
        var node = root;
        while (true) {
            const child = tree.first_child(node);
            if (child != none) {
                node = child;
                continue;
            }
            const parent = tree.nodes.items(.parent)[node];
            tree.unlink(node);
            tree.node_slots.release(node);
            if (node == root) return;
            node = parent;
        }
    }

    // ---- primitives

    const PrimitiveIterator = struct {
        tree: *Tree,
        block: u32,
        offset: u32,
        remaining: u32,

        fn next(iterator: *PrimitiveIterator) *Primitive {
            assert(iterator.remaining > 0);
            if (iterator.offset == primitives_per_block) {
                iterator.block = iterator.tree.block_next[iterator.block];
                iterator.offset = 0;
            }
            const index = iterator.block * primitives_per_block + iterator.offset;
            iterator.offset += 1;
            iterator.remaining -= 1;
            return &iterator.tree.primitives[index];
        }
    };

    fn primitive_iterator(tree: *Tree, entity: u32) PrimitiveIterator {
        const view = tree.views[entity];
        return .{
            .tree = tree,
            .block = view.block_first,
            .offset = 0,
            .remaining = view.primitive_count,
        };
    }

    // ---- checks

    /// The published scene as logical values: no slots, padding or addresses.
    pub fn scene_hash(tree: *Tree) u64 {
        var hasher = std.hash.Wyhash.init(0);
        var row = tree.first_row;
        while (row != none) : (row = tree.nodes.items(.next)[row]) {
            const entity = tree.nodes.items(.entity)[row];
            const y = tree.nodes.items(.y)[row];
            tree.hash_node(&hasher, row);
            var child = tree.first_child(row);
            while (child != none) : (child = tree.nodes.items(.next)[child]) {
                tree.hash_node(&hasher, child);
                const leaf = tree.first_child(child);
                if (leaf != none) tree.hash_node(&hasher, leaf);
            }
            var iterator = tree.primitive_iterator(entity);
            while (iterator.remaining > 0) {
                const primitive = iterator.next();
                hash_values(&hasher, &.{ primitive.x, primitive.y + y, primitive.width });
                hash_values(&hasher, &.{ primitive.height, @bitCast(primitive.color) });
                hash_values(&hasher, &.{@intCast(primitive.glyph)});
            }
        }
        return hasher.final();
    }

    fn hash_node(tree: *const Tree, hasher: *std.hash.Wyhash, node: u32) void {
        const value = tree.nodes.get(node);
        hash_values(hasher, &.{ @backingInt(value.kind), value.x, value.y, value.width });
        hash_values(hasher, &.{ value.height, value.text_width, @bitCast(value.color) });
    }

    fn hash_values(hasher: *std.hash.Wyhash, values: []const i32) void {
        for (values) |value| hasher.update(std.mem.asBytes(&std.mem.nativeToLittle(i32, value)));
    }

    /// Independent of the reconciler: a rebuild shares its code, so it repeats its mistakes.
    pub fn matches_model(tree: *Tree, model: *const Model) bool {
        var row = tree.first_row;
        for (model.visible()) |entity| {
            if (row == none) return false;
            if (tree.nodes.items(.entity)[row] != entity) return false;
            const source = &model.rows[entity];
            if (tree.nodes.items(.color)[row] != source.color) return false;
            if (tree.nodes.items(.width)[row] != model.column_width) return false;
            const quads: u32 = if (source.has_badge) 3 else 2;
            var buffer: [40]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{s}{d}", .{ source.text(), source.value }) catch
                unreachable;
            var iterator = tree.primitive_iterator(entity);
            if (iterator.remaining != quads + text.len) return false;
            if (iterator.next().color != source.color) return false;
            for (1..quads) |_| if (iterator.next().glyph != 0) return false;
            for (text) |byte| if (iterator.next().glyph != byte) return false;
            row = tree.nodes.items(.next)[row];
        }
        return row == none;
    }

    /// Walks everything reachable and checks it against the pools: no leaks, no bad links.
    pub fn verify(tree: *Tree) void {
        var nodes_reached: u32 = 0;
        var blocks_reached: u32 = 0;
        var previous: u32 = none;
        var row = tree.first_row;
        while (row != none) : (row = tree.nodes.items(.next)[row]) {
            const entity = tree.nodes.items(.entity)[row];
            assert(tree.nodes.items(.previous)[row] == previous);
            assert(tree.views[entity].root == row);
            const node_count = 1 + tree.verify_children(row);
            assert(node_count == tree.views[entity].node_count);
            nodes_reached += node_count;
            var block = tree.views[entity].block_first;
            for (0..tree.views[entity].block_count) |_| {
                blocks_reached += 1;
                block = tree.block_next[block];
            }
            previous = row;
        }
        assert(nodes_reached == tree.node_slots.used());
        assert(blocks_reached == tree.block_slots.used());
    }

    fn verify_children(tree: *const Tree, parent: u32) u32 {
        var count: u32 = 0;
        var child = tree.first_child(parent);
        while (child != none) : (child = tree.nodes.items(.next)[child]) {
            assert(tree.nodes.items(.parent)[child] == parent);
            count += 1;
            const leaf = tree.first_child(child);
            if (leaf == none) continue;
            assert(tree.nodes.items(.parent)[leaf] == child);
            assert(tree.nodes.items(.next)[leaf] == none);
            count += 1;
        }
        return count;
    }
};

fn blocks_for(primitive_count: u32) u32 {
    return std.math.divCeil(u32, primitive_count, primitives_per_block) catch unreachable;
}

fn advance(glyph: u8) i32 {
    return 6 + @as(i32, glyph % 5);
}
