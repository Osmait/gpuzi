//! What a view says about its content. The description lives for one frame: the retained tree
//! compares it with what it had, and keeps only the differences.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const numbers = @import("numbers.zig");
const stdx = @import("stdx");
const Access = @import("access.zig").Access;
const Handler = @import("handler.zig").Handler;
const DrawingEntry = @import("drawings.zig").Drawing;
const ElementId = @import("keys.zig").ElementId;
const Keys = @import("keys.zig").Keys;
const Origin = stdx.Origin;
const Pool = @import("limits.zig").Pool;
const RowsChosen = @import("scroll.zig").Rows;
const Scroll = @import("scroll.zig").Scroll;
const Scrolls = @import("scroll.zig").Scrolls;
const ScrollEntry = @import("scroll.zig").Entry;
const Text = @import("texts.zig").Text;
const rows_for = @import("scroll.zig").rows_for;
const measured_zig = @import("measured.zig");
const assert = stdx.assert;

/// Deeper nesting than this inside one view is a mistake in the app.
pub const depth_max = 64;

pub const none = layout.none;

pub const Element = struct {
    /// The name of the element in its view. It tells it from its siblings when they move, and zero
    /// means that its position does. One with `keys` or a `scroll` is looked for by it in the
    /// whole view, so there no other element of the view may have the same, wherever it is.
    key: u64 = 0,
    style: layout.Style = .{},
    fill: scene.Color = .transparent,
    /// The fill while the mouse is over it, or over what is inside it. Transparent is no change.
    hovered_fill: scene.Color = .transparent,
    /// The shape of the pointer over it, and over what is inside it that does not say another.
    pointer: stdx.PointerShape = .default,
    radius: f32 = 0,
    border_width: f32 = 0,
    border_color: scene.Color = .transparent,
    shadow: Shadow = .none,
    /// What few elements have: a gradient, a radius for each corner, a border for each side,
    /// another color for its text under the mouse. It is copied, so it may be a temporary.
    paint: ?*const Paint = null,
    /// Fills its box inside the padding, over its fill and under its text. It is stretched to
    /// that box, unless `Paint.fit` says something else.
    image: Image = .none,
    /// Multiplies the colors of its image: white leaves them as they are, and makes a white mask,
    /// such as an icon, take this color.
    tint: scene.Color = untinted,
    /// From 0, unseen, to 1. It fades what this element paints and every element inside it in the
    /// same view; a view shown inside keeps its own (ADR 0039). It is still clicked.
    opacity: f32 = 1,
    /// Turns its box and its shadow around their center, in radians, clockwise. What is inside, its
    /// clip and where it is clicked stay upright.
    turn: f32 = 0,
    /// What leaves its box is not painted, and cannot be clicked.
    clips: bool = false,
    on_click: ?Handler = null,
    /// What it does with the keyboard. It is copied, so it may be a temporary.
    keys: ?*const Keys = null,
    /// What does not fit in it can be scrolled, up and down unless it says other axes. Then it also
    /// clips, needs a `key`, and what is inside does not shrink. It is copied too.
    scroll: ?*const Scroll = null,
    /// What it writes inside its padding. Then it has nothing else inside.
    text: ?Text = null,
    /// The content is another view, which is described and marked by itself.
    view: ?stdx.Handle = null,
    /// Its view is painted over everything else, gets the clicks first, and only the window cuts
    /// it. For menus and lists that open. It needs `view`, and shows only that view: an element
    /// with `keys` does not float, and its own fill, border and shadow are not painted. Its
    /// `on_click` is told of a press outside of every view that floats, which does nothing else,
    /// so that it closes. It usually has `position = .absolute`, so it takes no room.
    floats: bool = false,
    /// What it `floats` has to go, because what opened it cannot be used now: its `on_click` is
    /// told once, as of a press outside.
    is_dismissed: bool = false,
};

pub const untinted: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };

/// An image that the app loaded, such as with `Ui.load_image`. The core only passes it on.
pub const Image = enum(u32) {
    /// Without the flag of an optional, an element stays smaller.
    none = std.math.maxInt(u32),
    _,

    /// What `show_video` gives to this one (ADR 0130). An element shows it as any other image, with
    /// its corners, its fit and its pose, and without a tint.
    pub fn video(index: stdx.VideoIndex) Image {
        return @fromBackingInt(first_video - @as(u32, index));
    }

    /// Null for all the others.
    pub fn video_index(image: Image) ?stdx.VideoIndex {
        const number = @backingInt(image);
        if (number > first_video or number <= first_video - stdx.videos_max) return null;
        return @intCast(first_video - number);
    }

    /// The place of the view that `show_native_view` gives to this one (ADR 0131). It is over all
    /// that the window paints, without corners or a pose.
    pub fn native_view(index: stdx.NativeViewIndex) Image {
        return @fromBackingInt(first_native - @as(u32, index));
    }

    pub fn native_view_index(image: Image) ?stdx.NativeViewIndex {
        const number = @backingInt(image);
        if (number > first_native or number <= first_native - stdx.native_views_max) return null;
        return @intCast(first_native - number);
    }

    const first_video = std.math.maxInt(u32) - 1;
    const first_native = first_video - stdx.videos_max;
};

