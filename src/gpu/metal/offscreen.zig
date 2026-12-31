//! Draws a scene to memory instead of a window, for tests and pictures. It has the same functions
//! as the one of Vulkan, so the same reference images judge both.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const draw_at_once = @import("../at_once.zig").draw_at_once;
const Glyphs = @import("../glyphs.zig").Glyphs;
const Picture = @import("picture.zig").Picture;
const PipelineMaker = @import("renderer.zig").PipelineMaker;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("../frame_schedule.zig").Size;
const frames_in_flight = @import("../frame_schedule.zig").frames_in_flight;
const assert = stdx.assert;

const bytes_per_pixel = 4;

pub const Offscreen = struct {
    /// Of an image, in pixels.
    pub const side_max = 8_192;

    /// Every GPU with Metal has at least as much.
    pub fn side_max_of(_: *const Device) u32 {
        return side_max;
    }

    size: Size,
    renderer: Renderer,
    /// What the caller asks between `start` and `submit`.
    glyphs: Glyphs,
    pictures: [frames_in_flight]?Picture,
    slot_next: u32 = 0,

    pub const Options = struct {
        size: Size,
        primitives_max: u32,
        glyphs: Glyphs.Limits = .{},
        /// Always grays here, as in the rest of the system.
        smoothing: stdx.Smoothing = .gray,
        /// The system always says it, so here there is nothing to ask for.
        times_frames: bool = false,
        maker: ?*PipelineMaker = null,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        device: *const Device,
        options: Options,
    ) !Offscreen {
        const size = options.size;
        assert(!size.is_empty());
        assert(size.width <= side_max);
        assert(size.height <= side_max);
        var glyphs: Glyphs = try .init(allocator, options.glyphs);
        errdefer glyphs.deinit(allocator);
        glyphs.start_small();
        var renderer: Renderer = try .init(device, .rgba8, .{
            .primitives_max = options.primitives_max,
            .glyphs = options.glyphs,
        });
        errdefer renderer.deinit();
        var pictures: [frames_in_flight]?Picture = @splat(null);
        errdefer release_all(&pictures);
        for (&pictures) |*picture| picture.* = try .init(device, size, .rgba8);
        return .{ .size = size, .renderer = renderer, .glyphs = glyphs, .pictures = pictures };
    }

    pub fn deinit(offscreen: *Offscreen, allocator: std.mem.Allocator) void {
        // First, because it waits for what still draws to the pictures.
        offscreen.renderer.deinit();
        release_all(&offscreen.pictures);
        offscreen.glyphs.deinit(allocator);
        offscreen.* = undefined;
    }

    fn release_all(pictures: *[frames_in_flight]?Picture) void {
        for (pictures) |*maybe| if (maybe.*) |*picture| picture.deinit();
    }

    /// From here until `submit` the caller may ask for glyphs. Returns the slot of the frame, whose
    /// last frame must have been waited for.
    pub fn start(offscreen: *Offscreen) u32 {
        const slot = offscreen.slot_next;
        offscreen.renderer.grow(&offscreen.glyphs);
        const wanted = offscreen.glyphs.staging_wanted;
        offscreen.glyphs.start_frame(slot, offscreen.renderer.staging(slot, wanted));
        return slot;
    }

    pub fn submit(
        offscreen: *Offscreen,
        slot: u32,
        background: scene.Color,
        content: []const scene.Primitive,
    ) !void {
        assert(slot == offscreen.slot_next);
        const picture = &offscreen.pictures[slot].?;
        try offscreen.renderer.make_room(slot, content.len);
        try offscreen.renderer.draw(slot, .{
            .texture = picture.texture,
            .size = offscreen.size,
            .after = .{ .copy_to = picture.pixels.handle },
        }, offscreen.glyphs.to_draw(background, content));
        offscreen.glyphs.submitted(slot);
        offscreen.slot_next = (slot + 1) % frames_in_flight;
    }

    /// RGBA, row after row, colors multiplied by alpha. Valid until the slot is used again.
    pub fn wait(offscreen: *Offscreen, slot: u32) ![]const u8 {
        try offscreen.renderer.wait(slot);
        offscreen.glyphs.rendered(slot);
        return offscreen.pictures[slot].?.bytes();
    }

    /// All of it at once. Starts the frame too, when the caller had no glyphs to ask for.
    pub fn draw(
        offscreen: *Offscreen,
        background: scene.Color,
        content: []const scene.Primitive,
    ) ![]const u8 {
        return draw_at_once(offscreen, background, content);
    }

    pub fn duration_ns(offscreen: *const Offscreen, slot: u32) !?u64 {
        return offscreen.renderer.duration_ns(slot);
    }
};

fn nobody() callconv(.c) void {}

