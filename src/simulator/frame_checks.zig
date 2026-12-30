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
        .drawings => limits.drawings,
        .drawing_words => limits.drawing_words,
        .view_depth => limits.view_depth,
        .views => limits.views,
        .nodes => limits.nodes,
        .blocks => limits.blocks,
        .clips => scene.clip_depth_max,
        .primitives => limits.primitives,
        .hit_areas => limits.hit_areas,
        // `Ui` tells it, and no frame is refused.
        .drawing_sheet => 0,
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
        .keys => @max(needs.keys, needs.marks),
        // Nothing scrolls in that app. The system `scroll` does it.
        .scrolls, .drawing_sheet => return error.RefusedWithRoom,
        .paints => needs.paints,
        .grids => needs.grids,
        .drawings => needs.drawings,
        .drawing_words => needs.drawing_words,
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
        needs.grids <= limits.grids and needs.drawings <= limits.drawings and
        needs.drawing_words <= limits.drawing_words and
        needs.glyphs <= limits.glyphs and needs.text_parts <= limits.text_parts;
    if (!fits) return error.AcceptedWhenFull;
}

/// The scene and the hit areas, piece by piece and in order.
pub fn check_seen(frame: *const core.Frame, picture: *const Picture) !void {
    const primitives = frame.scene.items();
    if (primitives.len != picture.needs.primitives) return error.WrongPrimitiveCount;
    for (primitives, picture.primitives[0..primitives.len]) |primitive, expected| {
        if (expected.kind == .named_drawing) {
            // Only the store knows its name, and what it has there is what matters.
            const words = frame.tree.drawings.shapes_of(primitive.name).words;
            var room: model_zig.DrawingWords = undefined;
            const drawn = model_zig.words_of(expected.name, &room);
            if (!std.mem.eql(u32, words, drawn)) return error.WrongDrawing;
            var renamed = primitive;
            renamed.name = expected.name;
            if (!std.meta.eql(renamed, expected)) return error.WrongPrimitive;
            continue;
        }
        if (!std.meta.eql(primitive, expected)) return error.WrongPrimitive;
    }
    if (frame.area_count != picture.needs.hit_areas) return error.WrongAreaCount;
    for (frame.areas[0..frame.area_count], picture.areas[0..frame.area_count]) |area, expected| {
        const box = area.box;
        const is_same = box.left == expected.left and box.top == expected.top and
            box.right == expected.right and box.bottom == expected.bottom and
            std.meta.eql(area.handler, expected.handler) and
            stop_of(frame, area.keyed_slot) == expected.stop;
        if (!is_same) return error.WrongArea;
    }
    if (frame.stop_count != picture.needs.keys) return error.WrongStopCount;
    const stops = frame.stops[0..frame.stop_count];
    for (stops, picture.stops[0..stops.len], 0..) |stop, expected, index| {
        // The model has no nodes. The one that it says has to be the one of that element, unless
        // the tree went on and what it has now did not fit in the frame.
        const nodes = frame.tree.nodes;
        const owner = nodes.items(.owner)[stop.node];
        const is_there = nodes.items(.key)[stop.node] == expected.id.key and
            std.meta.eql(frame.tree.views[owner].handle, expected.id.view);
        if (frame.epoch_seen == frame.update.epoch) {
            if (!is_there) return error.WrongStopNode;
            // The next one that is added inside of it asks where it is.
            if (frame.tree.keyed_of(stop.node).index != index) return error.WrongStopIndex;
        }
        var same = expected;
        same.node = stop.node;
        same.keyed_slot = stop.keyed_slot;
        if (!std.meta.eql(stop, same)) return error.WrongStop;
    }
}

/// Which stop of the frame an area says. In another frame the same one may have another place in
/// the tree.
fn stop_of(frame: *const core.Frame, keyed_slot: u32) u32 {
    if (keyed_slot == none) return none;
    for (frame.stops[0..frame.stop_count], 0..) |*stop, index| {
        if (stop.keyed_slot == keyed_slot) return @intCast(index);
    }
    // No area says one that is not there, so this is never what is expected.
    return none - 1;
}

