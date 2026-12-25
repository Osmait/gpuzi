//! What a renderer without a window does the same way with Vulkan and with Metal.

const scene = @import("scene");

/// Starts the frame, unless the caller already did to ask for glyphs, and waits for its pixels.
pub fn draw_at_once(
    offscreen: anytype,
    background: scene.Color,
    content: []const scene.Primitive,
) ![]const u8 {
    const slot = if (offscreen.glyphs.is_building) offscreen.slot_next else offscreen.start();
    try offscreen.submit(slot, background, content);
    return offscreen.wait(slot);
}
