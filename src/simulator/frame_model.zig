//! An app small enough to be obviously right: what each view contains, as a list, and what the
//! window should then look like, worked out from nothing every time.
//!
//! It shares no code with the tree, the reconciliation or the painting. It does use the layout
//! engine, always from an empty state, because layout has a system of its own. Finding out where
//! things go again would only test that twice.

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const text_model = @import("text_model.zig");
const assert = stdx.assert;

pub const entities_max = 24;
pub const elements_max = 10;
pub const nodes_max = entities_max * elements_max;
/// An element has a shadow, a box and the letters of a text at most.
/// A box, up to four shadows, letters, a "…", and up to three boxes for each letter of a part.
pub const primitives_max = nodes_max * (7 + 3 * text_model.letters_max);
pub const parts_max = text_model.parts_max;
/// The box of each one, and the letters of a text that are clicked apart.
pub const areas_max = nodes_max * (2 + text_model.letters_max);
pub const none = layout.none;
/// What a float is cut by, as `scene.Clip.everywhere`.
const everywhere: f32 = 1 << 24;

/// Elements go in the order in which they are described. The depth says which ones are inside.
pub const Part = struct {
    depth: u32,
    element: core.Element,
    keys: ?core.Keys = null,

    /// An element without a key cannot take the focus.
    pub fn keys_said(part: *const Part) ?core.Keys {
        var keys = part.keys orelse return null;
        keys.takes_focus = keys.takes_focus and part.element.key != 0;
        return keys;
    }
};

pub const Entity = struct {
    is_alive: bool = false,
    generation: u32 = 1,
    parts: [elements_max]Part = undefined,
    count: u32 = 0,

    pub fn slice(entity: *const Entity) []const Part {
        return entity.parts[0..entity.count];
    }

    /// The first part that is not inside `at`.
    pub fn end_of(entity: *const Entity, at: u32) u32 {
        var end = at + 1;
        while (end < entity.count and entity.parts[end].depth > entity.parts[at].depth) end += 1;
        return end;
    }

    fn insert(entity: *Entity, at: u32, part: Part) void {
        assert(entity.count < elements_max);
        assert(at > 0);
        assert(at <= entity.count);
        assert(part.depth > 0);
        const parts = entity.parts[0 .. entity.count + 1];
        std.mem.copyBackwards(Part, parts[at + 1 ..], parts[at..entity.count]);
        parts[at] = part;
        entity.count += 1;
    }

    fn cut(entity: *Entity, at: u32, end: u32) void {
        std.mem.copyForwards(Part, entity.parts[at..], entity.parts[end..entity.count]);
        entity.count -= end - at;
    }
};

pub const Operation = enum {
    insert,
    nest,
    remove,
    swap,
    to_front,
    rekey,
    restyle,
    relook,
    /// Writes something else in an element, or nothing.
    rewrite,
    clip,
    answer,
    /// Says something else about keys, or nothing.
    rekeys,
    replace,
    adopt,
    /// Nobody shows it any more, but it is still alive and may change.
    hide,
    show,
    /// Puts a number that cannot be drawn in one element.
    spoil,
    /// Takes all of them away.
    heal,
};

pub const Edit = struct { entity: u32, operation: Operation, at: u32, value: u32 };

/// What an edit did, for whoever has to tell the frame.
pub const Edited = struct {
    /// Entities whose content changed.
    changed: [2]?u32 = .{ null, null },
    kind: enum { nothing, edited, reordered, destroyed_views, adopted, hidden, shown } = .nothing,
};

