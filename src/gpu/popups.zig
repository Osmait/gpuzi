//! The images of the popups of a window (ADR 0038). Each popup has its own surface and swapchain,
//! and draws its part of the scene after the frame of the window, with the glyphs of the window.
//!
//! A popup is not paced: the window is. When its image is not ready at once, it keeps showing the
//! last one, and the next frame draws it again. The swapchain of a popup that closed stays for the
//! next one, which saves the slow part of opening it (ADR 0034).
//!
//! So its mode is always `MAILBOX`. With `FIFO` the driver waits inside of `present` until the
//! compositor answered the last image, and nobody answers for a popup that is not seen (ADR 0094).

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("frame_schedule.zig").Size;
const color_range = @import("device.zig").color_range;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const assert = stdx.assert;

pub const popups_max = 4;

const images_max = 8;
/// Its images are small: one shown, one leaving, one that waits and the one that replaces it.
const images_wanted = 4;
const release_wait_max_ns = std.time.ns_per_s;

/// What one popup shows now.
pub const PopupDraw = struct {
    /// Its `wl_surface`, which must outlive the window.
    surface: *anyopaque,
    /// In pixels.
    size: Size,
    /// Where it starts in the scene, in whole pixels.
    offset: [2]f32,
    primitives: []const scene.Primitive,
};

const Image = struct {
    handle: vk.Image = .null,
    view: vk.ImageView = .null,
    rendered: vk.Semaphore = .null,
    /// The compositor no longer needs it.
    released: vk.Fence = .null,
    held: bool = false,
};