/// What each view says that it takes, with nothing counted twice and nothing left out.
fn check_usages(frame: *const core.Frame, picture: *const Picture) !void {
    const tree = &frame.tree;
    var expected: [model_zig.entities_max]u32 = @splat(0);
    for (picture.owner[0..picture.needs.nodes]) |entity| expected[entity] += 1;
    var total: core.Usage = .{};
    var walk = frame.usages() orelse return error.NoUsages;
    while (walk.next()) |each| {
        total.add(each.usage);
        if (each.is_kept) continue;
        for (picture.handles, &expected) |handle, *count| {
            if (!std.meta.eql(handle, each.view) or count.* == 0) continue;
            if (count.* != each.usage.nodes) return error.WrongUsage;
            count.* = 0;
        }
    }
    for (expected) |count| if (count != 0) return error.ViewWithoutUsage;
    const used: core.Usage = .{
        .views = tree.view_slots.used(),
        .nodes = tree.node_slots.used(),
        .blocks = tree.block_slots.used(),
        .texts = tree.texts.slots.used(),
        .glyphs = tree.texts.blocks_used() * 16,
        .text_parts = tree.texts.parts_used(),
        .keys = tree.few.used(.keys),
        .scrolls = tree.scrolls.used_count,
        .paints = tree.few.used(.paints),
        .grids = tree.few.used(.grids),
        .drawings = tree.drawings.used_count,
        .drawing_words = tree.drawings.words_used,
    };
    if (!std.meta.eql(total, used)) return error.UsageDiffers;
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
    if (tree.few.used(.keys) != needs.keys) return error.KeysForgotten;
    if (tree.few.used(.paints) != needs.paints + kept.paints) return error.PaintsForgotten;
    if (tree.few.used(.grids) != needs.grids + kept.grids) return error.GridsForgotten;
    const drawings = &tree.drawings;
    if (drawings.used_count != needs.drawings + kept.drawings) return error.DrawingsForgotten;
    if (drawings.words_used != needs.drawing_words + kept.drawing_words) {
        return error.DrawingsForgotten;
    }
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
    try check_usages(frame, picture);
}