pub const Model = struct {
    entities: [entities_max]Entity = @splat(.{}),
    root: u32 = 0,
    window: layout.Size,
    has_grids: bool = true,
    has_drawings: bool = false,

    pub fn init(window: layout.Size, seed: u32) Model {
        var model: Model = .{ .window = window };
        model.entities[0].is_alive = true;
        var prng = stdx.Prng.init(seed);
        model.fill(0, &prng);
        return model;
    }

    pub fn handle_of(model: *const Model, entity: u32) stdx.Handle {
        return .{ .index = entity, .generation = model.entities[entity].generation };
    }

    pub fn is_current(model: *const Model, handle: stdx.Handle) bool {
        const entity = &model.entities[handle.index];
        return entity.is_alive and entity.generation == handle.generation;
    }

    /// The n-th one alive, counting around.
    pub fn pick(model: *const Model, ordinal: u32) u32 {
        var count: u32 = 0;
        for (model.entities) |entity| count += @intFromBool(entity.is_alive);
        assert(count > 0);
        var left = ordinal % count;
        for (model.entities, 0..) |entity, index| {
            if (!entity.is_alive) continue;
            if (left == 0) return @intCast(index);
            left -= 1;
        }
        unreachable;
    }

    fn create(model: *Model) ?u32 {
        for (&model.entities, 0..) |*entity, index| {
            if (entity.is_alive) continue;
            entity.is_alive = true;
            entity.count = 0;
            return @intCast(index);
        }
        return null;
    }

    /// The entity ends, with all the ones shown in it.
    fn destroy(model: *Model, first: u32) void {
        var waiting: [entities_max]u32 = undefined;
        waiting[0] = first;
        var count: u32 = 1;
        while (count > 0) {
            count -= 1;
            const entity = &model.entities[waiting[count]];
            assert(entity.is_alive);
            for (entity.slice()) |part| {
                const view = part.element.view orelse continue;
                waiting[count] = view.index;
                count += 1;
            }
            entity.is_alive = false;
            entity.generation += 2;
        }
    }

    fn fill(model: *Model, index: u32, prng: *stdx.Prng) void {
        const entity = &model.entities[index];
        entity.parts[0] = .{ .depth = 0, .element = random_element(prng) };
        entity.count = 1;
        const others = prng.below(4);
        if (others == 0 and prng.chance(50)) {
            entity.parts[0].element.text = text_model.random(prng);
        }
        for (0..others) |_| {
            const before = entity.parts[entity.count - 1];
            const can_hold = before.element.text == null;
            const depth = prng.between(1, before.depth + @intFromBool(can_hold));
            entity.parts[entity.count] = .{ .depth = depth, .element = random_element(prng) };
            if (prng.chance(25)) entity.parts[entity.count].keys = random_keys(prng);
            if (prng.chance(30)) {
                entity.parts[entity.count].element.text = text_model.random(prng);
            }
            entity.count += 1;
        }
    }

    pub fn apply(model: *Model, edit: Edit) Edited {
        const index = model.pick(edit.entity);
        const entity = &model.entities[index];
        const at = edit.at % entity.count;
        var prng = stdx.Prng.init(edit.value);
        const element = &entity.parts[at].element;
        var edited: Edited = .{ .changed = .{ index, null }, .kind = .edited };
        switch (edit.operation) {
            .insert, .nest => if (!model.insert(index, at, edit.operation, &prng)) return .{},
            .remove => return model.remove(index, at),
            .swap, .to_front => {
                if (!reorder(entity, at, edit.operation)) return .{};
                edited.kind = .reordered;
            },
            .rekey => element.key = prng.below(6),
            .restyle => element.style = random_style(&prng),
            .relook => {
                const other = random_element(&prng);
                element.fill = other.fill;
                element.radius = other.radius;
                element.border_width = other.border_width;
                element.border_color = other.border_color;
                element.shadow = other.shadow;
                element.turn = other.turn;
                element.pointer = other.pointer;
                element.floats = other.floats;
                element.image = other.image;
                element.opacity = other.opacity;
                element.paint = other.paint;
                // Far enough to be seen when what has it is not. Nothing around it changes.
                if (edit.value % 2 == 1) element.shadow = .{
                    .y = quarters(&prng, 480) - 60,
                    .blur = 0,
                    .color = element.fill,
                };
            },
            .rewrite => {
                const is_leaf = entity.end_of(at) == at + 1 and element.view == null;
                if (!is_leaf) return .{};
                element.text = if (prng.chance(20)) null else text_model.random(&prng);
            },
            .clip => element.clips = !element.clips,
            .answer => element.on_click = if (prng.chance(30)) null else answer(prng.below(1000)),
            .rekeys => entity.parts[at].keys = if (prng.chance(40)) null else random_keys(&prng),
            .replace => {
                for (entity.slice()) |part| if (part.element.view != null) return .{};
                model.fill(index, &prng);
            },
            .adopt => return model.adopt(index, &prng),
            .hide => return model.hide(index, at),
            .show => return model.show(index, &prng),
            .spoil => spoil(element, &prng),
            .heal => return model.heal(),
        }
        return edited;
    }

    /// An element of this app is a grid when its style says something that only a grid listens to.
    /// Its columns come from its color, so that they also change alone.
    fn grid_of(model: *const Model, element: *const core.Element) u32 {
        if (!model.has_grids or element.text != null or element.view != null) return none;
        if (element.style.justify_items == .stretch) return none;
        return element.fill.red % @as(u32, grids.len);
    }

    pub fn template_of(model: *const Model, element: *const core.Element) ?layout.Template {
        const at = model.grid_of(element);
        if (at == none) return null;
        const grid = &grids[at];
        return .{
            .columns = grid.columns[0..grid.columns_count],
            .rows = grid.rows[0..grid.rows_count],
            .other_rows = grid.other_rows,
        };
    }

    /// Some of the elements that hold nothing special draw. What they draw comes from their color,
    /// so that it also changes alone. `none` for the others.
    pub fn drawing_of(model: *const Model, element: *const core.Element) u32 {
        if (!model.has_drawings or element.text != null or element.view != null) return none;
        if (model.grid_of(element) != none or element.fill.green % 3 != 0) return none;
        return element.fill.green;
    }

    /// Right after `at`, inside it or inside something around it.
    fn insert(model: *Model, index: u32, at: u32, kind: Operation, prng: *stdx.Prng) bool {
        const entity = &model.entities[index];
        if (entity.count == elements_max) return false;
        // A view may be only another view, and then there is nowhere to put anything.
        if (!can_have_parts(entity)) return false;
        var element = random_element(prng);
        if (kind == .nest) {
            const inner = model.create() orelse return false;
            model.fill(inner, prng);
            element.view = model.handle_of(inner);
        }
        // What shows a view or a text has nothing else inside.
        const outer = entity.parts[at].element;
        const can_hold = outer.view == null and outer.text == null;
        const deepest = entity.parts[at].depth + @intFromBool(can_hold);
        const lowest = if (at + 1 < entity.count) entity.parts[at + 1].depth else 1;
        const depth = prng.between(@min(lowest, deepest), deepest);
        entity.insert(at + 1, .{ .depth = @max(1, depth), .element = element });
        return true;
    }

    fn remove(model: *Model, index: u32, at: u32) Edited {
        const entity = &model.entities[index];
        if (at == 0) return .{};
        const end = entity.end_of(at);
        var views: u32 = 0;
        for (entity.parts[at..end]) |part| {
            const view = part.element.view orelse continue;
            model.destroy(view.index);
            views += 1;
        }
        entity.cut(at, end);
        return .{
            .changed = .{ index, null },
            .kind = if (views > 0) .destroyed_views else .edited,
        };
    }

    /// Moves an element, with what is inside it, among the ones around the same parent.
    fn reorder(entity: *Entity, at: u32, operation: Operation) bool {
        if (at == 0) return false;
        const depth = entity.parts[at].depth;
        const end = entity.end_of(at);
        if (operation == .swap) {
            if (end == entity.count or entity.parts[end].depth != depth) return false;
            std.mem.rotate(Part, entity.parts[at..entity.end_of(end)], end - at);
            return true;
        }
        var first = at;
        while (entity.parts[first - 1].depth >= depth) first -= 1;
        if (first == at) return false;
        std.mem.rotate(Part, entity.parts[first..end], at - first);
        return true;
    }

    /// A view of another entity moves to this one, with its state.
    fn adopt(model: *Model, index: u32, prng: *stdx.Prng) Edited {
        if (model.entities[index].count == elements_max) return .{};
        if (!can_have_parts(&model.entities[index])) return .{};
        const any = model.pick(prng.below(entities_max));
        const giver = if (prng.chance(50)) any else model.find_hidden_holder() orelse any;
        if (giver == index) return .{};
        const from = &model.entities[giver];
        const at = for (from.slice(), 0..) |part, position| {
            if (position > 0 and part.element.view != null) break position;
        } else return .{};
        const part = from.parts[at];
        if (model.is_inside(index, part.element.view.?.index)) return .{};
        from.cut(@intCast(at), @intCast(at + 1));
        model.entities[index].insert(1, .{ .depth = 1, .element = part.element });
        return .{ .changed = .{ giver, index }, .kind = .adopted };
    }

    /// One that nobody shows and that shows another one.
    fn find_hidden_holder(model: *const Model) ?u32 {
        for (&model.entities, 0..) |*entity, index| {
            if (!entity.is_alive or index == model.root) continue;
            if (model.parent_of(@intCast(index)) != null) continue;
            for (entity.slice(), 0..) |part, position| {
                if (position > 0 and part.element.view != null) return @intCast(index);
            }
        }
        return null;
    }

    /// The first view from `at` on. What is inside it stays inside.
    fn hide(model: *Model, index: u32, at: u32) Edited {
        const entity = &model.entities[index];
        for (entity.slice(), 0..) |part, position| {
            if (position == 0 or position < at or part.element.view == null) continue;
            entity.cut(@intCast(position), @intCast(position + 1));
            return .{ .changed = .{ index, null }, .kind = .hidden };
        }
        return .{};
    }

    /// One of the hidden ones, at any depth.
    fn show(model: *Model, index: u32, prng: *stdx.Prng) Edited {
        if (model.entities[index].count == elements_max) return .{};
        if (!can_have_parts(&model.entities[index])) return .{};
        const first = prng.below(entities_max);
        for (0..entities_max) |step| {
            const hidden: u32 = @intCast((first + step) % entities_max);
            if (!model.entities[hidden].is_alive or hidden == model.root) continue;
            if (model.parent_of(hidden) != null or model.is_inside(index, hidden)) continue;
            var element = random_element(prng);
            element.view = model.handle_of(hidden);
            model.entities[index].insert(1, .{ .depth = 1, .element = element });
            return .{ .changed = .{ index, null }, .kind = .shown };
        }
        return .{};
    }

    /// In the first view that needs it, because an edit changes two at most.
    fn heal(model: *Model) Edited {
        for (&model.entities, 0..) |*entity, index| {
            if (!entity.is_alive) continue;
            var healed = false;
            for (entity.parts[0..entity.count]) |*part| {
                if (!is_wrong(part.element)) continue;
                part.element.radius = 0;
                part.element.style.content = .{};
                part.element.style.margin = .{};
                healed = true;
            }
            if (healed) return .{ .changed = .{ @intCast(index), null }, .kind = .edited };
        }
        return .{};
    }

    fn is_inside(model: *const Model, inner: u32, outer: u32) bool {
        var at = inner;
        // Each turn goes one view out, and there are no more than these.
        for (0..entities_max) |_| {
            if (at == outer) return true;
            at = model.parent_of(at) orelse return false;
        }
        unreachable;
    }

    pub fn parent_of(model: *const Model, inner: u32) ?u32 {
        for (&model.entities, 0..) |*entity, index| {
            if (!entity.is_alive) continue;
            for (entity.slice()) |part| {
                const view = part.element.view orelse continue;
                if (view.index == inner) return @intCast(index);
            }
        }
        return null;
    }

    /// Puts the window inside a new view, or leaves only one of the views it shows.
    pub fn change_root(model: *Model, value: u32) bool {
        var prng = stdx.Prng.init(value);
        const old = model.root;
        if (prng.chance(40)) {
            const new = model.create() orelse return false;
            model.fill(new, &prng);
            model.root = new;
            var element = random_element(&prng);
            element.view = model.handle_of(old);
            if (prng.chance(30)) {
                model.entities[new].parts[0] = .{ .depth = 0, .element = element };
                model.entities[new].count = 1;
            } else {
                model.entities[new].parts[0].element.text = null;
                model.entities[new].insert(1, .{ .depth = 1, .element = element });
            }
            return true;
        }
        const entity = &model.entities[old];
        const at = for (entity.slice(), 0..) |part, position| {
            if (part.element.view != null) break position;
        } else return false;
        model.root = entity.parts[at].element.view.?.index;
        entity.cut(@intCast(at), @intCast(at + 1));
        model.destroy(old);
        return true;
    }
};

fn can_have_parts(entity: *const Entity) bool {
    const first = entity.parts[0].element;
    return first.view == null and first.text == null;
}

const FunctionTag = @typeInfo(core.Function).@"enum".tag_type;

