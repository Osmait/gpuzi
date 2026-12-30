//! What hears the keyboard, in the order of the tab key. It is all that the tree has, also what
//! nobody sees, so it is apart from painting: what scrolls, or changes under the mouse, leaves it
//! as it is, and what is far away may be passed over by whoever paints.

const std = @import("std");
const floats_max = @import("tree_paint.zig").Painter.floats_max;
const answer_of = @import("tree_paint.zig").answer_of;
const index_of = @import("tree_paint.zig").index_of;
const ElementId = @import("keys.zig").ElementId;
const Stop = @import("keys.zig").Stop;
const tree_zig = @import("tree.zig");
const Cursor = tree_zig.Cursor;
const Shape = tree_zig.Shape;
const StopPlace = tree_zig.StopPlace;
const Tree = tree_zig.Tree;
const View = tree_zig.View;
const none = tree_zig.none;

/// Writes the stops of a view and of the ones inside it. The order is the one in which
/// `Painter.compose` would paint them if it passed over nothing.
pub const Gathering = struct {
    tree: *Tree,
    /// There is room for every one that the tree can have.
    list: []Stop,
    count: u32 = 0,
    /// Of the frame before. A view that is where it was is taken from it. The same as `list` when
    /// some views are written over what they had.
    last: ?[]const Stop,
    /// `View.touched` of the ones that have something new inside.
    touched: u64,
    /// As `Painter.floats`.
    floats: [floats_max]Float = undefined,
    float_count: u32 = 0,

    const Float = struct { slot: u32, keyed: u32 };

    pub fn everything(gathering: *Gathering) void {
        const tree = gathering.tree;
        gathering.start(.{ .slot = tree.root, .keyed = none });
        var index: u32 = 0;
        // The ones put aside inside of them come after the rest.
        while (index < gathering.float_count) : (index += 1) {
            gathering.start(gathering.floats[index]);
        }
    }

    fn start(gathering: *Gathering, float: Float) void {
        gathering.tree.views[float.slot].stops = .{
            .is_known = true,
            .first = gathering.count,
            .keyed = float.keyed,
            .keyed_index = index_of(gathering.tree, float.keyed),
        };
        gathering.inside(float.slot);
    }

    /// The view knows already what is around it.
    pub fn inside(gathering: *Gathering, outermost: u32) void {
        const tree = gathering.tree;
        var slot = outermost;
        var cursor = tree.first_shape(slot);
        // Every turn advances one cursor or leaves one view.
        while (true) {
            const view = &tree.views[slot];
            if (cursor.index == view.shape_count) {
                view.stops.count = gathering.count - view.stops.first;
                if (slot == outermost) return;
                cursor = view.stops.back;
                slot = tree.nodes.items(.owner)[view.mount];
                if (view.stops.holds_float) tree.views[slot].stops.holds_float = true;
                continue;
            }
            const shape = cursor.shape(tree);
            cursor.advance(tree);
            if (gathering.put_aside(view, shape)) continue;
            if (tree.nodes.items(.keys)[shape.node] != none) gathering.add(view, shape);
            const mounted = tree.nodes.items(.mounted)[shape.node];
            if (mounted == none) continue;
            if (gathering.pass(&tree.views[mounted], &view.stops, shape, cursor)) continue;
            slot = mounted;
            cursor = tree.first_shape(slot);
        }
    }

    /// As `Painter.put_aside`.
    fn put_aside(gathering: *Gathering, view: *View, shape: *const Shape) bool {
        const tree = gathering.tree;
        if (!tree.floats(shape.node)) return false;
        view.stops.holds_float = true;
        if (gathering.float_count == floats_max) return false;
        gathering.floats[gathering.float_count] = .{
            .slot = tree.nodes.items(.mounted)[shape.node],
            .keyed = if (shape.keyed == none) view.stops.keyed else shape.keyed,
        };
        gathering.float_count += 1;
        return true;
    }

    /// True when there is nothing to look at inside of it.
    fn pass(
        gathering: *Gathering,
        inner: *View,
        outer: *const StopPlace,
        shape: *const Shape,
        back: Cursor,
    ) bool {
        const tree = gathering.tree;
        const was = inner.stops;
        const place = &inner.stops;
        const handler = if (shape.handler == none) outer.handler else shape.handler;
        const keyed = if (shape.keyed == none) outer.keyed else shape.keyed;
        place.* = .{
            .is_known = true,
            .first = gathering.count,
            .keyed = keyed,
            .keyed_index = index_of(tree, keyed),
            .handler = handler,
            .answer = answer_of(tree, handler),
            .back = back,
        };
        if (inner.keyed_count == 0 and inner.inner_count == 0) return true;
        const last = gathering.last orelse return false;
        if (inner.touched == gathering.touched) return false;
        if (!was.is_like(place)) return gathering.take_moved(inner, &was, last);
        if (last.ptr != gathering.list.ptr) {
            const taken = last[was.first..][0..was.count];
            @memcpy(gathering.list[place.first..][0..taken.len], taken);
        }
        place.count = was.count;
        gathering.count += was.count;
        return true;
    }

    /// The same stops, further on in the list or closer to its start. Each one says which is around
    /// it by its place there, so that moves too.
    fn take_moved(
        gathering: *Gathering,
        inner: *View,
        was: *const StopPlace,
        last: []const Stop,
    ) bool {
        const place = &inner.stops;
        // The views inside would have to move theirs, and over the same list some are gone already.
        if (inner.inner_count != 0 or last.ptr == gathering.list.ptr) return false;
        if (!was.is_like_from(place)) return false;
        const few = gathering.tree.few.keys.items;
        const list = gathering.list[place.first..][0..was.count];
        for (last[was.first..][0..was.count], list, place.first..) |*old, *stop, index| {
            stop.* = old.*;
            stop.outer = if (old.outer == was.keyed_index)
                place.keyed_index
            else
                old.outer - was.first + place.first;
            few[old.keyed_slot].index = @intCast(index);
        }
        place.count = was.count;
        gathering.count += was.count;
        return true;
    }

    /// What is around it is already in the list.
    fn add(gathering: *Gathering, view: *const View, shape: *const Shape) void {
        const tree = gathering.tree;
        const place = &view.stops;
        const node = shape.node;
        const keyed = tree.keyed_of(node);
        keyed.index = gathering.count;
        gathering.count += 1;
        const outer = if (keyed.outer == none) place.keyed else keyed.outer;
        const id: ElementId = .{ .view = view.handle, .key = tree.nodes.items(.key)[node] };
        const clicked = if (shape.handler == none) place.handler else shape.handler;
        const on_click = answer_of(tree, clicked);
        gathering.list[keyed.index].write(id, .{
            .node = node,
            .keyed_slot = tree.nodes.items(.keys)[node],
            .outer = index_of(tree, outer),
        }, &keyed.keys, on_click);
    }
};

/// Whether the view, and every one inside it, has as many as before, so that they may be written
/// over the ones that they had. A view inside that changed answers for itself.
pub fn has_as_many(tree: *const Tree, slot: u32) bool {
    const view = &tree.views[slot];
    if (!view.stops.is_known) return false;
    var count = view.keyed_count;
    if (view.inner_count > 0) {
        var cursor = tree.first_shape(slot);
        while (cursor.index < view.shape_count) : (cursor.advance(tree)) {
            const node = cursor.shape(tree).node;
            const mounted = tree.nodes.items(.mounted)[node];
            if (mounted == none) continue;
            const inner = &tree.views[mounted].stops;
            if (!inner.is_known or tree.floats(node)) return false;
            count += inner.count;
        }
    }
    return count == view.stops.count;
}