/// A transparent one is none, which keeps elements small: what nobody sees is not painted.
pub const Shadow = struct {
    x: f32 = 0,
    y: f32 = 0,
    blur: f32,
    color: scene.Color,

    pub const none: Shadow = .{ .blur = 0, .color = .transparent };

    pub fn is_seen(shadow: Shadow) bool {
        return shadow.color.alpha != 0;
    }
};

/// One of the `shadows` of a `Paint`. A transparent one is none.
pub const BoxShadow = struct {
    x: f32 = 0,
    y: f32 = 0,
    blur: f32 = 0,
    /// How much larger than the element it is, on each side. Of one inside, how much further in it
    /// comes. Less than zero is the other way.
    spread: f32 = 0,
    color: scene.Color,
    /// On the inside of the box, over its fill and within its border.
    is_inside: bool = false,

    pub const none: BoxShadow = .{ .color = .transparent };

    /// The first of them, up to `box_shadows_max`, for the field of a `Paint`.
    pub fn several(some: []const BoxShadow) [box_shadows_max]BoxShadow {
        var all: [box_shadows_max]BoxShadow = @splat(.none);
        const count = @min(some.len, all.len);
        @memcpy(all[0..count], some[0..count]);
        return all;
    }

    pub fn is_seen(shadow: BoxShadow) bool {
        return shadow.color.alpha != 0;
    }
};

pub const box_shadows_max = 3;

/// How an element is painted beyond one color, one radius and one border. Its shadow has the same
/// corners.
pub const Paint = struct {
    /// From the `fill` of the element. Under the mouse, `hovered_fill` takes the place of both.
    gradient: ?scene.Gradient = null,
    /// Over its fill or its gradient, within its border. It stays under the mouse.
    pattern: ?scene.Pattern = null,
    /// Instead of `radius`.
    corners: ?scene.Corners = null,
    /// Instead of `border_width`. All of them have the `border_color` of the element, and none
    /// takes room: the padding does.
    sides: ?scene.Sides = null,
    /// The color that its text and its image take while the mouse is over it, and also what is
    /// inside it in the same view, unless something closer says another. A part of a text with a
    /// color of its own keeps it, and so does an image without a `tint` that says none of these,
    /// such as a photo.
    hovered_color: scene.Color = .transparent,
    /// Its text and its image, and what is inside it, do not take the `hovered_color` of what is
    /// around it.
    keeps_color: bool = false,
    /// The fill while the left button that went down on it is held, and the mouse is over it. It
    /// takes the place of `hovered_fill`. Transparent is no change.
    pressed_fill: scene.Color = .transparent,
    /// The color of the border while the mouse is over the element. Transparent is no change.
    hovered_border: scene.Color = .transparent,
    /// How much larger than the element its shadow is, on each side. Less than zero is smaller. A
    /// shadow without blur is then a ring around the element.
    shadow_spread: f32 = 0,
    /// Besides the `shadow` of the element. Each one goes over the ones before it.
    shadows: [box_shadows_max]BoxShadow = @splat(.none),
    /// What its image does when its box has another shape. The round corners are the ones of what
    /// is seen of it.
    fit: scene.ImageFit = .fill,
    /// How its image is drawn away from its place, for one that turns, grows or jumps. The box, its
    /// clicks and what is around it stay as they are, so nothing is laid out again.
    pose: scene.Pose = .still,
    /// What is inside it in the same view, and says `follows_group`, looks as if the mouse were
    /// over it while the mouse is anywhere over this one.
    is_group: bool = false,
    /// Its looks for the mouse, which are the `hovered_` ones and `pressed_fill`, go with the
    /// closest group around it, and not only with itself. For the icon of a row that lights up with
    /// the row.
    follows_group: bool = false,
    /// Its border is made of dashes, as around a place where something can be dropped.
    is_dashed: bool = false,
};

/// An `Element` as it waits for its frame: the same fields, with the style as the tree keeps it. A
/// style is almost half of an element, and packed it takes two thirds.
pub const Kept = kept: {
    const element = @typeInfo(Element).@"struct";
    var types: [element.field_names.len]type = undefined;
    for (element.field_names, element.field_types, &types) |name, Field, *Type| {
        Type.* = if (std.mem.eql(u8, name, "style")) layout.PackedStyle else Field;
    }
    break :kept @Struct(.auto, null, element.field_names, &types, &@splat(.{}));
};

