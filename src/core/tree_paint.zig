//! From the tree to what is seen, in two parts.
//!
//! `repaint` writes the shapes of one view, in its own coordinates. `Painter.compose` goes through
//! the shapes of a view and of the ones inside it, and writes what can be seen to the scene and to
//! the hit areas. The whole window is written to a scene that nobody sees yet. One view alone is
//! written over what is seen, so the same code runs before and only counts (ADR 0035).

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const BoxShadow = @import("element.zig").BoxShadow;
const depth_max = @import("element.zig").depth_max;
const Handler = @import("handler.zig").Handler;
const Full = @import("limits.zig").Full;
const Refusal = @import("limits.zig").Refusal;
const ScrollAxis = @import("scroll.zig").Axis;
const Paint = @import("element.zig").Paint;
const untinted = @import("element.zig").untinted;
const ScrollRef = @import("scroll.zig").Ref;
const thumb_margin = @import("scroll.zig").thumb_margin;
const Text = @import("texts.zig").Text;
const tree_zig = @import("tree.zig");
const Cursor = tree_zig.Cursor;
const Look = tree_zig.Look;
const Place = tree_zig.Place;
const Reach = tree_zig.Reach;
const Point = tree_zig.Point;
const Shape = tree_zig.Shape;
const Tree = tree_zig.Tree;
const View = tree_zig.View;
const assert = stdx.assert;
const none = tree_zig.none;
const shapes_per_block = tree_zig.shapes_per_block;

/// A place where a click stops. What is drawn later covers what was drawn before, also when it
/// answers nothing: what looks covered is not used.
pub const HitArea = struct {
    /// Already cut by the clips around it.
    box: scene.Clip,
    handler: ?Handler,
    /// The node that answers, or `none`.
    answers: u32,
    /// Where the tree has the closest one that says something about keys, or `none`. Which stop of
    /// the same frame that is, `Frame.stop_shown` says. So the areas of a view that did not change
    /// stay as they are when there are more stops before them (ADR 0153).
    keyed_slot: u32,
    /// What a wheel moves here, or nobody.
    scroll: ScrollRef,
    /// The closest node that changes under the mouse, or `none`.
    hovered: u32,
    /// Some letters of a text that are clicked apart.
    is_link: bool,
    /// The bar of what scrolls.
    thumb: ?ScrollAxis,

    pub fn contains(area: HitArea, x: f32, y: f32) bool {
        if (x < area.box.left or x >= area.box.right) return false;
        return y >= area.box.top and y < area.box.bottom;
    }
};

const Level = struct {
    /// Where the ones inside start, which is further up when it has scrolled.
    inside: Point = .{},
    handler: u32 = none,
    keyed: u32 = none,
    hovered: u32 = none,
    /// Its own shape, when it clips.
    clip: ?Cursor = null,
    /// How many are open in the view, with its own.
    clips: u32 = 0,
};

/// Writes the shapes of a view again. False when all of them were already like that.
pub fn repaint(tree: *Tree, rects: []const layout.Rect, slot: u32) bool {
    const view = &tree.views[slot];
    const nodes = tree.nodes;
    // One element and the ones around it, up to the first one of the view.
    var levels: [depth_max + 1]Level = undefined;
    levels[0] = .{};
    var depth: u32 = 1;
    var node = view.root;
    var cursor = tree.first_shape(slot);
    var changed = false;
    view.reach = .nowhere;
    view.keyed_count = 0;
    while (true) {
        const outer = levels[depth - 1];
        const rect = rects[node];
        const corner: Point = .{ .x = outer.inside.x + rect.x, .y = outer.inside.y + rect.y };
        const look = &nodes.items(.look)[node];
        const use = use_of(tree, node);
        levels[depth] = .{
            .inside = scrolled(tree, node, corner),
            .handler = if (use.has_handler) node else outer.handler,
            .keyed = if (use.has_keys) node else outer.keyed,
            .hovered = if (look.hears_mouse()) node else outer.hovered,
            .clips = outer.clips + @intFromBool(look.clips),
        };
        if (use.has_keys) {
            tree.keyed_of(node).outer = outer.keyed;
            view.keyed_count += 1;
        }
        if (look.needs_shape(use)) {
            const shape = cursor.shape(tree);
            const clips = levels[depth].clips;
            note_reach(tree, view, cursor, clips, reach_of(tree, node, use, corner.y, rect));
            if (look.clips) levels[depth].clip = cursor;
            if (use.has_view) note_mount(tree, node, cursor.place(), clips);
            cursor.advance(tree);
            changed = write_shape(shape, .{
                .bounds = box_at(corner, rect),
                .node = node,
                .handler = levels[depth].handler,
                .keyed = levels[depth].keyed,
                .hovered = levels[depth].hovered,
                // Right for what clips nothing. The others are corrected when they end.
                .end = if (look.clips) shape.end else cursor.index,
            }) or changed;
        }
        const child = if (use.has_view) none else nodes.items(.first_child)[node];
        if (child != none) {
            node = child;
            depth += 1;
            continue;
        }
        while (true) {
            if (levels[depth].clip) |clip| changed = end_clip(tree, clip, cursor.index) or changed;
            if (node == view.root) {
                // The description was counted before there were nodes. Both must agree.
                assert(cursor.index == view.shape_count);
                assert(depth == 1);
                return changed;
            }
            const sibling = nodes.items(.next_sibling)[node];
            if (sibling != none) {
                node = sibling;
                break;
            }
            node = nodes.items(.parent)[node];
            depth -= 1;
        }
    }
}

fn note_mount(tree: *Tree, node: u32, shape: u32, clips: u32) void {
    const inner = &tree.views[tree.nodes.items(.mounted)[node]];
    inner.mount_shape = shape;
    inner.mount_clips = clips;
}

