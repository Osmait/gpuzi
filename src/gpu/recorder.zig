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
    /// To pretend that the window changed too late.
    loses_next: bool = false,

    pub const Started = Frame;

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
        const request = switch (recorder.schedule.next()) {
            .wait => return null,
            .draw => |frame| return frame,
            .create_swapchain => |request| request,
        };
        recorder.schedule.swapchain_created(request.index);
        // With nothing in progress, the old one ends here.
        while (recorder.schedule.reclaim()) |_| {}
        return switch (recorder.schedule.next()) {
            .wait, .create_swapchain => null,
            .draw => |frame| frame,
        };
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
        recorder.schedule.rendered(frame.slot);
        recorder.schedule.released(frame.swapchain);
        if (recorder.loses_next) {
            recorder.loses_next = false;
            recorder.schedule.swapchain_stale();
            return false;
        }
        recorder.frame_count += 1;
        return true;
    }

    pub fn take_duration_ns(_: *Recorder) ?u64 {
        return null;
    }

    pub fn items(recorder: *const Recorder) []const scene.Primitive {
        return recorder.primitives[0..recorder.count];
    }
};
