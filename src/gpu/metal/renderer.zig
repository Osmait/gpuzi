//! Records and sends frames with Metal: one pipeline, one draw call, and a buffer of shapes for
//! each frame in flight. Which frame may start is the business of `FrameSchedule`.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
pub const Format = @import("format.zig").Format;
const Area = @import("../damage.zig").Area;
const Glyphs = @import("../glyphs.zig").Glyphs;
const Id = objc.Id;
const Kind = @import("../glyphs.zig").Kind;
const Size = @import("../frame_schedule.zig").Size;
const Upload = @import("../glyphs.zig").Upload;
const Held = @import("video_textures.zig").Held;
const VideoSet = @import("../videos.zig").VideoSet;
const VideoTextures = @import("video_textures.zig").VideoTextures;
const Videos = @import("../videos.zig").Videos;
const atlas_side_max = @import("../atlas.zig").side_max;
const first_height = @import("../glyphs.zig").first_height;
const frames_in_flight = @import("../frame_schedule.zig").frames_in_flight;
const objc = stdx.objc;
const popups_max = @import("../popups.zig").popups_max;
const leave_out = @import("../videos.zig").leave_out;
const none_held = @import("video_textures.zig").none_held;
const release_held = @import("video_textures.zig").release_held;
const send = objc.send;
const videos_max = stdx.videos_max;
const assert = stdx.assert;

comptime {
    // The numbers of Metal are as large as a pointer, and every Mac that runs it has 64 bits.
    assert(@sizeOf(usize) == @sizeOf(u64));
}

const Extent = extern struct { width: u64, height: u64, depth: u64 };
const Origin = extern struct { x: u64, y: u64, z: u64 };
const Region = extern struct { origin: Origin, size: Extent };
const ClearColor = extern struct { red: f64, green: f64, blue: f64, alpha: f64 };

const load_keep: usize = 1;
const load_clear: usize = 2;
const store_keep: usize = 1;
const blend_one: usize = 1;
const blend_one_minus_source_alpha: usize = 5;
pub const usage_read: usize = 1;
pub const usage_target: usize = 4;
const storage_private: usize = 2;
/// One memory that both use, or a copy that the system brings to the graphics card, where it has a
/// memory of its own.
const storage_shared: usize = 0;
const storage_managed: usize = 1;
const triangle_strip: usize = 4;
const status_completed: usize = 4;
const status_error: usize = 5;

/// With Vulkan a thread makes the pipeline. Here the system has it from the last time.
pub const PipelineMaker = struct {};

/// Each popup draws in turns, as the window does, with its own resources.
const popup_slots = popups_max * frames_in_flight;
/// After those of the popups, for the picture of a window (ADR 0142).
pub const picture_slot = popup_slots;

pub const Target = struct {
    texture: Id,
    size: Size,
    /// Where the picture starts in the scene, in whole pixels. A popup shows a part of it.
    offset: [2]f32 = .{ 0, 0 },
    /// The only pixels that are painted. The others keep what they have. Null for all of them.
    /// Only over a background that is not seen through.
    area: ?Area = null,
    after: union(enum) {
        nothing,
        /// Row after row, without gaps.
        copy_to: Id,
        /// The drawable that has the texture.
        present: Id,
    },
};

/// What a buffer has room for at first. Most windows and all menus have fewer shapes, and once the
/// graphics card reads a buffer all of it counts as memory of the app, used or not.
const shapes_first = 1_024;

/// How many rows of an atlas are copied in one call, when it becomes taller. On the stack.
const rows_at_once = 8;

/// How long video textures stay after no frame names a video: long enough not to blink while
/// scrolling, and short enough that a window at rest gives them back.
pub const videos_rest_after_ns = 10 * std.time.ns_per_s;
/// How long to wait before trying again when the graphics card was still busy at the deadline.
pub const videos_retry_after_ns = 100 * std.time.ns_per_ms;

