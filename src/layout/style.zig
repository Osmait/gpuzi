//! What a box asks for, and the small sums that rows and columns share.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// No box is larger than this, and larger requests count as this. Every sum stays finite, and a
/// float still tells apart two neighbouring points.
pub const extent_max: f32 = 1 << 24;

pub const Size = struct { width: f32 = 0, height: f32 = 0 };

/// Relative to the parent.
pub const Rect = struct { x: f32 = 0, y: f32 = 0, width: f32 = 0, height: f32 = 0 };

pub const Edges = struct {
    left: f32 = 0,
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,

    pub fn all(width: f32) Edges {
        return .{ .left = width, .top = width, .right = width, .bottom = width };
    }
};

/// Marks some edges of a box.
pub const Sides = packed struct(u4) {
    left: bool = false,
    top: bool = false,
    right: bool = false,
    bottom: bool = false,

    pub const all: Sides = .{ .left = true, .top = true, .right = true, .bottom = true };
};

/// `percent` is of the same side of the parent, without its padding: 50 is half. While the height
/// of the parent depends on its content, a percentage of it counts as `auto`.
pub const Length = union(enum) { auto, points: f32, percent: f32 };

/// Distances to the edges of the parent. `auto` leaves that edge free.
pub const Insets = struct {
    left: Length = .auto,
    top: Length = .auto,
    right: Length = .auto,
    bottom: Length = .auto,
};

/// Which columns or rows of its parent an item takes, when that is a grid. Null is the next ones
/// that are free. The first one is 0. No grid has more than 16 columns, so one after them is the
/// last one.
pub const Cells = struct { at: ?u8 = null, span: u8 = 1 };

pub const Direction = enum(u1) { row, column };
pub const Position = enum(u1) { flow, absolute };
/// `baseline` puts the first lines of the texts of a row at one height, whatever the size of their
/// letters. What has no text stands on its bottom. In a column, and in a grid, it is `start`.
pub const Align = enum(u3) { start, end, center, stretch, baseline };
pub const Justify = enum(u3) { start, end, center, space_between, space_around, space_evenly };
pub const AlignContent = enum(u3) {
    start,
    end,
    center,
    stretch,
    space_between,
    space_around,
    space_evenly,
};

/// The names and the defaults are the ones of CSS, except that a box is a column unless it says
/// otherwise. Sizes include the padding, as with `box-sizing: border-box`.
pub const Style = struct {
    direction: Direction = .column,
    /// The items go from the end: the first one is the one at the right, or at the bottom. `start`
    /// is then there too. The keyboard and a screen reader go on in the order of the tree. Not in
    /// a list, whose rows are counted from the top: for a chat it has `.stays = .at_its_end`.
    reverse: bool = false,
    width: Length = .auto,
    height: Length = .auto,
    /// For an item, `auto` along the direction of its parent means "no smaller than its content".
    /// What scrolls or clips its content should say 0 points.
    min_width: Length = .auto,
    min_height: Length = .auto,
    /// `auto` is no maximum.
    max_width: Length = .auto,
    max_height: Length = .auto,
    /// The width divided by the height. Zero is none. A height that is `auto` follows the width,
    /// and a width that is `auto` follows a height in points. What stretches does not follow: an
    /// image in a row wants another `align_self`, as in CSS.
    ///
    /// The side that follows is no less than what is inside needs, unless `min_width` or
    /// `min_height` says a number for it, also zero. What clips or scrolls keeps its shape, and so
    /// does what has nothing inside, neither boxes nor a text: an image, a drawing or a `content`.
    aspect: f32 = 0,
    grow: f32 = 0,
    shrink: f32 = 1,
    /// Where growing and shrinking start from. `auto` is the width or the height.
    basis: Length = .auto,
    padding: Edges = .{},
    /// May be negative.
    margin: Edges = .{},
    /// These margins take the free space. Their number in `margin` is ignored.
    margin_auto: Sides = .{},
    /// Between neighbours, and also between lines.
    gap: f32 = 0,
    /// From one row to the next one below it, when it is not `gap`.
    row_gap: ?f32 = null,
    wrap: bool = false,
    /// Only with `wrap`: each line goes over the one before, or at its left.
    wrap_reverse: bool = false,
    justify_content: Justify = .start,
    align_items: Align = .stretch,
    /// Null is what the parent says in `align_items`.
    align_self: ?Align = null,
    /// Only with `wrap`.
    align_content: AlignContent = .stretch,
    /// Only for a grid: where each item goes across its columns.
    justify_items: Align = .stretch,
    /// Only inside a grid.
    column: Cells = .{},
    row: Cells = .{},
    position: Position = .flow,
    /// Only for `absolute`.
    inset: Insets = .{},
    /// What a leaf needs by itself, such as an icon. Ignored when there are children.
    content: Size = .{},
};

