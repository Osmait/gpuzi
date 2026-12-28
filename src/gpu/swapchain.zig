//! The images that a surface shows, one after another. Windows and popups have the same ones, and
//! differ only in how many they want, in their mode and in how long they wait for the next one.
//!
//! An image is held from its presentation until the compositor says through a fence that it no
//! longer needs it.

const std = @import("std");
const vk = @import("vulkan");
const stdx = @import("stdx");
const Area = @import("damage.zig").Area;
const Device = @import("device.zig").Device;
const Size = @import("frame_schedule.zig").Size;
const color_range = @import("device.zig").color_range;
const assert = stdx.assert;

const images_max = 8;
/// For a presentation that has to end already, or is about to.
const release_wait_max_ns = std.time.ns_per_s;

pub const Image = struct {
    handle: vk.Image = .null,
    view: vk.ImageView = .null,
    /// The GPU finished drawing it.
    rendered: vk.Semaphore = .null,
    /// The compositor no longer needs anything of its last presentation.
    released: vk.Fence = .null,
    held: bool = false,
};

pub const Swapchain = struct {
    handle: vk.SwapchainKHR = .null,
    size: Size = .{ .width = 0, .height = 0 },
    images: [images_max]Image = @splat(.{}),
    image_count: u32 = 0,

    /// What the surface can do now. Looked at before the swapchain of now is given up, which goes
    /// on being the one of the surface until another one is asked for.
    pub fn look(device: *const Device, surface: vk.SurfaceKHR, size: Size) !Capabilities {
        const capabilities = try device.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(
            device.physical,
            surface,
        );
        // In X11 and on Windows the images are as large as the window, whose size changes without
        // waiting for anybody. In Wayland they give it its size, and it has none of its own.
        const now = capabilities.current_extent;
        if (device.sizes_windows() and (now.width != size.width or now.height != size.height)) {
            return error.SizeChanged;
        }
        return capabilities;
    }

    const Capabilities = vk.SurfaceCapabilitiesKHR;

    pub const Options = struct {
        surface: vk.SurfaceKHR,
        /// What `look` said of the same surface and size.
        capabilities: Capabilities,
        format: vk.SurfaceFormatKHR,
        size: Size,
        images_wanted: u32,
        mode: vk.PresentModeKHR,
        /// What is behind it is seen through what is clear in it, if the compositor can.
        is_clear: bool = false,
        /// The one that this one takes the place of.
        old: vk.SwapchainKHR = .null,
    };

    /// The old one is given up also when this fails.
    pub fn init(device: *Device, options: Options) !Swapchain {
        const capabilities = options.capabilities;
        // Zero means that there is no maximum.
        const most = if (capabilities.max_image_count == 0)
            images_max
        else
            @min(images_max, capabilities.max_image_count);
        const wanted = @max(options.images_wanted, capabilities.min_image_count);
        const is_clear = options.is_clear and
            capabilities.supported_composite_alpha.pre_multiplied_khr;
        const size = options.size;
        const alphas = capabilities.supported_composite_alpha;
        var swapchain: Swapchain = .{ .size = size };
        errdefer swapchain.deinit(device);
        swapchain.handle = try device.handle.createSwapchainKHR(&.{
            .surface = options.surface,
            .min_image_count = @min(most, wanted),
            .image_format = options.format.format,
            .image_color_space = options.format.color_space,
            .image_extent = .{ .width = size.width, .height = size.height },
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = capabilities.current_transform,
            .composite_alpha = if (is_clear)
                .{ .pre_multiplied_khr = true }
            else if (device.sizes_windows() and !alphas.opaque_khr)
                .{ .inherit_khr = true }
            else
                .{ .opaque_khr = true },
            .present_mode = options.mode,
            .clipped = .true,
            .old_swapchain = options.old,
        }, null);
        try swapchain.init_images(device, options.format.format);
        return swapchain;
    }

    fn init_images(swapchain: *Swapchain, device: *const Device, format: vk.Format) !void {
        const handle = device.handle;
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
                .format = format,
                .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
                .subresource_range = color_range,
            }, null);
            image.rendered = try handle.createSemaphore(&.{}, null);
            image.released = try handle.createFence(&.{}, null);
        }
    }

    /// Nobody may use its images any more. Also when there is nothing to destroy.
    pub fn deinit(swapchain: *Swapchain, device: *const Device) void {
        const handle = device.handle;
        for (swapchain.images[0..swapchain.image_count]) |image| {
            handle.destroyFence(image.released, null);
            handle.destroySemaphore(image.rendered, null);
            handle.destroyImageView(image.view, null);
        }
        handle.destroySwapchainKHR(swapchain.handle, null);
        swapchain.* = .{};
    }

    /// To ask for an image without waiting for it. Not zero: the driver of NVIDIA only reads what
    /// the compositor gave back while it waits, so with zero there would never be one (ADR 0101).
    pub const ask_ns: u64 = 100 * std.time.ns_per_us;

    pub const Acquired = union(enum) {
        image: struct {
            index: u32,
            /// Its last presentation was still held, and it ended now.
            was_held: bool,
        },
        /// The surface no longer accepts this swapchain.
        outdated,
        /// None is free yet. What is seen stays.
        late,
    };

    /// The next image to draw on, which is ready when `semaphore` says so. Waits at most `wait_ns`
    /// for one to be free.
    pub fn acquire(
        swapchain: *Swapchain,
        device: *const Device,
        semaphore: vk.Semaphore,
        wait_ns: u64,
    ) !Acquired {
        const acquired = device.handle.acquireNextImageKHR(
            swapchain.handle,
            wait_ns,
            semaphore,
            .null,
        ) catch |failure| switch (failure) {
            error.OutOfDateKHR => return .outdated,
            else => return failure,
        };
        switch (acquired.result) {
            .success, .suboptimal_khr => {},
            else => return .late,
        }
        const image = &swapchain.images[acquired.image_index];
        const was_held = image.held;
        // Having the image again means that its presentation ended, or is about to say so.
        if (was_held) try wait_image(device, image);
        return .{ .image = .{ .index = acquired.image_index, .was_held = was_held } };
    }

    /// Shows an image that was drawn. From here on it is held. `area` is what is different from
    /// what the desktop has, or null when all of it may be. Returns false when the surface does not
    /// accept this swapchain any more.
    pub fn present(swapchain: *Swapchain, device: *const Device, index: u32, area: ?Area) !bool {
        const image = &swapchain.images[index];
        assert(!image.held);
        image.held = true;
        const present_fence: vk.SwapchainPresentFenceInfoEXT = .{
            .swapchain_count = 1,
            .p_fences = @ptrCast(&image.released),
        };
        const changed = area orelse Area{ .x = 0, .y = 0, .width = 0, .height = 0 };
        const box: vk.RectLayerKHR = .{
            .offset = .{ .x = @intCast(changed.x), .y = @intCast(changed.y) },
            .extent = .{ .width = changed.width, .height = changed.height },
            .layer = 0,
        };
        const region: vk.PresentRegionKHR = .{
            .rectangle_count = 1,
            .p_rectangles = @ptrCast(&box),
        };
        const regions: vk.PresentRegionsKHR = .{
            .p_next = &present_fence,
            .swapchain_count = 1,
            .p_regions = @ptrCast(&region),
        };
        const tells = device.tells_changes and area != null;
        _ = device.handle.queuePresentKHR(device.queue, &.{
            .p_next = if (tells) &regions else &present_fence,
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&image.rendered),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&swapchain.handle),
            .p_image_indices = @ptrCast(&index),
        }) catch |failure| switch (failure) {
            error.OutOfDateKHR => return false,
            else => return failure,
        };
        return true;
    }

    /// Asks without waiting, and returns how many images were released since the last time.
    pub fn collect_released(swapchain: *Swapchain, device: *const Device) !u32 {
        var count: u32 = 0;
        for (swapchain.images[0..swapchain.image_count]) |*image| {
            if (!image.held) continue;
            if (try device.handle.getFenceStatus(image.released) != .success) continue;
            try give_back(device, image);
            count += 1;
        }
        return count;
    }

    /// The compositor still needs one of its images.
    pub fn is_held(swapchain: *const Swapchain) bool {
        for (swapchain.images[0..swapchain.image_count]) |image| if (image.held) return true;
        return false;
    }

    pub fn wait_released(swapchain: *Swapchain, device: *const Device) !void {
        for (swapchain.images[0..swapchain.image_count]) |*image| {
            if (image.held) try wait_image(device, image);
        }
    }

    fn wait_image(device: *const Device, image: *Image) !void {
        const fences = [_]vk.Fence{image.released};
        const result = try device.handle.waitForFences(&fences, .true, release_wait_max_ns);
        // The image cannot be used, so only starting again helps, as with a device that is lost
        // (ADR 0095).
        if (result != .success) return error.DeviceLost;
        try give_back(device, image);
    }

    fn give_back(device: *const Device, image: *Image) !void {
        try device.handle.resetFences(&.{image.released});
        image.held = false;
    }
};