/// What a view says of some of its elements, for who does not see them.
pub fn said_of(element: *const core.Element) ?core.Access {
    if (element.key % 4 != 1) return null;
    const roles = [_]core.Role{ .group, .button, .list, .check_box };
    return .{
        .role = roles[element.key / 4 % roles.len],
        .name = if (element.key % 3 == 0) "said" else "",
        .states = .{ .is_checked = element.key % 5 == 0 },
    };
}

pub fn answer(argument: u32) core.Handler {
    return .{
        .function = @fromBackingInt(@as(FunctionTag, argument % 3)),
        .entity = .{ .index = argument % 5, .generation = 1 },
        .argument = argument,
    };
}

/// The same rule as `Painter.faded`.
fn faded(color: scene.Color, opacity: f32) scene.Color {
    if (opacity == 1) return color;
    var result = color;
    result.alpha = @intFromFloat(@round(@as(f32, @floatFromInt(color.alpha)) * opacity));
    return result;
}

fn random_element(prng: *stdx.Prng) core.Element {
    var element: core.Element = .{ .style = random_style(prng) };
    if (prng.chance(50)) element.key = prng.next();
    if (prng.chance(60)) element.fill = random_color(prng);
    if (prng.chance(20)) element.radius = quarters(prng, 20);
    if (prng.chance(20)) {
        element.border_width = quarters(prng, 8);
        element.border_color = random_color(prng);
    }
    if (prng.chance(15)) element.shadow = .{
        .x = quarters(prng, 16) - 2,
        .y = quarters(prng, 16) - 2,
        .blur = quarters(prng, 16),
        .color = random_color(prng),
    };
    element.clips = prng.chance(15);
    if (prng.chance(30)) element.on_click = answer(prng.below(1000));
    // From a copy, so that the elements of seeds older than these two fields stay the same.
    var copy = prng.*;
    var extra = stdx.Prng.init(copy.next() ^ 0x9e37_79b9_7f4a_7c15);
    if (extra.chance(10)) element.turn = quarters(&extra, 8) - 1;
    if (extra.chance(10)) element.pointer = .text;
    element.floats = extra.chance(20);
    if (extra.chance(10)) element.image = @fromBackingInt(@intCast(extra.below(4)));
    if (extra.chance(15)) element.opacity = @as(f32, @floatFromInt(extra.below(5))) / 4;
    if (extra.chance(20)) element.paint = &paints[extra.below(paints.len)];
    // After all the others, for the same reason.
    if (extra.chance(8)) element.paint = &paints_spread[extra.below(paints_spread.len)];
    if (extra.chance(8)) element.paint = &paints_shaded[extra.below(paints_shaded.len)];
    if (extra.chance(8)) {
        element.paint = &paints_drawn[extra.below(paints_drawn.len)];
        if (!element.paint.?.pose.is_still()) element.image = @fromBackingInt(1);
    }
    if (extra.chance(8)) element.paint = &paints_with_sides[extra.below(paints_with_sides.len)];
    return element;
}

/// What they look like is in the reference images. Here it is about who has one, when and where.
const paints = [_]core.Paint{
    .{ .gradient = .{ .to = .{ .red = 1, .green = 2, .blue = 3 }, .angle = 1 } },
    .{ .gradient = .{ .to = .transparent } },
    .{ .corners = .{ .top_left = 4 } },
    .{},
};

const paints_spread = [_]core.Paint{
    .{ .shadow_spread = 1.5 },
    .{ .shadow_spread = -2.25, .corners = .{ .top_left = 4 }, .fit = .cover },
};

const paints_shaded = [_]core.Paint{
    .{ .shadows = core.BoxShadow.several(&.{
        .{ .y = 1, .blur = 2, .color = .{ .red = 1, .green = 2, .blue = 3 } },
        .{ .y = 9.5, .blur = 6, .spread = -1, .color = .{ .red = 4, .green = 5, .blue = 6 } },
    }) },
    .{ .shadows = core.BoxShadow.several(&.{
        .{
            .x = 0.5,
            .y = 2,
            .blur = 3,
            .color = .{ .red = 7, .green = 8, .blue = 9 },
            .is_inside = true,
        },
        .none,
        .{ .spread = 2, .color = .{ .red = 10, .green = 11, .blue = 12, .alpha = 90 } },
    }) },
};

const paints_drawn = [_]core.Paint{
    .{ .pattern = .{ .stripes = .{
        .color = .{ .red = 13, .green = 14, .blue = 15 },
        .width = 1.5,
        .gap = 2.5,
        .angle = 0.5,
        .shift = 3,
    } } },
    .{
        .pattern = .{ .squares = .{ .color = .{ .red = 16, .green = 17, .blue = 18 }, .side = 3 } },
        .pose = .{ .y = -150 },
    },
    .{ .pose = .{ .x = 4, .y = 20, .scale = 6, .turn = 0.75 }, .fit = .contain },
    .{ .pose = .{ .scale = 0 } },
};

const paints_with_sides = [_]core.Paint{
    .{ .sides = .{ .left = 3, .bottom = 1.5 } },
    .{
        .sides = .{ .top = 2, .right = 5 },
        .gradient = .{ .to = .{ .red = 1, .green = 2, .blue = 3 }, .angle = 1 },
        .pattern = .{ .squares = .{ .color = .{ .red = 16, .green = 17, .blue = 18 }, .side = 3 } },
    },
    .{
        .sides = .{ .left = 1, .top = 4, .right = 2.5 },
        .shadows = core.BoxShadow.several(&.{.{
            .y = 2,
            .blur = 3,
            .color = .{ .red = 7, .green = 8, .blue = 9 },
            .is_inside = true,
        }}),
    },
};

/// Of the left, the top, the right and the bottom.
fn border_of(element: core.Element) [4]f32 {
    const sides = if (element.paint) |paint| paint.sides else null;
    const each = sides orelse return @splat(element.border_width);
    return .{ each.left, each.top, each.right, each.bottom };
}

/// Each corner, from the top left one and as a clock goes.
const Rounded = struct {
    each: [4]f32,

    /// Within a border the corners are rounder, by the wider of the two sides that meet there.
    fn within(radius: f32, border: [4]f32) Rounded {
        const left, const top, const right, const bottom = border;
        return .{ .each = .{
            @max(0, radius - @max(left, top)),
            @max(0, radius - @max(right, top)),
            @max(0, radius - @max(right, bottom)),
            @max(0, radius - @max(left, bottom)),
        } };
    }

    fn largest(rounded: Rounded, bounds: [4]f32) f32 {
        var most: f32 = 0;
        for (rounded.each) |corner| most = @max(most, limited(corner, bounds));
        return most;
    }

    /// How much smaller than the largest one each of them is.
    fn name(rounded: Rounded, bounds: [4]f32) u32 {
        const most = rounded.largest(bounds);
        if (most == 0) return 0;
        var parts: [4]u8 = undefined;
        for (&parts, rounded.each) |*part, corner| {
            part.* = 255 - @as(u8, @intFromFloat(@round(255 * limited(corner, bounds) / most)));
        }
        return @bitCast(parts);
    }
};

/// Of a box that says its corners one by one, a little more than what fits in it.
fn limited(radius: f32, bounds: [4]f32) f32 {
    return @min(radius, @min(bounds[2], bounds[3]) + 1);
}

/// What a border leaves, turned as one with the box: its center goes around the one of the box.
fn within(bounds: [4]f32, border: [4]f32, turn: f32) [4]f32 {
    const left, const top, const right, const bottom = border;
    var inside: [4]f32 = .{
        bounds[0] + left,
        bounds[1] + top,
        @max(0, bounds[2] - left - right),
        @max(0, bounds[3] - top - bottom),
    };
    if (turn == 0) return inside;
    const away = [2]f32{
        inside[0] + inside[2] / 2 - bounds[0] - bounds[2] / 2,
        inside[1] + inside[3] / 2 - bounds[1] - bounds[3] / 2,
    };
    inside[0] += @cos(turn) * away[0] - @sin(turn) * away[1] - away[0];
    inside[1] += @sin(turn) * away[0] + @cos(turn) * away[1] - away[1];
    return inside;
}

fn told_text(handler: core.Handler) core.HandlerOf(core.Typed) {
    return .{
        .function = handler.function,
        .entity = handler.entity,
        .argument = handler.argument,
    };
}

fn random_keys(prng: *stdx.Prng) core.Keys {
    return .{
        .takes_focus = prng.chance(60),
        .on_text = if (prng.chance(40)) told_text(answer(prng.below(1000))) else null,
        .answers = if (prng.chance(40)) .{
            .group = prng.below(3),
            .actions = prng.next(),
            .handler = answer(prng.below(1000)),
        } else null,
    };
}

