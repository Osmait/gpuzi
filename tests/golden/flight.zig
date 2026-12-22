//! Two frames at a time that share an atlas with room for little more than one. Each glyph is a
//! single color, so the right picture is known without a reference.
//!
//! Frames that write where others read would show the wrong colors, or make the validation layer
//! speak. `check_hazards_are_heard` proves first that it would.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const vk = @import("vulkan");

const frames_count = 200;
const glyphs_per_frame = 6;
const glyph_side = 8;
/// Enough for the glyphs of two frames and one more, so old ones have to leave all the time.
const limits: gpu.Glyphs.Limits = .{
    .letters_side = 32,
    .letters_max = 13,
    .pictures_side = 32,
    .pictures_max = 13,
    // One byte for each texel of a letter, and four for a picture.
    .upload_bytes = glyphs_per_frame * glyph_side * glyph_side * 5,
    .uploads_max = glyphs_per_frame * 2,
};
const size: gpu.Size = .{ .width = glyphs_per_frame * glyph_side, .height = 2 * glyph_side };
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    // As in a window, whose pipeline is made in a thread.
    var maker: gpu.PipelineMaker = .{};
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = 2 * glyphs_per_frame,
        .glyphs = limits,
        .maker = &maker,
    });
    defer offscreen.deinit(arena);
    // The GPU has to be done before closing, also after a failure. Then that failure counts.
    defer device.handle.deviceWaitIdle() catch {};
    var content: scene.Scene = try .init(arena, 2 * glyphs_per_frame);
    var slots: [gpu.frames_in_flight]?u32 = @splat(null);
    for (0..frames_count + gpu.frames_in_flight) |turn| {
        const before = &slots[turn % slots.len];
        if (before.*) |frame| {
            const pixels = try offscreen.wait(@intCast(turn % slots.len));
            try check_pixels(pixels, frame);
        }
        before.* = null;
        if (turn >= frames_count) continue;
        const slot = offscreen.start();
        content.clear();
        for (0..glyphs_per_frame) |column| {
            try draw(&content, &offscreen.glyphs, .letter, turn, column);
            try draw(&content, &offscreen.glyphs, .picture, turn, column);
        }
        try offscreen.glyphs.check_drawn(content.items());
        try offscreen.submit(slot, black, content.items());
        before.* = @intCast(turn);
    }
    if (offscreen.glyphs.atlas_of(.letter).evicted_count < frames_count) return error.NobodyLeft;
}

/// Half of the glyphs of a frame are also in the one before it.
fn number_of(turn: usize, column: usize) u32 {
    return @intCast(turn * glyphs_per_frame / 2 + column);
}

/// Far enough from its neighbours in time to tell them apart.
fn shade_of(number: u32) u8 {
    return @intCast(20 + number * 37 % 230);
}

fn draw(
    content: *scene.Scene,
    glyphs: *gpu.Glyphs,
    kind: gpu.GlyphKind,
    turn: usize,
    column: usize,
) !void {
    const number = number_of(turn, column);
    const shade = shade_of(number);
    const pixels: [glyph_side * glyph_side * 4]u8 = @splat(shade);
    const glyph = glyphs.find(kind, number) orelse try glyphs.add(kind, number, .{
        .width = glyph_side,
        .height = glyph_side,
        .pixels = &pixels,
        .stride = glyph_side * kind.bytes_per_texel(),
    });
    try content.add_glyph(.{
        .bounds = .{
            .x = @floatFromInt(column * glyph_side),
            .y = if (kind == .letter) 0 else glyph_side,
            .width = glyph_side,
            .height = glyph_side,
        },
        .source = glyph.source(),
        .color = .{ .red = 255, .green = 255, .blue = 255 },
        .is_picture = kind == .picture,
    });
}

fn check_pixels(pixels: []const u8, turn: u32) !void {
    for (0..size.width * size.height) |index| {
        const shade = shade_of(number_of(turn, index % size.width / glyph_side));
        // White ink over black, and a gray picture that covers as much as it is light.
        for (pixels[index * 4 ..][0..3]) |channel| {
            if (@max(channel, shade) - @min(channel, shade) > 2) return error.WrongGlyphDrawn;
        }
    }
}

/// What a frame in flight reads changes without waiting for it. The same mistake has to be heard
/// before its absence means anything.
pub fn check_hazards_are_heard(arena: std.mem.Allocator, options: gpu.Device.Options) !void {
    var device: gpu.Device = undefined;
    try device.init(options);
    defer device.deinit();
    const handle = device.handle;
    var offscreen: gpu.Offscreen = try .init(arena, &device, .{
        .size = size,
        .primitives_max = 1,
        .glyphs = limits,
    });
    defer offscreen.deinit(arena);
    const pool = try handle.createCommandPool(&.{ .queue_family_index = device.family }, null);
    defer handle.destroyCommandPool(pool, null);
    // The GPU has to be done before closing, also after a failure. Then that failure counts.
    defer handle.deviceWaitIdle() catch {};

    var content: scene.Scene = try .init(arena, 1);
    const slot = offscreen.start();
    try draw(&content, &offscreen.glyphs, .letter, 0, 0);
    try offscreen.submit(slot, black, content.items());
    if (device.message_count.load(.monotonic) > 0) return error.ValidationComplained;

    var commands: [1]vk.CommandBuffer = undefined;
    try handle.allocateCommandBuffers(&.{
        .command_pool = pool,
        .level = .primary,
        .command_buffer_count = 1,
    }, &commands);
    const command: vk.CommandBufferProxy = .init(commands[0], handle.wrapper);
    try command.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
    command.pipelineBarrier2(&.{
        .image_memory_barrier_count = 1,
        .p_image_memory_barriers = &.{.{
            .old_layout = .shader_read_only_optimal,
            .new_layout = .transfer_dst_optimal,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .image = offscreen.renderer.?.textures.?.textures.get(.letter).image,
            .subresource_range = .{
                .aspect_mask = .{ .color = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }},
    });
    try command.endCommandBuffer();
    try handle.queueSubmit2(device.queue, &.{.{
        .command_buffer_info_count = 1,
        .p_command_buffer_infos = &.{.{ .command_buffer = commands[0], .device_mask = 0 }},
    }}, .null);
    if (device.message_count.load(.monotonic) == 0) return error.HazardNotHeard;
}
