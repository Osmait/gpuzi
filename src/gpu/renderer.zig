//! Records and submits frames: one pipeline, one draw call, and an instance buffer for each frame
//! in flight. Which frame may start is the business of `FrameSchedule`.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const GlyphTextures = @import("glyph_textures.zig").GlyphTextures;
const Glyphs = @import("glyphs.zig").Glyphs;
const Size = @import("frame_schedule.zig").Size;
const Upload = @import("glyphs.zig").Upload;
const color_range = @import("device.zig").color_range;
const create_pipeline = @import("pipeline.zig").create_pipeline;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const assert = stdx.assert;

/// A frame that takes longer than this means that the GPU hangs.
const wait_max_ns = 2 * std.time.ns_per_s;
const timestamps_per_frame = 2;

/// ADR 0004: reading instances from the memory of the CPU was the slow part.
const instance_memory = [_]vk.MemoryPropertyFlags{
    .{ .device_local = true, .host_visible = true, .host_coherent = true },
    .{ .host_visible = true, .host_coherent = true },
};

/// The GPU copies from here once, so its own memory would win nothing.
const staging_memory = [_]vk.MemoryPropertyFlags{
    .{ .host_visible = true, .host_coherent = true },
};

pub const Target = struct {
    image: vk.Image,
    view: vk.ImageView,
    /// What is drawn, from the first corner.
    size: Size,
    /// The rest gets the background. Null when there is no rest.
    whole: ?Size = null,
    after: union(enum) {
        copy_to: vk.Buffer,
        present: struct { wait: vk.Semaphore, signal: vk.Semaphore },
    },
};

const FrameResources = struct {
    instances: Buffer = .{},
    /// The pixels of the glyphs that are new in this frame.
    staging: Buffer = .{},
    command: ?vk.CommandBuffer = null,
    fence: vk.Fence = .null,
};

