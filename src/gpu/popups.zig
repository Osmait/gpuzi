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
const Swapchain = @import("swapchain.zig").Swapchain;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const assert = stdx.assert;

pub const popups_max = 4;

/// Its images are small: one shown, one leaving, one that waits and the one that replaces it.
const images_wanted = 4;

/// Swapchains that were replaced and still have an image on the screen: the one before this one,
/// and the one before that while the compositor has not heard of it.
const retired_max = 2;

/// What one popup shows now.
pub const PopupDraw = struct {
    /// Its `wl_surface`, or its number in X11, which must outlive the window.
    surface: *anyopaque,
    /// In pixels, and no larger than `Window.limited` allows.
    size: Size,
    /// Where it starts in the scene, in whole pixels.
    offset: [2]f32,
    primitives: []const scene.Primitive,
};

pub const Popup = struct {
    /// The `wl_surface` of `surface`.
    owner: ?*anyopaque = null,
    surface: vk.SurfaceKHR = .null,
    swapchain: Swapchain = .{},
    retired: [retired_max]Swapchain = @splat(.{}),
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
        mode: vk.PresentModeKHR,
        content: PopupDraw,
    ) !bool {
        const size = content.size;
        assert(!size.is_empty());
        assert(std.meta.eql(size, device.limited(size)));
        if (popup.owner != content.surface) {
            try popup.wait_busy(renderer, index);
            try popup.take(device, content.surface);
        }
        try popup.reclaim(device);
        const swapchain = &popup.swapchain;
        if (!std.meta.eql(swapchain.size, size)) {
            const old = swapchain.handle;
            const place = popup.retired_place();
            if (old != .null and place == null) return false;
            const now = try Swapchain.look(device, popup.surface, size);
            try popup.wait_busy(renderer, index);
            if (old != .null) place.?.* = swapchain.*;
            // Also when there is no new one, the old one is of no more use.
            swapchain.* = .{};
            swapchain.* = try .init(device, .{
                .surface = popup.surface,
                .capabilities = now,
                .format = format,
                .size = size,
                .images_wanted = images_wanted,
                .mode = mode,
                // Its corners are round, so what is around them has to be seen through.
                .is_clear = true,
                .old = old,
            });
        }
        const turn = popup.turn;
        const slot = index * frames_in_flight + turn;
        if (popup.busy[turn]) try renderer.wait_popup(slot);
        popup.busy[turn] = false;
        const acquired = try swapchain.acquire(device, popup.acquired[turn], Swapchain.ask_ns);
        const image_index = switch (acquired) {
            .image => |image| image.index,
            .outdated => {
                popup.make_again();
                return false;
            },
            .late => return false,
        };
        const image = &swapchain.images[image_index];
        try renderer.draw_popup(slot, .{
            .image = image.handle,
            .view = image.view,
            .size = size,
            .offset = content.offset,
            .after = .{ .present = .{ .wait = popup.acquired[turn], .signal = image.rendered } },
        }, .transparent, content.primitives);
        popup.busy[turn] = true;
        popup.turn = (turn + 1) % frames_in_flight;
        const is_seen = try swapchain.present(device, image_index, null);
        if (!is_seen) popup.make_again();
        return is_seen;
    }

    /// Destroys what was replaced and is no longer seen. The compositor may keep the image that it
    /// shows until it gets another one, so nobody waits for that.
    fn reclaim(popup: *Popup, device: *Device) !void {
        for (&popup.retired) |*retired| {
            if (retired.handle == .null) continue;
            _ = try retired.collect_released(device);
            if (!retired.is_held()) retired.deinit(device);
        }
    }

    fn retired_place(popup: *Popup) ?*Swapchain {
        for (&popup.retired) |*retired| if (retired.handle == .null) return retired;
        return null;
    }

    fn wait_released(popup: *Popup, device: *Device) !void {
        for (&popup.retired) |*retired| try retired.wait_released(device);
        try popup.swapchain.wait_released(device);
    }

    /// Its swapchain is replaced with the next frame.
    fn make_again(popup: *Popup) void {
        popup.swapchain.size = .{ .width = 0, .height = 0 };
    }

    /// Draws on another surface from now on. Surfaces of popups stay, so this is rare. The GPU may
    /// not be drawing it, and nobody may have to wait for its fences any more.
    fn take(popup: *Popup, device: *Device, surface: *anyopaque) !void {
        if (popup.owner != null) {
            try device.handle.deviceWaitIdle();
            try popup.wait_released(device);
        }
        popup.destroy(device);
        errdefer popup.destroy(device);
        popup.surface = try device.create_surface(surface);
        popup.owner = surface;
        for (&popup.acquired) |*semaphore| {
            semaphore.* = try device.handle.createSemaphore(&.{}, null);
        }
    }

    /// Nothing that the GPU draws uses its images afterwards.
    fn wait_busy(popup: *Popup, renderer: *Renderer, index: u32) !void {
        for (&popup.busy, 0..) |*busy, turn| {
            if (!busy.*) continue;
            try renderer.wait_popup(index * frames_in_flight + @as(u32, @intCast(turn)));
            busy.* = false;
        }
    }

    /// The GPU must be idle. Also when there is nothing to destroy.
    pub fn destroy(popup: *Popup, device: *Device) void {
        // Destroying waits for the device to be idle, which also ends every present.
        popup.wait_released(device) catch {};
        popup.busy = @splat(false);
        for (&popup.retired) |*retired| retired.deinit(device);
        popup.swapchain.deinit(device);
        for (&popup.acquired) |*semaphore| {
            device.handle.destroySemaphore(semaphore.*, null);
            semaphore.* = .null;
        }
        device.instance.destroySurfaceKHR(popup.surface, null);
        popup.* = .{};
    }
};
