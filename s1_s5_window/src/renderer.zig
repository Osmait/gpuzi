//! Vulkan 1.3 with dynamic rendering. Resizing never waits for the GPU: the old swapchain is
//! retired and destroyed once no frame in flight can use it.

const std = @import("std");
const vk = @import("vulkan");
const Size = @import("wayland_window.zig").Size;
const assert = std.debug.assert;

extern fn vkGetInstanceProcAddr(?vk.Instance, [*:0]const u8) vk.PfnVoidFunction;

const frames_in_flight = 2;
const images_max = 8;
/// Presents are not fenced, so old swapchains stay a few frames longer than rendering needs.
const retire_after_frames = frames_in_flight + 4;
const retired_max = retire_after_frames + 1;
pub const quads_max = 40_000;

pub const Quad = extern struct {
    rect: [4]f32,
    color: [4]f32,
    border_color: [4]f32 = .{ 0, 0, 0, 0 },
    /// Radius, border width, shadow blur, unused.
    shape: [4]f32 = .{ 0, 0, 0, 0 },
};

const Swapchain = struct {
    handle: vk.SwapchainKHR = .null,
    size: Size = .{ .width = 0, .height = 0 },
    image_count: u32 = 0,
    images: [images_max]vk.Image = undefined,
    views: [images_max]vk.ImageView = undefined,
    render_finished: [images_max]vk.Semaphore = undefined,
};

const Retired = struct { swapchain: Swapchain, frame: u64 };

const Frame = struct {
    command_buffer: vk.CommandBuffer,
    fence: vk.Fence,
    image_acquired: vk.Semaphore,
    buffer: vk.Buffer,
    quads: [*]Quad,
    has_timestamps: bool,
};

