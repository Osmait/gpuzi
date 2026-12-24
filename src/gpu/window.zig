//! Shows frames in a window. `FrameSchedule` decides; this file does it and reports back what the
//! GPU and the compositor say through fences.
//!
//! When the device or the surface is lost, all of it is created again (A13). The caller only sees
//! that a frame was lost, unless it keeps happening.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Frame = @import("frame_schedule.zig").Frame;
const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
const Glyphs = @import("glyphs.zig").Glyphs;
const Popup = @import("popups.zig").Popup;
const PopupDraw = @import("popups.zig").PopupDraw;
const popups_max = @import("popups.zig").popups_max;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("frame_schedule.zig").Size;
const color_range = @import("device.zig").color_range;
const is_lost = @import("device.zig").is_lost;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const swapchains_max = @import("frame_schedule.zig").swapchains_max;
const assert = stdx.assert;

const formats_max = 64;
const present_modes_max = 16;
const images_max = 8;
const images_wanted = 3;
/// On the screen, leaving it, waiting for it, and the one that takes the place of that one. With
/// less, replacing a frame could wait for the compositor.
const images_replacing = 4;
const acquire_wait_max_ns = std.time.ns_per_s;
/// The window may change again while a swapchain is being created. Then the frame waits.
const attempts_max = 3;

const Image = struct {
    handle: vk.Image = .null,
    view: vk.ImageView = .null,
    /// The GPU finished drawing it.
    rendered: vk.Semaphore = .null,
    /// The compositor no longer needs anything of its last presentation.
    released: vk.Fence = .null,
    held: bool = false,
};

const Swapchain = struct {
    handle: vk.SwapchainKHR = .null,
    size: Size = .{ .width = 0, .height = 0 },
    images: [images_max]Image = @splat(.{}),
    image_count: u32 = 0,
};