fn check_node(frame: *const core.Frame, node: u32, picture: *const Picture, at: u32) !void {
    const nodes = frame.tree.nodes;
    const element = picture.element[at];
    const look = nodes.items(.look)[node];
    const is_same = nodes.items(.key)[node] == element.key and
        std.meta.eql(nodes.items(.style)[node], model_zig.style_kept(&element)) and
        std.meta.eql(nodes.items(.on_click)[node], element.on_click) and
        std.meta.eql(look.fill, element.fill) and look.radius == element.radius and
        look.border_width == element.border_width and look.clips == element.clips and
        std.meta.eql(look.border_color, element.border_color) and
        std.meta.eql(look.shadow, if (element.shadow.is_seen()) element.shadow else .none) and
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

pub const Heard = struct { hash: u64, has_thing_inside: bool };

/// Each thing that is read is the one in the picture, in its place, and none is missing.
pub fn check_reading(reading: *const core.Reading, picture: *const Picture) !Heard {
    const tree = &reading.frame.tree;
    var node_of: [model_zig.nodes_max]u32 = undefined;
    node_of[0] = tree.views[tree.root].root;
    // In the picture who holds an element has a lower number.
    for (1..picture.needs.nodes) |at| node_of[at] = none;
    for (0..picture.needs.nodes) |at| {
        var child = tree.nodes.items(.first_child)[node_of[at]];
        var expected = picture.first_child[at];
        while (expected != none) : (expected = picture.next_sibling[expected]) {
            node_of[expected] = child;
            child = tree.nodes.items(.next_sibling)[child];
        }
    }
    var heard: Heard = .{ .hash = 0, .has_thing_inside = false };
    var things: u32 = 0;
    for (0..picture.needs.nodes) |index| {
        const at: u32 = @intCast(index);
        const made = tree.nodes.items(.made)[node_of[at]];
        const thing: core.Thing = .{ .node = node_of[at], .made = made };
        const is_read = is_thing(picture, at);
        if (reading.has(thing) != is_read) return error.ReadAnotherElement;
        if (!is_read) continue;
        things += 1;
        const outer = holder_of(picture, at);
        if (outer != none and !role_of(picture, outer).?.holds()) heard.has_thing_inside = true;
        try check_thing(reading, picture, thing, at);
        const parent = reading.parent(thing);
        if ((parent == null) != (outer == none)) return error.ReadInAnotherPlace;
        if (parent) |found| if (found.node != node_of[outer]) return error.ReadInAnotherPlace;
        heard.hash = heard.hash *% 31 +% at +% @backingInt(role_of(picture, at).?);
    }
    if (try count_things(reading) != things) return error.ReadAnotherCount;
    return heard;
}

fn check_thing(
    reading: *const core.Reading,
    picture: *const Picture,
    thing: core.Thing,
    at: u32,
) !void {
    const element = &picture.element[at];
    const access = reading.access(thing);
    if (access.role != role_of(picture, at).?) return error.ReadAnotherRole;
    if (!std.meta.eql(reading.click(thing), element.on_click)) return error.ReadAnotherClick;
    const said = model_zig.said_of(element);
    const is_checked = if (said) |some| some.states.is_checked else false;
    if (access.states.is_checked != is_checked) return error.ReadAnotherState;
    const rect = picture.engine.rects[at];
    const bounds = reading.bounds(thing);
    if (bounds.width != rect.width or bounds.height != rect.height) return error.ReadAnotherPlace;

    var expected: [model_zig.nodes_max * 34]u8 = undefined;
    var size: usize = 0;
    if (said != null and said.?.name.len > 0) {
        size = said.?.name.len;
        @memcpy(expected[0..size], said.?.name);
    } else if (!access.role.holds() and !access.role.is_written_in()) {
        var inside: ?u32 = at;
        while (inside) |one| {
            const is_apart = one != at and
                (picture.element[one].floats or is_thing(picture, one));
            if (picture.element[one].text) |text| if (text.bytes.len > 0 and !is_apart) {
                if (size > 0) expected[size] = ' ';
                size += @intFromBool(size > 0);
                @memcpy(expected[size..][0..text.bytes.len], text.bytes);
                size += text.bytes.len;
            };
            inside = next_inside(picture, one, at, is_apart);
        }
    }
    var room: [expected.len]u8 = undefined;
    const name = reading.name(thing, &room);
    if (!std.mem.eql(u8, name, expected[0..size])) return error.ReadAnotherName;
}

/// The one after it in the window among those inside of `root`.
fn next_inside(picture: *const Picture, from: u32, root: u32, skips: bool) ?u32 {
    if (!skips and picture.first_child[from] != none) return picture.first_child[from];
    var at = from;
    while (at != root) : (at = picture.parent[at]) {
        if (picture.next_sibling[at] != none) return picture.next_sibling[at];
    }
    return null;
}

/// Null for what is only a box.
fn role_of(picture: *const Picture, at: u32) ?core.Role {
    if (at == 0) return .window;
    const element = &picture.element[at];
    if (model_zig.said_of(element)) |access| return access.role;
    if (element.floats) return null;
    if (picture.keys[at]) |keys| if (keys.on_text != null) return .text_field;
    if (element.on_click != null) return .button;
    if (picture.keys[at]) |keys| if (keys.takes_focus) return .group;
    const text = element.text orelse return null;
    return if (text.bytes.len > 0) .label else null;
}

/// A text is a part of the button that has it.
fn is_thing(picture: *const Picture, at: u32) bool {
    const role = role_of(picture, at) orelse return false;
    if (role != .label) return true;
    var inner = at;
    while (!picture.element[inner].floats) {
        inner = picture.parent[inner];
        if (role_of(picture, inner)) |outer| return outer.holds();
    }
    return true;
}

fn holder_of(picture: *const Picture, at: u32) u32 {
    if (at == 0) return none;
    var outer = picture.parent[at];
    while (!is_thing(picture, outer)) outer = picture.parent[outer];
    return outer;
}

/// Going from the window into each thing.
fn count_things(reading: *const core.Reading) !u32 {
    var waiting: [model_zig.nodes_max]core.Thing = undefined;
    waiting[0] = reading.window();
    var count: u32 = 1;
    var found: u32 = 0;
    while (count > 0) {
        count -= 1;
        found += 1;
        if (found > model_zig.nodes_max) return error.ReadAnotherCount;
        var children = reading.children(waiting[count]);
        while (children.next()) |child| {
            waiting[count] = child;
            count += 1;
        }
    }
    return found;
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
    drawings: u32 = 0,
    drawing_words: u32 = 0,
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
            const drawing = nodes.items(.drawing)[node];
            if (drawing != none) {
                kept.drawings += 1;
                kept.drawing_words += tree.drawings.count_of(drawing);
            }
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

/// Of the node that answers a click, which is another number in each frame.
fn key_of(frame: *const core.Frame, node: u32) u64 {
    return if (node == none) none else frame.tree.nodes.items(.key)[node];
}

/// Two frames that show the same, however each one got there.
pub fn check_same(frame: *const core.Frame, other: *const core.Frame) !void {
    if (frame.scene.items().len != other.scene.items().len) return error.DiffersFromRebuild;
    for (frame.scene.items(), other.scene.items()) |primitive, rebuilt| {
        var expected = rebuilt;
        if (primitive.kind == .named_drawing and rebuilt.kind == .named_drawing) {
            // Each one has its own names.
            expected.name = primitive.name;
            const words = frame.tree.drawings.shapes_of(primitive.name).words;
            const others = other.tree.drawings.shapes_of(rebuilt.name).words;
            if (!std.mem.eql(u32, words, others)) return error.DiffersFromRebuild;
        }
        if (!std.meta.eql(primitive, expected)) return error.DiffersFromRebuild;
    }
    if (frame.area_count != other.area_count) return error.DiffersFromRebuild;
    const areas = other.areas[0..other.area_count];
    for (frame.areas[0..frame.area_count], areas) |area, rebuilt| {
        // Each one has its own nodes, and the system `hover` looks at who is under the mouse.
        var other_area = rebuilt;
        other_area.hovered = area.hovered;
        const answers = [_]u64{ key_of(frame, area.answers), key_of(other, rebuilt.answers) };
        if (answers[0] != answers[1]) return error.DiffersFromRebuild;
        const stops = [_]u32{ stop_of(frame, area.keyed_slot), stop_of(other, rebuilt.keyed_slot) };
        if (stops[0] != stops[1]) return error.DiffersFromRebuild;
        other_area.keyed_slot = area.keyed_slot;
        other_area.answers = area.answers;
        if (!std.meta.eql(area, other_area)) return error.DiffersFromRebuild;
    }
    if (frame.stop_count != other.stop_count) return error.DiffersFromRebuild;
    for (frame.stops[0..frame.stop_count], other.stops[0..frame.stop_count]) |stop, rebuilt| {
        // Each one has its own nodes.
        var other_stop = rebuilt;
        other_stop.node = stop.node;
        other_stop.keyed_slot = stop.keyed_slot;
        if (!std.meta.eql(stop, other_stop)) return error.DiffersFromRebuild;
    }
}
