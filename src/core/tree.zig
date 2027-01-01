//! What is kept between frames: the elements of every view that is open, linked by index, and the
//! shapes that each view paints. It only stores. `tree_update.zig` changes it and `tree_paint.zig`
//! reads it.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const DescribedElement = @import("element.zig").Described;
const Drawings = @import("drawings.zig").Drawings;
const Kept = @import("element.zig").Kept;
const Image = @import("element.zig").Image;
const Handler = @import("handler.zig").Handler;
const Keys = @import("keys.zig").Keys;
const Limits = @import("limits.zig").Limits;
const ScrollRef = @import("scroll.zig").Ref;
const Scrolls = @import("scroll.zig").Scrolls;
const Texts = @import("texts.zig").Texts;
const Paint = @import("element.zig").Paint;
const Shadow = @import("element.zig").Shadow;
const assert = stdx.assert;

pub const none = layout.none;

/// A row is an element or two, so bigger blocks would be mostly empty.
pub const shapes_per_block = 8;

/// The part of an element that changes how it looks and nothing else.
pub const Look = struct {
    fill: scene.Color,
    hovered_fill: scene.Color,
    radius: f32,
    border_width: f32,
    border_color: scene.Color,
    shadow: Shadow,
    /// May be `none`.
    image: Image,
    tint: scene.Color,
    /// Of this element, and of the elements around it in the same view.
    opacity: f32,
    clips: bool,
    pointer: stdx.PointerShape,
    turn: f32,
    floats: bool,
    is_dismissed: bool,
    /// What it has inside starts away from its edges. Said here too because its style is far, and
    /// most of the texts of a window have no padding.
    is_padded: bool,
    marks: Marks,

    /// Together, so that a node stays in its budget.
    pub const Marks = packed struct(u8) {
        /// Without the mouse over it.
        is_box: bool,
        /// Its paint gives another color to what is inside while the mouse is over it.
        has_hovered_color: bool = false,
        /// Its paint gives it another fill while it is pressed, or another border under the mouse.
        has_lit_paint: bool = false,
        /// Its paint says that what is around it does not color it.
        keeps_color: bool = false,
        is_group: bool = false,
        follows_group: bool = false,
        /// More than the one of the element.
        has_shadows: bool = false,
        has_pattern: bool = false,

        fn from(element: *const Kept) Marks {
            const paint = element.paint orelse return .{ .is_box = has_box(element) };
            return .{
                .is_box = has_box(element),
                .has_hovered_color = paint.hovered_color.alpha > 0,
                .has_lit_paint = paint.pressed_fill.alpha > 0 or paint.hovered_border.alpha > 0 or
                    paint.is_group,
                .keeps_color = paint.keeps_color,
                .is_group = paint.is_group,
                .follows_group = paint.follows_group,
                .has_pattern = if (paint.pattern) |pattern| pattern.color().alpha > 0 else false,
                .has_shadows = for (&paint.shadows) |*shadow| {
                    if (shadow.is_seen()) break true;
                } else false,
            };
        }
    };

    pub fn from(element: *const Kept) Look {
        var look: Look = undefined;
        look.write(element);
        return look;
    }

    /// In its place in the tree. A copy of it costs as much as making it.
    pub fn write(look: *Look, element: *const Kept) void {
        look.* = .{
            .fill = element.fill,
            .hovered_fill = element.hovered_fill,
            .radius = element.radius,
            .border_width = element.border_width,
            .border_color = element.border_color,
            // Two that nobody sees are the same look.
            .shadow = if (element.shadow.is_seen()) element.shadow else .none,
            .image = element.image,
            .tint = element.tint,
            .opacity = element.opacity,
            .clips = element.clips or element.scroll != null,
            .pointer = element.pointer,
            .turn = element.turn,
            .floats = element.floats and element.view != null,
            .is_dismissed = element.is_dismissed,
            .is_padded = !std.meta.eql(element.style.padding, .{}),
            .marks = .from(element),
        };
    }

    pub fn paints_box(look: Look) bool {
        return look.marks.is_box or look.fill.alpha > 0;
    }

    fn has_box(element: *const Kept) bool {
        if (element.fill.alpha > 0) return true;
        var width = element.border_width;
        if (element.paint) |paint| {
            if (paint.gradient) |gradient| if (gradient.to.alpha > 0) return true;
            if (paint.sides) |sides| {
                width = @max(sides.left, sides.top, sides.right, sides.bottom);
            }
        }
        return width > 0 and element.border_color.alpha > 0;
    }

    /// Whether a click stops here even if nobody answers it.
    pub fn needs_area(look: Look) bool {
        return look.paints_box() or look.hears_mouse();
    }

    /// It changes under the mouse, or says the shape of the pointer over it.
    pub fn hears_mouse(look: Look) bool {
        return look.is_lit() or look.pointer != .default;
    }

    /// It has another fill under the mouse, pressed or not, or gives another color to what is
    /// inside.
    pub fn is_lit(look: Look) bool {
        const marks = look.marks;
        return look.hovered_fill.alpha > 0 or marks.has_hovered_color or marks.has_lit_paint;
    }

    pub const Use = struct {
        has_handler: bool,
        has_view: bool,
        has_text: bool,
        has_keys: bool,
        has_drawing: bool = false,
    };

    /// What only groups others, without being seen or used, takes no shape.
    pub fn needs_shape(look: Look, use: Use) bool {
        // The most common first, and one after another: each node is asked in each frame that lays
        // them out again. Joined in one value, the compiler packs them in a vector and waits for
        // it, which took a fifth of a frame with thousands of elements.
        if (use.has_text or use.has_handler or use.has_view or use.has_keys) return true;
        if (look.paints_box()) return true;
        if (look.clips or use.has_drawing) return true;
        if (look.hears_mouse()) return true;
        if (look.marks.has_shadows or look.marks.has_pattern) return true;
        if (look.shadow.is_seen()) return true;
        return look.image != .none;
    }
};

