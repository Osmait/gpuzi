//! What has to be true of a `core.Frame`, given the picture that the model drew.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const model_zig = @import("frame_model.zig");
const Picture = model_zig.Picture;
const none = layout.none;

const Full = @FieldType(@FieldType(core.FrameRefusal, "cause"), "full");

fn capacity_of(limits: core.FrameLimits, pool: core.FramePool) u32 {
    return switch (pool) {
        .descriptions => limits.descriptions,
        .text_size => limits.text_size,
        .texts => limits.texts,
        .glyphs => limits.glyphs,
        .text_parts => limits.text_parts,
        .keys => limits.keys,
        .scrolls => limits.scrolls,
        .paints => limits.paints,
        .grids => limits.grids,
        .view_depth => limits.view_depth,
        .views => limits.views,
        .nodes => limits.nodes,
        .blocks => limits.blocks,
        .clips => scene.clip_depth_max,
        .primitives => limits.primitives,
        .hit_areas => limits.hit_areas,
    };
}

/// The refusal has to be true: that pool, with that capacity, and no more asked for than what the
/// window needs. False for descriptions and their bytes, which only who describes can judge: the
/// frame stops asking when there is no more room, so the total is not known.
pub fn check_full(full: Full, needs: model_zig.Needs, limits: core.FrameLimits) !bool {
    const capacity = capacity_of(limits, full.pool);
    if (full.capacity != capacity) return error.RefusalWithWrongCapacity;
    const needed = switch (full.pool) {
        .descriptions, .text_size => {
            if (full.requested != capacity + 1) return error.RefusalWithWrongRequest;
            return false;
        },
        .texts => needs.texts,
        .glyphs => needs.glyphs,
        .text_parts => needs.text_parts,
        .keys => needs.keys,
        // Nothing scrolls in that app. The system `scroll` does it.
        .scrolls => return error.RefusedWithRoom,
        .paints => needs.paints,
        .grids => needs.grids,
        .view_depth => needs.view_depth,
        .views => needs.views,
        .nodes => needs.nodes,
        .blocks => needs.blocks,
        .clips => needs.clips,
        .primitives => needs.primitives,
        .hit_areas => needs.hit_areas,
    };
    if (needed <= capacity) return error.RefusedWithRoom;
    if (full.requested <= capacity) return error.RefusalWithWrongRequest;
    if (full.requested > needed) return error.RefusalWithWrongRequest;
    return true;
}

/// A frame was accepted, so it has to fit.
pub fn check_fits(needs: model_zig.Needs, limits: core.FrameLimits) !void {
    const fits = needs.nodes <= limits.nodes and needs.views <= limits.views and
        needs.view_depth <= limits.view_depth and needs.blocks <= limits.blocks and
        needs.clips <= scene.clip_depth_max and needs.primitives <= limits.primitives and
        needs.hit_areas <= limits.hit_areas and needs.texts <= limits.texts and
        needs.keys <= limits.keys and needs.paints <= limits.paints and
        needs.grids <= limits.grids and
        needs.glyphs <= limits.glyphs and needs.text_parts <= limits.text_parts;
    if (!fits) return error.AcceptedWhenFull;
}

/// The scene and the hit areas, piece by piece and in order.
pub fn check_seen(frame: *const core.Frame, picture: *const Picture) !void {
    const primitives = frame.scene.items();
    if (primitives.len != picture.needs.primitives) return error.WrongPrimitiveCount;
    for (primitives, picture.primitives[0..primitives.len]) |primitive, expected| {
        if (!std.meta.eql(primitive, expected)) return error.WrongPrimitive;
    }
    if (frame.area_count != picture.needs.hit_areas) return error.WrongAreaCount;
    for (frame.areas[0..frame.area_count], picture.areas[0..frame.area_count]) |area, expected| {
        const box = area.box;
        const is_same = box.left == expected.left and box.top == expected.top and
            box.right == expected.right and box.bottom == expected.bottom and
            std.meta.eql(area.handler, expected.handler) and area.stop == expected.stop;
        if (!is_same) return error.WrongArea;
    }
    if (frame.stop_count != picture.needs.keys) return error.WrongStopCount;
    for (frame.stops[0..frame.stop_count], picture.stops[0..frame.stop_count]) |stop, expected| {
        if (!std.meta.eql(stop, expected)) return error.WrongStop;
    }
}

/// Every element has its node with the right links, and the pools hold those nodes, views and
/// blocks and no others.
pub fn check_tree(frame: *const core.Frame, picture: *const Picture) !void {
    const tree = &frame.tree;
    const kept = try count_kept(frame);
    const needs = picture.needs;
    if (tree.node_slots.used() != needs.nodes + kept.nodes) return error.NodesForgotten;
    if (tree.view_slots.used() != needs.views + kept.views) return error.ViewsForgotten;
    if (tree.block_slots.used() != needs.blocks + kept.blocks) return error.BlocksForgotten;
    // What hears the keyboard is never kept.
    if (tree.keyed_slots.used() != needs.keys) return error.KeysForgotten;
    if (tree.paint_slots.used() != needs.paints + kept.paints) return error.PaintsForgotten;
    if (tree.grid_slots.used() != needs.grids + kept.grids) return error.GridsForgotten;
    if (tree.texts.slots.used() != needs.texts + kept.texts) return error.TextsForgotten;
    const glyphs = (tree.texts.blocks_used() - kept.text_blocks) * 16;
    if (glyphs != needs.glyphs) return error.GlyphsForgotten;
    const parts = tree.texts.parts_used() - kept.text_parts;
    if (parts != needs.text_parts) return error.PartsForgotten;

    const Pair = struct { node: u32, expected: u32 };
    var waiting: [model_zig.nodes_max]Pair = undefined;
    waiting[0] = .{ .node = tree.views[tree.root].root, .expected = 0 };
    if (tree.nodes.items(.parent)[waiting[0].node] != none) return error.WrongLink;
    var count: u32 = 1;
    while (count > 0) {
        count -= 1;
        const pair = waiting[count];
        try check_node(frame, pair.node, picture, pair.expected);
        var child = tree.nodes.items(.first_child)[pair.node];
        var expected = picture.first_child[pair.expected];
        while (expected != none) : (expected = picture.next_sibling[expected]) {
            if (child == none) return error.WrongLink;
            if (tree.nodes.items(.parent)[child] != pair.node) return error.WrongLink;
            waiting[count] = .{ .node = child, .expected = expected };
            count += 1;
            child = tree.nodes.items(.next_sibling)[child];
        }
        if (child != none) return error.WrongLink;
    }
}

