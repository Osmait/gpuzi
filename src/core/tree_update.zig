//! Turns new descriptions into the changes of the tree, in three steps.
//!
//! `prepare` asks for the description of the marked views and of the new ones, and finds for each
//! element the node it already had. `validate` adds up what that takes. Both only read the tree,
//! so refusing the frame there leaves nothing to undo. `commit` carries out what was found: it
//! frees everything first, so what was counted is enough whatever the order of the views.

const std = @import("std");
const layout = @import("layout");
const stdx = @import("stdx");
const element_zig = @import("element.zig");
const numbers = @import("numbers.zig");
const text_zig = @import("text");
const texts_zig = @import("texts.zig");
const tree_zig = @import("tree.zig");
const Builder = element_zig.Builder;
const Element = element_zig.Element;
const ElementId = @import("keys.zig").ElementId;
const Full = @import("limits.zig").Full;
const Keys = @import("keys.zig").Keys;
const Limits = @import("limits.zig").Limits;
const Look = tree_zig.Look;
const Refusal = @import("limits.zig").Refusal;
const Scroll = @import("scroll.zig").Scroll;
const Source = element_zig.Source;
const TextMaker = texts_zig.TextMaker;
const Tree = tree_zig.Tree;
const Walk = tree_zig.Walk;
const assert = stdx.assert;
const none = tree_zig.none;

/// What is known about a described element while the frame is prepared.
const Item = struct {
    /// The node it had. `commit` fills in the ones that are new.
    node: u32 = none,
    /// The next old child to compare with: one for those with an identity, one for the others.
    identified: u32 = none,
    anonymous: u32 = none,
    /// The last child linked so far.
    tail: u32 = none,
    /// The old children with an identity are in the table, because the order changed.
    is_indexed: bool = false,
    needs_layout: bool = false,
    /// The glyphs of its text are the ones it had.
    keeps_text: bool = false,
    /// If not, they are here, among the new ones.
    glyphs_first: u32 = 0,
    glyphs_count: u32 = 0,
};

/// One view described in this frame.
pub const Described = struct {
    handle: stdx.Handle,
    /// Its slot, or `none` while it is not open.
    slot: u32,
    /// The described element that shows it. Only for new views; `none` for the one of the window.
    mount: u32,
    depth: u32,
    first: u32,
    count: u32,
    shape_count: u32 = 0,
};