pub const Window = struct {
    device: *Device,
    options: Options,
    schedule: FrameSchedule,
    surface: vk.SurfaceKHR = .null,
    format: vk.SurfaceFormatKHR = undefined,
    present_mode: vk.PresentModeKHR = .fifo_khr,
    renderer: ?Renderer = null,
    /// What the app asks between `start` and `finish`. Outlives the device, but not its content.
    glyphs: Glyphs,
    swapchains: [swapchains_max]Swapchain = @splat(.{}),
    acquired: [frames_in_flight]vk.Semaphore = @splat(.null),
    durations: [frames_in_flight]?u64 = @splat(null),
    /// Each one is drawn after a frame of the window (ADR 0038).
    popups: [popups_max]Popup = @splat(.{}),
    /// Not null until the device is open, which only the first window waits for.
    opening: ?Opening = null,
    /// Where the glyphs of the first frame wait for the memory of the device.
    early_staging: []u8 = &.{},
    /// The last time that an image was asked for, none came.
    is_image_late: bool = false,

    /// The first frame is drawn while a thread opens the device (ADR 0083).
    const Opening = struct {
        /// Null when there is none to have, and then the first frame does the work.
        thread: ?std.Thread = null,
        /// Written by the thread, and read when it ended.
        failure: ?anyerror = null,
    };

    pub const Options = struct {
        /// The `wl_surface`. It must outlive the window.
        surface: *anyopaque,
        size: Size,
        /// The compositor can show only a part of an image, which is `frame_size`.
        crops: bool = false,
        primitives_max: u32,
        glyphs: Glyphs.Limits = .{},
        /// Without it, `take_duration_ns` is always null, and nothing is asked of the driver.
        times_frames: bool = false,
    };

    /// A frame that has its image and only needs its content.
    pub const Started = struct {
        /// Null while the device opens. Then `end_opening` has to give it.
        ready: ?Ready,

        const Ready = struct { frame: Frame, image: u32 };
    };

    /// The first window, with a device that was only prepared. The first frame opens it, or waits
    /// for `start_opening`. It is replaced when it is lost, so nothing else may be built on it.
    pub fn init(
        allocator: std.mem.Allocator,
        device: *Device,
        options: Options,
    ) std.mem.Allocator.Error!Window {
        assert(!device.is_open);
        assert(device.windows_count == 0);
        var glyphs: Glyphs = try .init(allocator, options.glyphs);
        errdefer glyphs.deinit(allocator);
        const staging = try allocator.alloc(u8, options.glyphs.upload_bytes);
        device.windows_count = 1;
        return .{
            .device = device,
            .options = options,
            .schedule = .init(options.size),
            .glyphs = glyphs,
            .opening = .{},
            .early_staging = staging,
        };
    }

    /// Opens it in a thread, which ends with the first frame. The window may not move from here on.
    /// Without a thread the app still starts, only later.
    pub fn start_opening(window: *Window) void {
        const opening = &window.opening.?;
        assert(opening.thread == null);
        opening.thread = std.Thread.spawn(.{}, open_in_thread, .{window}) catch null;
    }

    /// It writes only what nobody else touches until it ended.
    fn open_in_thread(window: *Window) void {
        const opening = &window.opening.?;
        window.open() catch |failure| {
            opening.failure = failure;
        };
    }

    fn open(window: *Window) !void {
        // It is open after an attempt that failed later than that.
        if (!window.device.is_open) try window.device.open();
        try window.create_objects();
    }

    /// Waits until the device is open, and opens it if nobody does. Doing it again after a failure
    /// tries once more.
    pub fn need_open(window: *Window) !void {
        const opening = &(window.opening orelse return);
        if (opening.thread) |thread| {
            thread.join();
            opening.thread = null;
            const failure = opening.failure;
            opening.failure = null;
            if (failure) |some| return @as(ErrorOf(open), @errorCast(some));
        } else try window.open();
        window.opening = null;
        window.allow_room();
        window.schedule.resize(window.device.limited(window.options.size));
    }

    /// For the frame that was drawn meanwhile, before anything is said to the compositor about it.
    /// Returns false when it was lost, and then `finish` must not follow.
    pub fn end_opening(window: *Window, started: *Started) !bool {
        if (started.ready != null) return true;
        started.ready = window.open_and_make_ready() catch |failure| {
            if (!is_lost(failure)) return failure;
            // The recovery opens it, also when it was never open.
            window.opening = null;
            window.schedule.device_lost();
            return false;
        };
        const ready = started.ready orelse return false;
        window.glyphs.move_staging(window.renderer.?.staging(ready.frame.slot));
        return true;
    }

    /// With glyphs reserved before, for a window that opens while the app runs (ADR 0041).
    pub fn attach(device: *Device, options: Options, glyphs: Glyphs) !Window {
        var window: Window = .{
            .device = device,
            .options = options,
            .schedule = .init(device.limited(options.size)),
            .glyphs = glyphs,
        };
        window.allow_room();
        try window.create_objects();
        device.windows_count += 1;
        return window;
    }

    /// Ends the objects of a window that closes, before its surface goes. Its glyphs are given
    /// back for the next one.
    pub fn detach(window: *Window) Glyphs {
        // After a recovery that failed there may be no device, and then no objects either.
        if (window.device.is_open) window.destroy_objects();
        window.device.windows_count -= 1;
        var glyphs = window.glyphs;
        glyphs.forget_all();
        window.* = undefined;
        return glyphs;
    }

    /// The only place, with a recovery, where waiting for the whole GPU is right.
    pub fn deinit(window: *Window, allocator: std.mem.Allocator) void {
        if (window.opening) |opening| if (opening.thread) |thread| thread.join();
        allocator.free(window.early_staging);
        var glyphs = window.detach();
        glyphs.deinit(allocator);
    }

    fn create_objects(window: *Window) !void {
        assert(window.renderer == null);
        const device = window.device;
        errdefer window.destroy_objects();
        window.surface = try device.instance.createWaylandSurfaceKHR(&.{
            .display = @ptrCast(device.options.display.?),
            .surface = @ptrCast(window.options.surface),
        }, null);
        window.format = try choose_format(device, window.surface);
        window.present_mode = try choose_present_mode(device, window.surface);
        window.renderer = try .init(device, window.format.format, .{
            .primitives_max = window.options.primitives_max,
            .glyphs = window.options.glyphs,
            .maker = &device.maker,
        });
        for (&window.acquired) |*semaphore| {
            semaphore.* = try device.handle.createSemaphore(&.{}, null);
        }
    }

    /// Also after a `create_objects` that stopped half way, and when there is nothing to destroy.
    fn destroy_objects(window: *Window) void {
        const handle = window.device.handle;
        // After a lost device nothing is in use either, so closing goes on.
        handle.deviceWaitIdle() catch {};
        window.wait_released();
        for (&window.swapchains) |*swapchain| window.destroy_swapchain(swapchain);
        for (&window.popups) |*popup| popup.destroy(window.device);
        for (&window.acquired) |*semaphore| {
            handle.destroySemaphore(semaphore.*, null);
            semaphore.* = .null;
        }
        if (window.renderer) |*renderer| renderer.deinit();
        window.renderer = null;
        window.device.instance.destroySurfaceKHR(window.surface, null);
        window.surface = .null;
        window.durations = @splat(null);
    }

    fn wait_released(window: *const Window) void {
        for (window.swapchains) |swapchain| {
            for (swapchain.images[0..swapchain.image_count]) |image| {
                if (!image.held) continue;
                const fences = [_]vk.Fence{image.released};
                const handle = window.device.handle;
                // The others were waiting during the same second, so they get no more time. Then
                // destroying them is still the best that can be done.
                const result = handle.waitForFences(&fences, .true, acquire_wait_max_ns) catch
                    return;
                if (result != .success) return;
            }
        }
    }

    /// Creates everything again, from the connection to the device on. After a failure there may be
    /// no device left, and trying again is still possible.
    fn recover(window: *Window) !void {
        // The other windows would keep objects of the device that is gone.
        if (window.device.windows_count > 1) return error.DeviceLost;
        window.schedule.recovery_started();
        window.glyphs.forget_all();
        if (window.device.is_open) window.destroy_objects();
        try window.device.reopen();
        try window.create_objects();
        window.schedule.recovered();
        window.allow_room();
        window.schedule.resize(window.device.limited(window.options.size));
    }

    /// Another device may have another limit.
    fn allow_room(window: *Window) void {
        window.schedule.side_max = if (window.options.crops) window.device.side_max else null;
    }

    /// The part of its image that the next frame draws, from the first corner.
    pub fn frame_size(window: *const Window) Size {
        return window.schedule.window;
    }

    pub fn resize(window: *Window, size: Size) void {
        window.options.size = size;
        // Without a device its limit is unknown. The recovery looks at the size again.
        if (window.device.is_open) window.schedule.resize(window.device.limited(size));
    }

    /// Whether a new frame takes the place of the one that waits to be shown (ADR 0032). If not,
    /// it would only wait behind it.
    pub fn can_replace(window: *const Window) bool {
        return window.present_mode == .mailbox_khr;
    }

    /// Whether what floats may have images of its own. Only with a mode that never waits for the
    /// compositor (ADR 0094).
    pub fn can_show_popups(window: *const Window) bool {
        return window.present_mode == .mailbox_khr;
    }

    /// The compositor took a frame, or a newer one takes its place.
    pub fn taken(window: *Window) void {
        window.schedule.taken();
    }

    fn open_and_make_ready(window: *Window) !?Started.Ready {
        try window.need_open();
        return window.make_ready();
    }

    /// Null when there is nothing to do yet. Otherwise `finish` must follow, after `end_opening`.
    pub fn start(window: *Window) !?Started {
        if (window.opening != null) {
            if (window.schedule.window.is_empty()) return null;
            window.glyphs.start_frame(window.schedule.slot_next, window.early_staging);
            return .{ .ready = null };
        }
        return window.try_start() catch |failure| {
            if (!is_lost(failure)) return failure;
            // Nothing will open it again while other windows draw with it.
            const is_shared = window.device.windows_count > 1;
            if (window.schedule.lost and is_shared) return failure;
            // After too many losses in a row the caller has to know.
            if (window.schedule.next() == .give_up) return failure;
            window.schedule.device_lost();
            return null;
        };
    }

    fn try_start(window: *Window) !?Started {
        const ready = try window.make_ready() orelse return null;
        const slot = ready.frame.slot;
        window.glyphs.start_frame(slot, window.renderer.?.staging(slot));
        return .{ .ready = ready };
    }

    fn make_ready(window: *Window) !?Started.Ready {
        if (!window.schedule.lost) try window.listen();
        for (0..attempts_max) |_| switch (window.schedule.next()) {
            .wait => return null,
            .recover => try window.recover(),
            .give_up => return error.DeviceLost,
            .create_swapchain => |request| {
                const old = if (request.old) |index| window.swapchains[index].handle else .null;
                window.create_swapchain(request.index, request.size, old) catch |failure| {
                    window.schedule.swapchain_failed();
                    return failure;
                };
                window.schedule.swapchain_created(request.index);
            },
            .draw => |frame| {
                const image = switch (try window.acquire(frame)) {
                    .image => |image| image,
                    .outdated => {
                        window.schedule.swapchain_stale();
                        continue;
                    },
                    .late => return null,
                };
                return .{ .frame = frame, .image = image };
            },
        };
        return null;
    }

    /// Returns false if the frame will not be seen, because the window changed too late or the
    /// device was lost.
    pub fn finish(
        window: *Window,
        started: Started,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !bool {
        assert(!window.schedule.lost);
        return window.try_finish(started, background, content) catch |failure| {
            if (!is_lost(failure)) return failure;
            window.schedule.device_lost();
            return false;
        };
    }

    fn try_finish(
        window: *Window,
        started: Started,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !bool {
        const ready = started.ready.?;
        const frame = ready.frame;
        const swapchain = &window.swapchains[frame.swapchain];
        const image = &swapchain.images[ready.image];
        // Whatever happens next, the compositor was already promised a frame and will answer.
        window.schedule.submitted(frame);
        try window.renderer.?.draw(frame.slot, .{
            .image = image.handle,
            .view = image.view,
            .size = window.frame_size(),
            .whole = swapchain.size,
            .after = .{ .present = .{
                .wait = window.acquired[frame.slot],
                .signal = image.rendered,
            } },
        }, .{
            .background = background,
            .primitives = content,
            .uploads = window.glyphs.uploads(),
        });
        // Not before, because until the GPU has the new glyphs they can still be lost.
        window.glyphs.submitted(frame.slot);
        image.held = true;
        const present_fence: vk.SwapchainPresentFenceInfoEXT = .{
            .swapchain_count = 1,
            .p_fences = @ptrCast(&image.released),
        };
        _ = window.device.handle.queuePresentKHR(window.device.queue, &.{
            .p_next = &present_fence,
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&image.rendered),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&swapchain.handle),
            .p_image_indices = @ptrCast(&ready.image),
        }) catch |failure| switch (failure) {
            error.OutOfDateKHR => {
                window.schedule.swapchain_stale();
                return false;
            },
            else => return failure,
        };
        return true;
    }

    /// Draws a popup after a frame that `finish` accepted. Returns false when it keeps the last
    /// image it showed, which the next frame draws again.
    pub fn draw_popup(window: *Window, index: u32, content: PopupDraw) !bool {
        assert(index < popups_max);
        assert(window.can_show_popups());
        if (window.schedule.lost) return false;
        const popup = &window.popups[index];
        const renderer = &window.renderer.?;
        return popup.draw(window.device, renderer, index, window.format, content) catch |failure| {
            if (!is_lost(failure)) return failure;
            window.schedule.device_lost();
            return false;
        };
    }

    /// Whether the GPU still works on a frame. While it does, ask `check` from time to time.
    pub fn is_rendering(window: *const Window) bool {
        return window.schedule.is_rendering();
    }

    /// Hears about the frames in progress. Returns false if the device was lost, and with it
    /// perhaps what is on the screen.
    pub fn check(window: *Window) !bool {
        if (window.schedule.lost) return false;
        window.listen() catch |failure| {
            if (!is_lost(failure)) return failure;
            window.schedule.device_lost();
            return false;
        };
        return true;
    }

    /// How long the GPU took for a frame that finished since the last call.
    pub fn take_duration_ns(window: *Window) ?u64 {
        for (&window.durations) |*duration| {
            const value = duration.* orelse continue;
            duration.* = null;
            return value;
        }
        return null;
    }

    /// Asks the fences without waiting, and destroys what nobody uses.
    fn listen(window: *Window) !void {
        for (window.schedule.slots, 0..) |swapchain, index| {
            if (swapchain == null) continue;
            const slot: u32 = @intCast(index);
            const renderer = &window.renderer.?;
            if (!try renderer.is_finished(slot)) continue;
            if (window.options.times_frames) {
                window.durations[slot] = try renderer.duration_ns(slot);
            }
            window.schedule.rendered(slot);
            window.glyphs.rendered(slot);
        }
        for (&window.swapchains, 0..) |*swapchain, index| {
            for (swapchain.images[0..swapchain.image_count]) |*image| {
                if (!image.held) continue;
                const status = try window.device.handle.getFenceStatus(image.released);
                if (status != .success) continue;
                try window.give_back(image, @intCast(index));
            }
        }
        for (0..swapchains_max) |_| {
            const index = window.schedule.reclaim() orelse break;
            window.destroy_swapchain(&window.swapchains[index]);
        }
    }

    fn give_back(window: *Window, image: *Image, swapchain: u32) !void {
        try window.device.handle.resetFences(&.{image.released});
        image.held = false;
        window.schedule.released(swapchain);
    }

    const Acquired = union(enum) {
        image: u32,
        /// The window no longer accepts this swapchain.
        outdated,
        /// None is free yet. What is seen stays, and the next turn asks again.
        late,
    };

    fn acquire(window: *Window, frame: Frame) !Acquired {
        const swapchain = &window.swapchains[frame.swapchain];
        const acquired = window.device.handle.acquireNextImageKHR(
            swapchain.handle,
            // Who was late once is only asked, so that the app hears its events meanwhile.
            if (window.is_image_late) 0 else acquire_wait_max_ns,
            window.acquired[frame.slot],
            .null,
        ) catch |failure| switch (failure) {
            error.OutOfDateKHR => return .outdated,
            else => return failure,
        };
        window.is_image_late = switch (acquired.result) {
            .success, .suboptimal_khr => false,
            else => true,
        };
        if (window.is_image_late) return .late;
        const image = &swapchain.images[acquired.image_index];
        if (image.held) {
            // Having the image again means that its presentation ended, or is about to say so.
            const fences = [_]vk.Fence{image.released};
            const handle = window.device.handle;
            const result = try handle.waitForFences(&fences, .true, acquire_wait_max_ns);
            // The image is ours now and cannot be used, so only starting again helps.
            if (result != .success) return error.DeviceLost;
            try window.give_back(image, frame.swapchain);
        }
        return .{ .image = acquired.image_index };
    }

    fn create_swapchain(
        window: *Window,
        index: u32,
        size: Size,
        old: vk.SwapchainKHR,
    ) !void {
        const device = window.device;
        const swapchain = &window.swapchains[index];
        assert(swapchain.handle == .null);
        const capabilities = try device.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(
            device.physical,
            window.surface,
        );
        // Zero means that there is no maximum.
        const most = if (capabilities.max_image_count == 0)
            images_max
        else
            @min(images_max, capabilities.max_image_count);
        const wanted: u32 = if (window.can_replace()) images_replacing else images_wanted;
        errdefer window.destroy_swapchain(swapchain);
        swapchain.size = size;
        swapchain.handle = try device.handle.createSwapchainKHR(&.{
            .surface = window.surface,
            .min_image_count = @min(most, @max(wanted, capabilities.min_image_count)),
            .image_format = window.format.format,
            .image_color_space = window.format.color_space,
            .image_extent = .{ .width = size.width, .height = size.height },
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = capabilities.current_transform,
            .composite_alpha = .{ .opaque_khr = true },
            .present_mode = window.present_mode,
            .clipped = .true,
            .old_swapchain = old,
        }, null);
        try window.init_images(swapchain);
    }

    fn init_images(window: *const Window, swapchain: *Swapchain) !void {
        const handle = window.device.handle;
        var images: [images_max]vk.Image = undefined;
        var count: u32 = images.len;
        const result = try handle.getSwapchainImagesKHR(swapchain.handle, &count, &images);
        if (result == .incomplete) return error.TooManyImages;
        swapchain.image_count = count;
        for (swapchain.images[0..count], images[0..count]) |*image, image_handle| {
            image.handle = image_handle;
            image.view = try handle.createImageView(&.{
                .image = image_handle,
                .view_type = .@"2d",
                .format = window.format.format,
                .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
                .subresource_range = color_range,
            }, null);
            image.rendered = try handle.createSemaphore(&.{}, null);
            image.released = try handle.createFence(&.{}, null);
        }
    }

    /// Its images belong to the swapchain and end with it.
    fn destroy_swapchain(window: *Window, swapchain: *Swapchain) void {
        const handle = window.device.handle;
        for (swapchain.images[0..swapchain.image_count]) |image| {
            if (window.renderer) |*renderer| renderer.forget_image(image.handle);
            handle.destroyFence(image.released, null);
            handle.destroySemaphore(image.rendered, null);
            handle.destroyImageView(image.view, null);
        }
        handle.destroySwapchainKHR(swapchain.handle, null);
        swapchain.* = .{};
    }
};

