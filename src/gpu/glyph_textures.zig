//! The two atlases in the memory of the GPU, and how the shader sees them. One that becomes taller
//! is another image with what the first one had (ADR 0160).
//!
//! The shader reads single texels, so there is no sampler: a glyph is never made larger or smaller,
//! and what is next to it in the atlas can never show.

const std = @import("std");
const vk = @import("vulkan");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Glyphs = @import("glyphs.zig").Glyphs;
const Kind = @import("glyphs.zig").Kind;
const first_height = @import("glyphs.zig").first_height;
const Upload = @import("glyphs.zig").Upload;
const VideoTextures = @import("video_textures.zig").VideoTextures;
const color_range = @import("device.zig").color_range;
const assert = stdx.assert;

/// How many copies go in one call. They are written on the stack.
const regions_max = 64;

/// One for the glyphs alone, and one with the videos of a window that shows some.
const sets_max = 2;
const videos_max = stdx.videos_max;
/// The two atlases, and two for each video. In the order of the bindings.
const set_views_count = Textures.len + 2 * videos_max;

pub const Texture = struct {
    image: vk.Image = .null,
    memory: vk.DeviceMemory = .null,
    view: vk.ImageView = .null,

    /// Also of one whose `init` stopped half way.
    pub fn deinit(texture: *Texture, device: *const Device) void {
        const handle = device.handle;
        handle.destroyImageView(texture.view, null);
        handle.destroyImage(texture.image, null);
        handle.freeMemory(texture.memory, null);
        texture.* = .{};
    }
};

const Textures = std.EnumArray(Kind, Texture);