pub const Node = struct {
    parent: u32,
    first_child: u32 = none,
    next_sibling: u32 = none,
    /// The view that describes it.
    owner: u32,
    /// The view shown inside it, or `none`. Its only child is then the first node of that view.
    mounted: u32 = none,
    key: u64,
    /// The last frame in preparation that found it again in a description.
    kept: u64 = 0,
    /// The frame in preparation that created it. After it is gone, later than any frame.
    made: u64 = std.math.maxInt(u64),
    style: layout.PackedStyle,
    look: Look,
    on_click: ?Handler,
    /// Its place among the texts, or `none`.
    text: u32 = none,
    /// Its place among those that say something about keys, or `none`.
    keys: u32 = none,
    /// Its place among those that scroll, or `none`.
    scroll: u32 = none,
    /// In `Few.paints`, or `none`.
    paint: u32 = none,
    /// In `Few.grids`, or `none`.
    grid: u32 = none,
    /// In `Tree.drawings`, or `none`.
    drawing: u32 = none,
};

/// What an element says about keys, and where it is in the last list of stops.
pub const Keyed = struct {
    keys: Keys,
    /// The closest node around it, in the same view, that also says something, or `none`.
    outer: u32 = none,
    index: u32 = 0,
};

/// Where something goes, in the coordinates of its view. How it looks stays in the node. The
/// origin of a view is the corner of the element that shows it, so moving a view changes nothing
/// here.
pub const Shape = struct {
    bounds: layout.Rect = .{},
    node: u32 = none,
    /// The node of the same view that answers a click here, or `none`.
    handler: u32 = none,
    /// The closest node of the same view that says something about keys, this one too, or `none`.
    keyed: u32 = none,
    /// The closest one of the same view that changes under the mouse, this one too, or `none`.
    hovered: u32 = none,
    /// The first shape of the view that is not inside this one.
    end: u32 = 0,
};

pub const Point = struct { x: f32 = 0, y: f32 = 0 };

/// Walks the shapes of one view in paint order.
pub const Cursor = struct {
    block: u32 = none,
    index: u32 = 0,

    pub fn shape(cursor: Cursor, tree: *const Tree) *Shape {
        return &tree.shapes[cursor.place()];
    }

    pub fn place(cursor: Cursor) u32 {
        assert(cursor.block != none);
        return cursor.block * shapes_per_block + cursor.index % shapes_per_block;
    }

    pub fn advance(cursor: *Cursor, tree: *const Tree) void {
        cursor.index += 1;
        if (cursor.index % shapes_per_block == 0) cursor.block = tree.block_next[cursor.block];
    }

    /// Which shape of the view is the first one of the next block, or how many there are.
    pub fn block_end(cursor: Cursor, shape_count: u32) u32 {
        return @min((cursor.index / shapes_per_block + 1) * shapes_per_block, shape_count);
    }

    /// To the first shape of the next block, or to the end.
    pub fn skip_block(cursor: *Cursor, tree: *const Tree, shape_count: u32) void {
        assert(cursor.index < shape_count);
        cursor.index = cursor.block_end(shape_count);
        cursor.block = tree.block_next[cursor.block];
    }
};

/// How many places something moved in the list of shapes and in the one of areas.
pub const Shift = struct {
    shapes: i32 = 0,
    areas: i32 = 0,

    pub fn joined(one: Shift, other: Shift) Shift {
        return .{ .shapes = one.shapes + other.shapes, .areas = one.areas + other.areas };
    }

    pub fn back(shift: Shift) Shift {
        return .{ .shapes = -shift.shapes, .areas = -shift.areas };
    }
};

