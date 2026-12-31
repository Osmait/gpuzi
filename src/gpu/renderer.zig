//! Records and submits frames: one pipeline, one draw call, and an instance buffer for each frame
//! in flight. Which frame may start is the business of `FrameSchedule`.

const std = @import("std");
const vk = @import("vulkan");
const scene = @import("scene");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const written_memory = @import("device.zig").written_memory;
const LineMarker = @import("line_marker.zig").LineMarker;
const GlyphTextures = @import("glyph_textures.zig").GlyphTextures;
const Glyphs = @import("glyphs.zig").Glyphs;
const Kind = @import("glyphs.zig").Kind;
const KeptCommands = @import("kept_commands.zig").KeptCommands;
const PipelineMaker = @import("pipeline_maker.zig").PipelineMaker;
const Said = @import("kept_commands.zig").Said;
const Size = @import("frame_schedule.zig").Size;
const VideoTextures = @import("video_textures.zig").VideoTextures;
const color_range = @import("device.zig").color_range;
const create_pipeline = @import("pipeline.zig").create_pipeline;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const kept_max = @import("kept_commands.zig").kept_max;
const leave_out = @import("videos.zig").leave_out;
const popups_max = @import("popups.zig").popups_max;
/// Each popup draws in turns, as the window does, with its own resources (ADR 0038).
pub const popup_slots = popups_max * frames_in_flight;
/// After those of the popups, for the picture of a window (ADR 0142).
pub const picture_slot = popup_slots;
const assert = stdx.assert;

/// A frame that takes longer than this means that the GPU hangs.
const wait_max_ns = 2 * std.time.ns_per_s;
const timestamps_per_frame = 2;

/// Shapes that have room from the first frame. Twice as many each time that there are more.
const shapes_first = 2_048;

pub const Target = struct {
    image: vk.Image,
    view: vk.ImageView,
    /// What is drawn, from the first corner.
    size: Size,
    /// The rest gets the background. Null when there is no rest.
    whole: ?Size = null,
    /// Where the image starts in the scene, in whole pixels. A popup shows a part of it.
    offset: [2]f32 = .{ 0, 0 },
    after: union(enum) {
        copy_to: vk.Buffer,
        present: struct { wait: vk.Semaphore, signal: vk.Semaphore },
    },
};

/// How many shapes to draw, where the GPU reads it. So the commands do not change with it.
const Count = vk.DrawIndirectCommand;

/// The cuts of a line are read from there, and pixels are copied.
const staging_usage: vk.BufferUsageFlags = .{ .transfer_src = true, .vertex_buffer = true };

const FrameResources = struct {
    /// The shapes, and after the last one that fits, a `Count`. As many as a frame had, because all
    /// of it stays in memory.
    instances: Buffer = .{},
    /// The pixels of the glyphs that are new in this frame.
    staging: Buffer = .{},
    /// Copies those pixels. Recorded in each frame that has some.
    copying: ?vk.CommandBuffer = null,
    /// Draw, each one to its image. A popup has only the first.
    drawing: [kept_max]?vk.CommandBuffer = @splat(null),
    kept: KeptCommands = .{},
    fence: vk.Fence = .null,
};