pub const Range = struct { min: f32 = 0, max: f32 = 0 };

/// How narrow a leaf can be, and how wide it wants to be.
pub fn leaf_widths(style: *const Style) Range {
    const width = @min(style.content.width, extent_max);
    return .{ .min = width, .max = width };
}

/// The engine asks once for each width that it tries, and remembers the answer until the leaf is
/// marked.
pub fn leaf_height(style: *const Style, width: f32) f32 {
    assert(width >= 0);
    return @min(style.content.height, extent_max);
}

/// Wrong numbers are stopped here, before they spread to every box.
pub fn check(style: *const Style) void {
    const lengths = [_]Length{
        style.width,     style.height,     style.min_width, style.min_height,
        style.max_width, style.max_height, style.basis,
    };
    for (lengths) |length| check_length(length, 0);
    const insets = [_]Length{
        style.inset.left, style.inset.top, style.inset.right, style.inset.bottom,
    };
    for (insets) |length| check_length(length, -std.math.floatMax(f32));
    const edges = [_]f32{
        style.padding.left, style.padding.top, style.padding.right, style.padding.bottom,
    };
    for (edges) |edge| assert(edge >= 0);
    for (edges) |edge| assert(std.math.isFinite(edge));
    const margins = [_]f32{
        style.margin.left, style.margin.top, style.margin.right, style.margin.bottom,
    };
    for (margins) |margin| assert(std.math.isFinite(margin));
    const others = [_]f32{
        style.grow,          style.shrink,         style.gap,    style.row_gap orelse 0,
        style.content.width, style.content.height, style.aspect,
    };
    for (others) |other| assert(other >= 0);
    for (others) |other| assert(std.math.isFinite(other));
}

fn check_length(length: Length, least: f32) void {
    const value = switch (length) {
        .auto => return,
        .points, .percent => |value| value,
    };
    assert(std.math.isFinite(value));
    assert(value >= least);
}

/// Whether the parent of both would see no difference. A new field counts as visible until
/// somebody adds it here.
pub fn looks_same_outside(before: *const Style, after: *const Style) bool {
    var other = before.*;
    other.direction = after.direction;
    other.reverse = after.reverse;
    other.gap = after.gap;
    other.row_gap = after.row_gap;
    other.wrap = after.wrap;
    other.wrap_reverse = after.wrap_reverse;
    other.justify_content = after.justify_content;
    other.align_items = after.align_items;
    other.align_content = after.align_content;
    other.justify_items = after.justify_items;
    other.content = after.content;
    return std.meta.eql(other, after.*);
}

pub const Axis = enum {
    horizontal,
    vertical,

    pub fn main(direction: Direction) Axis {
        return if (direction == .row) .horizontal else .vertical;
    }

    pub fn other(axis: Axis) Axis {
        return if (axis == .horizontal) .vertical else .horizontal;
    }
};