pub const Popup = struct {
    /// The `wl_surface` of `surface`.
    owner: ?*anyopaque = null,
    surface: vk.SurfaceKHR = .null,
    swapchain: vk.SwapchainKHR = .null,
    size: Size = .{ .width = 0, .height = 0 },
    images: [images_max]Image = @splat(.{}),
    image_count: u32 = 0,
    acquired: [frames_in_flight]vk.Semaphore = @splat(.null),
    /// Each turn uses the next slot. A slot is busy until its fence is waited.
    turn: u32 = 0,
    busy: [frames_in_flight]bool = @splat(false),

    /// Returns false when it could not be drawn now, and then it shows its last image.
    pub fn draw(
        popup: *Popup,
        device: *Device,
        renderer: *Renderer,
        index: u32,
        format: vk.SurfaceFormatKHR,
        content: PopupDraw,
    ) !bool {
        // One that is too tall loses its end, as it would below the end of the screen.
        const size = device.limited(content.size);
        assert(!size.is_empty());
        if (popup.owner != content.surface) try popup.take(device, content.surface);
        if (!std.meta.eql(popup.size, size)) {
            try popup.wait_busy(renderer, index);
            try popup.wait_released(device);
            popup.destroy_swapchain(device);
            try popup.create_swapchain(device, format, size);
        }
        const turn = popup.turn;
        const slot = index * frames_in_flight + turn;
        if (popup.busy[turn]) try renderer.wait_popup(slot);
        popup.busy[turn] = false;
        const handle = device.handle;
        const acquired = handle.acquireNextImageKHR(
            popup.swapchain,
            0,
            popup.acquired[turn],
            .null,
        ) catch |failure| switch (failure) {
            // Made again with the next frame.
            error.OutOfDateKHR => {
                popup.size = .{ .width = 0, .height = 0 };
                return false;
            },
            else => return failure,
        };
        switch (acquired.result) {
            .success, .suboptimal_khr => {},
            // None is free yet: what is seen stays.
            else => return false,
        }
        const image = &popup.images[acquired.image_index];
        if (image.held) try give_back(device, image);
        try renderer.draw_popup(slot, .{
            .image = image.handle,
            .view = image.view,
            .size = size,
            .offset = content.offset,
            .after = .{ .present = .{ .wait = popup.acquired[turn], .signal = image.rendered } },
        }, .transparent, content.primitives);
        popup.busy[turn] = true;
        popup.turn = (turn + 1) % frames_in_flight;
        image.held = true;
        return popup.present(device, image, acquired.image_index);
    }

    /// Draws on another surface from now on. Surfaces of popups stay, so this is rare.
    fn take(popup: *Popup, device: *Device, surface: *anyopaque) !void {
        if (popup.owner != null) {
            try device.handle.deviceWaitIdle();
            try popup.wait_released(device);
        }
        popup.destroy(device);
        popup.surface = try device.instance.createWaylandSurfaceKHR(&.{
            .display = @ptrCast(device.options.display.?),
            .surface = @ptrCast(surface),
        }, null);
        popup.owner = surface;
        for (&popup.acquired) |*semaphore| {
            semaphore.* = try device.handle.createSemaphore(&.{}, null);
        }
    }

    fn present(popup: *Popup, device: *Device, image: *Image, image_index: u32) !bool {
        const handle = device.handle;
        const present_fence: vk.SwapchainPresentFenceInfoEXT = .{
            .swapchain_count = 1,
            .p_fences = @ptrCast(&image.released),
        };
        _ = handle.queuePresentKHR(device.queue, &.{
            .p_next = &present_fence,
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&image.rendered),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&popup.swapchain),
            .p_image_indices = @ptrCast(&image_index),
        }) catch |failure| switch (failure) {
            error.OutOfDateKHR => {
                popup.size = .{ .width = 0, .height = 0 };
                return false;
            },
            else => return failure,
        };
        return true;
    }

    /// Nothing that the GPU draws uses its images afterwards.
    fn wait_busy(popup: *Popup, renderer: *Renderer, index: u32) !void {
        for (&popup.busy, 0..) |*busy, turn| {
            if (!busy.*) continue;
            try renderer.wait_popup(index * frames_in_flight + @as(u32, @intCast(turn)));
            busy.* = false;
        }
    }

    fn give_back(device: *Device, image: *Image) !void {
        const fences = [_]vk.Fence{image.released};
        const result = try device.handle.waitForFences(&fences, .true, release_wait_max_ns);
        // As a device that is lost, which is replaced (ADR 0095).
        if (result != .success) return error.DeviceLost;
        try device.handle.resetFences(&fences);
        image.held = false;
    }

    fn wait_released(popup: *Popup, device: *Device) !void {
        for (popup.images[0..popup.image_count]) |*image| {
            if (image.held) try give_back(device, image);
        }
    }

    fn create_swapchain(
        popup: *Popup,
        device: *Device,
        format: vk.SurfaceFormatKHR,
        size: Size,
    ) !void {
        assert(popup.swapchain == .null);
        const capabilities = try device.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(
            device.physical,
            popup.surface,
        );
        const most = if (capabilities.max_image_count == 0)
            images_max
        else
            @min(images_max, capabilities.max_image_count);
        // Its corners are round, so what is around them has to be seen through.
        const supported = capabilities.supported_composite_alpha;
        const alpha: vk.CompositeAlphaFlagsKHR = if (supported.pre_multiplied_khr)
            .{ .pre_multiplied_khr = true }
        else
            .{ .opaque_khr = true };
        errdefer popup.destroy_swapchain(device);
        popup.swapchain = try device.handle.createSwapchainKHR(&.{
            .surface = popup.surface,
            .min_image_count = @min(most, @max(images_wanted, capabilities.min_image_count)),
            .image_format = format.format,
            .image_color_space = format.color_space,
            .image_extent = .{ .width = size.width, .height = size.height },
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = capabilities.current_transform,
            .composite_alpha = alpha,
            .present_mode = .mailbox_khr,
            .clipped = .true,
        }, null);
        const handle = device.handle;
        var images: [images_max]vk.Image = undefined;
        var count: u32 = images.len;
        const result = try handle.getSwapchainImagesKHR(popup.swapchain, &count, &images);
        if (result == .incomplete) return error.TooManyImages;
        popup.image_count = count;
        for (popup.images[0..count], images[0..count]) |*image, image_handle| {
            image.handle = image_handle;
            image.view = try handle.createImageView(&.{
                .image = image_handle,
                .view_type = .@"2d",
                .format = format.format,
                .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
                .subresource_range = color_range,
            }, null);
            image.rendered = try handle.createSemaphore(&.{}, null);
            image.released = try handle.createFence(&.{}, null);
        }
        popup.size = size;
    }

    fn destroy_swapchain(popup: *Popup, device: *const Device) void {
        const handle = device.handle;
        for (popup.images[0..popup.image_count]) |image| {
            handle.destroyFence(image.released, null);
            handle.destroySemaphore(image.rendered, null);
            handle.destroyImageView(image.view, null);
        }
        handle.destroySwapchainKHR(popup.swapchain, null);
        popup.images = @splat(.{});
        popup.image_count = 0;
        popup.swapchain = .null;
        popup.size = .{ .width = 0, .height = 0 };
    }

    /// The GPU must be idle. Also when there is nothing to destroy.
    pub fn destroy(popup: *Popup, device: *Device) void {
        // Destroying waits for the device to be idle, which also ends every present.
        popup.wait_released(device) catch {};
        popup.busy = @splat(false);
        popup.destroy_swapchain(device);
        for (&popup.acquired) |*semaphore| {
            device.handle.destroySemaphore(semaphore.*, null);
            semaphore.* = .null;
        }
        device.instance.destroySurfaceKHR(popup.surface, null);
        popup.* = .{};
    }
};