/// What painting a view needs to know about what is around it, as of the last time it was painted.
/// With it, one view can be painted again alone.
pub const Place = struct {
    origin: Point = .{},
    clip: scene.Clip = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    clip_depth: u32 = 0,
    /// The node around the view that answers the clicks that nobody inside answers.
    handler: u32 = none,
    /// What it answered them with.
    answer: ?Handler = null,
    /// The closest one around the view that says something about keys.
    keyed: u32 = none,
    /// Where the tree has what that one says of keys.
    keyed_slot: u32 = none,
    /// The closest one around the view that changes under the mouse.
    hovered: u32 = none,
    /// The closest thing around the view that scrolls.
    scroll: ScrollRef = .nobody,
    /// Where the view around it goes on.
    back: Cursor = .{},
    primitive_first: u32 = 0,
    primitive_count: u32 = 0,
    area_first: u32 = 0,
    area_count: u32 = 0,
    /// The last time that the whole window was put together and somebody came by here. The rest of
    /// the place is from then. Zero when it was not there yet.
    whole: u64 = 0,
    /// The one when the views inside of it were painted, which is an earlier one if everything
    /// was taken as it was. They have it in `whole`.
    since: u64 = 0,
    /// While the window is put together: what `since` was in the frame before. Zero when this view
    /// was not in it.
    since_last: u64 = 0,
    /// How far everything inside moved in the lists since it was painted, with the view and not
    /// inside of it. What is inside says in `primitive_first` and `area_first` where it was then.
    shift: Shift = .{},
    /// While the window is put together: how far what is inside had moved in the frame before, with
    /// this view and with the ones around it.
    shift_last: Shift = .{},
    /// Somebody only counted since then, and the place is another one. What was painted is still in
    /// the one before.
    is_counted: bool = false,
    /// Something inside of it floats, so it is painted after everything else, and the shapes of
    /// this view are not all that it shows.
    holds_float: bool = false,

    /// Whether what is painted from here is the same as from there, shape by shape, as long as
    /// nothing inside changed. Where its shapes and its areas start in their lists does not matter
    /// (`shift`), nor where its stops do: an area says who hears the keys, and not where it is.
    pub fn is_like(place: *const Place, other: *const Place) bool {
        const around = .{ "handler", "answer", "keyed", "keyed_slot", "hovered", "scroll" };
        inline for (.{ "origin", "clip", "clip_depth" } ++ around) |name| {
            if (!std.meta.eql(@field(place, name), @field(other, name))) return false;
        }
        return true;
    }
};

/// Where the stops of a view are in the list of the frame, with those of the views inside it, and
/// what they take from what is around it.
pub const StopPlace = struct {
    /// Somebody has looked for them since the view is shown.
    is_known: bool = false,
    /// Something inside of it floats, and its stops are after all the others.
    holds_float: bool = false,
    first: u32 = 0,
    count: u32 = 0,
    /// As in `Place`.
    keyed: u32 = none,
    keyed_index: u32 = none,
    handler: u32 = none,
    answer: ?Handler = null,
    /// Where the view around it goes on.
    back: Cursor = .{},

    /// Whether the stops of a view where nothing changed are the same ones from both places.
    pub fn is_like(place: *const StopPlace, other: *const StopPlace) bool {
        if (place.first != other.first or place.keyed_index != other.keyed_index) return false;
        return place.is_like_from(other);
    }

    /// The same, but the list may be another one, where they and what is around them moved.
    pub fn is_like_from(place: *const StopPlace, other: *const StopPlace) bool {
        if (!place.is_known or place.holds_float or place.keyed != other.keyed) return false;
        return place.handler == other.handler and std.meta.eql(place.answer, other.answer);
    }
};

pub const View = struct {
    handle: stdx.Handle,
    root: u32 = none,
    /// The node of another view that shows this one, or `none` for the view of the window.
    mount: u32 = none,
    /// The shape of that node in `Tree.shapes`.
    mount_shape: u32 = none,
    /// How many clips of the view around it are open there.
    mount_clips: u32 = 0,
    depth: u32,
    block_first: u32 = none,
    block_count: u32 = 0,
    shape_count: u32 = 0,
    is_marked: bool = false,
    /// An element that it measured is gone, and nobody has told it yet.
    lost_size: bool = false,
    /// How many of its own elements say something about keys.
    keyed_count: u32 = 0,
    stops: StopPlace = .{},
    /// How many views it shows.
    inner_count: u32 = 0,
    /// It scrolls or hears the keyboard, so it is not kept when nobody shows it (ADR 0031).
    is_tied: bool = false,
    /// Nobody shows it now. It may come back.
    is_kept: bool = false,
    /// The ones kept just before and just after. Only for a view that is in no other one.
    older: u32 = none,
    newer: u32 = none,
    /// The last frame in preparation that forgets it.
    closing: u64 = 0,
    /// The last one that no longer shows it, and that may keep it.
    leaving: u64 = 0,
    /// As `leaving`, but only for the outermost one of those that leave together.
    leaves: u64 = 0,
    /// The last one that shows it again.
    returning: u64 = 0,
    /// The last frame that had to look at its shapes again.
    repainted: u64 = 0,
    /// The last whole one that had something new in it or inside of it.
    touched: u64 = 0,
    /// With all the views inside it. It is never less than what they paint, and it may be more.
    reach: Reach = .nowhere,
    /// The last frame in which it reached further than those around it had noted. Whoever passed
    /// over it until then may have to look now.
    grown: u64 = 0,
    place: Place = .{},
};

