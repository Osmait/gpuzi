//! Draws a scene to memory instead of a window, for tests and screenshots. Like a window, it may
//! have two frames in flight.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const Glyphs = @import("glyphs.zig").Glyphs;
const PipelineMaker = @import("pipeline_maker.zig").PipelineMaker;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("frame_schedule.zig").Size;
const color_range = @import("device.zig").color_range;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const assert = stdx.assert;

const format: vk.Format = .r8g8b8a8_unorm;
const bytes_per_pixel = 4;

const readback_memory = [_]vk.MemoryPropertyFlags{
    .{ .host_visible = true, .host_coherent = true, .host_cached = true },
    .{ .host_visible = true, .host_coherent = true },
};

/// What a frame draws to.
const Picture = struct {
    image: vk.Image = .null,
    memory: vk.DeviceMemory = .null,
    view: vk.ImageView = .null,
    pixels: Buffer = .{},
};

pub const Offscreen = struct {
    /// Of an image, in pixels.
    pub const side_max = 8_192;

    /// A small GPU may have less.
    pub fn side_max_of(device: *const Device) u32 {
        return @min(side_max, device.side_max);
    }

    device: *const Device,
    size: Size,
    renderer: ?Renderer = null,
    /// What the caller asks between `start` and `submit`.
    glyphs: Glyphs,
    pictures: [frames_in_flight]Picture = @splat(.{}),
    slot_next: u32 = 0,

    pub const Options = struct {
        size: Size,
        primitives_max: u32,
        glyphs: Glyphs.Limits = .{},
        smoothing: stdx.Smoothing = .gray,
        /// Turns the numbers of Display P3 into those of sRGB, for a desktop that takes no others.
        narrows: bool = false,
        /// As in a window.
        maker: ?*PipelineMaker = null,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        device: *const Device,
        options: Options,
    ) !Offscreen {
        const size = options.size;
        assert(!size.is_empty());
        assert(size.width <= side_max);
        assert(size.height <= side_max);
        var offscreen: Offscreen = .{
            .device = device,
            .size = size,
            .glyphs = try .init(allocator, options.glyphs),
        };
        errdefer offscreen.deinit(allocator);
        offscreen.glyphs.is_striped = options.smoothing == .stripes;
        offscreen.renderer = try .init(device, format, .{
            .primitives_max = options.primitives_max,
            .glyphs = options.glyphs,
            .smoothing = options.smoothing,
            .narrows = options.narrows,
            .maker = options.maker,
        });
        for (&offscreen.pictures) |*picture| try offscreen.init_picture(picture);
        return offscreen;
    }

    fn init_picture(offscreen: *const Offscreen, picture: *Picture) !void {
        const handle = offscreen.device.handle;
        const size = offscreen.size;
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
        picture.memory = try offscreen.device.allocate(requirements, &wishes);
        try handle.bindImageMemory(picture.image, picture.memory, 0);
        picture.view = try handle.createImageView(&.{
            .image = picture.image,
            .view_type = .@"2d",
            .format = format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = color_range,
        }, null);
        picture.pixels = try .init(
            offscreen.device,
            size.width * size.height * bytes_per_pixel,
            .{ .transfer_dst = true },
            &readback_memory,
        );
    }

    /// Every frame must have been waited for.
    pub fn deinit(offscreen: *Offscreen, allocator: std.mem.Allocator) void {
        const handle = offscreen.device.handle;
        for (&offscreen.pictures) |*picture| {
            picture.pixels.deinit(offscreen.device);
            handle.destroyImageView(picture.view, null);
            handle.destroyImage(picture.image, null);
            handle.freeMemory(picture.memory, null);
        }
        if (offscreen.renderer) |*renderer| renderer.deinit();
        offscreen.glyphs.deinit(allocator);
        offscreen.* = undefined;
    }

    /// From here until `submit` the caller may ask for glyphs. Returns the slot of the frame, whose
    /// last frame must have been waited for.
    pub fn start(offscreen: *Offscreen) u32 {
        const slot = offscreen.slot_next;
        offscreen.glyphs.start_frame(slot, offscreen.renderer.?.staging(slot));
        return slot;
    }

    pub fn submit(
        offscreen: *Offscreen,
        slot: u32,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !void {
        assert(slot == offscreen.slot_next);
        const picture = offscreen.pictures[slot];
        try offscreen.renderer.?.draw(slot, .{
            .image = picture.image,
            .view = picture.view,
            .size = offscreen.size,
            .after = .{ .copy_to = picture.pixels.handle },
        }, .{
            .background = background,
            .primitives = content,
            .uploads = offscreen.glyphs.uploads(),
            .videos = offscreen.glyphs.videos,
            .videos_named = offscreen.glyphs.videos_named,
        });
        offscreen.glyphs.submitted(slot);
        offscreen.slot_next = (slot + 1) % frames_in_flight;
    }

    /// RGBA, row after row, colors multiplied by alpha. Valid until the slot is used again.
    pub fn wait(offscreen: *Offscreen, slot: u32) ![]const u8 {
        try offscreen.renderer.?.wait(slot);
        offscreen.glyphs.rendered(slot);
        return offscreen.pictures[slot].pixels.bytes;
    }

    /// All of it at once. Starts the frame too, when the caller had no glyphs to ask for.
    pub fn draw(
        offscreen: *Offscreen,
        background: scene.Color,
        content: []const scene.Primitive,
    ) ![]const u8 {
        const slot = if (offscreen.glyphs.is_building) offscreen.slot_next else offscreen.start();
        try offscreen.submit(slot, background, content);
        return offscreen.wait(slot);
    }

    /// How long the GPU took for the last frame that was waited for in this slot.
    pub fn duration_ns(offscreen: *const Offscreen, slot: u32) !?u64 {
        return offscreen.renderer.?.duration_ns(slot);
    }
};
