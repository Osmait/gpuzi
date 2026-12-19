//! Shows frames in a window. `FrameSchedule` decides; this file does it and reports back what the
//! GPU and the compositor say through fences.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Frame = @import("frame_schedule.zig").Frame;
const FrameSchedule = @import("frame_schedule.zig").FrameSchedule;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("frame_schedule.zig").Size;
const color_range = @import("device.zig").color_range;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const swapchains_max = @import("frame_schedule.zig").swapchains_max;
const assert = stdx.assert;

const formats_max = 64;
const images_max = 8;
const images_wanted = 3;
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
    device: *const Device,
    surface: vk.SurfaceKHR = .null,
    format: vk.SurfaceFormatKHR,
    schedule: FrameSchedule,
    renderer: Renderer,
    swapchains: [swapchains_max]Swapchain = @splat(.{}),
    acquired: [frames_in_flight]vk.Semaphore = @splat(.null),
    durations: [frames_in_flight]?u64 = @splat(null),

    pub const Options = struct {
        /// The `wl_surface`. It must outlive the window.
        surface: *anyopaque,
        size: Size,
        primitives_max: u32,
    };

    /// A frame that has its image and only needs its content.
    pub const Started = struct { frame: Frame, image: u32 };

    pub fn init(device: *const Device, options: Options) !Window {
        const surface = try device.instance.createWaylandSurfaceKHR(&.{
            .display = @ptrCast(device.display.?),
            .surface = @ptrCast(options.surface),
        }, null);
        errdefer device.instance.destroySurfaceKHR(surface, null);
        const format = try choose_format(device, surface);
        var window: Window = .{
            .device = device,
            .format = format,
            .schedule = .init(options.size),
            .renderer = try .init(device, format.format, options.primitives_max),
        };
        // The surface has its own cleanup until the end of this function.
        errdefer window.deinit_objects();
        for (&window.acquired) |*semaphore| {
            semaphore.* = try device.handle.createSemaphore(&.{}, null);
        }
        window.surface = surface;
        return window;
    }

    /// The only place where waiting for the whole GPU is right.
    pub fn deinit(window: *Window) void {
        // After a lost device nothing is in use either, so closing goes on.
        window.device.handle.deviceWaitIdle() catch {};
        for (&window.swapchains) |*swapchain| {
            for (swapchain.images[0..swapchain.image_count]) |*image| {
                if (image.held) window.wait_released(image);
            }
            window.destroy_swapchain(swapchain);
        }
        window.deinit_objects();
        window.device.instance.destroySurfaceKHR(window.surface, null);
        window.* = undefined;
    }

    fn deinit_objects(window: *Window) void {
        for (window.acquired) |semaphore| window.device.handle.destroySemaphore(semaphore, null);
        window.renderer.deinit();
    }

    fn wait_released(window: *const Window, image: *const Image) void {
        const fences = [_]vk.Fence{image.released};
        // If it never comes, destroying is still the best that can be done while closing.
        _ = window.device.handle.waitForFences(&fences, .true, acquire_wait_max_ns) catch {};
    }

    pub fn resize(window: *Window, size: Size) void {
        window.schedule.resize(size);
    }

    /// The compositor took a frame.
    pub fn taken(window: *Window) void {
        window.schedule.taken();
    }

    /// Null when there is nothing to do yet. Otherwise `finish` must follow.
    pub fn start(window: *Window) !?Started {
        try window.listen();
        for (0..attempts_max) |_| switch (window.schedule.next()) {
            .wait => return null,
            .create_swapchain => |request| {
                const old = if (request.old) |index| window.swapchains[index].handle else .null;
                window.create_swapchain(request.index, old) catch |failure| {
                    window.schedule.swapchain_failed();
                    return failure;
                };
                window.schedule.swapchain_created(request.index);
            },
            .draw => |frame| {
                const image = try window.acquire(frame) orelse {
                    window.schedule.swapchain_stale();
                    continue;
                };
                return .{ .frame = frame, .image = image };
            },
        };
        return null;
    }

    /// Returns false if the window changed too late and the frame will not be seen.
    pub fn finish(
        window: *Window,
        started: Started,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !bool {
        const frame = started.frame;
        const swapchain = &window.swapchains[frame.swapchain];
        const image = &swapchain.images[started.image];
        try window.renderer.draw(frame.slot, .{
            .image = image.handle,
            .view = image.view,
            .size = swapchain.size,
            .after = .{ .present = .{
                .wait = window.acquired[frame.slot],
                .signal = image.rendered,
            } },
        }, background, content);
        window.schedule.submitted(frame);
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
            .p_image_indices = @ptrCast(&started.image),
        }) catch |failure| switch (failure) {
            error.OutOfDateKHR => {
                window.schedule.swapchain_stale();
                return false;
            },
            else => return failure,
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
            if (!try window.renderer.is_finished(slot)) continue;
            window.durations[slot] = try window.renderer.duration_ns(slot);
            window.schedule.rendered(slot);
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

    /// Null when the window no longer accepts this swapchain.
    fn acquire(window: *Window, frame: Frame) !?u32 {
        const swapchain = &window.swapchains[frame.swapchain];
        const acquired = window.device.handle.acquireNextImageKHR(
            swapchain.handle,
            acquire_wait_max_ns,
            window.acquired[frame.slot],
            .null,
        ) catch |failure| switch (failure) {
            error.OutOfDateKHR => return null,
            else => return failure,
        };
        switch (acquired.result) {
            .success, .suboptimal_khr => {},
            else => return error.AcquireTimeout,
        }
        const image = &swapchain.images[acquired.image_index];
        if (image.held) {
            // Having the image again means that its presentation ended, or is about to say so.
            const fences = [_]vk.Fence{image.released};
            const handle = window.device.handle;
            const result = try handle.waitForFences(&fences, .true, acquire_wait_max_ns);
            if (result != .success) return error.AcquireTimeout;
            try window.give_back(image, frame.swapchain);
        }
        return acquired.image_index;
    }

    fn create_swapchain(window: *Window, index: u32, old: vk.SwapchainKHR) !void {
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
        const size = window.schedule.window;
        errdefer window.destroy_swapchain(swapchain);
        swapchain.size = size;
        swapchain.handle = try device.handle.createSwapchainKHR(&.{
            .surface = window.surface,
            .min_image_count = @min(most, @max(images_wanted, capabilities.min_image_count)),
            .image_format = window.format.format,
            .image_color_space = window.format.color_space,
            .image_extent = .{ .width = size.width, .height = size.height },
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = capabilities.current_transform,
            .composite_alpha = .{ .opaque_khr = true },
            .present_mode = .fifo_khr,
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
    fn destroy_swapchain(window: *const Window, swapchain: *Swapchain) void {
        const handle = window.device.handle;
        for (swapchain.images[0..swapchain.image_count]) |image| {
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
