//! Draws a scene to memory instead of a window, for tests and screenshots.

const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("frame_schedule.zig").Size;
const color_range = @import("device.zig").color_range;
const assert = stdx.assert;

const format: vk.Format = .r8g8b8a8_unorm;
const bytes_per_pixel = 4;
const side_max = 8_192;

const readback_memory = [_]vk.MemoryPropertyFlags{
    .{ .host_visible = true, .host_coherent = true, .host_cached = true },
    .{ .host_visible = true, .host_coherent = true },
};

pub const Offscreen = struct {
    device: *const Device,
    size: Size,
    renderer: Renderer,
    image: vk.Image = .null,
    memory: vk.DeviceMemory = .null,
    view: vk.ImageView = .null,
    pixels: Buffer = .{},

    pub fn init(device: *const Device, size: Size, capacity: u32) !Offscreen {
        assert(!size.is_empty());
        assert(size.width <= side_max);
        assert(size.height <= side_max);
        var offscreen: Offscreen = .{
            .device = device,
            .size = size,
            .renderer = try .init(device, format, capacity),
        };
        errdefer offscreen.deinit();
        try offscreen.init_image();
        offscreen.pixels = try .init(
            device,
            size.width * size.height * bytes_per_pixel,
            .{ .transfer_dst = true },
            &readback_memory,
        );
        return offscreen;
    }

    fn init_image(offscreen: *Offscreen) !void {
        const handle = offscreen.device.handle;
        const size = offscreen.size;
        offscreen.image = try handle.createImage(&.{
            .image_type = .@"2d",
            .format = format,
            .extent = .{ .width = size.width, .height = size.height, .depth = 1 },
            .mip_levels = 1,
            .array_layers = 1,
            .samples = .{ .@"1" = true },
            .tiling = .optimal,
            .usage = .{ .color_attachment = true, .transfer_src = true },
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        }, null);
        const requirements = handle.getImageMemoryRequirements(offscreen.image);
        const wishes = [_]vk.MemoryPropertyFlags{.{ .device_local = true }};
        offscreen.memory = try offscreen.device.allocate(requirements, &wishes);
        try handle.bindImageMemory(offscreen.image, offscreen.memory, 0);
        offscreen.view = try handle.createImageView(&.{
            .image = offscreen.image,
            .view_type = .@"2d",
            .format = format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = color_range,
        }, null);
    }

    pub fn deinit(offscreen: *Offscreen) void {
        const handle = offscreen.device.handle;
        offscreen.pixels.deinit(offscreen.device);
        handle.destroyImageView(offscreen.view, null);
        handle.destroyImage(offscreen.image, null);
        handle.freeMemory(offscreen.memory, null);
        offscreen.renderer.deinit();
        offscreen.* = undefined;
    }

    /// RGBA, row after row, colors multiplied by alpha. Valid until the next call.
    pub fn draw(
        offscreen: *Offscreen,
        background: scene.Color,
        content: []const scene.Primitive,
    ) ![]const u8 {
        const slot = 0;
        try offscreen.renderer.draw(slot, .{
            .image = offscreen.image,
            .view = offscreen.view,
            .size = offscreen.size,
            .after = .{ .copy_to = offscreen.pixels.handle },
        }, background, content);
        try offscreen.renderer.wait(slot);
        return offscreen.pixels.bytes;
    }
};