fn spoil(element: *core.Element, prng: *stdx.Prng) void {
    switch (prng.below(3)) {
        0 => element.radius = -1,
        1 => element.style.content.width = std.math.nan(f32),
        else => element.style.margin.left = std.math.inf(f32),
    }
}

/// Only what `spoil` does. Anything else made here can be drawn.
fn is_wrong(element: core.Element) bool {
    return element.radius < 0 or std.math.isNan(element.style.content.width) or
        std.math.isInf(element.style.margin.left);
}

fn random_color(prng: *stdx.Prng) scene.Color {
    const bits = prng.next();
    return .{
        .red = @truncate(bits),
        .green = @truncate(bits >> 8),
        .blue = @truncate(bits >> 16),
        .alpha = if (prng.chance(10)) 0 else @as(u8, @truncate(bits >> 24)) | 1,
    };
}

fn random_style(prng: *stdx.Prng) layout.Style {
    var style: layout.Style = .{};
    if (prng.chance(50)) style.direction = .row;
    if (prng.chance(60)) style.width = .{ .points = quarters(prng, 160) };
    if (prng.chance(60)) style.height = .{ .points = quarters(prng, 120) };
    if (prng.chance(30)) style.padding = .all(quarters(prng, 16));
    if (prng.chance(30)) style.gap = quarters(prng, 12);
    if (prng.chance(50)) style.content = .{
        .width = quarters(prng, 60),
        .height = quarters(prng, 60),
    };
    // The order of these numbers belongs to the seeds. New ones go at the end.
    if (prng.chance(20)) style.grow = quarters(prng, 12);
    if (prng.chance(40)) style.shrink = quarters(prng, 12);
    if (prng.chance(20)) style.align_items = .center;
    if (prng.chance(20)) style.justify_content = .space_around;
    if (prng.chance(15)) style.wrap = true;
    if (prng.chance(15)) style.position = .absolute;
    if (prng.chance(15)) style.inset.left = .{ .points = quarters(prng, 80) - 10 };
    if (prng.chance(15)) style.margin.top = quarters(prng, 40) - 5;
    if (prng.chance(10)) style.width = .{ .percent = quarters(prng, 400) };
    if (prng.chance(10)) style.max_height = .{ .points = quarters(prng, 100) };
    // From a copy, so that the seeds older than these fields stay the same.
    var copy = prng.*;
    var extra = stdx.Prng.init(copy.next() ^ 0x7f4a_7c15_9e37_79b9);
    if (extra.chance(25)) style.justify_items = @fromBackingInt(@intCast(extra.below(4)));
    if (extra.chance(15)) style.column = .{ .at = @intCast(extra.below(3)) };
    if (extra.chance(15)) style.row.span = 2;
    if (extra.chance(10)) style.align_items = .baseline;
    if (extra.chance(8)) style.reverse = true;
    if (extra.chance(8)) style.aspect = 0.5 + quarters(&extra, 12);
    if (extra.chance(8)) style.row_gap = quarters(&extra, 20);
    return style;
}

pub const DrawingWords = [80]u32;

/// The numbers of the drawing of an element, or null when they are points.
pub fn space_of(seed: u32) ?[2]f32 {
    return if (seed % 2 == 0) .{ 4, 3 } else null;
}

/// From none to three shapes of some lines each.
pub fn draw_with(pen: anytype, seed: u32) !void {
    const color: scene.Color = .{ .red = 7, .green = @intCast(seed), .blue = 0 };
    for (0..seed % 4) |shape| {
        if ((seed + shape) % 5 == 0) {
            const side: f32 = @floatFromInt(seed % 9);
            for (0..1 + seed % 3) |index| {
                try pen.box(.{ @floatFromInt(index), side }, .{ side, 2 }, .{ .color = color });
            }
            continue;
        }
        for (0..2 + (seed + shape) % 3) |index| {
            try pen.line(.{ @floatFromInt(index), @floatFromInt(seed % 7) });
        }
        try pen.paint(if (shape == 1)
            .{ .line = .{ .color = color, .dashes = &.{ 1, 2 } } }
        else
            .{ .fill = .{ .color = color } });
    }
}

/// What the store should have, written apart from the builder.
pub fn words_of(seed: u32, room: *DrawingWords) []const u32 {
    var writer: scene.drawing.Writer = .{ .words = room };
    draw_with(&writer, seed) catch unreachable;
    return room[0..writer.count];
}

const grids = [_]layout.Grid{
    .from(.{ .columns = &.{ .{ .share = 1 }, .{ .points = 20 } } }),
    .from(.{ .columns = &.{ .auto, .auto, .auto }, .other_rows = .{ .points = 15 } }),
    .from(.{ .columns = &.{.auto}, .rows = &.{ .auto, .{ .share = 1 } } }),
};

/// As the frame keeps the style of an element. What clips or scrolls has no `auto` minimum when it
/// follows an `aspect`.
pub fn style_kept(element: *const core.Element) layout.PackedStyle {
    const cuts = element.clips or element.scroll != null;
    return layout.PackedStyle.from(&element.style).cutting(cuts);
}

fn quarters(prng: *stdx.Prng, count: u32) f32 {
    return @as(f32, @floatFromInt(prng.below(count))) / 4;
}

/// A place where a click stops.
pub const Area = struct {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    handler: ?core.Handler,
    /// The closest one that says something about keys, in the order of the window, or `none`.
    stop: u32,
};

/// What each pool has to hold for the whole window.
pub const Needs = struct {
    nodes: u32 = 0,
    views: u32 = 0,
    view_depth: u32 = 0,
    blocks: u32 = 0,
    texts: u32 = 0,
    /// With all the places of their blocks.
    glyphs: u32 = 0,
    text_parts: u32 = 0,
    keys: u32 = 0,
    /// Texts that somebody writes. While they are described they take as much room as the keys, and
    /// afterwards none.
    marks: u32 = 0,
    paints: u32 = 0,
    grids: u32 = 0,
    drawings: u32 = 0,
    drawing_words: u32 = 0,
    clips: u32 = 0,
    primitives: u32 = 0,
    hit_areas: u32 = 0,
};