/// Colors are blended as they are written, like browsers do, so the format must not convert them.
fn choose_format(device: *const Device, surface: vk.SurfaceKHR) !vk.SurfaceFormatKHR {
    var formats: [formats_max]vk.SurfaceFormatKHR = undefined;
    var count: u32 = formats.len;
    const instance = device.instance;
    _ = try instance.getPhysicalDeviceSurfaceFormatsKHR(device.physical, surface, &count, &formats);
    for (formats[0..count]) |format| {
        if (format.color_space != .srgb_nonlinear_khr) continue;
        switch (format.format) {
            .b8g8r8a8_unorm, .r8g8b8a8_unorm => return format,
            else => {},
        }
    }
    return error.NoSuitableFormat;
}

/// The frame callback paces the frames in both (ADR 0002), so neither draws more than the other.
fn choose_present_mode(device: *const Device, surface: vk.SurfaceKHR) !vk.PresentModeKHR {
    var modes: [present_modes_max]vk.PresentModeKHR = undefined;
    var count: u32 = modes.len;
    const instance = device.instance;
    _ = try instance.getPhysicalDeviceSurfacePresentModesKHR(
        device.physical,
        surface,
        &count,
        &modes,
    );
    for (modes[0..count]) |mode| if (mode == .mailbox_khr) return mode;
    // The only one that every driver has.
    return .fifo_khr;
}

fn ErrorOf(comptime function: anytype) type {
    const Result = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
    return @typeInfo(Result).error_union.error_set;
}
