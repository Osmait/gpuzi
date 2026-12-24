//! A surface that is part of the desktop instead of a window, such as a bar (ADR 0024). Only who
//! says the size and how it closes are different. The rest is in `wayland.zig`.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const Geometry = @import("event.zig").Geometry;
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;
const assert = stdx.assert;

const Layer = stdx.Layer;

/// The edges that hold it. A side without a size needs both of its edges.
fn anchor_of(layer: *const Layer) zwlr.LayerSurfaceV1.Anchor {
    const wide = layer.size.width == 0;
    const tall = layer.size.height == 0;
    return .{
        .top = tall or layer.edge == .top,
        .bottom = tall or layer.edge == .bottom,
        .left = wide or layer.edge == .left,
        .right = wide or layer.edge == .right,
    };
}

/// Asks for everything at once. It takes effect with the first commit of `surface`.
pub fn create_surface(
    shell: *zwlr.LayerShellV1,
    surface: *wl.Surface,
    output: ?*wl.Output,
    options: struct { layer: Layer, name: [*:0]const u8 },
) !*zwlr.LayerSurfaceV1 {
    const layer = options.layer;
    const depth = depth_of(layer);
    const result = try shell.getLayerSurface(surface, output, depth, options.name);
    place(result, layer);
    return result;
}

/// Where it is and what it takes, from the next commit on. Its screen is the one that it has.
pub fn change(surface: *zwlr.LayerSurfaceV1, layer: Layer) void {
    surface.setLayer(depth_of(layer));
    place(surface, layer);
}

fn place(surface: *zwlr.LayerSurfaceV1, layer: Layer) void {
    assert(layer.size.width <= Geometry.side_max);
    assert(layer.size.height <= Geometry.side_max);
    if (layer.reserved) |reserved| assert(reserved <= Geometry.side_max);
    surface.setSize(layer.size.width, layer.size.height);
    surface.setAnchor(anchor_of(&layer));
    surface.setExclusiveZone(if (layer.reserved) |reserved| @intCast(reserved) else -1);
    const margin = layer.margin;
    surface.setMargin(margin.top, margin.right, margin.bottom, margin.left);
    surface.setKeyboardInteractivity(switch (layer.keyboard) {
        .none => .none,
        .on_demand => .on_demand,
        .exclusive => .exclusive,
    });
}

fn depth_of(layer: Layer) zwlr.LayerShellV1.Layer {
    return switch (layer.depth) {
        .background => .background,
        .bottom => .bottom,
        .top => .top,
        .overlay => .overlay,
    };
}

test "layer: a side without a size holds on to both of its edges" {
    const bar: Layer = .{ .size = .{ .width = 0, .height = 32 } };
    const Anchor = zwlr.LayerSurfaceV1.Anchor;
    const bar_anchor: Anchor = .{ .top = true, .left = true, .right = true };
    try std.testing.expectEqual(bar_anchor, anchor_of(&bar));
    const dock: Layer = .{ .edge = .left, .size = .{ .width = 40, .height = 200 } };
    try std.testing.expectEqual(Anchor{ .left = true }, anchor_of(&dock));
    const paper: Layer = .{ .edge = .bottom, .size = .{ .width = 0, .height = 0 } };
    const all: Anchor = .{ .top = true, .bottom = true, .left = true, .right = true };
    try std.testing.expectEqual(all, anchor_of(&paper));
}