pub const Renderer = struct {
    device: *const Device,
    format: vk.Format,
    smoothing: stdx.Smoothing,
    narrows: bool,
    layout: vk.PipelineLayout = .null,
    /// Null until the first frame, when somebody else makes it.
    pipeline: vk.Pipeline = .null,
    /// Who makes the pipeline, until it is taken.
    maker: ?*PipelineMaker = null,
    lines: ?*LineMarker = null,
    commands: vk.CommandPool = .null,
    queries: vk.QueryPool = .null,
    textures: ?GlyphTextures = null,
    /// Null until the window shows a video.
    videos: ?VideoTextures = null,
    frames: [frames_in_flight]FrameResources = @splat(.{}),
    primitives_max: u32,
    /// The same for popups, which upload no glyphs and are not timed. Each one is made when it is
    /// needed for the first time: most windows never show a popup. The last one is of the picture.
    popup_frames: [popup_slots + 1]FrameResources = @splat(.{}),

    pub const Options = struct {
        primitives_max: u32,
        glyphs: Glyphs.Limits,
        smoothing: stdx.Smoothing = .gray,
        /// Turns the numbers of Display P3 into those of sRGB, for who cannot show them.
        narrows: bool = false,
        /// Whether somebody asks `duration_ns`. Without it nothing is asked of the driver.
        times_frames: bool = false,
        /// With one, `init` does not wait for the pipeline. It must not move.
        maker: ?*PipelineMaker = null,
        /// With one, lines may come as cuts. It must not move either.
        lines: ?*LineMarker = null,
    };

    pub const Content = Glyphs.Content;

    pub fn init(device: *const Device, format: vk.Format, options: Options) !Renderer {
        assert(options.primitives_max > 0);
        var renderer: Renderer = .{
            .device = device,
            .format = format,
            .smoothing = options.smoothing,
            .narrows = options.narrows,
            .primitives_max = options.primitives_max,
            .lines = options.lines,
        };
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
                .size = @sizeOf([4]f32),
            }},
        }, null);
        if (options.maker) |maker| {
            const smoothing = options.smoothing;
            const narrows = options.narrows;
            const has_started = maker.start(device, renderer.layout, format, smoothing, narrows);
            if (has_started) renderer.maker = maker;
        }
        if (renderer.maker == null) try renderer.need_pipeline();
        renderer.commands = try handle.createCommandPool(&.{
            .flags = .{ .reset_command_buffer = true },
            .queue_family_index = device.family,
        }, null);
        if (options.times_frames and device.timestamp_period_ns != null) {
            renderer.queries = try handle.createQueryPool(&.{
                .query_type = .timestamp,
                .query_count = timestamps_per_frame * frames_in_flight,
            }, null);
        }
        const upload_bytes = options.glyphs.upload_bytes;
        for (&renderer.frames) |*frame| try renderer.init_frame(frame, upload_bytes);
        return renderer;
    }

    /// `upload_bytes` is null for a popup.
    fn init_frame(renderer: *Renderer, frame: *FrameResources, upload_bytes: ?u32) !void {
        const device = renderer.device;
        errdefer renderer.deinit_frame(frame);
        try renderer.make_room(frame, 1);
        if (upload_bytes) |bytes| frame.staging = try .init(
            device,
            bytes,
            staging_usage,
            &written_memory,
        );
        frame.fence = try device.handle.createFence(&.{}, null);
        var commands: [1 + kept_max]vk.CommandBuffer = undefined;
        const count: u32 = if (upload_bytes != null) commands.len else 1;
        try device.handle.allocateCommandBuffers(&.{
            .command_pool = renderer.commands,
            .level = .primary,
            .command_buffer_count = count,
        }, &commands);
        if (upload_bytes != null) frame.copying = commands[kept_max];
        const drawing = commands[0..@min(count, kept_max)];
        for (drawing, frame.drawing[0..drawing.len]) |command, *place| place.* = command;
    }

    /// Whoever calls knows that the GPU does not use the frame.
    fn make_room(renderer: *Renderer, frame: *FrameResources, shapes_count: usize) !void {
        assert(shapes_count <= renderer.primitives_max);
        const size_of = struct {
            fn size_of(count: u32) u32 {
                return count * @sizeOf(scene.Primitive) + @sizeOf(Count);
            }
        }.size_of;
        if (frame.instances.bytes.len >= size_of(@intCast(shapes_count))) return;
        var count: u32 = @min(shapes_first, renderer.primitives_max);
        while (count < shapes_count) count = @min(count * 2, renderer.primitives_max);
        const usage: vk.BufferUsageFlags = .{ .vertex_buffer = true, .indirect_buffer = true };
        frame.instances.deinit(renderer.device);
        // What was recorded names the one that ended.
        frame.kept = .{};
        frame.instances = try .init(renderer.device, size_of(count), usage, &written_memory);
    }

    /// Its commands go with the pool.
    fn deinit_frame(renderer: *Renderer, frame: *FrameResources) void {
        renderer.device.handle.destroyFence(frame.fence, null);
        frame.staging.deinit(renderer.device);
        frame.instances.deinit(renderer.device);
        frame.* = .{};
    }

    /// The GPU must have finished. Also cleans up an `init` that stopped half way: Vulkan ignores
    /// the handles that are still null.
    pub fn deinit(renderer: *Renderer) void {
        if (renderer.maker) |maker| {
            // It uses the layout until it ends. If it failed there is nothing to destroy.
            renderer.pipeline = maker.wait() catch .null;
        }
        const handle = renderer.device.handle;
        inline for (.{ &renderer.frames, &renderer.popup_frames }) |frames| for (frames) |*frame| {
            renderer.deinit_frame(frame);
        };
        handle.destroyQueryPool(renderer.queries, null);
        handle.destroyCommandPool(renderer.commands, null);
        handle.destroyPipeline(renderer.pipeline, null);
        handle.destroyPipelineLayout(renderer.layout, null);
        if (renderer.videos) |*videos| videos.deinit(renderer.device);
        if (renderer.textures) |*textures| textures.deinit(renderer.device);
        renderer.* = undefined;
    }

    /// Blocks only in the first frame, and in the one after a failure to make it.
    fn need_pipeline(renderer: *Renderer) !void {
        if (renderer.pipeline != .null) return;
        const maker = renderer.maker;
        renderer.maker = null;
        renderer.pipeline = if (maker) |busy|
            try busy.wait()
        else
            try create_pipeline(
                renderer.device,
                renderer.layout,
                renderer.format,
                renderer.smoothing,
                renderer.narrows,
            );
    }

    /// Where the pixels of new glyphs go before drawing, with `wanted` bytes if there is memory for
    /// them. The slot must be free.
    pub fn staging(renderer: *Renderer, slot: u32, wanted: u32) []u8 {
        const buffer = &renderer.frames[slot].staging;
        if (buffer.bytes.len < wanted) larger: {
            const device = renderer.device;
            // Without it, what does not fit goes on waiting as before.
            const larger = Buffer.init(device, wanted, staging_usage, &written_memory) catch
                break :larger;
            buffer.deinit(renderer.device);
            buffer.* = larger;
        }
        return buffer.bytes;
    }

    /// Before each frame: whether its lines may come as cuts, once some frame wanted it.
    pub fn choose_lines(renderer: *Renderer, glyphs: *Glyphs) void {
        const lines = renderer.lines orelse return;
        glyphs.takes_cuts = glyphs.wants_cuts and lines.is_ready(renderer.device);
    }

    /// Before each frame: makes the textures as tall as the glyphs want. It happens a few times in
    /// the life of an app, so it waits for the frames on their way. One for which there is no
    /// memory stays as it is, and a device that is lost is noticed by the next frame.
    pub fn grow(renderer: *Renderer, glyphs: *Glyphs) void {
        for (std.enums.values(Kind)) |kind| {
            const height = glyphs.wanted_height(kind) orelse continue;
            renderer.grow_one(glyphs, kind, height) catch {
                glyphs.cannot_grow(kind);
                continue;
            };
            glyphs.grown(kind);
        }
    }

    fn grow_one(renderer: *Renderer, glyphs: *Glyphs, kind: Kind, height: u32) !void {
        const handle = renderer.device.handle;
        try handle.deviceWaitIdle();
        var commands: [1]vk.CommandBuffer = undefined;
        try handle.allocateCommandBuffers(&.{
            .command_pool = renderer.commands,
            .level = .primary,
            .command_buffer_count = 1,
        }, &commands);
        defer handle.freeCommandBuffers(renderer.commands, &commands);
        const textures = &renderer.textures.?;
        const command: vk.CommandBufferProxy = .init(commands[0], handle.wrapper);
        const extent: vk.Extent3D = .{
            .width = glyphs.limits.side(kind),
            .height = height,
            .depth = 1,
        };
        try textures.grow(renderer.device, command, kind, extent, glyphs.height_now(kind));
        textures.write_set(renderer.device, textures.set, null);
        if (renderer.videos) |*videos| textures.write_set(renderer.device, videos.set, videos);
        // All that was recorded names the texture that ended.
        inline for (.{ &renderer.frames, &renderer.popup_frames }) |frames| for (frames) |*frame| {
            frame.kept = .{};
        };
    }

    /// The slot must be free: its previous frame was seen finished by `wait` or `is_finished`.
    pub fn draw(renderer: *Renderer, slot: u32, target: Target, content: Content) !void {
        try renderer.draw_with(&renderer.frames[slot], slot, target, content);
    }

    /// After the frame of the window, whose glyphs it uses. The slot must be free.
    pub fn draw_popup(
        renderer: *Renderer,
        slot: u32,
        target: Target,
        background: scene.Color,
        primitives: []const scene.Primitive,
    ) !void {
        assert(renderer.textures.?.is_ready);
        const frame = &renderer.popup_frames[slot];
        if (frame.fence == .null) try renderer.init_frame(frame, null);
        // It has one place for its commands, and its images come and go with its size.
        frame.kept = .{};
        try renderer.draw_with(frame, null, target, .{
            .background = background,
            .primitives = primitives,
            .uploads = &.{},
        });
    }

    /// Blocks until the last frame of a slot of a popup left the GPU. One that does not end counts
    /// as a device that is lost, which is replaced (ADR 0095).
    pub fn wait_popup(renderer: *Renderer, slot: u32) !void {
        const fence = renderer.popup_frames[slot].fence;
        renderer.wait_fence(fence) catch |failure| return switch (failure) {
            error.GpuTimeout => error.DeviceLost,
            else => |other| other,
        };
    }

    /// Before an image is destroyed. No frame may be using it.
    pub fn forget_image(renderer: *Renderer, image: vk.Image) void {
        for (&renderer.frames) |*frame| frame.kept.forget_image(@backingInt(image));
    }

    /// Timed when it has a slot of the window.
    fn draw_with(
        renderer: *Renderer,
        frame: *FrameResources,
        timed: ?u32,
        target: Target,
        content: Content,
    ) !void {
        assert(!target.size.is_empty());
        assert(timed != null or content.uploads.len == 0);
        try renderer.need_pipeline();
        try renderer.make_room(frame, content.primitives.len);
        const shapes_end = frame.instances.bytes.len - @sizeOf(Count);
        const bytes = std.mem.sliceAsBytes(content.primitives);
        assert(bytes.len <= shapes_end);
        @memcpy(frame.instances.bytes[0..bytes.len], bytes);
        const count: Count = .{
            .vertex_count = 4,
            .instance_count = @intCast(content.primitives.len),
            .first_vertex = 0,
            .first_instance = 0,
        };
        @memcpy(frame.instances.bytes[shapes_end..], std.mem.asBytes(&count));

        const textures = &renderer.textures.?;
        const has_videos = try renderer.has_new_videos(timed, &content);
        if (renderer.videos) |*videos| if (!videos.left_out.eql(.empty)) {
            const sent: [*]scene.Primitive = @ptrCast(@alignCast(frame.instances.bytes.ptr));
            leave_out(content.primitives, sent, videos.left_out);
        };
        const copies = content.uploads.len > 0 or !textures.is_ready or has_videos;
        // An older layer only hears a mistake with the glyphs when it sees both in one place.
        const is_together = copies and renderer.device.validates_by_buffer;
        const said = said_of(target, content.background);
        const choice = frame.kept.choose(said);
        const drawing: vk.CommandBufferProxy = .init(
            frame.drawing[choice.index].?,
            renderer.device.handle.wrapper,
        );
        if (!choice.is_recorded or is_together) {
            frame.kept.start(choice.index);
            // Not for one time: it is sent again, always after its last frame ended.
            try drawing.beginCommandBuffer(&.{});
            if (is_together) renderer.record_copies(drawing, frame, timed.?, &content);
            renderer.record(drawing, frame, timed, target, content.background);
            try drawing.endCommandBuffer();
            frame.kept.finish(choice.index, said);
        }
        const is_apart = copies and !is_together;
        if (is_apart) try renderer.record_apart(frame, timed.?, &content);
        var commands: [2]vk.CommandBuffer = .{ drawing.handle, drawing.handle };
        if (is_apart) commands[0] = frame.copying.?;
        const first: u32 = if (is_apart) 0 else 1;
        try submit(renderer.device, commands[first..], target, frame.fence);
        frame.kept.note_sent(choice.index);
        // These copies are of this frame only.
        if (is_together) frame.kept.start(choice.index);
        textures.is_ready = true;
    }

    /// Makes what the videos need, of which there is nothing until the window shows one.
    fn has_new_videos(renderer: *Renderer, timed: ?u32, content: *const Content) !bool {
        const videos = content.videos orelse return false;
        if (content.videos_named.eql(.empty)) return false;
        if (renderer.videos == null) {
            var made = try VideoTextures.init(renderer.device, &videos.rooms) orelse return false;
            errdefer made.deinit(renderer.device);
            made.set = try renderer.textures.?.make_set(renderer.device, &made);
            renderer.videos = made;
            // All that was recorded names the other set.
            for (&renderer.frames) |*frame| frame.kept = .{};
        }
        renderer.videos.?.choose(videos, renderer.device.side_max);
        if (!renderer.videos.?.needs_copies(videos, content.videos_named)) return false;
        // Only a frame of the window copies.
        const slot = timed.?;
        try renderer.videos.?.make_room(renderer.device, slot, videos, content.videos_named);
        return true;
    }

    fn record_copies(
        renderer: *Renderer,
        command: vk.CommandBufferProxy,
        frame: *const FrameResources,
        slot: u32,
        content: *const Content,
    ) void {
        const textures = &renderer.textures.?;
        textures.record_uploads(command, frame.staging.handle, content.uploads);
        for (content.uploads) |upload| if (upload.cuts_count > 0) {
            const letters = textures.textures.getPtrConst(.letter);
            renderer.lines.?.record(command, frame.staging.handle, letters, content.uploads);
            break;
        };
        const videos = &(renderer.videos orelse return);
        videos.record_copies(command, slot, content.videos orelse return, content.videos_named);
    }

    fn record_apart(
        renderer: *Renderer,
        frame: *const FrameResources,
        slot: u32,
        content: *const Content,
    ) !void {
        const wrapper = renderer.device.handle.wrapper;
        const command: vk.CommandBufferProxy = .init(frame.copying.?, wrapper);
        try command.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
        renderer.record_copies(command, frame, slot, content);
        try command.endCommandBuffer();
    }

    /// All that a frame does except its copies. Whatever is used here and may change is in `Said`
    /// or in the memory of the frame.
    fn record(
        renderer: *const Renderer,
        command: vk.CommandBufferProxy,
        frame: *const FrameResources,
        timed: ?u32,
        target: Target,
        background: scene.Color,
    ) void {
        const query = (timed orelse 0) * timestamps_per_frame;
        const is_timed = renderer.queries != .null and timed != null;
        if (is_timed) {
            command.resetQueryPool(renderer.queries, query, timestamps_per_frame);
            command.writeTimestamp2(.{ .top_of_pipe = true }, renderer.queries, query);
        }
        prepare_target(command, target.image);
        renderer.record_shapes(command, frame, target, background);
        switch (target.after) {
            .copy_to => |buffer| copy_target(command, target, buffer),
            .present => prepare_present(command, target.image),
        }
        if (is_timed) {
            command.writeTimestamp2(.{ .bottom_of_pipe = true }, renderer.queries, query + 1);
        }
    }

    fn record_shapes(
        renderer: *const Renderer,
        command: vk.CommandBufferProxy,
        frame: *const FrameResources,
        target: Target,
        background: scene.Color,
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
                .clear_value = .{ .color = .{
                    .float_32 = multiplied(shown(renderer, background)),
                } },
            }},
        });
        const width: f32 = @floatFromInt(extent.width);
        const height: f32 = @floatFromInt(extent.height);
        const viewport: [2]f32 = .{ width, height };
        const constants: [4]f32 = .{ width, height, target.offset[0], target.offset[1] };
        command.setViewport(0, &.{.{
            .x = 0,
            .y = 0,
            .width = viewport[0],
            .height = viewport[1],
            .min_depth = 0,
            .max_depth = 1,
        }});
        command.setScissor(0, &.{area_of(extent)});
        const stage: vk.ShaderStageFlags = .{ .vertex = true };
        command.pushConstants(renderer.layout, stage, 0, @sizeOf([4]f32), &constants);
        command.bindVertexBuffers(0, &.{frame.instances.handle}, &.{0});
        command.bindPipeline(.graphics, renderer.pipeline);
        const set = if (renderer.videos) |*videos| videos.set else renderer.textures.?.set;
        const sets = [_]vk.DescriptorSet{set};
        command.bindDescriptorSets(.graphics, renderer.layout, 0, &sets, null);
        const count_start = frame.instances.bytes.len - @sizeOf(Count);
        command.drawIndirect(frame.instances.handle, count_start, 1, @sizeOf(Count));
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
        try renderer.wait_fence(renderer.frames[slot].fence);
    }

    fn wait_fence(renderer: *Renderer, fence: vk.Fence) !void {
        const handle = renderer.device.handle;
        const result = try handle.waitForFences(&.{fence}, .true, wait_max_ns);
        if (result != .success) return error.GpuTimeout;
        try handle.resetFences(&.{fence});
    }

    /// How long the GPU took to draw the last frame of a slot that finished.
    pub fn duration_ns(renderer: *const Renderer, slot: u32) !?u64 {
        if (renderer.queries == .null) return null;
        const period = renderer.device.timestamp_period_ns.?;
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
        return elapsed_ns(ticks, renderer.device.timestamp_bits, period);
    }
};