pub const Renderer = struct {
    base: vk.BaseWrapper,
    instance_wrapper: vk.InstanceWrapper,
    device_wrapper: vk.DeviceWrapper,
    instance: vk.InstanceProxy,
    device: vk.DeviceProxy,
    physical_device: vk.PhysicalDevice,
    messenger: vk.DebugUtilsMessengerEXT,
    surface: vk.SurfaceKHR,
    queue: vk.Queue,
    queue_family: u32,
    present_mode: vk.PresentModeKHR,
    format: vk.SurfaceFormatKHR,
    timestamp_period: f32,

    swapchain: Swapchain,
    retired: [retired_max]Retired,
    retired_count: u32,
    command_pool: vk.CommandPool,
    query_pool: vk.QueryPool,
    layout: vk.PipelineLayout,
    pipeline: vk.Pipeline,
    frames: [frames_in_flight]Frame,
    memory: [frames_in_flight]vk.DeviceMemory,
    frame_number: u64,

    pub const Options = struct {
        display: *anyopaque,
        surface: *anyopaque,
        present_mode: vk.PresentModeKHR,
        validation: bool,
    };

    /// In place: the proxies keep pointers to the wrappers.
    pub fn init(renderer: *Renderer, arena: std.mem.Allocator, options: Options) !void {
        renderer.base = .load(vkGetInstanceProcAddr);
        renderer.retired_count = 0;
        renderer.swapchain = .{};
        renderer.frame_number = 0;
        renderer.present_mode = options.present_mode;
        try renderer.init_instance(options);
        try renderer.init_device(arena);
        try renderer.init_frames();
        try renderer.init_pipeline();
    }

    fn init_instance(renderer: *Renderer, options: Options) !void {
        const layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};
        const extensions = [_][*:0]const u8{
            vk.instance_extensions.khr_surface.name,
            vk.instance_extensions.khr_wayland_surface.name,
            vk.instance_extensions.ext_debug_utils.name,
        };
        const handle = try renderer.base.createInstance(&.{
            .p_application_info = &.{
                .p_application_name = "trazo s1",
                .application_version = 0,
                .engine_version = 0,
                .api_version = vk.API_VERSION_1_3.toU32(),
            },
            .enabled_layer_count = if (options.validation) layers.len else 0,
            .pp_enabled_layer_names = &layers,
            .enabled_extension_count = extensions.len,
            .pp_enabled_extension_names = &extensions,
        }, null);
        renderer.instance_wrapper = .load(handle, vkGetInstanceProcAddr);
        renderer.instance = .init(handle, &renderer.instance_wrapper);
        renderer.messenger = try renderer.instance.createDebugUtilsMessengerEXT(&.{
            .message_severity = .{ .warning_ext = true, .error_ext = true },
            .message_type = .{ .general_ext = true, .validation_ext = true },
            .pfn_user_callback = &on_message,
        }, null);
        renderer.surface = try renderer.instance.createWaylandSurfaceKHR(&.{
            .display = @ptrCast(options.display),
            .surface = @ptrCast(options.surface),
        }, null);
    }

    fn init_device(renderer: *Renderer, arena: std.mem.Allocator) !void {
        const devices = try renderer.instance.enumeratePhysicalDevicesAlloc(arena);
        if (devices.len == 0) return error.NoDevice;
        const physical = devices[0];
        renderer.physical_device = physical;
        const properties = renderer.instance.getPhysicalDeviceProperties(physical);
        renderer.timestamp_period = properties.limits.timestamp_period;

        const families = try renderer.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(
            physical,
            arena,
        );
        renderer.queue_family = for (families, 0..) |family, index| {
            if (!family.queue_flags.graphics) continue;
            const supported = try renderer.instance.getPhysicalDeviceSurfaceSupportKHR(
                physical,
                @intCast(index),
                renderer.surface,
            );
            if (supported == .true) break @intCast(index);
        } else return error.NoQueue;

        const features: vk.PhysicalDeviceVulkan13Features = .{
            .dynamic_rendering = .true,
            .synchronization_2 = .true,
        };
        const priority: f32 = 1;
        const extensions = [_][*:0]const u8{vk.device_extensions.khr_swapchain.name};
        const handle = try renderer.instance.createDevice(physical, &.{
            .p_next = &features,
            .queue_create_info_count = 1,
            .p_queue_create_infos = &.{.{
                .queue_family_index = renderer.queue_family,
                .queue_count = 1,
                .p_queue_priorities = @ptrCast(&priority),
            }},
            .enabled_extension_count = extensions.len,
            .pp_enabled_extension_names = &extensions,
        }, null);
        const load = renderer.instance_wrapper.dispatch.vkGetDeviceProcAddr.?;
        renderer.device_wrapper = .load(handle, load);
        renderer.device = .init(handle, &renderer.device_wrapper);
        renderer.queue = renderer.device.getDeviceQueue(renderer.queue_family, 0);

        const formats = try renderer.instance.getPhysicalDeviceSurfaceFormatsAllocKHR(
            physical,
            renderer.surface,
            arena,
        );
        renderer.format = for (formats) |format| {
            if (format.format == .b8g8r8a8_unorm) break format;
        } else return error.NoFormat;
    }

    fn init_frames(renderer: *Renderer) !void {
        const device = renderer.device;
        renderer.command_pool = try device.createCommandPool(&.{
            .flags = .{ .reset_command_buffer = true },
            .queue_family_index = renderer.queue_family,
        }, null);
        renderer.query_pool = try device.createQueryPool(&.{
            .query_type = .timestamp,
            .query_count = frames_in_flight * 2,
        }, null);
        var command_buffers: [frames_in_flight]vk.CommandBuffer = undefined;
        try device.allocateCommandBuffers(&.{
            .command_pool = renderer.command_pool,
            .level = .primary,
            .command_buffer_count = frames_in_flight,
        }, &command_buffers);
        for (&renderer.frames, &renderer.memory, command_buffers) |*frame, *memory, command| {
            const buffer = try device.createBuffer(&.{
                .size = quads_max * @sizeOf(Quad),
                .usage = .{ .vertex_buffer = true },
                .sharing_mode = .exclusive,
            }, null);
            frame.* = .{
                .command_buffer = command,
                .fence = try device.createFence(&.{ .flags = .{ .signaled = true } }, null),
                .image_acquired = try device.createSemaphore(&.{}, null),
                .buffer = buffer,
                .quads = try renderer.map_buffer(buffer, memory),
                .has_timestamps = false,
            };
        }
    }

    fn map_buffer(renderer: *Renderer, buffer: vk.Buffer, target: *vk.DeviceMemory) ![*]Quad {
        const requirements = renderer.device.getBufferMemoryRequirements(buffer);
        const physical = renderer.physical_device;
        const memory = renderer.instance.getPhysicalDeviceMemoryProperties(physical);
        const wanted: vk.MemoryPropertyFlags = .{ .host_visible = true, .host_coherent = true };
        const index: u32 = for (memory.memory_types[0..memory.memory_type_count], 0..) |kind, i| {
            const allowed = requirements.memory_type_bits & (@as(u32, 1) << @intCast(i)) != 0;
            if (allowed and kind.property_flags.contains(wanted)) break @intCast(i);
        } else return error.NoMemoryType;
        const allocation = try renderer.device.allocateMemory(&.{
            .allocation_size = requirements.size,
            .memory_type_index = index,
        }, null);
        target.* = allocation;
        try renderer.device.bindBufferMemory(buffer, allocation, 0);
        const mapped = try renderer.device.mapMemory(allocation, 0, vk.WHOLE_SIZE, .{});
        return @ptrCast(@alignCast(mapped.?));
    }

    fn shader(renderer: *Renderer, comptime name: []const u8) !vk.ShaderModule {
        const code align(4) = @embedFile(name).*;
        return renderer.device.createShaderModule(&.{
            .code_size = code.len,
            .p_code = @ptrCast(&code),
        }, null);
    }

    fn init_pipeline(renderer: *Renderer) !void {
        renderer.layout = try renderer.device.createPipelineLayout(&.{
            .push_constant_range_count = 1,
            .p_push_constant_ranges = &.{.{
                .stage_flags = .{ .vertex = true },
                .offset = 0,
                .size = @sizeOf([2]f32),
            }},
        }, null);
        const stages = [_]vk.PipelineShaderStageCreateInfo{
            .{
                .stage = .{ .vertex = true },
                .module = try renderer.shader("quad.vert"),
                .p_name = "main",
            },
            .{
                .stage = .{ .fragment = true },
                .module = try renderer.shader("quad.frag"),
                .p_name = "main",
            },
        };
        defer for (stages) |stage| renderer.device.destroyShaderModule(stage.module, null);
        var attributes: [4]vk.VertexInputAttributeDescription = undefined;
        for (&attributes, 0..) |*attribute, index| attribute.* = .{
            .binding = 0,
            .location = @intCast(index),
            .format = .r32g32b32a32_sfloat,
            .offset = @intCast(index * @sizeOf([4]f32)),
        };
        const dynamic = [_]vk.DynamicState{ .viewport, .scissor };
        const rendering: vk.PipelineRenderingCreateInfo = .{
            .view_mask = 0,
            .color_attachment_count = 1,
            .p_color_attachment_formats = @ptrCast(&renderer.format.format),
            .depth_attachment_format = .undefined,
            .stencil_attachment_format = .undefined,
        };
        const blend = premultiplied_blend();
        var pipelines: [1]vk.Pipeline = undefined;
        _ = try renderer.device.createGraphicsPipelines(.null, &.{.{
            .p_next = &rendering,
            .stage_count = stages.len,
            .p_stages = &stages,
            .p_vertex_input_state = &.{
                .vertex_binding_description_count = 1,
                .p_vertex_binding_descriptions = &.{.{
                    .binding = 0,
                    .stride = @sizeOf(Quad),
                    .input_rate = .instance,
                }},
                .vertex_attribute_description_count = attributes.len,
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
                .p_attachments = @ptrCast(&blend),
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
        renderer.pipeline = pipelines[0];
    }

    fn premultiplied_blend() vk.PipelineColorBlendAttachmentState {
        return .{
            .blend_enable = .true,
            .src_color_blend_factor = .one,
            .dst_color_blend_factor = .one_minus_src_alpha,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .one,
            .dst_alpha_blend_factor = .one_minus_src_alpha,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
        };
    }

    /// Returns false when nothing had to change.
    pub fn resize(renderer: *Renderer, size: Size) !bool {
        assert(size.width > 0);
        assert(size.height > 0);
        if (std.meta.eql(renderer.swapchain.size, size)) return false;
        const capabilities = try renderer.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(
            renderer.physical_device,
            renderer.surface,
        );
        const image_count = @max(capabilities.min_image_count, 3);
        const old = renderer.swapchain;
        var new: Swapchain = .{ .size = size };
        new.handle = try renderer.device.createSwapchainKHR(&.{
            .surface = renderer.surface,
            .min_image_count = image_count,
            .image_format = renderer.format.format,
            .image_color_space = renderer.format.color_space,
            .image_extent = .{ .width = size.width, .height = size.height },
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = capabilities.current_transform,
            .composite_alpha = .{ .opaque_khr = true },
            .present_mode = renderer.present_mode,
            .clipped = .true,
            .old_swapchain = old.handle,
        }, null);
        new.image_count = images_max;
        _ = try renderer.device.getSwapchainImagesKHR(new.handle, &new.image_count, &new.images);
        for (0..new.image_count) |index| {
            new.views[index] = try renderer.device.createImageView(&.{
                .image = new.images[index],
                .view_type = .@"2d",
                .format = renderer.format.format,
                .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
                .subresource_range = color_range,
            }, null);
            new.render_finished[index] = try renderer.device.createSemaphore(&.{}, null);
        }
        renderer.swapchain = new;
        if (old.handle != .null) renderer.retire(old);
        return true;
    }

    const color_range: vk.ImageSubresourceRange = .{
        .aspect_mask = .{ .color = true },
        .base_mip_level = 0,
        .level_count = 1,
        .base_array_layer = 0,
        .layer_count = 1,
    };

    fn retire(renderer: *Renderer, swapchain: Swapchain) void {
        assert(renderer.retired_count < retired_max);
        renderer.retired[renderer.retired_count] = .{
            .swapchain = swapchain,
            .frame = renderer.frame_number,
        };
        renderer.retired_count += 1;
    }

    fn destroy_retired(renderer: *Renderer, all: bool) void {
        var kept: u32 = 0;
        for (renderer.retired[0..renderer.retired_count]) |entry| {
            if (all or renderer.frame_number >= entry.frame + retire_after_frames) {
                renderer.destroy_swapchain(entry.swapchain);
            } else {
                renderer.retired[kept] = entry;
                kept += 1;
            }
        }
        renderer.retired_count = kept;
    }

    fn destroy_swapchain(renderer: *Renderer, swapchain: Swapchain) void {
        for (0..swapchain.image_count) |index| {
            renderer.device.destroyImageView(swapchain.views[index], null);
            renderer.device.destroySemaphore(swapchain.render_finished[index], null);
        }
        renderer.device.destroySwapchainKHR(swapchain.handle, null);
    }

    /// Waits for the slot this frame reuses, then returns where to write its quads.
    pub fn begin(renderer: *Renderer) !struct { quads: []Quad, gpu_ns: ?u64 } {
        const slot: u32 = @intCast(renderer.frame_number % frames_in_flight);
        const frame = &renderer.frames[slot];
        const second = std.time.ns_per_s;
        const result = try renderer.device.waitForFences(&.{frame.fence}, .true, second);
        if (result != .success) return error.GpuTimeout;
        renderer.destroy_retired(false);
        var gpu_ns: ?u64 = null;
        if (frame.has_timestamps) {
            var times: [2]u64 = undefined;
            _ = try renderer.device.getQueryPoolResults(
                renderer.query_pool,
                slot * 2,
                2,
                @sizeOf(@TypeOf(times)),
                &times,
                @sizeOf(u64),
                .{ .@"64" = true },
            );
            const ticks: f64 = @floatFromInt(times[1] -| times[0]);
            gpu_ns = @intFromFloat(ticks * renderer.timestamp_period);
        }
        return .{ .quads = frame.quads[0..quads_max], .gpu_ns = gpu_ns };
    }

    /// Null when the swapchain no longer matches the surface and must be recreated.
    pub fn acquire(renderer: *Renderer) !?u32 {
        const frame = &renderer.frames[renderer.frame_number % frames_in_flight];
        const acquired = renderer.device.acquireNextImageKHR(
            renderer.swapchain.handle,
            std.time.ns_per_s,
            frame.image_acquired,
            .null,
        ) catch |failure| switch (failure) {
            error.OutOfDateKHR => return null,
            else => return failure,
        };
        if (acquired.result == .timeout) return error.AcquireTimeout;
        return acquired.image_index;
    }

    pub fn record_and_submit(renderer: *Renderer, image_index: u32, quad_count: u32) !void {
        const slot: u32 = @intCast(renderer.frame_number % frames_in_flight);
        const frame = &renderer.frames[slot];
        try renderer.device.resetFences(&.{frame.fence});
        const command = vk.CommandBufferProxy.init(frame.command_buffer, renderer.device.wrapper);
        try command.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
        command.resetQueryPool(renderer.query_pool, slot * 2, 2);
        command.writeTimestamp2(.{ .top_of_pipe = true }, renderer.query_pool, slot * 2);
        renderer.transition(command, image_index, .undefined, .color_attachment_optimal);
        renderer.draw_quads(command, image_index, frame.buffer, quad_count);
        renderer.transition(command, image_index, .color_attachment_optimal, .present_src_khr);
        command.writeTimestamp2(.{ .bottom_of_pipe = true }, renderer.query_pool, slot * 2 + 1);
        try command.endCommandBuffer();
        frame.has_timestamps = true;

        try renderer.device.queueSubmit2(renderer.queue, &.{.{
            .wait_semaphore_info_count = 1,
            .p_wait_semaphore_infos = &.{.{
                .semaphore = frame.image_acquired,
                .value = 0,
                .stage_mask = .{ .color_attachment_output = true },
                .device_index = 0,
            }},
            .command_buffer_info_count = 1,
            .p_command_buffer_infos = &.{.{
                .command_buffer = frame.command_buffer,
                .device_mask = 0,
            }},
            .signal_semaphore_info_count = 1,
            .p_signal_semaphore_infos = &.{.{
                .semaphore = renderer.swapchain.render_finished[image_index],
                .value = 0,
                .stage_mask = .{ .all_commands = true },
                .device_index = 0,
            }},
        }}, frame.fence);
    }

    fn draw_quads(
        renderer: *Renderer,
        command: vk.CommandBufferProxy,
        image_index: u32,
        buffer: vk.Buffer,
        quad_count: u32,
    ) void {
        const size = renderer.swapchain.size;
        const extent: vk.Extent2D = .{ .width = size.width, .height = size.height };
        const viewport = [2]f32{ @floatFromInt(size.width), @floatFromInt(size.height) };
        const area: vk.Rect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = extent };
        command.beginRendering(&.{
            .render_area = area,
            .layer_count = 1,
            .view_mask = 0,
            .color_attachment_count = 1,
            .p_color_attachments = &.{.{
                .image_view = renderer.swapchain.views[image_index],
                .image_layout = .color_attachment_optimal,
                .resolve_mode = .{},
                .resolve_image_layout = .undefined,
                .load_op = .clear,
                .store_op = .store,
                .clear_value = .{ .color = .{ .float_32 = .{ 0.12, 0.12, 0.18, 1 } } },
            }},
        });
        command.bindPipeline(.graphics, renderer.pipeline);
        command.setViewport(0, &.{.{
            .x = 0,
            .y = 0,
            .width = viewport[0],
            .height = viewport[1],
            .min_depth = 0,
            .max_depth = 1,
        }});
        command.setScissor(0, &.{area});
        const stage: vk.ShaderStageFlags = .{ .vertex = true };
        command.pushConstants(renderer.layout, stage, 0, @sizeOf([2]f32), &viewport);
        command.bindVertexBuffers(0, &.{buffer}, &.{0});
        command.draw(4, quad_count, 0, 0);
        command.endRendering();
    }

    fn transition(
        renderer: *Renderer,
        command: vk.CommandBufferProxy,
        image_index: u32,
        old: vk.ImageLayout,
        new: vk.ImageLayout,
    ) void {
        const to_present = new == .present_src_khr;
        command.pipelineBarrier2(&.{
            .image_memory_barrier_count = 1,
            .p_image_memory_barriers = &.{.{
                .src_stage_mask = .{ .color_attachment_output = true },
                .src_access_mask = if (to_present) .{ .color_attachment_write = true } else .{},
                .dst_stage_mask = .{ .color_attachment_output = true },
                .dst_access_mask = if (to_present) .{} else .{ .color_attachment_write = true },
                .old_layout = old,
                .new_layout = new,
                .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
                .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
                .image = renderer.swapchain.images[image_index],
                .subresource_range = color_range,
            }},
        });
    }

    pub fn present(renderer: *Renderer, image_index: u32) !void {
        _ = renderer.device.queuePresentKHR(renderer.queue, &.{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&renderer.swapchain.render_finished[image_index]),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&renderer.swapchain.handle),
            .p_image_indices = @ptrCast(&image_index),
        }) catch |failure| switch (failure) {
            // The next frame recreates it.
            error.OutOfDateKHR => renderer.swapchain.size = .{ .width = 0, .height = 0 },
            else => return failure,
        };
        renderer.frame_number += 1;
    }

    pub fn deinit(renderer: *Renderer) void {
        const device = renderer.device;
        // Shutting down is the one place where waiting for the GPU is correct.
        device.deviceWaitIdle() catch {};
        renderer.destroy_retired(true);
        renderer.destroy_swapchain(renderer.swapchain);
        device.destroyPipeline(renderer.pipeline, null);
        device.destroyPipelineLayout(renderer.layout, null);
        device.destroyQueryPool(renderer.query_pool, null);
        device.destroyCommandPool(renderer.command_pool, null);
        for (renderer.frames) |frame| {
            device.destroyFence(frame.fence, null);
            device.destroySemaphore(frame.image_acquired, null);
            device.destroyBuffer(frame.buffer, null);
        }
        for (renderer.memory) |memory| device.freeMemory(memory, null);
        device.destroyDevice(null);
        renderer.instance.destroySurfaceKHR(renderer.surface, null);
        renderer.instance.destroyDebugUtilsMessengerEXT(renderer.messenger, null);
        renderer.instance.destroyInstance(null);
    }
};

pub var message_count: u32 = 0;

fn on_message(
    _: vk.DebugUtilsMessageSeverityFlagsEXT,
    _: vk.DebugUtilsMessageTypeFlagsEXT,
    data: ?*const vk.DebugUtilsMessengerCallbackDataEXT,
    _: ?*anyopaque,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    message_count += 1;
    const message = if (data) |value| value.p_message orelse "?" else "?";
    if (message_count <= 10) std.debug.print("vulkan: {s}\n", .{message});
    return .false;
}
