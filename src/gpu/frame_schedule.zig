//! Decides when a frame may start, which buffer it may write and when a swapchain may be
//! destroyed. It only keeps the books, so the simulator can drive it without a GPU.
//!
//! Three things are heard about a frame after it is submitted: the GPU finished drawing it
//! (`rendered`), the compositor took it (`taken`) and its image was given back (`released`). They
//! come from different places, so nothing here may depend on their order.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Also the most that may wait for the compositor. ADR 0002 says why it sets the pace.
pub const frames_in_flight = 2;
pub const swapchains_max = 8;

pub const Size = struct {
    width: u32,
    height: u32,

    pub fn is_empty(size: Size) bool {
        return size.width == 0 or size.height == 0;
    }
};

pub const Frame = struct { slot: u32, swapchain: u32 };

pub const Step = union(enum) {
    /// Nothing to do until the window, the GPU or the compositor say something.
    wait,
    /// Answer with `swapchain_created` or `swapchain_failed`.
    create_swapchain: struct { index: u32, old: ?u32 },
    /// Answer with `submitted`, or with `swapchain_stale` if it could not be drawn.
    draw: Frame,
};

const Swapchain = struct {
    state: enum { free, current, retired } = .free,
    size: Size = .{ .width = 0, .height = 0 },
    /// Frames whose image the compositor has not given back.
    frames_held: u32 = 0,
    frames_rendering: u32 = 0,
};

pub const FrameSchedule = struct {
    window: Size,
    swapchains: [swapchains_max]Swapchain = @splat(.{}),
    current: ?u32 = null,
    /// The swapchain that each slot is drawing to, until the GPU finishes.
    slots: [frames_in_flight]?u32 = @splat(null),
    slot_next: u32 = 0,
    waiting_count: u32 = 0,

    pub fn init(window: Size) FrameSchedule {
        return .{ .window = window };
    }

    pub fn resize(schedule: *FrameSchedule, window: Size) void {
        schedule.window = window;
    }

    /// What to do now to show a new frame. Asking again without doing it gives the same answer.
    pub fn next(schedule: *const FrameSchedule) Step {
        if (schedule.window.is_empty()) return .wait;
        // Waiting first, so a fast resize does not create swapchains that nobody will see.
        if (schedule.waiting_count == frames_in_flight) return .wait;
        if (schedule.slots[schedule.slot_next] != null) return .wait;
        if (schedule.current) |index| {
            if (std.meta.eql(schedule.swapchains[index].size, schedule.window)) {
                return .{ .draw = .{ .slot = schedule.slot_next, .swapchain = index } };
            }
        }
        for (schedule.swapchains, 0..) |swapchain, index| {
            if (swapchain.state != .free) continue;
            const old = schedule.current;
            return .{ .create_swapchain = .{ .index = @intCast(index), .old = old } };
        }
        return .wait;
    }

    pub fn swapchain_created(schedule: *FrameSchedule, index: u32) void {
        assert(!schedule.window.is_empty());
        assert(schedule.swapchains[index].state == .free);
        assert(schedule.swapchains[index].frames_held == 0);
        schedule.retire_current();
        schedule.swapchains[index] = .{ .state = .current, .size = schedule.window };
        schedule.current = index;
    }

    /// Vulkan retires the old swapchain even when it cannot create the new one.
    pub fn swapchain_failed(schedule: *FrameSchedule) void {
        schedule.retire_current();
    }

    /// The window no longer accepts the current swapchain, whatever its size.
    pub fn swapchain_stale(schedule: *FrameSchedule) void {
        schedule.retire_current();
    }

    fn retire_current(schedule: *FrameSchedule) void {
        const index = schedule.current orelse return;
        assert(schedule.swapchains[index].state == .current);
        schedule.swapchains[index].state = .retired;
        schedule.current = null;
    }

    pub fn submitted(schedule: *FrameSchedule, frame: Frame) void {
        assert(frame.slot == schedule.slot_next);
        assert(frame.swapchain == schedule.current.?);
        assert(schedule.slots[frame.slot] == null);
        assert(schedule.waiting_count < frames_in_flight);
        schedule.slots[frame.slot] = frame.swapchain;
        schedule.slot_next = (frame.slot + 1) % frames_in_flight;
        schedule.waiting_count += 1;
        schedule.swapchains[frame.swapchain].frames_rendering += 1;
        schedule.swapchains[frame.swapchain].frames_held += 1;
    }

    /// The fence of the slot says that the GPU no longer reads its buffer.
    pub fn rendered(schedule: *FrameSchedule, slot: u32) void {
        const index = schedule.slots[slot].?;
        schedule.slots[slot] = null;
        schedule.swapchains[index].frames_rendering -= 1;
    }

    /// The compositor took a frame, or dropped it for a newer one.
    pub fn taken(schedule: *FrameSchedule) void {
        assert(schedule.waiting_count > 0);
        schedule.waiting_count -= 1;
    }

    /// The compositor no longer needs one image of this swapchain.
    pub fn released(schedule: *FrameSchedule, swapchain: u32) void {
        assert(schedule.swapchains[swapchain].state != .free);
        schedule.swapchains[swapchain].frames_held -= 1;
    }

    /// A swapchain that nobody uses any more. The caller destroys it before asking again.
    pub fn reclaim(schedule: *FrameSchedule) ?u32 {
        for (&schedule.swapchains, 0..) |*swapchain, index| {
            if (swapchain.state != .retired) continue;
            if (swapchain.frames_rendering > 0) continue;
            if (swapchain.frames_held > 0) continue;
            swapchain.* = .{};
            return @intCast(index);
        }
        return null;
    }
};

test "frame schedule: two frames may wait, and no more" {
    var schedule: FrameSchedule = .init(.{ .width = 10, .height = 10 });
    schedule.swapchain_created(schedule.next().create_swapchain.index);
    for (0..frames_in_flight) |_| {
        schedule.submitted(schedule.next().draw);
        schedule.rendered((schedule.slot_next + 1) % frames_in_flight);
    }
    try std.testing.expectEqual(.wait, std.meta.activeTag(schedule.next()));
    schedule.taken();
    try std.testing.expectEqual(.draw, std.meta.activeTag(schedule.next()));
}

test "frame schedule: a window without size draws nothing" {
    var schedule: FrameSchedule = .init(.{ .width = 0, .height = 10 });
    try std.testing.expectEqual(.wait, std.meta.activeTag(schedule.next()));
    schedule.resize(.{ .width = 1, .height = 1 });
    try std.testing.expectEqual(.create_swapchain, std.meta.activeTag(schedule.next()));
}