/// How far up and down a view or a block of its shapes paints, from the corner of the view. It may
/// be more than its box: a shadow and the letters of a low line leave it.
pub const Reach = struct {
    top: f32,
    bottom: f32,
    /// The most clips that are open at the same time, from the view inwards. Too many are refused
    /// also where nobody sees them.
    clips: u32 = 0,

    const far = std.math.floatMax(f32);
    pub const nowhere: Reach = .{ .top = far, .bottom = -far };
    /// Of what has to be painted also where nobody sees it.
    pub const everywhere: Reach = .{ .top = -far, .bottom = far };

    pub fn add(reach: *Reach, top: f32, bottom: f32) void {
        reach.top = @min(reach.top, top);
        reach.bottom = @max(reach.bottom, bottom);
    }

    pub fn include(reach: *Reach, other: Reach) void {
        reach.add(other.top, other.bottom);
        reach.clips = @max(reach.clips, other.clips);
    }

    /// The same seen from a corner that is `distance` further up.
    pub fn moved(reach: Reach, distance: f32) Reach {
        var result = reach;
        result.top += distance;
        result.bottom += distance;
        return result;
    }

    /// The same with more clips around it.
    pub fn within(reach: Reach, clips: u32) Reach {
        var result = reach;
        result.clips += clips;
        return result;
    }

    pub fn holds(reach: Reach, other: Reach) bool {
        if (reach.clips < other.clips) return false;
        return reach.top <= other.top and reach.bottom >= other.bottom;
    }

    /// Whether whoever paints may pass over it. `clips` are open where the view starts.
    pub fn is_unseen(reach: Reach, origin: f32, clip: scene.Clip, clips: u32) bool {
        return clips + reach.clips <= scene.clip_depth_max and reach.is_outside(origin, clip);
    }

    /// False when there is any doubt. A far corner leaves fewer digits for the rest.
    fn is_outside(reach: Reach, origin: f32, clip: scene.Clip) bool {
        const doubt = 1 + @abs(origin) * 1e-6;
        return origin + reach.bottom + doubt < clip.top or
            origin + reach.top - doubt > clip.bottom;
    }
};

/// Which places of a pool are taken.
pub const Slots = struct {
    links: []u32,
    free: stdx.FreeList(u32, null) = .{},

    pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!Slots {
        assert(capacity > 0);
        assert(capacity < none);
        return .{ .links = try stdx.reserve(allocator, u32, capacity) };
    }

    pub fn deinit(slots: *Slots, allocator: std.mem.Allocator) void {
        stdx.release(allocator, slots.links);
        slots.* = undefined;
    }

    /// Whoever calls has counted before that there is room.
    pub fn acquire(slots: *Slots) u32 {
        return slots.free.take(slots.links);
    }

    pub fn release(slots: *Slots, slot: u32) void {
        slots.free.give_back(slots.links, slot);
    }

    pub fn used(slots: *const Slots) u32 {
        return slots.free.used;
    }
};

pub fn Pooled(comptime T: type) type {
    return struct {
        const Self = @This();

        items: []T,
        slots: Slots,

        pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!Self {
            const items = try stdx.reserve(allocator, T, capacity);
            errdefer stdx.release(allocator, items);
            return .{ .items = items, .slots = try .init(allocator, capacity) };
        }

        pub fn deinit(pooled: *Self, allocator: std.mem.Allocator) void {
            stdx.release(allocator, pooled.items);
            pooled.slots.deinit(allocator);
            pooled.* = undefined;
        }
    };
}

/// What only a few elements have. Each field has the name of its limit, and of what it takes in
/// `Usage`. One more is a field here, and its answer in the functions below: the rest of the tree
/// goes over all of them.
pub const Few = struct {
    keys: Pooled(Keyed),
    paints: Pooled(Paint),
    grids: Pooled(layout.Grid),

    pub const Kind = std.meta.FieldEnum(Few);
    pub const kinds = std.enums.values(Kind);

    /// The field of a node with its place, or `none`.
    pub fn field_of(kind: Kind) std.meta.FieldEnum(Node) {
        return switch (kind) {
            .keys => .keys,
            .paints => .paint,
            .grids => .grid,
        };
    }

    /// Whether an element has one, as it is described.
    pub fn is_in(kind: Kind, item: *const DescribedElement) bool {
        return switch (kind) {
            .keys => item.element.keys != null,
            .paints => item.element.paint != null,
            .grids => item.kind.name == .grid,
        };
    }

    pub fn used(few: *const Few, comptime kind: Kind) u32 {
        return @field(few, @tagName(kind)).slots.used();
    }

    pub fn release(few: *Few, comptime kind: Kind, slot: u32) void {
        @field(few, @tagName(kind)).slots.release(slot);
    }

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Few {
        var few: Few = undefined;
        var done: u32 = 0;
        errdefer inline for (kinds, 0..) |kind, index| {
            if (index < done) @field(few, @tagName(kind)).deinit(allocator);
        };
        inline for (kinds) |kind| {
            const name = @tagName(kind);
            @field(few, name) = try .init(allocator, @field(limits, name));
            done += 1;
        }
        return few;
    }

    pub fn deinit(few: *Few, allocator: std.mem.Allocator) void {
        inline for (kinds) |kind| @field(few, @tagName(kind)).deinit(allocator);
        few.* = undefined;
    }
};