pub const Renderer = struct {
    device: *const Device,
    layout: vk.PipelineLayout = .null,
    pipeline: vk.Pipeline = .null,
    commands: vk.CommandPool = .null,
    queries: vk.QueryPool = .null,
    textures: ?GlyphTextures = null,
    frames: [frames_in_flight]FrameResources = @splat(.{}),

    pub const Options = struct { primitives_max: u32, glyphs: Glyphs.Limits };

    /// What a frame shows, from back to front, and the new glyphs that it needs for that.
    pub const Content = struct {
        background: scene.Color,
        primitives: []const scene.Primitive,
        uploads: []const Upload,
    };

    pub fn init(device: *const Device, format: vk.Format, options: Options) !Renderer {
        assert(options.primitives_max > 0);
        var renderer: Renderer = .{ .device = device };
        errdefer renderer.deinit();
        const handle = device.handle;
        renderer.textures = try .init(device, options.glyphs);
        renderer.layout = try handle.createPipelineLayout(&.{
            .set_layout_count = 1,
            .p_set_layouts = &.{renderer.textures.?.set_layout},
            .push_constant_range_count = 1,
            .p_push_constant_ranges = &.{.{
                .stage_flags = .{ .vertex = true },
                .offset = 0,
                .size = @sizeOf([2]f32),
            }},
        }, null);
        renderer.pipeline = try create_pipeline(device, renderer.layout, format);
        renderer.commands = try handle.createCommandPool(&.{
            .flags = .{ .reset_command_buffer = true },
            .queue_family_index = device.family,
        }, null);
        if (device.timestamp_period_ns != null) {
            renderer.queries = try handle.createQueryPool(&.{
                .query_type = .timestamp,
                .query_count = timestamps_per_frame * frames_in_flight,
            }, null);
        }
        for (&renderer.frames) |*frame| try renderer.init_frame(frame, options);
        return renderer;
    }

    fn init_frame(renderer: *Renderer, frame: *FrameResources, options: Options) !void {
        const device = renderer.device;
        const size = options.primitives_max * @sizeOf(scene.Primitive);
        frame.instances = try .init(device, size, .{ .vertex_buffer = true }, &instance_memory);
        frame.staging = try .init(
            device,
            options.glyphs.upload_bytes,
            .{ .transfer_src = true },
            &staging_memory,
        );
        var command: [1]vk.CommandBuffer = undefined;
        try device.handle.allocateCommandBuffers(&.{
            .command_pool = renderer.commands,
            .level = .primary,
            .command_buffer_count = 1,
        }, &command);
        frame.command = command[0];
        frame.fence = try device.handle.createFence(&.{}, null);
    }

    /// The GPU must have finished. Also cleans up an `init` that stopped half way: Vulkan ignores
    /// the handles that are still null.
    pub fn deinit(renderer: *Renderer) void {
        const handle = renderer.device.handle;
        for (&renderer.frames) |*frame| {
            handle.destroyFence(frame.fence, null);
            frame.staging.deinit(renderer.device);
            frame.instances.deinit(renderer.device);
        }
        handle.destroyQueryPool(renderer.queries, null);
        handle.destroyCommandPool(renderer.commands, null);
        handle.destroyPipeline(renderer.pipeline, null);
        handle.destroyPipelineLayout(renderer.layout, null);
        if (renderer.textures) |*textures| textures.deinit(renderer.device);
        renderer.* = undefined;
    }

    /// Where the pixels of new glyphs go before drawing. The slot must be free.
    pub fn staging(renderer: *const Renderer, slot: u32) []u8 {
        return renderer.frames[slot].staging.bytes;
    }

    /// The slot must be free: its previous frame was seen finished by `wait` or `is_finished`.
    pub fn draw(renderer: *Renderer, slot: u32, target: Target, content: Content) !void {
        assert(!target.size.is_empty());
        const frame = &renderer.frames[slot];
        const bytes = std.mem.sliceAsBytes(content.primitives);
        assert(bytes.len <= frame.instances.bytes.len);
        @memcpy(frame.instances.bytes[0..bytes.len], bytes);

        const handle = renderer.device.handle;
        const command: vk.CommandBufferProxy = .init(frame.command.?, handle.wrapper);
        try command.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
        const query = slot * timestamps_per_frame;
        if (renderer.queries != .null) {
            command.resetQueryPool(renderer.queries, query, timestamps_per_frame);
            command.writeTimestamp2(.{ .top_of_pipe = true }, renderer.queries, query);
        }
        const textures = &renderer.textures.?;
        textures.record_uploads(command, frame.staging.handle, content.uploads);
        prepare_target(command, target.image);
        const count: u32 = @intCast(content.primitives.len);
        renderer.record(command, frame, target, content.background, count);
        switch (target.after) {
            .copy_to => |buffer| copy_target(command, target, buffer),
            .present => prepare_present(command, target.image),
        }
        if (renderer.queries != .null) {
            command.writeTimestamp2(.{ .bottom_of_pipe = true }, renderer.queries, query + 1);
        }
        try command.endCommandBuffer();
        try submit(renderer.device, command, target, frame.fence);
        textures.is_ready = true;
    }

    fn record(
        renderer: *const Renderer,
        command: vk.CommandBufferProxy,
        frame: *const FrameResources,
        target: Target,
        background: scene.Color,
        count: u32,
    ) void {
        const extent = target.size;
        command.beginRendering(&.{
            .render_area = area_of(target.whole orelse extent),
            .layer_count = 1,
            .view_mask = 0,
            .color_attachment_count = 1,
            .p_color_attachments = &.{.{
                .image_view = target.view,
                .image_layout = .color_attachment_optimal,
                .resolve_mode = .{},
                .resolve_image_layout = .undefined,
                .load_op = .clear,
                .store_op = .store,
                .clear_value = .{ .color = .{ .float_32 = multiplied(background) } },
            }},
        });
        const viewport: [2]f32 = .{ @floatFromInt(extent.width), @floatFromInt(extent.height) };
        command.setViewport(0, &.{.{
            .x = 0,
            .y = 0,
            .width = viewport[0],
            .height = viewport[1],
            .min_depth = 0,
            .max_depth = 1,
        }});
        command.setScissor(0, &.{area_of(extent)});
        if (count > 0) {
            const stage: vk.ShaderStageFlags = .{ .vertex = true };
            command.pushConstants(renderer.layout, stage, 0, @sizeOf([2]f32), &viewport);
            command.bindVertexBuffers(0, &.{frame.instances.handle}, &.{0});
            command.bindPipeline(.graphics, renderer.pipeline);
            const sets = [_]vk.DescriptorSet{renderer.textures.?.set};
            command.bindDescriptorSets(.graphics, renderer.layout, 0, &sets, null);
            command.draw(4, count, 0, 0);
        }
        command.endRendering();
    }

    /// Whether the last frame of a slot left the GPU. Asked once for each frame.
    pub fn is_finished(renderer: *Renderer, slot: u32) !bool {
        const handle = renderer.device.handle;
        const fence = renderer.frames[slot].fence;
        if (try handle.getFenceStatus(fence) != .success) return false;
        try handle.resetFences(&.{fence});
        return true;
    }

    /// Blocks. Only for shutting down and for drawing offscreen; a window asks `is_finished`.
    pub fn wait(renderer: *Renderer, slot: u32) !void {
        const handle = renderer.device.handle;
        const fence = renderer.frames[slot].fence;
        const result = try handle.waitForFences(&.{fence}, .true, wait_max_ns);
        if (result != .success) return error.GpuTimeout;
        try handle.resetFences(&.{fence});
    }

    /// How long the GPU took to draw the last frame of a slot that finished.
    pub fn duration_ns(renderer: *const Renderer, slot: u32) !?u64 {
        const period = renderer.device.timestamp_period_ns orelse return null;
        var ticks: [timestamps_per_frame]u64 = undefined;
        const result = try renderer.device.handle.getQueryPoolResults(
            renderer.queries,
            slot * timestamps_per_frame,
            timestamps_per_frame,
            @sizeOf(@TypeOf(ticks)),
            &ticks,
            @sizeOf(u64),
            .{ .@"64" = true },
        );
        if (result != .success) return null;
        const elapsed: f64 = @floatFromInt(ticks[1] -% ticks[0]);
        return @intFromFloat(elapsed * period);
    }
};

