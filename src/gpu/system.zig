//! The one place where this layer chooses what it draws with: Vulkan, or Metal on a Mac. The
//! books of the frames and of the glyphs are above both.

const builtin = @import("builtin");

/// Whether somebody has to say where the driver of Vulkan is.
pub const has_vulkan = builtin.os.tag != .macos;

/// Whether the windows are of Windows, and not of Wayland or X11.
pub const is_windows = builtin.os.tag == .windows;

extern fn vkGetInstanceProcAddr() callconv(.c) void;
fn nobody() callconv(.c) void {}

/// Where the driver of Vulkan is found. Without Vulkan nobody asks.
pub const loader: Loader = if (is_windows)
    @ptrCast(&@import("vulkan_dll.zig").get)
else if (has_vulkan)
    @ptrCast(&vkGetInstanceProcAddr)
else
    &nobody;

const device_zig = if (has_vulkan) @import("device.zig") else @import("metal/device.zig");

pub const Device = device_zig.Device;
pub const Loader = device_zig.Loader;

pub const Offscreen = if (has_vulkan)
    @import("offscreen.zig").Offscreen
else
    @import("metal/offscreen.zig").Offscreen;

pub const Picture = if (has_vulkan)
    @import("picture.zig").Picture
else
    @import("metal/picture.zig").Picture;

pub const PipelineMaker = if (has_vulkan)
    @import("pipeline_maker.zig").PipelineMaker
else
    @import("metal/renderer.zig").PipelineMaker;

pub const Renderer = if (has_vulkan)
    @import("renderer.zig").Renderer
else
    @import("metal/renderer.zig").Renderer;

pub const Window = if (has_vulkan)
    @import("window.zig").Window
else
    @import("metal/window.zig").Window;

test {
    if (is_windows) _ = @import("vulkan_dll.zig");
    if (has_vulkan) {
        _ = @import("device.zig");
        _ = @import("glyph_textures.zig");
        _ = @import("offscreen.zig");
        _ = @import("picture.zig");
        _ = @import("pipeline.zig");
        _ = @import("pipeline_maker.zig");
        _ = @import("renderer.zig");
        _ = @import("video_textures.zig");
        _ = @import("window.zig");
    } else {
        _ = @import("metal/device.zig");
        _ = @import("metal/offscreen.zig");
        _ = @import("metal/picture.zig");
        _ = @import("metal/picture_test.zig");
        _ = @import("metal/popups.zig");
        _ = @import("metal/renderer.zig");
        _ = @import("metal/popup_test.zig");
        _ = @import("metal/taller_test.zig");
        _ = @import("metal/video_test.zig");
        _ = @import("metal/video_textures.zig");
        _ = @import("metal/window.zig");
    }
}