fn note_reach(tree: *Tree, view: *View, at: Cursor, clips: u32, inner: Reach) void {
    const reach = inner.within(clips);
    if (at.index % shapes_per_block == 0) {
        tree.block_reach[at.block] = .nowhere;
        tree.block_open[at.block] = none;
    }
    tree.block_reach[at.block].include(reach);
    view.reach.include(reach);
}

/// The shapes from the clip up to `end` are inside of it. True when they were not the same ones.
fn end_clip(tree: *Tree, clip: Cursor, end: u32) bool {
    // The ones around it end later, so the outermost one is what stays.
    const goes_on = (end - 1) / shapes_per_block > clip.index / shapes_per_block;
    if (goes_on) tree.block_open[clip.block] = clip.index;
    const shape = clip.shape(tree);
    defer shape.end = end;
    return shape.end != end;
}

/// Tells the ones around a view how far it reaches now. After painting again all that changed,
/// because the shapes of the ones around it must be the new ones. What reaches less than before is
/// not told: they correct that when they are painted again themselves. `epoch` is of the frame in
/// preparation.
pub fn spread_reach(tree: *Tree, slot: u32, epoch: u64) void {
    var inner = &tree.views[slot];
    // Every turn goes one view out.
    while (inner.mount != none) {
        const block = inner.mount_shape / shapes_per_block;
        const top = tree.shapes[inner.mount_shape].bounds.y;
        const reach = inner.reach.moved(top).within(inner.mount_clips);
        if (tree.block_reach[block].holds(reach)) return;
        tree.block_reach[block].include(reach);
        inner.grown = epoch;
        inner = &tree.views[tree.nodes.items(.owner)[inner.mount]];
        inner.reach.include(reach);
    }
}

fn box_at(corner: Point, rect: layout.Rect) layout.Rect {
    return .{ .x = corner.x, .y = corner.y, .width = rect.width, .height = rect.height };
}

/// Where `Painter.add` would paint for a node. The rules for what is far are the same ones.
fn reach_of(tree: *const Tree, node: u32, use: Look.Use, top: f32, rect: layout.Rect) Reach {
    const nodes = tree.nodes;
    const look = &nodes.items(.look)[node];
    // It leaves every clip around it.
    if (look.floats) return .everywhere;
    var highest = top;
    var tall = rect.height;
    if (look.turn != 0) {
        // As high and as low as its corners, around the same center.
        tall = @abs(@sin(look.turn)) * rect.width + @abs(@cos(look.turn)) * rect.height;
        highest = top + rect.height / 2 - tall / 2;
    }
    var reach: Reach = .{ .top = highest, .bottom = highest + tall };
    const shadow = look.shadow;
    if (shadow.is_seen()) {
        // What it grows on each side also turns.
        const slot = nodes.items(.paint)[node];
        const spread = if (slot == none) 0 else tree.few.paints.items[slot].shadow_spread;
        const grows = @max(spread, 0) * (@abs(@sin(look.turn)) + @abs(@cos(look.turn)));
        const above = highest + shadow.y - shadow.blur - grows;
        reach.add(above, above + tall + 2 * (shadow.blur + grows));
    }
    const several: []const BoxShadow = if (look.marks.has_shadows)
        &tree.few.paints.items[nodes.items(.paint)[node]].shadows
    else
        &.{};
    for (several) |*more| {
        if (more.is_inside or !more.is_seen()) continue;
        const grows = @max(more.spread, 0) * (@abs(@sin(look.turn)) + @abs(@cos(look.turn)));
        const above = highest + more.y - more.blur - grows;
        reach.add(above, above + tall + 2 * (more.blur + grows));
    }
    // Where it is clicked does not turn.
    if (look.turn != 0) reach.add(top, top + rect.height);
    const paint_slot = nodes.items(.paint)[node];
    if (look.image != .none and paint_slot != none) {
        const pose = tree.few.paints.items[paint_slot].pose;
        // Turned in any way, it stays in this circle.
        const far = @sqrt(rect.width * rect.width + rect.height * rect.height) / 2 * pose.scale;
        const padding = nodes.items(.style)[node].padding;
        const middle = top + (rect.height + padding.top - padding.bottom) / 2 + pose.y;
        if (!pose.is_still()) reach.add(middle - far, middle + far);
    }
    if (use.has_view) {
        const inner = tree.views[nodes.items(.mounted)[node]].reach.moved(top);
        reach.include(inner);
    }
    if (!use.has_text) return reach;
    const slot = nodes.items(.text)[node];
    const entry = &tree.texts.entries[slot];
    const marks = entry.marks;
    const is_marked = marks.caret != null or marks.selection != null or marks.underline != null;
    if (is_marked) return .everywhere;
    const padding: layout.Edges = if (look.is_padded) nodes.items(.style)[node].padding else .{};
    const width = @max(0, rect.width - padding.left - padding.right);
    const above = top + padding.top - entry.reach();
    const height = tree.texts.height(slot, width);
    reach.add(above, above + height + 2 * entry.reach());
    return reach;
}

/// Where what is inside of a node starts.
fn scrolled(tree: *const Tree, node: u32, corner: Point) Point {
    const slot = tree.nodes.items(.scroll)[node];
    if (slot == none) return corner;
    const entry = &tree.scrolls.entries[slot];
    return .{ .x = corner.x - entry.across.shift, .y = corner.y - entry.down.shift };
}

fn use_of(tree: *const Tree, node: u32) Look.Use {
    return .{
        .has_handler = tree.nodes.items(.on_click)[node] != null,
        .has_view = tree.nodes.items(.mounted)[node] != none,
        .has_text = tree.nodes.items(.text)[node] != none,
        .has_keys = tree.nodes.items(.keys)[node] != none,
        .has_drawing = tree.nodes.items(.drawing)[node] != none,
    };
}

fn write_shape(shape: *Shape, wanted: Shape) bool {
    if (std.meta.eql(shape.*, wanted)) return false;
    shape.* = wanted;
    return true;
}

