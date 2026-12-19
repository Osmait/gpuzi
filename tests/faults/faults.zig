//! Makes each call to C and to the GPU fail, one at a time. Every failure must come back as an
//! error, and leave nothing behind.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const gpuzi = @import("gpuzi");
const fake_driver = @import("fake_driver.zig");
const fake_wayland = @import("fake_wayland.zig");
const calls = &@import("calls.zig").calls;

const white: gpuzi.Color = .{ .red = 255, .green = 255, .blue = 255 };
const bounds: gpuzi.Rect = .{ .x = 0, .y = 0, .width = 4, .height = 4 };

/// Whether an app whose swapchain could not be created tries once more.
var retries = false;
var retried_count: u32 = 0;

fn creates_swapchain() bool {
    const names = [_][]const u8{
        "vkCreateSwapchainKHR",
        "vkGetSwapchainImagesKHR",
        "vkCreateImageView",
        "vkCreateSemaphore",
        "vkCreateFence",
    };
    for (names) |name| if (std.mem.eql(u8, name, calls.failed orelse return false)) return true;
    return false;
}

/// A window from opening to closing: six frames, with a change of size and one of scale.
fn run_app(allocator: std.mem.Allocator) anyerror!void {
    var drawing: Drawing = .{};
    var app: gpuzi.App = undefined;
    try app.init(allocator, .{
        .title = "faults",
        .app_id = "dev.gpuzi.faults",
        .limits = .{ .primitives_max = 4 },
        .loader = &fake_driver.loader,
    });
    const view: gpuzi.View = .{ .context = &drawing, .draw = &Drawing.draw };
    const result = if (app.run(view)) |_| {} else |failure| retry: {
        if (!retries or !creates_swapchain()) break :retry failure;
        retried_count += 1;
        break :retry app.run(view);
    };
    calls.closing = true;
    app.deinit();
    try result;
    // After a failure these would pass for the error that the app should have given.
    if (calls.failed != null) return;
    if (drawing.count < 4) return error.AppDrewTooLittle;
    if (drawing.width_last != 450) return error.AppMissedTheSize;
}

const Drawing = struct {
    count: u32 = 0,
    width_last: u32 = 0,

    fn draw(
        context: *anyopaque,
        frame: gpuzi.Frame,
        target: *gpuzi.Scene,
    ) error{SceneFull}!gpuzi.Wish {
        const drawing: *Drawing = @ptrCast(@alignCast(context));
        drawing.count += 1;
        drawing.width_last = frame.geometry.size.width;
        try target.add_rectangle(.{ .bounds = bounds, .color = white });
        return .animate;
    }
};

/// An image drawn without a window.
fn draw_offscreen(allocator: std.mem.Allocator) anyerror!void {
    var content: scene.Scene = try .init(allocator, 4);
    defer content.deinit(allocator);
    try content.add_rectangle(.{ .bounds = bounds, .color = white });
    var device: gpu.Device = undefined;
    try device.init(.{ .loader = &fake_driver.loader });
    defer device.deinit();
    var offscreen: gpu.Offscreen = try .init(&device, .{ .width = 8, .height = 8 }, 4);
    defer offscreen.deinit();
    _ = try offscreen.draw(white, content.items());
    _ = try offscreen.renderer.duration_ns(0);
}

fn start_again() void {
    calls.* = .{};
    fake_driver.driver = .{};
    fake_wayland.compositor = .{};
}

fn expect_clean() !void {
    if (calls.misuse) |name| {
        std.debug.print("{?s} failed and {s} was used after its end\n", .{ calls.failed, name });
        return error.ObjectMisused;
    }
    const left = fake_driver.Driver.alive_count() + fake_wayland.Compositor.alive_count();
    if (left == 0) return;
    std.debug.print("{?s} failed and left {d} objects\n", .{ calls.failed, left });
    return error.ObjectsLeft;
}

fn fail_each_call(run: *const fn (std.mem.Allocator) anyerror!void, calls_min: u32) !void {
    start_again();
    try run(std.testing.allocator);
    try expect_clean();
    const count = calls.count;
    // Fewer would mean that the doubles no longer see the calls.
    try std.testing.expect(count >= calls_min);
    for (0..count) |call| {
        start_again();
        calls.fails_at = @intCast(call);
        // Vulkan allows different codes in each function. That one arrives is what matters.
        const reported = if (run(std.testing.allocator)) |_| false else |_| true;
        if (!reported and !calls.failed_while_closing) {
            std.debug.print("{?s} failed and nobody noticed\n", .{calls.failed});
            return error.FailureIgnored;
        }
        try std.testing.expect(calls.failed != null);
        try expect_clean();
    }
}

test "faults: every call of an app with a window may fail" {
    try fail_each_call(&run_app, 100);
}

test "faults: an app goes on after a swapchain that could not be created" {
    retries = true;
    defer retries = false;
    retried_count = 0;
    start_again();
    try run_app(std.testing.allocator);
    for (0..calls.count) |call| {
        start_again();
        calls.fails_at = @intCast(call);
        const before = retried_count;
        const result = run_app(std.testing.allocator);
        // A second try that fails too returns its error here.
        if (retried_count > before) try result;
        try expect_clean();
    }
    try std.testing.expect(retried_count >= 20);
}

test "faults: every call of an image without a window may fail" {
    try fail_each_call(&draw_offscreen, 30);
}

test "faults: every allocation of the start may fail" {
    start_again();
    try std.testing.checkAllAllocationFailures(std.testing.allocator, start_and_run, .{});
}

fn start_and_run(allocator: std.mem.Allocator) !void {
    start_again();
    try run_app(allocator);
}

test "faults: a window that changes at the wrong moment is drawn again" {
    start_again();
    try run_app(std.testing.allocator);
    const count = fake_driver.driver.window_calls;
    try std.testing.expect(count >= 8);
    for (0..count) |call| {
        start_again();
        fake_driver.driver.outdated_at = @intCast(call);
        try run_app(std.testing.allocator);
        try expect_clean();
    }
}

test {
    _ = @import("calls.zig");
}
