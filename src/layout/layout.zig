//! Works out where every box goes. It owns no tree: whoever owns it passes the links and styles by
//! index, and reads the results back.
//!
//! Nothing here can fail or allocate after `init`, so a frame may lay out while it commits.

pub const Align = @import("style.zig").Align;
pub const AlignContent = @import("style.zig").AlignContent;
pub const Cells = @import("style.zig").Cells;
pub const Direction = @import("style.zig").Direction;
pub const Edges = @import("style.zig").Edges;
pub const Engine = @import("engine.zig").Engine;
pub const Grid = @import("grid.zig").Grid;
pub const Grids = @import("tree.zig").Grids;
pub const Insets = @import("style.zig").Insets;
pub const Justify = @import("style.zig").Justify;
pub const Leaves = @import("tree.zig").Leaves;
pub const Length = @import("style.zig").Length;
pub const PackedStyle = @import("packed_style.zig").PackedStyle;
pub const Position = @import("style.zig").Position;
pub const Range = @import("style.zig").Range;
pub const Rect = @import("style.zig").Rect;
pub const Sides = @import("style.zig").Sides;
pub const Size = @import("style.zig").Size;
pub const Style = @import("style.zig").Style;
pub const Template = @import("grid.zig").Template;
pub const Track = @import("grid.zig").Track;
pub const tracks_max = @import("grid.zig").tracks_max;
pub const Tree = @import("tree.zig").Tree;
pub const extent_max = @import("style.zig").extent_max;
pub const none = @import("tree.zig").none;

test {
    _ = @import("aspect_tests.zig");
    _ = @import("browser_cases.zig");
    _ = @import("engine.zig");
    _ = @import("flex.zig");
    _ = @import("grid.zig");
    _ = @import("grid_cases.zig");
    _ = @import("packed_style.zig");
    _ = @import("style.zig");
    _ = @import("tests.zig");
}
