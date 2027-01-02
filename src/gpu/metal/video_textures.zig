//! What a window of a Mac has of the videos of the app, from the first one that it shows (ADR
//! 0130). A frame that the system decoded is read where it is, and the others are copied.

const std = @import("std");
const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const Format = @import("renderer.zig").Format;
const Id = objc.Id;
const VideoSet = @import("../videos.zig").VideoSet;
const Videos = @import("../videos.zig").Videos;
const copy_to_texture = @import("renderer.zig").copy_to_texture;
const create_texture = @import("renderer.zig").create_texture;
const frames_in_flight = @import("../frame_schedule.zig").frames_in_flight;
const kind_of = @import("video_buffer.zig").kind_of;
const objc = stdx.objc;
const send = objc.send;
const usage_read = @import("renderer.zig").usage_read;
const videos_max = stdx.videos_max;
const assert = stdx.assert;

extern fn CVMetalTextureCacheCreate(Id, Id, Id, Id, *Id) callconv(.c) i32;
extern fn CVMetalTextureCacheCreateTextureFromImage(
    allocator: Id,
    cache: Id,
    image: Id,
    attributes: Id,
    format: usize,
    width: usize,
    height: usize,
    plane: usize,
    made: *Id,
) callconv(.c) i32;
extern fn CVMetalTextureGetTexture(texture: Id) callconv(.c) Id;
extern fn CVMetalTextureCacheFlush(cache: Id, options: u64) callconv(.c) void;
extern const kCVMetalTextureCacheMaximumTextureAgeKey: Id;

/// What the frame of a slot reads and that has to live until it ends.
pub const Held = [videos_max][2]Id;
pub const none_held: Held = @splat(@splat(null));

pub fn release_held(held: *Held) void {
    for (held) |*planes| for (planes) |*plane| {
        objc.release(plane.*);
        plane.* = null;
    };
}

/// What it grows by, at least.
const staging_step = 1 << 20;

