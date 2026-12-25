//! Videos that change while the last frame may still be read, each one at its own pace. Each frame
//! is of a single gray, so the right picture is known without a reference.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");

const frames_count = 200;
const side = 16;
const size: gpu.Size = .{ .width = 3 * side, .height = side };
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
/// How many frames each one stays, and the third one never has any.
const paces = [_]u32{ 1, 3 };

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    // Every Mac has larger images than the largest room.
    if (gpu.has_vulkan) try check_small_images(arena, device);
    var videos: gpu.Videos = try .init(arena, .{
        .{ .width_max = side, .height_max = side, .kind = .pixels },
        null,
        .{ .width_max = side, .height_max = side, .kind = .planes },
        .{ .width_max = side, .height_max = side, .kind = .planes },
    });
    defer videos.deinit(arena);
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = 4,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(arena);
    // The graphics card has to be done before closing, also after a failure.
    defer if (gpu.has_vulkan) device.handle.deviceWaitIdle() catch {};
    var content: scene.Scene = try .init(arena, 4);
    var slots: [gpu.frames_in_flight]?u32 = @splat(null);
    for (0..frames_count + gpu.frames_in_flight) |turn| {
        const before = &slots[turn % slots.len];
        if (before.*) |frame| {
            try check_pixels(try offscreen.wait(@intCast(turn % slots.len)), frame);
        }
        before.* = null;
        if (turn >= frames_count) continue;
        const number: u32 = @intCast(turn);
        try bring(&videos, number);
        const slot = offscreen.start();
        content.clear();
        // The first ones have no video at all, so it comes when others are on their way.
        if (turn > 5) {
            offscreen.glyphs.videos = &videos;
            offscreen.glyphs.videos_named = gpu.video_bit(0).unionWith(gpu.video_bit(2));
            try draw(&content, &videos, 0, 0);
            try draw(&content, &videos, 2, 1);
        }
        try offscreen.glyphs.check_drawn(content.items());
        try offscreen.submit(slot, black, content.items());
        before.* = number;
    }
}

/// With a graphics card whose largest image is smaller than the room of a video.
fn check_small_images(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    const limit = 2 * side;
    var small = device.*;
    small.side_max = limit;
    const wide = limit + side;
    var videos: gpu.Videos = try .init(arena, .{
        .{ .width_max = wide, .height_max = side, .kind = .pixels }, null, null, null,
    });
    defer videos.deinit(arena);
    var offscreen: gpu.Offscreen = try .init(arena, &small, .{
        .size = size,
        .primitives_max = 1,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(arena);
    // The graphics card has to be done before closing, also after a failure.
    defer small.handle.deviceWaitIdle() catch {};
    var content: scene.Scene = try .init(arena, 1);
    const bytes = try arena.alloc(u8, wide * side * 4);
    @memset(bytes, 200);
    // One that is too large ends nothing, and the ones after it are seen.
    for ([_]u32{ wide, limit, wide, side }) |width| {
        try videos.show(0, .{ .width = width, .height = side, .what = .{
            .rgba = .{ .bytes = bytes, .row_bytes = wide * 4 },
        } });
        const slot = offscreen.start();
        offscreen.glyphs.videos = &videos;
        offscreen.glyphs.videos_named = gpu.video_bit(0);
        content.clear();
        try draw(&content, &videos, 0, 0);
        try offscreen.submit(slot, black, content.items());
        const seen = try offscreen.wait(slot);
        const shade: u8 = if (width > limit) 0 else 200;
        if (seen[0] != shade) return error.WrongVideoDrawn;
    }
}

fn bring(videos: *gpu.Videos, turn: u32) !void {
    if (turn % paces[0] == 0) {
        const pixels: [side * side * 4]u8 = @splat(shade_of(turn));
        try videos.show(0, .{ .width = side, .height = side, .what = .{
            .rgba = .{ .bytes = &pixels, .row_bytes = side * 4 },
        } });
    }
    if (turn % paces[1] != 0) return;
    const light: [side * side]u8 = @splat(shade_of(turn));
    // Neither red nor blue.
    const colors: [side * side / 2]u8 = @splat(128);
    try videos.show(2, .{
        .width = side,
        .height = side,
        .what = .{ .nv12 = .{
            .light = .{ .bytes = &light, .row_bytes = side },
            .color = .{ .bytes = &colors, .row_bytes = side },
        } },
        .colors = .{ .is_full_range = true },
    });
}

/// Far enough from its neighbours in time to tell them apart.
fn shade_of(turn: u32) u8 {
    return @intCast(20 + turn * 37 % 230);
}

fn draw(
    content: *scene.Scene,
    videos: *const gpu.Videos,
    index: stdx.VideoIndex,
    column: u32,
) !void {
    const video = &videos.all[index];
    try content.add_video_in(.{
        .bounds = .{ .x = @floatFromInt(column * side), .y = 0, .width = side, .height = side },
        .index = index,
        .texels = @backingInt(video.texels),
        .size = .{ video.width, video.height },
    }, .everywhere);
}

fn check_pixels(pixels: []const u8, turn: u32) !void {
    for (0..size.width * size.height) |index| {
        const column = index % size.width / side;
        const shade = if (turn <= 5 or column == paces.len)
            0
        else
            shade_of(turn - turn % paces[column]);
        for (pixels[index * 4 ..][0..3]) |channel| {
            if (@max(channel, shade) - @min(channel, shade) > 2) return error.WrongVideoDrawn;
        }
    }
}