/// The window as it should be, with all the views in one tree.
pub const Picture = struct {
    pub const Float = struct { box: [4]f32, on_outside: ?core.Handler };

    parent: []u32,
    first_child: []u32,
    next_sibling: []u32,
    style: []layout.PackedStyle,
    grid: []u32,
    /// What it draws, or `none`.
    drawing: []u32,
    element: []core.Element,
    keys: []?core.Keys,
    stops: []core.Stop,
    /// The entity that has the element, and the one shown inside it, or `none`.
    owner: []u32,
    inner: []u32,
    /// Of each entity, when the picture was drawn.
    handles: [entities_max]stdx.Handle = undefined,
    engine: layout.Engine,
    primitives: []scene.Primitive,
    areas: []Area,
    needs: Needs = .{},
    /// Where each view that floats is, and who a press outside of all of them tells.
    floats: [core.floats_max]Float = undefined,
    float_count: u32 = 0,
    /// Some element cannot be drawn. Then only the needs of the tree are known.
    is_wrong: bool = false,

    pub fn init(arena: std.mem.Allocator) !Picture {
        return .{
            .parent = try arena.alloc(u32, nodes_max),
            .first_child = try arena.alloc(u32, nodes_max),
            .next_sibling = try arena.alloc(u32, nodes_max),
            .style = try arena.alloc(layout.PackedStyle, nodes_max),
            .grid = try arena.alloc(u32, nodes_max),
            .drawing = try arena.alloc(u32, nodes_max),
            .element = try arena.alloc(core.Element, nodes_max),
            .keys = try arena.alloc(?core.Keys, nodes_max),
            .stops = try arena.alloc(core.Stop, nodes_max),
            .owner = try arena.alloc(u32, nodes_max),
            .inner = try arena.alloc(u32, nodes_max),
            .engine = try .init(arena, nodes_max),
            .primitives = try arena.alloc(scene.Primitive, primitives_max),
            .areas = try arena.alloc(Area, areas_max),
        };
    }

    pub fn draw(picture: *Picture, model: *const Model) void {
        picture.needs = .{};
        for (&picture.handles, 0..) |*handle, entity| handle.* = model.handle_of(@intCast(entity));
        picture.gather(model);
        picture.is_wrong = for (picture.element[0..picture.needs.nodes]) |element| {
            if (is_wrong(element)) break true;
        } else false;
        if (picture.is_wrong) return;
        const links = picture.tree();
        for (0..picture.needs.nodes) |node| picture.engine.reset(@intCast(node));
        for (0..picture.needs.nodes) |node| picture.engine.mark(links, @intCast(node));
        picture.engine.compute(links, 0, model.window);
        picture.paint(model.window);
    }

    fn tree(picture: *const Picture) layout.Tree {
        return .{
            .parent = picture.parent,
            .first_child = picture.first_child,
            .next_sibling = picture.next_sibling,
            .style = picture.style,
            .grids = .{ .slots = picture.grid, .all = &grids },
            .leaves = .{
                .context = picture,
                .widths = &text_widths,
                .height = &text_height,
                .baseline = &text_baseline,
            },
        };
    }

    fn text_widths(context: *const anyopaque, node: u32) ?layout.Range {
        const picture: *const Picture = @ptrCast(@alignCast(context));
        return text_model.widths(picture.element[node].text orelse return null);
    }

    fn text_height(context: *const anyopaque, node: u32, width: f32) ?f32 {
        const picture: *const Picture = @ptrCast(@alignCast(context));
        return text_model.height(picture.element[node].text orelse return null, width);
    }

    fn text_baseline(context: *const anyopaque, node: u32, width: f32) ?f32 {
        const picture: *const Picture = @ptrCast(@alignCast(context));
        return text_model.first_baseline(picture.element[node].text orelse return null, width);
    }

    /// View after view, not from top to bottom: the numbers mean nothing, only the links do.
    fn gather(picture: *Picture, model: *const Model) void {
        const Waiting = struct { entity: u32, mount: u32, depth: u32 };
        var waiting: [entities_max]Waiting = undefined;
        waiting[0] = .{ .entity = model.root, .mount = none, .depth = 1 };
        var waiting_count: u32 = 1;
        var done: u32 = 0;
        while (done < waiting_count) : (done += 1) {
            const view = waiting[done];
            picture.needs.views += 1;
            picture.needs.view_depth = @max(picture.needs.view_depth, view.depth);
            var shape_count: u32 = 0;
            var around: [elements_max + 1]u32 = undefined;
            var last: [elements_max + 1]u32 = @splat(none);
            around[0] = view.mount;
            for (model.entities[view.entity].slice()) |part| {
                const node = picture.needs.nodes;
                picture.needs.nodes += 1;
                picture.style[node] = style_kept(&part.element);
                picture.grid[node] = model.grid_of(&part.element);
                picture.needs.grids += @intFromBool(picture.grid[node] != none);
                picture.drawing[node] = model.drawing_of(&part.element);
                if (picture.drawing[node] != none) {
                    var room: DrawingWords = undefined;
                    picture.needs.drawings += 1;
                    const words = words_of(picture.drawing[node], &room);
                    picture.needs.drawing_words += @intCast(words.len);
                }
                picture.element[node] = part.element;
                picture.keys[node] = part.keys_said();
                picture.needs.keys += @intFromBool(part.keys != null);
                picture.needs.paints += @intFromBool(part.element.paint != null);
                picture.owner[node] = view.entity;
                picture.inner[node] = none;
                picture.parent[node] = around[part.depth];
                picture.first_child[node] = none;
                picture.next_sibling[node] = none;
                if (last[part.depth] != none) {
                    picture.next_sibling[last[part.depth]] = node;
                } else if (around[part.depth] != none) {
                    picture.first_child[around[part.depth]] = node;
                }
                last[part.depth] = node;
                last[part.depth + 1] = none;
                around[part.depth + 1] = node;
                const is_used = part.keys != null or picture.drawing[node] != none;
                shape_count += @intFromBool(is_used or matters(part.element));
                if (part.element.text) |text| {
                    picture.needs.texts += 1;
                    picture.needs.text_parts += @intCast(text.parts.len);
                    picture.needs.marks += @intFromBool(text.marks != null);
                    // Sixteen glyphs in a block, which no two texts share.
                    picture.needs.glyphs += (@as(u32, @intCast(text.bytes.len)) + 15) / 16 * 16;
                }
                const inner = part.element.view orelse continue;
                picture.inner[node] = inner.index;
                waiting[waiting_count] = .{
                    .entity = inner.index,
                    .mount = node,
                    .depth = view.depth + 1,
                };
                waiting_count += 1;
            }
            // Eight shapes in a block, which no two views share.
            picture.needs.blocks += (shape_count + 7) / 8;
        }
    }

    /// Whether the element can be seen or used, or changes what others can.
    fn matters(element: core.Element) bool {
        return element.on_click != null or element.view != null or element.clips or
            element.shadow.is_seen() or has_more_shadows(element) or has_pattern(element) or
            element.text != null or has_box(element) or
            element.pointer != .default or element.image != .none;
    }

    const Visit = struct {
        node: u32,
        /// Where its view starts, and where its parent is inside that view.
        origin: [2]f32,
        offset: [2]f32,
        clip: [4]f32,
        clips: u32,
        handler: ?core.Handler,
        stop: u32,
        /// Of the elements around it in its view.
        opacity: f32 = 1,
    };

    fn paint(picture: *Picture, window: layout.Size) void {
        var stack: [nodes_max]Visit = undefined;
        const window_clip = [4]f32{ 0, 0, window.width, window.height };
        stack[0] = .{
            .node = 0,
            .origin = .{ 0, 0 },
            .offset = .{ 0, 0 },
            .clip = window_clip,
            .clips = 1,
            .handler = null,
            .stop = none,
        };
        var stop_count: u32 = 0;
        var count: u32 = 1;
        // What floats waits until everything else is painted, as `Painter.put_aside` does.
        var floats: [core.floats_max]Visit = undefined;
        var float_count: u32 = 0;
        var float_next: u32 = 0;
        while (count > 0 or float_next < float_count) {
            if (count == 0) {
                count = picture.push_children(&stack, count, floats[float_next]);
                float_next += 1;
                continue;
            }
            count -= 1;
            if (picture.is_floating(stack[count].node) and float_count < floats.len) {
                const float = picture.floating(stack[count]);
                floats[float_count] = float;
                picture.floats[float_count] = picture.float_place(float);
                float_count += 1;
                continue;
            }
            if (picture.keys[stack[count].node]) |keys| {
                const visit = &stack[count];
                const view = picture.handles[picture.owner[visit.node]];
                const id: core.ElementId = .{
                    .view = view,
                    .key = picture.element[visit.node].key,
                };
                const on_click = picture.element[visit.node].on_click orelse visit.handler;
                const stop = &picture.stops[stop_count];
                stop.write(id, .{
                    .node = none,
                    .keyed_slot = none,
                    .outer = visit.stop,
                }, &keys, on_click);
                visit.stop = stop_count;
                stop_count += 1;
            }
            count = picture.push_children(&stack, count, picture.paint_one(stack[count]));
        }
        picture.float_count = float_count;
    }

    /// Returns how many wait now. The first child is visited first.
    fn push_children(picture: *const Picture, stack: []Visit, start: u32, parent: Visit) u32 {
        var count = start;
        var inside = parent;
        var child = picture.first_child[parent.node];
        while (child != none) : (child = picture.next_sibling[child]) {
            inside.node = child;
            stack[count] = inside;
            count += 1;
        }
        // The last one pushed is the first one visited.
        std.mem.reverse(Visit, stack[start..count]);
        return count;
    }

    /// What the view of a node that floats starts from: where the node is, and no clip at all.
    fn floating(picture: *const Picture, visit: Visit) Visit {
        const rect = picture.engine.rects[visit.node];
        return .{
            .node = visit.node,
            // In the same order as `paint_one`, so that rounding is the same.
            .origin = .{
                visit.origin[0] + (visit.offset[0] + rect.x),
                visit.origin[1] + (visit.offset[1] + rect.y),
            },
            .offset = .{ 0, 0 },
            .clip = .{ -everywhere, -everywhere, everywhere, everywhere },
            .clips = 1,
            .handler = null,
            .stop = visit.stop,
            // A view inside has its own.
            .opacity = 1,
        };
    }

    /// Where its view is: the box of the first element in it, from where the view starts.
    fn float_place(picture: *const Picture, float: Visit) Float {
        const on_outside = picture.element[float.node].on_click;
        const root = picture.first_child[float.node];
        if (root == none) return .{ .box = @splat(0), .on_outside = on_outside };
        const rect = picture.engine.rects[root];
        return .{
            .box = .{ float.origin[0] + rect.x, float.origin[1] + rect.y, rect.width, rect.height },
            .on_outside = on_outside,
        };
    }

    /// The same rule as `Look.from`.
    fn is_floating(picture: *const Picture, node: u32) bool {
        const element = picture.element[node];
        return element.floats and picture.inner[node] != none and picture.keys[node] == null;
    }

    /// As its box, moved, and larger on each side.
    fn paint_shadow(
        picture: *Picture,
        clip: [4]f32,
        element: core.Element,
        bounds: [4]f32,
        opacity: f32,
        shadow: core.BoxShadow,
    ) void {
        const said: core.Paint = if (element.paint) |its| its.* else .{};
        const more = shadow.spread;
        const width = bounds[2] + 2 * more;
        const height = bounds[3] + 2 * more;
        if (!shadow.is_seen() or width < 0 or height < 0) return;
        const radius = if (said.corners) |each| each.top_left else element.radius;
        const grown = if (radius > 0) @max(radius + more, 0) else 0;
        const box = [4]f32{ 0, 0, width, height };
        const rounded = if (said.corners == null) grown else limited(grown, box);
        picture.add(clip, shadow.blur, .{
            .bounds = .{ bounds[0] + shadow.x - more, bounds[1] + shadow.y - more, width, height },
            .clip = undefined,
            .parameters = .{ rounded, shadow.blur, element.turn, 0 },
            .color = faded(shadow.color, opacity),
            .border_color = .transparent,
            .kind = if (shadow.blur > 0) .shadow else .rectangle,
            .name = if (said.corners == null) 0 else 0xffff_ff00,
        });
    }

    /// Within the border. None of the paints that say one also says its corners.
    fn paint_inner_shadow(
        picture: *Picture,
        clip: [4]f32,
        element: core.Element,
        bounds: [4]f32,
        opacity: f32,
        shadow: core.BoxShadow,
    ) void {
        const inside = within(bounds, border_of(element), element.turn);
        if (inside[2] == 0 or inside[3] == 0) return;
        const radius, const name = rounded_within(element, bounds, inside);
        const cosine = @cos(element.turn);
        const sine = @sin(element.turn);
        const way: [2]f16 = .{
            @floatCast(cosine * shadow.x + sine * shadow.y),
            @floatCast(cosine * shadow.y - sine * shadow.x),
        };
        picture.add(clip, 0, .{
            .bounds = inside,
            .clip = undefined,
            .parameters = .{
                radius, shadow.blur, element.turn, shadow.spread,
            },
            .color = faded(shadow.color, opacity),
            .border_color = std.mem.bytesToValue(scene.Color, std.mem.asBytes(&way)),
            .kind = .inner_shadow,
            .name = name,
        });
    }

    /// The corners of what is within the border. They are said one by one when the sides are.
    fn rounded_within(element: core.Element, bounds: [4]f32, inside: [4]f32) struct { f32, u32 } {
        const border = border_of(element);
        const has_sides = if (element.paint) |said| said.sides != null else false;
        if (!has_sides) return .{ @max(0, element.radius - border[0]), 0 };
        const most = @min(element.radius, @min(bounds[2], bounds[3]) / 2);
        const rounded: Rounded = .within(most, border);
        return .{ rounded.largest(inside), rounded.name(inside) };
    }

    /// Where a shadow inside of it would be.
    fn paint_pattern(
        picture: *Picture,
        clip: [4]f32,
        element: core.Element,
        bounds: [4]f32,
        opacity: f32,
        pattern: scene.Pattern,
    ) void {
        const inside = within(bounds, border_of(element), element.turn);
        if (inside[2] == 0 or inside[3] == 0) return;
        const radius, const name = rounded_within(element, bounds, inside);
        const lengths: [2]f32, const way: [2]u16 = switch (pattern) {
            // None of them turns all around, nor is moved further than the next one.
            .stripes => |stripes| .{ .{ stripes.width, stripes.width + stripes.gap }, .{
                @intFromFloat(@round(stripes.angle / std.math.tau * 65_536)),
                @intFromFloat(@round(stripes.shift / (stripes.width + stripes.gap) * 65_536)),
            } },
            .squares => |squares| .{ .{ squares.side, 0 }, .{ 0, 0 } },
        };
        picture.add(clip, 0, .{
            .bounds = inside,
            .clip = undefined,
            .parameters = .{
                radius, lengths[0], element.turn, lengths[1],
            },
            .color = faded(pattern.color(), opacity),
            .border_color = std.mem.bytesToValue(scene.Color, std.mem.asBytes(&way)),
            .kind = .pattern,
            .name = name,
        });
    }

    /// Returns what its children start from.
    fn paint_one(picture: *Picture, visit: Visit) Visit {
        const element = picture.element[visit.node];
        // In the same order as `Builder.open`, so that rounding is the same.
        const opacity = std.math.clamp(element.opacity, 0, 1) * visit.opacity;
        const rect = picture.engine.rects[visit.node];
        const offset = [2]f32{ visit.offset[0] + rect.x, visit.offset[1] + rect.y };
        const x = visit.origin[0] + offset[0];
        const y = visit.origin[1] + offset[1];
        const bounds = [4]f32{ x, y, rect.width, rect.height };
        const corners = if (element.paint) |said| said.corners else null;
        const radius = if (corners) |each| limited(each.top_left, bounds) else element.radius;
        // How much smaller than the first one each corner is. The others have none.
        const name: u32 = if (corners == null) 0 else 0xffff_ff00;
        const said: core.Paint = if (element.paint) |its| its.* else .{};
        picture.paint_shadow(visit.clip, element, bounds, opacity, .{
            .x = element.shadow.x,
            .y = element.shadow.y,
            .blur = element.shadow.blur,
            .spread = said.shadow_spread,
            .color = element.shadow.color,
        });
        for (said.shadows) |shadow| if (!shadow.is_inside) {
            picture.paint_shadow(visit.clip, element, bounds, opacity, shadow);
        };
        if (said.gradient != null or said.sides != null) {
            picture.paint_in_two(visit.clip, element, bounds, opacity);
        } else if (has_box(element)) picture.add(visit.clip, 0, .{
            .bounds = bounds,
            .clip = undefined,
            .parameters = .{ radius, element.border_width, element.turn, 0 },
            .color = faded(element.fill, opacity),
            .border_color = faded(element.border_color, opacity),
            .kind = .rectangle,
            .name = name,
        });
        if (said.pattern) |pattern| {
            picture.paint_pattern(visit.clip, element, bounds, opacity, pattern);
        }
        for (said.shadows) |shadow| if (shadow.is_inside and shadow.is_seen()) {
            picture.paint_inner_shadow(visit.clip, element, bounds, opacity, shadow);
        };
        const handler = element.on_click orelse visit.handler;
        const cut = intersect(visit.clip, .{ x, y, x + rect.width, y + rect.height });
        picture.paint_image(visit.clip, element, bounds, opacity);
        picture.paint_drawing(visit.clip, visit.node, bounds, opacity);
        picture.paint_text(if (element.clips) cut else visit.clip, element, bounds, opacity);
        const hears_mouse = element.pointer != .default;
        const stops_clicks = has_box(element) or element.on_click != null or element.text != null or
            hears_mouse;
        if (stops_clicks) {
            picture.add_area(cut, handler, visit.stop);
            picture.add_links(visit, bounds, cut);
        }
        var inside = visit;
        inside.handler = handler;
        inside.offset = offset;
        inside.opacity = opacity;
        if (picture.inner[visit.node] != none) {
            inside.origin = .{ x, y };
            inside.offset = .{ 0, 0 };
            inside.opacity = 1;
        }
        if (element.clips) {
            inside.clip = cut;
            inside.clips += 1;
            picture.needs.clips = @max(picture.needs.clips, inside.clips);
        }
        return inside;
    }

    /// The inside goes to the middle of a border that hides it, and the border is another shape.
    fn paint_in_two(
        picture: *Picture,
        clip: [4]f32,
        element: core.Element,
        bounds: [4]f32,
        opacity: f32,
    ) void {
        const gradient = element.paint.?.gradient;
        const from = faded(element.fill, opacity);
        const to = if (gradient) |its| faded(its.to, opacity) else from;
        const color = faded(element.border_color, opacity);
        const border = border_of(element);
        const widest = @max(border[0], border[1], border[2], border[3]);
        const has_border = widest > 0 and color.alpha > 0;
        const hides = has_border and color.alpha == 255;
        var hidden: [4]f32 = @splat(0);
        if (hides) for (&hidden, border, 0..) |*half, side, index| {
            half.* = @min(side, bounds[2 + index % 2]) / 2;
        };
        const inside = within(bounds, hidden, element.turn);
        const rounded: Rounded = .within(element.radius, hidden);
        if (from.alpha > 0 or to.alpha > 0) picture.add(clip, 0, .{
            .bounds = inside,
            .clip = undefined,
            .parameters = .{
                rounded.largest(inside),
                // Its edge is not seen, so it does not go to a whole pixel.
                if (hides) 1 else 0,
                element.turn,
                if (gradient) |its| its.angle else 0,
            },
            .color = from,
            .border_color = to,
            .kind = .gradient,
            .name = rounded.name(inside),
        });
        if (!has_border) return;
        var parts: [4]u8 = undefined;
        for (&parts, border) |*part, side| part.* = @intFromFloat(@round(255 * side / widest));
        picture.add(clip, 0, .{
            .bounds = bounds,
            .clip = undefined,
            .parameters = .{ element.radius, widest, element.turn, 0 },
            .color = color,
            .border_color = .{
                .red = parts[0],
                .green = parts[1],
                .blue = parts[2],
                .alpha = parts[3],
            },
            .kind = .frame,
        });
    }

    /// All of its box, where its numbers start after the padding.
    fn paint_drawing(
        picture: *Picture,
        clip: [4]f32,
        node: u32,
        bounds: [4]f32,
        opacity: f32,
    ) void {
        const seed = picture.drawing[node];
        if (seed == none) return;
        const padding = picture.element[node].style.padding;
        const x = bounds[0] + padding.left;
        const y = bounds[1] + padding.top;
        const width = @max(0, bounds[2] - padding.left - padding.right);
        const height = @max(0, bounds[3] - padding.top - padding.bottom);
        const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
        const box = [4]f32{ bounds[0], bounds[1], bounds[0] + bounds[2], bounds[1] + bounds[3] };
        picture.add_in(clip, box, .{
            .bounds = bounds,
            .clip = undefined,
            .parameters = .{ x - bounds[0], y - bounds[1], width, height },
            .color = faded(white, opacity),
            .border_color = .transparent,
            .kind = .named_drawing,
            .name = seed,
        });
    }

    /// Inside the padding, as the text.
    fn paint_image(
        picture: *Picture,
        clip: [4]f32,
        element: core.Element,
        bounds: [4]f32,
        opacity: f32,
    ) void {
        const image = element.image;
        if (image == .none) return;
        const padding = element.style.padding;
        const x = bounds[0] + padding.left;
        const y = bounds[1] + padding.top;
        const width = @max(0, bounds[2] - padding.left - padding.right);
        const height = @max(0, bounds[3] - padding.top - padding.bottom);
        if (width == 0 or height == 0) return;
        // The top left corner is the only one that some element has by itself.
        const said = if (element.paint) |its| its.corners else null;
        const fit = if (element.paint) |its| its.fit else .fill;
        const others = if (said == null) element.radius else 0;
        const first = if (said) |each| each.top_left else element.radius;
        const most = @min(bounds[2], bounds[3]) / 2;
        const left = padding.left;
        const right = padding.right;
        var radii = [4]f32{
            @max(0, @min(first, most) - @max(left, padding.top)),
            @max(0, @min(others, most) - @max(right, padding.top)),
            @max(0, @min(others, most) - @max(right, padding.bottom)),
            @max(0, @min(others, most) - @max(left, padding.bottom)),
        };
        for (&radii) |*radius| radius.* = limited(radius.*, .{ x, y, width, height });
        const largest = @max(radii[0], radii[1], radii[2], radii[3]);
        var smaller: [4]u8 = @splat(0);
        if (largest > 0) for (&smaller, radii) |*less, radius| {
            less.* = 255 - @as(u8, @intFromFloat(@round(255 * radius / largest)));
        };
        const pose: scene.Pose = if (element.paint) |its| its.pose else .still;
        if (pose.scale == 0) return;
        const code: f32 = @floatFromInt(@backingInt(fit));
        const moved = [4]f32{ x + pose.x, y + pose.y, width, height };
        picture.add_in(clip, reach_of(moved, pose), .{
            .bounds = moved,
            .clip = undefined,
            .parameters = .{
                largest, pose.scale, pose.turn, code + @as(f32, if (pose.is_still()) 0 else 3),
            },
            .color = faded(.{ .red = 255, .green = 255, .blue = 255, .alpha = 255 }, opacity),
            .border_color = std.mem.bytesToValue(scene.Color, &smaller),
            .kind = .named_image,
            .name = @backingInt(image),
        });
    }

    fn paint_text(
        picture: *Picture,
        clip: [4]f32,
        element: core.Element,
        bounds: [4]f32,
        opacity: f32,
    ) void {
        const text = element.text orelse return;
        const padding = element.style.padding;
        const width = @max(0, bounds[2] - padding.left - padding.right);
        const box = [3]f32{ bounds[0] + padding.left, bounds[1] + padding.top, width };
        const size = text.style.size;
        const lines = text_model.lines_of(text, width);
        picture.paint_parts(clip, text, &lines, box, opacity, .behind);
        // Letters may leave their line by as much as their size, and no more is looked at.
        var reach = size;
        for (text.parts) |part| reach = @max(reach, size * part.scale);
        for (0..lines.count) |index| {
            const place = text_model.place(text, &lines, index, box);
            if (place.top - reach >= clip[3]) break;
            if (place.top + place.height + reach <= clip[1]) continue;
            picture.paint_letters(clip, text, &place, 0, opacity);
            if (place.ellipsis) |left| picture.add_letter(clip, .{ left, place.baseline }, size, .{
                .color = faded(text.style.color, opacity),
                .name = @as(u32, text.style.family) << 24 | '~',
            });
            picture.paint_letters(clip, text, &place, 1, opacity);
        }
        picture.paint_parts(clip, text, &lines, box, opacity, .over);
    }

    /// The ones before the "…" of a line that is cut in the middle, or the ones after it.
    fn paint_letters(
        picture: *Picture,
        clip: [4]f32,
        text: core.Text,
        place: *const text_model.Place,
        half: u1,
        opacity: f32,
    ) void {
        const size = text.style.size;
        const seen = place.half(half);
        var x = seen.x;
        for (seen.first..seen.end) |at| {
            const part = text_model.part_at(text, at);
            const scale = if (part) |known| known.scale else 1;
            const color = (if (part) |known| known.color else null) orelse text.style.color;
            const family = (if (part) |known| known.family else null) orelse text.style.family;
            const strength = if (part) |known| known.opacity else 1;
            picture.add_letter(clip, .{ x, place.baseline }, size * scale, .{
                .color = faded(faded(color, strength), opacity),
                // The family that PlainText writes as the font, above the glyph.
                .name = @as(u32, family) << 24 | text.bytes[at],
            });
            x += 0.5 * scale * size + text.style.letter_spacing;
        }
    }

    fn add_letter(
        picture: *Picture,
        clip: [4]f32,
        at: [2]f32,
        size: f32,
        look: struct { color: scene.Color, name: u32 },
    ) void {
        const x, const y = at;
        picture.add_in(clip, .{ x - size, y - 2 * size, x + 2 * size, y + size }, .{
            .bounds = .{ x, y, size, 0 },
            .clip = undefined,
            .parameters = @splat(0),
            .color = look.color,
            .border_color = .transparent,
            .kind = .named_glyph,
            .name = look.name,
        });
    }

    /// The letters of a part in one line, from the left edge to the right one.
    fn piece_of(
        text: core.Text,
        place: *const text_model.Place,
        half: u1,
        part: *const core.Text.Part,
    ) ?[2]f32 {
        const seen = place.half(half);
        const first = @max(part.start, seen.first);
        const end = @min(part.end, seen.end);
        if (first >= end) return null;
        const size = text.style.size;
        const left = text_model.width_between(text, seen.first, first);
        const width = text_model.width_between(text, first, end);
        return .{ seen.x + left * size, width * size };
    }

    /// The fills before the letters of the text, and the lines after them.
    fn paint_parts(
        picture: *Picture,
        clip: [4]f32,
        text: core.Text,
        lines: *const text_model.Lines,
        box: [3]f32,
        opacity: f32,
        use: enum { behind, over },
    ) void {
        const measures = core.PlainText.measures;
        for (text.parts) |*part| for (0..2 * lines.count) |index| {
            const place = text_model.place(text, lines, index / 2, box);
            const half: u1 = @intCast(index % 2);
            const x, const width = piece_of(text, &place, half, part) orelse continue;
            const size = text.style.size * part.scale;
            const thick = @max(1, @round(size / 16));
            const y = place.baseline;
            const color = part.color orelse text.style.color;
            if (use == .behind) {
                const height = (measures.ascent + measures.descent) * size;
                const top = y - measures.ascent * size;
                const fill = faded(part.fill, part.opacity);
                picture.add_plain(clip, .{ x, top, width, height }, fill, opacity);
                continue;
            }
            const both = [_]struct { bool, core.Text.Line, f32 }{
                .{ part.is_underlined, part.under, @round(y + measures.descent / 2 * size) },
                .{ part.is_struck, part.through, @round(y - 0.25 * size) },
            };
            for (both) |each| {
                const is_there, const line, const at = each;
                if (!is_there) continue;
                const tall = if (line.thickness > 0) line.thickness else thick;
                const ink = faded(line.color orelse color, part.opacity);
                if (line.is_wavy) {
                    picture.add_wave(clip, .{ x, at - tall, width, tall * 4 }, ink, opacity);
                } else picture.add_plain(clip, .{ x, at, width, tall }, ink, opacity);
            }
        };
    }

    fn add_wave(
        picture: *Picture,
        clip: [4]f32,
        bounds: [4]f32,
        color: scene.Color,
        opacity: f32,
    ) void {
        picture.add(clip, 0, .{
            .bounds = bounds,
            .clip = undefined,
            .parameters = .{ 0, 0, 0, bounds[3] / 4 },
            .color = faded(color, opacity),
            .border_color = .transparent,
            .kind = .rectangle,
        });
    }

    /// Nothing when it is transparent.
    fn add_plain(
        picture: *Picture,
        clip: [4]f32,
        bounds: [4]f32,
        color: scene.Color,
        opacity: f32,
    ) void {
        if (color.alpha == 0) return;
        picture.add(clip, 0, .{
            .bounds = bounds,
            .clip = undefined,
            .parameters = @splat(0),
            .color = faded(color, opacity),
            .border_color = .transparent,
            .kind = .rectangle,
        });
    }

    /// Over the area of the whole text, the letters that are clicked apart.
    fn add_links(picture: *Picture, visit: Visit, bounds: [4]f32, cut: [4]f32) void {
        const element = picture.element[visit.node];
        const text = element.text orelse return;
        const padding = element.style.padding;
        const width = @max(0, bounds[2] - padding.left - padding.right);
        const box = [3]f32{ bounds[0] + padding.left, bounds[1] + padding.top, width };
        const clip = if (element.clips) cut else visit.clip;
        const lines = text_model.lines_of(text, width);
        for (text.parts) |*part| {
            if (part.on_click == null) continue;
            for (0..2 * lines.count) |index| {
                const place = text_model.place(text, &lines, index / 2, box);
                const half: u1 = @intCast(index % 2);
                const x, const wide = piece_of(text, &place, half, part) orelse continue;
                const bottom = place.top + place.height;
                const seen = intersect(clip, .{ x, place.top, x + wide, bottom });
                picture.add_area(seen, part.on_click, visit.stop);
            }
        }
    }

    fn add_area(picture: *Picture, seen: [4]f32, handler: ?core.Handler, stop: u32) void {
        if (seen[0] >= seen[2] or seen[1] >= seen[3]) return;
        picture.areas[picture.needs.hit_areas] = .{
            .left = seen[0],
            .top = seen[1],
            .right = seen[2],
            .bottom = seen[3],
            .handler = handler,
            .stop = stop,
        };
        picture.needs.hit_areas += 1;
    }

    fn add(picture: *Picture, clip: [4]f32, spread: f32, primitive: scene.Primitive) void {
        const bounds = primitive.bounds;
        // A turned box reaches as far as its corners do.
        const turn = primitive.parameters[2];
        const cosine = @abs(@cos(turn));
        const sine = @abs(@sin(turn));
        const half = [2]f32{ bounds[2] / 2, bounds[3] / 2 };
        const reach = [2]f32{
            cosine * half[0] + sine * half[1] + spread,
            sine * half[0] + cosine * half[1] + spread,
        };
        const center = [2]f32{ bounds[0] + half[0], bounds[1] + half[1] };
        if (turn == 0) return picture.add_in(clip, .{
            bounds[0] - spread,
            bounds[1] - spread,
            bounds[0] + bounds[2] + spread,
            bounds[1] + bounds[3] + spread,
        }, primitive);
        picture.add_in(clip, .{
            center[0] - reach[0],
            center[1] - reach[1],
            center[0] + reach[0],
            center[1] + reach[1],
        }, primitive);
    }

    /// `reach` is everything that it could paint.
    fn add_in(picture: *Picture, clip: [4]f32, reach: [4]f32, primitive: scene.Primitive) void {
        const seen = intersect(clip, reach);
        if (seen[0] >= seen[2] or seen[1] >= seen[3]) return;
        const added = &picture.primitives[picture.needs.primitives];
        added.* = primitive;
        added.clip = .{ .left = clip[0], .top = clip[1], .right = clip[2], .bottom = clip[3] };
        picture.needs.primitives += 1;
    }
};