const FrameResources = struct {
    /// The shapes, and at its end one more for what is behind, when only a part is painted.
    instances: Buffer = .{},
    /// The pixels of the glyphs that are new in this frame.
    staging: Buffer = .{},
    /// The last one that was sent, until somebody sees that it ended.
    command: Id = null,
    /// What it reads of the videos.
    held: Held = none_held,
    duration_ns: ?u64 = null,
};

pub const Renderer = struct {
    device: *const Device,
    primitives_max: u32,
    format: Format,
    pipeline: Id = null,
    /// The one that paints videos too. Null until the window shows one (ADR 0130).
    pipeline_with_videos: Id = null,
    textures: std.EnumArray(Kind, Id) = .initFill(null),
    /// Null until the window shows a video, and again after none is named for a while.
    videos: ?VideoTextures = null,
    /// When `videos` can be let go of if no frame names one before then.
    videos_rest_at_ns: ?u64 = null,
    frames: [frames_in_flight]FrameResources = @splat(.{}),
    /// The same for popups, which upload no glyphs and are not timed. Each one is made when it is
    /// drawn for the first time, because most windows never show that many. The last one is of the
    /// picture.
    popup_frames: [popup_slots + 1]FrameResources = @splat(.{}),

    pub const Options = struct { primitives_max: u32, glyphs: Glyphs.Limits };

    pub const Content = Glyphs.Content;

    pub const Error = Device.Error || error{DeviceLost};

    pub fn init(device: *const Device, format: Format, options: Options) Error!Renderer {
        assert(device.is_open);
        assert(options.primitives_max > 0);
        const pool: objc.Pool = .start();
        defer pool.end();
        var renderer: Renderer = .{
            .device = device,
            .primitives_max = options.primitives_max,
            .format = format,
        };
        errdefer renderer.deinit();
        renderer.pipeline = if (format == .bgra8 and device.pipeline != null)
            objc.retain(device.pipeline)
        else
            try create_pipeline(device, format, "primitive_fragment");
        for (std.enums.values(Kind)) |kind| {
            const side = options.glyphs.side(kind);
            // Only what the processor writes and reads in one place is copied by it when it grows.
            const height = if (device.has_one_memory())
                first_height(&options.glyphs, kind)
            else
                side;
            const size: Size = .{ .width = side, .height = height };
            renderer.textures.set(kind, try create_atlas(device, size, texels_of(kind)));
        }
        for (&renderer.frames) |*frame| {
            frame.instances = try renderer.create_instances(0);
            frame.staging = try device.create_buffer(options.glyphs.upload_bytes);
        }
        return renderer;
    }

    fn create_instances(renderer: *const Renderer, wanted: u32) Error!Buffer {
        assert(wanted <= renderer.primitives_max);
        // Twice as many each time, so a frame that grows little by little seldom makes another.
        const room = std.math.ceilPowerOfTwoAssert(u32, @max(wanted, shapes_first));
        const count = @min(room, renderer.primitives_max) + 1;
        return renderer.device.create_buffer(count * @sizeOf(scene.Primitive));
    }

    /// Room for the shapes and videos of the next frame of a slot, which must be free. Before
    /// anything of that frame is noted, because there may be no memory.
    pub fn make_room(renderer: *Renderer, slot: u32, content: Content) Error!void {
        try renderer.make_room_in(&renderer.frames[slot], content.primitives.len);
        const videos = content.videos orelse return;
        if (content.videos_named.eql(.empty)) return;
        if (renderer.videos == null) {
            renderer.videos = try .init(renderer.device, &videos.rooms);
        }
        try renderer.videos.?.make_room(renderer.device, slot, videos, content.videos_named);
    }

    fn make_room_in(renderer: *const Renderer, frame: *FrameResources, wanted: usize) Error!void {
        assert(frame.command == null);
        if (frame.instances.bytes.len >= (wanted + 1) * @sizeOf(scene.Primitive)) return;
        const larger = try renderer.create_instances(@intCast(wanted));
        frame.instances.deinit();
        frame.instances = larger;
    }

    /// Waits for what the graphics card still draws. Also after an `init` that stopped half way.
    pub fn deinit(renderer: *Renderer) void {
        inline for (.{ &renderer.frames, &renderer.popup_frames }) |frames| for (frames) |*frame| {
            send(void, frame.command, "waitUntilCompleted", .{});
            objc.release(frame.command);
            release_held(&frame.held);
            frame.instances.deinit();
            frame.staging.deinit();
        };
        if (renderer.videos) |*videos| videos.deinit();
        for (renderer.textures.values) |texture| objc.release(texture);
        objc.release(renderer.pipeline);
        objc.release(renderer.pipeline_with_videos);
        renderer.* = undefined;
    }

    /// Before each frame: makes the textures as tall as the glyphs want (ADR 0160). It happens a
    /// few times in the life of an app. One for which there is no memory stays as it is.
    pub fn grow(renderer: *Renderer, glyphs: *Glyphs) void {
        for (std.enums.values(Kind)) |kind| {
            const height = glyphs.wanted_height(kind) orelse continue;
            renderer.grow_one(kind, .{
                .width = glyphs.limits.side(kind),
                .height = height,
            }, glyphs.height_now(kind)) catch {
                glyphs.cannot_grow(kind);
                continue;
            };
            glyphs.grown(kind);
        }
    }

    /// What was drawn with the one that ends keeps it until the graphics card is done.
    fn grow_one(renderer: *Renderer, kind: Kind, size: Size, height: u32) Error!void {
        const pool: objc.Pool = .start();
        defer pool.end();
        const before = renderer.textures.get(kind);
        // A graphics card with a memory of its own has all of it from the start.
        if (send(usize, before, "height", .{}) >= size.height) return;
        const taller = try create_atlas(renderer.device, size, texels_of(kind));
        // The graphics card may still have to copy the glyphs of a frame.
        for (&renderer.frames) |*frame| send(void, frame.command, "waitUntilCompleted", .{});
        // Not with a copy of the graphics card, for what `write_uploads` says.
        var pixels: [rows_at_once * atlas_side_max * 4]u8 = undefined;
        const row_bytes: usize = size.width * kind.bytes_per_texel();
        var row: u32 = 0;
        while (row < height) : (row += rows_at_once) {
            const part: Region = .{
                .origin = .{ .x = 0, .y = row, .z = 0 },
                .size = .{
                    .width = size.width,
                    .height = @min(rows_at_once, height - row),
                    .depth = 1,
                },
            };
            send(void, before, "getBytes:bytesPerRow:fromRegion:mipmapLevel:", .{
                @as(*anyopaque, &pixels), row_bytes, part, @as(usize, 0),
            });
            send(void, taller, "replaceRegion:mipmapLevel:withBytes:bytesPerRow:", .{
                part, @as(usize, 0), @as(*const anyopaque, &pixels), row_bytes,
            });
        }
        objc.release(before);
        renderer.textures.set(kind, taller);
    }

    /// Where the pixels of new glyphs go before drawing, with `wanted` bytes if there is memory for
    /// them. The slot must be free.
    pub fn staging(renderer: *Renderer, slot: u32, wanted: u32) []u8 {
        assert(renderer.frames[slot].command == null);
        const buffer = &renderer.frames[slot].staging;
        if (buffer.bytes.len < wanted) larger: {
            // Without it, what does not fit goes on waiting as before.
            const larger = renderer.device.create_buffer(wanted) catch break :larger;
            buffer.deinit();
            buffer.* = larger;
        }
        return buffer.bytes;
    }

    /// The slot must be free: its last frame was seen finished by `wait` or `is_finished`.
    pub fn draw(renderer: *Renderer, slot: u32, target: Target, content: Content) Error!void {
        try renderer.draw_with(&renderer.frames[slot], slot, null, target, content);
    }

    /// After the frame of the window, whose glyphs it uses. The slot must be free.
    pub fn draw_popup(
        renderer: *Renderer,
        slot: u32,
        target: Target,
        background: scene.Color,
        videos: NamedVideos,
        primitives: []const scene.Primitive,
    ) Error!void {
        const frame = &renderer.popup_frames[slot];
        try renderer.make_room_in(frame, primitives.len);
        var popup_staging: Buffer = .{};
        defer popup_staging.deinit();
        if (videos.all) |all| if (!videos.named.eql(.empty)) {
            if (renderer.videos == null) {
                renderer.videos = try .init(renderer.device, &all.rooms);
            }
            const needed = renderer.videos.?.copy_bytes_needed(all, videos.named);
            if (needed > 0) popup_staging = try renderer.device.create_buffer(needed);
        };
        const staging_buffer = if (popup_staging.handle != null) &popup_staging else null;
        try renderer.draw_with(frame, null, staging_buffer, target, .{
            .background = background,
            .primitives = primitives,
            .uploads = &.{},
            .videos = videos.all,
            .videos_named = videos.named,
        });
    }

    /// When `videos` can be let go of if no frame names one before then. Null when there are none
    /// or the last frame still used them.
    pub fn videos_deadline_ns(renderer: *const Renderer) ?u64 {
        if (renderer.videos == null) return null;
        return renderer.videos_rest_at_ns;
    }

    /// Lets go of `videos` once `videos_rest_at_ns` has passed and the graphics card is done with
    /// every frame and popup. If something is still on its way, asks again after
    /// `videos_retry_after_ns` so the loop does not spin on a past deadline.
    pub fn rest_videos(renderer: *Renderer, now: u64) void {
        const videos = &(renderer.videos orelse return);
        const deadline = renderer.videos_rest_at_ns orelse return;
        if (now < deadline) return;
        for (&renderer.frames) |*frame| {
            if (frame.command != null) {
                renderer.videos_rest_at_ns = now +| videos_retry_after_ns;
                return;
            }
        }
        for (&renderer.popup_frames) |*frame| {
            if (frame.command == null) continue;
            if (send(usize, frame.command, "status", .{}) < status_completed) {
                renderer.videos_rest_at_ns = now +| videos_retry_after_ns;
                return;
            }
            renderer.end(frame);
        }
        videos.deinit();
        renderer.videos = null;
        renderer.videos_rest_at_ns = null;
    }

    /// Blocks until the last frame of a slot of a popup left the graphics card, if there was one.
    pub fn wait_popup(renderer: *Renderer, slot: u32) error{DeviceLost}!void {
        const frame = &renderer.popup_frames[slot];
        if (frame.command != null) try renderer.wait_frame(frame);
    }

    /// `slot` is null for a popup, which brings nothing new unless `popup_staging` has a copy.
    fn draw_with(
        renderer: *Renderer,
        frame: *FrameResources,
        slot: ?u32,
        popup_staging: ?*const Buffer,
        target: Target,
        content: Content,
    ) Error!void {
        assert(frame.command == null);
        assert(!target.size.is_empty());
        const bytes = std.mem.sliceAsBytes(content.primitives);
        assert(bytes.len + @sizeOf(scene.Primitive) <= frame.instances.bytes.len);
        @memcpy(frame.instances.bytes[0..bytes.len], bytes);
        const pool: objc.Pool = .start();
        defer pool.end();
        if (!content.videos_named.eql(.empty) and renderer.pipeline_with_videos == null) {
            renderer.pipeline_with_videos = try create_pipeline(
                renderer.device,
                renderer.format,
                "primitive_fragment_with_videos",
            );
        }
        const command = send(Id, renderer.device.queue, "commandBuffer", .{}) orelse
            return error.DeviceLost;
        if (content.uploads.len > 0) {
            if (renderer.is_popup_drawing()) {
                renderer.record_uploads(command, frame, content.uploads);
            } else renderer.write_uploads(frame, content.uploads);
        }
        if (content.videos) |videos| if (!content.videos_named.eql(.empty)) {
            if (slot) |own| {
                renderer.videos.?.record_copies(command, own, videos, content.videos_named);
            } else if (popup_staging) |staging_buffer| {
                renderer.videos.?.record_copies_with(
                    command,
                    staging_buffer,
                    videos,
                    content.videos_named,
                );
            }
        };
        errdefer release_held(&frame.held);
        renderer.record_shapes(command, frame, target, content);
        switch (target.after) {
            .nothing => {},
            .copy_to => |buffer| copy_target(command, target, buffer),
            .present => |drawable| send(void, command, "presentDrawable:", .{drawable}),
        }
        send(void, command, "commit", .{});
        frame.command = objc.retain(command);
        if (!content.videos_named.eql(.empty)) {
            renderer.videos_rest_at_ns = null;
        } else if (slot != null and renderer.videos != null and
            renderer.videos_rest_at_ns == null)
        {
            renderer.videos_rest_at_ns = now_ns() +| videos_rest_after_ns;
        }
    }

    /// The place of a glyph is only given to another one when no frame of the window reads it, but
    /// a popup draws after its frame, and nobody waits for it.
    fn is_popup_drawing(renderer: *const Renderer) bool {
        for (&renderer.popup_frames) |*frame| {
            if (frame.command == null) continue;
            if (send(usize, frame.command, "status", .{}) < status_completed) return true;
        }
        return false;
    }

    /// Straight into the atlas. The first copy that the graphics card makes costs an app 64 MB,
    /// which the driver reserves for it.
    fn write_uploads(
        renderer: *const Renderer,
        frame: *const FrameResources,
        uploads: []const Upload,
    ) void {
        for (uploads) |upload| {
            const entry = upload.entry;
            assert(!entry.is_empty());
            const row_bytes: usize = entry.width * upload.kind.bytes_per_texel();
            const pixels = frame.staging.bytes[upload.start..][0 .. row_bytes * entry.height];
            const name = "replaceRegion:mipmapLevel:withBytes:bytesPerRow:";
            send(void, renderer.textures.get(upload.kind), name, .{
                @as(Region, .{
                    .origin = .{ .x = entry.x, .y = entry.y, .z = 0 },
                    .size = .{ .width = entry.width, .height = entry.height, .depth = 1 },
                }),
                @as(usize, 0),
                @as(*const anyopaque, pixels.ptr),
                row_bytes,
            });
        }
    }

    /// Metal itself makes what is drawn later wait for these copies, and these wait for what was
    /// drawn before.
    fn record_uploads(
        renderer: *const Renderer,
        command: Id,
        frame: *const FrameResources,
        uploads: []const Upload,
    ) void {
        const encoder = send(Id, command, "blitCommandEncoder", .{});
        for (uploads) |upload| {
            const entry = upload.entry;
            assert(!entry.is_empty());
            copy_to_texture(encoder, .{
                .buffer = frame.staging.handle,
                .start = upload.start,
                .row_bytes = entry.width * upload.kind.bytes_per_texel(),
                .size = .{ .width = entry.width, .height = entry.height },
                .texture = renderer.textures.get(upload.kind),
                .corner = .{ entry.x, entry.y },
            });
        }
        send(void, encoder, "endEncoding", .{});
    }

    fn record_shapes(
        renderer: *const Renderer,
        command: Id,
        frame: *FrameResources,
        target: Target,
        content: Content,
    ) void {
        const pass = send(Id, objc.class("MTLRenderPassDescriptor"), "renderPassDescriptor", .{});
        const attachment = first_attachment(pass);
        send(void, attachment, "setTexture:", .{target.texture});
        const load = if (target.area == null) load_clear else load_keep;
        send(void, attachment, "setLoadAction:", .{load});
        send(void, attachment, "setStoreAction:", .{store_keep});
        send(void, attachment, "setClearColor:", .{multiplied(content.background)});
        const encoder = send(Id, command, "renderCommandEncoderWithDescriptor:", .{pass});
        defer send(void, encoder, "endEncoding", .{});
        if (content.primitives.len == 0 and target.area == null) return;
        const has_videos = !content.videos_named.eql(.empty);
        const pipeline = if (has_videos) renderer.pipeline_with_videos else renderer.pipeline;
        send(void, encoder, "setRenderPipelineState:", .{pipeline});
        // What the shader calls `Viewport`.
        const viewport: [4]f32 = .{
            @floatFromInt(target.size.width),
            @floatFromInt(target.size.height),
            target.offset[0],
            target.offset[1],
        };
        send(void, encoder, "setVertexBytes:length:atIndex:", .{
            @as(*const anyopaque, &viewport), @as(usize, @sizeOf([4]f32)), @as(usize, 0),
        });
        send(void, encoder, "setVertexBuffer:offset:atIndex:", .{
            frame.instances.handle, @as(usize, 0), @as(usize, 1),
        });
        for (renderer.textures.values, 0..) |texture, index| {
            send(void, encoder, "setFragmentTexture:atIndex:", .{ texture, index });
        }
        if (has_videos) renderer.give_videos(encoder, frame, &content);
        if (target.area) |area| record_background(encoder, frame, area, content);
        if (content.primitives.len == 0) return;
        send(void, encoder, "drawPrimitives:vertexStart:vertexCount:instanceCount:", .{
            triangle_strip, @as(usize, 0), @as(usize, 4), content.primitives.len,
        });
    }

    /// The shader may look at everything, so where there is no video it finds the pictures.
    fn give_videos(
        renderer: *const Renderer,
        encoder: Id,
        frame: *FrameResources,
        content: *const Content,
    ) void {
        const pictures = renderer.textures.get(.picture);
        var left_out: VideoSet = .empty;
        for (0..videos_max) |index| for (0..2) |plane| {
            const is_named = content.videos_named.isSet(index);
            const own = if (content.videos != null and is_named) own: {
                const textures = &renderer.videos.?;
                break :own textures.texture_of(content.videos.?, index, plane, &frame.held) catch {
                    left_out.set(index);
                    break :own null;
                };
            } else null;
            send(void, encoder, "setFragmentTexture:atIndex:", .{
                own orelse pictures,
                renderer.textures.values.len + plane * videos_max + index,
            });
        };
        if (left_out.eql(.empty)) return;
        // The next frame tries again.
        const sent: [*]scene.Primitive = @ptrCast(@alignCast(frame.instances.bytes.ptr));
        leave_out(content.primitives, sent, left_out);
    }

    /// The pass keeps what the image has, so what is behind is painted as one more shape.
    fn record_background(
        encoder: Id,
        frame: *const FrameResources,
        area: Area,
        content: Content,
    ) void {
        assert(content.background.alpha == 255);
        const cut: [4]usize = .{ area.x, area.y, area.width, area.height };
        const Cut = extern struct { all: [4]usize };
        send(void, encoder, "setScissorRect:", .{@as(Cut, .{ .all = cut })});
        const start = frame.instances.bytes.len - @sizeOf(scene.Primitive);
        const behind: *scene.Primitive = @ptrCast(@alignCast(frame.instances.bytes[start..].ptr));
        behind.* = .{
            // Its soft edge is out of what is cut.
            .bounds = .{
                @as(f32, @floatFromInt(area.x)) - 2,
                @as(f32, @floatFromInt(area.y)) - 2,
                @floatFromInt(area.width + 4),
                @floatFromInt(area.height + 4),
            },
            .clip = .everywhere,
            .parameters = @splat(0),
            .color = content.background,
            .border_color = .transparent,
            .kind = .rectangle,
        };
        const offset = "setVertexBufferOffset:atIndex:";
        send(void, encoder, offset, .{ @as(usize, start), @as(usize, 1) });
        send(void, encoder, "drawPrimitives:vertexStart:vertexCount:instanceCount:", .{
            triangle_strip, @as(usize, 0), @as(usize, 4), @as(usize, 1),
        });
        send(void, encoder, offset, .{ @as(usize, 0), @as(usize, 1) });
    }

    /// Until the graphics card has the last frame of a slot in its order, which is long before it
    /// is drawn. Another program that uses its image waits by itself from then on.
    pub fn wait_in_order(renderer: *const Renderer, slot: u32) void {
        send(void, renderer.frames[slot].command, "waitUntilScheduled", .{});
    }

    /// Whether the last frame of a slot left the graphics card. Asked once for each frame.
    pub fn is_finished(renderer: *Renderer, slot: u32) error{DeviceLost}!bool {
        const frame = &renderer.frames[slot];
        assert(frame.command != null);
        const status = send(usize, frame.command, "status", .{});
        if (status == status_error) return error.DeviceLost;
        if (status != status_completed) return false;
        renderer.end(frame);
        return true;
    }

    /// Blocks. Only for drawing offscreen; a window asks `is_finished`.
    pub fn wait(renderer: *Renderer, slot: u32) error{DeviceLost}!void {
        try renderer.wait_frame(&renderer.frames[slot]);
    }

    fn wait_frame(renderer: *Renderer, frame: *FrameResources) error{DeviceLost}!void {
        assert(frame.command != null);
        send(void, frame.command, "waitUntilCompleted", .{});
        if (send(usize, frame.command, "status", .{}) == status_error) return error.DeviceLost;
        renderer.end(frame);
    }

    fn end(renderer: *Renderer, frame: *FrameResources) void {
        const start = send(f64, frame.command, "GPUStartTime", .{});
        const stop = send(f64, frame.command, "GPUEndTime", .{});
        frame.duration_ns = @intFromFloat(@max(0, stop - start) * std.time.ns_per_s);
        objc.release(frame.command);
        frame.command = null;
        release_held(&frame.held);
        if (renderer.videos) |*videos| videos.forget_unused();
    }

    /// How long the graphics card took for the last frame of a slot that finished.
    pub fn duration_ns(renderer: *const Renderer, slot: u32) !?u64 {
        return renderer.frames[slot].duration_ns;
    }
};

