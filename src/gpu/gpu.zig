//! Turns a scene into pixels.

pub const Device = @import("device.zig").Device;
pub const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
pub const Frame = @import("frame_schedule.zig").Frame;
pub const Loader = @import("device.zig").Loader;
pub const Offscreen = @import("offscreen.zig").Offscreen;
pub const Recorder = @import("recorder.zig").Recorder;
pub const Renderer = @import("renderer.zig").Renderer;
pub const Size = @import("frame_schedule.zig").Size;
pub const Window = @import("window.zig").Window;
pub const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
pub const recoveries_max = @import("frame_schedule.zig").recoveries_max;
pub const swapchains_max = @import("frame_schedule.zig").swapchains_max;

test {
    _ = @import("device.zig");
    _ = @import("frame_schedule.zig");
    _ = @import("offscreen.zig");
    _ = @import("pipeline.zig");
    _ = @import("recorder.zig");
    _ = @import("renderer.zig");
    _ = @import("window.zig");
}
