//! What an app says of a surface that is part of the desktop. It is here because a view asks for
//! one, and the layer of the views does not know the desktop.

const Size = @import("window.zig").Size;

pub const Layer = struct {
    edge: Edge = .top,
    /// In units of the app. Zero reaches from edge to edge. When it does not, the surface is in
    /// the middle of its edge.
    size: Size,
    margin: Margin = .{},
    /// How much of the edge windows leave free, with the margin in it. Null also ignores what
    /// others have reserved, as a wallpaper does.
    reserved: ?u32 = 0,
    depth: Depth = .top,
    keyboard: Keyboard = .none,
    /// As the compositor calls it, such as "DP-1". Null lets the compositor choose.
    output: ?[]const u8 = null,

    pub const Edge = enum { top, bottom, left, right };
    /// Windows are between `bottom` and `top`.
    pub const Depth = enum { background, bottom, top, overlay };
    pub const Keyboard = enum {
        none,
        /// When the user clicks on it, as with a window.
        on_demand,
        /// Always, and nobody else gets the keys.
        exclusive,
    };
    pub const Margin = struct { top: u16 = 0, right: u16 = 0, bottom: u16 = 0, left: u16 = 0 };
};