fn submit(
    device: *const Device,
    command: vk.CommandBufferProxy,
    target: Target,
    fence: vk.Fence,
) !void {
    const stage: vk.PipelineStageFlags2 = .{ .color_attachment_output = true };
    var wait: vk.SemaphoreSubmitInfo = .{
        .semaphore = .null,
        .value = 0,
        .stage_mask = stage,
        .device_index = 0,
    };
    var signal = wait;
    var semaphore_count: u32 = 0;
    switch (target.after) {
        .copy_to => {},
        .present => |semaphores| {
            wait.semaphore = semaphores.wait;
            signal.semaphore = semaphores.signal;
            semaphore_count = 1;
        },
    }
    try device.handle.queueSubmit2(device.queue, &.{.{
        .wait_semaphore_info_count = semaphore_count,
        .p_wait_semaphore_infos = @ptrCast(&wait),
        .command_buffer_info_count = 1,
        .p_command_buffer_infos = &.{.{ .command_buffer = command.handle, .device_mask = 0 }},
        .signal_semaphore_info_count = semaphore_count,
        .p_signal_semaphore_infos = @ptrCast(&signal),
    }}, fence);
}

fn multiplied(color: scene.Color) [4]f32 {
    const alpha = @as(f32, @floatFromInt(color.alpha)) / 255;
    return .{
        @as(f32, @floatFromInt(color.red)) / 255 * alpha,
        @as(f32, @floatFromInt(color.green)) / 255 * alpha,
        @as(f32, @floatFromInt(color.blue)) / 255 * alpha,
        alpha,
    };
}

fn area_of(size: Size) vk.Rect2D {
    return .{
        .offset = .{ .x = 0, .y = 0 },
        .extent = .{ .width = size.width, .height = size.height },
    };
}

/// Its old content is not needed.
fn prepare_target(command: vk.CommandBufferProxy, image: vk.Image) void {
    command.pipelineBarrier2(&.{
        .image_memory_barrier_count = 1,
        .p_image_memory_barriers = &.{.{
            .src_stage_mask = .{ .color_attachment_output = true },
            .src_access_mask = .{},
            .dst_stage_mask = .{ .color_attachment_output = true },
            .dst_access_mask = .{ .color_attachment_write = true, .color_attachment_read = true },
            .old_layout = .undefined,
            .new_layout = .color_attachment_optimal,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresource_range = color_range,
        }},
    });
}

fn prepare_present(command: vk.CommandBufferProxy, image: vk.Image) void {
    command.pipelineBarrier2(&.{
        .image_memory_barrier_count = 1,
        .p_image_memory_barriers = &.{.{
            .src_stage_mask = .{ .color_attachment_output = true },
            .src_access_mask = .{ .color_attachment_write = true },
            // The semaphore that follows covers the rest.
            .dst_stage_mask = .{ .color_attachment_output = true },
            .dst_access_mask = .{},
            .old_layout = .color_attachment_optimal,
            .new_layout = .present_src_khr,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresource_range = color_range,
        }},
    });
}

fn copy_target(command: vk.CommandBufferProxy, target: Target, buffer: vk.Buffer) void {
    command.pipelineBarrier2(&.{
        .image_memory_barrier_count = 1,
        .p_image_memory_barriers = &.{.{
            .src_stage_mask = .{ .color_attachment_output = true },
            .src_access_mask = .{ .color_attachment_write = true },
            .dst_stage_mask = .{ .copy = true },
            .dst_access_mask = .{ .transfer_read = true },
            .old_layout = .color_attachment_optimal,
            .new_layout = .transfer_src_optimal,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .image = target.image,
            .subresource_range = color_range,
        }},
    });
    command.copyImageToBuffer(target.image, .transfer_src_optimal, buffer, &.{.{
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
        .image_extent = .{
            .width = target.size.width,
            .height = target.size.height,
            .depth = 1,
        },
    }});
    command.pipelineBarrier2(&.{
        .memory_barrier_count = 1,
        .p_memory_barriers = &.{.{
            .src_stage_mask = .{ .copy = true },
            .src_access_mask = .{ .transfer_write = true },
            .dst_stage_mask = .{ .host = true },
            .dst_access_mask = .{ .host_read = true },
        }},
    });
}