/// The counter of a GPU has as many bits as it says, and starts again from zero after the last one.
/// What is in the bits above is not promised.
fn elapsed_ns(ticks: [timestamps_per_frame]u64, bits: u32, period: f32) u64 {
    assert(bits > 0 and bits <= 64);
    const mask = @as(u64, std.math.maxInt(u64)) >> @intCast(64 - bits);
    const elapsed: f64 = @floatFromInt((ticks[1] -% ticks[0]) & mask);
    return std.math.lossyCast(u64, elapsed * period);
}

test "renderer: the time of a frame is right when the counter starts again inside of it" {
    const last_36 = (1 << 36) - 1;
    try std.testing.expectEqual(1_000, elapsed_ns(.{ last_36 - 9, 90 }, 36, 10));
    // As a driver that leaves something above its bits.
    try std.testing.expectEqual(20, elapsed_ns(.{ 5 | 1 << 40, 7 }, 36, 10));
    try std.testing.expectEqual(30, elapsed_ns(.{ std.math.maxInt(u64), 2 }, 64, 10));
    // Nobody waits that long, and still it is a number.
    const most: u64 = std.math.maxInt(u64);
    try std.testing.expectEqual(most, elapsed_ns(.{ 0, most }, 64, 83.333));
}

fn said_of(target: Target, background: scene.Color) Said {
    return .{
        .image = @backingInt(target.image),
        .view = @backingInt(target.view),
        .size = target.size,
        .whole = target.whole orelse target.size,
        .offset = target.offset,
        .background = background,
        .copy_to = switch (target.after) {
            .copy_to => |buffer| @backingInt(buffer),
            .present => null,
        },
    };
}