pub const VideoTextures = struct {
    planes: [videos_max][2]Id = none_held,
    /// For each slot, as large as the most that it had to copy at once, and not as the rooms: the
    /// driver keeps all of it in memory, and most videos are smaller than what they may become.
    staging: [frames_in_flight]Buffer = @splat(.{}),
    /// What is in the textures, as `Video.version`.
    versions: [videos_max]u32 = @splat(0),
    cache: Id = null,

    pub fn init(device: *const Device, rooms: *const Videos.Rooms) Device.Error!VideoTextures {
        var textures: VideoTextures = .{};
        errdefer textures.deinit();
        textures.cache = try create_cache(device);
        for (rooms, &textures.planes) |maybe, *planes| {
            const room = maybe orelse continue;
            const width = room.width_max;
            const height = room.height_max;
            const first: Format = if (room.kind == .pixels) .rgba8 else .r8;
            planes[0] = try create_texture(
                device,
                .{ .width = width, .height = height },
                first,
                usage_read,
            );
            if (room.kind == .planes) planes[1] = try create_texture(
                device,
                .{ .width = stdx.half_of_video(width), .height = stdx.half_of_video(height) },
                .rg8,
                usage_read,
            );
        }
        return textures;
    }

    /// It would keep each buffer that it saw for a second, which is 700 MB of a film of 4K, and the
    /// last ones for ever. Here none is too old by itself, and `forget_unused` says when.
    fn create_cache(device: *const Device) Device.Error!Id {
        const pool: objc.Pool = .start();
        defer pool.end();
        const never = send(Id, objc.class("NSNumber"), "numberWithInt:", .{@as(c_int, 0)});
        const wishes = send(Id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{
            never, kCVMetalTextureCacheMaximumTextureAgeKey,
        });
        var cache: Id = null;
        const made = CVMetalTextureCacheCreate(null, wishes, device.handle, null, &cache);
        return if (made == 0) cache else error.OutOfDeviceMemory;
    }

    /// After each frame that ended, and what it held was let go of.
    pub fn forget_unused(textures: *const VideoTextures) void {
        CVMetalTextureCacheFlush(textures.cache, 0);
    }

    pub fn deinit(textures: *VideoTextures) void {
        release_held(&textures.planes);
        for (&textures.staging) |*buffer| buffer.deinit();
        objc.release(textures.cache);
        textures.* = undefined;
    }

    fn needs_copy(
        textures: *const VideoTextures,
        video: *const Videos.Video,
        named: VideoSet,
        index: usize,
    ) bool {
        if (!named.isSet(index) or !video.is_live()) return false;
        return video.buffer == null and video.version != textures.versions[index];
    }

    /// How many bytes `record_copies` would write for this frame, or zero when none are copied.
    pub fn copy_bytes_needed(
        textures: *const VideoTextures,
        videos: *const Videos,
        named: VideoSet,
    ) u32 {
        var size: u32 = 0;
        for (&videos.all, 0..) |*video, index| {
            if (textures.needs_copy(video, named, index)) size += staged_size(videos, video, index);
        }
        return size;
    }

    /// Before `record_copies` for the same slot, which must be free: nobody reads what it had.
    pub fn make_room(
        textures: *VideoTextures,
        device: *const Device,
        slot: u32,
        videos: *const Videos,
        named: VideoSet,
    ) Device.Error!void {
        const size = textures.copy_bytes_needed(videos, named);
        const buffer = &textures.staging[slot];
        if (size <= buffer.bytes.len) return;
        // In steps, so that one that grows with its window does not ask for memory each time.
        const whole = std.mem.alignForward(u32, size, staging_step);
        const larger = try device.create_buffer(whole);
        buffer.deinit();
        buffer.* = larger;
    }

    /// Metal makes what is drawn later wait for these copies, and them for what was drawn before.
    pub fn record_copies(
        textures: *VideoTextures,
        command: Id,
        slot: u32,
        videos: *const Videos,
        named: VideoSet,
    ) void {
        textures.record_copies_with(command, &textures.staging[slot], videos, named);
    }

    /// Copies into the textures using `staging`, which has room for `copy_bytes_needed`.
    pub fn record_copies_with(
        textures: *VideoTextures,
        command: Id,
        staging: *const Buffer,
        videos: *const Videos,
        named: VideoSet,
    ) void {
        var encoder: Id = null;
        var start: u32 = 0;
        for (&videos.all, &textures.versions, 0..) |*video, *version, index| {
            if (!textures.needs_copy(video, named, index)) continue;
            version.* = video.version;
            if (encoder == null) encoder = send(Id, command, "blitCommandEncoder", .{});
            const kind = videos.rooms[index].?.kind;
            const width = video.width;
            const height = video.height;
            const size = stdx.VideoRoom.bytes_of(kind, width, height);
            @memcpy(staging.bytes[start..][0..size], video.bytes[0..size]);
            const planes = &textures.planes[index];
            copy_to_texture(encoder, .{
                .buffer = staging.handle,
                .start = start,
                .row_bytes = if (kind == .pixels) width * 4 else width,
                .size = .{ .width = width, .height = height },
                .texture = planes[0],
            });
            if (kind == .planes) copy_to_texture(encoder, .{
                .buffer = staging.handle,
                .start = start + stdx.VideoRoom.colors_start(width, height),
                .row_bytes = stdx.half_of_video(width) * 2,
                .size = .{
                    .width = stdx.half_of_video(width),
                    .height = stdx.half_of_video(height),
                },
                .texture = planes[1],
            });
            start += staged_size(videos, video, index);
        }
        if (encoder != null) send(void, encoder, "endEncoding", .{});
    }

    /// Of one plane of a video for the shader, or null when it has none.
    pub fn texture_of(
        textures: *const VideoTextures,
        videos: *const Videos,
        index: usize,
        plane: usize,
        held: *Held,
    ) Device.Error!Id {
        const video = &videos.all[index];
        if (video.buffer == null) return textures.planes[index][plane];
        if (plane >= video.texels.planes_count()) return null;
        const place = &held[index][plane];
        assert(place.* == null);
        // Nobody kept one of another kind.
        const format = kind_of(video.buffer).formats().?[plane];
        const made = CVMetalTextureCacheCreateTextureFromImage(
            null,
            textures.cache,
            video.buffer,
            null,
            @backingInt(format),
            if (plane == 0) video.width else stdx.half_of_video(video.width),
            if (plane == 0) video.height else stdx.half_of_video(video.height),
            plane,
            place,
        );
        if (made != 0) return error.OutOfDeviceMemory;
        return CVMetalTextureGetTexture(place.*);
    }
};

/// Where the next one starts after it: a copy starts at a whole texel.
fn staged_size(videos: *const Videos, video: *const Videos.Video, index: usize) u32 {
    const kind = videos.rooms[index].?.kind;
    return std.mem.alignForward(u32, stdx.VideoRoom.bytes_of(kind, video.width, video.height), 4);
}
