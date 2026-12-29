//! Frames with many more shapes than the ones before, and videos that get larger, while the last
//! frame may still be read. What holds them until the graphics card has them grows with them.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");

const side = 8;
const size: gpu.Size = .{ .width = 2 * side, .height = side };
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
/// The first ones have room from the start, and each time that there are more it is doubled. Both
/// slots have to grow, and one that is large goes on with few.
const counts = [_]u32{
    2, 3, 2_048, 2_049, 2_050, 5, 9_000, 1, 9_001, 9_002, 2, 16_000, 16_000, 7,
};
const count_max = 16_000;
/// More than one step of what holds them, and less.
const video_sides: [counts.len]u32 = .{
    4, 600, 4, 4, 900, 901, 16, 1_024, 1_024, 2, 700, 1, 1_023, 512,
};
const video_side_max = 1_024;

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    var videos: gpu.Videos = try .init(arena, .{
        .{ .width_max = video_side_max, .height_max = video_side_max, .kind = .pixels },
        null,
        null,
        null,
    });
    defer videos.deinit(arena);
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = count_max,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(arena);
    // The graphics card has to be done before closing, also after a failure.
    defer if (gpu.has_vulkan) device.handle.deviceWaitIdle() catch {};
    var content: scene.Scene = try .init(arena, count_max);
    const pixels = try arena.alloc(u8, video_side_max * video_side_max * 4);
    var slots: [gpu.frames_in_flight]?u32 = @splat(null);
    for (0..counts.len + gpu.frames_in_flight) |turn| {
        const before = &slots[turn % slots.len];
        if (before.*) |frame| {
            try check_pixels(try offscreen.wait(@intCast(turn % slots.len)), frame);
        }
        before.* = null;
        if (turn >= counts.len) continue;
        const number: u32 = @intCast(turn);
        const slot = offscreen.start();
        offscreen.glyphs.videos = &videos;
        offscreen.glyphs.videos_named = gpu.video_bit(0);
        content.clear();
        try draw(&content, &videos, pixels, number);
        try offscreen.submit(slot, black, content.items());
        before.* = number;
    }
}

fn draw(content: *scene.Scene, videos: *gpu.Videos, pixels: []u8, turn: u32) !void {
    const video_side = video_sides[turn];
    @memset(pixels, shade_of(turn));
    try videos.show(0, .{ .width = video_side, .height = video_side, .what = .{
        .rgba = .{ .bytes = pixels, .row_bytes = video_side * 4 },
    } });
    try content.add_video_in(.{
        .bounds = .{ .x = side, .y = 0, .width = side, .height = side },
        .index = 0,
        .texels = @backingInt(videos.all[0].texels),
        .size = .{ video_side, video_side },
    }, .everywhere);
    // Each one covers the one before, so the last one is seen only if all of them arrive.
    while (content.items().len < counts[turn]) {
        const is_last = content.items().len + 1 == counts[turn];
        const shade = if (is_last) shade_of(turn) else 0;
        try content.add_rectangle(.{
            .bounds = .{ .x = 0, .y = 0, .width = side, .height = side },
            .color = .{ .red = shade, .green = shade, .blue = shade },
        });
    }
}

/// Far enough from its neighbours in time to tell them apart.
fn shade_of(turn: u32) u8 {
    return @intCast(20 + turn * 37 % 230);
}

fn check_pixels(pixels: []const u8, turn: u32) !void {
    for (0..size.width * size.height) |index| {
        const is_video = index % size.width >= side;
        const shade = if (is_video or counts[turn] > 1) shade_of(turn) else 0;
        for (pixels[index * 4 ..][0..3]) |channel| {
            if (@max(channel, shade) - @min(channel, shade) > 2) return error.WrongFrameDrawn;
        }
    }
}