/// What an element points to. The builder copies it, and writes where after `keep_in`.
fn is_copied(comptime field: []const u8) bool {
    const copied = [_][]const u8{ "text", "keys", "scroll", "paint" };
    return for (copied) |name| {
        if (std.mem.eql(u8, name, field)) break true;
    } else false;
}

/// Written in its place: it is too large to be made somewhere else and copied.
fn keep_in(kept: *Kept, element: *const Element, style: *const layout.Style) void {
    inline for (@typeInfo(Element).@"struct".field_names) |name| {
        if (comptime is_copied(name)) continue;
        const is_style = comptime std.mem.eql(u8, name, "style");
        @field(kept, name) = if (is_style) .from(style) else @field(element, name);
    }
    if (element.clips or element.scroll != null) kept.style = kept.style.cutting(true);
}

pub const Described = struct {
    element: Kept,
    /// Index in the same description, or `none` for the first one.
    parent: u32,
    kind: Kind = .{},

    /// What was opened, and where the rest of it is in the builder. No element is two of these, and
    /// there are as many as elements, so they share one number.
    pub const Kind = packed struct(u32) {
        index: u29 = 0,
        /// It had a number that cannot be drawn. Packing could hide it, so it is looked at before.
        has_wrong_style: bool = false,
        name: enum(u2) { plain, grid, drawing } = .plain,

        /// In `Builder.grids`.
        pub fn grid(kind: Kind) ?u32 {
            return if (kind.name == .grid) kind.index else null;
        }

        /// In `Builder.drawings`.
        pub fn drawing(kind: Kind) ?u32 {
            return if (kind.name == .drawing) kind.index else null;
        }
    };
};

/// Draws inside the element that `Builder.open_drawing` opened. It writes an outline, and `paint`
/// says how it looks and ends it. What is painted later goes over what was before.
pub const Pen = struct {
    builder: *Builder,
    /// Which of the drawings of the builder it is.
    index: u32,
    writer: scene.drawing.Writer,

    const Error = error{DescriptionFull};

    /// Starts another part of the outline somewhere else.
    pub fn move(pen: *Pen, to: [2]f32) Error!void {
        pen.writer.move(to) catch return pen.refuse();
        pen.keep();
    }

    /// The first one of an outline only says where it starts.
    pub fn line(pen: *Pen, to: [2]f32) Error!void {
        pen.writer.line(to) catch return pen.refuse();
        pen.keep();
    }

    /// Pulled by one point.
    pub fn quadratic(pen: *Pen, by: [2]f32, to: [2]f32) Error!void {
        pen.writer.quadratic(by, to) catch return pen.refuse();
        pen.keep();
    }

    /// Pulled by two points, one as it leaves and one as it arrives.
    pub fn cubic(pen: *Pen, first: [2]f32, second: [2]f32, to: [2]f32) Error!void {
        pen.writer.cubic(first, second, to) catch return pen.refuse();
        pen.keep();
    }

    /// Around a center, from one angle to another, in radians and clockwise on the screen. When the
    /// outline already started, a line goes to where the arc does.
    pub fn arc(pen: *Pen, center: [2]f32, radius: [2]f32, from: f32, to: f32) Error!void {
        pen.writer.arc(center, radius, from, to) catch return pen.refuse();
        pen.keep();
    }

    pub fn ellipse(pen: *Pen, center: [2]f32, radius: [2]f32) Error!void {
        pen.writer.ellipse(center, radius) catch return pen.refuse();
        pen.keep();
    }

    pub fn rectangle(pen: *Pen, corner: [2]f32, size: [2]f32) Error!void {
        pen.writer.rectangle(corner, size) catch return pen.refuse();
        pen.keep();
    }

    /// A box of one color, over what is before it. This is the fast way to draw thousands of them:
    /// it is no outline, and one that was not painted yet is left out.
    pub fn box(
        pen: *Pen,
        corner: [2]f32,
        size: [2]f32,
        look: scene.drawing.BoxLook,
    ) Error!void {
        pen.writer.box(corner, size, look) catch return pen.refuse();
        pen.keep();
        pen.end_shape();
    }

    /// Back to where this part of the outline started, which ends it. The next one starts wherever
    /// it says.
    pub fn close(pen: *Pen) Error!void {
        pen.writer.close() catch return pen.refuse();
        pen.keep();
    }

    /// Ends the outline. An outline that nobody paints is not kept.
    pub fn paint(pen: *Pen, look: scene.drawing.Look) Error!void {
        pen.writer.paint(look) catch return pen.refuse();
        pen.keep();
        pen.end_shape();
    }

    /// What is written until here belongs to the drawing.
    fn end_shape(pen: *Pen) void {
        const drawing = &pen.builder.drawings[pen.index];
        drawing.count = pen.writer.count;
        drawing.is_wrong = pen.writer.is_wrong;
        pen.builder.words_count = drawing.first + drawing.count;
    }

    /// Only one pen writes at a time, because what it writes is in one piece.
    fn keep(pen: *Pen) void {
        const builder = pen.builder;
        if (pen.index + 1 != builder.drawings_count) @panic("this pen is of an older drawing");
        const is_wrong = &builder.drawings[pen.index].is_wrong;
        is_wrong.* = is_wrong.* or pen.writer.is_wrong;
    }

    fn refuse(pen: *Pen) Error {
        pen.builder.full = .drawing_words;
        return error.DescriptionFull;
    }
};