pub const Update = struct {
    builder: Builder,
    items: []Item,
    views: []Described,
    views_count: u32 = 0,
    /// How many of them were not open.
    opening_count: u32 = 0,
    /// Nodes that nobody describes any more. What is below them goes too.
    released: []u32,
    released_count: u32 = 0,
    table: Table,
    text_maker: ?TextMaker = null,
    /// The glyphs of the texts that changed. Never more than those that may be kept.
    glyphs: []text_zig.Glyph,
    glyphs_count: u32 = 0,
    /// What freeing the above gives back.
    closing: Amounts = .{},
    /// What must be free when `commit` ends, so that a wrong count does not go unnoticed.
    expected: Amounts = .{},
    /// One more for each attempt, published or not.
    epoch: u64 = 0,
    refusal: Refusal = undefined,

    const Amounts = struct {
        nodes: u32 = 0,
        views: u32 = 0,
        blocks: u32 = 0,
        texts: u32 = 0,
        /// Of glyphs.
        text_blocks: u32 = 0,
        keys: u32 = 0,
        scrolls: u32 = 0,
    };

    pub const Error = error{Refused};

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Update {
        var builder: Builder = try .init(allocator, .{
            .elements = limits.descriptions,
            .text_size = limits.text_size,
            .keys = limits.keys,
        });
        errdefer builder.deinit(allocator);
        const items = try allocator.alloc(Item, limits.descriptions);
        errdefer allocator.free(items);
        const views = try allocator.alloc(Described, limits.views);
        errdefer allocator.free(views);
        const released = try allocator.alloc(u32, limits.nodes);
        errdefer allocator.free(released);
        var table: Table = try .init(allocator, limits.nodes);
        errdefer table.deinit(allocator);
        const glyphs = try allocator.alloc(text_zig.Glyph, limits.glyphs);
        return .{
            .builder = builder,
            .items = items,
            .views = views,
            .released = released,
            .table = table,
            .glyphs = glyphs,
        };
    }

    pub fn deinit(update: *Update, allocator: std.mem.Allocator) void {
        update.builder.deinit(allocator);
        allocator.free(update.items);
        allocator.free(update.views);
        allocator.free(update.released);
        update.table.deinit(allocator);
        allocator.free(update.glyphs);
        update.* = undefined;
    }

    pub fn described(update: *const Update) []const Described {
        return update.views[0..update.views_count];
    }

    fn refuse_full(update: *Update, view: stdx.Handle, full: Full) Error {
        assert(full.requested > full.capacity);
        update.refusal = .{ .view = view, .cause = .{ .full = full } };
        return error.Refused;
    }

    // Prepare: reads the tree and writes only here, apart from stamps that nobody else reads.

    pub fn prepare(
        update: *Update,
        tree: *Tree,
        source: Source,
        options: struct {
            root: stdx.Handle,
            view_depth: u32,
            text_maker: ?TextMaker,
            focus: ?ElementId,
            composed: stdx.Composed,
            window_height: f32,
        },
    ) Error!void {
        update.builder.clear();
        update.builder.focus = options.focus;
        update.builder.composing = options.composed;
        update.builder.scrolls = &tree.scrolls;
        update.builder.window_height = options.window_height;
        update.views_count = 0;
        update.opening_count = 0;
        update.released_count = 0;
        update.closing = .{};
        update.glyphs_count = 0;
        update.text_maker = options.text_maker;
        update.epoch += 1;

        const root_stays = tree.root != none and
            std.meta.eql(tree.views[tree.root].handle, options.root);
        if (!root_stays) {
            if (tree.root != none) update.leave_out(tree, tree.views[tree.root].root);
            if (tree.root != none) update.close(tree, tree.root);
            try update.describe(tree, source, .{
                .handle = options.root,
                .slot = none,
                .mount = none,
                .depth = 1,
            });
        }

        // From the outside in: a view that its parent leaves out must not be asked, because what
        // it shows may not exist any more.
        const marked = tree.marked[0..tree.marked_count];
        std.sort.pdq(u32, marked, tree, is_less_deep);
        for (marked) |slot| {
            const view = tree.views[slot];
            if (view.closing == update.epoch) continue;
            try update.describe(tree, source, .{
                .handle = view.handle,
                .slot = slot,
                .mount = none,
                .depth = view.depth,
            });
            update.match_view(tree, update.views[update.views_count - 1]);
        }
        try update.describe_new(tree, source, options.view_depth);
        for (update.described()) |view| try update.prepare_texts(tree, view);
    }

    /// Once it is known which node each element had. Only what is written in another way is turned
    /// into glyphs again.
    fn prepare_texts(update: *Update, tree: *const Tree, view: Described) Error!void {
        const elements = update.builder.described[view.first..][0..view.count];
        for (elements, update.items[view.first..][0..view.count]) |element, *item| {
            const slot = if (item.node == none) none else tree.nodes.items(.text)[item.node];
            const written = element.element.text;
            if (slot != none) {
                if (written) |text| {
                    item.keeps_text = tree.texts.is_same(slot, .of(text));
                    if (item.keeps_text) continue;
                }
                update.closing.texts += 1;
                update.closing.text_blocks += tree.texts.blocks_of(slot);
            }
            const text = written orelse continue;
            const maker = update.text_maker orelse @panic("a text was described without fonts");
            const room = update.glyphs[update.glyphs_count..];
            const family = text.style.family;
            item.glyphs_first = update.glyphs_count;
            item.glyphs_count = maker.compose(maker.context, text.bytes, family, room) catch
                return update.refuse_full(view.handle, .{
                    .pool = .glyphs,
                    .capacity = @intCast(update.glyphs.len),
                    .requested = @intCast(update.glyphs.len + 1),
                });
            assert(item.glyphs_count <= room.len);
            update.glyphs_count += item.glyphs_count;
        }
    }

    fn is_less_deep(tree: *Tree, left: u32, right: u32) bool {
        if (tree.views[left].depth != tree.views[right].depth) {
            return tree.views[left].depth < tree.views[right].depth;
        }
        // The order of the marks must not reach the result.
        return left < right;
    }

    const Request = struct { handle: stdx.Handle, slot: u32, mount: u32, depth: u32 };

    fn describe(update: *Update, tree: *const Tree, source: Source, view: Request) Error!void {
        const is_new = view.slot == none;
        update.opening_count += @intFromBool(is_new);
        const views_open = tree.view_slots.used() - update.closing.views + update.opening_count;
        const views_max: u32 = @intCast(tree.views.len);
        if (views_open > views_max) return update.refuse_full(view.handle, .{
            .pool = .views,
            .capacity = views_max,
            .requested = views_open,
        });

        const builder = &update.builder;
        assert(builder.depth == 0);
        builder.first = builder.count;
        builder.view = view.handle;
        source.describe(source.context, view.handle, builder) catch |failure| switch (failure) {
            error.DescriptionFull => return update.refuse_description(view.handle),
        };
        assert(builder.depth == 0);
        // A view has one root, even when it shows nothing.
        assert(builder.count > builder.first);

        var shape_count: u32 = 0;
        for (builder.described[builder.first..builder.count]) |*item| {
            if (!numbers.are_right(&item.element)) {
                update.refusal = .{ .view = view.handle, .cause = .wrong_number };
                return error.Refused;
            }
            shape_count += @intFromBool(needs_shape(item.element));
            check_use(item.element);
            if (item.parent == none) continue;
            const outer = builder.described[item.parent].element;
            if (outer.view == null and outer.text == null) continue;
            @panic("an element that shows a view or a text has other content too");
        }
        @memset(update.items[builder.first..builder.count], .{});
        update.views[update.views_count] = .{
            .handle = view.handle,
            .slot = view.slot,
            .mount = view.mount,
            .depth = view.depth,
            .first = builder.first,
            .count = builder.count - builder.first,
            .shape_count = shape_count,
        };
        update.views_count += 1;
    }

    fn refuse_description(update: *Update, view: stdx.Handle) Error {
        const builder = &update.builder;
        const capacity = switch (builder.full) {
            .text_size => builder.bytes.len,
            .keys => builder.keys.len,
            else => builder.described.len,
        };
        return update.refuse_full(view, .{
            .pool = builder.full,
            .capacity = @intCast(capacity),
            .requested = @intCast(capacity + 1),
        });
    }

    /// Views shown for the first time by the ones described so far, and by those in turn.
    fn describe_new(update: *Update, tree: *const Tree, source: Source, depth_max: u32) Error!void {
        var position: u32 = 0;
        // `describe` adds to both lists while this goes through them. Their capacity ends it.
        while (position < update.views_count) : (position += 1) {
            const outer = update.views[position];
            for (outer.first..outer.first + outer.count) |index| {
                const handle = update.builder.described[index].element.view orelse continue;
                if (update.items[index].node != none) continue;
                if (outer.depth == depth_max) return update.refuse_full(handle, .{
                    .pool = .view_depth,
                    .capacity = depth_max,
                    .requested = depth_max + 1,
                });
                try update.describe(tree, source, .{
                    .handle = handle,
                    .slot = none,
                    .mount = @intCast(index),
                    .depth = outer.depth + 1,
                });
            }
        }
    }

    /// Finds the node of each element of a view that was already open, and what nobody claims.
    fn match_view(update: *Update, tree: *Tree, view: Described) void {
        assert(view.slot != none);
        const elements = update.builder.described[view.first..][0..view.count];
        const items = update.items;
        const root = tree.views[view.slot].root;
        const root_stays = identity_of(elements[0].element).eql(.of_node(tree, root));
        if (!root_stays) return update.leave_out(tree, root);
        update.keep(tree, view.first, root);
        for (elements[1..], view.first + 1..) |item, index| {
            if (items[item.parent].node == none) continue;
            const node = update.find_child(tree, &items[item.parent], item.element);
            if (node != none) update.keep(tree, @intCast(index), node);
        }
        for (elements, items[view.first..][0..view.count]) |element, item| {
            if (item.node == none or element.element.view != null) continue;
            var child = tree.nodes.items(.first_child)[item.node];
            while (child != none) : (child = tree.nodes.items(.next_sibling)[child]) {
                if (tree.nodes.items(.kept)[child] != update.epoch) update.leave_out(tree, child);
            }
        }
    }

    fn keep(update: *Update, tree: *Tree, index: u32, node: u32) void {
        assert(tree.nodes.items(.kept)[node] != update.epoch);
        tree.nodes.items(.kept)[node] = update.epoch;
        const child = tree.nodes.items(.first_child)[node];
        update.items[index] = .{ .node = node, .identified = child, .anonymous = child };
    }

    /// The old child of `parent` that `element` continues, or `none`.
    fn find_child(update: *Update, tree: *const Tree, parent: *Item, element: Element) u32 {
        const identity = identity_of(element);
        const next = tree.nodes.items(.next_sibling);
        if (identity.is_anonymous()) {
            var child = parent.anonymous;
            while (child != none and !Identity.of_node(tree, child).is_anonymous()) {
                child = next[child];
            }
            parent.anonymous = if (child == none) none else next[child];
            return child;
        }
        if (!parent.is_indexed) {
            var child = parent.identified;
            while (child != none and Identity.of_node(tree, child).is_anonymous()) {
                child = next[child];
            }
            if (child != none and identity.eql(.of_node(tree, child))) {
                parent.identified = next[child];
                return child;
            }
            // The order changed. From here on this parent looks them up.
            while (child != none) : (child = next[child]) {
                if (Identity.of_node(tree, child).is_anonymous()) continue;
                update.table.put(tree, child, update.epoch);
            }
            parent.is_indexed = true;
        }
        const child = update.table.get(tree, parent.node, identity, update.epoch);
        // Two siblings with the same key: the first one keeps the node.
        if (child != none and tree.nodes.items(.kept)[child] == update.epoch) return none;
        return child;
    }

    /// Nothing below `root` is described any more.
    fn leave_out(update: *Update, tree: *Tree, root: u32) void {
        update.released[update.released_count] = root;
        update.released_count += 1;
        var walk: Walk = .{ .tree = tree, .root = root };
        while (walk.next()) |node| {
            update.closing.nodes += 1;
            const text = tree.nodes.items(.text)[node];
            if (text != none) {
                update.closing.texts += 1;
                update.closing.text_blocks += tree.texts.blocks_of(text);
            }
            update.closing.keys += @intFromBool(tree.nodes.items(.keys)[node] != none);
            update.closing.scrolls += @intFromBool(tree.nodes.items(.scroll)[node] != none);
            const mounted = tree.nodes.items(.mounted)[node];
            if (mounted != none) update.close(tree, mounted);
        }
    }

    fn close(update: *Update, tree: *Tree, slot: u32) void {
        const view = &tree.views[slot];
        assert(view.closing != update.epoch);
        view.closing = update.epoch;
        update.closing.views += 1;
        update.closing.blocks += view.block_count;
    }

    // Validate: everything is freed before anything is taken, so only the totals matter.

    pub fn validate(update: *Update, tree: *const Tree) Error!void {
        var nodes = tree.node_slots.used() - update.closing.nodes;
        const views = tree.view_slots.used() - update.closing.views + update.opening_count;
        var blocks = tree.block_slots.used() - update.closing.blocks;
        for (update.described()) |view| {
            if (view.slot != none) blocks -= tree.views[view.slot].block_count;
        }
        const nodes_max: u32 = @intCast(tree.nodes.len);
        const blocks_max: u32 = @intCast(tree.block_next.len);
        for (update.described()) |view| {
            for (update.items[view.first..][0..view.count]) |item| {
                nodes += @intFromBool(item.node == none);
            }
            blocks += tree_zig.blocks_for(view.shape_count);
            if (nodes > nodes_max) return update.refuse_full(view.handle, .{
                .pool = .nodes,
                .capacity = nodes_max,
                .requested = nodes,
            });
            if (blocks > blocks_max) return update.refuse_full(view.handle, .{
                .pool = .blocks,
                .capacity = blocks_max,
                .requested = blocks,
            });
        }
        assert(views <= tree.views.len);
        update.expected = .{ .nodes = nodes, .views = views, .blocks = blocks };
        try update.validate_texts(tree);
        update.expected.keys = try update.validate_few(tree, .keys, .{
            .used = tree.keyed_slots.used() - update.closing.keys,
            .capacity = @intCast(tree.keyed.len),
        });
        update.expected.scrolls = try update.validate_few(tree, .scroll, .{
            .used = tree.scrolls.used_count - update.closing.scrolls,
            .capacity = @intCast(tree.scrolls.entries.len),
        });
    }

    /// Of something that few elements have. `field` is its name, both in a node and in an element.
    fn validate_few(
        update: *Update,
        tree: *const Tree,
        comptime field: enum { keys, scroll },
        pool: struct { used: u32, capacity: u32 },
    ) Error!u32 {
        const name = @tagName(field);
        const nodes = tree.nodes.items(@field(std.meta.FieldEnum(tree_zig.Node), name));
        var count = pool.used;
        for (update.described()) |view| {
            for (update.items[view.first..][0..view.count]) |item| {
                if (item.node != none) count -= @intFromBool(nodes[item.node] != none);
            }
        }
        for (update.described()) |view| {
            for (update.builder.described[view.first..][0..view.count]) |item| {
                count += @intFromBool(@field(item.element, name) != null);
            }
            if (count > pool.capacity) return update.refuse_full(view.handle, .{
                .pool = if (field == .keys) .keys else .scrolls,
                .capacity = pool.capacity,
                .requested = count,
            });
        }
        return count;
    }

    fn validate_texts(update: *Update, tree: *const Tree) Error!void {
        var texts = tree.texts.slots.used() - update.closing.texts;
        var blocks = tree.texts.blocks_used() - update.closing.text_blocks;
        const texts_max: u32 = @intCast(tree.texts.entries.len);
        const blocks_max: u32 = @intCast(tree.texts.glyphs.blocks.len);
        for (update.described()) |view| {
            const elements = update.builder.described[view.first..][0..view.count];
            for (elements, update.items[view.first..][0..view.count]) |element, item| {
                if (element.element.text == null or item.keeps_text) continue;
                texts += 1;
                blocks += text_zig.blocks_for(item.glyphs_count);
            }
            if (texts > texts_max) return update.refuse_full(view.handle, .{
                .pool = .texts,
                .capacity = texts_max,
                .requested = texts,
            });
            if (blocks > blocks_max) return update.refuse_full(view.handle, .{
                .pool = .glyphs,
                .capacity = blocks_max * text_zig.glyphs_per_block,
                .requested = blocks * text_zig.glyphs_per_block,
            });
        }
        update.expected.texts = texts;
        update.expected.text_blocks = blocks;
    }

    // Commit: cannot fail.

    /// True when something has to be laid out again.
    pub fn commit(update: *Update, tree: *Tree, engine: *layout.Engine) bool {
        for (tree.marked[0..tree.marked_count]) |slot| tree.views[slot].is_marked = false;
        tree.marked_count = 0;
        const root_closes = tree.root != none and tree.views[tree.root].closing == update.epoch;
        const root_old = tree.root;
        for (update.released[0..update.released_count]) |node| tree.release_subtree(node);
        // The view of the window has no node around it that closes it.
        if (root_closes) tree.close_view(root_old);
        for (update.described()) |described_view| {
            if (described_view.slot == none) continue;
            const view = &tree.views[described_view.slot];
            const fewer = @min(view.shape_count, described_view.shape_count);
            tree.resize_shapes(view, fewer);
            update.release_parts(tree, described_view);
        }

        for (update.views[0..update.views_count]) |*view| {
            if (view.slot == none) {
                const mount = if (view.mount == none) none else update.items[view.mount].node;
                view.slot = tree.open_view(view.handle, mount);
            }
            update.write_view(tree, engine, view.*);
            tree.resize_shapes(&tree.views[view.slot], view.shape_count);
        }
        assert(tree.node_slots.used() == update.expected.nodes);
        assert(tree.view_slots.used() == update.expected.views);
        assert(tree.block_slots.used() == update.expected.blocks);
        assert(tree.texts.slots.used() == update.expected.texts);
        assert(tree.keyed_slots.used() == update.expected.keys);
        assert(tree.scrolls.used_count == update.expected.scrolls);
        assert(tree.texts.blocks_used() == update.expected.text_blocks);
        return update.mark_layout(tree, engine);
    }

    /// The texts that end or change, and the keys and scrolls that end, in the nodes that stay. The
    /// others went with their nodes.
    fn release_parts(update: *Update, tree: *Tree, view: Described) void {
        const elements = update.builder.described[view.first..][0..view.count];
        for (elements, update.items[view.first..][0..view.count]) |element, item| {
            if (item.node == none) continue;
            const keys = &tree.nodes.items(.keys)[item.node];
            if (element.element.keys == null and keys.* != none) {
                tree.keyed_slots.release(keys.*);
                keys.* = none;
            }
            const scroll = &tree.nodes.items(.scroll)[item.node];
            if (element.element.scroll == null and scroll.* != none) {
                tree.scrolls.release(scroll.*);
                scroll.* = none;
            }
        }
        for (update.items[view.first..][0..view.count]) |*item| {
            if (item.node == none or item.keeps_text) continue;
            const slot = &tree.nodes.items(.text)[item.node];
            if (slot.* == none) continue;
            tree.texts.release(slot.*);
            slot.* = none;
            item.needs_layout = true;
        }
    }

    /// The text of one element, once its node is known.
    fn write_text(update: *const Update, tree: *Tree, index: u32) void {
        const text = update.builder.described[index].element.text orelse return;
        const item = &update.items[index];
        const slot = &tree.nodes.items(.text)[item.node];
        if (item.keeps_text) {
            if (tree.texts.restyle(slot.*, text)) item.needs_layout = true;
            return;
        }
        assert(slot.* == none);
        const maker = update.text_maker.?;
        slot.* = tree.texts.add(.{
            .written = text,
            .glyphs = update.glyphs[item.glyphs_first..][0..item.glyphs_count],
            .measures = maker.measures(maker.context, text.style.family),
        });
        item.needs_layout = true;
    }

    fn write_view(update: *Update, tree: *Tree, engine: *layout.Engine, view: Described) void {
        const elements = update.builder.described[view.first..][0..view.count];
        const nodes = tree.nodes;
        for (elements, view.first..) |described_item, index| {
            const item = &update.items[index];
            const element = described_item.element;
            const is_new = item.node == none;
            if (is_new) {
                item.node = create_node(tree, view.slot, element, update.epoch);
                engine.reset(item.node);
                item.needs_layout = true;
            } else {
                const before = nodes.items(.style)[item.node];
                const after: layout.PackedStyle = .from(&element.style);
                nodes.items(.style)[item.node] = after;
                if (!std.meta.eql(before, after)) {
                    item.needs_layout = true;
                    engine.mark_style(tree.links(), item.node, &before);
                }
                nodes.items(.look)[item.node] = .from(element);
                nodes.items(.on_click)[item.node] = element.on_click;
            }
            update.write_text(tree, @intCast(index));
            if (element.keys) |keys| write_keys(tree, item.node, keys.*);
            if (element.scroll) |scroll| {
                const id: ElementId = .{ .view = view.handle, .key = element.key };
                write_scroll(tree, item.node, id, scroll);
            }
            if (index > view.first) {
                const parent = &update.items[described_item.parent];
                link_child(tree, parent, item.node);
                // A new node may have taken the slot of the one that was there. The link is then
                // the same and the child is not.
                parent.needs_layout = parent.needs_layout or is_new;
            } else if (is_new) {
                const mount = tree.views[view.slot].mount;
                tree.views[view.slot].root = item.node;
                nodes.items(.parent)[item.node] = mount;
                if (mount != none) nodes.items(.first_child)[mount] = item.node;
            }
        }
        for (elements, update.items[view.first..][0..view.count]) |described_item, *item| {
            // What shows a view has that view as its child, whoever described it last.
            if (described_item.element.view == null) end_children(tree, item);
        }
    }

    fn write_keys(tree: *Tree, node: u32, keys: Keys) void {
        const slot = &tree.nodes.items(.keys)[node];
        if (slot.* == none) slot.* = tree.keyed_slots.acquire();
        tree.keyed[slot.*].keys = keys;
    }

    fn write_scroll(tree: *Tree, node: u32, id: ElementId, scroll: Scroll) void {
        const slot = &tree.nodes.items(.scroll)[node];
        if (slot.* == none) slot.* = tree.scrolls.acquire(id, node);
        tree.scrolls.entries[slot.*].scroll = scroll;
    }

    fn create_node(tree: *Tree, owner: u32, element: Element, made: u64) u32 {
        const node = tree.node_slots.acquire();
        tree.nodes.set(node, .{
            .parent = none,
            .owner = owner,
            .key = element.key,
            .made = made,
            .style = .from(&element.style),
            .look = .from(element),
            .on_click = element.on_click,
        });
        return node;
    }

    fn link_child(tree: *Tree, parent: *Item, child: u32) void {
        const nodes = tree.nodes;
        const link = if (parent.tail == none)
            &nodes.items(.first_child)[parent.node]
        else
            &nodes.items(.next_sibling)[parent.tail];
        if (link.* != child) parent.needs_layout = true;
        link.* = child;
        nodes.items(.parent)[child] = parent.node;
        parent.tail = child;
    }

    fn end_children(tree: *Tree, parent: *Item) void {
        const link = if (parent.tail == none)
            &tree.nodes.items(.first_child)[parent.node]
        else
            &tree.nodes.items(.next_sibling)[parent.tail];
        if (link.* != none) parent.needs_layout = true;
        link.* = none;
    }

    /// Only once all the links are final, because the engine follows them.
    fn mark_layout(update: *const Update, tree: *const Tree, engine: *layout.Engine) bool {
        const links = tree.links();
        var any = false;
        for (update.items[0..update.builder.count]) |item| {
            if (!item.needs_layout) continue;
            engine.mark(links, item.node);
            any = true;
        }
        for (update.described()) |view| {
            const mount = tree.views[view.slot].mount;
            // The first element of the view may be another one, and then its parent has changed.
            if (mount != none and update.items[view.first].needs_layout) engine.mark(links, mount);
        }
        return any;
    }
};