/// What a popup shows of the videos, which its window brought.
pub const NamedVideos = struct { all: ?*const Videos, named: VideoSet };

const Copy = struct {
    buffer: Id,
    start: u32,
    row_bytes: u32,
    size: Size,
    texture: Id,
    corner: [2]u32 = .{ 0, 0 },
};

/// With an encoder that is open.
pub fn copy_to_texture(encoder: Id, copy: Copy) void {
    const row_bytes: usize = copy.row_bytes;
    send(void, encoder, "copyFromBuffer:sourceOffset:sourceBytesPerRow:" ++
        "sourceBytesPerImage:sourceSize:toTexture:destinationSlice:" ++
        "destinationLevel:destinationOrigin:", .{
        copy.buffer,
        @as(usize, copy.start),
        row_bytes,
        row_bytes * copy.size.height,
        @as(Extent, .{ .width = copy.size.width, .height = copy.size.height, .depth = 1 }),
        copy.texture,
        @as(usize, 0),
        @as(usize, 0),
        @as(Origin, .{ .x = copy.corner[0], .y = copy.corner[1], .z = 0 }),
    });
}

fn first_attachment(descriptor: Id) Id {
    const all = send(Id, descriptor, "colorAttachments", .{});
    return send(Id, all, "objectAtIndexedSubscript:", .{@as(usize, 0)});
}

