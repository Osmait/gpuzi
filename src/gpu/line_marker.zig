//! Works out the lines that come as cuts (ADR 0161). First each cut marks the samples that are
//! inside of it, in an image that has 128 bits for each pixel, where what is marked twice is marked
//! once. Then they are counted, and that is what the atlas of letters gets.
//!
//! There is one for all the windows of a device, made in a thread when the first line wants it:
//! most apps never have so many of them.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Cut = scene.cuts.Cut;
const Device = @import("device.zig").Device;
const Texture = @import("glyph_textures.zig").Texture;
const Upload = @import("glyphs.zig").Upload;
const change = @import("glyph_textures.zig").change;
const create_shader = @import("pipeline.zig").create_shader;
const init_texture = @import("glyph_textures.zig").init_texture;
const assert = stdx.assert;

/// Two sheets fit side by side. With more of them in a frame it is used again.
const side_width = scene.strips.sheet_width;
const width = 2 * side_width;
const height = scene.cuts.height_most;
const marks_format: vk.Format = .r32g32b32a32_uint;
const letters_format: vk.Format = .r8_unorm;

const Constants = extern struct { numbers: [4]u32 };

pub const LineMarker = struct {
    thread: ?std.Thread = null,
    state: std.atomic.Value(State) = .init(.unused),
    marks: Texture = .{},
    set_layout: vk.DescriptorSetLayout = .null,
    pool: vk.DescriptorPool = .null,
    set: vk.DescriptorSet = .null,
    layout: vk.PipelineLayout = .null,
    marking: vk.Pipeline = .null,
    counting: vk.Pipeline = .null,

    const State = enum(u8) { unused, starting, ready, failed };

    /// Whether lines may come as cuts from the next frame on. The first time that it is asked, it
    /// starts to make what it needs. Neither it nor the device move from here on.
    pub fn is_ready(marker: *LineMarker, device: *const Device) bool {
        if (!device.marks_lines) return false;
        if (marker.state.load(.acquire) == .unused) {
            marker.state.store(.starting, .monotonic);
            // Without a thread the app waits once.
            if (device.options.in_threads) {
                marker.thread = std.Thread.spawn(.{}, make, .{ marker, device }) catch null;
            }
            if (marker.thread == null) marker.make(device);
        }
        return marker.state.load(.acquire) == .ready;
    }

    /// The GPU must have finished. Then it can be used again, also with another device.
    pub fn deinit(marker: *LineMarker, device: *const Device) void {
        if (marker.thread) |thread| thread.join();
        marker.destroy(device);
        marker.* = .{};
    }

    fn destroy(marker: *LineMarker, device: *const Device) void {
        const handle = device.handle;
        handle.destroyPipeline(marker.counting, null);
        handle.destroyPipeline(marker.marking, null);
        handle.destroyPipelineLayout(marker.layout, null);
        // The set ends with its pool.
        handle.destroyDescriptorPool(marker.pool, null);
        handle.destroyDescriptorSetLayout(marker.set_layout, null);
        marker.marks.deinit(device);
    }

    fn make(marker: *LineMarker, device: *const Device) void {
        // Without it the processor goes on with the lines. What was made ends in `deinit`.
        const is_made = if (marker.try_make(device)) true else |_| false;
        marker.state.store(if (is_made) .ready else .failed, .release);
    }

    fn try_make(marker: *LineMarker, device: *const Device) !void {
        const handle = device.handle;
        try init_texture(device, &marker.marks, marks_format, .{
            .width = width,
            .height = height,
            .depth = 1,
        }, .{ .color_attachment = true, .sampled = true });
        marker.set_layout = try handle.createDescriptorSetLayout(&.{
            .binding_count = 1,
            .p_bindings = &.{.{
                .binding = 0,
                .descriptor_type = .sampled_image,
                .descriptor_count = 1,
                .stage_flags = .{ .fragment = true },
            }},
        }, null);
        marker.pool = try handle.createDescriptorPool(&.{
            .max_sets = 1,
            .pool_size_count = 1,
            .p_pool_sizes = &.{.{ .type = .sampled_image, .descriptor_count = 1 }},
        }, null);
        var sets: [1]vk.DescriptorSet = undefined;
        try handle.allocateDescriptorSets(&.{
            .descriptor_pool = marker.pool,
            .descriptor_set_count = 1,
            .p_set_layouts = &.{marker.set_layout},
        }, &sets);
        marker.set = sets[0];
        handle.updateDescriptorSets(&.{.{
            .dst_set = marker.set,
            .dst_binding = 0,
            .dst_array_element = 0,
            .descriptor_count = 1,
            .descriptor_type = .sampled_image,
            .p_image_info = &.{.{
                .sampler = .null,
                .image_view = marker.marks.view,
                .image_layout = .shader_read_only_optimal,
            }},
            .p_buffer_info = undefined,
            .p_texel_buffer_view = undefined,
        }}, null);
        marker.layout = try handle.createPipelineLayout(&.{
            .set_layout_count = 1,
            .p_set_layouts = &.{marker.set_layout},
            .push_constant_range_count = 1,
            .p_push_constant_ranges = &.{.{
                .stage_flags = .{ .vertex = true, .fragment = true },
                .offset = 0,
                .size = @sizeOf(Constants),
            }},
        }, null);
        marker.marking = try create(device, marker.layout, .marking);
        marker.counting = try create(device, marker.layout, .counting);
    }

    /// Goes before the render pass that reads the letters, whose image is ready to be read, and
    /// leaves it so. `cuts` has those of all the uploads.
    pub fn record(
        marker: *const LineMarker,
        command: vk.CommandBufferProxy,
        cuts: vk.Buffer,
        letters: *const Texture,
        uploads: []const Upload,
    ) void {
        assert(marker.state.raw == .ready);
        var rest = uploads;
        while (rest.len > 0) {
            var places: [places_max]Place = undefined;
            const taken, const count = place_sheets(rest, &places);
            rest = rest[taken..];
            if (count == 0) continue;
            marker.mark(command, cuts, places[0..count]);
            marker.count_marks(command, letters, places[0..count]);
        }
    }

    fn mark(
        marker: *const LineMarker,
        command: vk.CommandBufferProxy,
        cuts: vk.Buffer,
        places: []const Place,
    ) void {
        change(command, marker.marks.image, .{
            // Those of before may still be counted, also in an earlier frame.
            .src_stage_mask = .{ .fragment_shader = true },
            .src_access_mask = .{},
            .dst_stage_mask = .{ .color_attachment_output = true },
            .dst_access_mask = .{ .color_attachment_write = true, .color_attachment_read = true },
            .old_layout = .undefined,
            .new_layout = .color_attachment_optimal,
        });
        const all: vk.Rect2D = .{
            .offset = .{ .x = 0, .y = 0 },
            .extent = .{ .width = width, .height = height },
        };
        begin(command, marker.marks.view, all, .clear);
        command.bindPipeline(.graphics, marker.marking);
        set_view(command, all);
        for (places) |place| {
            const numbers = [4]f32{ width, height, @floatFromInt(place.x), @floatFromInt(place.y) };
            marker.push(command, .{ .numbers = @bitCast(numbers) });
            command.bindVertexBuffers(0, &.{cuts}, &.{place.upload.start});
            command.draw(4, place.upload.cuts_count, 0, 0);
        }
        command.endRendering();
        change(command, marker.marks.image, .{
            .src_stage_mask = .{ .color_attachment_output = true },
            .src_access_mask = .{ .color_attachment_write = true },
            .dst_stage_mask = .{ .fragment_shader = true },
            .dst_access_mask = .{ .shader_sampled_read = true },
            .old_layout = .color_attachment_optimal,
            .new_layout = .shader_read_only_optimal,
        });
    }

    fn count_marks(
        marker: *const LineMarker,
        command: vk.CommandBufferProxy,
        letters: *const Texture,
        places: []const Place,
    ) void {
        change(command, letters.image, .{
            .src_stage_mask = .{ .fragment_shader = true },
            .src_access_mask = .{},
            .dst_stage_mask = .{ .color_attachment_output = true },
            .dst_access_mask = .{ .color_attachment_write = true, .color_attachment_read = true },
            .old_layout = .shader_read_only_optimal,
            .new_layout = .color_attachment_optimal,
        });
        // Each sheet is painted whole, and all that is around it stays.
        for (places) |place| {
            const entry = place.upload.entry;
            const area: vk.Rect2D = .{
                .offset = .{ .x = entry.x, .y = entry.y },
                .extent = .{ .width = entry.width, .height = entry.height },
            };
            begin(command, letters.view, area, .load);
            command.bindPipeline(.graphics, marker.counting);
            command.bindDescriptorSets(.graphics, marker.layout, 0, &.{marker.set}, null);
            set_view(command, area);
            const corner = [4]i32{
                @as(i32, @intCast(place.x)) - entry.x,
                @as(i32, @intCast(place.y)) - entry.y,
                0,
                0,
            };
            marker.push(command, .{ .numbers = @bitCast(corner) });
            command.draw(3, 1, 0, 0);
            command.endRendering();
        }
        change(command, letters.image, .{
            .src_stage_mask = .{ .color_attachment_output = true },
            .src_access_mask = .{ .color_attachment_write = true },
            .dst_stage_mask = .{ .fragment_shader = true },
            .dst_access_mask = .{ .shader_sampled_read = true },
            .old_layout = .color_attachment_optimal,
            .new_layout = .shader_read_only_optimal,
        });
    }

    fn push(marker: *const LineMarker, command: vk.CommandBufferProxy, constants: Constants) void {
        const stages: vk.ShaderStageFlags = .{ .vertex = true, .fragment = true };
        command.pushConstants(marker.layout, stages, 0, @sizeOf(Constants), &constants);
    }
};

