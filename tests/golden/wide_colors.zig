//! An app whose colors are those of Display P3: a video keeps the ones that it has, and a desktop
//! that only knows sRGB gets those. What each one becomes is known, so there is no reference.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");

const side = 8;
const size: gpu.Size = .{ .width = 4 * side, .height = side };
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
/// Some of sRGB, and how each one is written in the numbers of Display P3.
const known = [_][2][3]u8{
    .{ .{ 255, 0, 0 }, .{ 234, 51, 35 } },
    .{ .{ 200, 100, 50 }, .{ 188, 105, 62 } },
    .{ .{ 128, 128, 128 }, .{ 128, 128, 128 } },
};

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    for (known) |pair| {
        try check_one(arena, device, .{ .color = pair[1], .video = pair[0] }, pair[1], false);
        // Metal takes both kinds.
        if (!gpu.has_vulkan) continue;
        try check_one(arena, device, .{ .color = pair[1], .video = pair[0] }, pair[0], true);
    }
}

const Given = struct { color: [3]u8, video: [3]u8 };

/// A box, a video, half of a box over black, and nothing, where the color of the window is seen.
/// All of them look the same, or half as much.
fn check_one(
    arena: std.mem.Allocator,
    device: *const gpu.Device,
    given: Given,
    expected: [3]u8,
    narrows: bool,
) !void {
    var videos: gpu.Videos = try .init(arena, .{
        .{ .width_max = side, .height_max = side, .kind = .pixels }, null, null, null,
    });
    defer videos.deinit(arena);
    var options: gpu.Offscreen.Options = .{
        .size = size,
        .primitives_max = 4,
        .glyphs = .smallest,
    };
    if (gpu.has_vulkan) options.narrows = narrows;
    var offscreen: gpu.Offscreen = try .init(arena, device, options);
    defer offscreen.deinit(arena);
    // The graphics card has to be done before closing, also after a failure.
    defer if (gpu.has_vulkan) device.handle.deviceWaitIdle() catch {};
    const texel: [4]u8 = given.video ++ [1]u8{255};
    const texels: [side * side][4]u8 = @splat(texel);
    try videos.show(0, .{ .width = side, .height = side, .what = .{
        .rgba = .{ .bytes = std.mem.sliceAsBytes(&texels), .row_bytes = side * 4 },
    } });
    var content: scene.Scene = try .init(arena, 4);
    const color: scene.Color = .{
        .red = given.color[0],
        .green = given.color[1],
        .blue = given.color[2],
    };
    try content.add_rectangle(.{ .bounds = column(0), .color = color });
    try content.add_video_in(.{
        .bounds = column(1),
        .index = 0,
        .texels = @backingInt(videos.all[0].texels),
        .size = .{ side, side },
        .is_wide = true,
    }, .everywhere);
    try content.add_rectangle(.{ .bounds = column(2), .color = black });
    try content.add_rectangle(.{ .bounds = column(2), .color = color.faded(0.5) });
    const slot = offscreen.start();
    offscreen.glyphs.videos = &videos;
    offscreen.glyphs.videos_named = gpu.video_bit(0);
    try offscreen.glyphs.check_drawn(content.items());
    try offscreen.submit(slot, color, content.items());
    const pixels = try offscreen.wait(slot);
    for (0..4) |index| {
        const at = (side / 2 * size.width + index * side + side / 2) * 4;
        for (pixels[at..][0..3], expected) |shown, whole| {
            const wanted: i32 = if (index == 2) (@as(i32, whole) + 1) >> 1 else whole;
            if (@abs(wanted - @as(i32, shown)) <= 2) continue;
            stdx.log.warn("{any} is {any} and not {any}", .{ index, pixels[at..][0..3], expected });
            return error.WrongColor;
        }
    }
}

fn column(index: u32) scene.Rect {
    return .{ .x = @floatFromInt(index * side), .y = 0, .width = side, .height = side };
}
