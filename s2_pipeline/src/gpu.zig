//! Draws offscreen with Vulkan 1.3. One frame at a time: the wait is not counted as work.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene.zig");
const now = @import("main.zig").now;
const assert = std.debug.assert;

extern fn vkGetInstanceProcAddr(?vk.Instance, [*:0]const u8) vk.PfnVoidFunction;

pub const Variant = enum { single, compact, runs, layers };
pub const image_bytes = scene.width * scene.height * 4;

const format: vk.Format = .r8g8b8a8_unorm;
const glyph_offset = 1 << 20;
const instance_bytes = 4 << 20;
const extent: vk.Extent2D = .{ .width = scene.width, .height = scene.height };

const Times = struct { write_ns: u64, record_ns: u64, gpu_ns: u64 };
const Run = struct { glyphs: bool, first: u32, count: u32 };

pub const Renderer = struct {
    base: vk.BaseWrapper,
    instance_wrapper: vk.InstanceWrapper,
    device_wrapper: vk.DeviceWrapper,
    instance: vk.InstanceProxy,
    device: vk.DeviceProxy,
    physical: vk.PhysicalDevice,
    queue: vk.Queue,
    family: u32,
    timestamp_period: f64,
    command: vk.CommandBufferProxy,
    fence: vk.Fence,
    queries: vk.QueryPool,
    image: vk.Image,
    view: vk.ImageView,
    instances: vk.Buffer,
    mapped: [*]u8,
    transfer: vk.Buffer,
    transfer_mapped: [*]u8,
    layout: vk.PipelineLayout,
    set: vk.DescriptorSet,
    single: vk.Pipeline,
    compact: vk.Pipeline,
    rectangle: vk.Pipeline,
    glyph: vk.Pipeline,
    runs: [scene.rows * 2 + 2]Run,
    run_count: u32,

    /// In place: the proxies keep pointers to the wrappers. Nothing is freed; the process ends.
    pub fn init(renderer: *Renderer, arena: std.mem.Allocator, validation: bool, local: bool) !void {
        renderer.base = .load(vkGetInstanceProcAddr);
        try renderer.init_device(arena, validation);
        const device = renderer.device;
        const pool = try device.createCommandPool(&.{
            .flags = .{ .reset_command_buffer = true },
            .queue_family_index = renderer.family,
        }, null);
        var command: [1]vk.CommandBuffer = undefined;
        try device.allocateCommandBuffers(&.{
            .command_pool = pool,
            .level = .primary,
            .command_buffer_count = 1,
        }, &command);
        renderer.command = .init(command[0], device.wrapper);
        renderer.fence = try device.createFence(&.{}, null);
        renderer.queries = try device.createQueryPool(&.{
            .query_type = .timestamp,
            .query_count = 2,
        }, null);
        renderer.instances, renderer.mapped = try renderer.create_buffer(
            instance_bytes,
            .{ .vertex_buffer = true },
            .{ .host_visible = true, .host_coherent = true, .device_local = local },
        );
        renderer.transfer, renderer.transfer_mapped = try renderer.create_buffer(
            image_bytes,
            .{ .transfer_src = true, .transfer_dst = true },
            .{ .host_visible = true, .host_coherent = true, .host_cached = true },
        );
        renderer.image, renderer.view = try renderer.create_image(
            extent,
            format,
            .{ .color_attachment = true, .transfer_src = true },
        );
        try renderer.init_atlas();
        renderer.single = try renderer.create_pipeline("single", &.{
            .{ 0, 0 }, .{ 1, 16 }, .{ 2, 32 }, .{ 3, 48 }, .{ 4, 64 }, .{ 5, 80 },
        }, 0, @sizeOf(scene.Primitive));
        renderer.compact = try renderer.create_pipeline("compact", &.{
            .{ 0, 0 }, .{ 1, 16 }, .{ 2, 32 }, .{ 3, 48 },
        }, 0, @sizeOf(scene.Rectangle));
        renderer.rectangle = try renderer.create_pipeline("rectangle", &.{
            .{ 0, 0 }, .{ 1, 16 }, .{ 2, 32 }, .{ 3, 48 },
        }, 0, @sizeOf(scene.Rectangle));
        renderer.glyph = try renderer.create_pipeline("glyph", &.{
            .{ 0, 0 }, .{ 1, 16 }, .{ 4, 32 },
        }, 1, @sizeOf(scene.Glyph));
    }

    fn init_device(renderer: *Renderer, arena: std.mem.Allocator, validation: bool) !void {
        const layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};
        const extensions = [_][*:0]const u8{vk.instance_extensions.ext_debug_utils.name};
        const handle = try renderer.base.createInstance(&.{
            .p_application_info = &.{
                .application_version = 0,
                .engine_version = 0,
                .api_version = vk.API_VERSION_1_3.toU32(),
            },
            .enabled_layer_count = if (validation) layers.len else 0,
            .pp_enabled_layer_names = &layers,
            .enabled_extension_count = extensions.len,
            .pp_enabled_extension_names = &extensions,
        }, null);
        renderer.instance_wrapper = .load(handle, vkGetInstanceProcAddr);
        renderer.instance = .init(handle, &renderer.instance_wrapper);
        _ = try renderer.instance.createDebugUtilsMessengerEXT(&.{
            .message_severity = .{ .warning_ext = true, .error_ext = true },
            .message_type = .{ .general_ext = true, .validation_ext = true },
            .pfn_user_callback = &on_message,
        }, null);
        renderer.physical = (try renderer.instance.enumeratePhysicalDevicesAlloc(arena))[0];
        const properties = renderer.instance.getPhysicalDeviceProperties(renderer.physical);
        renderer.timestamp_period = properties.limits.timestamp_period;
        const name = std.mem.sliceTo(&properties.device_name, 0);
        std.debug.print("{s}\n", .{name});
        const families = try renderer.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(
            renderer.physical,
            arena,
        );
        renderer.family = for (families, 0..) |family, index| {
            if (family.queue_flags.graphics) break @intCast(index);
        } else return error.NoQueue;
        const features: vk.PhysicalDeviceVulkan13Features = .{
            .dynamic_rendering = .true,
            .synchronization_2 = .true,
        };
        const priority: f32 = 1;
        const device = try renderer.instance.createDevice(renderer.physical, &.{
            .p_next = &features,
            .queue_create_info_count = 1,
            .p_queue_create_infos = &.{.{
                .queue_family_index = renderer.family,
                .queue_count = 1,
                .p_queue_priorities = @ptrCast(&priority),
            }},
        }, null);
        const load = renderer.instance_wrapper.dispatch.vkGetDeviceProcAddr.?;
        renderer.device_wrapper = .load(device, load);
        renderer.device = .init(device, &renderer.device_wrapper);
        renderer.queue = renderer.device.getDeviceQueue(renderer.family, 0);
    }

    fn allocate(
        renderer: *Renderer,
        requirements: vk.MemoryRequirements,
        wanted: vk.MemoryPropertyFlags,
    ) !vk.DeviceMemory {
        const memory = renderer.instance.getPhysicalDeviceMemoryProperties(renderer.physical);
        for (memory.memory_types[0..memory.memory_type_count], 0..) |kind, index| {
            const bit = @as(u32, 1) << @intCast(index);
            if (requirements.memory_type_bits & bit == 0) continue;
            if (!kind.property_flags.contains(wanted)) continue;
            return renderer.device.allocateMemory(&.{
                .allocation_size = requirements.size,
                .memory_type_index = @intCast(index),
            }, null);
        }
        return error.NoMemoryType;
    }

    fn create_buffer(
        renderer: *Renderer,
        size: u64,
        usage: vk.BufferUsageFlags,
        wanted: vk.MemoryPropertyFlags,
    ) !struct { vk.Buffer, [*]u8 } {
        const device = renderer.device;
        const buffer = try device.createBuffer(&.{
            .size = size,
            .usage = usage,
            .sharing_mode = .exclusive,
        }, null);
        const requirements = device.getBufferMemoryRequirements(buffer);
        const memory = try renderer.allocate(requirements, wanted);
        try device.bindBufferMemory(buffer, memory, 0);
        const mapped = try device.mapMemory(memory, 0, vk.WHOLE_SIZE, .{});
        return .{ buffer, @ptrCast(mapped.?) };
    }

    fn create_image(
        renderer: *Renderer,
        size: vk.Extent2D,
        image_format: vk.Format,
        usage: vk.ImageUsageFlags,
    ) !struct { vk.Image, vk.ImageView } {
        const device = renderer.device;
        const image = try device.createImage(&.{
            .image_type = .@"2d",
            .format = image_format,
            .extent = .{ .width = size.width, .height = size.height, .depth = 1 },
            .mip_levels = 1,
            .array_layers = 1,
            .samples = .{ .@"1" = true },
            .tiling = .optimal,
            .usage = usage,
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        }, null);
        const requirements = device.getImageMemoryRequirements(image);
        const memory = try renderer.allocate(requirements, .{ .device_local = true });
        try device.bindImageMemory(image, memory, 0);
        const view = try device.createImageView(&.{
            .image = image,
            .view_type = .@"2d",
            .format = image_format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = color_range,
        }, null);
        return .{ image, view };
    }

    fn init_atlas(renderer: *Renderer) !void {
        const device = renderer.device;
        const size: vk.Extent2D = .{ .width = scene.atlas_size, .height = scene.atlas_size };
        const atlas, const view = try renderer.create_image(size, .r8_unorm, .{
            .sampled = true,
            .transfer_dst = true,
        });
        scene.draw_atlas(renderer.transfer_mapped[0 .. scene.atlas_size * scene.atlas_size]);
        try renderer.begin();
        renderer.transition(atlas, .undefined, .transfer_dst_optimal);
        renderer.command.copyBufferToImage(
            renderer.transfer,
            atlas,
            .transfer_dst_optimal,
            &.{whole(size)},
        );
        renderer.transition(atlas, .transfer_dst_optimal, .shader_read_only_optimal);
        try renderer.finish();

        const sampler = try device.createSampler(&.{
            .mag_filter = .linear,
            .min_filter = .linear,
            .mipmap_mode = .nearest,
            .address_mode_u = .clamp_to_edge,
            .address_mode_v = .clamp_to_edge,
            .address_mode_w = .clamp_to_edge,
            .mip_lod_bias = 0,
            .anisotropy_enable = .false,
            .max_anisotropy = 1,
            .compare_enable = .false,
            .compare_op = .always,
            .min_lod = 0,
            .max_lod = 0,
            .border_color = .float_transparent_black,
            .unnormalized_coordinates = .false,
        }, null);
        const set_layout = try device.createDescriptorSetLayout(&.{
            .binding_count = 1,
            .p_bindings = &.{.{
                .binding = 0,
                .descriptor_type = .combined_image_sampler,
                .descriptor_count = 1,
                .stage_flags = .{ .fragment = true },
            }},
        }, null);
        const pool = try device.createDescriptorPool(&.{
            .max_sets = 1,
            .pool_size_count = 1,
            .p_pool_sizes = &.{.{ .type = .combined_image_sampler, .descriptor_count = 1 }},
        }, null);
        var sets: [1]vk.DescriptorSet = undefined;
        try device.allocateDescriptorSets(&.{
            .descriptor_pool = pool,
            .descriptor_set_count = 1,
            .p_set_layouts = @ptrCast(&set_layout),
        }, &sets);
        renderer.set = sets[0];
        device.updateDescriptorSets(&.{.{
            .dst_set = renderer.set,
            .dst_binding = 0,
            .dst_array_element = 0,
            .descriptor_count = 1,
            .descriptor_type = .combined_image_sampler,
            .p_image_info = &.{.{
                .sampler = sampler,
                .image_view = view,
                .image_layout = .shader_read_only_optimal,
            }},
            .p_buffer_info = undefined,
            .p_texel_buffer_view = undefined,
        }}, null);
        renderer.layout = try device.createPipelineLayout(&.{
            .set_layout_count = 1,
            .p_set_layouts = @ptrCast(&set_layout),
            .push_constant_range_count = 1,
            .p_push_constant_ranges = &.{.{
                .stage_flags = .{ .vertex = true },
                .offset = 0,
                .size = @sizeOf([2]f32),
            }},
        }, null);
    }

    fn create_shader(renderer: *Renderer, comptime name: []const u8) !vk.ShaderModule {
        const code align(4) = @embedFile(name).*;
        return renderer.device.createShaderModule(&.{
            .code_size = code.len,
            .p_code = @ptrCast(&code),
        }, null);
    }

    /// `fields` has the location and the offset of each attribute.
    fn create_pipeline(
        renderer: *Renderer,
        comptime name: []const u8,
        fields: []const [2]u32,
        binding: u32,
        stride: u32,
    ) !vk.Pipeline {
        const stages = [_]vk.PipelineShaderStageCreateInfo{ .{
            .stage = .{ .vertex = true },
            .module = try renderer.create_shader(name ++ ".vert"),
            .p_name = "main",
        }, .{
            .stage = .{ .fragment = true },
            .module = try renderer.create_shader(name ++ ".frag"),
            .p_name = "main",
        } };
        var attributes: [6]vk.VertexInputAttributeDescription = undefined;
        for (fields, attributes[0..fields.len]) |field, *attribute| attribute.* = .{
            .binding = binding,
            .location = field[0],
            .format = .r32g32b32a32_sfloat,
            .offset = field[1],
        };
        const dynamic = [_]vk.DynamicState{ .viewport, .scissor };
        const rendering: vk.PipelineRenderingCreateInfo = .{
            .view_mask = 0,
            .color_attachment_count = 1,
            .p_color_attachment_formats = &.{format},
            .depth_attachment_format = .undefined,
            .stencil_attachment_format = .undefined,
        };
        var pipelines: [1]vk.Pipeline = undefined;
        _ = try renderer.device.createGraphicsPipelines(.null, &.{.{
            .p_next = &rendering,
            .stage_count = stages.len,
            .p_stages = &stages,
            .p_vertex_input_state = &.{
                .vertex_binding_description_count = 1,
                .p_vertex_binding_descriptions = &.{.{
                    .binding = binding,
                    .stride = stride,
                    .input_rate = .instance,
                }},
                .vertex_attribute_description_count = @intCast(fields.len),
                .p_vertex_attribute_descriptions = &attributes,
            },
            .p_input_assembly_state = &.{
                .topology = .triangle_strip,
                .primitive_restart_enable = .false,
            },
            .p_viewport_state = &.{ .viewport_count = 1, .scissor_count = 1 },
            .p_rasterization_state = &.{
                .depth_clamp_enable = .false,
                .rasterizer_discard_enable = .false,
                .polygon_mode = .fill,
                .front_face = .clockwise,
                .depth_bias_enable = .false,
                .depth_bias_constant_factor = 0,
                .depth_bias_clamp = 0,
                .depth_bias_slope_factor = 0,
                .line_width = 1,
            },
            .p_multisample_state = &.{
                .rasterization_samples = .{ .@"1" = true },
                .sample_shading_enable = .false,
                .min_sample_shading = 1,
                .alpha_to_coverage_enable = .false,
                .alpha_to_one_enable = .false,
            },
            .p_color_blend_state = &.{
                .logic_op_enable = .false,
                .logic_op = .copy,
                .attachment_count = 1,
                .p_attachments = &.{.{
                    .blend_enable = .true,
                    .src_color_blend_factor = .one,
                    .dst_color_blend_factor = .one_minus_src_alpha,
                    .color_blend_op = .add,
                    .src_alpha_blend_factor = .one,
                    .dst_alpha_blend_factor = .one_minus_src_alpha,
                    .alpha_blend_op = .add,
                    .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
                }},
                .blend_constants = .{ 0, 0, 0, 0 },
            },
            .p_dynamic_state = &.{
                .dynamic_state_count = dynamic.len,
                .p_dynamic_states = &dynamic,
            },
            .layout = renderer.layout,
            .subpass = 0,
            .base_pipeline_index = -1,
        }}, null, &pipelines);
        return pipelines[0];
    }

    pub fn draw(renderer: *Renderer, variant: Variant, content: []const scene.Primitive) !Times {
        const start = now();
        renderer.write(variant, content);
        const written = now();
        try renderer.begin();
        const command = renderer.command;
        command.resetQueryPool(renderer.queries, 0, 2);
        command.writeTimestamp2(.{ .top_of_pipe = true }, renderer.queries, 0);
        renderer.transition(renderer.image, .undefined, .color_attachment_optimal);
        renderer.record(variant, @intCast(content.len));
        renderer.transition(renderer.image, .color_attachment_optimal, .transfer_src_optimal);
        command.writeTimestamp2(.{ .bottom_of_pipe = true }, renderer.queries, 1);
        try renderer.submit();
        const submitted = now();
        try renderer.wait();
        var ticks: [2]u64 = undefined;
        _ = try renderer.device.getQueryPoolResults(
            renderer.queries,
            0,
            2,
            @sizeOf(@TypeOf(ticks)),
            &ticks,
            @sizeOf(u64),
            .{ .@"64" = true, .wait = true },
        );
        const elapsed: f64 = @floatFromInt(ticks[1] - ticks[0]);
        return .{
            .write_ns = written - start,
            .record_ns = submitted - written,
            .gpu_ns = @intFromFloat(elapsed * renderer.timestamp_period),
        };
    }

    fn write(renderer: *Renderer, variant: Variant, content: []const scene.Primitive) void {
        if (variant == .single) {
            const target: [*]scene.Primitive = @ptrCast(@alignCast(renderer.mapped));
            for (content, target) |primitive, *instance| instance.* = primitive;
            return;
        }
        const rectangles: [*]scene.Rectangle = @ptrCast(@alignCast(renderer.mapped));
        if (variant == .compact) {
            for (content, rectangles) |*primitive, *instance| {
                const is_glyph = primitive.kind[0] == scene.Primitive.glyph;
                const shape = primitive.shape;
                instance.* = .{
                    .rect = primitive.rect,
                    .color = primitive.color,
                    .border_color = if (is_glyph) primitive.uv else primitive.border_color,
                    .shape = .{ shape[0], shape[1], shape[2], primitive.kind[0] },
                };
            }
            return;
        }
        const glyphs: [*]scene.Glyph = @ptrCast(@alignCast(renderer.mapped + glyph_offset));
        var counts = [2]u32{ 0, 0 };
        renderer.run_count = 0;
        var previous: ?bool = null;
        for (content) |*primitive| {
            const is_glyph = primitive.kind[0] == scene.Primitive.glyph;
            const index = counts[@intFromBool(is_glyph)];
            if (is_glyph) glyphs[index] = .{
                .rect = primitive.rect,
                .color = primitive.color,
                .uv = primitive.uv,
            } else rectangles[index] = .{
                .rect = primitive.rect,
                .color = primitive.color,
                .border_color = primitive.border_color,
                .shape = primitive.shape,
            };
            counts[@intFromBool(is_glyph)] += 1;
            if (variant == .layers) continue;
            if (previous != is_glyph) {
                renderer.runs[renderer.run_count] = .{ .glyphs = is_glyph, .first = index, .count = 0 };
                renderer.run_count += 1;
                previous = is_glyph;
            }
            renderer.runs[renderer.run_count - 1].count += 1;
        }
        assert(counts[0] * @sizeOf(scene.Rectangle) <= glyph_offset);
        assert(glyph_offset + counts[1] * @sizeOf(scene.Glyph) <= instance_bytes);
        if (variant == .layers) {
            renderer.runs[0] = .{ .glyphs = false, .first = 0, .count = counts[0] };
            renderer.runs[1] = .{ .glyphs = true, .first = 0, .count = counts[1] };
            renderer.run_count = 2;
        }
    }

    fn record(renderer: *Renderer, variant: Variant, count: u32) void {
        const command = renderer.command;
        const area: vk.Rect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = extent };
        command.beginRendering(&.{
            .render_area = area,
            .layer_count = 1,
            .view_mask = 0,
            .color_attachment_count = 1,
            .p_color_attachments = &.{.{
                .image_view = renderer.view,
                .image_layout = .color_attachment_optimal,
                .resolve_mode = .{},
                .resolve_image_layout = .undefined,
                .load_op = .clear,
                .store_op = .store,
                .clear_value = .{ .color = .{ .float_32 = .{ 0.12, 0.12, 0.18, 1 } } },
            }},
        });
        command.setViewport(0, &.{.{
            .x = 0,
            .y = 0,
            .width = scene.width,
            .height = scene.height,
            .min_depth = 0,
            .max_depth = 1,
        }});
        command.setScissor(0, &.{area});
        const viewport = [2]f32{ scene.width, scene.height };
        const stage: vk.ShaderStageFlags = .{ .vertex = true };
        command.pushConstants(renderer.layout, stage, 0, @sizeOf([2]f32), &viewport);
        command.bindDescriptorSets(.graphics, renderer.layout, 0, &.{renderer.set}, null);
        const buffers = [2]vk.Buffer{ renderer.instances, renderer.instances };
        command.bindVertexBuffers(0, &buffers, &.{ 0, glyph_offset });
        if (variant == .single or variant == .compact) {
            const pipeline = if (variant == .single) renderer.single else renderer.compact;
            command.bindPipeline(.graphics, pipeline);
            command.draw(4, count, 0, 0);
        } else for (renderer.runs[0..renderer.run_count]) |run| {
            const pipeline = if (run.glyphs) renderer.glyph else renderer.rectangle;
            command.bindPipeline(.graphics, pipeline);
            command.draw(4, run.count, 0, run.first);
        }
        command.endRendering();
    }

    pub fn read_image(renderer: *Renderer) ![]const u8 {
        try renderer.begin();
        renderer.command.copyImageToBuffer(
            renderer.image,
            .transfer_src_optimal,
            renderer.transfer,
            &.{whole(extent)},
        );
        try renderer.finish();
        return renderer.transfer_mapped[0..image_bytes];
    }

    fn begin(renderer: *Renderer) !void {
        try renderer.command.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
    }

    fn submit(renderer: *Renderer) !void {
        try renderer.command.endCommandBuffer();
        try renderer.device.queueSubmit2(renderer.queue, &.{.{
            .command_buffer_info_count = 1,
            .p_command_buffer_infos = &.{.{
                .command_buffer = renderer.command.handle,
                .device_mask = 0,
            }},
        }}, renderer.fence);
    }

    fn wait(renderer: *Renderer) !void {
        const second = std.time.ns_per_s;
        const result = try renderer.device.waitForFences(&.{renderer.fence}, .true, second);
        if (result != .success) return error.GpuTimeout;
        try renderer.device.resetFences(&.{renderer.fence});
    }

    fn finish(renderer: *Renderer) !void {
        try renderer.submit();
        try renderer.wait();
    }

    fn transition(renderer: *Renderer, image: vk.Image, old: vk.ImageLayout, new: vk.ImageLayout) void {
        renderer.command.pipelineBarrier2(&.{
            .image_memory_barrier_count = 1,
            .p_image_memory_barriers = &.{.{
                .src_stage_mask = .{ .all_commands = true },
                .src_access_mask = .{ .memory_write = true },
                .dst_stage_mask = .{ .all_commands = true },
                .dst_access_mask = .{ .memory_read = true, .memory_write = true },
                .old_layout = old,
                .new_layout = new,
                .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
                .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
                .image = image,
                .subresource_range = color_range,
            }},
        });
    }
};

const color_range: vk.ImageSubresourceRange = .{
    .aspect_mask = .{ .color = true },
    .base_mip_level = 0,
    .level_count = 1,
    .base_array_layer = 0,
    .layer_count = 1,
};

fn whole(size: vk.Extent2D) vk.BufferImageCopy {
    return .{
        .buffer_offset = 0,
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = .{
            .aspect_mask = .{ .color = true },
            .mip_level = 0,
            .base_array_layer = 0,
            .layer_count = 1,
        },
        .image_offset = .{ .x = 0, .y = 0, .z = 0 },
        .image_extent = .{ .width = size.width, .height = size.height, .depth = 1 },
    };
}

pub var message_count: u32 = 0;

fn on_message(
    _: vk.DebugUtilsMessageSeverityFlagsEXT,
    _: vk.DebugUtilsMessageTypeFlagsEXT,
    data: ?*const vk.DebugUtilsMessengerCallbackDataEXT,
    _: ?*anyopaque,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    message_count += 1;
    const message = if (data) |value| value.p_message orelse "?" else "?";
    if (message_count <= 5) std.debug.print("vulkan: {s}\n", .{message});
    return .false;
}
