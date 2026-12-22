//! Turns a scene into pixels.

pub const Device = @import("device.zig").Device;
pub const Bitmap = @import("glyphs.zig").Bitmap;
pub const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
pub const Frame = @import("frame_schedule.zig").Frame;
pub const Glyph = @import("atlas.zig").Entry;
pub const GlyphKind = @import("glyphs.zig").Kind;
pub const GlyphUse = @import("glyphs.zig").Use;
pub const Glyphs = @import("glyphs.zig").Glyphs;
pub const KeptCommands = @import("kept_commands.zig").KeptCommands;
pub const Loader = @import("device.zig").Loader;
pub const Offscreen = @import("offscreen.zig").Offscreen;
pub const PipelineMaker = @import("pipeline_maker.zig").PipelineMaker;
pub const PopupDraw = @import("popups.zig").PopupDraw;
pub const Recorder = @import("recorder.zig").Recorder;
pub const Renderer = @import("renderer.zig").Renderer;
pub const Size = @import("frame_schedule.zig").Size;
pub const Window = @import("window.zig").Window;
pub const SaidCommands = @import("kept_commands.zig").Said;
pub const atlas_tile_side = @import("atlas.zig").tile_side;
pub const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
pub const kept_commands_max = @import("kept_commands.zig").kept_max;
pub const popups_max = @import("popups.zig").popups_max;
pub const recoveries_max = @import("frame_schedule.zig").recoveries_max;
pub const swapchains_max = @import("frame_schedule.zig").swapchains_max;

test {
    _ = @import("atlas.zig");
    _ = @import("device.zig");
    _ = @import("frame_schedule.zig");
    _ = @import("glyph_textures.zig");
    _ = @import("glyphs.zig");
    _ = @import("kept_commands.zig");
    _ = @import("offscreen.zig");
    _ = @import("pipeline.zig");
    _ = @import("pipeline_maker.zig");
    _ = @import("popups.zig");
    _ = @import("recorder.zig");
    _ = @import("renderer.zig");
    _ = @import("window.zig");
}
