//! Makes the pipeline of a window in a thread, while the app describes and draws its first view.
//! The driver takes long for it, and needs nothing from us meanwhile (ADR 0073).

const std = @import("std");
const vk = @import("vulkan");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const create_pipeline = @import("pipeline.zig").create_pipeline;
const assert = stdx.assert;

pub const PipelineMaker = struct {
    /// Not null from `start` to `wait`.
    task: ?Task = null,
    /// Null when there is none to have, and then `wait` does the work.
    thread: ?std.Thread = null,
    /// Written by the thread, and read when it ended.
    made: Made = undefined,

    pub const Made = @typeInfo(@TypeOf(create_pipeline)).@"fn".return_type.?;

    const Task = struct {
        device: *const Device,
        layout: vk.PipelineLayout,
        format: vk.Format,
        smoothing: stdx.Smoothing,
        narrows: bool,

        fn work(task: Task) Made {
            const device = task.device;
            const smoothing = task.smoothing;
            return create_pipeline(device, task.layout, task.format, smoothing, task.narrows);
        }
    };

    /// False when it is busy with another window. The maker, the device and the layout stay where
    /// they are until `wait`.
    pub fn start(
        maker: *PipelineMaker,
        device: *const Device,
        layout: vk.PipelineLayout,
        format: vk.Format,
        smoothing: stdx.Smoothing,
        narrows: bool,
    ) bool {
        assert(layout != .null);
        if (maker.task != null) return false;
        assert(maker.thread == null);
        const task: Task = .{
            .device = device,
            .layout = layout,
            .format = format,
            .smoothing = smoothing,
            .narrows = narrows,
        };
        maker.task = task;
        if (device.options.in_threads) {
            // Without a thread the app still starts, only later.
            maker.thread = std.Thread.spawn(.{}, work, .{ maker, task }) catch null;
        }
        return true;
    }

    /// Once for each `start` that said true.
    pub fn wait(maker: *PipelineMaker) Made {
        const task = maker.task.?;
        maker.task = null;
        const thread = maker.thread orelse return task.work();
        thread.join();
        maker.thread = null;
        return maker.made;
    }

    fn work(maker: *PipelineMaker, task: Task) void {
        maker.made = task.work();
    }
};
