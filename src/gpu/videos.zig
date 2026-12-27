//! What the videos of an app show now (ADR 0130). Each window copies from here to its own textures
//! when it paints one that changed, so a window that shows none has nothing of them.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const VideoFrame = stdx.VideoFrame;
const VideoIndex = stdx.VideoIndex;
const VideoRoom = stdx.VideoRoom;
const mac = @import("metal/video_buffer.zig");
const videos_max = stdx.videos_max;
const assert = stdx.assert;

/// Which of them. The number of one is not a set of them, and does not compile in its place.
pub const VideoSet = std.StaticBitSet(videos_max);

/// The set with only this one.
pub fn bit(video: VideoIndex) VideoSet {
    var only: VideoSet = .empty;
    only.set(video);
    return only;
}

/// The one that a shape shows.
pub fn shown_in(primitive: *const scene.Primitive) VideoIndex {
    assert(primitive.kind == .video);
    const code: u32 = @intFromFloat(primitive.parameters[1]);
    return @intCast(code % scene.Video.count_max);
}

/// Makes the boxes of these videos clear, in what goes to the graphics card. It cannot read them,
/// which is not a reason to end the app. What was `sent` is only written: it may be memory of the
/// card, which the computer reads very slowly.
pub fn leave_out(
    primitives: []const scene.Primitive,
    sent: [*]scene.Primitive,
    videos: VideoSet,
) void {
    for (primitives, sent) |*primitive, *there| {
        if (primitive.kind != .video) continue;
        if (!videos.isSet(shown_in(primitive))) continue;
        var clear = primitive.*;
        clear.color.alpha = 0;
        // The shader reads it anyway, and then only a pixel that every image has.
        const sides: [2]u16 = .{ 1, 1 };
        clear.border_color = std.mem.bytesToValue(scene.Color, std.mem.asBytes(&sides));
        there.* = clear;
    }
}

/// How the shaders make a color from what a video has. They know these numbers.
pub const Texels = enum(u8) {
    rgba = 0,
    bgra = 1,
    // The matrix, and whether black is 0.
    bt601 = 2,
    bt601_full = 3,
    bt709 = 4,
    bt709_full = 5,
    bt2020 = 6,
    bt2020_full = 7,

    pub fn of(colors: VideoFrame.Colors) Texels {
        const matrix: u8 = @backingInt(colors.matrix);
        return @fromBackingInt(2 + 2 * matrix + @intFromBool(colors.is_full_range));
    }

    pub fn planes_count(texels: Texels) u32 {
        return switch (texels) {
            .rgba, .bgra => 1,
            else => 2,
        };
    }
};

pub const Videos = struct {
    rooms: Rooms,
    all: [videos_max]Video = @splat(.{}),
    /// Of the graphics card of a Mac.
    row_steps: mac.RowSteps = .{},

    pub const Rooms = [videos_max]?VideoRoom;

    pub const Video = struct {
        bytes: []u8 = &.{},
        /// Of the frame that is shown now. Zero when there is none.
        width: u32 = 0,
        height: u32 = 0,
        texels: Texels = .rgba,
        /// Never the same for two frames, and zero before the first one.
        version: u32 = 0,
        /// A `CVPixelBuffer`, which has the pixels instead of `bytes`.
        buffer: stdx.objc.Id = null,

        pub fn is_live(video: *const Video) bool {
            return video.width > 0;
        }
    };

    pub fn init(allocator: std.mem.Allocator, rooms: Rooms) std.mem.Allocator.Error!Videos {
        var videos: Videos = .{ .rooms = rooms };
        errdefer videos.deinit(allocator);
        for (&videos.all, rooms) |*video, maybe| if (maybe) |room| {
            assert(room.is_right());
            video.bytes = try stdx.reserve(allocator, u8, room.bytes_max());
        };
        return videos;
    }

    pub fn deinit(videos: *Videos, allocator: std.mem.Allocator) void {
        for (&videos.all) |*video| {
            mac.release(video.buffer);
            stdx.release(allocator, video.bytes);
        }
        videos.* = undefined;
    }

    /// Whether a picture of a screen of this size may be shown. A Mac keeps it where it is.
    pub fn fits_screen(videos: *const Videos, index: VideoIndex, width: u32, height: u32) bool {
        if (@import("builtin").os.tag == .macos) return true;
        const room = videos.rooms[index] orelse return false;
        return room.kind == .pixels and width <= room.width_max and height <= room.height_max;
    }

    /// The ones whose frame of now is larger than this. A graphics card has no image for them.
    pub fn larger_than(videos: *const Videos, side_max: u32) VideoSet {
        var result: VideoSet = .empty;
        for (&videos.all, 0..) |*video, index| {
            if (@max(video.width, video.height) > side_max) result.set(index);
        }
        return result;
    }

    /// Null shows nothing. After an error the last frame stays.
    pub fn show(
        videos: *Videos,
        index: VideoIndex,
        maybe: ?VideoFrame,
    ) VideoFrame.Error!void {
        const video = &videos.all[index];
        var next: Video = .{ .bytes = video.bytes, .version = video.version +% 1 };
        // Zero is for the ones that never had a frame.
        if (next.version == 0) next.version = 1;
        if (maybe) |frame| switch (frame.what) {
            .mac_buffer => |buffer| try mac.keep(&next, buffer, &videos.row_steps),
            else => {
                _ = try frame.copy(videos.rooms[index], video.bytes);
                next.width = frame.width;
                next.height = frame.height;
                next.texels = switch (frame.what) {
                    .rgba => .rgba,
                    .bgra => .bgra,
                    else => .of(frame.colors),
                };
            },
        };
        mac.release(video.buffer);
        video.* = next;
    }
};