/// Whoever owns the views. The tree asks it for the content of the marked ones.
pub const Source = struct {
    context: *anyopaque,
    describe: *const fn (
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void,
};

/// A list with rows of the same height, for `Builder.open_rows`.
pub const Rows = struct { count: u32, row_height: f32 };

/// For `Builder.open_drawing`.
pub const Drawing = struct {
    /// That many numbers across and down are the whole box of the element inside its padding, so a
    /// drawing follows the size of its element without knowing it. Null for points of the app.
    space: ?[2]f32 = null,
};

/// A description is short when it needs this part of the longest one, or less.
const left_over_share = 8;
/// Taking memory again costs about a millisecond for 10 MB, so it is not done in turns.
const shorts_min = 32;
const left_over_min = 1 << 20;

pub const Builder = struct {
    described: []Described,
    count: u32 = 0,
    /// The bytes of the texts, because those of the app may be gone when they are read.
    bytes: []u8,
    bytes_count: u32 = 0,
    /// Copies, for the same reason.
    keys: []Keys,
    keys_count: u32 = 0,
    /// As many as keys: who shows where one writes wants to hear what is written.
    marks: []Text.Marks,
    marks_count: u32 = 0,
    parts: []Text.Part,
    parts_count: u32 = 0,
    scrolling: []Scroll,
    scrolling_count: u32 = 0,
    paints: []Paint,
    paints_count: u32 = 0,
    grids: []layout.Grid,
    grids_count: u32 = 0,
    drawings: []DrawingEntry,
    drawings_count: u32 = 0,
    /// Of all the drawings, one after the other.
    words: []u32,
    words_count: u32 = 0,
    /// What the views said of their elements, in the order of the elements.
    said: []Said,
    said_count: u32 = 0,
    /// Somebody wants to hear the window. Otherwise `say` does nothing.
    is_read: bool = false,
    /// What was described before the last one is gone.
    clear_count: u64 = 0,
    /// Who opened each element, when somebody inspects the window (ADR 0063).
    origins: ?[]Origin = null,
    /// The view that is described now, and who has the focus.
    view: stdx.Handle = .{ .index = 0, .generation = 0 },
    focus: ?ElementId = null,
    /// In the one with the focus.
    composing: stdx.Composed = .{},
    /// Where each list is, to know which rows it needs. Null when nobody knows.
    scrolls: ?*const Scrolls = null,
    window_height: f32 = 0,
    /// Each row that is here is as tall as the last layout left it.
    has_same_rows: bool = false,
    /// What ended when `open` failed.
    full: Pool = .descriptions,
    /// Where the description of the current view starts.
    first: u32 = 0,
    stack: [depth_max]u32 = undefined,
    depth: u32 = 0,
    /// The most elements that a description had since the last time that `take_left_over` gave any,
    /// and how many in a row have needed much less than that.
    longest: u32 = 0,
    short_count: u32 = 0,

    pub const Room = struct {
        elements: u32,
        text_size: u32 = 0,
        keys: u32 = 0,
        text_parts: u32 = 0,
        scrolls: u32 = 0,
        paints: u32 = 0,
        grids: u32 = 0,
        drawings: u32 = 0,
        drawing_words: u32 = 0,
        said: u32 = 0,
    };

    const Said = struct { element: u32, access: Access };

    pub fn init(allocator: std.mem.Allocator, room: Room) std.mem.Allocator.Error!Builder {
        assert(room.elements > 0);
        const described = try stdx.reserve(allocator, Described, room.elements);
        errdefer stdx.release(allocator, described);
        const bytes = try stdx.reserve(allocator, u8, room.text_size);
        errdefer stdx.release(allocator, bytes);
        const keys = try stdx.reserve(allocator, Keys, room.keys);
        errdefer stdx.release(allocator, keys);
        const marks = try stdx.reserve(allocator, Text.Marks, room.keys);
        errdefer stdx.release(allocator, marks);
        const parts = try stdx.reserve(allocator, Text.Part, room.text_parts);
        errdefer stdx.release(allocator, parts);
        const scrolling = try stdx.reserve(allocator, Scroll, room.scrolls);
        errdefer stdx.release(allocator, scrolling);
        const paints = try stdx.reserve(allocator, Paint, room.paints);
        errdefer stdx.release(allocator, paints);
        const said = try stdx.reserve(allocator, Said, room.said);
        errdefer stdx.release(allocator, said);
        const drawings = try stdx.reserve(allocator, DrawingEntry, room.drawings);
        errdefer stdx.release(allocator, drawings);
        const words = try stdx.reserve(allocator, u32, room.drawing_words);
        errdefer stdx.release(allocator, words);
        return .{
            .described = described,
            .bytes = bytes,
            .keys = keys,
            .marks = marks,
            .parts = parts,
            .scrolling = scrolling,
            .paints = paints,
            .said = said,
            .drawings = drawings,
            .words = words,
            .grids = try stdx.reserve(allocator, layout.Grid, room.grids),
        };
    }

    pub fn deinit(builder: *Builder, allocator: std.mem.Allocator) void {
        stdx.release(allocator, builder.described);
        stdx.release(allocator, builder.bytes);
        stdx.release(allocator, builder.keys);
        stdx.release(allocator, builder.marks);
        stdx.release(allocator, builder.parts);
        stdx.release(allocator, builder.scrolling);
        stdx.release(allocator, builder.paints);
        stdx.release(allocator, builder.grids);
        stdx.release(allocator, builder.said);
        stdx.release(allocator, builder.drawings);
        stdx.release(allocator, builder.words);
        builder.* = undefined;
    }

    pub fn clear(builder: *Builder) void {
        builder.clear_count += 1;
        builder.longest = @max(builder.longest, builder.count);
        const is_short = builder.count <= builder.longest / left_over_share;
        builder.short_count = if (is_short) builder.short_count +| 1 else 0;
        builder.count = 0;
        builder.bytes_count = 0;
        builder.keys_count = 0;
        builder.marks_count = 0;
        builder.parts_count = 0;
        builder.scrolling_count = 0;
        builder.paints_count = 0;
        builder.grids_count = 0;
        builder.drawings_count = 0;
        builder.words_count = 0;
        builder.said_count = 0;
        builder.first = 0;
        builder.depth = 0;
    }

    /// What is opened until `close` goes inside it.
    pub noinline fn open(builder: *Builder, element: Element) error{DescriptionFull}!void {
        return builder.begin(element, .of_caller());
    }

    fn begin(
        builder: *Builder,
        element: Element,
        origin: Origin,
    ) error{DescriptionFull}!void {
        if (builder.depth == depth_max) @panic(std.fmt.comptimePrint(
            "a view has more than {d} elements inside of each other: a part of it may be a view",
            .{depth_max},
        ));
        const is_root = builder.depth == 0;
        // A view has one root: without it nobody would know how to place its parts.
        if (is_root) assert(builder.count == builder.first);
        if (builder.count == builder.described.len) {
            builder.full = .descriptions;
            return error.DescriptionFull;
        }
        const text = if (element.text) |text| try builder.keep(text) else null;
        const keys = if (element.keys) |keys| try builder.keep_keys(keys) else null;
        const scroll = if (element.scroll) |scroll| try builder.keep_scroll(scroll) else null;
        const paint = if (element.paint) |paint| try builder.keep_paint(paint) else null;
        const outer = if (is_root)
            null
        else
            &builder.described[builder.stack[builder.depth - 1]].element;
        var changed: layout.Style = undefined;
        var style = &element.style;
        if (outer) |around| if (around.scroll) |scrolled| {
            changed = element.style;
            changed.shrink = 0;
            if (scrolled.rows) |rows| if (rows.own != null) keep_height(&changed, rows.height);
            style = &changed;
        };
        const described = &builder.described[builder.count];
        described.parent = if (is_root) none else builder.stack[builder.depth - 1];
        described.kind = .{ .has_wrong_style = !numbers.is_right_style(style) };
        const item = &described.element;
        keep_in(item, &element, style);
        item.text = text;
        item.keys = keys;
        item.scroll = scroll;
        item.paint = paint;
        // `clamp` would hide one that is not a number, and it has to refuse the frame.
        const is_number = std.math.isFinite(element.opacity);
        if (is_number) item.opacity = std.math.clamp(element.opacity, 0, 1);
        if (outer) |around| item.opacity *= around.opacity;
        if (builder.origins) |origins| origins[builder.count] = origin;
        builder.stack[builder.depth] = builder.count;
        builder.depth += 1;
        builder.count += 1;
    }

    /// Opens an element whose children go in the columns and rows of `template`, one after the
    /// other or where the `column` and the `row` of each one say. `close` ends it.
    pub noinline fn open_grid(
        builder: *Builder,
        element: Element,
        template: layout.Template,
    ) error{DescriptionFull}!void {
        if (element.text != null or element.view != null) @panic("a grid only holds elements");
        if (@max(template.columns.len, template.rows.len) > layout.tracks_max) {
            @panic(std.fmt.comptimePrint(
                "a grid takes no more than {d} columns, and says the height of {0d} rows at most",
                .{layout.tracks_max},
            ));
        }
        if (builder.grids_count == builder.grids.len) {
            builder.full = .grids;
            return error.DescriptionFull;
        }
        const index = builder.count;
        try builder.begin(element, .of_caller());
        builder.grids[builder.grids_count] = .from(template);
        const kind = &builder.described[index].kind;
        kind.index = @intCast(builder.grids_count);
        kind.name = .grid;
        builder.grids_count += 1;
    }

    /// Opens an element that draws freely, over its fill and under what is inside it. `close` ends
    /// it. What leaves the element is not seen, but its padding is.
    pub noinline fn open_drawing(
        builder: *Builder,
        element: Element,
        drawing: Drawing,
    ) error{DescriptionFull}!Pen {
        if (element.text != null or element.view != null) @panic("a drawing only holds elements");
        if (builder.drawings_count == builder.drawings.len) {
            builder.full = .drawings;
            return error.DescriptionFull;
        }
        const index = builder.count;
        try builder.begin(element, .of_caller());
        const space = drawing.space orelse .{ 1, 1 };
        const is_right = is_length(space[0]) and is_length(space[1]);
        builder.drawings[builder.drawings_count] = .{
            .space = drawing.space,
            .first = builder.words_count,
            .is_wrong = !is_right,
        };
        const kind = &builder.described[index].kind;
        kind.index = @intCast(builder.drawings_count);
        kind.name = .drawing;
        defer builder.drawings_count += 1;
        return .{
            .builder = builder,
            .index = builder.drawings_count,
            .writer = .{ .words = builder.words[builder.words_count..] },
        };
    }

    /// Says what the element that was opened last is, for who does not see it: right after `open`
    /// or `leaf`, and once. An element with a text or an `on_click` that says nothing is a label or
    /// a button, and its name is the texts inside. A box that says nothing is not told at all.
    pub fn say(builder: *Builder, access: Access) error{DescriptionFull}!void {
        assert(builder.count > builder.first);
        if (!builder.is_read) return;
        const element = builder.count - 1;
        if (builder.said_of(element) != null) @panic("an element says twice what it is");
        if (builder.said_count == builder.said.len) return error.DescriptionFull;
        const said = &builder.said[builder.said_count];
        said.* = .{ .element = element, .access = access };
        const kept = &said.access;
        for ([_]*[]const u8{ &kept.name, &kept.description, &kept.shortcut, &kept.id }) |text| {
            text.* = try builder.keep_letters(text.*);
        }
        if (kept.value) |*value| value.text = try builder.keep_letters(value.text);
        builder.said_count += 1;
    }

    fn keep_letters(builder: *Builder, text: []const u8) error{DescriptionFull}![]const u8 {
        if (text.len > builder.bytes.len - builder.bytes_count) return error.DescriptionFull;
        const kept = builder.bytes[builder.bytes_count..][0..text.len];
        @memcpy(kept, text);
        builder.bytes_count += @intCast(text.len);
        return kept;
    }

    pub fn said_of(builder: *const Builder, element: u32) ?*const Access {
        const said = builder.said[0..builder.said_count];
        const index = std.sort.binarySearch(Said, said, element, struct {
            fn order(wanted: u32, one: Said) std.math.Order {
                return std.math.order(wanted, one.element);
            }
        }.order) orelse return null;
        return &said[index].access;
    }

    pub const Range = struct { first: u32, end: u32 };

    /// A list counts on its rows not being lower than it was told.
    fn keep_height(style: *layout.Style, least: f32) void {
        const wanted = switch (style.min_height) {
            .points => |points| @max(points, least),
            .auto, .percent => least,
        };
        style.min_height = .{ .points = wanted };
        if (style.max_height == .points) {
            style.max_height = .{ .points = @max(style.max_height.points, least) };
        }
    }

    /// Opens a list with `count` rows, all of the same height, and says which ones to describe
    /// inside, in order. `close` ends it. Each row should have a `key`, such as its number plus
    /// one.
    pub noinline fn open_rows(
        builder: *Builder,
        element: Element,
        list: Rows,
    ) error{DescriptionFull}!Range {
        check_list(&element.style);
        if (!is_length(list.row_height)) {
            return builder.open_wrong_list(element, list.row_height, .of_caller());
        }
        const id: ElementId = .{ .view = builder.view, .key = element.key };
        const entry = if (builder.scrolls) |scrolls| scrolls.find(id) else null;
        const offset = if (entry) |known| known.down.offset else 0;
        const window = builder.window_height;
        const tallest = if (entry) |known| known.tallest(window) else window;
        const padding: RowsChosen.Padding = .of(&element.style);
        const rows = rows_for(list.count, list.row_height, offset, tallest, padding);
        return builder.open_list(element, entry, rows, .of_caller());
    }

    /// The same for rows that are as tall as what they have, such as the messages of a chat. All
    /// of the rows that it says have to be described, and nothing else, one below the other.
    pub noinline fn open_measured_rows(
        builder: *Builder,
        element: Element,
        list: measured_zig.Asked,
    ) error{DescriptionFull}!Range {
        check_list(&element.style);
        if (!is_length(list.least_height)) {
            return builder.open_wrong_list(element, list.least_height, .of_caller());
        }
        const id: ElementId = .{ .view = builder.view, .key = element.key };
        const entry = if (builder.scrolls) |scrolls| scrolls.find(id) else null;
        const nobody: measured_zig.Measured = .{};
        const window = builder.window_height;
        const measured = if (entry) |known| &known.measured else &nobody;
        const offset = if (entry) |known| known.down.offset else 0;
        const tallest = if (entry) |known| known.tallest(window) else window;
        const padding: RowsChosen.Padding = .of(&element.style);
        const here = if (entry) |known| builder.rows_here(known, &list) else null;
        const chosen = measured.choose(list, offset, tallest, padding.top, here);
        return builder.open_list(element, entry, .{
            .count = list.count,
            .height = list.least_height,
            .first = chosen.first,
            .end = chosen.end,
            .padding = padding,
            .own = chosen.own,
        }, .of_caller());
    }

    /// Null when nobody can tell how tall they are now.
    fn rows_here(
        builder: *const Builder,
        entry: *const ScrollEntry,
        asked: *const measured_zig.Asked,
    ) ?measured_zig.Here {
        if (!builder.has_same_rows) return null;
        const rows = entry.scroll.rows orelse return null;
        const own = rows.own orelse return null;
        const is_same = rows.count == asked.count and rows.height == asked.least_height and
            own.numbered_from == asked.numbered_from;
        return if (is_same) .{ .first = rows.first, .end = rows.end } else null;
    }

    fn check_list(style: *const layout.Style) void {
        const is_column = style.direction == .column and !style.wrap;
        if (!is_column) @panic("the rows of a list go one below the other");
        if (style.reverse) @panic("a list cannot have `reverse`: its first row is the one at " ++
            "the top. `.stays = .at_its_end` is for a chat");
    }

    /// With no rows, because nobody could say which ones. Its height goes on, and then the frame is
    /// refused for it.
    fn open_wrong_list(
        builder: *Builder,
        element: Element,
        height: f32,
        origin: Origin,
    ) error{DescriptionFull}!Range {
        return builder.open_list(element, null, .{ .count = 0, .height = height }, origin);
    }

    fn open_list(
        builder: *Builder,
        element: Element,
        entry: ?*const ScrollEntry,
        chosen: RowsChosen,
        origin: Origin,
    ) error{DescriptionFull}!Range {
        var rows = chosen;
        // The ones that are seen, although a step of the wheel would now describe others.
        if (builder.is_read) if (entry) |known| if (known.scroll.rows) |seen| {
            if (seen.count == rows.count) rows = seen;
        };
        var copy = element;
        var scroll: Scroll = if (element.scroll) |scroll| scroll.* else .{};
        scroll.rows = rows;
        copy.scroll = &scroll;
        try builder.begin(copy, origin);
        return .{ .first = rows.first, .end = rows.end };
    }

    fn keep(builder: *Builder, text: Text) error{DescriptionFull}!Text {
        if (text.bytes.len > builder.bytes.len - builder.bytes_count) {
            builder.full = .text_size;
            return error.DescriptionFull;
        }
        const copy = builder.bytes[builder.bytes_count..][0..text.bytes.len];
        @memcpy(copy, text.bytes);
        builder.bytes_count += @intCast(text.bytes.len);
        var kept = text;
        kept.bytes = copy;
        if (text.marks) |marks| {
            if (builder.marks_count == builder.marks.len) {
                builder.full = .keys;
                return error.DescriptionFull;
            }
            const copied = &builder.marks[builder.marks_count];
            copied.* = marks.*;
            builder.marks_count += 1;
            kept.marks = copied;
        }
        if (text.parts.len > builder.parts.len - builder.parts_count) {
            builder.full = .text_parts;
            return error.DescriptionFull;
        }
        const parts = builder.parts[builder.parts_count..][0..text.parts.len];
        @memcpy(parts, text.parts);
        builder.parts_count += @intCast(parts.len);
        kept.parts = parts;
        return kept;
    }

    fn keep_keys(builder: *Builder, keys: *const Keys) error{DescriptionFull}!*const Keys {
        if (builder.keys_count == builder.keys.len) {
            builder.full = .keys;
            return error.DescriptionFull;
        }
        const copy = &builder.keys[builder.keys_count];
        copy.* = keys.*;
        builder.keys_count += 1;
        return copy;
    }

    fn keep_scroll(builder: *Builder, scroll: *const Scroll) error{DescriptionFull}!*const Scroll {
        if (builder.scrolling_count == builder.scrolling.len) {
            builder.full = .scrolls;
            return error.DescriptionFull;
        }
        const copy = &builder.scrolling[builder.scrolling_count];
        copy.* = scroll.*;
        builder.scrolling_count += 1;
        return copy;
    }

    fn keep_paint(builder: *Builder, paint: *const Paint) error{DescriptionFull}!*const Paint {
        if (builder.paints_count == builder.paints.len) {
            builder.full = .paints;
            return error.DescriptionFull;
        }
        const copy = &builder.paints[builder.paints_count];
        copy.* = paint.*;
        builder.paints_count += 1;
        return copy;
    }

    /// Whether the element of this view with this key has the focus, to show it in some way.
    pub fn has_focus(builder: *const Builder, key: u64) bool {
        const focus = builder.focus orelse return false;
        return focus.key == key and std.meta.eql(focus.view, builder.view);
    }

    /// What an input method is composing in the element of this view with this key. Null when there
    /// is nothing.
    pub fn composed(builder: *const Builder, key: u64) ?stdx.Composed {
        if (builder.composing.text.len == 0 or !builder.has_focus(key)) return null;
        return builder.composing;
    }

    pub fn close(builder: *Builder) void {
        assert(builder.depth > 0);
        builder.depth -= 1;
    }

    /// An element with nothing inside.
    pub noinline fn leaf(builder: *Builder, element: Element) error{DescriptionFull}!void {
        try builder.begin(element, .of_caller());
        builder.close();
    }
};

fn is_length(value: f32) bool {
    return std.math.isFinite(value) and value > 0;
}

/// The memory of a long description, such as the first one of a window, once many short ones
/// have come after it. Nobody reads it again, so the system may have it (ADR 0084).
pub fn take_left_over(builder: *Builder) ?[]u8 {
    if (builder.short_count < shorts_min) return null;
    const kept = @max(builder.longest / left_over_share, builder.count);
    if (kept >= builder.longest) return null;
    const bytes = std.mem.sliceAsBytes(builder.described[kept..builder.longest]);
    if (bytes.len < left_over_min) return null;
    builder.longest = kept;
    builder.short_count = 0;
    return bytes;
}

test "element: a description keeps its parents" {
    var builder: Builder = try .init(std.testing.allocator, .{ .elements = 4 });
    defer builder.deinit(std.testing.allocator);
    try builder.open(.{});
    try builder.leaf(.{ .key = 7 });
    try builder.open(.{});
    try builder.leaf(.{});
    try std.testing.expectError(error.DescriptionFull, builder.leaf(.{}));
    builder.close();
    builder.close();
    const parents = [_]u32{ none, 0, 0, 2 };
    for (builder.described, parents) |described, parent| {
        try std.testing.expectEqual(parent, described.parent);
    }
}

test "element: a long description is given back after many short ones" {
    const count: u32 = 2 * left_over_min / @sizeOf(Described);
    var builder: Builder = try .init(std.testing.allocator, .{ .elements = count });
    defer builder.deinit(std.testing.allocator);
    const describe = struct {
        fn describe(of: *Builder, elements: u32) !void {
            of.clear();
            try of.open(.{});
            for (1..elements) |_| try of.leaf(.{});
            of.close();
        }
    }.describe;
    try describe(&builder, count);
    for (0..shorts_min) |_| {
        try std.testing.expectEqual(null, take_left_over(&builder));
        try describe(&builder, 3);
    }
    // The first one that is short comes after the long one, and it is counted when it ends.
    try std.testing.expectEqual(null, take_left_over(&builder));
    try describe(&builder, 3);
    const bytes = take_left_over(&builder).?;
    const kept = builder.described[0 .. count / left_over_share];
    const all = std.mem.sliceAsBytes(builder.described);
    try std.testing.expectEqual(all.len, std.mem.sliceAsBytes(kept).len + bytes.len);
    // Once is enough, and one that is not short starts the count again.
    try std.testing.expectEqual(null, take_left_over(&builder));
    try describe(&builder, count);
    for (0..2) |_| {
        for (0..shorts_min) |_| try describe(&builder, 3);
        try std.testing.expectEqual(null, take_left_over(&builder));
        try describe(&builder, count);
    }
}

test "element: the bytes of a text are copied, up to the last one" {
    var builder: Builder = try .init(std.testing.allocator, .{ .elements = 8, .text_size = 5 });
    defer builder.deinit(std.testing.allocator);
    var bytes = "abc".*;
    try builder.open(.{});
    try builder.leaf(.{ .text = .{ .bytes = &bytes } });
    bytes = "xyz".*;
    try std.testing.expectEqualStrings("abc", builder.described[1].element.text.?.bytes);
    try builder.leaf(.{ .text = .{ .bytes = "de" } });
    const result = builder.leaf(.{ .text = .{ .bytes = "f" } });
    try std.testing.expectError(error.DescriptionFull, result);
    try std.testing.expectEqual(.text_size, builder.full);
    builder.close();
}