fn multiplied(color: scene.Color) ClearColor {
    const alpha = @as(f64, @floatFromInt(color.alpha)) / 255;
    return .{
        .red = @as(f64, @floatFromInt(color.red)) / 255 * alpha,
        .green = @as(f64, @floatFromInt(color.green)) / 255 * alpha,
        .blue = @as(f64, @floatFromInt(color.blue)) / 255 * alpha,
        .alpha = alpha,
    };
}

fn copy_target(command: Id, target: Target, buffer: Id) void {
    const encoder = send(Id, command, "blitCommandEncoder", .{});
    const row_bytes = @as(usize, target.size.width) * 4;
    send(void, encoder, "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:" ++
        "toBuffer:destinationOffset:destinationBytesPerRow:destinationBytesPerImage:", .{
        target.texture,
        @as(usize, 0),
        @as(usize, 0),
        @as(Origin, .{ .x = 0, .y = 0, .z = 0 }),
        @as(Extent, .{ .width = target.size.width, .height = target.size.height, .depth = 1 }),
        buffer,
        @as(usize, 0),
        row_bytes,
        row_bytes * target.size.height,
    });
    send(void, encoder, "endEncoding", .{});
}

/// What the graphics card draws to and somebody copies later.
pub fn create_picture(device: *const Device, size: Size, format: Format) Device.Error!Id {
    const pool: objc.Pool = .start();
    defer pool.end();
    return create_texture(device, size, format, usage_target);
}

