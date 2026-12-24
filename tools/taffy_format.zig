//! The shapes of the files in `tests/taffy`, which `tools/taffy_cases.zig` writes and
//! `tests/taffy/taffy.zig` runs.
//!
//! The defaults here are the ones of CSS and not the ones of `src/layout`. So the files say what
//! differs from CSS, and a change in our defaults cannot change the meaning of a case.

const std = @import("std");

/// The variants of each fixture that Taffy generates, apart from the ones from right to left.
pub const Boxes = enum { border_box, content_box, both };

pub const Length = union(enum) { auto, points: f32, percent: f32 };
pub const Direction = enum { row, column };
pub const Position = enum { flow, absolute };
pub const Align = enum { start, end, center, stretch, baseline };
pub const Justify = enum { start, end, center, space_between, space_around, space_evenly };
pub const AlignContent = enum {
    start,
    end,
    center,
    stretch,
    space_between,
    space_around,
    space_evenly,
};

const zero: Length = .{ .points = 0 };

/// One box. Sizes include the padding, whatever the fixture said. The order of four numbers is
/// left, top, right and bottom.
pub const Node = struct {
    /// Index in the case. Null for the first one.
    parent: ?u32 = null,
    direction: Direction = .row,
    reverse: bool = false,
    wrap: bool = false,
    wrap_reverse: bool = false,
    justify_content: Justify = .start,
    align_items: Align = .stretch,
    align_content: AlignContent = .stretch,
    align_self: ?Align = null,
    position: Position = .flow,
    width: Length = .auto,
    height: Length = .auto,
    min_width: Length = .auto,
    min_height: Length = .auto,
    max_width: Length = .auto,
    max_height: Length = .auto,
    aspect: f32 = 0,
    grow: f32 = 0,
    shrink: f32 = 1,
    basis: Length = .auto,
    gap: f32 = 0,
    row_gap: ?f32 = null,
    margin: [4]Length = @splat(zero),
    padding: [4]f32 = @splat(0),
    inset: [4]Length = @splat(.auto),
    /// Width and height of a text that cannot break.
    content: [2]f32 = .{ 0, 0 },
    /// Left, top, width and height that the browser gave it, relative to its parent.
    rect: [4]f32,
};

pub const Case = struct {
    /// The fixture without its variant.
    name: []const u8,
    boxes: Boxes = .both,
    /// The browser gave whole pixels.
    rounded: bool = true,
    /// Some fixtures are inside a box of this width.
    viewport_width: ?f32 = null,
    nodes: []const Node,
};

/// What Firefox gave for a case, without rounding.
pub const Exact = struct {
    name: []const u8,
    boxes: Boxes = .both,
    /// The browsers do not agree, and we do as Firefox.
    differs_from_chrome: bool = false,
    /// One for each box of the case, as `Node.rect`.
    rects: []const [4]f32,
};

/// Why a case is not run: it uses something that the engine does not have.
pub const Reason = enum {
    right_to_left,
    grid,
    block,
    display_none,
    writing_mode,
    aspect_ratio,
    border,
    scrollbar,
    balanced_lines,
    safe_alignment,
    /// `start` in a box that goes the other way round. The one of the engine is `flex-start`.
    side_of_the_page,
    breakable_text,
    percent_spacing,
    keyword_size,
    percent_without_padding,
    moved_in_flow,
    distant_containing_block,
};

pub const Variants = enum { border_box, content_box, both, right_to_left };

pub const Group = struct {
    reason: Reason,
    variants: Variants,
    names: []const []const u8,
};

pub const suffixes: std.EnumArray(Variants, []const []const u8) = .init(.{
    .border_box = &.{"border_box_ltr"},
    .content_box = &.{"content_box_ltr"},
    .both = &.{ "border_box_ltr", "content_box_ltr" },
    .right_to_left = &.{ "border_box_rtl", "content_box_rtl" },
});

pub fn variants_of(boxes: Boxes) Variants {
    return switch (boxes) {
        .border_box => .border_box,
        .content_box => .content_box,
        .both => .both,
    };
}

/// Identifies a list of names in any order, so that one name cannot quietly replace another.
pub fn digest_of(names: []const []const u8) u64 {
    var digest: u64 = 0;
    for (names) |name| digest ^= std.hash.Wyhash.hash(0, name);
    return digest;
}
