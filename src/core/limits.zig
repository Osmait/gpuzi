//! How much a window may hold, and what is said when that is not enough.

const std = @import("std");
const stdx = @import("stdx");
const text = @import("text");
const none = @import("tree.zig").none;
const shapes_per_block = @import("tree.zig").shapes_per_block;
const LimitRule = stdx.LimitRule;

/// The defaults are the ones of docs/budgets/phase-2.md. What each one
/// takes is in `limit_rules`: 1 or more, and zero for some of them.
pub const Limits = struct {
    /// Elements kept between frames, all views together.
    nodes: u32 = 16_384,
    views: u32 = 4_096,
    /// Views inside views. The one of the window counts as one.
    view_depth: u32 = 32,
    /// The handle of every view has its index below this one.
    entities: u32 = 16_384,
    /// Elements described in one frame. Enough for all the nodes at once.
    descriptions: u32 = 16_384,
    /// Bytes of the texts described in one frame, all together. A screen reader reads all of the
    /// window at once, so with less than all of it, or of the elements above, it reads a part.
    text_size: u32 = 1 << 20,
    /// Texts kept between frames, and the glyphs of all of them, which are a multiple of 16.
    texts: u32 = 8_192,
    glyphs: u32 = 131_072,
    /// Letters that look different from the rest of their text, all texts together.
    text_parts: u32 = 4_096,
    /// Elements that say something about the keyboard.
    keys: u32 = 512,
    /// Elements that scroll, or zero. No more than 65,534.
    scrolls: u32 = 256,
    /// Elements with a gradient, or with corners or sides that are not equal.
    paints: u32 = 1_024,
    /// Elements that put what is inside in columns and rows.
    grids: u32 = 64,
    /// Elements that draw freely, and the size of all that they draw, in words of 4 bytes. A point
    /// takes three, and each shape 12 more.
    drawings: u32 = 256,
    drawing_words: u32 = 65_536,
    /// Elements that say what they are to a screen reader. The ones after these are left out of
    /// what it reads, and nothing is refused.
    said: u32 = 1_024,
    /// Each one holds `tree.shapes_per_block` shapes of one view.
    blocks: u32 = 6_144,
    /// What can be seen at the same time, in shapes of the scene.
    primitives: u32 = 32_768,
    /// What can be seen and stops a click, whether or not it answers.
    hit_areas: u32 = 8_192,
};

/// What each one takes. The largest ones are what the places of a pool are counted with.
pub const limit_rules = .{
    .nodes = LimitRule{},
    .views = LimitRule{},
    .view_depth = LimitRule.any,
    // It comes from the list of entities.
    .entities = LimitRule.any,
    .descriptions = LimitRule{},
    .text_size = LimitRule.any,
    .texts = LimitRule{},
    .glyphs = LimitRule{ .least = text.glyphs_per_block, .step = text.glyphs_per_block },
    .text_parts = LimitRule.any,
    .keys = LimitRule{},
    .scrolls = LimitRule{ .least = 0, .most = std.math.maxInt(u16) - 1 },
    .paints = LimitRule{},
    .grids = LimitRule{},
    .drawings = LimitRule{ .most = none / 2 - 1 },
    .drawing_words = LimitRule{ .least = 0, .most = none / 2 },
    .said = LimitRule.any,
    .blocks = LimitRule{ .most = none / shapes_per_block },
    .primitives = LimitRule{},
    .hit_areas = LimitRule.any,
};

pub const Pool = enum {
    descriptions,
    text_size,
    texts,
    glyphs,
    text_parts,
    keys,
    scrolls,
    paints,
    grids,
    drawings,
    drawing_words,
    view_depth,
    views,
    nodes,
    blocks,
    /// Clips inside clips. `scene.clip_depth_max` is its capacity.
    clips,
    primitives,
    hit_areas,
    /// The pixels of one shape of a drawing. `Ui.Options.drawings.raster` has its limits:
    /// `sheet_size`, and `strips_max` for one with many edges.
    drawing_sheet,
};

/// Why there is no new frame. The previous one stays, and nothing is tried again until something
/// changes. Only when the images and drawings of a frame become more `primitives` than the scene of
/// its window holds there is a frame, without those that did not fit (ADR 0086).
pub const Refusal = struct {
    /// The view that no longer fitted, which is not always the one that takes most.
    view: stdx.Handle,
    cause: union(enum) {
        full: Full,
        /// An element has a negative size, something that is not a number, or the like. See
        /// `numbers.zig`.
        wrong_number,
    },
};

pub const Full = struct {
    pool: Pool,
    capacity: u32,
    /// How many were needed when it gave up. The whole frame may need more.
    requested: u32,
};