pub fn create_texture(
    device: *const Device,
    size: Size,
    format: Format,
    usage: usize,
) Device.Error!Id {
    return create_stored(device, size, format, usage, storage_private);
}

fn texels_of(kind: Kind) Format {
    return switch (kind) {
        .letter => .r8,
        .picture => .rgba8,
    };
}

/// One that the processor writes.
fn create_atlas(device: *const Device, size: Size, format: Format) Device.Error!Id {
    const storage = if (device.has_one_memory()) storage_shared else storage_managed;
    return create_stored(device, size, format, usage_read, storage);
}

fn create_stored(
    device: *const Device,
    size: Size,
    format: Format,
    usage: usize,
    storage: usize,
) Device.Error!Id {
    assert(!size.is_empty());
    const descriptor = send(
        Id,
        objc.class("MTLTextureDescriptor"),
        "texture2DDescriptorWithPixelFormat:width:height:mipmapped:",
        .{
            @as(usize, @backingInt(format)),
            @as(usize, size.width),
            @as(usize, size.height),
            objc.bool_of(false),
        },
    );
    send(void, descriptor, "setUsage:", .{usage});
    send(void, descriptor, "setStorageMode:", .{storage});
    return send(Id, device.handle, "newTextureWithDescriptor:", .{descriptor}) orelse
        error.OutOfDeviceMemory;
}

