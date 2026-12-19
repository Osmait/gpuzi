//! Takes the place of a window where there is no GPU. It keeps the last frame instead of drawing.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Frame = @import("frame_schedule.zig").Frame;
const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
const Size = @import("frame_schedule.zig").Size;
const assert = stdx.assert;

pub const Recorder = struct {
    schedule: FrameSchedule,
    primitives: []scene.Primitive,
    count: u32 = 0,
    size: Size = .{ .width = 0, .height = 0 },
    frame_count: u32 = 0,
    recovery_count: u32 = 0,
    /// What goes wrong with the next frames, and with how many.
    trouble: Trouble = .window_changes,
    trouble_count: u32 = 0,

    pub const Started = Frame;
    pub const Trouble = enum {
        /// Too late for the frame to be seen.
        window_changes,
        device_lost,
        /// The frame is on its way when it happens, so nobody says it yet.
        device_lost_later,
    };

    pub fn init(allocator: std.mem.Allocator, size: Size, primitives_max: u32) !Recorder {
        assert(primitives_max > 0);
        return .{
            .schedule = .init(size),
            .primitives = try allocator.alloc(scene.Primitive, primitives_max),
        };
    }

    pub fn deinit(recorder: *Recorder, allocator: std.mem.Allocator) void {
        allocator.free(recorder.primitives);
        recorder.* = undefined;
    }

    pub fn resize(recorder: *Recorder, size: Size) void {
        recorder.schedule.resize(size);
    }

    pub fn taken(recorder: *Recorder) void {
        recorder.schedule.taken();
    }

    pub fn start(recorder: *Recorder) !?Started {
        _ = try recorder.check();
        // Recover, create a swapchain and draw.
        for (0..3) |_| switch (recorder.schedule.next()) {
            .wait => return null,
            .draw => |frame| return frame,
            .give_up => return error.DeviceLost,
            .recover => {
                recorder.schedule.recovery_started();
                recorder.schedule.recovered();
                recorder.recovery_count += 1;
            },
            .create_swapchain => |request| {
                recorder.schedule.swapchain_created(request.index);
                // With nothing in progress, the old one ends here.
                while (recorder.schedule.reclaim()) |_| {}
            },
        };
        return null;
    }

    pub fn is_rendering(recorder: *const Recorder) bool {
        return recorder.schedule.is_rendering();
    }

    /// The only frame that is still being drawn here is one that will never end.
    pub fn check(recorder: *Recorder) !bool {
        if (recorder.schedule.is_rendering()) recorder.schedule.device_lost();
        return !recorder.schedule.lost;
    }

    pub fn finish(
        recorder: *Recorder,
        frame: Started,
        _: scene.Color,
        content: []const scene.Primitive,
    ) !bool {
        assert(content.len <= recorder.primitives.len);
        @memcpy(recorder.primitives[0..content.len], content);
        recorder.count = @intCast(content.len);
        recorder.size = recorder.schedule.window;
        recorder.schedule.submitted(frame);
        if (recorder.trouble_count > 0) {
            recorder.trouble_count -= 1;
            switch (recorder.trouble) {
                .window_changes => {
                    recorder.give_back(frame);
                    recorder.schedule.swapchain_stale();
                    return false;
                },
                .device_lost => {
                    recorder.schedule.device_lost();
                    return false;
                },
                .device_lost_later => return true,
            }
        }
        recorder.give_back(frame);
        recorder.frame_count += 1;
        return true;
    }

    fn give_back(recorder: *Recorder, frame: Frame) void {
        recorder.schedule.rendered(frame.slot);
        recorder.schedule.released(frame.swapchain);
    }

    pub fn take_duration_ns(_: *Recorder) ?u64 {
        return null;
    }

    pub fn items(recorder: *const Recorder) []const scene.Primitive {
        return recorder.primitives[0..recorder.count];
    }
};
