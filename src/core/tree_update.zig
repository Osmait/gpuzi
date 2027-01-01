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
const reading_zig = @import("reading.zig");
const numbers = @import("numbers.zig");
const text_zig = @import("text");
const sections_zig = @import("sections.zig");
const texts_zig = @import("texts.zig");
const tree_zig = @import("tree.zig");
const Builder = element_zig.Builder;
const Kept = element_zig.Kept;
const ElementId = @import("keys.zig").ElementId;
const FramePool = @import("limits.zig").Pool;
const Full = @import("limits.zig").Full;
const Keys = @import("keys.zig").Keys;
const Stop = @import("keys.zig").Stop;
const Limits = @import("limits.zig").Limits;
const Few = tree_zig.Few;
const Look = tree_zig.Look;
const Refusal = @import("limits.zig").Refusal;
const Paint = @import("element.zig").Paint;
const Scroll = @import("scroll.zig").Scroll;
const goes_along = @import("scroll.zig").goes_along;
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
    /// If its text is not the one it had, what changes is here, among all the texts that change.
    changed: u32 = none,
    /// Together, because there is one item for each element of the frame.
    rest: packed struct(u32) {
        _: u29 = 0,
        /// The old children with an identity are in the table, because the order changed.
        is_indexed: bool = false,
        needs_layout: bool = false,
        /// The glyphs of its text are the ones it had.
        keeps_text: bool = false,
    } = .{},
};

/// A text that is not the one that its element had.
const ChangedText = struct {
    /// Its new sections, among all the new ones.
    first: u32,
    count: u32,
    /// How many of the ones it had stay, at its start and at its end.
    kept: [2]u32,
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
    inner_count: u32 = 0,
    is_tied: bool = false,
};

/// A view that comes back, and the described element that shows it.
const Returning = struct { slot: u32, mount: u32 };

