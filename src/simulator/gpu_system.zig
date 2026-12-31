//! Drives `gpu.FrameSchedule` against a GPU and a compositor that remember who is using what. They
//! share no code with the schedule: each one only knows its own frames. Their messages arrive in
//! any order, because Wayland does not promise that a frame it took had finished drawing.
//!
//! Each frame also shows some glyphs. `GlyphModel` looks after them. Its commands are kept as
//! `gpu.KeptCommands` says, and here is what each one really draws.

const std = @import("std");
const stdx = @import("stdx");
const gpu = @import("gpu");
const glyph_model = @import("glyph_model.zig");
const GlyphModel = glyph_model.GlyphModel;
const Text = glyph_model.Text;

pub const GpuSystem = struct {
    pub const name = "gpu";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "buffer_waits_for_fence",
        "swapchain_lifetime",
        "two_frames_pending",
        "device_lost_recovers",
        "glyph_in_flight_stays",
        "destruction_is_bounded",
        "window_fits_in_its_image",
        "image_room_is_bounded",
        "commands_say_the_frame",
        "new_images_when_the_kind_changes",
    };
    pub const Event = union(enum) {
        draw: Text,
        resize: gpu.Size,
        gpu_finishes,
        compositor_takes,
        compositor_drops,
        compositor_releases,
        reclaim,
        creation_fails,
        swapchain_turns_stale,
        /// As when what is behind the window has to be seen from now on.
        kind_changes,
        /// Some call says that the device is gone, and everything it had goes with it.
        device_lost,
        /// The same, while a frame that the compositor was promised was on its way to the GPU.
        device_lost_while_drawing: Text,
        /// The device is lost again before everything was created.
        recovery_fails,
        /// Everything in progress ends. Afterwards drawing has to be possible, and a text that does
        /// not change has to be as complete as it can be after a few frames.
        settle: Text,
    };
    pub const Options = struct {
        window: gpu.Size,
        /// When the compositor can show a part of an image.
        side_max: ?u32,
        glyphs: gpu.Glyphs.Limits,
    };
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
        other_kind,
        drew_on_larger_image,
        reclaimed,
        recovered,
        recovery_failed,
        recovered_with_frame_waiting,
        gave_up,
        text_settled,
        glyph_found_again,
        glyph_thrown_away,
        glyph_empty,
        glyph_too_large,
        atlas_full,
        held_by_late_frame,
        uploads_full,
        attempt_repeated,
        attempt_abandoned,
        asked_for_another_frame,
        shared_by_two_frames,
        glyphs_lost,
        staging_moved,
        staging_grown,
        texture_grown,
        texture_not_grown,
        waits_for_height,
        commands_sent_again,
        commands_recorded_over_others,
    };

    /// Attempts in a row before saying that there is no device. Written here again on purpose.
    const attempts_max = 3;
    /// Swapchains that nobody draws to any more and that cannot be destroyed yet (A11). Nothing
    /// else is destroyed while the GPU works. Written here again on purpose.
    const pending_destructions_max = 7;
    const side_small_max = 4;
    const side_window_max = 500;
    /// What an image may have over what the window needs. Written here again on purpose.
    const room_least = 192;

    /// For a text that stays the same: it loses room to old frames, or brings its glyphs little by
    /// little.
    const frames_to_settle_max = 20;
    /// For a frame whose swapchain no longer exists.
    const gone = std.math.maxInt(u32);

    /// In each swapchain. All together are more than the commands that a slot keeps.
    const images_per_swapchain = 3;

    /// What some commands draw, seen from the GPU. Two swapchains are never the same one here,
    /// although the handles of their images are.
    const Drawing = struct { swapchain_id: u64, image: u32, size: gpu.Size, red: u8 };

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
    side_max: ?u32,
    frames: std.ArrayList(Frame) = .empty,
    /// The size of each swapchain that exists.
    swapchains: [gpu.swapchains_max]?gpu.Size = @splat(null),
    /// Which one it is, of all that were created in this run.
    swapchain_ids: [gpu.swapchains_max]u64 = @splat(0),
    created_count: u64 = 0,
    /// The one that nothing new may be drawn on, though its size is right. They count from one.
    unwanted: u64 = 0,
    kept: [gpu.frames_in_flight]gpu.KeptCommands = @splat(.{}),
    commands: [gpu.frames_in_flight][gpu.kept_commands_max]?Drawing = @splat(@splat(null)),
    newest: ?u32 = null,
    lost: bool = false,
    /// Since the GPU last finished a frame.
    attempt_count: u32 = 0,
    glyphs: GlyphModel,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{
            .window = random_size(prng, side_small_max),
            .glyphs = GlyphModel.random_limits(prng),
            .side_max = if (prng.chance(50)) prng.between(side_window_max, 600) else null,
        };
    }

    fn random_size(prng: *stdx.Prng, most: u32) gpu.Size {
        if (prng.chance(5)) return .{ .width = 0, .height = prng.below(3) };
        return .{ .width = prng.between(1, most), .height = prng.between(1, most) };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !GpuSystem {
        var schedule: gpu.FrameSchedule = .init(options.window);
        schedule.side_max = options.side_max;
        return .{
            .glyphs = try .init(arena, options.glyphs, situations),
            .schedule = schedule,
            .window = options.window,
            .side_max = options.side_max,
            .situations = situations,
        };
    }

    pub fn random_event(system: *const GpuSystem, prng: *stdx.Prng) Event {
        // Without room the sizes have to repeat.
        const most: u32 = if (system.side_max == null) side_small_max else side_window_max;
        return switch (prng.below(100)) {
            0...32 => .{ .draw = .random(prng) },
            33 => .device_lost,
            34 => if (prng.chance(50))
                .{ .device_lost_while_drawing = .random(prng) }
            else
                .recovery_fails,
            35...49 => .{ .resize = random_size(prng, most) },
            50...62 => .gpu_finishes,
            63...74 => .compositor_takes,
            75...77 => .compositor_drops,
            78...86 => .compositor_releases,
            87...94 => .reclaim,
            95...96 => .creation_fails,
            97 => .swapchain_turns_stale,
            98 => .kind_changes,
            else => .{ .settle = .random(prng) },
        };
    }

    pub fn simpler(event: Event) ?Event {
        const one: gpu.Size = .{ .width = 1, .height = 1 };
        return switch (event) {
            .resize => |size| if (std.meta.eql(size, one)) null else .{ .resize = one },
            .draw => |text| .{ .draw = text.simpler() orelse return null },
            .settle => |text| .{ .settle = text.simpler() orelse return null },
            .device_lost_while_drawing => |text| .{
                .device_lost_while_drawing = text.simpler() orelse return null,
            },
            else => null,
        };
    }

    pub fn apply(system: *GpuSystem, arena: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .draw => |text| try system.draw(arena, .works, text),
            .creation_fails, .recovery_fails => try system.draw(arena, .fails, .{}),
            .device_lost => system.lose_device(),
            .device_lost_while_drawing => |text| {
                if (system.schedule.next() == .draw) try system.draw(arena, .works, text);
                system.lose_device();
            },
            .resize => |size| {
                system.window = size;
                system.schedule.resize(size);
            },
            .gpu_finishes => _ = try system.gpu_finishes(),
            .compositor_takes => _ = system.compositor_takes(.shown),
            .compositor_drops => _ = system.compositor_takes(.dropped),
            .compositor_releases => _ = system.compositor_releases(),
            .reclaim => _ = try system.reclaim(),
            // It is still the one of its surface, which the next one has to say.
            .swapchain_turns_stale => if (system.newest) |newest| {
                system.schedule.swapchain_stale();
                system.unwanted = system.swapchain_ids[newest];
                system.situations.getPtr(.stale).* += 1;
            },
            .kind_changes => {
                system.schedule.replace();
                if (system.newest) |newest| {
                    system.unwanted = system.swapchain_ids[newest];
                    system.situations.getPtr(.other_kind).* += 1;
                }
            },
            .settle => |text| {
                try system.settle();
                try system.settle_text(arena, text);
            },
        }
        var alive: u64 = 0;
        for (system.swapchains) |swapchain| alive = alive * 2 + @intFromBool(swapchain != null);
        var glyphs: u64 = 0;
        for (system.glyphs.glyphs.atlases.values) |atlas| {
            glyphs = glyphs *% 1_000_003 +% atlas.evicted_count *% 64 +% atlas.count;
        }
        return alive << 32 ^ glyphs << 8 ^ system.schedule.waiting_count;
    }

    fn draw(
        system: *GpuSystem,
        arena: std.mem.Allocator,
        creation: enum { works, fails },
        text: Text,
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
                try system.check_room(request.size);
                system.swapchains[request.index] = request.size;
                system.newest = request.index;
                system.created_count += 1;
                system.swapchain_ids[request.index] = system.created_count;
                system.schedule.swapchain_created(request.index);
                system.note_retired(request.old);
                // All of them but the new one.
                const pending_count = system.swapchain_count() - 1;
                if (pending_count > pending_destructions_max) return error.TooManyToDestroy;
            },
            .draw => |frame| {
                try system.check_draw(frame);
                const drawn_id = system.swapchain_ids[frame.swapchain];
                if (drawn_id == system.unwanted) return error.DrewOnTheKindOfBefore;
                const image = system.swapchains[frame.swapchain].?;
                if (!std.meta.eql(image, system.window)) system.note(.drew_on_larger_image);
                // The app gave up, so this same frame is still to be drawn.
                if (!try system.glyphs.draw(text, frame.slot)) return;
                try system.send_commands(frame, text);
                try system.frames.append(arena, .{
                    .slot = frame.slot,
                    .swapchain = frame.swapchain,
                });
                system.schedule.submitted(frame);
            },
        }
    }

    /// As `gpu.Renderer` does. What is sent has to draw this frame and no other.
    fn send_commands(system: *GpuSystem, frame: gpu.Frame, text: Text) !void {
        const image: u32 = @intCast(text.seed % images_per_swapchain);
        const wanted: Drawing = .{
            .swapchain_id = system.swapchain_ids[frame.swapchain],
            .image = image,
            .size = system.window,
            // Seldom another one, as when the app gets dark.
            .red = @intFromBool(text.seed % 16 == 0),
        };
        const handle = handle_of(frame.swapchain, image);
        const said: gpu.SaidCommands = .{
            .image = handle,
            .view = handle,
            .size = wanted.size,
            .whole = system.swapchains[frame.swapchain].?,
            .offset = .{ 0, 0 },
            .background = .{ .red = wanted.red, .green = 0, .blue = 0, .alpha = 255 },
            .copy_to = null,
        };
        const kept = &system.kept[frame.slot];
        const choice = kept.choose(said);
        const commands = &system.commands[frame.slot][choice.index];
        if (choice.is_recorded) {
            system.note(.commands_sent_again);
        } else {
            if (commands.* != null) system.note(.commands_recorded_over_others);
            kept.start(choice.index);
            commands.* = wanted;
            kept.finish(choice.index, said);
        }
        if (!std.meta.eql(commands.*, wanted)) return error.CommandsOfAnotherFrame;
        kept.note_sent(choice.index);
    }

    /// Vulkan gives the handles of what is gone to what comes.
    fn handle_of(swapchain: u32, image: u32) u64 {
        return @as(u64, swapchain) * images_per_swapchain + image + 1;
    }

    fn check_draw(system: *const GpuSystem, frame: gpu.Frame) !void {
        if (system.lost) return error.UsedLostDevice;
        const size = system.swapchains[frame.swapchain] orelse return error.DrewWithoutSwapchain;
        try system.check_room(size);
        if (frame.swapchain != system.newest) return error.DrewOnRetiredSwapchain;
        var waiting: u32 = 0;
        for (system.frames.items) |other| {
            if (other.drawing and other.slot == frame.slot) return error.BufferWrittenWhileRead;
            waiting += @intFromBool(other.place == .waiting);
        }
        if (waiting >= 2) return error.TooManyFramesWaiting;
    }

    /// The whole window has to be in the image. What is left over is memory that nobody uses.
    fn check_room(system: *const GpuSystem, image: gpu.Size) !void {
        const window = system.window;
        if (system.side_max) |side_max| {
            if (image.width > side_max or image.height > side_max) return error.ImageTooLarge;
        } else if (!std.meta.eql(image, window)) return error.DrewWithWrongSize;
        for ([_][2]u32{
            .{ image.width, window.width },
            .{ image.height, window.height },
        }) |side| {
            if (side[0] < side[1]) return error.DrewWithWrongSize;
            if (side[0] > side[1] + @max(room_least, side[1])) return error.TooMuchRoom;
        }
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
        system.kept = @splat(.{});
        system.commands = @splat(@splat(null));
    }

    fn recover(system: *GpuSystem, works: bool) !void {
        if (!system.lost) return error.RecoveredWithoutLoss;
        if (system.attempt_count == attempts_max) return error.RecoversForever;
        system.attempt_count += 1;
        system.schedule.recovery_started();
        try system.glyphs.forget();
        if (!works) return system.note(.recovery_failed);
        system.schedule.recovered();
        system.schedule.side_max = system.side_max;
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
        try system.glyphs.forget();
        const side_max = system.side_max;
        system.* = .{
            .schedule = .init(system.window),
            .window = system.window,
            .side_max = side_max,
            .glyphs = system.glyphs,
            .situations = system.situations,
        };
        system.schedule.side_max = side_max;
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
    fn gpu_finishes(system: *GpuSystem) !bool {
        for (system.frames.items) |*frame| {
            if (!frame.drawing) continue;
            frame.drawing = false;
            system.attempt_count = 0;
            system.schedule.rendered(frame.slot);
            try system.glyphs.finish(frame.slot);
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
        const index = system.schedule.reclaim() orelse {
            try system.check_pending_destructions();
            return false;
        };
        if (system.swapchains[index] == null) return error.SwapchainDestroyedTwice;
        if (index == system.newest) return error.CurrentSwapchainDestroyed;
        for (system.frames.items) |frame| {
            if (frame.swapchain != index) continue;
            if (frame.in_use()) return error.SwapchainDestroyedInUse;
        }
        system.swapchains[index] = null;
        for (&system.kept) |*kept| {
            for (0..images_per_swapchain) |image| {
                kept.forget_image(handle_of(index, @intCast(image)));
            }
        }
        // The index will be used again, and these frames belong to the one that is gone.
        for (system.frames.items) |*frame| {
            if (frame.swapchain == index) frame.swapchain = gone;
        }
        system.situations.getPtr(.reclaimed).* += 1;
        return true;
    }

    /// What still waits to be destroyed is used by some frame, so it ends when that frame ends.
    fn check_pending_destructions(system: *const GpuSystem) !void {
        if (system.lost) return;
        for (system.swapchains, 0..) |swapchain, index| {
            if (swapchain == null or system.newest == @as(u32, @intCast(index))) continue;
            const is_used = for (system.frames.items) |frame| {
                if (frame.swapchain == index and frame.in_use()) break true;
            } else false;
            if (!is_used) return error.SwapchainForgotten;
        }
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
        while (try system.gpu_finishes()) {}
        while (system.compositor_takes(.shown)) {}
        while (system.compositor_releases()) {}
        while (try system.reclaim()) {}
        if (system.lost) try system.recover_or_give_up();
        if (system.swapchain_count() > 2) return error.SwapchainForgotten;
        const stuck = system.schedule.next() == .wait;
        if (stuck and !system.window.is_empty()) return error.StuckAtRest;
    }

    /// Draws the same text until nothing of it waits for another frame. While one of these frames
    /// is built, the one before may still be in flight.
    fn settle_text(system: *GpuSystem, arena: std.mem.Allocator, text: Text) !void {
        if (system.window.is_empty()) return;
        if (system.schedule.next() != .draw) try system.draw(arena, .works, text);
        for (0..frames_to_settle_max) |_| {
            if (system.schedule.next() != .draw) return error.StuckAtRest;
            try system.draw(arena, .works, .{ .seed = text.seed, .count = text.count });
            if (!system.glyphs.wants_more) return system.note(.text_settled);
            if (system.schedule.next() != .draw) {
                _ = try system.gpu_finishes();
                _ = system.compositor_takes(.shown);
            }
        }
        return error.AsksForever;
    }
};
