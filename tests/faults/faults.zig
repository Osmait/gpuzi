//! Makes each call to the GPU fail, one at a time. Every failure must come back as an error, and
//! leave nothing behind.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const fake = @import("fake_driver.zig");

const size: gpu.Size = .{ .width = 8, .height = 8 };
const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };

/// From nothing to a drawn image and back, like an app that opens, draws and closes.
fn draw_once() !void {
    var content: scene.Scene = try .init(std.testing.allocator, 4);
    defer content.deinit(std.testing.allocator);
    const bounds: scene.Rect = .{ .x = 0, .y = 0, .width = 4, .height = 4 };
    try content.add_rectangle(.{ .bounds = bounds, .color = white });

    var device: gpu.Device = undefined;
    try device.init(.{ .loader = &fake.loader });
    defer device.deinit();
    var offscreen: gpu.Offscreen = try .init(&device, size, 4);
    defer offscreen.deinit();
    _ = try offscreen.draw(white, content.items());
    _ = try offscreen.renderer.duration_ns(0);
}

fn expect_clean() !void {
    const problem = fake.driver.misuse orelse {
        const left = fake.Driver.alive_count();
        if (left == 0) return;
        std.debug.print("{?s} failed and left {d} objects\n", .{ fake.driver.failed, left });
        return error.ObjectsLeft;
    };
    std.debug.print("{?s} failed and {s} got a bad handle\n", .{ fake.driver.failed, problem });
    return error.ObjectMisused;
}

test "every call to the GPU may fail" {
    fake.driver = .{};
    try draw_once();
    try expect_clean();
    const calls = fake.driver.calls;
    // Fewer would mean that the driver no longer sees the calls.
    try std.testing.expect(calls > 30);
    for (0..calls) |call| {
        fake.driver = .{ .fails_at = @intCast(call) };
        // Vulkan allows different codes in each function. That one arrives is what matters.
        const failed = if (draw_once()) |_| false else |_| true;
        if (!failed) {
            std.debug.print("{?s} failed and nobody noticed\n", .{fake.driver.failed});
            return error.FailureIgnored;
        }
        try std.testing.expect(fake.driver.failed != null);
        try expect_clean();
    }
}

test "every allocation of the start may fail" {
    fake.driver = .{};
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocate_all, .{});
}

fn allocate_all(allocator: std.mem.Allocator) !void {
    var content: scene.Scene = try .init(allocator, 4);
    content.deinit(allocator);
}
