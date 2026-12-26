//! Decides when a frame may start, which buffer it may write and when a swapchain may be
//! destroyed. It only keeps the books, so the simulator can drive it without a GPU.
//!
//! Three things are heard about a frame after it is submitted: the GPU finished drawing it
//! (`rendered`), the compositor took it (`taken`) and its image was given back (`released`). They
//! come from different places, so nothing here may depend on their order.
//!
//! The device may be lost at any moment (A13). Then everything that lived in it is forgotten. Only
//! the compositor still owes an answer for the frames it has not taken.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Also the most that may wait for the compositor. ADR 0002 says why it sets the pace.
pub const frames_in_flight = 2;
pub const swapchains_max = 8;
/// Recoveries in a row without one finished frame between them. A device that only works for an
/// instant counts as one that does not work.
pub const recoveries_max = 3;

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
    create_swapchain: struct { index: u32, old: ?u32, size: Size },
    /// Answer with `submitted`, or with `swapchain_stale` if it could not be drawn.
    draw: Frame,
    /// The device is lost. Say `recovery_started`, create everything again and say `recovered`.
    recover,
    /// The device was lost too many times in a row.
    give_up,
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
    /// The longest side of an image, when the window can show only a part of it. Null when it
    /// shows all of it, and then each size needs its own images.
    side_max: ?u32 = null,
    /// The window changed its size once, so it will probably do it again.
    has_resized: bool = false,
    /// The next frame needs other images, though these have a size that is right.
    is_replaced: bool = false,
    swapchains: [swapchains_max]Swapchain = @splat(.{}),
    current: ?u32 = null,
    /// The swapchain that each slot is drawing to, until the GPU finishes.
    slots: [frames_in_flight]?u32 = @splat(null),
    slot_next: u32 = 0,
    waiting_count: u32 = 0,
    lost: bool = false,
    /// Since the GPU last finished a frame.
    recovery_count: u32 = 0,

    pub fn init(window: Size) FrameSchedule {
        return .{ .window = window };
    }

    pub fn resize(schedule: *FrameSchedule, window: Size) void {
        if (schedule.current != null and !std.meta.eql(schedule.window, window)) {
            schedule.has_resized = true;
        }
        schedule.window = window;
    }

    /// The images have to be of another kind. A frame that started may still use the ones of now.
    pub fn replace(schedule: *FrameSchedule) void {
        schedule.is_replaced = schedule.current != null;
    }

    /// What to do now to show a new frame. Asking again without doing it gives the same answer.
    pub fn next(schedule: *const FrameSchedule) Step {
        // Before anything else, because the rest talks about things that no longer exist.
        if (schedule.lost) {
            return if (schedule.recovery_count < recoveries_max) .recover else .give_up;
        }
        if (schedule.window.is_empty()) return .wait;
        // Waiting first, so a fast resize does not create swapchains that nobody will see.
        if (schedule.waiting_count == frames_in_flight) return .wait;
        if (schedule.slots[schedule.slot_next] != null) return .wait;
        if (schedule.current) |index| {
            if (!schedule.is_replaced and schedule.fits(schedule.swapchains[index].size)) {
                return .{ .draw = .{ .slot = schedule.slot_next, .swapchain = index } };
            }
        }
        for (schedule.swapchains, 0..) |swapchain, index| {
            if (swapchain.state != .free) continue;
            return .{ .create_swapchain = .{
                .index = @intCast(index),
                .old = schedule.current,
                .size = schedule.image_size(),
            } };
        }
        return .wait;
    }

    /// Creating images takes longer than drawing them, so while somebody pulls from a corner they
    /// have room for the next sizes (ADR 0034). Most windows never change, and get no more than
    /// what they need.
    fn image_size(schedule: *const FrameSchedule) Size {
        const window = schedule.window;
        const side_max = schedule.side_max orelse return window;
        if (!schedule.has_resized) return window;
        return .{
            .width = @max(window.width, @min(side_max, with_room(window.width))),
            .height = @max(window.height, @min(side_max, with_room(window.height))),
        };
    }

    /// Whether an image is enough for the window, and not so large that it wastes memory.
    fn fits(schedule: *const FrameSchedule, image: Size) bool {
        const window = schedule.window;
        if (schedule.side_max == null) return std.meta.eql(image, window);
        if (image.width < window.width or image.height < window.height) return false;
        return image.width <= with_room(window.width) + 2 * room_step(window.width) and
            image.height <= with_room(window.height) + 2 * room_step(window.height);
    }

    pub fn swapchain_created(schedule: *FrameSchedule, index: u32) void {
        assert(!schedule.lost);
        assert(!schedule.window.is_empty());
        assert(schedule.swapchains[index].state == .free);
        assert(schedule.swapchains[index].frames_held == 0);
        schedule.retire_current();
        schedule.swapchains[index] = .{ .state = .current, .size = schedule.image_size() };
        schedule.current = index;
    }

    /// Vulkan retires the old swapchain even when it cannot create the new one.
    pub fn swapchain_failed(schedule: *FrameSchedule) void {
        schedule.retire_current();
    }

    /// The window no longer accepts the current swapchain, whatever its size. It is still the one
    /// of its surface, until another one takes its place.
    pub fn swapchain_stale(schedule: *FrameSchedule) void {
        schedule.replace();
    }

    fn retire_current(schedule: *FrameSchedule) void {
        const index = schedule.current orelse return;
        assert(schedule.swapchains[index].state == .current);
        schedule.swapchains[index].state = .retired;
        schedule.current = null;
        schedule.is_replaced = false;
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
        // The device works. Asking for less would let one that dies on every frame go on forever.
        schedule.recovery_count = 0;
    }

    /// Whether the GPU still works on some frame, which is when it can be lost unnoticed.
    pub fn is_rendering(schedule: *const FrameSchedule) bool {
        for (schedule.slots) |slot| if (slot != null) return true;
        return false;
    }

    /// Some call said so. From here until `recovered` nothing may be drawn.
    pub fn device_lost(schedule: *FrameSchedule) void {
        schedule.lost = true;
    }

    /// Before trying, so that a recovery that fails counts too.
    pub fn recovery_started(schedule: *FrameSchedule) void {
        assert(schedule.lost);
        assert(schedule.recovery_count < recoveries_max);
        schedule.recovery_count += 1;
    }

    /// Everything was created again, and nothing of what existed before is left. The caller says
    /// the `side_max` of the new device.
    pub fn recovered(schedule: *FrameSchedule) void {
        assert(schedule.lost);
        schedule.* = .{
            .window = schedule.window,
            .waiting_count = schedule.waiting_count,
            .recovery_count = schedule.recovery_count,
        };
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
        // The recovery destroys all of them, whoever used them.
        if (schedule.lost) return null;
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

/// At most a quarter of the side, unless it is a short one.
fn room_step(side: u32) u32 {
    assert(side > 0);
    const power = std.math.ceilPowerOfTwoAssert(u32, side);
    return @max(64, power / 8);
}

fn with_room(side: u32) u32 {
    return std.mem.alignForward(u32, side, room_step(side));
}

test "frame schedule: a window that grows little by little creates images a few times" {
    const steps = 80;
    for ([_]?u32{ null, 2_000 }, [_]u32{ steps, 5 }) |side_max, created_max| {
        var schedule: FrameSchedule = .init(.{ .width = 640, .height = 480 });
        schedule.side_max = side_max;
        var created_count: u32 = 0;
        for (0..steps) |step| {
            const more: u32 = @intCast(step * 8);
            schedule.resize(.{ .width = 640 + more, .height = 480 });
            switch (schedule.next()) {
                .draw => {},
                .create_swapchain => |request| {
                    // The first images are for a window that nobody has touched.
                    if (created_count == 0) try std.testing.expectEqual(640, request.size.width);
                    try std.testing.expect(request.size.width >= 640 + more);
                    try std.testing.expect(request.size.width <= side_max orelse 640 + more);
                    schedule.swapchain_created(request.index);
                    while (schedule.reclaim()) |_| {}
                    created_count += 1;
                },
                else => return error.TestUnexpectedResult,
            }
        }
        try std.testing.expect(created_count <= created_max);
        try std.testing.expect(created_count > 1);
    }
}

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

test "frame schedule: a lost device is recovered a few times, and then no more" {
    var schedule: FrameSchedule = .init(.{ .width = 1, .height = 1 });
    schedule.swapchain_created(schedule.next().create_swapchain.index);
    schedule.submitted(schedule.next().draw);
    for (0..recoveries_max) |_| {
        schedule.device_lost();
        try std.testing.expectEqual(.recover, std.meta.activeTag(schedule.next()));
        schedule.recovery_started();
        schedule.recovered();
        // The frame that the compositor had not taken is still on its way.
        try std.testing.expectEqual(1, schedule.waiting_count);
        try std.testing.expect(!schedule.is_rendering());
    }
    schedule.device_lost();
    try std.testing.expectEqual(.give_up, std.meta.activeTag(schedule.next()));
}

test "frame schedule: one finished frame forgives the losses before it" {
    var schedule: FrameSchedule = .init(.{ .width = 1, .height = 1 });
    schedule.device_lost();
    schedule.recovery_started();
    schedule.recovered();
    schedule.swapchain_created(schedule.next().create_swapchain.index);
    const frame = schedule.next().draw;
    schedule.submitted(frame);
    try std.testing.expectEqual(1, schedule.recovery_count);
    schedule.rendered(frame.slot);
    try std.testing.expectEqual(0, schedule.recovery_count);
}