/// Where a sheet is while its samples are counted.
const Place = struct { upload: *const Upload, x: u32, y: u32 };
/// Of the lowest ones, all that fit.
const places_max = 2 * height / scene.strips.rows;

/// Gives a place to the first of them, until one does not fit. Says how many uploads it went
/// through, and how many places it gave.
fn place_sheets(uploads: []const Upload, places: *[places_max]Place) [2]u32 {
    var used: [2]u32 = @splat(0);
    var count: u32 = 0;
    for (uploads, 0..) |*upload, index| {
        if (upload.cuts_count == 0) continue;
        const entry = upload.entry;
        assert(entry.width <= side_width and entry.height <= height);
        const side: usize = if (used[0] + entry.height <= height) 0 else 1;
        if (used[side] + entry.height > height) return .{ @intCast(index), count };
        places[count] = .{
            .upload = upload,
            .x = @intCast(side * side_width),
            .y = used[side],
        };
        used[side] += entry.height;
        count += 1;
    }
    return .{ @intCast(uploads.len), count };
}

fn begin(
    command: vk.CommandBufferProxy,
    view: vk.ImageView,
    area: vk.Rect2D,
    load: vk.AttachmentLoadOp,
) void {
    command.beginRendering(&.{
        .render_area = area,
        .layer_count = 1,
        .view_mask = 0,
        .color_attachment_count = 1,
        .p_color_attachments = &.{.{
            .image_view = view,
            .image_layout = .color_attachment_optimal,
            .resolve_mode = .{},
            .resolve_image_layout = .undefined,
            .load_op = load,
            .store_op = .store,
            .clear_value = .{ .color = .{ .uint_32 = @splat(0) } },
        }},
    });
}