pub const GlyphTextures = struct {
    textures: Textures = .initFill(.{}),
    set_layout: vk.DescriptorSetLayout = .null,
    pool: vk.DescriptorPool = .null,
    set: vk.DescriptorSet = .null,
    /// Whether the GPU was told to prepare them, which is part of the first frame.
    is_ready: bool = false,

    pub fn init(device: *const Device, limits: Glyphs.Limits) !GlyphTextures {
        var glyph_textures: GlyphTextures = .{};
        errdefer glyph_textures.deinit(device);
        for (std.enums.values(Kind)) |kind| {
            const texture = glyph_textures.textures.getPtr(kind);
            try init_texture(device, texture, format_of(kind), .{
                .width = limits.side(kind),
                .height = first_height(&limits, kind),
                .depth = 1,
            }, usage_of(device, kind));
        }
        try glyph_textures.init_sets(device);
        glyph_textures.set = try glyph_textures.make_set(device, null);
        return glyph_textures;
    }

    /// Another texture takes the place of the one of `kind`, of which it has the first `height`
    /// rows. The GPU must have finished, and `command` is not in use. When it fails, all is as it
    /// was. The sets have to be written again.
    pub fn grow(
        glyph_textures: *GlyphTextures,
        device: *const Device,
        command: vk.CommandBufferProxy,
        kind: Kind,
        extent: vk.Extent3D,
        height: u32,
    ) !void {
        assert(height < extent.height);
        const texture = glyph_textures.textures.getPtr(kind);
        var taller: Texture = .{};
        errdefer taller.deinit(device);
        try init_texture(device, &taller, format_of(kind), extent, usage_of(device, kind));
        // Before the first frame there is nothing in it.
        if (glyph_textures.is_ready) {
            try command.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
            copy_rows(command, texture.image, taller.image, .{
                .width = extent.width,
                .height = height,
                .depth = 1,
            });
            try command.endCommandBuffer();
            try device.handle.queueSubmit2(device.queue, &.{.{
                .command_buffer_info_count = 1,
                .p_command_buffer_infos = &.{.{
                    .command_buffer = command.handle,
                    .device_mask = 0,
                }},
            }}, .null);
            try device.handle.deviceWaitIdle();
        }
        texture.deinit(device);
        texture.* = taller;
    }

    fn copy_rows(
        command: vk.CommandBufferProxy,
        from: vk.Image,
        to: vk.Image,
        extent: vk.Extent3D,
    ) void {
        change(command, from, .{
            .src_stage_mask = .{ .fragment_shader = true },
            .src_access_mask = .{},
            .dst_stage_mask = .{ .copy = true },
            .dst_access_mask = .{ .transfer_read = true },
            .old_layout = .shader_read_only_optimal,
            .new_layout = .transfer_src_optimal,
        });
        change(command, to, .{
            .src_stage_mask = .{},
            .src_access_mask = .{},
            .dst_stage_mask = .{ .copy = true },
            .dst_access_mask = .{ .transfer_write = true },
            .old_layout = .undefined,
            .new_layout = .transfer_dst_optimal,
        });
        const layer: vk.ImageSubresourceLayers = .{
            .aspect_mask = .{ .color = true },
            .mip_level = 0,
            .base_array_layer = 0,
            .layer_count = 1,
        };
        const corner: vk.Offset3D = .{ .x = 0, .y = 0, .z = 0 };
        command.copyImage(from, .transfer_src_optimal, to, .transfer_dst_optimal, &.{.{
            .src_subresource = layer,
            .src_offset = corner,
            .dst_subresource = layer,
            .dst_offset = corner,
            .extent = extent,
        }});
        change(command, to, .{
            .src_stage_mask = .{ .copy = true },
            .src_access_mask = .{ .transfer_write = true },
            .dst_stage_mask = .{ .fragment_shader = true },
            .dst_access_mask = .{ .shader_sampled_read = true },
            .old_layout = .transfer_dst_optimal,
            .new_layout = .shader_read_only_optimal,
        });
    }

    fn format_of(kind: Kind) vk.Format {
        return switch (kind) {
            .letter => .r8_unorm,
            .picture => .r8g8b8a8_unorm,
        };
    }

    fn usage_of(device: *const Device, kind: Kind) vk.ImageUsageFlags {
        var usage = copied_texture;
        usage.transfer_src = true;
        // The lines that the card works out are painted there (ADR 0161).
        usage.color_attachment = kind == .letter and device.marks_lines;
        return usage;
    }

    /// The GPU must have finished. Also cleans up an `init` that stopped half way.
    pub fn deinit(glyph_textures: *GlyphTextures, device: *const Device) void {
        const handle = device.handle;
        // The set ends with its pool.
        handle.destroyDescriptorPool(glyph_textures.pool, null);
        handle.destroyDescriptorSetLayout(glyph_textures.set_layout, null);
        for (&glyph_textures.textures.values) |*texture| texture.deinit(device);
        glyph_textures.* = undefined;
    }

    fn init_sets(glyph_textures: *GlyphTextures, device: *const Device) !void {
        const handle = device.handle;
        var bindings: [Textures.len + 2]vk.DescriptorSetLayoutBinding = undefined;
        for (&bindings, 0..) |*binding, index| binding.* = .{
            .binding = @intCast(index),
            .descriptor_type = .sampled_image,
            .descriptor_count = if (index < Textures.len) 1 else videos_max,
            .stage_flags = .{ .fragment = true },
        };
        glyph_textures.set_layout = try handle.createDescriptorSetLayout(&.{
            .binding_count = bindings.len,
            .p_bindings = &bindings,
        }, null);
        glyph_textures.pool = try handle.createDescriptorPool(&.{
            .max_sets = sets_max,
            .pool_size_count = 1,
            .p_pool_sizes = &.{.{
                .type = .sampled_image,
                .descriptor_count = sets_max * set_views_count,
            }},
        }, null);
    }

    /// The shader may look at everything, so where there is no video it finds the pictures.
    pub fn make_set(
        glyph_textures: *const GlyphTextures,
        device: *const Device,
        videos: ?*const VideoTextures,
    ) !vk.DescriptorSet {
        const handle = device.handle;
        var sets: [1]vk.DescriptorSet = undefined;
        try handle.allocateDescriptorSets(&.{
            .descriptor_pool = glyph_textures.pool,
            .descriptor_set_count = 1,
            .p_set_layouts = &.{glyph_textures.set_layout},
        }, &sets);
        glyph_textures.write_set(device, sets[0], videos);
        return sets[0];
    }

    /// No frame on its way may use the set, and what was recorded with it cannot be sent again.
    pub fn write_set(
        glyph_textures: *const GlyphTextures,
        device: *const Device,
        set: vk.DescriptorSet,
        videos: ?*const VideoTextures,
    ) void {
        const pictures = glyph_textures.textures.get(.picture).view;
        var views: [set_views_count]vk.ImageView = @splat(pictures);
        views[0] = glyph_textures.textures.get(.letter).view;
        if (videos) |all| for (0..2) |plane| {
            for (views[Textures.len + plane * videos_max ..][0..videos_max], 0..) |*view, index| {
                const own = all.planes[index][plane].view;
                if (own != .null) view.* = own;
            }
        };
        var images: [set_views_count]vk.DescriptorImageInfo = undefined;
        for (&images, views) |*image, view| image.* = .{
            .sampler = .null,
            .image_view = view,
            .image_layout = .shader_read_only_optimal,
        };
        var first: u32 = 0;
        for (0..Textures.len + 2) |index| {
            const count: u32 = if (index < Textures.len) 1 else videos_max;
            device.handle.updateDescriptorSets(&.{.{
                .dst_set = set,
                .dst_binding = @intCast(index),
                .dst_array_element = 0,
                .descriptor_count = count,
                .descriptor_type = .sampled_image,
                .p_image_info = images[first..].ptr,
                .p_buffer_info = undefined,
                .p_texel_buffer_view = undefined,
            }}, null);
            first += count;
        }
        assert(first == set_views_count);
    }

    /// Copies the pixels of the new glyphs. Goes before the render pass that reads them.
    ///
    /// Earlier frames may still read the same atlas. The first barrier waits for them, and what
    /// they read is never where something is written (A10).
    pub fn record_uploads(
        glyph_textures: *const GlyphTextures,
        command: vk.CommandBufferProxy,
        staging: vk.Buffer,
        uploads: []const Upload,
    ) void {
        var has_uploads: std.EnumArray(Kind, bool) = .initFill(false);
        for (uploads) |upload| has_uploads.set(upload.kind, true);
        for (std.enums.values(Kind)) |kind| {
            // The shader may look at both, so the first frame has to prepare both.
            if (glyph_textures.is_ready and !has_uploads.get(kind)) continue;
            const image = glyph_textures.textures.get(kind).image;
            change(command, image, .{
                .src_stage_mask = .{ .fragment_shader = true },
                .src_access_mask = .{},
                .dst_stage_mask = .{ .copy = true },
                .dst_access_mask = .{ .transfer_write = true },
                // What the first frame finds there means nothing, and nobody reads it.
                .old_layout = if (glyph_textures.is_ready)
                    .shader_read_only_optimal
                else
                    .undefined,
                .new_layout = .transfer_dst_optimal,
            });
            copy(command, staging, image, uploads, kind);
            change(command, image, .{
                .src_stage_mask = .{ .copy = true },
                .src_access_mask = .{ .transfer_write = true },
                .dst_stage_mask = .{ .fragment_shader = true },
                .dst_access_mask = .{ .shader_sampled_read = true },
                .old_layout = .transfer_dst_optimal,
                .new_layout = .shader_read_only_optimal,
            });
        }
    }
};

