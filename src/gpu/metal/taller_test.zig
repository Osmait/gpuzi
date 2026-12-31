//! A window whose atlas becomes taller while its frames are on their way (ADR 0160).
//! `tests/golden/taller.zig` looks at the pixels of all of them, but without a window.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Glyphs = @import("../glyphs.zig").Glyphs;
const Window = @import("window.zig").Window;
const objc = stdx.objc;

fn nobody() callconv(.c) void {}

const letter_side = 256;
/// One more than what the atlas has room for at first.
const letters_count = 9;
const limits: Glyphs.Limits = .{
    .letters_side = 1_024,
    .letters_max = 32,
    .pictures_side = 256,
    .pictures_max = 4,
    .upload_bytes = letter_side * letter_side,
    .uploads_max = 2,
};
const frames_max = 4 * letters_count;
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };

test "metal: the atlas of a window becomes taller, also of one that opens later" {
    const allocator = std.testing.allocator;
    const pool: objc.Pool = .start();
    defer pool.end();
    var device: Device = undefined;
    device.prepare(.{ .loader = &nobody });
    device.open() catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const layer = objc.new("CALayer");
    defer objc.release(layer);
    const options: Window.Options = .{
        .surface = @ptrCast(layer.?),
        .size = .{ .width = letters_count, .height = 1 },
        .primitives_max = letters_count,
        .glyphs = limits,
    };
    var first: Window = try .init(allocator, &device, options);
    defer first.deinit(allocator);
    try fill(allocator, &first);
    var second: Window = try .attach(&device, options, try .init(allocator, limits));
    defer second.deinit(allocator);
    try fill(allocator, &second);
}

/// Each letter is one pixel of the window, from the last corner that was copied.
fn fill(allocator: std.mem.Allocator, window: *Window) !void {
    var content: scene.Scene = try .init(allocator, letters_count);
    defer content.deinit(allocator);
    try std.testing.expectEqual(512, window.glyphs.height_now(.letter));
    var frames: u32 = 0;
    while (content.items().len < letters_count) : (frames += 1) {
        if (frames == frames_max) return error.StillMissing;
        const started = while (true) {
            _ = try window.check();
            if (try window.start()) |started| break started;
            _ = std.c.nanosleep(&.{ .sec = 0, .nsec = std.time.ns_per_ms }, null);
        };
        content.clear();
        for (0..letters_count) |number| {
            draw(&content, &window.glyphs, @intCast(number)) catch |failure| switch (failure) {
                error.UploadsFull => break,
                else => return failure,
            };
        }
        try std.testing.expect(try window.finish(started, black, content.items(), .everything));
        window.taken();
    }
    try std.testing.expectEqual(1_024, window.glyphs.height_now(.letter));
    try std.testing.expectEqual(0, window.glyphs.atlas_of(.letter).evicted_count);
    var picture = try window.paint(black, content.items());
    defer picture.deinit();
    for (0..letters_count) |number| {
        const shade = shade_of(number);
        const pixel: [4]u8 = .{ shade, shade, shade, 255 };
        try std.testing.expectEqualSlices(u8, &pixel, picture.bytes()[number * 4 ..][0..4]);
    }
}

fn shade_of(number: usize) u8 {
    return @intCast(20 + number * 25);
}

fn draw(content: *scene.Scene, glyphs: *Glyphs, number: u32) !void {
    const place = glyphs.find(.letter, number) orelse place: {
        const pixels: [letter_side * letter_side]u8 = @splat(shade_of(number));
        break :place try glyphs.add(.letter, number, .{
            .width = letter_side,
            .height = letter_side,
            .pixels = &pixels,
            .stride = letter_side,
        });
    };
    try content.add_glyph(.{
        .bounds = .{ .x = @floatFromInt(number), .y = 0, .width = 1, .height = 1 },
        .source = .{
            .x = @floatFromInt(place.x + letter_side - 1),
            .y = @floatFromInt(place.y + letter_side - 1),
            .width = 1,
            .height = 1,
        },
        .color = .{ .red = 255, .green = 255, .blue = 255 },
    });
}
