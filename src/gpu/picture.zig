//! An image in the memory of the GPU that is drawn like a window, and its pixels where the app can
//! read them: for a scene without a window, and for a window that is painted into a picture too
//! (ADR 0142).

const vk = @import("vulkan");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const Size = @import("frame_schedule.zig").Size;
const color_range = @import("device.zig").color_range;
const picture_bytes = @import("picture_pixels.zig").picture_bytes;
const assert = stdx.assert;

const readback_memory = [_]vk.MemoryPropertyFlags{
    .{ .host_visible = true, .host_coherent = true, .host_cached = true },
    .{ .host_visible = true, .host_coherent = true },
};

pub const Picture = struct {
    device: *const Device,
    size: Size,
    image: vk.Image = .null,
    memory: vk.DeviceMemory = .null,
    view: vk.ImageView = .null,
    pixels: Buffer = .{},
    /// Whether the numbers of its colors are those of Display P3, and not those of sRGB.
    is_display_p3: bool = false,

    pub fn init(device: *const Device, size: Size, format: vk.Format) !Picture {
        assert(!size.is_empty());
        const bytes_count = picture_bytes(size) orelse return error.PictureTooLarge;
        const handle = device.handle;
        var picture: Picture = .{ .device = device, .size = size };
        errdefer picture.deinit();
        picture.image = try handle.createImage(&.{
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
        const requirements = handle.getImageMemoryRequirements(picture.image);
        const wishes = [_]vk.MemoryPropertyFlags{ .{ .device_local = true }, .{} };
        picture.memory = try device.allocate(requirements, &wishes);
        try handle.bindImageMemory(picture.image, picture.memory, 0);
        picture.view = try handle.createImageView(&.{
            .image = picture.image,
            .view_type = .@"2d",
            .format = format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = color_range,
        }, null);
        const usage: vk.BufferUsageFlags = .{ .transfer_dst = true };
        picture.pixels = try .init(device, bytes_count, usage, &readback_memory);
        return picture;
    }

    /// The GPU must have finished with it. Also cleans up an `init` that stopped half way.
    pub fn deinit(picture: *Picture) void {
        const handle = picture.device.handle;
        picture.pixels.deinit(picture.device);
        handle.destroyImageView(picture.view, null);
        handle.destroyImage(picture.image, null);
        handle.freeMemory(picture.memory, null);
        picture.* = undefined;
    }

    /// Row after row, once the GPU has finished.
    pub fn bytes(picture: *const Picture) []u8 {
        return picture.pixels.bytes;
    }
};