fn needs_shape(element: Element) bool {
    return Look.from(element).needs_shape(.{
        .has_handler = element.on_click != null,
        .has_view = element.view != null,
        .has_text = element.text != null,
        .has_keys = element.keys != null,
    });
}

/// The focus and the scroll find their element again by its key.
fn check_use(element: Element) void {
    if (element.scroll != null) {
        if (element.key == 0) @panic("what scrolls has no key");
        const is_outside = element.view == null and element.text == null;
        if (!is_outside) @panic("what scrolls has to be around a view or a text, not be one");
    }
    const keys = element.keys orelse return;
    if (element.key == 0 and keys.takes_focus) @panic("what takes the focus has no key");
}

/// What makes an element the same one as in the previous description.
const Identity = struct {
    key: u64,
    view: ?stdx.Handle,

    fn of_node(tree: *const Tree, node: u32) Identity {
        const mounted = tree.nodes.items(.mounted)[node];
        return .{
            .key = tree.nodes.items(.key)[node],
            .view = if (mounted == none) null else tree.views[mounted].handle,
        };
    }

    fn eql(identity: Identity, other: Identity) bool {
        return identity.key == other.key and std.meta.eql(identity.view, other.view);
    }

    /// It is known only by its position among the others like it.
    fn is_anonymous(identity: Identity) bool {
        return identity.key == 0 and identity.view == null;
    }

    fn hash(identity: Identity, parent: u32) u64 {
        const view = identity.view orelse stdx.Handle{ .index = none, .generation = 0 };
        const words = [3]u64{ identity.key, @as(u64, view.generation) << 32 | view.index, parent };
        var result: u64 = 0;
        for (words) |word| {
            result = (result ^ word) *% 0x9e3779b97f4a7c15;
            result ^= result >> 32;
        }
        return result;
    }
};