pub const Update = struct {
    builder: Builder,
    /// The last one that `Reading.element` gave.
    element_read: element_zig.Element = .{},
    /// What `Reading` found last.
    remembered: reading_zig.Remembered = .{},
    /// How many nodes it went through to find a child or what is chosen, for tests and
    /// measurements.
    nodes_walked: u64 = 0,
    items: []Item,
    views: []Described,
    views_count: u32 = 0,
    /// How many of them were not open.
    opening_count: u32 = 0,
    /// Nodes that nobody describes any more. What is below them goes too.
    released: []u32,
    released_count: u32 = 0,
    /// Views that nobody shows any more, each one with the ones inside it. They are kept if there
    /// is room (ADR 0031).
    leaving: []u32,
    leaving_count: u32 = 0,
    returning: []Returning,
    /// Whether `commit` changed something that hears the keyboard, or what a click runs.
    changes_stops: bool = false,
    returning_count: u32 = 0,
    /// Views kept from before that go now.
    forgotten: []u32,
    forgotten_count: u32 = 0,
    /// Where `forget_next` goes on, among those kept from before and among those that leave. The
    /// ones that it passed do not come back to either list in the same frame.
    kept_next: u32 = none,
    leaving_next: u32 = 0,
    /// How many views `forget_next` looked at in this frame, for tests and measurements.
    looked_count: u32 = 0,
    table: Table,
    text_maker: ?TextMaker = null,
    /// The glyphs of the texts that changed. Never more than those that may be kept.
    glyphs: []text_zig.Glyph,
    /// Of the text that is being prepared.
    spans: []text_zig.Span,
    glyphs_count: u32 = 0,
    /// Each one has some of those glyphs.
    sections: []sections_zig.New,
    sections_count: u32 = 0,
    changed: []ChangedText,
    changed_count: u32 = 0,
    /// What freeing the above gives back.
    closing: Amounts = .{},
    /// Of what few elements have, how much the described ones ask for. The rest of it is zero.
    few: Amounts = .{},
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
        text_parts: u32 = 0,
        keys: u32 = 0,
        scrolls: u32 = 0,
        paints: u32 = 0,
        grids: u32 = 0,
        drawings: u32 = 0,
        drawing_words: u32 = 0,

        fn add(amounts: *Amounts, other: Amounts) void {
            inline for (@typeInfo(Amounts).@"struct".field_names) |name| {
                @field(amounts, name) += @field(other, name);
            }
        }

        /// What a node has of what few have.
        fn add_few_of(amounts: *Amounts, tree: *const Tree, node: u32) void {
            amounts.scrolls += @intFromBool(tree.nodes.items(.scroll)[node] != none);
            inline for (Few.kinds) |kind| {
                const places = tree.nodes.items(comptime Few.field_of(kind));
                @field(amounts, @tagName(kind)) += @intFromBool(places[node] != none);
            }
        }

        fn subtract(amounts: *Amounts, other: Amounts) void {
            inline for (@typeInfo(Amounts).@"struct".field_names) |name| {
                @field(amounts, name) -= @field(other, name);
            }
        }
    };

    pub const Error = error{Refused};

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Update {
        var builder: Builder = try .init(allocator, .{
            .elements = limits.descriptions,
            .text_size = limits.text_size,
            .keys = limits.keys,
            .text_parts = limits.text_parts,
            .scrolls = limits.scrolls,
            .paints = limits.paints,
            .grids = limits.grids,
            .drawings = limits.drawings,
            .drawing_words = limits.drawing_words,
            .said = limits.said,
        });
        errdefer builder.deinit(allocator);
        const items = try stdx.reserve(allocator, Item, limits.descriptions);
        errdefer stdx.release(allocator, items);
        const views = try stdx.reserve(allocator, Described, limits.views);
        errdefer stdx.release(allocator, views);
        const released = try stdx.reserve(allocator, u32, limits.nodes);
        errdefer stdx.release(allocator, released);
        const leaving = try stdx.reserve(allocator, u32, limits.views);
        errdefer stdx.release(allocator, leaving);
        const returning = try stdx.reserve(allocator, Returning, limits.views);
        errdefer stdx.release(allocator, returning);
        const forgotten = try stdx.reserve(allocator, u32, limits.views);
        errdefer stdx.release(allocator, forgotten);
        var table: Table = try .init(allocator, limits.nodes);
        errdefer table.deinit(allocator);
        const glyphs = try stdx.reserve(allocator, text_zig.Glyph, limits.glyphs);
        errdefer stdx.release(allocator, glyphs);
        const spans = try stdx.reserve(allocator, text_zig.Span, limits.text_parts);
        errdefer stdx.release(allocator, spans);
        const sections_max = text_zig.blocks_for(limits.glyphs);
        const sections = try stdx.reserve(allocator, sections_zig.New, sections_max);
        errdefer stdx.release(allocator, sections);
        return .{
            .builder = builder,
            .items = items,
            .views = views,
            .released = released,
            .leaving = leaving,
            .returning = returning,
            .forgotten = forgotten,
            .table = table,
            .glyphs = glyphs,
            .spans = spans,
            .sections = sections,
            .changed = try stdx.reserve(allocator, ChangedText, limits.texts),
        };
    }

    pub fn deinit(update: *Update, allocator: std.mem.Allocator) void {
        update.builder.deinit(allocator);
        stdx.release(allocator, update.items);
        stdx.release(allocator, update.views);
        stdx.release(allocator, update.released);
        stdx.release(allocator, update.leaving);
        stdx.release(allocator, update.returning);
        stdx.release(allocator, update.forgotten);
        update.table.deinit(allocator);
        stdx.release(allocator, update.glyphs);
        stdx.release(allocator, update.spans);
        stdx.release(allocator, update.sections);
        stdx.release(allocator, update.changed);
        update.* = undefined;
    }

    /// Between frames there is nothing to release, and `reading.zig` has room there for one number
    /// for each node.
    pub fn element_of(update: *Update) []u32 {
        update.released_count = 0;
        return update.released;
    }

    pub fn element_of_const(update: *const Update) []const u32 {
        assert(update.released_count == 0);
        return update.released;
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
            has_same_rows: bool,
        },
    ) Error!void {
        update.builder.clear();
        update.builder.focus = options.focus;
        update.builder.composing = options.composed;
        update.builder.scrolls = &tree.scrolls;
        update.builder.window_height = options.window_height;
        update.builder.has_same_rows = options.has_same_rows;
        update.views_count = 0;
        update.opening_count = 0;
        update.released_count = 0;
        update.leaving_count = 0;
        update.returning_count = 0;
        update.forgotten_count = 0;
        update.kept_next = tree.kept_oldest;
        update.leaving_next = 0;
        update.looked_count = 0;
        update.closing = .{};
        update.few = .{};
        update.glyphs_count = 0;
        update.sections_count = 0;
        update.changed_count = 0;
        update.text_maker = options.text_maker;
        update.epoch += 1;
        update.table.begin(tree.node_slots.used());

        const root_stays = tree.root != none and
            std.meta.eql(tree.views[tree.root].handle, options.root);
        if (!root_stays) {
            if (tree.root != none) update.leave_out(tree, tree.views[tree.root].root);
            if (tree.root != none) update.close(tree, tree.root);
            update.forget_if_away(tree, options.root);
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
            if (view.closing == update.epoch or view.leaving == update.epoch) continue;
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
                update.closing.text_parts += tree.texts.parts_of(slot);
                if (written) |text| {
                    item.rest.keeps_text = tree.texts.is_same(slot, .of(text));
                    if (item.rest.keeps_text) continue;
                }
                update.closing.texts += 1;
            }
            const text = written orelse {
                if (slot != none) update.closing.text_blocks += tree.texts.blocks_of(slot);
                continue;
            };
            const composed = update.composed_of(text);
            var kept: sections_zig.Kept = .{ .to = @intCast(text.bytes.len) };
            if (slot != none) kept = tree.texts.kept_in(slot, composed);
            update.closing.text_blocks += kept.blocks_released;
            if (update.changed_count == update.changed.len) {
                return update.refuse_full(view.handle, .{
                    .pool = .texts,
                    .capacity = @intCast(update.changed.len),
                    .requested = @intCast(update.changed.len + 1),
                });
            }
            const first = update.sections_count;
            const size_min = tree.texts.section_size_min;
            update.compose_sections(composed, kept, size_min) catch
                return update.refuse_full(view.handle, .{
                    .pool = .glyphs,
                    .capacity = @intCast(update.glyphs.len),
                    .requested = @intCast(update.glyphs.len + 1),
                });
            item.changed = update.changed_count;
            update.changed_count += 1;
            update.changed[item.changed] = .{
                .first = first,
                .count = update.sections_count - first,
                .kept = .{ kept.start, kept.end },
            };
        }
    }

    /// The glyphs of the bytes that no section has.
    fn compose_sections(
        update: *Update,
        written: text_zig.Written,
        kept: sections_zig.Kept,
        size_min: u32,
    ) error{GlyphsFull}!void {
        const maker = update.text_maker orelse @panic("a text was described without fonts");
        var start = kept.from;
        while (start < kept.to) {
            const end = sections_zig.end_of(written.bytes, start, kept.to, size_min);
            const room = update.glyphs[update.glyphs_count..];
            const count = try maker.compose(maker.context, .{
                .bytes = written.bytes[start..end],
                .family = written.family,
                .spans = sections_zig.spans_in(written.spans, start, end),
                .base = start,
                .spacing = written.spacing,
            }, room);
            // Then there are never more sections than blocks of glyphs.
            assert(count > 0 and count <= room.len);
            if (update.sections_count == update.sections.len) return error.GlyphsFull;
            update.sections[update.sections_count] = .{
                .key = sections_zig.key_of(written, start, end),
                .size = end - start,
                .glyphs_first = update.glyphs_count,
                .glyphs_count = count,
            };
            update.sections_count += 1;
            update.glyphs_count += count;
            start = end;
        }
    }

    fn sections_of(update: *const Update, item: *const Item) []const sections_zig.New {
        const changed = &update.changed[item.changed];
        return update.sections[changed.first..][0..changed.count];
    }

    /// Only what changes the glyphs.
    fn composed_of(update: *Update, text: texts_zig.Text) text_zig.Written {
        const family = text.style.family;
        var count: u32 = 0;
        for (text.parts) |*part| {
            if (!part.is_shaped_apart()) continue;
            // There are as many spans as parts may be described.
            update.spans[count] = .{
                .start = part.start,
                .end = part.end,
                .family = part.family orelse family,
                .scale = part.scale,
            };
            count += 1;
        }
        return .{
            .bytes = text.bytes,
            .family = family,
            .spans = update.spans[0..count],
            .spacing = texts_zig.spacing_of(text.style),
        };
    }

    fn is_less_deep(tree: *Tree, left: u32, right: u32) bool {
        if (tree.views[left].depth != tree.views[right].depth) {
            return tree.views[left].depth < tree.views[right].depth;
        }
        // The order of the marks must not reach the result.
        return left < right;
    }

    const Request = struct { handle: stdx.Handle, slot: u32, mount: u32, depth: u32 };

    fn describe(update: *Update, tree: *Tree, source: Source, view: Request) Error!void {
        const is_new = view.slot == none;
        update.opening_count += @intFromBool(is_new);
        const views_max: u32 = @intCast(tree.views.len);
        var views_open = tree.view_slots.used() - update.closing.views + update.opening_count;
        while (views_open > views_max) {
            views_open -= (update.forget_next(tree) orelse break).views;
        }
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
        var inner_count: u32 = 0;
        var is_tied = false;
        for (builder.described[builder.first..builder.count]) |*item| {
            const is_right = switch (item.kind.name) {
                .plain => true,
                .grid => builder.grids[item.kind.index].is_right(),
                .drawing => !builder.drawings[item.kind.index].is_wrong,
            };
            const is_wrong = item.kind.has_wrong_style or !is_right;
            if (is_wrong or !numbers.are_right_but_style(&item.element)) {
                update.refusal = .{ .view = view.handle, .cause = .wrong_number };
                return error.Refused;
            }
            shape_count += @intFromBool(needs_shape(item));
            inner_count += @intFromBool(item.element.view != null);
            is_tied = is_tied or ties(&item.element);
            update.few.scrolls += @intFromBool(item.element.scroll != null);
            inline for (Few.kinds) |kind| {
                @field(update.few, @tagName(kind)) += @intFromBool(Few.is_in(kind, item));
            }
            check_use(&item.element);
            if (item.parent == none) continue;
            const outer = &builder.described[item.parent].element;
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
            .inner_count = inner_count,
            .is_tied = is_tied,
        };
        update.views_count += 1;
    }

    fn refuse_description(update: *Update, view: stdx.Handle) Error {
        const builder = &update.builder;
        const capacity = switch (builder.full) {
            .text_size => builder.bytes.len,
            .keys => builder.keys.len,
            .text_parts => builder.parts.len,
            .scrolls => builder.scrolling.len,
            .paints => builder.paints.len,
            .grids => builder.grids.len,
            .drawings => builder.drawings.len,
            .drawing_words => builder.words.len,
            else => builder.described.len,
        };
        return update.refuse_full(view, .{
            .pool = builder.full,
            .capacity = @intCast(capacity),
            .requested = @intCast(capacity + 1),
        });
    }

    /// Views shown for the first time by the ones described so far, and by those in turn.
    fn describe_new(update: *Update, tree: *Tree, source: Source, depth_max: u32) Error!void {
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
                if (update.find_away(tree, handle, outer.depth + 1)) |slot| {
                    const back: Returning = .{ .slot = slot, .mount = @intCast(index) };
                    try update.bring_back(tree, source, back);
                    continue;
                }
                try update.describe(tree, source, .{
                    .handle = handle,
                    .slot = none,
                    .mount = @intCast(index),
                    .depth = outer.depth + 1,
                });
            }
        }
    }

    /// A view that is kept, or that has just been left out, and that can go on at that depth. If it
    /// is there but cannot be used, it is forgotten, so that it can be opened again.
    fn find_away(update: *Update, tree: *Tree, handle: stdx.Handle, depth: u32) ?u32 {
        const slot = tree.find(handle) orelse return null;
        const view = tree.views[slot];
        if (!update.is_away(view)) return null;
        // Inside another one that is away, it would be in two places if that one came back.
        const is_outermost = update.outermost(tree, slot) == slot;
        if (is_outermost and view.depth == depth) return slot;
        update.forget_if_away(tree, handle);
        return null;
    }

    fn is_away(update: *const Update, view: tree_zig.View) bool {
        if (view.closing == update.epoch or view.returning == update.epoch) return false;
        return view.is_kept or view.leaving == update.epoch;
    }

    /// The one that left, or was kept, with this one inside.
    fn outermost(update: *const Update, tree: *const Tree, start: u32) u32 {
        var slot = start;
        while (tree.views[slot].leaves != update.epoch and tree.views[slot].mount != none) {
            slot = tree.nodes.items(.owner)[tree.views[slot].mount];
        }
        return slot;
    }

    /// Only what changed while nobody showed it is described, from the outside in.
    fn bring_back(update: *Update, tree: *Tree, source: Source, back: Returning) Error!void {
        update.returning[update.returning_count] = back;
        update.returning_count += 1;
        var stamping = tree.views_inside(back.slot);
        while (stamping.next()) |slot| tree.views[slot].returning = update.epoch;
        var inside = tree.views_inside(back.slot);
        while (inside.next()) |slot| {
            const view = tree.views[slot];
            // Not one that was left out by another one described here.
            if (!view.is_marked or view.returning != update.epoch) continue;
            try update.describe(tree, source, .{
                .handle = view.handle,
                .slot = slot,
                .mount = none,
                .depth = view.depth,
            });
            update.match_view(tree, update.views[update.views_count - 1]);
        }
    }

    /// True when the view can be kept, with all that it has inside.
    fn leave(update: *Update, tree: *Tree, slot: u32) bool {
        var looking = tree.views_inside(slot);
        while (looking.next()) |inner| if (tree.views[inner].is_tied) return false;
        var inside = tree.views_inside(slot);
        while (inside.next()) |inner| {
            tree.views[inner].leaving = update.epoch;
            tree.views[inner].returning = 0;
        }
        tree.views[slot].leaves = update.epoch;
        update.leaving[update.leaving_count] = slot;
        update.leaving_count += 1;
        return true;
    }

    fn forget_if_away(update: *Update, tree: *Tree, handle: stdx.Handle) void {
        const slot = tree.find(handle) orelse return;
        if (!update.is_away(tree.views[slot])) return;
        _ = update.forget(tree, update.outermost(tree, slot));
    }

    /// The one that nobody shows since longest ago. Null when there is none left.
    fn forget_next(update: *Update, tree: *Tree) ?Amounts {
        while (update.kept_next != none) {
            const slot = update.kept_next;
            update.kept_next = tree.views[slot].newer;
            update.looked_count += 1;
            if (update.is_away(tree.views[slot])) return update.forget(tree, slot);
        }
        while (update.leaving_next < update.leaving_count) {
            const left = update.leaving[update.leaving_next];
            update.leaving_next += 1;
            update.looked_count += 1;
            if (update.is_away(tree.views[left])) return update.forget(tree, left);
        }
        return null;
    }

    /// What that gives back.
    fn forget(update: *Update, tree: *Tree, slot: u32) Amounts {
        const before = update.closing;
        // One that has just been left out is still in its place, and goes with what was around it.
        if (tree.views[slot].leaves != update.epoch) {
            update.forgotten[update.forgotten_count] = slot;
            update.forgotten_count += 1;
        }
        update.close(tree, slot);
        var walk: Walk = .{ .tree = tree, .root = tree.views[slot].root };
        while (walk.next()) |node| {
            update.count_closing(tree, node);
            const mounted = tree.nodes.items(.mounted)[node];
            if (mounted != none) update.close(tree, mounted);
        }
        var freed = update.closing;
        freed.subtract(before);
        return freed;
    }

    /// Finds the node of each element of a view that was already open, and what nobody claims.
    fn match_view(update: *Update, tree: *Tree, view: Described) void {
        assert(view.slot != none);
        const elements = update.builder.described[view.first..][0..view.count];
        const items = update.items;
        const root = tree.views[view.slot].root;
        const root_stays = identity_of(&elements[0].element).eql(.of_node(tree, root));
        if (!root_stays) return update.leave_out(tree, root);
        update.keep(tree, view.first, root);
        for (elements[1..], view.first + 1..) |*item, index| {
            if (items[item.parent].node == none) continue;
            const node = update.find_child(tree, &items[item.parent], &item.element);
            if (node != none) update.keep(tree, @intCast(index), node);
        }
        for (elements, items[view.first..][0..view.count]) |*element, item| {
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
    fn find_child(update: *Update, tree: *const Tree, parent: *Item, element: *const Kept) u32 {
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
        if (!parent.rest.is_indexed) {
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
                update.table.put(tree, child);
            }
            parent.rest.is_indexed = true;
        }
        const child = update.table.get(tree, parent.node, identity);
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
            update.count_closing(tree, node);
            const mounted = tree.nodes.items(.mounted)[node];
            if (mounted == none) continue;
            walk.skips = update.leave(tree, mounted);
            if (!walk.skips) update.close(tree, mounted);
        }
    }

    fn count_closing(update: *Update, tree: *const Tree, node: u32) void {
        update.closing.nodes += 1;
        const text = tree.nodes.items(.text)[node];
        if (text != none) {
            update.closing.texts += 1;
            update.closing.text_blocks += tree.texts.blocks_of(text);
            update.closing.text_parts += tree.texts.parts_of(text);
        }
        update.closing.scrolls += @intFromBool(tree.nodes.items(.scroll)[node] != none);
        inline for (Few.kinds) |kind| {
            const place = tree.nodes.items(comptime Few.field_of(kind))[node];
            @field(update.closing, @tagName(kind)) += @intFromBool(place != none);
        }
        const drawing = tree.nodes.items(.drawing)[node];
        if (drawing != none) {
            update.closing.drawings += 1;
            update.closing.drawing_words += tree.drawings.count_of(drawing);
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

    pub fn validate(update: *Update, tree: *Tree) Error!void {
        update.expected = .{
            .nodes = tree.node_slots.used(),
            .views = tree.view_slots.used(),
            .blocks = tree.block_slots.used(),
            .texts = tree.texts.slots.used(),
            .text_blocks = tree.texts.blocks_used(),
            .text_parts = tree.texts.parts_used(),
            .scrolls = tree.scrolls.used_count,
            .drawings = tree.drawings.used_count,
            .drawing_words = tree.drawings.words_used,
        };
        inline for (Few.kinds) |kind| {
            @field(update.expected, @tagName(kind)) = tree.few.used(kind);
        }
        update.expected.subtract(update.closing);
        update.expected.views += update.opening_count;
        assert(update.expected.views <= tree.views.len);
        for (update.described()) |view| {
            if (view.slot != none) update.expected.blocks -= tree.views[view.slot].block_count;
        }
        var had: Amounts = .{};
        for (update.described()) |view| {
            for (update.items[view.first..][0..view.count]) |item| {
                if (item.node == none) {
                    update.expected.nodes += 1;
                } else had.add_few_of(tree, item.node);
            }
            update.expected.blocks += tree_zig.blocks_for(view.shape_count);
            try update.fit(tree, view.handle, .nodes);
            try update.fit(tree, view.handle, .blocks);
        }
        try update.validate_texts(tree);
        update.expected.subtract(had);
        try update.validate_few(tree, .scrolls);
        inline for (Few.kinds) |kind| {
            try update.validate_few(tree, @field(std.meta.FieldEnum(Amounts), @tagName(kind)));
        }
        try update.validate_drawings(tree);
    }

    /// The ones of what is described again are all written again, so they leave before any enters.
    fn validate_drawings(update: *Update, tree: *Tree) Error!void {
        const kept = tree.nodes.items(.drawing);
        for (update.described()) |view| {
            for (update.items[view.first..][0..view.count]) |item| {
                if (item.node == none or kept[item.node] == none) continue;
                update.expected.drawings -= 1;
                update.expected.drawing_words -= tree.drawings.count_of(kept[item.node]);
            }
        }
        for (update.described()) |view| {
            for (update.builder.described[view.first..][0..view.count]) |item| {
                const index = item.kind.drawing() orelse continue;
                update.expected.drawings += 1;
                update.expected.drawing_words += update.builder.drawings[index].count;
            }
            try update.fit(tree, view.handle, .drawings);
            try update.fit(tree, view.handle, .drawing_words);
        }
    }

    /// Forgets views that nobody shows until there is room. If there is none without them either,
    /// the frame is refused.
    fn fit(
        update: *Update,
        tree: *Tree,
        view: stdx.Handle,
        comptime pool: std.meta.FieldEnum(Amounts),
    ) Error!void {
        const scale = if (pool == .text_blocks) text_zig.glyphs_per_block else 1;
        const capacity = capacity_of(tree, pool);
        const requested = &@field(update.expected, @tagName(pool));
        while (requested.* > capacity) {
            const freed = update.forget_next(tree) orelse return update.refuse_full(view, .{
                .pool = if (pool == .text_blocks) .glyphs else @field(FramePool, @tagName(pool)),
                .capacity = capacity * scale,
                .requested = requested.* * scale,
            });
            update.expected.subtract(freed);
        }
    }

    fn capacity_of(tree: *const Tree, comptime pool: std.meta.FieldEnum(Amounts)) u32 {
        return @intCast(switch (pool) {
            .nodes => tree.nodes.len,
            .views => tree.views.len,
            .blocks => tree.block_next.len,
            .texts => tree.texts.entries.len,
            .text_blocks => tree.texts.glyphs.blocks.len,
            .text_parts => tree.texts.parts.parts.len,
            .scrolls => tree.scrolls.entries.len,
            inline .keys, .paints, .grids => |few| @field(tree.few, @tagName(few)).items.len,
            .drawings => tree.drawings.entries_max(),
            .drawing_words => tree.drawings.words_max(),
        });
    }

    /// Of something that few elements have. All of it was counted while it was described.
    fn validate_few(
        update: *Update,
        tree: *Tree,
        comptime pool: std.meta.FieldEnum(Amounts),
    ) Error!void {
        const count = &@field(update.expected, @tagName(pool));
        const asked = @field(update.few, @tagName(pool));
        if (count.* + asked <= capacity_of(tree, pool)) {
            count.* += asked;
            return;
        }
        // What is kept has to go, or it does not fit, and then somebody has to know which view asks
        // for too much.
        const kind: ?Few.Kind = comptime std.meta.stringToEnum(Few.Kind, @tagName(pool));
        for (update.described()) |view| {
            for (update.builder.described[view.first..][0..view.count]) |*item| {
                const scrolls = item.element.scroll != null;
                count.* += @intFromBool(if (kind) |few| Few.is_in(few, item) else scrolls);
            }
            try update.fit(tree, view.handle, pool);
        }
    }

    fn validate_texts(update: *Update, tree: *Tree) Error!void {
        for (update.described()) |view| {
            const elements = update.builder.described[view.first..][0..view.count];
            for (elements, update.items[view.first..][0..view.count]) |element, item| {
                const text = element.element.text orelse continue;
                update.expected.text_parts += @intCast(text.parts.len);
                if (item.rest.keeps_text) continue;
                update.expected.texts += 1;
                for (update.sections_of(&item)) |section| {
                    update.expected.text_blocks += text_zig.blocks_for(section.glyphs_count);
                }
            }
            try update.fit(tree, view.handle, .texts);
            try update.fit(tree, view.handle, .text_blocks);
            try update.fit(tree, view.handle, .text_parts);
        }
    }

    // Commit: cannot fail.

    /// True when something has to be laid out again.
    pub fn commit(update: *Update, tree: *Tree, engine: *layout.Engine) bool {
        update.changes_stops = update.leaving_count > 0 or update.released_count > 0 or
            update.forgotten_count > 0 or update.returning_count > 0;
        for (tree.marked[0..tree.marked_count]) |slot| {
            const view = &tree.views[slot];
            // What leaves without having been asked is asked when it comes back.
            if (!update.is_away(view.*)) view.is_marked = false;
        }
        tree.marked_count = 0;
        for (update.described()) |view| {
            if (view.slot != none) tree.views[view.slot].is_marked = false;
        }
        for (update.leaving[0..update.leaving_count]) |slot| {
            if (tree.views[slot].closing != update.epoch) tree.detach(slot);
        }
        const root_closes = tree.root != none and tree.views[tree.root].closing == update.epoch;
        const root_old = tree.root;
        for (update.released[0..update.released_count]) |node| tree.release_subtree(node);
        // The view of the window has no node around it that closes it.
        if (root_closes) tree.close_view(root_old);
        for (update.forgotten[0..update.forgotten_count]) |slot| tree.forget_kept(slot);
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
                update.changes_stops = true;
            }
            update.write_view(tree, engine, view.*);
            tree.resize_shapes(&tree.views[view.slot], view.shape_count);
            tree.views[view.slot].inner_count = view.inner_count;
            tree.views[view.slot].is_tied = view.is_tied;
        }
        for (update.returning[0..update.returning_count]) |back| {
            tree.attach(back.slot, update.items[back.mount].node);
        }
        for (update.leaving[0..update.leaving_count]) |slot| {
            if (update.is_away(tree.views[slot])) tree.keep_view(slot);
        }
        assert(tree.node_slots.used() == update.expected.nodes);
        assert(tree.view_slots.used() == update.expected.views);
        assert(tree.block_slots.used() == update.expected.blocks);
        assert(tree.texts.slots.used() == update.expected.texts);
        inline for (Few.kinds) |kind| {
            assert(tree.few.used(kind) == @field(update.expected, @tagName(kind)));
        }
        assert(tree.scrolls.used_count == update.expected.scrolls);
        assert(tree.drawings.used_count == update.expected.drawings);
        assert(tree.drawings.words_used == update.expected.drawing_words);
        assert(tree.texts.blocks_used() == update.expected.text_blocks);
        assert(tree.texts.parts_used() == update.expected.text_parts);
        return update.mark_layout(tree, engine);
    }

    /// The texts that end or change, the keys, scrolls, paints and grids that end, and all the
    /// drawings, in the nodes that stay. The others went with their nodes.
    fn release_parts(update: *Update, tree: *Tree, view: Described) void {
        const elements = update.builder.described[view.first..][0..view.count];
        for (elements, update.items[view.first..][0..view.count]) |*element, *item| {
            if (item.node == none) continue;
            inline for (Few.kinds) |kind| {
                const place = &tree.nodes.items(comptime Few.field_of(kind))[item.node];
                if (!Few.is_in(kind, element) and place.* != none) {
                    tree.few.release(kind, place.*);
                    place.* = none;
                    // The cells of a grid are of the layout, and the others only of what is seen.
                    if (kind == .grids) item.rest.needs_layout = true;
                    if (kind == .keys) update.changes_stops = true;
                }
            }
            const scroll = &tree.nodes.items(.scroll)[item.node];
            if (element.element.scroll == null and scroll.* != none) {
                tree.scrolls.release(scroll.*);
                scroll.* = none;
            }
            const drawing = &tree.nodes.items(.drawing)[item.node];
            if (drawing.* != none) {
                tree.drawings.release(drawing.*);
                drawing.* = none;
            }
        }
        for (elements, update.items[view.first..][0..view.count]) |element, *item| {
            if (item.node == none) continue;
            const slot = &tree.nodes.items(.text)[item.node];
            if (slot.* == none) continue;
            if (item.rest.keeps_text) {
                tree.texts.release_parts(slot.*);
                continue;
            }
            if (element.element.text != null) {
                const kept = update.changed[item.changed].kept;
                tree.texts.cut(slot.*, kept[0], kept[1]);
                continue;
            }
            tree.texts.release(slot.*);
            slot.* = none;
            item.rest.needs_layout = true;
        }
    }

    /// The text of one element, once its node is known.
    fn write_text(update: *const Update, tree: *Tree, index: u32) void {
        const text = update.builder.described[index].element.text orelse return;
        const item = &update.items[index];
        const slot = &tree.nodes.items(.text)[item.node];
        const maker = update.text_maker.?;
        const family = text.style.family;
        // A text that stays has the same family, so what it is cut with is the same too.
        const known = if (item.rest.keeps_text) tree.texts.entries[slot.*].ellipsis else null;
        const is_cut = text.style.has_ellipsis;
        const ellipsis = if (is_cut) known orelse maker.ellipsis(maker.context, family) else null;
        if (item.rest.keeps_text) {
            if (tree.texts.restyle(slot.*, text, ellipsis)) item.rest.needs_layout = true;
            return;
        }
        const new: texts_zig.Texts.New = .{
            .written = text,
            .sections = update.sections_of(item),
            .glyphs = update.glyphs,
            .measures = maker.measures(maker.context, family),
            .ellipsis = ellipsis,
        };
        if (slot.* == none) slot.* = tree.texts.add(new) else tree.texts.fill(slot.*, new);
        item.rest.needs_layout = true;
    }

    fn write_view(update: *Update, tree: *Tree, engine: *layout.Engine, view: Described) void {
        const elements = update.builder.described[view.first..][0..view.count];
        const nodes = tree.nodes;
        for (elements, view.first..) |*described_item, index| {
            const item = &update.items[index];
            const element = &described_item.element;
            const is_new = item.node == none;
            if (is_new) {
                item.node = create_node(tree, view.slot, element, update.epoch);
                engine.reset(item.node);
                item.rest.needs_layout = true;
                update.changes_stops = true;
            } else {
                update.write_again(tree, engine, item, element);
            }
            update.write_text(tree, @intCast(index));
            if (element.keys) |keys| {
                if (write_keys(tree, item.node, keys)) update.changes_stops = true;
            }
            if (element.paint) |paint| write_paint(tree, item.node, paint.*);
            if (described_item.kind.grid()) |at| {
                const grid = &update.builder.grids[at];
                if (write_grid(tree, item.node, grid)) item.rest.needs_layout = true;
            }
            if (described_item.kind.drawing()) |at| {
                const drawing = update.builder.drawings[at];
                const slot = tree.drawings.add(drawing, update.builder.words);
                nodes.items(.drawing)[item.node] = slot;
            }
            const is_kept_another_way = engine.keep_start(
                tree.links(),
                item.node,
                if (element.scroll) |scroll| .{
                    .horizontal = goes_along(scroll.axes, .across),
                    .vertical = goes_along(scroll.axes, .down),
                } else .{},
            );
            if (is_kept_another_way) item.rest.needs_layout = true;
            if (element.scroll) |scroll| {
                const id: ElementId = .{ .view = view.handle, .key = element.key };
                write_scroll(tree, item.node, id, scroll);
            }
            if (index > view.first) {
                const parent = &update.items[described_item.parent];
                if (link_child(tree, parent, item.node)) update.changes_stops = true;
                // A new node may have taken the slot of the one that was there. The link is then
                // the same and the child is not.
                parent.rest.needs_layout = parent.rest.needs_layout or is_new;
            } else if (is_new) {
                const mount = tree.views[view.slot].mount;
                tree.views[view.slot].root = item.node;
                nodes.items(.parent)[item.node] = mount;
                if (mount != none) nodes.items(.first_child)[mount] = item.node;
            }
        }
        for (elements, update.items[view.first..][0..view.count]) |*described_item, *item| {
            // What shows a view has that view as its child, whoever described it last.
            if (described_item.element.view != null) continue;
            if (end_children(tree, item)) update.changes_stops = true;
        }
    }

    /// An element that was there already.
    fn write_again(
        update: *Update,
        tree: *Tree,
        engine: *layout.Engine,
        item: *Item,
        element: *const Kept,
    ) void {
        const nodes = tree.nodes;
        const style = &nodes.items(.style)[item.node];
        // Most of them say what they said, and then nothing is written.
        if (!style.is_same(&element.style)) {
            const before = style.*;
            style.* = element.style;
            if (!std.meta.eql(before, element.style)) {
                item.rest.needs_layout = true;
                engine.mark_style(tree.links(), item.node, &before);
            }
        }
        const look = &nodes.items(.look)[item.node];
        const floated = look.floats;
        look.write(element);
        if (floated != look.floats) update.changes_stops = true;
        const on_click = &nodes.items(.on_click)[item.node];
        if (!std.meta.eql(on_click.*, element.on_click)) {
            update.changes_stops = true;
            on_click.* = element.on_click;
        }
    }

    /// Returns whether its stop is another one.
    fn write_keys(tree: *Tree, node: u32, keys: *const Keys) bool {
        const slot = &tree.nodes.items(.keys)[node];
        const is_new = slot.* == none;
        if (is_new) slot.* = tree.few.keys.slots.acquire();
        const kept = &tree.few.keys.items[slot.*].keys;
        const changes = is_new or !Stop.are_same(kept, keys);
        kept.* = keys.*;
        return changes;
    }

    fn write_paint(tree: *Tree, node: u32, paint: Paint) void {
        const slot = &tree.nodes.items(.paint)[node];
        if (slot.* == none) slot.* = tree.few.paints.slots.acquire();
        tree.few.paints.items[slot.*] = paint;
    }

    /// Returns whether it is another one.
    fn write_grid(tree: *Tree, node: u32, grid: *const layout.Grid) bool {
        const slot = &tree.nodes.items(.grid)[node];
        const is_new = slot.* == none;
        if (is_new) slot.* = tree.few.grids.slots.acquire();
        const kept = &tree.few.grids.items[slot.*];
        if (!is_new and std.meta.eql(kept.*, grid.*)) return false;
        kept.* = grid.*;
        return true;
    }

    fn write_scroll(tree: *Tree, node: u32, id: ElementId, scroll: *const Scroll) void {
        const slot = &tree.nodes.items(.scroll)[node];
        if (slot.* == none) slot.* = tree.scrolls.acquire(id, node);
        const entry = &tree.scrolls.entries[slot.*];
        entry.scroll = scroll.*;
        if (scroll.rows) |rows| if (rows.own) |own| {
            entry.measured.anchor = own.anchor;
            entry.measured.aim = own.aim;
        };
    }

    fn create_node(tree: *Tree, owner: u32, element: *const Kept, made: u64) u32 {
        const node = tree.node_slots.acquire();
        tree.nodes.set(node, .{
            .parent = none,
            .owner = owner,
            .key = element.key,
            .made = made,
            .style = element.style,
            .look = .from(element),
            .on_click = element.on_click,
        });
        return node;
    }

    /// Returns whether another one was there.
    fn link_child(tree: *Tree, parent: *Item, child: u32) bool {
        const nodes = tree.nodes;
        const link = if (parent.tail == none)
            &nodes.items(.first_child)[parent.node]
        else
            &nodes.items(.next_sibling)[parent.tail];
        const is_other = link.* != child;
        if (is_other) parent.rest.needs_layout = true;
        link.* = child;
        nodes.items(.parent)[child] = parent.node;
        parent.tail = child;
        return is_other;
    }

    /// Returns whether there were more.
    fn end_children(tree: *Tree, parent: *Item) bool {
        const link = if (parent.tail == none)
            &tree.nodes.items(.first_child)[parent.node]
        else
            &tree.nodes.items(.next_sibling)[parent.tail];
        const had_more = link.* != none;
        if (had_more) parent.rest.needs_layout = true;
        link.* = none;
        return had_more;
    }

    /// Only once all the links are final, because the engine follows them.
    fn mark_layout(update: *const Update, tree: *const Tree, engine: *layout.Engine) bool {
        const links = tree.links();
        var any = false;
        for (update.items[0..update.builder.count]) |item| {
            if (!item.rest.needs_layout) continue;
            engine.mark(links, item.node);
            any = true;
        }
        for (update.described()) |view| {
            const mount = tree.views[view.slot].mount;
            // The first element of the view may be another one, and then its parent has changed.
            const needs_layout = update.items[view.first].rest.needs_layout;
            if (mount != none and needs_layout) engine.mark(links, mount);
        }
        return any;
    }
};

