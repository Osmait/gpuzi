//! An atlas that becomes taller while frames are on their way (ADR 0160). Each frame brings one
//! more glyph and shows all of them, so those of before are seen only if they came along. Each
//! glyph is a single color, so the right picture is known without a reference.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");

/// Eight of them fill what the atlas has at first, and all of them need all that it may have.
const glyph_side = 256;
const glyphs_max = 15;
const limits: gpu.Glyphs.Limits = .{
    .letters_side = 1_024,
    .letters_max = 32,
    .pictures_side = 1_024,
    .pictures_max = 32,
    .upload_bytes = glyph_side * glyph_side * 5,
    .uploads_max = 4,
};
const shown = 8;
const size: gpu.Size = .{ .width = glyphs_max * shown, .height = 2 * shown };
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = 2 * glyphs_max,
        .glyphs = limits,
    });
    defer offscreen.deinit(arena);
    // The graphics card has to be done before closing, also after a failure.
    defer if (gpu.has_vulkan) device.handle.deviceWaitIdle() catch {};
    var content: scene.Scene = try .init(arena, 2 * glyphs_max);
    var slots: [gpu.frames_in_flight]?u32 = @splat(null);
    const before = offscreen.glyphs.height_now(.letter);
    // Some more turns, for the frames that had to wait for a taller one.
    for (0..glyphs_max + 6) |turn| {
        const last = &slots[turn % slots.len];
        if (last.*) |count| {
            try check_pixels(try offscreen.wait(@intCast(turn % slots.len)), count);
        }
        const slot = offscreen.start();
        content.clear();
        const wanted = @min(turn + 1, glyphs_max);
        var count: u32 = 0;
        while (count < wanted) : (count += 1) {
            draw(&content, &offscreen.glyphs, count) catch |failure| switch (failure) {
                error.UploadsFull => break,
                else => return failure,
            };
        }
        if (turn == glyphs_max + 5 and count < glyphs_max) return error.StillMissing;
        try offscreen.submit(slot, black, content.items());
        last.* = count;
    }
    for (slots, 0..) |count, slot| try check_pixels(try offscreen.wait(@intCast(slot)), count.?);
    if (!gpu.has_vulkan) return;
    if (offscreen.glyphs.height_now(.letter) <= before) return error.NeverGrew;
    if (offscreen.glyphs.atlas_of(.letter).evicted_count > 0) return error.ThrownAwayWithRoom;
}

fn shade_of(number: usize) u8 {
    return @intCast(20 + number * 37 % 230);
}

/// Both kinds or none, so that the two rows always show the same.
fn draw(content: *scene.Scene, glyphs: *gpu.Glyphs, number: u32) !void {
    var places: [2]gpu.Glyph = undefined;
    for (&places, [_]gpu.GlyphKind{ .letter, .picture }) |*place, kind| {
        place.* = glyphs.find(kind, number) orelse try bring(glyphs, kind, number);
    }
    // From the last corner of each one, which is the last to be copied.
    const corner = glyph_side - shown;
    for (places, 0..) |place, row| try content.add_glyph(.{
        .bounds = .{
            .x = @floatFromInt(number * shown),
            .y = @floatFromInt(row * shown),
            .width = shown,
            .height = shown,
        },
        .source = .{
            .x = @floatFromInt(place.x + corner),
            .y = @floatFromInt(place.y + corner),
            .width = shown,
            .height = shown,
        },
        .color = .{ .red = 255, .green = 255, .blue = 255 },
        .is_picture = row == 1,
    });
}

fn bring(glyphs: *gpu.Glyphs, kind: gpu.GlyphKind, number: u32) !gpu.Glyph {
    var pixels: [glyph_side * glyph_side * 4]u8 = @splat(shade_of(number));
    if (kind == .picture) for (0..glyph_side * glyph_side) |texel| {
        pixels[texel * 4 + 3] = 255;
    };
    return glyphs.add(kind, number, .{
        .width = glyph_side,
        .height = glyph_side,
        .pixels = &pixels,
        .stride = glyph_side * kind.bytes_per_texel(),
    });
}

fn check_pixels(pixels: []const u8, count: u32) !void {
    for (0..size.width * size.height) |index| {
        const number = index % size.width / shown;
        const shade = if (number < count) shade_of(number) else 0;
        for (pixels[index * 4 ..][0..3]) |channel| {
            if (@max(channel, shade) - @min(channel, shade) > 2) return error.WrongGlyphDrawn;
        }
    }
}
