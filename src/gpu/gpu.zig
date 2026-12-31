//! Turns a scene into pixels.

const system = @import("system.zig");

pub const Damage = @import("damage.zig").Damage;
pub const ShownScene = @import("shown_scene.zig").ShownScene;
pub const Device = system.Device;
pub const Bitmap = @import("glyphs.zig").Bitmap;
pub const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
pub const Frame = @import("frame_schedule.zig").Frame;
pub const Glyph = @import("atlas.zig").Entry;
pub const GlyphKind = @import("glyphs.zig").Kind;
pub const GlyphUse = @import("glyphs.zig").Use;
pub const Glyphs = @import("glyphs.zig").Glyphs;
pub const glyph_limit_rules = @import("glyphs.zig").limit_rules;
pub const KeptCommands = @import("kept_commands.zig").KeptCommands;
pub const Loader = system.Loader;
pub const Offscreen = system.Offscreen;
pub const Painter = @import("painter.zig").Painter;
pub const Picture = system.Picture;
pub const PipelineMaker = system.PipelineMaker;
pub const PopupDraw = @import("popups.zig").PopupDraw;
pub const Recorder = @import("recorder.zig").Recorder;
pub const Renderer = system.Renderer;
pub const Size = @import("frame_schedule.zig").Size;
pub const Videos = @import("videos.zig").Videos;
pub const VideoSet = @import("videos.zig").VideoSet;
pub const VideoTexels = @import("videos.zig").Texels;
pub const Window = system.Window;
pub const SaidCommands = @import("kept_commands.zig").Said;
pub const atlas_tile_side = @import("atlas.zig").tile_side;
pub const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
pub const has_vulkan = system.has_vulkan;
pub const system_loader = system.loader;
pub const kept_commands_max = @import("kept_commands.zig").kept_max;
pub const popups_max = @import("popups.zig").popups_max;
pub const video_bit = @import("videos.zig").bit;
pub const recoveries_max = @import("frame_schedule.zig").recoveries_max;
pub const swapchains_max = @import("frame_schedule.zig").swapchains_max;

test {
    _ = @import("atlas.zig");
    _ = @import("damage.zig");
    _ = @import("frame_schedule.zig");
    _ = @import("glyphs.zig");
    _ = @import("image_set.zig");
    _ = @import("shown_scene.zig");
    _ = @import("kept_commands.zig");
    _ = @import("painter.zig");
    _ = @import("picture_pixels.zig");
    _ = @import("popups.zig");
    _ = @import("recorder.zig");
    _ = @import("videos.zig");
    _ = system;
}