/// A view is an identity by itself: moving it among its siblings does not need a key.
fn identity_of(element: Element) Identity {
    return .{ .key = element.key, .view = element.view };
}

/// Old children by parent and identity. Only used when their order changed, so that moving a row
/// of a long list does not compare every row with every other. Emptied by changing the epoch.
const Table = struct {
    entries: []Entry,

    const Entry = struct { node: u32, epoch: u64 };

    fn init(allocator: std.mem.Allocator, nodes_max: u32) std.mem.Allocator.Error!Table {
        // At most half full, so that a search always ends in an empty entry.
        const capacity = std.math.ceilPowerOfTwoAssert(u32, nodes_max * 2);
        const entries = try allocator.alloc(Entry, capacity);
        @memset(entries, .{ .node = none, .epoch = 0 });
        return .{ .entries = entries };
    }

    fn deinit(table: *Table, allocator: std.mem.Allocator) void {
        allocator.free(table.entries);
        table.* = undefined;
    }

    fn put(table: *Table, tree: *const Tree, node: u32, epoch: u64) void {
        const parent = tree.nodes.items(.parent)[node];
        const entry = table.search(tree, parent, .of_node(tree, node), epoch);
        // Of two siblings with the same key, the first one counts.
        if (entry.epoch == epoch) return;
        entry.* = .{ .node = node, .epoch = epoch };
    }

    fn get(
        table: *Table,
        tree: *const Tree,
        parent: u32,
        identity: Identity,
        epoch: u64,
    ) u32 {
        const entry = table.search(tree, parent, identity, epoch);
        return if (entry.epoch == epoch) entry.node else none;
    }

    /// The entry of that child, or the empty one where it would go.
    fn search(
        table: *Table,
        tree: *const Tree,
        parent: u32,
        identity: Identity,
        epoch: u64,
    ) *Entry {
        const mask = table.entries.len - 1;
        const start = identity.hash(parent);
        for (0..table.entries.len) |step| {
            const entry = &table.entries[@intCast((start +% step) & mask)];
            if (entry.epoch != epoch) return entry;
            if (tree.nodes.items(.parent)[entry.node] != parent) continue;
            if (identity.eql(.of_node(tree, entry.node))) return entry;
        }
        @panic("the table of keys is full");
    }
};