/// What a style says along one axis, so that rows and columns share their code.
pub const Side = struct {
    size: Length,
    min: Length,
    max: Length,
    padding_before: f32,
    padding: f32,
    margin_before: f32,
    margin_after: f32,
    auto_before: bool,
    auto_after: bool,
    inset_before: Length,
    inset_after: Length,

    /// Inline for the same reason as `PackedStyle.unpack`.
    pub inline fn of(style: *const Style, axis: Axis) Side {
        return switch (axis) {
            .horizontal => .{
                .size = style.width,
                .min = style.min_width,
                .max = style.max_width,
                .padding_before = bounded(style.padding.left),
                .padding = bounded(style.padding.left) + bounded(style.padding.right),
                .margin_before = if (style.margin_auto.left) 0 else bounded(style.margin.left),
                .margin_after = if (style.margin_auto.right) 0 else bounded(style.margin.right),
                .auto_before = style.margin_auto.left,
                .auto_after = style.margin_auto.right,
                .inset_before = style.inset.left,
                .inset_after = style.inset.right,
            },
            .vertical => .{
                .size = style.height,
                .min = style.min_height,
                .max = style.max_height,
                .padding_before = bounded(style.padding.top),
                .padding = bounded(style.padding.top) + bounded(style.padding.bottom),
                .margin_before = if (style.margin_auto.top) 0 else bounded(style.margin.top),
                .margin_after = if (style.margin_auto.bottom) 0 else bounded(style.margin.bottom),
                .auto_before = style.margin_auto.top,
                .auto_after = style.margin_auto.bottom,
                .inset_before = style.inset.top,
                .inset_after = style.inset.bottom,
            },
        };
    }

    /// As seen from the other end.
    pub fn turned(side: Side, is_turned: bool) Side {
        if (!is_turned) return side;
        var other = side;
        other.padding_before = side.padding - side.padding_before;
        std.mem.swap(f32, &other.margin_before, &other.margin_after);
        std.mem.swap(bool, &other.auto_before, &other.auto_after);
        std.mem.swap(Length, &other.inset_before, &other.inset_after);
        return other;
    }

    pub fn margins(side: Side) f32 {
        return side.margin_before + side.margin_after;
    }

    pub fn has_auto_margin(side: Side) bool {
        return side.auto_before or side.auto_after;
    }

    /// The limits that the style states. The automatic minimum of an item is not one of them.
    pub fn limits(side: Side, reference: ?f32) Range {
        const min = resolve(side.min, reference) orelse 0;
        return .{
            .min = @max(min, side.padding),
            .max = resolve(side.max, reference) orelse extent_max,
        };
    }

    pub fn clamp(side: Side, size: f32, reference: ?f32) f32 {
        return clamp_to(side.limits(reference), size);
    }

    /// The size that fills `space` together with the margins.
    pub fn stretched(side: Side, space: f32, reference: ?f32) f32 {
        return side.clamp(space - side.margins(), reference);
    }
};

/// As in CSS, the minimum wins.
pub fn clamp_to(limits: Range, size: f32) f32 {
    return @max(limits.min, @min(limits.max, size));
}

pub fn bounded(value: f32) f32 {
    return std.math.clamp(value, -extent_max, extent_max);
}

/// Null when the length does not say: `auto`, or a percentage of something still unknown.
pub fn resolve(length: Length, reference: ?f32) ?f32 {
    return switch (length) {
        .auto => null,
        .points => |points| bounded(points),
        .percent => |percent| if (reference) |whole| bounded(whole * percent / 100) else null,
    };
}

/// A sum and the space made for it may differ in the last bits. Without this slack, a box that
/// takes the size of its content would wrap it or shrink it by an invisible amount.
pub fn fits(used: f32, space: f32) bool {
    return used - space <= 1.0 / 64.0 + space / (1 << 20);
}

pub const Spacing = struct { before: f32 = 0, between: f32 = 0 };

/// Shares what is left among `count` boxes. When they do not fit, sharing means starting.
pub fn distribute(mode: AlignContent, free: f32, count: u32) Spacing {
    assert(count > 0);
    const number: f32 = @floatFromInt(count);
    return switch (mode) {
        .start, .stretch => .{},
        .end => .{ .before = free },
        .center => .{ .before = free / 2 },
        .space_between => if (free <= 0 or count == 1) .{} else .{
            .between = free / (number - 1),
        },
        .space_around => if (free <= 0) .{} else .{
            .before = free / number / 2,
            .between = free / number,
        },
        .space_evenly => if (free <= 0) .{} else .{
            .before = free / (number + 1),
            .between = free / (number + 1),
        },
    };
}