fn needs_shape(described: *const element_zig.Described) bool {
    const element = &described.element;
    return Look.from(element).needs_shape(.{
        .has_handler = element.on_click != null,
        .has_view = element.view != null,
        .has_text = element.text != null,
        .has_keys = element.keys != null,
        .has_drawing = described.kind.name == .drawing,
    });
}

/// What the element has would come back with it: where it was, who has the focus, the caret.
fn ties(element: *const Kept) bool {
    if (element.keys != null or element.scroll != null) return true;
    const text = element.text orelse return false;
    const marks = text.marks orelse return false;
    return marks.caret != null;
}

/// The focus and the scroll find their element again by its key.
fn check_use(element: *const Kept) void {
    if (element.scroll != null) {
        if (element.key == 0) @panic("what scrolls has no key");
        const is_outside = element.view == null and element.text == null;
        if (!is_outside) @panic("what scrolls has to be around a view or a text, not be one");
    }
    const keys = element.keys orelse return;
    if (element.key == 0 and keys.takes_focus) @panic("what takes the focus has no key");
    if (element.key == 0 and keys.needs_key()) @panic("what hears something has no key");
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
fn identity_of(element: *const Kept) Identity {
    return .{ .key = element.key, .view = element.view };
}

/// Old children by parent and identity. Only used when their order changed, so that moving a row
/// of a long list does not compare every row with every other. Emptied by changing the epoch.
const Table = struct {
    /// Only the first `count` were ever written, and `size` of them are used in this frame.
    entries: []Entry,
    count: u32 = 0,
    size: u32 = 0,
    /// Its own one, and never zero.
    epoch: u32 = 0,

    const Entry = struct { node: u32, epoch: u32 };
    const size_min = 64;

    fn init(allocator: std.mem.Allocator, nodes_max: u32) std.mem.Allocator.Error!Table {
        // At most half full, so that a search always ends in an empty entry.
        const capacity = @max(size_min, std.math.ceilPowerOfTwoAssert(u32, nodes_max * 2));
        return .{ .entries = try stdx.reserve(allocator, Entry, capacity) };
    }

    /// Before each frame, with the nodes that there are: only those are looked up. A window with
    /// few elements then writes in little of the memory, whatever its limits are.
    fn begin(table: *Table, nodes_used: u32) void {
        table.size = @max(size_min, std.math.ceilPowerOfTwoAssert(u32, @max(nodes_used, 1) * 2));
        assert(table.size <= table.entries.len);
        table.epoch +%= 1;
        if (table.epoch == 0) {
            // The epochs start again, and the entries of the ones before must not be taken for new.
            table.count = 0;
            table.epoch = 1;
        }
        if (table.size <= table.count) return;
        @memset(table.entries[table.count..table.size], .{ .node = none, .epoch = 0 });
        table.count = table.size;
    }

    fn deinit(table: *Table, allocator: std.mem.Allocator) void {
        stdx.release(allocator, table.entries);
        table.* = undefined;
    }

    fn put(table: *Table, tree: *const Tree, node: u32) void {
        const parent = tree.nodes.items(.parent)[node];
        const entry = table.search(tree, parent, .of_node(tree, node));
        // Of two siblings with the same key, the first one counts.
        if (entry.epoch == table.epoch) return;
        entry.* = .{ .node = node, .epoch = table.epoch };
    }

    fn get(
        table: *Table,
        tree: *const Tree,
        parent: u32,
        identity: Identity,
    ) u32 {
        const entry = table.search(tree, parent, identity);
        return if (entry.epoch == table.epoch) entry.node else none;
    }

    /// The entry of that child, or the empty one where it would go.
    fn search(
        table: *Table,
        tree: *const Tree,
        parent: u32,
        identity: Identity,
    ) *Entry {
        const mask = table.size - 1;
        const start = identity.hash(parent);
        for (0..table.size) |step| {
            const entry = &table.entries[@intCast((start +% step) & mask)];
            if (entry.epoch != table.epoch) return entry;
            if (tree.nodes.items(.parent)[entry.node] != parent) continue;
            if (identity.eql(.of_node(tree, entry.node))) return entry;
        }
        @panic("the table of keys is full");
    }
};