/// Of a texture that gets its pixels from a buffer.
pub const copied_texture: vk.ImageUsageFlags = .{ .sampled = true, .transfer_dst = true };

pub fn init_texture(
    device: *const Device,
    texture: *Texture,
    format: vk.Format,
    extent: vk.Extent3D,
    usage: vk.ImageUsageFlags,
) !void {
    const handle = device.handle;
    assert(@max(extent.width, extent.height) <= device.side_max);
    texture.image = try handle.createImage(&.{
        .image_type = .@"2d",
        .format = format,
        .extent = extent,
        .mip_levels = 1,
        .array_layers = 1,
        .samples = .{ .@"1" = true },
        .tiling = .optimal,
        .usage = usage,
        .sharing_mode = .exclusive,
        .initial_layout = .undefined,
    }, null);
    const requirements = handle.getImageMemoryRequirements(texture.image);
    const wishes = [_]vk.MemoryPropertyFlags{ .{ .device_local = true }, .{} };
    texture.memory = try device.allocate(requirements, &wishes);
    try handle.bindImageMemory(texture.image, texture.memory, 0);
    texture.view = try handle.createImageView(&.{
        .image = texture.image,
        .view_type = .@"2d",
        .format = format,
        .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
        .subresource_range = color_range,
    }, null);
}

pub const Change = struct {
    src_stage_mask: vk.PipelineStageFlags2,
    src_access_mask: vk.AccessFlags2,
    dst_stage_mask: vk.PipelineStageFlags2,
    dst_access_mask: vk.AccessFlags2,
    old_layout: vk.ImageLayout,
    new_layout: vk.ImageLayout,
};

pub fn change(command: vk.CommandBufferProxy, image: vk.Image, wanted: Change) void {
    command.pipelineBarrier2(&.{
        .image_memory_barrier_count = 1,
        .p_image_memory_barriers = &.{.{
            .src_stage_mask = wanted.src_stage_mask,
            .src_access_mask = wanted.src_access_mask,
            .dst_stage_mask = wanted.dst_stage_mask,
            .dst_access_mask = wanted.dst_access_mask,
            .old_layout = wanted.old_layout,
            .new_layout = wanted.new_layout,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresource_range = color_range,
        }},
    });
}

fn copy(
    command: vk.CommandBufferProxy,
    staging: vk.Buffer,
    image: vk.Image,
    uploads: []const Upload,
    kind: Kind,
) void {
    var regions: [regions_max]vk.BufferImageCopy = undefined;
    var count: u32 = 0;
    for (uploads) |upload| {
        // Those that come as cuts have no pixels yet.
        if (upload.kind != kind or upload.cuts_count > 0) continue;
        if (count == regions_max) {
            command.copyBufferToImage(staging, image, .transfer_dst_optimal, &regions);
            count = 0;
        }
        regions[count] = region(upload);
        count += 1;
    }
    if (count == 0) return;
    command.copyBufferToImage(staging, image, .transfer_dst_optimal, regions[0..count]);
}

fn region(upload: Upload) vk.BufferImageCopy {
    const entry = upload.entry;
    assert(!entry.is_empty());
    return .{
        .buffer_offset = upload.start,
        // The rows follow each other without gaps.
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = .{
            .aspect_mask = .{ .color = true },
            .mip_level = 0,
            .base_array_layer = 0,
            .layer_count = 1,
        },
        .image_offset = .{ .x = entry.x, .y = entry.y, .z = 0 },
        .image_extent = .{ .width = entry.width, .height = entry.height, .depth = 1 },
    };
}
