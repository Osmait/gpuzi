//! Turns a scene into pixels.

pub const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
pub const Frame = @import("frame_schedule.zig").Frame;
pub const Size = @import("frame_schedule.zig").Size;
pub const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
pub const swapchains_max = @import("frame_schedule.zig").swapchains_max;

test {
    _ = @import("frame_schedule.zig");
}
