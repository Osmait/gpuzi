//! The two atlases in the memory of the GPU, and how the shader sees them. They live as long as the
//! renderer, so nothing here has to wait to be destroyed.
//!
//! The shader reads single texels, so there is no sampler: a glyph is never made larger or smaller,
//! and what is next to it in the atlas can never show.

const std = @import("std");
const vk = @import("vulkan");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Glyphs = @import("glyphs.zig").Glyphs;
const Kind = @import("glyphs.zig").Kind;
const Upload = @import("glyphs.zig").Upload;
const color_range = @import("device.zig").color_range;
const assert = stdx.assert;

/// How many copies go in one call. They are written on the stack.
const regions_max = 64;

const Texture = struct {
    image: vk.Image = .null,
    memory: vk.DeviceMemory = .null,
    view: vk.ImageView = .null,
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
            try init_texture(device, texture, kind, limits.side(kind));
        }
        try glyph_textures.init_set(device);
        return glyph_textures;
    }

    /// The GPU must have finished. Also cleans up an `init` that stopped half way.
    pub fn deinit(glyph_textures: *GlyphTextures, device: *const Device) void {
        const handle = device.handle;
        // The set ends with its pool.
        handle.destroyDescriptorPool(glyph_textures.pool, null);
        handle.destroyDescriptorSetLayout(glyph_textures.set_layout, null);
        for (glyph_textures.textures.values) |texture| {
            handle.destroyImageView(texture.view, null);
            handle.destroyImage(texture.image, null);
            handle.freeMemory(texture.memory, null);
        }
        glyph_textures.* = undefined;
    }

    fn init_set(glyph_textures: *GlyphTextures, device: *const Device) !void {
        const handle = device.handle;
        var bindings: [Textures.len]vk.DescriptorSetLayoutBinding = undefined;
        for (&bindings, 0..) |*binding, index| binding.* = .{
            .binding = @intCast(index),
            .descriptor_type = .sampled_image,
            .descriptor_count = 1,
            .stage_flags = .{ .fragment = true },
        };
        glyph_textures.set_layout = try handle.createDescriptorSetLayout(&.{
            .binding_count = bindings.len,
            .p_bindings = &bindings,
        }, null);
        glyph_textures.pool = try handle.createDescriptorPool(&.{
            .max_sets = 1,
            .pool_size_count = 1,
            .p_pool_sizes = &.{.{ .type = .sampled_image, .descriptor_count = Textures.len }},
        }, null);
        var sets: [1]vk.DescriptorSet = undefined;
        try handle.allocateDescriptorSets(&.{
            .descriptor_pool = glyph_textures.pool,
            .descriptor_set_count = 1,
            .p_set_layouts = &.{glyph_textures.set_layout},
        }, &sets);
        glyph_textures.set = sets[0];
        for (glyph_textures.textures.values, 0..) |texture, index| {
            const image: vk.DescriptorImageInfo = .{
                .sampler = .null,
                .image_view = texture.view,
                .image_layout = .shader_read_only_optimal,
            };
            handle.updateDescriptorSets(&.{.{
                .dst_set = glyph_textures.set,
                .dst_binding = @intCast(index),
                .dst_array_element = 0,
                .descriptor_count = 1,
                .descriptor_type = .sampled_image,
                .p_image_info = @ptrCast(&image),
                .p_buffer_info = undefined,
                .p_texel_buffer_view = undefined,
            }}, null);
        }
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

fn init_texture(device: *const Device, texture: *Texture, kind: Kind, side: u32) !void {
    const handle = device.handle;
    const format: vk.Format = switch (kind) {
        .letter => .r8_unorm,
        .picture => .r8g8b8a8_unorm,
    };
    assert(side <= device.side_max);
    texture.image = try handle.createImage(&.{
        .image_type = .@"2d",
        .format = format,
        .extent = .{ .width = side, .height = side, .depth = 1 },
        .mip_levels = 1,
        .array_layers = 1,
        .samples = .{ .@"1" = true },
        .tiling = .optimal,
        .usage = .{ .sampled = true, .transfer_dst = true },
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

const Change = struct {
    src_stage_mask: vk.PipelineStageFlags2,
    src_access_mask: vk.AccessFlags2,
    dst_stage_mask: vk.PipelineStageFlags2,
    dst_access_mask: vk.AccessFlags2,
    old_layout: vk.ImageLayout,
    new_layout: vk.ImageLayout,
};

fn change(command: vk.CommandBufferProxy, image: vk.Image, wanted: Change) void {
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
        if (upload.kind != kind) continue;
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