test "metal: a rectangle has its color inside, its border at its edge and nothing outside" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        // A Mac without a graphics card that Metal knows, as some of the ones that only build.
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    var offscreen: Offscreen = try .init(allocator, &device, .{
        .size = .{ .width = 32, .height = 16 },
        .primitives_max = 4,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(allocator);
    var content: scene.Scene = try .init(allocator, 4);
    defer content.deinit(allocator);
    try content.add_rectangle(.{
        .bounds = .{ .x = 4, .y = 2, .width = 16, .height = 8 },
        .color = .{ .red = 200, .green = 100, .blue = 50 },
        .border_width = 2,
        .border_color = .{ .red = 1, .green = 2, .blue = 3 },
    });
    const background: scene.Color = .{ .red = 9, .green = 8, .blue = 7 };
    // More frames than there are in flight.
    for (0..frames_in_flight + 1) |_| {
        const pixels = try offscreen.draw(background, content.items());
        const expected = [_]struct { u32, u32, [4]u8 }{
            .{ 12, 6, .{ 200, 100, 50, 255 } },
            .{ 4, 2, .{ 1, 2, 3, 255 } },
            // Down is down: this one is under the rectangle, and its mirror is inside.
            .{ 12, 11, .{ 9, 8, 7, 255 } },
            .{ 31, 0, .{ 9, 8, 7, 255 } },
        };
        for (expected) |each| {
            const start = (each[1] * 32 + each[0]) * bytes_per_pixel;
            try std.testing.expectEqualSlices(u8, &each[2], pixels[start..][0..bytes_per_pixel]);
        }
    }
}

test "metal: a popup shows its part of the scene from its corner, and what is around is clear" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    var offscreen: Offscreen = try .init(allocator, &device, .{
        .size = .{ .width = 16, .height = 8 },
        .primitives_max = 4,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(allocator);
    var content: scene.Scene = try .init(allocator, 4);
    defer content.deinit(allocator);
    // Its corner is out of the window, at the left, and it is cut at x = 108.
    content.push_clip(.{ .x = 0, .y = 0, .width = 108, .height = 100 });
    try content.add_rectangle(.{
        .bounds = .{ .x = 102, .y = 51, .width = 10, .height = 5 },
        .color = .{ .red = 200, .green = 100, .blue = 50 },
    });
    const renderer = &offscreen.renderer;
    // Nothing is reserved for popups before the first one, and then only what that one needs.
    for (&renderer.popup_frames) |*frame| {
        try std.testing.expectEqual(0, frame.instances.bytes.len);
    }
    const picture = &offscreen.pictures[0].?;
    for (0..2) |_| {
        // Nothing was drawn yet the first time, and then there is nothing to wait for.
        try renderer.wait_popup(3);
        try renderer.draw_popup(3, .{
            .texture = picture.texture,
            .size = offscreen.size,
            .offset = .{ 100, 50 },
            .after = .{ .copy_to = picture.pixels.handle },
        }, .transparent, .{ .all = null, .named = .empty }, content.items());
    }
    try renderer.wait_popup(3);
    const size = renderer.frames[0].instances.bytes.len;
    for (&renderer.popup_frames, 0..) |*frame, slot| {
        try std.testing.expectEqual(if (slot == 3) size else 0, frame.instances.bytes.len);
    }
    const pixels = picture.pixels.bytes;
    for ([_]struct { u32, u32, [4]u8 }{
        .{ 2, 1, .{ 200, 100, 50, 255 } },
        .{ 7, 5, .{ 200, 100, 50, 255 } },
        .{ 8, 3, .{ 0, 0, 0, 0 } },
        .{ 1, 1, .{ 0, 0, 0, 0 } },
        .{ 2, 6, .{ 0, 0, 0, 0 } },
    }) |each| {
        const start = (each[1] * 16 + each[0]) * bytes_per_pixel;
        try std.testing.expectEqualSlices(u8, &each[2], pixels[start..][0..bytes_per_pixel]);
    }
}

test "metal: the shapes have the room that a frame needs, and not the one of all that may be" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const side = 64;
    const all = 32_768;
    var offscreen: Offscreen = try .init(allocator, &device, .{
        .size = .{ .width = side, .height = side },
        .primitives_max = all,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(allocator);
    const shape_size = @sizeOf(scene.Primitive);
    for (&offscreen.renderer.frames) |*frame| {
        try std.testing.expect(frame.instances.bytes.len <= 2_048 * shape_size);
    }
    var content: scene.Scene = try .init(allocator, all);
    defer content.deinit(allocator);
    // A shape for each pixel, more than once. The last one of each pixel is the one that is seen.
    for ([_]u32{ 10, side * side, 10, all }) |count| {
        content.clear();
        for (0..count) |index| {
            const at: u32 = @intCast(index % (side * side));
            try content.add_rectangle(.{
                .bounds = .{
                    .x = @floatFromInt(at % side),
                    .y = @floatFromInt(at / side),
                    .width = 1,
                    .height = 1,
                },
                .color = color_of(@intCast(index)),
            });
        }
        // Each slot has its own.
        for (0..frames_in_flight) |_| {
            const pixels = try offscreen.draw(.transparent, content.items());
            const seen = @min(count, side * side);
            for ([_]u32{ 0, 9, seen / 2, seen - 1 }) |at| {
                const last = color_of(count - 1 - (count - 1 - at) % (side * side));
                const wanted: [4]u8 = .{ last.red, last.green, last.blue, 255 };
                try std.testing.expectEqualSlices(u8, &wanted, pixels[at * 4 ..][0..4]);
            }
        }
    }
    for (&offscreen.renderer.frames) |*frame| {
        try std.testing.expect(frame.instances.bytes.len <= (2 * all) * shape_size);
    }
}

fn color_of(index: u32) scene.Color {
    return .{
        .red = @truncate(index),
        .green = @truncate(index >> 8),
        .blue = 200,
    };
}