test "videos: one with a frame that is too large for an image is left out, and no other one" {
    const allocator = std.testing.allocator;
    const room: VideoRoom = .{ .width_max = 8, .height_max = 8, .kind = .pixels };
    var videos: Videos = try .init(allocator, .{ room, null, room, room });
    defer videos.deinit(allocator);
    const bytes: [8 * 8 * 4]u8 = @splat(7);
    const plane: VideoFrame.Plane = .{ .bytes = &bytes, .row_bytes = 8 * 4 };
    // All the rooms are larger than the limit, and only what is shown counts.
    const limit = 4;
    const sizes = [_][2]u32{ .{ 4, 4 }, .{ 0, 0 }, .{ 2, 5 }, .{ 5, 2 } };
    for (sizes, 0..) |size, index| if (size[0] > 0) try videos.show(@intCast(index), .{
        .width = size[0],
        .height = size[1],
        .what = .{ .rgba = plane },
    });
    const too_large = videos.larger_than(limit);
    try std.testing.expectEqual(bit(2).unionWith(bit(3)), too_large);
    var content: scene.Scene = try .init(allocator, 4);
    defer content.deinit(allocator);
    const box: scene.Rect = .{ .x = 0, .y = 0, .width = 9, .height = 9 };
    try content.add_rectangle(.{ .bounds = box, .color = .{ .red = 1, .green = 2, .blue = 3 } });
    // The number of a kind of texels is beside the one of the video.
    for ([_]u8{ 0, 2, 3 }) |index| try content.add_video_in(.{
        .bounds = box,
        .index = index,
        .texels = @backingInt(Texels.bgra),
        .size = sizes[index],
        .is_wide = index == 3,
    }, .everywhere);
    // Nobody reads what was sent, so it may say anything here.
    var other = content.items()[0];
    other.color.alpha = 9;
    var sent: [4]scene.Primitive = @splat(other);
    leave_out(content.items(), &sent, too_large);
    for (sent[0..2]) |primitive| try std.testing.expectEqual(other, primitive);
    for (sent[2..], content.items()[2..]) |primitive, asked| {
        try std.testing.expectEqual(0, primitive.color.alpha);
        try std.testing.expectEqual(.video, primitive.kind);
        try std.testing.expectEqual(asked.parameters, primitive.parameters);
    }
    try videos.show(2, null);
    try std.testing.expectEqual(bit(3), videos.larger_than(limit));
}

test "videos: a frame stays until another one comes, also when a wrong one was refused" {
    const allocator = std.testing.allocator;
    var rooms: Videos.Rooms = @splat(null);
    rooms[1] = .{ .width_max = 2, .height_max = 1, .kind = .pixels };
    var videos: Videos = try .init(allocator, rooms);
    defer videos.deinit(allocator);
    const video = &videos.all[1];
    try std.testing.expect(!video.is_live());
    const plane: VideoFrame.Plane = .{ .bytes = &.{ 1, 2, 3, 4 }, .row_bytes = 4 };
    const frame: VideoFrame = .{ .width = 1, .height = 1, .what = .{ .bgra = plane } };
    try videos.show(1, frame);
    try std.testing.expectEqual(1, video.version);
    try std.testing.expectEqual(Texels.bgra, video.texels);
    try std.testing.expectEqualSlices(u8, plane.bytes, video.bytes[0..4]);

    var wrong = frame;
    wrong.width = 3;
    try std.testing.expectError(error.NoRoomForVideo, videos.show(1, wrong));
    try std.testing.expectError(error.NoRoomForVideo, videos.show(0, frame));
    try std.testing.expect(video.is_live());
    try std.testing.expectEqual(1, video.version);
    try videos.show(1, null);
    try std.testing.expect(!video.is_live());
    try std.testing.expectEqual(2, video.version);
}

test "videos: each kind of colors has the number that the shaders know" {
    const expect_equal = std.testing.expectEqual;
    try expect_equal(Texels.bt601, Texels.of(.{ .matrix = .bt601 }));
    try expect_equal(Texels.bt709, Texels.of(.{}));
    const last: VideoFrame.Colors = .{ .matrix = .bt2020, .is_full_range = true };
    try expect_equal(Texels.bt2020_full, Texels.of(last));
}
