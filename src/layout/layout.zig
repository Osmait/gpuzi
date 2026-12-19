//! Works out where every box goes. It owns no tree: whoever owns it passes the links and styles by
//! index, and reads the results back.
//!
//! Nothing here can fail or allocate after `init`, so a frame may lay out while it commits.

pub const Align = @import("style.zig").Align;
pub const AlignContent = @import("style.zig").AlignContent;
pub const Direction = @import("style.zig").Direction;
pub const Edges = @import("style.zig").Edges;
pub const Engine = @import("engine.zig").Engine;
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
pub const Tree = @import("tree.zig").Tree;
pub const extent_max = @import("style.zig").extent_max;
pub const none = @import("tree.zig").none;

test {
    _ = @import("browser_cases.zig");
    _ = @import("engine.zig");
    _ = @import("flex.zig");
    _ = @import("packed_style.zig");
    _ = @import("style.zig");
    _ = @import("tests.zig");
}