pub const Painter = struct {
    /// While counting, a scene with room for one element, emptied after each one.
    target: *scene.Scene,
    /// Null while counting.
    areas: ?[]HitArea,
    /// Where this view starts in the whole scene and in the whole list of areas.
    primitive_first: u32 = 0,
    area_first: u32 = 0,
    primitive_count: u32 = 0,
    area_count: u32 = 0,
    /// Views that were skipped because nobody sees them.
    unseen_count: u32 = 0,
    /// Blocks of shapes that were skipped inside the others.
    unseen_blocks_count: u32 = 0,
    /// Written in the place of every view that this one comes by.
    whole: u64,
    /// The last frame, when what did not change can be taken from it.
    last: ?Last = null,
    /// Views that were taken from it, with everything inside.
    taken_count: u32 = 0,
    /// For each clip of the scene, the first shape of its view that is outside.
    clip_ends: [scene.clip_depth_max]u32 = undefined,
    /// And the closest thing that scrolls, which may be the one that clips.
    clip_scrolls: [scene.clip_depth_max]ScrollRef = undefined,
    /// Of the element that is painted now, and of those around it in its view.
    opacity: f32 = 1,
    /// Views that float, put aside to be composed after the rest, in the order in which they were
    /// met. One more than this is composed in its place.
    floats: [floats_max]Float = undefined,
    float_count: u32 = 0,

    pub const floats_max = 4;

    pub const Last = struct {
        primitives: []const scene.Primitive,
        areas: []const HitArea,
    };

    pub const Float = struct { slot: u32, origin: Point, keyed: u32 };

    /// `start` must have its place, and `target` the clip around it. Null when everything fitted.
    pub fn compose(painter: *Painter, tree: *Tree, start: u32) ?Refusal {
        var slot = start;
        var cursor = tree.first_shape(slot);
        // Every turn advances one cursor or leaves one view.
        while (true) {
            const view = &tree.views[slot];
            const clip_count = painter.target.clip_count;
            if (painter.end_clips(tree, view.place.clip_depth, cursor.index)) |refused| {
                return .{ .view = view.handle, .cause = .{ .full = refused } };
            }
            if (cursor.index == view.shape_count) {
                assert(painter.target.clip_count == view.place.clip_depth);
                painter.leave_view(&view.place);
                if (slot == start) return null;
                cursor = view.place.back;
                slot = tree.nodes.items(.owner)[view.mount];
                if (view.place.holds_float) tree.views[slot].place.holds_float = true;
                continue;
            }
            const has_left_clip = painter.target.clip_count < clip_count;
            if (painter.skip_unseen(tree, view, has_left_clip, &cursor)) continue;
            const shape = cursor.shape(tree).*;
            cursor.advance(tree);
            if (painter.put_aside(tree, view, shape)) continue;
            if (painter.add(tree, view.place, shape)) |refused| {
                return .{ .view = view.handle, .cause = .{ .full = refused } };
            }
            const mounted = tree.nodes.items(.mounted)[shape.node];
            if (mounted == none) continue;
            const inner = &tree.views[mounted];
            if (painter.enter_view(tree, inner, view.place, shape, cursor)) continue;
            const inner_place = &inner.place;
            const top = inner_place.origin.y;
            if (inner.reach.is_unseen(top, inner_place.clip, inner_place.clip_depth)) {
                painter.leave_view(&inner.place);
                painter.unseen_count += 1;
                continue;
            }
            slot = mounted;
            cursor = tree.first_shape(slot);
        }
    }

    /// A view that floats waits until the rest is composed. False when the shape does not mount
    /// one, or there is no room to put it aside.
    fn put_aside(painter: *Painter, tree: *const Tree, view: *View, shape: Shape) bool {
        if (!tree.floats(shape.node)) return false;
        const outer = &view.place;
        // Also when there is no room, because in the next frame there may be.
        if (painter.areas != null) outer.holds_float = true;
        if (painter.float_count == floats_max) return false;
        painter.floats[painter.float_count] = .{
            .slot = tree.nodes.items(.mounted)[shape.node],
            .origin = .{
                .x = outer.origin.x + shape.bounds.x,
                .y = outer.origin.y + shape.bounds.y,
            },
            .keyed = if (shape.keyed == none) outer.keyed else shape.keyed,
        };
        painter.float_count += 1;
        return true;
    }

    /// Composes the views that were put aside, and the ones put aside inside them, over the rest.
    /// The scene has only the clip of the window.
    pub fn compose_floats(painter: *Painter, tree: *Tree) ?Refusal {
        assert(painter.target.clip_count == 1);
        // Not even the window cuts it: it may be shown in a popup that goes past the window, and
        // inside the window, the window is the edge of what is drawn anyway.
        painter.target.clips[0] = .everywhere;
        var index: u32 = 0;
        while (index < painter.float_count) : (index += 1) {
            const float = painter.floats[index];
            const place = &tree.views[float.slot].place;
            place.* = .{
                .origin = float.origin,
                .clip = clip_of(painter.target),
                .clip_depth = 1,
                .keyed = float.keyed,
                .whole = painter.whole,
                .since = painter.whole,
                .primitive_first = painter.primitive_first + painter.primitive_count,
                .area_first = painter.area_first + painter.area_count,
            };
            if (painter.compose(tree, float.slot)) |refusal| return refusal;
        }
        return null;
    }

    /// Goes over the blocks that nobody sees, from the one that starts here, or from the rest of
    /// this one where a clip was left: with rows that clip, each block may start inside of one. A
    /// long list has hundreds of them, one after the other. A block counts only when the same clip
    /// is for all of it. False when there was none.
    fn skip_unseen(
        painter: *Painter,
        tree: *const Tree,
        view: *const View,
        has_left_clip: bool,
        at: *Cursor,
    ) bool {
        if (at.index % shapes_per_block != 0) {
            if (!has_left_clip) return false;
            // The block says only the outermost one that goes on. This is inside of it, and there
            // may be more.
            if (tree.block_open[at.block] < at.index) return false;
        }
        const clip_count = painter.target.clip_count;
        const has_own_clip = clip_count > view.place.clip_depth;
        const clip_end = if (has_own_clip) painter.clip_ends[clip_count - 1] else view.shape_count;
        const clip = clip_of(painter.target);
        const origin = view.place.origin.y;
        var cursor = at.*;
        // The outermost clip that was passed over and goes on. Nobody opened it, so if there is
        // something to see inside of it, it has to be painted from there.
        var open: Cursor = .{};
        var open_end: u32 = at.index;
        while (cursor.index < view.shape_count) {
            if (cursor.block_end(view.shape_count) > clip_end) break;
            const reach = tree.block_reach[cursor.block];
            if (!reach.is_unseen(origin, clip, view.place.clip_depth)) break;
            const opened = tree.block_open[cursor.block];
            if (opened != none and opened >= open_end) {
                open = .{ .block = cursor.block, .index = opened };
                open_end = open.shape(tree).end;
            }
            cursor.skip_block(tree, view.shape_count);
            painter.unseen_blocks_count += 1;
        }
        if (cursor.index < open_end) cursor = open;
        assert(cursor.index >= at.index);
        if (cursor.index == at.index) return false;
        at.* = cursor;
        return true;
    }

    /// True when all that is inside was taken from the last frame, and there is nothing to do.
    fn enter_view(
        painter: *Painter,
        tree: *const Tree,
        inner: *View,
        outer: Place,
        shape: Shape,
        back: Cursor,
    ) bool {
        const place = &inner.place;
        const was = place.*;
        place.origin = .{
            .x = outer.origin.x + shape.bounds.x,
            .y = outer.origin.y + shape.bounds.y,
        };
        place.clip = clip_of(painter.target);
        place.clip_depth = painter.target.clip_count;
        place.handler = if (shape.handler == none) outer.handler else shape.handler;
        place.answer = answer_of(tree, place.handler);
        place.keyed = if (shape.keyed == none) outer.keyed else shape.keyed;
        place.keyed_slot = slot_of(tree, place.keyed);
        place.hovered = if (shape.hovered == none) outer.hovered else shape.hovered;
        place.scroll = painter.innermost();
        place.back = back;
        if (painter.areas == null) {
            if (!place.is_like(&was)) place.is_counted = true;
            return false;
        }
        place.is_counted = false;
        place.holds_float = false;
        place.shift = .{};
        place.shift_last = .{};
        place.whole = painter.whole;
        place.since = painter.whole;
        place.primitive_first = painter.primitive_first + painter.primitive_count;
        place.area_first = painter.area_first + painter.area_count;
        const last = painter.last orelse return false;
        const was_there = was.whole != 0 and was.whole == outer.since_last;
        place.since_last = if (was_there) was.since else 0;
        if (was_there) place.shift_last = outer.shift_last.joined(was.shift);
        if (!was_there or was.is_counted) return false;
        // What floats has to be put aside again.
        if (was.holds_float) return false;
        if (inner.touched == painter.whole or !place.is_like(&was)) return false;
        // With more shapes before it, it may not fit any more. Then painting it says so.
        const target = painter.target;
        if (place.primitive_count > target.primitives.len - target.count) return false;
        if (place.area_count > painter.areas.?.len - place.area_first) return false;
        place.since = was.since;
        place.shift = was.shift.joined(.{
            .shapes = distance(was.primitive_first, place.primitive_first),
            .areas = distance(was.area_first, place.area_first),
        });
        painter.take(last, place, .{
            .shape = moved(was.primitive_first, outer.shift_last.shapes),
            .area = moved(was.area_first, outer.shift_last.areas),
        });
        return true;
    }

    /// `first` is where it started in the frame before. There is room for all of it.
    fn take(
        painter: *Painter,
        last: Last,
        place: *const Place,
        first: struct { shape: u32, area: u32 },
    ) void {
        const target = painter.target;
        assert(target.count == place.primitive_first);
        const shapes = last.primitives[first.shape..][0..place.primitive_count];
        @memcpy(target.primitives[target.count..][0..shapes.len], shapes);
        target.count += place.primitive_count;
        const areas = last.areas[first.area..][0..place.area_count];
        @memcpy(painter.areas.?[place.area_first..][0..areas.len], areas);
        painter.primitive_count += place.primitive_count;
        painter.area_count += place.area_count;
        painter.taken_count += 1;
    }

    fn leave_view(painter: *const Painter, place: *Place) void {
        // Counting must not forget what the scene still holds.
        if (painter.areas == null) return;
        const primitives = painter.primitive_first + painter.primitive_count;
        place.primitive_count = primitives - place.primitive_first;
        place.area_count = painter.area_first + painter.area_count - place.area_first;
    }

    /// What a wheel would move in what is painted now.
    fn innermost(painter: *const Painter) ScrollRef {
        return painter.clip_scrolls[painter.target.clip_count - 1];
    }

    fn end_clips(painter: *Painter, tree: *Tree, depth: u32, index: u32) ?Full {
        while (painter.target.clip_count > depth) {
            const last = painter.target.clip_count - 1;
            if (painter.clip_ends[last] > index) return null;
            const scroll = painter.clip_scrolls[last];
            const is_its_own = last == 0 or scroll != painter.clip_scrolls[last - 1];
            if (is_its_own) if (painter.add_thumbs(tree, scroll)) |refused| return refused;
            painter.target.pop_clip();
        }
        return null;
    }

    /// Over everything that is inside.
    fn add_thumbs(painter: *Painter, tree: *Tree, scroll: ScrollRef) ?Full {
        const entry = tree.scrolls.get(scroll) orelse return null;
        const clip = clip_of(painter.target);
        const box: scene.Rect = .{
            .x = clip.left,
            .y = clip.top,
            .width = clip.right - clip.left,
            .height = clip.bottom - clip.top,
        };
        for ([_]ScrollAxis{ .down, .across }) |axis| {
            const thumb = entry.thumb(axis, box) orelse continue;
            painter.add_box(.{
                .bounds = thumb,
                .color = entry.scroll.thumb,
                .radius = @min(thumb.width, thumb.height) / 2,
            }) catch return painter.no_room();
            // It is thin, so it is grabbed from the margin around it too.
            const grip: scene.Rect = .{
                .x = thumb.x - thumb_margin,
                .y = thumb.y - thumb_margin,
                .width = thumb.width + 2 * thumb_margin,
                .height = thumb.height + 2 * thumb_margin,
            };
            const has_room = painter.add_area(grip, .{
                .handler = null,
                .keyed_slot = none,
                .scroll = scroll,
                .hovered = none,
                .thumb = axis,
            });
            if (!has_room) return painter.no_areas();
        }
        return null;
    }

    fn no_areas(painter: *const Painter) Full {
        return .{
            .pool = .hit_areas,
            .capacity = painter.area_count,
            .requested = painter.area_count + 1,
        };
    }

    fn add_box(painter: *Painter, box: scene.Rectangle) error{SceneFull}!void {
        const before = painter.target.count;
        try painter.target.add_rectangle(box);
        painter.primitive_count += painter.target.count - before;
        if (painter.areas == null) painter.target.count = 0;
    }

    /// The scene took all that it could, so at least one more was asked for.
    fn no_room(painter: *const Painter) Full {
        const capacity: u32 = @intCast(painter.target.primitives.len);
        return .{ .pool = .primitives, .capacity = capacity, .requested = capacity + 1 };
    }

    fn add(painter: *Painter, tree: *Tree, place: Place, shape: Shape) ?Full {
        var look = tree.nodes.items(.look)[shape.node];
        const paint_slot = tree.nodes.items(.paint)[shape.node];
        const paint: *const Paint = if (paint_slot == none)
            &no_paint
        else
            &tree.few.paints.items[paint_slot];
        var gradient = paint.gradient;
        if (paint.hovered_border.alpha > 0 and tree.is_hovered(shape.node)) {
            look.border_color = paint.hovered_border;
        }
        if (paint.pressed_fill.alpha > 0 and tree.is_pressed(shape.node)) {
            look.fill = paint.pressed_fill;
            gradient = null;
        } else if (look.hovered_fill.alpha > 0 and tree.is_hovered(shape.node)) {
            look.fill = look.hovered_fill;
            gradient = null;
        }
        const bounds: scene.Rect = .{
            .x = place.origin.x + shape.bounds.x,
            .y = place.origin.y + shape.bounds.y,
            .width = shape.bounds.width,
            .height = shape.bounds.height,
        };
        painter.opacity = look.opacity;
        if (paint_slot == none) {
            painter.add_plain_look(&look, bounds) catch return painter.no_room();
        } else painter.add_look(look, paint, gradient, bounds) catch return painter.no_room();
        if (look.image != .none) painter.add_image(tree, shape.node, look, paint, bounds) catch
            return painter.no_room();
        painter.add_drawing(tree, shape.node, bounds) catch return painter.no_room();
        if (look.clips and painter.target.clip_count == scene.clip_depth_max) return .{
            .pool = .clips,
            .capacity = scene.clip_depth_max,
            .requested = scene.clip_depth_max + 1,
        };
        // What it writes is inside it, as its children are, so its own clip cuts it too.
        if (look.clips) painter.target.push_clip(bounds);
        painter.add_text(tree, shape.node, bounds) catch return painter.no_room();
        if (look.clips) painter.target.pop_clip();
        const text = tree.nodes.items(.text)[shape.node];
        const answers = tree.nodes.items(.on_click)[shape.node] != null;
        const slot = tree.nodes.items(.scroll)[shape.node];
        const scroll = if (slot == none) painter.innermost() else tree.scrolls.ref_of(slot);
        if (slot != none) tree.scrolls.entries[slot].outer = painter.innermost();
        const keyed_slot = tree.nodes.items(.keys)[shape.node];
        const hears = keyed_slot != none and tree.few.keys.items[keyed_slot].keys.hears_pointer();
        if (answers or hears or look.needs_area() or text != none or slot != none) {
            const node = if (shape.handler == none) place.handler else shape.handler;
            const keyed = if (shape.keyed == none) place.keyed else shape.keyed;
            const answer: Answer = .{
                .handler = answer_of(tree, node),
                .answers = node,
                .keyed_slot = slot_of(tree, keyed),
                .scroll = scroll,
                .hovered = if (shape.hovered == none) place.hovered else shape.hovered,
            };
            const has_room = painter.add_area(bounds, answer);
            // A letter that its clip hides is not clicked either.
            if (look.clips) painter.target.push_clip(bounds);
            const has_links = has_room and painter.add_links(tree, shape.node, bounds, answer);
            if (look.clips) painter.target.pop_clip();
            if (!has_links) return painter.no_areas();
        }
        if (!look.clips) return null;
        painter.clip_ends[painter.target.clip_count] = shape.end;
        painter.clip_scrolls[painter.target.clip_count] = scroll;
        painter.target.push_clip(bounds);
        return null;
    }

    /// Of the element that is painted now.
    fn faded(painter: *const Painter, color: scene.Color) scene.Color {
        return color.faded(painter.opacity);
    }

    fn add_shadow(
        painter: *Painter,
        look: Look,
        paint: *const Paint,
        bounds: scene.Rect,
        shadow: BoxShadow,
    ) error{SceneFull}!void {
        const spread = shadow.spread;
        const caster: scene.Rect = .{
            .x = bounds.x + shadow.x - spread,
            .y = bounds.y + shadow.y - spread,
            .width = bounds.width + 2 * spread,
            .height = bounds.height + 2 * spread,
        };
        // Smaller than nothing.
        if (caster.width < 0 or caster.height < 0) return;
        const grown = if (paint.corners) |each| corners_grown(each, spread) else null;
        const radius = radius_grown(look.radius, spread);
        const color = painter.faded(shadow.color);
        if (shadow.blur > 0) return painter.target.add_shadow(.{
            .bounds = caster,
            .color = color,
            .radius = radius,
            .blur = shadow.blur,
            .turn = look.turn,
            .corners = grown,
        });
        // A shadow that does not fade is a box like any other.
        try painter.target.add_rectangle(.{
            .bounds = caster,
            .color = color,
            .radius = radius,
            .turn = look.turn,
            .corners = grown,
        });
    }

    /// Within the border, whose corners are rounder than the ones there.
    fn add_inner_shadow(
        painter: *Painter,
        look: Look,
        paint: *const Paint,
        bounds: scene.Rect,
        shadow: BoxShadow,
    ) error{SceneFull}!void {
        const inside = within_border(look, paint, bounds) orelse return;
        try painter.target.add_inner_shadow(.{
            .bounds = scene.carried(inside.bounds, bounds, look.turn),
            .color = painter.faded(shadow.color),
            .radius = inside.radius,
            .corners = inside.corners,
            .blur = shadow.blur,
            .x = shadow.x,
            .y = shadow.y,
            .spread = shadow.spread,
            .turn = look.turn,
        });
    }

    const Within = struct { bounds: scene.Rect, radius: f32, corners: ?scene.Corners };

    /// Null when the border leaves nothing.
    fn within_border(look: Look, paint: *const Paint, bounds: scene.Rect) ?Within {
        const all = look.border_width;
        const sides = paint.sides orelse
            scene.Sides{ .left = all, .top = all, .right = all, .bottom = all };
        const border: layout.Edges = .{
            .left = sides.left,
            .top = sides.top,
            .right = sides.right,
            .bottom = sides.bottom,
        };
        const inside = inside_padding(bounds, border);
        if (inside.width == 0 or inside.height == 0) return null;
        const widest = @max(sides.left, sides.top, sides.right, sides.bottom);
        const has_corners = paint.corners != null or paint.sides != null;
        const corners = paint.corners orelse scene.Corners.all(look.radius);
        return .{
            .bounds = inside,
            .radius = @max(look.radius - widest, 0),
            .corners = if (has_corners) corners_inside(corners, bounds, border) else null,
        };
    }

    fn add_pattern(
        painter: *Painter,
        look: Look,
        paint: *const Paint,
        bounds: scene.Rect,
    ) error{SceneFull}!void {
        if (!look.marks.has_pattern) return;
        const inside = within_border(look, paint, bounds) orelse return;
        try painter.target.add_pattern(.{
            .bounds = scene.carried(inside.bounds, bounds, look.turn),
            .pattern = paint.pattern.?.faded(painter.opacity),
            .radius = inside.radius,
            .corners = inside.corners,
            .turn = look.turn,
        });
    }

    const no_paint: Paint = .{};

    /// As `add_look`, of one that says nothing in `Paint`: most of them.
    fn add_plain_look(
        painter: *Painter,
        look: *const Look,
        bounds: scene.Rect,
    ) error{SceneFull}!void {
        const before = painter.target.count;
        if (look.shadow.is_seen()) try painter.add_shadow(look.*, &no_paint, bounds, .{
            .x = look.shadow.x,
            .y = look.shadow.y,
            .blur = look.shadow.blur,
            .spread = 0,
            .color = look.shadow.color,
        });
        if (look.paints_box()) try painter.target.add_rectangle(.{
            .bounds = bounds,
            .color = painter.faded(look.fill),
            .radius = look.radius,
            .border_width = look.border_width,
            .border_color = painter.faded(look.border_color),
            .turn = look.turn,
        });
        painter.primitive_count += painter.target.count - before;
        if (painter.areas == null) painter.target.count = 0;
    }

    fn add_look(
        painter: *Painter,
        look: Look,
        paint: *const Paint,
        /// The one of `paint`, unless something covers it.
        gradient_shown: ?scene.Gradient,
        bounds: scene.Rect,
    ) error{SceneFull}!void {
        var gradient_faded = gradient_shown;
        const before = painter.target.count;
        const shadow = look.shadow;
        if (shadow.is_seen()) try painter.add_shadow(look, paint, bounds, .{
            .x = shadow.x,
            .y = shadow.y,
            .blur = shadow.blur,
            .spread = paint.shadow_spread,
            .color = shadow.color,
        });
        for (&paint.shadows) |*more| {
            if (more.is_seen() and !more.is_inside) {
                try painter.add_shadow(look, paint, bounds, more.*);
            }
        }
        if (gradient_faded) |*gradient| gradient.to = painter.faded(gradient.to);
        if (look.paints_box()) try painter.target.add_rectangle(.{
            .bounds = bounds,
            .color = painter.faded(look.fill),
            .radius = look.radius,
            .border_width = look.border_width,
            .border_color = painter.faded(look.border_color),
            .turn = look.turn,
            .gradient = gradient_faded,
            .corners = paint.corners,
            .sides = paint.sides,
            .is_dashed = paint.is_dashed,
        });
        try painter.add_pattern(look, paint, bounds);
        for (&paint.shadows) |*more| {
            if (more.is_seen() and more.is_inside) {
                try painter.add_inner_shadow(look, paint, bounds, more.*);
            }
        }
        painter.primitive_count += painter.target.count - before;
        if (painter.areas == null) painter.target.count = 0;
    }

    fn add_image(
        painter: *Painter,
        tree: *Tree,
        node: u32,
        look: Look,
        paint: *const Paint,
        bounds: scene.Rect,
    ) error{SceneFull}!void {
        if (look.image == .none) return;
        var tint = look.tint;
        const is_icon = !std.meta.eql(tint, untinted) or look.marks.has_hovered_color;
        if (is_icon) if (tree.hovered_color(node)) |color| {
            tint = color;
        };
        const padding = tree.nodes.items(.style)[node].padding;
        const box = inside_padding(bounds, padding);
        const before = painter.target.count;
        try painter.target.add_named_image(.{
            .bounds = box,
            .name = @backingInt(look.image),
            .color = painter.faded(tint),
            .corners = corners_inside(paint.corners orelse .all(look.radius), bounds, padding),
            .fit = paint.fit,
            .pose = paint.pose,
        });
        painter.primitive_count += painter.target.count - before;
        if (painter.areas == null) painter.target.count = 0;
    }

    fn add_drawing(
        painter: *Painter,
        tree: *Tree,
        node: u32,
        bounds: scene.Rect,
    ) error{SceneFull}!void {
        const slot = tree.nodes.items(.drawing)[node];
        if (slot == none) return;
        const before = painter.target.count;
        try painter.target.add_named_drawing(.{
            .bounds = bounds,
            .inside = inside_padding(bounds, tree.nodes.items(.style)[node].padding),
            .name = slot,
            .opacity = painter.opacity,
        });
        painter.primitive_count += painter.target.count - before;
        if (painter.areas == null) painter.target.count = 0;
    }

    /// What is far from the clip around it is not even counted.
    fn add_text(
        painter: *Painter,
        tree: *Tree,
        node: u32,
        bounds: scene.Rect,
    ) error{SceneFull}!void {
        const slot = tree.nodes.items(.text)[node];
        if (slot == none) return;
        var box = inside_padding(bounds, tree.nodes.items(.style)[node].padding);
        const entry = &tree.texts.entries[slot];
        box.x -= tree.texts.follow_caret(slot, box);
        if (entry.marks.selection) |selection| {
            var pieces = tree.texts.pieces_seen(slot, box, selection, clip_of(painter.target));
            while (pieces.next()) |piece| {
                try painter.add_box(.{ .bounds = piece, .color = painter.faded(selection.color) });
            }
        }
        const color_usual = tree.hovered_color(node) orelse entry.style.color;
        const has_parts = entry.parts.count > 0;
        if (has_parts) try painter.add_part_boxes(tree, slot, box, color_usual, .behind);
        var glyphs = tree.texts.glyphs_in(slot, box, clip_of(painter.target));
        glyphs.color = color_usual;
        while (glyphs.next()) |glyph| {
            const before = painter.target.count;
            var seen = glyph;
            seen.color = painter.faded(glyph.color);
            try painter.target.add_named_glyph(seen);
            painter.primitive_count += painter.target.count - before;
            if (painter.areas == null) painter.target.count = 0;
        }
        if (has_parts) try painter.add_part_boxes(tree, slot, box, color_usual, .over);
        if (entry.marks.underline) |underline| {
            var pieces = tree.texts.pieces_seen(slot, box, underline, clip_of(painter.target));
            while (pieces.next()) |piece| {
                const line = pieces.under(piece, 1, 0);
                try painter.add_box(.{ .bounds = line, .color = painter.faded(underline.color) });
            }
        }
        if (tree.texts.caret_in(slot, box)) |caret| {
            const color = painter.faded(entry.marks.caret.?.color);
            try painter.add_box(.{ .bounds = caret, .color = color });
        }
    }

    const LineUse = enum { behind, over };

    /// The fill of each part of a text before its letters, and the lines under and through them
    /// after.
    fn add_part_boxes(
        painter: *Painter,
        tree: *Tree,
        slot: u32,
        box: scene.Rect,
        color_usual: scene.Color,
        use: LineUse,
    ) error{SceneFull}!void {
        var parts = tree.texts.parts_in(slot, box, clip_of(painter.target));
        var pieces = tree.texts.part_pieces_in(slot, box);
        while (parts.walk.next()) |part| {
            if (part.start >= parts.end) break;
            const is_seen = switch (use) {
                .behind => part.fill.alpha > 0,
                .over => part.is_underlined or part.is_struck,
            };
            if (!is_seen) continue;
            pieces.turn_to(part);
            while (pieces.next()) |piece| switch (use) {
                .behind => try painter.add_box(.{
                    .bounds = pieces.behind(piece, part.scale),
                    .color = painter.faded(part.fill.faded(part.opacity)),
                }),
                .over => {
                    if (part.is_underlined) {
                        const bounds = pieces.under(piece, part.scale, part.under.thickness);
                        try painter.add_line(part, part.under, bounds, color_usual);
                    }
                    if (part.is_struck) {
                        const bounds = pieces.through(piece, part.scale, part.through.thickness);
                        try painter.add_line(part, part.through, bounds, color_usual);
                    }
                },
            };
        }
    }

    /// `bounds` is where it is when it is straight. A wavy one goes from as much above it as it is
    /// thick, to three times that below.
    fn add_line(
        painter: *Painter,
        part: *const Text.Part,
        line: Text.Line,
        bounds: scene.Rect,
        color_usual: scene.Color,
    ) error{SceneFull}!void {
        const own = line.color orelse part.color orelse color_usual;
        const color = painter.faded(own.faded(part.opacity));
        if (!line.is_wavy) return painter.add_box(.{ .bounds = bounds, .color = color });
        const before = painter.target.count;
        var around = bounds;
        around.y -= bounds.height;
        around.height *= 4;
        const thickness = bounds.height;
        try painter.target.add_wave(.{ .bounds = around, .color = color, .thickness = thickness });
        painter.primitive_count += painter.target.count - before;
        if (painter.areas == null) painter.target.count = 0;
    }

    /// Over the area of the whole text. False when there is no room for them.
    fn add_links(
        painter: *Painter,
        tree: *Tree,
        node: u32,
        bounds: scene.Rect,
        whole: Answer,
    ) bool {
        const slot = tree.nodes.items(.text)[node];
        if (slot == none or tree.texts.entries[slot].parts.count == 0) return true;
        var box = inside_padding(bounds, tree.nodes.items(.style)[node].padding);
        box.x -= tree.texts.entries[slot].shift;
        var parts = tree.texts.parts_in(slot, box, clip_of(painter.target));
        var pieces = tree.texts.part_pieces_in(slot, box);
        while (parts.walk.next()) |part| {
            if (part.start >= parts.end) break;
            var answer = whole;
            answer.handler = part.on_click orelse continue;
            answer.answers = node;
            answer.is_link = true;
            pieces.turn_to(part);
            while (pieces.next()) |piece| if (!painter.add_area(piece, answer)) return false;
        }
        return true;
    }

    const Answer = struct {
        handler: ?Handler,
        answers: u32 = none,
        keyed_slot: u32,
        scroll: ScrollRef,
        hovered: u32,
        is_link: bool = false,
        thumb: ?ScrollAxis = null,
    };

    /// False when there is no room for it.
    fn add_area(painter: *Painter, bounds: scene.Rect, answer: Answer) bool {
        const clip = clip_of(painter.target);
        const box: scene.Clip = .{
            .left = @max(clip.left, bounds.x),
            .top = @max(clip.top, bounds.y),
            .right = @min(clip.right, bounds.x + bounds.width),
            .bottom = @min(clip.bottom, bounds.y + bounds.height),
        };
        if (box.left >= box.right or box.top >= box.bottom) return true;
        if (painter.areas) |areas| {
            const index = painter.area_first + painter.area_count;
            if (index == areas.len) return false;
            const area: HitArea = .{
                .box = box,
                .handler = answer.handler,
                .answers = answer.answers,
                .keyed_slot = answer.keyed_slot,
                .scroll = answer.scroll,
                .hovered = answer.hovered,
                .is_link = answer.is_link,
                .thumb = answer.thumb,
            };
            areas[index] = area;
        }
        painter.area_count += 1;
        return true;
    }
};