fn check_node(frame: *const core.Frame, node: u32, picture: *const Picture, at: u32) !void {
    const nodes = frame.tree.nodes;
    const element = picture.element[at];
    const look = nodes.items(.look)[node];
    const is_same = nodes.items(.key)[node] == element.key and
        std.meta.eql(nodes.items(.style)[node].unpack(), element.style) and
        std.meta.eql(nodes.items(.on_click)[node], element.on_click) and
        std.meta.eql(look.fill, element.fill) and look.radius == element.radius and
        look.border_width == element.border_width and look.clips == element.clips and
        std.meta.eql(look.border_color, element.border_color) and
        std.meta.eql(look.shadow, if (element.shadow.is_seen()) element.shadow else null) and
        look.turn == element.turn and
        look.pointer == element.pointer;
    if (!is_same) return error.WrongNode;
    if (!std.meta.eql(frame.engine.rects[node], picture.engine.rects[at])) {
        return error.WrongRect;
    }

    const owner = frame.tree.views[nodes.items(.owner)[node]];
    if (!std.meta.eql(owner.handle, picture.handles[picture.owner[at]])) return error.WrongView;
    const mounted = nodes.items(.mounted)[node];
    if ((mounted == none) != (picture.inner[at] == none)) return error.WrongView;
    if (mounted == none) return;
    const inner = frame.tree.views[mounted];
    if (!std.meta.eql(inner.handle, picture.handles[picture.inner[at]])) return error.WrongView;
    if (inner.mount != node or inner.is_kept) return error.WrongView;
    if (inner.root != nodes.items(.first_child)[node]) return error.WrongView;
    if (frame.tree.find(inner.handle) != mounted) return error.WrongView;
}

const Kept = struct {
    nodes: u32 = 0,
    views: u32 = 0,
    blocks: u32 = 0,
    texts: u32 = 0,
    text_blocks: u32 = 0,
    text_parts: u32 = 0,
    paints: u32 = 0,
    grids: u32 = 0,
};

/// What the views that nobody shows have, one node after another.
pub fn count_kept(frame: *const core.Frame) !Kept {
    const tree = &frame.tree;
    const nodes = tree.nodes;
    var kept: Kept = .{};
    var before: u32 = none;
    var first = tree.kept_oldest;
    while (first != none) : (first = tree.views[first].newer) {
        if (tree.views[first].older != before) return error.WrongKeptOrder;
        if (tree.views[first].mount != none) return error.KeptAndShown;
        before = first;
        var waiting: [model_zig.nodes_max]u32 = undefined;
        waiting[0] = tree.views[first].root;
        var count: u32 = 1;
        try add_kept(&kept, &tree.views[first]);
        while (count > 0) {
            count -= 1;
            const node = waiting[count];
            kept.nodes += 1;
            kept.paints += @intFromBool(nodes.items(.paint)[node] != none);
            kept.grids += @intFromBool(nodes.items(.grid)[node] != none);
            const text = nodes.items(.text)[node];
            if (text != none) {
                kept.texts += 1;
                kept.text_blocks += tree.texts.blocks_of(text);
                kept.text_parts += tree.texts.parts_of(text);
            }
            const mounted = nodes.items(.mounted)[node];
            if (mounted != none) try add_kept(&kept, &tree.views[mounted]);
            var child = nodes.items(.first_child)[node];
            while (child != none) : (child = nodes.items(.next_sibling)[child]) {
                waiting[count] = child;
                count += 1;
            }
        }
    }
    if (tree.kept_newest != before) return error.WrongKeptOrder;
    return kept;
}

fn add_kept(kept: *Kept, view: anytype) !void {
    if (!view.is_kept) return error.KeptAndShown;
    kept.views += 1;
    kept.blocks += view.block_count;
}

/// Two frames that show the same, however each one got there.
pub fn check_same(frame: *const core.Frame, other: *const core.Frame) !void {
    const primitives = std.mem.sliceAsBytes(frame.scene.items());
    if (!std.mem.eql(u8, primitives, std.mem.sliceAsBytes(other.scene.items()))) {
        return error.DiffersFromRebuild;
    }
    if (frame.area_count != other.area_count) return error.DiffersFromRebuild;
    const areas = other.areas[0..other.area_count];
    for (frame.areas[0..frame.area_count], areas) |area, rebuilt| {
        // Each one has its own nodes, and the system `hover` looks at who is under the mouse.
        var other_area = rebuilt;
        other_area.hovered = area.hovered;
        if (!std.meta.eql(area, other_area)) return error.DiffersFromRebuild;
    }
    if (frame.stop_count != other.stop_count) return error.DiffersFromRebuild;
    for (frame.stops[0..frame.stop_count], other.stops[0..frame.stop_count]) |stop, rebuilt| {
        if (!std.meta.eql(stop, rebuilt)) return error.DiffersFromRebuild;
    }
}