fn set_view(command: vk.CommandBufferProxy, area: vk.Rect2D) void {
    command.setViewport(0, &.{.{
        .x = @floatFromInt(area.offset.x),
        .y = @floatFromInt(area.offset.y),
        .width = @floatFromInt(area.extent.width),
        .height = @floatFromInt(area.extent.height),
        .min_depth = 0,
        .max_depth = 1,
    }});
    command.setScissor(0, &.{area});
}

const attributes = [_]vk.VertexInputAttributeDescription{
    .{ .location = 0, .binding = 0, .format = .r32g32b32a32_sfloat, .offset = 0 },
    .{ .location = 1, .binding = 0, .format = .r32g32b32a32_sfloat, .offset = 16 },
    .{
        .location = 2,
        .binding = 0,
        .format = .r16g16b16a16_uint,
        .offset = @offsetOf(Cut, "bounds"),
    },
};

const cuts_input: vk.PipelineVertexInputStateCreateInfo = .{
    .vertex_binding_description_count = 1,
    .p_vertex_binding_descriptions = &.{.{
        .binding = 0,
        .stride = @sizeOf(Cut),
        .input_rate = .instance,
    }},
    .vertex_attribute_description_count = attributes.len,
    .p_vertex_attribute_descriptions = &attributes,
};
const no_input: vk.PipelineVertexInputStateCreateInfo = .{};