/// Everything that an image could paint.
fn reach_of(box: [4]f32, pose: scene.Pose) [4]f32 {
    const scale = pose.scale;
    const seen = [2]f32{ box[2] * scale, box[3] * scale };
    const corner = [2]f32{
        box[0] + box[2] * (1 - scale) / 2,
        box[1] + box[3] * (1 - scale) / 2,
    };
    const half = [2]f32{
        (corner[0] + seen[0] - corner[0]) / 2,
        (corner[1] + seen[1] - corner[1]) / 2,
    };
    const middle = [2]f32{ corner[0] + half[0], corner[1] + half[1] };
    const cosine = @abs(@cos(pose.turn));
    const sine = @abs(@sin(pose.turn));
    const far = [2]f32{ cosine * half[0] + sine * half[1], sine * half[0] + cosine * half[1] };
    return if (pose.turn == 0) .{
        corner[0],           corner[1],
        corner[0] + seen[0], corner[1] + seen[1],
    } else .{
        middle[0] - far[0], middle[1] - far[1],
        middle[0] + far[0], middle[1] + far[1],
    };
}

fn has_more_shadows(element: core.Element) bool {
    const paint = element.paint orelse return false;
    for (paint.shadows) |shadow| if (shadow.is_seen()) return true;
    return false;
}

