//! Drives `gpu.FrameSchedule` against a GPU and a compositor that remember who is using what. They
//! share no code with the schedule: each one only knows its own frames. Their messages arrive in
//! any order, because Wayland does not promise that a frame it took had finished drawing.

const std = @import("std");
const stdx = @import("stdx");
const gpu = @import("gpu");

pub const GpuSystem = struct {
    pub const name = "gpu";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "buffer_waits_for_fence",
        "swapchain_lifetime",
        "two_frames_pending",
        "device_lost_recovers",
    };
    pub const Event = union(enum) {
        draw,
        resize: gpu.Size,
        gpu_finishes,
        compositor_takes,
        compositor_drops,
        compositor_releases,
        reclaim,
        creation_fails,
        swapchain_turns_stale,
        /// Some call says that the device is gone, and everything it had goes with it.
        device_lost,
        /// The same, while a frame that the compositor was promised was on its way to the GPU.
        device_lost_while_drawing,
        /// The device is lost again before everything was created.
        recovery_fails,
        /// Everything in progress ends. Afterwards drawing has to be possible.
        settle,
    };
    pub const Options = struct { window: gpu.Size };
    pub const Situation = enum {
        waited_for_gpu,
        taken_while_drawing,
        waited_for_compositor,
        waited_for_swapchain,
        window_without_size,
        retired_while_drawing,
        retired_while_shown,
        creation_failed,
        stale,
        reclaimed,
        recovered,
        recovery_failed,
        recovered_with_frame_waiting,
        gave_up,
    };

    /// Attempts in a row before saying that there is no device. Written here again on purpose.
    const attempts_max = 3;
    /// For a frame whose swapchain no longer exists.
    const gone = std.math.maxInt(u32);

    const Frame = struct {
        slot: u32,
        swapchain: u32,
        drawing: bool = true,
        /// A frame is waiting, then on screen or dropped, and then gone.
        place: enum { waiting, shown, dropped, gone } = .waiting,

        fn in_use(frame: Frame) bool {
            return frame.drawing or frame.place != .gone;
        }
    };

    schedule: gpu.FrameSchedule,
    window: gpu.Size,
    frames: std.ArrayList(Frame) = .empty,
    /// The size of each swapchain that exists.
    swapchains: [gpu.swapchains_max]?gpu.Size = @splat(null),
    newest: ?u32 = null,
    lost: bool = false,
    /// Since the GPU last finished a frame.
    attempt_count: u32 = 0,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .window = random_size(prng) };
    }

    fn random_size(prng: *stdx.Prng) gpu.Size {
        if (prng.chance(5)) return .{ .width = 0, .height = prng.below(3) };
        return .{ .width = prng.between(1, 4), .height = prng.between(1, 4) };
    }

    pub fn init(
        _: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !GpuSystem {
        return .{
            .schedule = .init(options.window),
            .window = options.window,
            .situations = situations,
        };
    }

    pub fn random_event(_: *const GpuSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(100)) {
            0...32 => .draw,
            33 => .device_lost,
            34 => if (prng.chance(50)) .device_lost_while_drawing else .recovery_fails,
            35...49 => .{ .resize = random_size(prng) },
            50...62 => .gpu_finishes,
            63...74 => .compositor_takes,
            75...77 => .compositor_drops,
            78...86 => .compositor_releases,
            87...94 => .reclaim,
            95...96 => .creation_fails,
            97...98 => .swapchain_turns_stale,
            else => .settle,
        };
    }

    pub fn simpler(event: Event) ?Event {
        const one: gpu.Size = .{ .width = 1, .height = 1 };
        return switch (event) {
            .resize => |size| if (std.meta.eql(size, one)) null else .{ .resize = one },
            else => null,
        };
    }

    pub fn apply(system: *GpuSystem, arena: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .draw => try system.draw(arena, .works),
            .creation_fails, .recovery_fails => try system.draw(arena, .fails),
            .device_lost => system.lose_device(),
            .device_lost_while_drawing => {
                if (system.schedule.next() == .draw) try system.draw(arena, .works);
                system.lose_device();
            },
            .resize => |size| {
                system.window = size;
                system.schedule.resize(size);
            },
            .gpu_finishes => _ = system.gpu_finishes(),
            .compositor_takes => _ = system.compositor_takes(.shown),
            .compositor_drops => _ = system.compositor_takes(.dropped),
            .compositor_releases => _ = system.compositor_releases(),
            .reclaim => _ = try system.reclaim(),
            .swapchain_turns_stale => if (system.newest != null) {
                system.schedule.swapchain_stale();
                system.newest = null;
                system.situations.getPtr(.stale).* += 1;
            },
            .settle => try system.settle(),
        }
        var alive: u64 = 0;
        for (system.swapchains) |swapchain| alive = alive * 2 + @intFromBool(swapchain != null);
        return alive << 32 | system.schedule.waiting_count;
    }

    fn draw(
        system: *GpuSystem,
        arena: std.mem.Allocator,
        creation: enum { works, fails },
    ) !void {
        switch (system.schedule.next()) {
            .wait => return system.explain_wait(),
            .recover => return system.recover(creation == .works),
            .give_up => return system.give_up(),
            .create_swapchain => |request| {
                if (system.lost) return error.UsedLostDevice;
                if (system.window.is_empty()) return error.SwapchainWithoutSize;
                if (system.swapchains[request.index] != null) return error.SwapchainOverwritten;
                if (!std.meta.eql(request.old, system.newest)) return error.WrongOldSwapchain;
                if (creation == .fails) {
                    system.newest = null;
                    system.schedule.swapchain_failed();
                    system.situations.getPtr(.creation_failed).* += 1;
                    return;
                }
                system.swapchains[request.index] = system.window;
                system.newest = request.index;
                system.schedule.swapchain_created(request.index);
                system.note_retired(request.old);
            },
            .draw => |frame| {
                try system.check_draw(frame);
                try system.frames.append(arena, .{
                    .slot = frame.slot,
                    .swapchain = frame.swapchain,
                });
                system.schedule.submitted(frame);
            },
        }
    }

    fn check_draw(system: *const GpuSystem, frame: gpu.Frame) !void {
        if (system.lost) return error.UsedLostDevice;
        const size = system.swapchains[frame.swapchain] orelse return error.DrewWithoutSwapchain;
        if (!std.meta.eql(size, system.window)) return error.DrewWithWrongSize;
        if (frame.swapchain != system.newest) return error.DrewOnRetiredSwapchain;
        var waiting: u32 = 0;
        for (system.frames.items) |other| {
            if (other.drawing and other.slot == frame.slot) return error.BufferWrittenWhileRead;
            waiting += @intFromBool(other.place == .waiting);
        }
        if (waiting >= 2) return error.TooManyFramesWaiting;
    }

    /// The fences and the images are gone. The compositor still has what it was given.
    fn lose_device(system: *GpuSystem) void {
        system.schedule.device_lost();
        system.lost = true;
        for (system.frames.items) |*frame| {
            frame.drawing = false;
            frame.swapchain = gone;
            if (frame.place != .waiting) frame.place = .gone;
        }
        system.swapchains = @splat(null);
        system.newest = null;
    }

    fn recover(system: *GpuSystem, works: bool) !void {
        if (!system.lost) return error.RecoveredWithoutLoss;
        if (system.attempt_count == attempts_max) return error.RecoversForever;
        system.attempt_count += 1;
        system.schedule.recovery_started();
        if (!works) return system.note(.recovery_failed);
        system.schedule.recovered();
        system.lost = false;
        system.note(.recovered);
        for (system.frames.items) |frame| {
            if (frame.place == .waiting) return system.note(.recovered_with_frame_waiting);
        }
    }

    /// Here an app would end with an error. The run goes on with a new one.
    fn give_up(system: *GpuSystem) !void {
        if (!system.lost) return error.GaveUpWithoutLoss;
        if (system.attempt_count < attempts_max) return error.GaveUpTooSoon;
        system.note(.gave_up);
        system.* = .{
            .schedule = .init(system.window),
            .window = system.window,
            .situations = system.situations,
        };
    }

    fn note(system: *GpuSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    fn explain_wait(system: *GpuSystem) !void {
        if (system.lost) return error.StuckWithoutDevice;
        var drawing: u32 = 0;
        var waiting: u32 = 0;
        for (system.frames.items) |frame| {
            drawing += @intFromBool(frame.drawing);
            waiting += @intFromBool(frame.place == .waiting);
        }
        const reason: Situation = if (system.window.is_empty())
            .window_without_size
        else if (waiting == 2)
            .waited_for_compositor
        else if (drawing == 2)
            .waited_for_gpu
        else if (system.swapchain_count() == gpu.swapchains_max)
            .waited_for_swapchain
        else
            return error.WaitedWithoutReason;
        system.situations.getPtr(reason).* += 1;
    }

    fn swapchain_count(system: *const GpuSystem) u32 {
        var count: u32 = 0;
        for (system.swapchains) |swapchain| count += @intFromBool(swapchain != null);
        return count;
    }

    fn note_retired(system: *GpuSystem, old: ?u32) void {
        const index = old orelse return;
        for (system.frames.items) |frame| {
            if (frame.swapchain != index) continue;
            if (frame.drawing) system.situations.getPtr(.retired_while_drawing).* += 1;
            if (frame.place == .shown) system.situations.getPtr(.retired_while_shown).* += 1;
        }
    }

    /// A GPU queue finishes in order.
    fn gpu_finishes(system: *GpuSystem) bool {
        for (system.frames.items) |*frame| {
            if (!frame.drawing) continue;
            frame.drawing = false;
            system.attempt_count = 0;
            system.schedule.rendered(frame.slot);
            return true;
        }
        return false;
    }

    fn compositor_takes(system: *GpuSystem, place: @FieldType(Frame, "place")) bool {
        for (system.frames.items) |*frame| {
            if (frame.place != .waiting) continue;
            if (frame.drawing) system.situations.getPtr(.taken_while_drawing).* += 1;
            frame.place = if (frame.swapchain == gone) .gone else place;
            system.schedule.taken();
            return true;
        }
        return false;
    }

    /// The screen keeps the last frame it showed until there is another.
    fn compositor_releases(system: *GpuSystem) bool {
        var shown: u32 = 0;
        for (system.frames.items) |frame| shown += @intFromBool(frame.place == .shown);
        for (system.frames.items) |*frame| {
            const done = frame.place == .dropped or (frame.place == .shown and shown > 1);
            if (!done) continue;
            frame.place = .gone;
            system.schedule.released(frame.swapchain);
            return true;
        }
        return false;
    }

    fn reclaim(system: *GpuSystem) !bool {
        const index = system.schedule.reclaim() orelse return false;
        if (system.swapchains[index] == null) return error.SwapchainDestroyedTwice;
        if (index == system.newest) return error.CurrentSwapchainDestroyed;
        for (system.frames.items) |frame| {
            if (frame.swapchain != index) continue;
            if (frame.in_use()) return error.SwapchainDestroyedInUse;
        }
        system.swapchains[index] = null;
        // The index will be used again, and these frames belong to the one that is gone.
        for (system.frames.items) |*frame| {
            if (frame.swapchain == index) frame.swapchain = gone;
        }
        system.situations.getPtr(.reclaimed).* += 1;
        return true;
    }

    /// With a device that works, one step is enough.
    fn recover_or_give_up(system: *GpuSystem) !void {
        switch (system.schedule.next()) {
            .recover => try system.recover(true),
            .give_up => try system.give_up(),
            else => return error.UsedLostDevice,
        }
    }

    /// Nothing is forgotten: at rest, only the last image and the current swapchain remain.
    fn settle(system: *GpuSystem) !void {
        while (system.gpu_finishes()) {}
        while (system.compositor_takes(.shown)) {}
        while (system.compositor_releases()) {}
        while (try system.reclaim()) {}
        if (system.lost) try system.recover_or_give_up();
        if (system.swapchain_count() > 2) return error.SwapchainForgotten;
        const stuck = system.schedule.next() == .wait;
        if (stuck and !system.window.is_empty()) return error.StuckAtRest;
    }
};
