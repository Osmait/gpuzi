//! What a window has of the videos of the app, from the first one that it shows (ADR 0130). All of
//! them are as large as their rooms, so a frame of another size needs nothing new. A graphics card
//! may have no image as large as a room. Then it has the largest one, and a frame that is larger
//! than that is not shown.

const std = @import("std");
const vk = @import("vulkan");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const written_memory = @import("device.zig").written_memory;
const Texture = @import("glyph_textures.zig").Texture;
const VideoSet = @import("videos.zig").VideoSet;
const Videos = @import("videos.zig").Videos;
const change = @import("glyph_textures.zig").change;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const copied_texture = @import("glyph_textures.zig").copied_texture;
const init_texture = @import("glyph_textures.zig").init_texture;
const videos_max = stdx.videos_max;
const assert = stdx.assert;

/// What it grows by, at least.
const staging_step = 1 << 20;

pub const VideoTextures = struct {
    planes: [videos_max][2]Texture = @splat(@splat(.{})),
    /// For each slot, as large as the most that it had to copy at once, and not as the rooms: the
    /// driver keeps all of it in memory, and most videos are smaller than what they may become.
    staging: [frames_in_flight]Buffer = @splat(.{}),
    /// What is in the textures, as `Video.version`.
    versions: [videos_max]u32 = @splat(0),
    /// The ones whose frame of now is too large for an image. `renderer.zig` leaves them out, also
    /// in the popups that are drawn after the window.
    left_out: VideoSet = .empty,
    /// Somebody was told of one of them.
    was_told: bool = false,
    /// Whether the GPU was told to prepare them, which is part of the first frame.
    is_ready: bool = false,
    set: vk.DescriptorSet = .null,

    /// Null when no video of the app has a room.
    pub fn init(device: *const Device, rooms: *const Videos.Rooms) !?VideoTextures {
        var textures: VideoTextures = .{};
        errdefer textures.deinit(device);
        var has_room = false;
        for (rooms, &textures.planes) |maybe, *planes| {
            const room = maybe orelse continue;
            has_room = true;
            const whole: vk.Extent3D = .{
                .width = @min(room.width_max, device.side_max),
                .height = @min(room.height_max, device.side_max),
                .depth = 1,
            };
            switch (room.kind) {
                .pixels => {
                    try init_texture(device, &planes[0], .r8g8b8a8_unorm, whole, copied_texture);
                },
                .planes => {
                    try init_texture(device, &planes[0], .r8_unorm, whole, copied_texture);
                    const halved = half(whole);
                    try init_texture(device, &planes[1], .r8g8_unorm, halved, copied_texture);
                },
            }
        }
        return if (has_room) textures else null;
    }

    /// The GPU must have finished. Its set ends with the pool of the others.
    pub fn deinit(textures: *VideoTextures, device: *const Device) void {
        for (&textures.planes) |*planes| for (planes) |*plane| plane.deinit(device);
        for (&textures.staging) |*buffer| buffer.deinit(device);
        textures.* = undefined;
    }

    /// Before the copies of a frame.
    pub fn choose(textures: *VideoTextures, videos: *const Videos, side_max: u32) void {
        textures.left_out = videos.larger_than(side_max);
        if (textures.left_out.eql(.empty) or textures.was_told) return;
        textures.was_told = true;
        const format = "a frame of a video is not shown, because this graphics card has no " ++
            "image of more than {d} pixels on a side";
        stdx.log.warn(format, .{side_max});
    }

    /// Whether one of these has something that is not in its texture.
    pub fn needs_copies(
        textures: *const VideoTextures,
        videos: *const Videos,
        named: VideoSet,
    ) bool {
        if (!textures.is_ready) return true;
        return !textures.new_ones(videos, named).eql(.empty);
    }

    fn new_ones(textures: *const VideoTextures, videos: *const Videos, named: VideoSet) VideoSet {
        var result: VideoSet = .empty;
        for (&videos.all, textures.versions, 0..) |*video, version, index| {
            if (!named.isSet(index) or !video.is_live()) continue;
            if (video.version != version) result.set(index);
        }
        return result.differenceWith(textures.left_out);
    }

    /// Before `record_copies` for the same slot, which must be free: nobody reads what it had.
    pub fn make_room(
        textures: *VideoTextures,
        device: *const Device,
        slot: u32,
        videos: *const Videos,
        named: VideoSet,
    ) !void {
        const new = textures.new_ones(videos, named);
        var size: u32 = 0;
        for (&videos.all, 0..) |*video, index| {
            if (new.isSet(index)) size += staged_size(videos, video, index);
        }
        const buffer = &textures.staging[slot];
        if (size <= buffer.bytes.len) return;
        // In steps, so that one that grows with its window does not ask for memory each time.
        const whole = std.mem.alignForward(u32, size, staging_step);
        buffer.deinit(device);
        buffer.* = try .init(device, whole, .{ .transfer_src = true }, &written_memory);
    }

    /// Before the render pass that shows them. The slot must be free.
    pub fn record_copies(
        textures: *VideoTextures,
        command: vk.CommandBufferProxy,
        slot: u32,
        videos: *const Videos,
        named: VideoSet,
    ) void {
        const new = textures.new_ones(videos, named);
        const buffer = &textures.staging[slot];
        var start: u32 = 0;
        for (&videos.all, &textures.planes, 0..) |*video, *planes, index| {
            const is_new = new.isSet(index);
            // The shader may look at all of them, so the first frame has to prepare all.
            if (textures.is_ready and !is_new) continue;
            for (planes, 0..) |*plane, number| {
                if (plane.image == .null) continue;
                prepare(command, plane.image, textures.is_ready);
                if (is_new and number < video.texels.planes_count()) {
                    const region = region_of(video, start, number == 1);
                    command.copyBufferToImage(
                        buffer.handle,
                        plane.image,
                        .transfer_dst_optimal,
                        &.{region},
                    );
                }
                finish(command, plane.image);
            }
            if (!is_new) continue;
            const kind = videos.rooms[index].?.kind;
            const size = stdx.VideoRoom.bytes_of(kind, video.width, video.height);
            @memcpy(buffer.bytes[start..][0..size], video.bytes[0..size]);
            start += staged_size(videos, video, index);
            textures.versions[index] = video.version;
        }
        textures.is_ready = true;
    }
};