const no_blend: vk.PipelineColorBlendAttachmentState = .{
    .blend_enable = .false,
    .src_color_blend_factor = .one,
    .dst_color_blend_factor = .zero,
    .color_blend_op = .add,
    .src_alpha_blend_factor = .one,
    .dst_alpha_blend_factor = .zero,
    .alpha_blend_op = .add,
    .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
};

fn create(
    device: *const Device,
    layout: vk.PipelineLayout,
    comptime pass: enum { marking, counting },
) !vk.Pipeline {
    const is_marking = pass == .marking;
    const vertex = try create_shader(device, if (is_marking) "cut.vert" else "count.vert");
    defer device.handle.destroyShaderModule(vertex, null);
    const fragment = try create_shader(device, if (is_marking) "cut.frag" else "count.frag");
    defer device.handle.destroyShaderModule(fragment, null);
    const stages = [_]vk.PipelineShaderStageCreateInfo{
        .{ .stage = .{ .vertex = true }, .module = vertex, .p_name = "main" },
        .{ .stage = .{ .fragment = true }, .module = fragment, .p_name = "main" },
    };
    const dynamic = [_]vk.DynamicState{ .viewport, .scissor };
    const rendering: vk.PipelineRenderingCreateInfo = .{
        .view_mask = 0,
        .color_attachment_count = 1,
        .p_color_attachment_formats = &.{if (is_marking) marks_format else letters_format},
        .depth_attachment_format = .undefined,
        .stencil_attachment_format = .undefined,
    };
    var pipelines: [1]vk.Pipeline = undefined;
    _ = try device.handle.createGraphicsPipelines(.null, &.{.{
        .p_next = &rendering,
        .stage_count = stages.len,
        .p_stages = &stages,
        .p_vertex_input_state = if (is_marking) &cuts_input else &no_input,
        .p_input_assembly_state = &.{
            .topology = if (is_marking) .triangle_strip else .triangle_list,
            .primitive_restart_enable = .false,
        },
        .p_viewport_state = &.{ .viewport_count = 1, .scissor_count = 1 },
        .p_rasterization_state = &rasterization,
        .p_multisample_state = &multisample,
        .p_color_blend_state = &.{
            // A sample that is inside of two cuts is marked once.
            .logic_op_enable = if (is_marking) .true else .false,
            .logic_op = .@"or",
            .attachment_count = 1,
            .p_attachments = &.{no_blend},
            .blend_constants = .{ 0, 0, 0, 0 },
        },
        .p_dynamic_state = &.{
            .dynamic_state_count = dynamic.len,
            .p_dynamic_states = &dynamic,
        },
        .layout = layout,
        .subpass = 0,
        .base_pipeline_index = -1,
    }}, null, &pipelines);
    return pipelines[0];
}

const rasterization = @import("pipeline.zig").rasterization;
const multisample = @import("pipeline.zig").multisample;
