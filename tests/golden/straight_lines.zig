//! Stripes that go straight down or straight across are in the same pixels from one end of a long
//! box to the other. It is known what they look like, so there is no reference.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");

/// As a large window has them.
const long = 2_000;
const short = 40;
const width = 1;
const gap = 19;
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    const quarter = std.math.pi / 2.0;
    for ([_]f32{ -quarter, 0, quarter, 2 * quarter, 3 * quarter, 9 * quarter }) |angle| {
        // Moved by whole pixels, so they are still whole.
        for ([_]f32{ 0, 5, 23 }) |shift| try check_one(arena, device, angle, shift);
    }
}

fn check_one(arena: std.mem.Allocator, device: *const gpu.Device, angle: f32, shift: f32) !void {
    const is_down = @abs(@sin(angle)) > 0.5;
    const size: gpu.Size = if (is_down)
        .{ .width = short, .height = long }
    else
        .{ .width = long, .height = short };
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = 4,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(arena);
    // The graphics card has to be done before closing, also after a failure.
    defer if (gpu.has_vulkan) device.handle.deviceWaitIdle() catch {};
    var content: scene.Scene = try .init(arena, 4);
    try content.add_pattern(.{
        .bounds = .{
            .x = 0,
            .y = 0,
            .width = @floatFromInt(size.width),
            .height = @floatFromInt(size.height),
        },
        .pattern = .{ .stripes = .{
            .color = white,
            .width = width,
            .gap = gap,
            .angle = angle,
            .shift = shift,
        } },
    });
    const pixels = try offscreen.draw(black, content.items());
    // How far a pixel is along a stripe, and across them.
    const along: u32 = if (is_down) size.width else 1;
    const across: u32 = if (is_down) 1 else size.width;
    var light_count: u32 = 0;
    // Not at the edges of the box, which are soft.
    for (1..short - 1) |line| {
        const first = pixels[(line * across + along) * 4];
        light_count += @intFromBool(first == 255);
        for (1..long - 1) |place| {
            const shown = pixels[(line * across + place * along) * 4];
            if (@abs(@as(i32, shown) - first) <= 2 and (first <= 2 or first >= 253)) continue;
            const words = "a stripe of angle {d} is {d} at its start and {d} after {d} pixels";
            stdx.log.warn(words, .{ angle, first, shown, place });
            return error.StripesLean;
        }
    }
    // The other one of the two may be at the edge.
    if (light_count == 0) return error.NoStripes;
}
