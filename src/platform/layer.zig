//! A surface that is part of the desktop instead of a window, such as a bar (ADR 0024). Only who
//! says the size and how it closes are different. The rest is in `wayland.zig`.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const Geometry = @import("event.zig").Geometry;
const Size = @import("event.zig").Size;
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;
const assert = stdx.assert;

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

    /// The edges that hold it. A side without a size needs both of its edges.
    fn anchor(layer: *const Layer) zwlr.LayerSurfaceV1.Anchor {
        const wide = layer.size.width == 0;
        const tall = layer.size.height == 0;
        return .{
            .top = tall or layer.edge == .top,
            .bottom = tall or layer.edge == .bottom,
            .left = wide or layer.edge == .left,
            .right = wide or layer.edge == .right,
        };
    }
};

/// Asks for everything at once. It takes effect with the first commit of `surface`.
pub fn create_surface(
    shell: *zwlr.LayerShellV1,
    surface: *wl.Surface,
    output: ?*wl.Output,
    options: struct { layer: Layer, name: [*:0]const u8 },
) !*zwlr.LayerSurfaceV1 {
    const layer = options.layer;
    assert(layer.size.width <= Geometry.side_max);
    assert(layer.size.height <= Geometry.side_max);
    if (layer.reserved) |reserved| assert(reserved <= Geometry.side_max);
    const depth: zwlr.LayerShellV1.Layer = switch (layer.depth) {
        .background => .background,
        .bottom => .bottom,
        .top => .top,
        .overlay => .overlay,
    };
    const result = try shell.getLayerSurface(surface, output, depth, options.name);
    result.setSize(layer.size.width, layer.size.height);
    result.setAnchor(layer.anchor());
    result.setExclusiveZone(if (layer.reserved) |reserved| @intCast(reserved) else -1);
    const margin = layer.margin;
    result.setMargin(margin.top, margin.right, margin.bottom, margin.left);
    result.setKeyboardInteractivity(switch (layer.keyboard) {
        .none => .none,
        .on_demand => .on_demand,
        .exclusive => .exclusive,
    });
    return result;
}

test "layer: a side without a size holds on to both of its edges" {
    const bar: Layer = .{ .size = .{ .width = 0, .height = 32 } };
    const Anchor = zwlr.LayerSurfaceV1.Anchor;
    const bar_anchor: Anchor = .{ .top = true, .left = true, .right = true };
    try std.testing.expectEqual(bar_anchor, bar.anchor());
    const dock: Layer = .{ .edge = .left, .size = .{ .width = 40, .height = 200 } };
    try std.testing.expectEqual(Anchor{ .left = true }, dock.anchor());
    const paper: Layer = .{ .edge = .bottom, .size = .{ .width = 0, .height = 0 } };
    const all: Anchor = .{ .top = true, .bottom = true, .left = true, .right = true };
    try std.testing.expectEqual(all, paper.anchor());
}