/// Where the next one starts after it: a copy starts at a whole texel.
fn staged_size(videos: *const Videos, video: *const Videos.Video, index: usize) u32 {
    const kind = videos.rooms[index].?.kind;
    return std.mem.alignForward(u32, stdx.VideoRoom.bytes_of(kind, video.width, video.height), 4);
}

fn half(extent: vk.Extent3D) vk.Extent3D {
    return .{
        .width = stdx.half_of_video(extent.width),
        .height = stdx.half_of_video(extent.height),
        .depth = 1,
    };
}

fn region_of(video: *const Videos.Video, start: u32, is_color: bool) vk.BufferImageCopy {
    const whole: vk.Extent3D = .{ .width = video.width, .height = video.height, .depth = 1 };
    const colors = stdx.VideoRoom.colors_start(video.width, video.height);
    return .{
        .buffer_offset = if (is_color) start + colors else start,
        // The rows follow each other without gaps.
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = .{
            .aspect_mask = .{ .color = true },
            .mip_level = 0,
            .base_array_layer = 0,
            .layer_count = 1,
        },
        .image_offset = .{ .x = 0, .y = 0, .z = 0 },
        .image_extent = if (is_color) half(whole) else whole,
    };
}

/// An earlier frame may still read what is there, so this waits for it.
fn prepare(command: vk.CommandBufferProxy, image: vk.Image, is_ready: bool) void {
    change(command, image, .{
        .src_stage_mask = .{ .fragment_shader = true },
        .src_access_mask = .{},
        .dst_stage_mask = .{ .copy = true },
        .dst_access_mask = .{ .transfer_write = true },
        .old_layout = if (is_ready) .shader_read_only_optimal else .undefined,
        .new_layout = .transfer_dst_optimal,
    });
}

fn finish(command: vk.CommandBufferProxy, image: vk.Image) void {
    change(command, image, .{
        .src_stage_mask = .{ .copy = true },
        .src_access_mask = .{ .transfer_write = true },
        .dst_stage_mask = .{ .fragment_shader = true },
        .dst_access_mask = .{ .shader_sampled_read = true },
        .old_layout = .transfer_dst_optimal,
        .new_layout = .shader_read_only_optimal,
    });
}