pub fn justify(mode: Justify, free: f32, count: u32) Spacing {
    return distribute(as_content(mode), free, count);
}

pub fn as_content(mode: Justify) AlignContent {
    return switch (mode) {
        inline else => |each| @field(AlignContent, @tagName(each)),
    };
}

pub inline fn align_of(parent: *const Style, child: *const Style) Align {
    return child.align_self orelse parent.align_items;
}

/// Between two neighbours along an axis.
pub inline fn gap_along(style: *const Style, axis: Axis) f32 {
    const gap = if (axis == .vertical) style.row_gap orelse style.gap else style.gap;
    return @min(gap, extent_max);
}

/// Whether the height is the one that `aspect` gives to the width.
pub inline fn follows_width(style: *const Style) bool {
    return style.aspect > 0 and style.height == .auto;
}

pub const Followed = packed struct(u2) { width: bool = false, min_width: bool = false };

/// Writes the lengths that `aspect` gives before any layout, for which only points count. After it,
/// a box with both sizes has no `aspect`, unless its width is the one that came from the height.
/// Returns what was `auto` and has a length now.
pub fn settle_aspect(style: *Style) Followed {
    var followed: Followed = .{};
    if (style.aspect == 0) return followed;
    if (style.width != .auto) {
        if (style.height != .auto) style.aspect = 0;
        return followed;
    }
    if (style.height == .points) {
        const height = Side.of(style, .vertical).clamp(bounded(style.height.points), null);
        style.width = .{ .points = bounded(height * style.aspect) };
        followed.width = true;
        return followed;
    }
    if (style.min_width == .auto and style.min_height == .points) {
        style.min_width = .{ .points = bounded(style.min_height.points * style.aspect) };
        followed.min_width = true;
    }
    if (style.max_width == .auto and style.max_height == .points) {
        style.max_width = .{ .points = bounded(style.max_height.points * style.aspect) };
    }
    return followed;
}

/// The width that a child asks for. In a row of a known height, one that stretches and has an
/// `aspect` follows that height.
pub fn width_in(parent: *const Style, child: *const Style) Length {
    if (child.aspect == 0 or child.width != .auto or child.height != .auto) return child.width;
    if (parent.direction == .column or parent.wrap or parent.height != .points) return .auto;
    if (child.position == .absolute or !stretches(parent, child)) return .auto;
    const above: Side = .of(parent, .vertical);
    const space = above.clamp(bounded(parent.height.points), null) - above.padding;
    const height = Side.of(child, .vertical).stretched(space, space);
    return .{ .points = bounded(height * child.aspect) };
}

/// Whether the child fills its line across the direction of the parent.
pub inline fn stretches(parent: *const Style, child: *const Style) bool {
    const cross: Side = .of(child, Axis.main(parent.direction).other());
    const is_open = cross.size == .auto or
        (parent.direction == .column and child.aspect > 0 and child.height == .points);
    return align_of(parent, child) == .stretch and is_open and !cross.has_auto_margin();
}

test "layout: free space is shared as each mode says" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(Spacing{}, distribute(.start, 60, 3));
    try expectEqual(Spacing{ .before = 60 }, distribute(.end, 60, 3));
    try expectEqual(Spacing{ .before = 30 }, distribute(.center, 60, 3));
    try expectEqual(Spacing{ .between = 30 }, distribute(.space_between, 60, 3));
    try expectEqual(Spacing{ .before = 10, .between = 20 }, distribute(.space_around, 60, 3));
    try expectEqual(Spacing{ .before = 15, .between = 15 }, distribute(.space_evenly, 60, 3));
    for ([_]AlignContent{ .space_between, .space_around, .space_evenly }) |mode| {
        try expectEqual(Spacing{}, distribute(mode, -60, 3));
    }
}

test "layout: the parent does not see what only concerns the children" {
    const before: Style = .{ .width = .{ .points = 10 } };
    var after = before;
    after.gap = 3;
    after.content.width = 7;
    try std.testing.expect(looks_same_outside(&before, &after));
    after.width.points = 11;
    try std.testing.expect(!looks_same_outside(&before, &after));
}