fn slot_of(tree: *const Tree, node: u32) u32 {
    return if (node == none) none else tree.nodes.items(.keys)[node];
}

pub fn answer_of(tree: *const Tree, node: u32) ?Handler {
    return if (node == none) null else tree.nodes.items(.on_click)[node];
}

/// Its place in the list of stops.
pub fn index_of(tree: *const Tree, node: u32) u32 {
    return if (node == none) none else tree.keyed_of(node).index;
}

pub fn clip_of(target: *const scene.Scene) scene.Clip {
    // The window is always a clip.
    assert(target.clip_count > 0);
    return target.clips[target.clip_count - 1];
}

fn distance(from: u32, to: u32) i32 {
    return @as(i32, @intCast(to)) - @as(i32, @intCast(from));
}

/// The place in a list of what was at `first` and moved as a `Shift` says.
pub fn moved(first: u32, shift: i32) u32 {
    return @intCast(@as(i32, @intCast(first)) + shift);
}

test "tree paint: the clip around it cuts a hit area on its four sides" {
    var storage: [1]scene.Primitive = undefined;
    var target: scene.Scene = .{ .primitives = &storage };
    target.push_clip(.{ .x = 10, .y = 20, .width = 30, .height = 40 });
    var areas: [2]HitArea = undefined;
    const nobody: Painter.Answer = .{
        .handler = null,
        .keyed_slot = none,
        .scroll = .nobody,
        .hovered = none,
    };
    var painter: Painter = .{
        .target = &target,
        .areas = &areas,
        .whole = 1,
    };
    const expect = std.testing.expect;
    const large: scene.Rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 };
    try expect(painter.add_area(large, nobody));
    try expect(painter.add_area(.{ .x = 12, .y = 22, .width = 1, .height = 1 }, nobody));
    // It only touches the border, so there is nothing to click.
    try expect(painter.add_area(.{ .x = 0, .y = 30, .width = 10, .height = 10 }, nobody));
    // There is no room for another one that can be clicked.
    try expect(!painter.add_area(large, nobody));
    try std.testing.expectEqual(2, painter.area_count);
    const cut: scene.Clip = .{ .left = 10, .top = 20, .right = 40, .bottom = 60 };
    try std.testing.expectEqual(cut, areas[0].box);
    const whole: scene.Clip = .{ .left = 12, .top = 22, .right = 13, .bottom = 23 };
    try std.testing.expectEqual(whole, areas[1].box);
    try expect(areas[0].contains(10, 20));
    try expect(!areas[0].contains(40, 30));
}