pub fn create_pipeline(
    device: *const Device,
    format: Format,
    comptime painter: [:0]const u8,
) Device.Error!Id {
    const vertex = function_of(device, "primitive_vertex");
    defer objc.release(vertex);
    const fragment = function_of(device, painter);
    defer objc.release(fragment);
    const descriptor = objc.new("MTLRenderPipelineDescriptor");
    defer objc.release(descriptor);
    send(void, descriptor, "setVertexFunction:", .{vertex});
    send(void, descriptor, "setFragmentFunction:", .{fragment});
    const attachment = first_attachment(descriptor);
    send(void, attachment, "setPixelFormat:", .{@as(usize, @backingInt(format))});
    // The colors arrive multiplied by their alpha.
    send(void, attachment, "setBlendingEnabled:", .{objc.bool_of(true)});
    send(void, attachment, "setSourceRGBBlendFactor:", .{blend_one});
    send(void, attachment, "setSourceAlphaBlendFactor:", .{blend_one});
    send(void, attachment, "setDestinationRGBBlendFactor:", .{blend_one_minus_source_alpha});
    send(void, attachment, "setDestinationAlphaBlendFactor:", .{blend_one_minus_source_alpha});
    var failure: Id = null;
    const pipeline = send(
        Id,
        device.handle,
        "newRenderPipelineStateWithDescriptor:error:",
        .{ descriptor, @as(*Id, &failure) },
    );
    if (pipeline != null) return pipeline;
    const reason = send(Id, failure, "localizedDescription", .{});
    stdx.log.err("Metal refuses the pipeline: {s}", .{objc.bytes_of(reason)});
    return error.ShaderRefused;
}

fn function_of(device: *const Device, comptime name: [:0]const u8) Id {
    const function = send(Id, device.library, "newFunctionWithName:", .{objc.string(name)});
    // The source is ours, and it has them all.
    assert(function != null);
    return function;
}

pub fn now_ns() u64 {
    var time: std.c.timespec = undefined;
    assert(std.c.clock_gettime(.MONOTONIC, &time) == 0);
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}
