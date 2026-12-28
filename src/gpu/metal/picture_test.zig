//! A window of a Mac that is painted into a picture. Its layer is on no screen, and takes the
//! images all the same.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Window = @import("window.zig").Window;
const objc = stdx.objc;

fn nobody() callconv(.c) void {}

test "metal: the picture of a window has red first, and lives longer than the window" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.prepare(.{ .loader = &nobody });
    device.open() catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const layer = objc.new("CALayer");
    defer objc.release(layer);
    var content: scene.Scene = try .init(allocator, 2);
    defer content.deinit(allocator);
    try content.add_rectangle(.{
        .bounds = .{ .x = 2, .y = 1, .width = 4, .height = 2 },
        .color = .{ .red = 200, .green = 100, .blue = 50 },
    });
    const background: scene.Color = .{ .red = 9, .green = 8, .blue = 7 };
    for ([_]stdx.Colors{ .srgb, .display_p3 }) |colors| {
        var window: Window = try .init(allocator, &device, .{
            .surface = @ptrCast(layer.?),
            .size = .{ .width = 8, .height = 5 },
            .primitives_max = 2,
            .glyphs = .smallest,
            .colors = colors,
        });
        const started = (try window.start()).?;
        const shapes = content.items();
        try std.testing.expect(try window.finish(started, background, shapes, .everything));
        // The second one uses again what the first one made.
        var first = try window.paint(background, content.items());
        first.deinit();
        var picture = try window.paint(background, content.items());
        defer picture.deinit();
        window.deinit(allocator);
        try std.testing.expectEqual(colors == .display_p3, picture.is_display_p3);
        try std.testing.expectEqual(8 * 5 * 4, picture.bytes().len);
        for ([_]struct { u32, u32, [4]u8 }{
            .{ 3, 1, .{ 200, 100, 50, 255 } },
            .{ 5, 2, .{ 200, 100, 50, 255 } },
            .{ 3, 3, .{ 9, 8, 7, 255 } },
            .{ 7, 1, .{ 9, 8, 7, 255 } },
        }) |each| {
            const at = (each[1] * 8 + each[0]) * 4;
            try std.testing.expectEqualSlices(u8, &each[2], picture.bytes()[at..][0..4]);
        }
    }
}