pub const Tree = struct {
    const Nodes = std.MultiArrayList(Node);

    nodes: Nodes.Slice,
    node_slots: Slots,
    views: []View,
    view_slots: Slots,
    /// The view of each handle, by the index of the handle.
    view_of_entity: []u32,
    /// Views that somebody marked and no frame has described yet.
    marked: []u32,
    marked_count: u32 = 0,
    shapes: []Shape,
    block_next: []u32,
    /// Of the shapes that each block holds.
    block_reach: []Reach,
    /// In each block, which shape of its view is the outermost one that clips, starts there and
    /// goes on in another block. Or `none`.
    block_open: []u32,
    block_slots: Slots,
    texts: Texts,
    few: Few,
    drawings: Drawings,
    scrolls: Scrolls,
    /// The node under the mouse, or the closest one around it that changes. Or `none`.
    hovered: u32 = none,
    /// The one that was there when the left button went down, or the closest one around it that
    /// is left. `none` while nobody holds it.
    pressed: u32 = none,
    /// The view of the window, or `none` before the first frame.
    root: u32 = none,
    /// The views that nobody shows, in the order in which they were left out (ADR 0031).
    kept_oldest: u32 = none,
    kept_newest: u32 = none,

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Tree {
        const nodes = try reserve_nodes(allocator, limits.nodes);
        errdefer stdx.release(allocator, nodes_memory(nodes));
        var node_slots: Slots = try .init(allocator, limits.nodes);
        errdefer node_slots.deinit(allocator);
        const views = try stdx.reserve(allocator, View, limits.views);
        errdefer stdx.release(allocator, views);
        var view_slots: Slots = try .init(allocator, limits.views);
        errdefer view_slots.deinit(allocator);
        const view_of_entity = try stdx.reserve(allocator, u32, limits.entities);
        errdefer stdx.release(allocator, view_of_entity);
        const marked = try stdx.reserve(allocator, u32, limits.views);
        errdefer stdx.release(allocator, marked);
        const shapes = try stdx.reserve(allocator, Shape, limits.blocks * shapes_per_block);
        errdefer stdx.release(allocator, shapes);
        const block_next = try stdx.reserve(allocator, u32, limits.blocks);
        errdefer stdx.release(allocator, block_next);
        const block_reach = try stdx.reserve(allocator, Reach, limits.blocks);
        errdefer stdx.release(allocator, block_reach);
        const block_open = try stdx.reserve(allocator, u32, limits.blocks);
        errdefer stdx.release(allocator, block_open);
        var block_slots: Slots = try .init(allocator, limits.blocks);
        errdefer block_slots.deinit(allocator);
        var texts: Texts = try .init(allocator, limits);
        errdefer texts.deinit(allocator);
        var few: Few = try .init(allocator, limits);
        errdefer few.deinit(allocator);
        var drawings: Drawings = try .init(allocator, limits.drawings, limits.drawing_words);
        errdefer drawings.deinit(allocator);
        const scrolls: Scrolls = try .init(allocator, limits.scrolls);
        @memset(view_of_entity, none);
        return .{
            .nodes = nodes,
            .node_slots = node_slots,
            .views = views,
            .view_slots = view_slots,
            .view_of_entity = view_of_entity,
            .marked = marked,
            .shapes = shapes,
            .block_next = block_next,
            .block_reach = block_reach,
            .block_open = block_open,
            .block_slots = block_slots,
            .texts = texts,
            .few = few,
            .drawings = drawings,
            .scrolls = scrolls,
        };
    }

    /// What the list would reserve by itself, which writes a mark in all of it (ADR 0147).
    fn reserve_nodes(allocator: std.mem.Allocator, count: u32) error{OutOfMemory}!Nodes.Slice {
        const size = Nodes.capacityInBytes(count);
        const bytes = try stdx.reserve_aligned(allocator, u8, .of(Node), size);
        const nodes: Nodes = .{ .bytes = bytes.ptr, .len = count, .capacity = count };
        return nodes.slice();
    }

    fn nodes_memory(nodes: Nodes.Slice) []align(@alignOf(Node)) u8 {
        const bytes = nodes.toMultiArrayList().bytes;
        return @alignCast(bytes[0..Nodes.capacityInBytes(nodes.capacity)]);
    }

    pub fn deinit(tree: *Tree, allocator: std.mem.Allocator) void {
        stdx.release(allocator, nodes_memory(tree.nodes));
        tree.node_slots.deinit(allocator);
        stdx.release(allocator, tree.views);
        tree.view_slots.deinit(allocator);
        stdx.release(allocator, tree.view_of_entity);
        stdx.release(allocator, tree.marked);
        stdx.release(allocator, tree.shapes);
        stdx.release(allocator, tree.block_next);
        stdx.release(allocator, tree.block_reach);
        stdx.release(allocator, tree.block_open);
        tree.block_slots.deinit(allocator);
        tree.texts.deinit(allocator);
        tree.few.deinit(allocator);
        tree.drawings.deinit(allocator);
        tree.scrolls.deinit(allocator);
        tree.* = undefined;
    }

    /// Of a node that says something about keys.
    pub fn keyed_of(tree: *const Tree, node: u32) *Keyed {
        return &tree.few.keys.items[tree.nodes.items(.keys)[node]];
    }

    /// Whether the view that this node shows goes over all the rest, and not in its place. Then
    /// nothing around it cuts it nor scrolls it.
    pub fn floats(tree: *const Tree, node: u32) bool {
        const nodes = tree.nodes;
        if (nodes.items(.mounted)[node] == none or !nodes.items(.look)[node].floats) return false;
        // Keys are not part of how it looks, so they are asked here.
        return nodes.items(.keys)[node] == none;
    }

    /// The closest node around this one that scrolls it, or `none`.
    pub fn scrolled_by(tree: *const Tree, node: u32) u32 {
        var at = node;
        while (!tree.floats(at)) {
            at = tree.nodes.items(.parent)[at];
            if (at == none or tree.nodes.items(.scroll)[at] != none) return at;
        }
        return none;
    }

    /// Whether the mouse is over this node or over what is inside it, or over its group when it
    /// follows one.
    pub fn is_hovered(tree: *const Tree, node: u32) bool {
        return tree.is_inside(tree.hovered, tree.followed(node));
    }

    /// Whether the button went down there, and is still over it.
    pub fn is_pressed(tree: *const Tree, node: u32) bool {
        return tree.is_inside(tree.pressed, tree.followed(node)) and tree.is_hovered(node);
    }

    /// The one whose mouse this node goes with: itself, or the closest group around it in its view.
    fn followed(tree: *const Tree, node: u32) u32 {
        const nodes = tree.nodes;
        if (!nodes.items(.look)[node].marks.follows_group) return node;
        const owner = nodes.items(.owner)[node];
        var at = nodes.items(.parent)[node];
        while (at != none) : (at = nodes.items(.parent)[at]) {
            if (nodes.items(.owner)[at] != owner) break;
            if (nodes.items(.look)[at].marks.is_group) return at;
        }
        return node;
    }

    /// The color that the mouse gives to the text and the image of this node: from the closest one
    /// in its view that says one and has the mouse over it.
    pub fn hovered_color(tree: *const Tree, node: u32) ?scene.Color {
        if (tree.hovered == none) return null;
        const nodes = tree.nodes;
        const owner = nodes.items(.owner)[node];
        var at = node;
        while (at != none and nodes.items(.owner)[at] == owner) : (at = nodes.items(.parent)[at]) {
            const look = nodes.items(.look)[at];
            if (look.marks.has_hovered_color and tree.is_hovered(at)) {
                return tree.few.paints.items[nodes.items(.paint)[at]].hovered_color;
            }
            if (look.marks.keeps_color) return null;
        }
        return null;
    }

    /// Whether it is this one or something inside of it.
    pub fn is_within(tree: *const Tree, node: u32, outer: u32) bool {
        var at = node;
        while (at != none) : (at = tree.nodes.items(.parent)[at]) if (at == outer) return true;
        return false;
    }

    /// The innermost one that looks different because the mouse is over this node, or `none`. The
    /// ones around it are then always the same.
    pub fn find_lit(tree: *const Tree, node: u32) u32 {
        var at = node;
        while (at != none) : (at = tree.nodes.items(.parent)[at]) {
            if (tree.nodes.items(.look)[at].is_lit()) return at;
        }
        return none;
    }

    /// What the layout engine reads.
    pub fn links(tree: *const Tree) layout.Tree {
        return .{
            .parent = tree.nodes.items(.parent),
            .first_child = tree.nodes.items(.first_child),
            .next_sibling = tree.nodes.items(.next_sibling),
            .style = tree.nodes.items(.style),
            .grids = .{ .slots = tree.nodes.items(.grid), .all = tree.few.grids.items },
            .leaves = .{
                .context = tree,
                .widths = &text_widths,
                .height = &text_height,
                .baseline = &text_baseline,
            },
        };
    }

    fn text_widths(context: *const anyopaque, node: u32) ?layout.Range {
        const tree: *const Tree = @ptrCast(@alignCast(context));
        const slot = tree.nodes.items(.text)[node];
        return if (slot == none) null else tree.texts.widths(slot);
    }

    fn text_height(context: *const anyopaque, node: u32, width: f32) ?f32 {
        const tree: *const Tree = @ptrCast(@alignCast(context));
        const slot = tree.nodes.items(.text)[node];
        return if (slot == none) null else tree.texts.height(slot, width);
    }

    fn text_baseline(context: *const anyopaque, node: u32, width: f32) ?f32 {
        const tree: *const Tree = @ptrCast(@alignCast(context));
        const slot = tree.nodes.items(.text)[node];
        return if (slot == none) null else tree.texts.first_baseline(slot, width);
    }

    /// Null when the view is not open, which is normal: not everything that changes is on screen.
    pub fn find(tree: *const Tree, handle: stdx.Handle) ?u32 {
        assert(handle.index < tree.view_of_entity.len);
        const slot = tree.view_of_entity[handle.index];
        if (slot == none) return null;
        return if (std.meta.eql(tree.views[slot].handle, handle)) slot else null;
    }

    /// As `find`, but a view that is only kept is nowhere.
    pub fn find_shown(tree: *const Tree, handle: stdx.Handle) ?u32 {
        const slot = tree.find(handle) orelse return null;
        return if (tree.views[slot].is_kept) null else slot;
    }

    /// The content of the view changed. False when nobody shows it.
    pub fn mark(tree: *Tree, handle: stdx.Handle) bool {
        const slot = tree.find(handle) orelse return false;
        const view = &tree.views[slot];
        // It is asked when it comes back.
        if (view.is_kept) {
            view.is_marked = true;
            return false;
        }
        if (view.is_marked) return true;
        view.is_marked = true;
        tree.marked[tree.marked_count] = slot;
        tree.marked_count += 1;
        return true;
    }

    /// Shows a view inside `mount`, or in the window when it is `none`.
    pub fn open_view(tree: *Tree, handle: stdx.Handle, mount: u32) u32 {
        if (tree.find(handle) != null) @panic("a view is shown in two places");
        const slot = tree.view_slots.acquire();
        var depth: u32 = 1;
        if (mount == none) {
            assert(tree.root == none);
            tree.root = slot;
        } else {
            assert(tree.nodes.items(.mounted)[mount] == none);
            tree.nodes.items(.mounted)[mount] = slot;
            depth += tree.views[tree.nodes.items(.owner)[mount]].depth;
        }
        tree.views[slot] = .{ .handle = handle, .mount = mount, .depth = depth };
        tree.view_of_entity[handle.index] = slot;
        return slot;
    }

    /// Frees the node, everything below it, and the views shown there. It does not touch the links
    /// that lead to it: the caller writes all the children of that parent again.
    pub fn release_subtree(tree: *Tree, root: u32) void {
        var walk: Walk = .{ .tree = tree, .root = root };
        while (walk.next()) |node| {
            const mounted = tree.nodes.items(.mounted)[node];
            if (mounted != none) tree.close_view(mounted);
            const text = tree.nodes.items(.text)[node];
            if (text != none) tree.texts.release(text);
            // One that closes too forgets it when its slot is taken.
            if (tree.measures_size(node)) {
                tree.views[tree.nodes.items(.owner)[node]].lost_size = true;
            }
            inline for (Few.kinds) |kind| {
                const place = tree.nodes.items(comptime Few.field_of(kind))[node];
                if (place != none) tree.few.release(kind, place);
            }
            const scroll = tree.nodes.items(.scroll)[node];
            if (scroll != none) tree.scrolls.release(scroll);
            const drawing = tree.nodes.items(.drawing)[node];
            if (drawing != none) tree.drawings.release(drawing);
            // The walk still reads the links. They stay until somebody takes the slot.
            tree.nodes.items(.made)[node] = std.math.maxInt(u64);
            // What is around it is still under the mouse.
            if (tree.hovered == node) tree.hovered = tree.nodes.items(.parent)[root];
            if (tree.pressed == node) tree.pressed = tree.nodes.items(.parent)[root];
            tree.node_slots.release(node);
        }
    }

    /// Whether its view asked to be described again when this element has another size.
    pub fn measures_size(tree: *const Tree, node: u32) bool {
        const keyed = tree.nodes.items(.keys)[node];
        return keyed != none and tree.few.keys.items[keyed].keys.measures_size;
    }

    pub fn close_view(tree: *Tree, slot: u32) void {
        const view = &tree.views[slot];
        tree.resize_shapes(view, 0);
        // A newer entity may have taken the index of this one.
        const known = &tree.view_of_entity[view.handle.index];
        if (known.* == slot) known.* = none;
        if (tree.root == slot) tree.root = none;
        view.mount = none;
        tree.view_slots.release(slot);
    }

    /// Takes a view out of the one that showed it. It keeps all that it has.
    pub fn detach(tree: *Tree, slot: u32) void {
        const view = &tree.views[slot];
        const mount = view.mount;
        assert(mount != none);
        // The one around it, which is kept, may be the one that leaves it out.
        if (view.is_kept) tree.set_kept(slot, false);
        // What is around it is still under the mouse.
        if (tree.is_inside(tree.hovered, view.root)) tree.hovered = mount;
        if (tree.is_inside(tree.pressed, view.root)) tree.pressed = mount;
        tree.nodes.items(.mounted)[mount] = none;
        tree.nodes.items(.first_child)[mount] = none;
        tree.nodes.items(.parent)[view.root] = none;
        view.mount = none;
    }

    /// Whether the first one, which may be `none`, is this node or is inside it.
    pub fn is_inside(tree: *const Tree, inner: u32, root: u32) bool {
        var at = inner;
        while (at != none) : (at = tree.nodes.items(.parent)[at]) {
            if (at == root) return true;
        }
        return false;
    }

    /// Shows in `mount` a view that was taken out of another place.
    pub fn attach(tree: *Tree, slot: u32, mount: u32) void {
        const view = &tree.views[slot];
        assert(view.mount == none);
        assert(tree.nodes.items(.mounted)[mount] == none);
        assert(view.depth == tree.views[tree.nodes.items(.owner)[mount]].depth + 1);
        if (view.is_kept) {
            tree.unlink_kept(slot);
            tree.set_kept(slot, false);
        }
        tree.nodes.items(.mounted)[mount] = slot;
        tree.nodes.items(.first_child)[mount] = view.root;
        tree.nodes.items(.parent)[view.root] = mount;
        // What is left of its place is of where it was.
        view.place.whole = 0;
        view.mount = mount;
    }

    /// As the last one that has to go when there is no room.
    pub fn keep_view(tree: *Tree, slot: u32) void {
        const view = &tree.views[slot];
        assert(view.mount == none);
        assert(slot != tree.root);
        tree.set_kept(slot, true);
        view.older = tree.kept_newest;
        view.newer = none;
        if (tree.kept_newest == none) {
            tree.kept_oldest = slot;
        } else tree.views[tree.kept_newest].newer = slot;
        tree.kept_newest = slot;
    }

    fn set_kept(tree: *Tree, slot: u32, is_kept: bool) void {
        var inside = tree.views_inside(slot);
        while (inside.next()) |each| tree.views[each].is_kept = is_kept;
    }

    /// Frees a view that was kept, and the ones inside it.
    pub fn forget_kept(tree: *Tree, slot: u32) void {
        assert(tree.views[slot].is_kept);
        assert(tree.views[slot].mount == none);
        tree.unlink_kept(slot);
        tree.release_subtree(tree.views[slot].root);
        tree.close_view(slot);
    }

    fn unlink_kept(tree: *Tree, slot: u32) void {
        const view = &tree.views[slot];
        const before = if (view.older == none) &tree.kept_oldest else &tree.views[view.older].newer;
        const after = if (view.newer == none) &tree.kept_newest else &tree.views[view.newer].older;
        assert(before.* == slot);
        assert(after.* == slot);
        before.* = view.newer;
        after.* = view.older;
        view.older = none;
        view.newer = none;
    }

    /// The view and all that are inside it, the outer ones first.
    pub fn views_inside(tree: *const Tree, slot: u32) ViewWalk {
        return .{ .nodes = .{ .tree = tree, .root = tree.views[slot].root }, .first = slot };
    }

    pub fn resize_shapes(tree: *Tree, view: *View, shape_count: u32) void {
        const target = blocks_for(shape_count);
        while (view.block_count > target) : (view.block_count -= 1) {
            const block = view.block_first;
            view.block_first = tree.block_next[block];
            tree.block_slots.release(block);
        }
        while (view.block_count < target) : (view.block_count += 1) {
            const fresh = tree.block_slots.free.fresh;
            const block = tree.block_slots.acquire();
            // Painting compares with what was there, so it has to be something.
            const shapes = tree.shapes[block * shapes_per_block ..][0..shapes_per_block];
            if (block == fresh) @memset(shapes, .{});
            tree.block_next[block] = view.block_first;
            view.block_first = block;
        }
        view.shape_count = shape_count;
    }

    pub fn first_shape(tree: *const Tree, slot: u32) Cursor {
        return .{ .block = tree.views[slot].block_first };
    }
};