/// The commands go in order: what one copies, the next one sees.
fn submit(
    device: *const Device,
    commands: []const vk.CommandBuffer,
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
    var infos: [2]vk.CommandBufferSubmitInfo = undefined;
    for (commands, infos[0..commands.len]) |command, *info| {
        info.* = .{ .command_buffer = command, .device_mask = 0 };
    }
    try device.handle.queueSubmit2(device.queue, &.{.{
        .wait_semaphore_info_count = semaphore_count,
        .p_wait_semaphore_infos = @ptrCast(&wait),
        .command_buffer_info_count = @intCast(commands.len),
        .p_command_buffer_infos = &infos,
        .signal_semaphore_info_count = semaphore_count,
        .p_signal_semaphore_infos = @ptrCast(&signal),
    }}, fence);
}

/// No shader paints what is behind everything, so here it becomes what `narrowed` gives for the
/// rest.
fn shown(renderer: *const Renderer, color: scene.Color) scene.Color {
    if (!renderer.narrows) return color;
    var pixel = [4]u8{ color.red, color.green, color.blue, 255 };
    scene.color_profile.Profile.show_from(.display_p3, .srgb, &pixel);
    return .{ .red = pixel[0], .green = pixel[1], .blue = pixel[2], .alpha = color.alpha };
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