/// So that a ring is as wide in a corner as on a side. A corner without radius has none.
fn radius_grown(radius: f32, spread: f32) f32 {
    return if (radius > 0) @max(radius + spread, 0) else 0;
}

fn corners_grown(corners: scene.Corners, spread: f32) scene.Corners {
    return .{
        .top_left = radius_grown(corners.top_left, spread),
        .top_right = radius_grown(corners.top_right, spread),
        .bottom_right = radius_grown(corners.bottom_right, spread),
        .bottom_left = radius_grown(corners.bottom_left, spread),
    };
}

/// The corners of what is inside the padding, around the same middle as the ones of the box.
fn corners_inside(corners: scene.Corners, box: scene.Rect, padding: layout.Edges) scene.Corners {
    const most = @min(box.width, box.height) / 2;
    const left = padding.left;
    const top = padding.top;
    const right = padding.right;
    const bottom = padding.bottom;
    return .{
        .top_left = @max(0, @min(corners.top_left, most) - @max(left, top)),
        .top_right = @max(0, @min(corners.top_right, most) - @max(right, top)),
        .bottom_right = @max(0, @min(corners.bottom_right, most) - @max(right, bottom)),
        .bottom_left = @max(0, @min(corners.bottom_left, most) - @max(left, bottom)),
    };
}

/// Where the text and the image of a box go.
fn inside_padding(bounds: scene.Rect, padding: layout.Edges) scene.Rect {
    return .{
        .x = bounds.x + padding.left,
        .y = bounds.y + padding.top,
        .width = @max(0, bounds.width - padding.left - padding.right),
        .height = @max(0, bounds.height - padding.top - padding.bottom),
    };
}