pub fn blocks_for(shape_count: u32) u32 {
    return (shape_count + shapes_per_block - 1) / shapes_per_block;
}

/// Visits a node and everything below it, the parent always first, also into other views.
pub const Walk = struct {
    tree: *const Tree,
    root: u32,
    at: u32 = none,
    /// Set by who walks: what is below the last node is left out.
    skips: bool = false,

    pub fn next(walk: *Walk) ?u32 {
        if (walk.at == none) {
            walk.at = walk.root;
            return walk.at;
        }
        const nodes = walk.tree.nodes;
        const child = nodes.items(.first_child)[walk.at];
        if (child != none and !walk.skips) {
            walk.at = child;
            return child;
        }
        walk.skips = false;
        while (walk.at != walk.root) {
            const sibling = nodes.items(.next_sibling)[walk.at];
            if (sibling != none) {
                walk.at = sibling;
                return sibling;
            }
            walk.at = nodes.items(.parent)[walk.at];
        }
        return null;
    }
};

/// Looks at the nodes only of the views that show others.
pub const ViewWalk = struct {
    nodes: Walk,
    first: u32,
    has_started: bool = false,

    pub fn next(walk: *ViewWalk) ?u32 {
        const tree = walk.nodes.tree;
        if (!walk.has_started) {
            walk.has_started = true;
            return walk.first;
        }
        if (tree.views[walk.first].inner_count == 0) return null;
        while (walk.nodes.next()) |node| {
            const mounted = tree.nodes.items(.mounted)[node];
            if (mounted == none) continue;
            walk.nodes.skips = tree.views[mounted].inner_count == 0;
            return mounted;
        }
        return null;
    }
};

test "tree: every failed allocation of init is reported and leaks nothing" {
    const attempt = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var tree: Tree = try .init(allocator, .{ .nodes = 4, .views = 2, .blocks = 2 });
            tree.deinit(allocator);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, attempt.run, .{});
}