fn has_pattern(element: core.Element) bool {
    const paint = element.paint orelse return false;
    return if (paint.pattern) |pattern| pattern.color().alpha > 0 else false;
}

fn has_box(element: core.Element) bool {
    const border = border_of(element);
    const widest = @max(border[0], border[1], border[2], border[3]);
    const has_border = widest > 0 and element.border_color.alpha > 0;
    const paint = element.paint orelse return has_border or element.fill.alpha > 0;
    const fades_in = if (paint.gradient) |gradient| gradient.to.alpha > 0 else false;
    return has_border or fades_in or element.fill.alpha > 0;
}

fn intersect(one: [4]f32, other: [4]f32) [4]f32 {
    return .{
        @max(one[0], other[0]),
        @max(one[1], other[1]),
        @min(one[2], other[2]),
        @min(one[3], other[3]),
    };
}

/// Who answers at a point: the last one drawn there.
pub fn resolve(areas: []const Area, x: f32, y: f32) ?core.Handler {
    var found: ?core.Handler = null;
    for (areas) |area| {
        const is_inside = area.left <= x and x < area.right and area.top <= y and y < area.bottom;
        if (is_inside) found = area.handler;
    }
    return found;
}

/// Who a press at this point tells, as `Frame.outside_floats` does.
pub fn outside_floats(floats: []const Picture.Float, x: f32, y: f32) core.Outside {
    var outside: core.Outside = .{};
    for (floats) |float| {
        const box = float.box;
        if (x >= box[0] and x < box[0] + box[2] and y >= box[1] and y < box[1] + box[3]) return .{};
    }
    for (floats) |float| {
        outside.handlers[outside.count] = float.on_outside orelse continue;
        outside.count += 1;
    }
    return outside;
}
