//! Makes each call to C and to the GPU fail, one at a time. Every failure must come back as an
//! error, and leave nothing behind. Only a lost device or surface is different: the app has to
//! recover from it by itself.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const gpuzi = @import("gpuzi");
const fake_driver = @import("fake_driver.zig");
const fake_wayland = @import("fake_wayland.zig");
const fake_system = @import("fake_system.zig");
const fake_typist = @import("fake_typist.zig");
const fake_xkbcommon = @import("fake_xkbcommon.zig");
const typing = @import("typing.zig");
const calls = &@import("calls.zig").calls;

const white: gpuzi.Color = .{ .red = 255, .green = 255, .blue = 255 };
const bounds: gpuzi.Rect = .{ .x = 0, .y = 0, .width = 4, .height = 4 };

/// The largest window that an app hears about, written here again on purpose.
const side_max = 16_384;

/// Whether an app whose swapchain could not be created tries once more.
var retries = false;
var retried_count: u32 = 0;
/// Whether the app draws all the time, or only when it has to.
var wish: gpuzi.Wish = .animate;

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
    var app: gpuzi.App = undefined;
    var drawing: Drawing = .{ .wish = wish, .glyphs = &app.target.glyphs };
    try app.init(allocator, .{
        .title = "faults",
        .app_id = "dev.gpuzi.faults",
        .limits = .{
            .primitives_max = 4,
            .glyphs = glyph_limits,
            .clipboard_bytes_max = 16,
        },
        .loader = &fake_driver.loader,
    });
    calls.running = true;
    const view: gpuzi.View = .{
        .context = &drawing,
        .draw = &Drawing.draw,
        .input = &Drawing.receive,
    };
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
    if (drawing.size_max > side_max) return error.AppGotTheWrongSize;
    if (fake_wayland.compositor.hostile or wish == .rest) return;
    if (drawing.count < 4) return error.AppDrewTooLittle;
    if (drawing.width_last != 450) return error.AppMissedTheSize;
    try std.testing.expectEqualSlices(gpuzi.Input, &mouse_expected, drawing.heard_slice());
}

const glyph_limits: gpu.Glyphs.Limits = .{
    .letters_side = 16,
    .letters_max = 4,
    .pictures_side = 8,
    .pictures_max = 1,
    .upload_bytes = 512,
    .uploads_max = 4,
};
const ink: [4 * 4 * 4]u8 = @splat(200);

/// As an app does it: the place is asked for in every frame, and what is not there is added.
fn add_glyph(glyphs: *gpu.Glyphs, target: *scene.Scene, kind: gpu.GlyphKind, key: u128) !void {
    const glyph = glyphs.find(kind, key) orelse glyphs.add(kind, key, .{
        .width = 4,
        .height = 4,
        .pixels = &ink,
        .stride = 4 * kind.bytes_per_texel(),
    }) catch unreachable;
    try target.add_glyph(.{
        .bounds = bounds,
        .source = glyph.source(),
        .color = white,
        .is_picture = kind == .picture,
    });
}

const place: gpuzi.Point = .{ .x = 2.5, .y = 2.5 };

/// What the mouse of the fake compositor does, as the app should hear it.
const mouse_expected = [_]gpuzi.Input{
    .{ .pointer_entered = place },
    .{ .pointer_moved = place },
    .{ .button_pressed = .left },
    .{ .button_released = .left },
    .{ .scrolled = place },
    .pointer_left,
    .{ .pointer_entered = place },
};

const Drawing = struct {
    heard: [16]gpuzi.Input = undefined,
    heard_count: u32 = 0,
    count: u32 = 0,
    width_last: u32 = 0,
    size_max: u32 = 0,
    wish: gpuzi.Wish,
    glyphs: *gpu.Glyphs,

    fn draw(
        context: *anyopaque,
        frame: gpuzi.Frame,
        target: *gpuzi.Scene,
    ) error{SceneFull}!gpuzi.Wish {
        const drawing: *Drawing = @ptrCast(@alignCast(context));
        drawing.count += 1;
        const size = frame.geometry.size;
        drawing.width_last = size.width;
        drawing.size_max = @max(drawing.size_max, size.width, size.height);
        try target.add_rectangle(.{ .bounds = bounds, .color = white });
        // A new letter in each frame, so that old ones have to leave, and always the same picture.
        try add_glyph(drawing.glyphs, target, .letter, drawing.count);
        try add_glyph(drawing.glyphs, target, .picture, 0);
        return drawing.wish;
    }

    fn receive(context: *anyopaque, event: gpuzi.InputEvent) gpuzi.Reaction {
        const drawing: *Drawing = @ptrCast(@alignCast(context));
        if (drawing.heard_count < drawing.heard.len) {
            drawing.heard[drawing.heard_count] = event.input;
            drawing.heard_count += 1;
        }
        return .same;
    }

    fn heard_slice(drawing: *const Drawing) []const gpuzi.Input {
        return drawing.heard[0..drawing.heard_count];
    }
};

/// An image drawn without a window.
fn draw_offscreen(allocator: std.mem.Allocator) anyerror!void {
    var content: scene.Scene = try .init(allocator, 4);
    defer content.deinit(allocator);
    var device: gpu.Device = undefined;
    try device.init(.{ .loader = &fake_driver.loader });
    defer device.deinit();
    var offscreen: gpu.Offscreen = try .init(allocator, &device, .{
        .size = .{ .width = 8, .height = 8 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer offscreen.deinit(allocator);
    const slot = offscreen.start();
    try content.add_rectangle(.{ .bounds = bounds, .color = white });
    try add_glyph(&offscreen.glyphs, &content, .letter, 1);
    try offscreen.submit(slot, white, content.items());
    _ = try offscreen.wait(slot);
    _ = try offscreen.duration_ns(slot);
}

var descriptors_before: u32 = 0;

fn start_again() void {
    calls.* = .{};
    fake_driver.driver = .{};
    fake_wayland.compositor = .{};
    fake_typist.start_again();
    fake_system.system = .{};
    fake_xkbcommon.alive = .initFill(0);
    descriptors_before = fake_system.open_descriptors();
}

fn expect_clean() !void {
    if (calls.misuse) |name| {
        std.debug.print("{?s} failed and {s} was used after its end\n", .{ calls.failed, name });
        return error.ObjectMisused;
    }
    // The other side of each pipe is not of the app.
    fake_typist.start_again();
    const descriptors = fake_system.open_descriptors();
    if (descriptors != descriptors_before) {
        std.debug.print("{?s} failed and left a file open\n", .{calls.failed});
        return error.FileLeftOpen;
    }
    const left = fake_driver.Driver.alive_count() + fake_wayland.Compositor.alive_count() +
        fake_xkbcommon.alive_count();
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
        const is_tolerated = typing.is_tolerated(calls.failed orelse "");
        if (!reported and !calls.failed_while_closing and !is_tolerated) {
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

/// Somebody writes, copies and pastes.
fn run_typing(allocator: std.mem.Allocator) anyerror!void {
    fake_typist.typist.writes = true;
    try typing.run(allocator);
}

test "faults: every call of an app where somebody writes and pastes may fail" {
    const layouts = try fake_xkbcommon.make_layouts("latam,ru");
    defer std.c.free(layouts);
    fake_typist.layouts = std.mem.span(layouts);
    try fail_each_call(&run_typing, 100);
}

test "faults: layouts that are broken change nothing in what is written" {
    const layouts = try fake_xkbcommon.make_layouts("latam,ru");
    defer std.c.free(layouts);
    fake_typist.layouts = std.mem.span(layouts);
    start_again();
    fake_typist.typist.is_hostile = true;
    try run_typing(std.testing.allocator);
    try expect_clean();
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

/// Loses something at each call that can say so, in turn, and once more some calls later. Returns
/// how many times the app recovered.
fn lose_at_each_call(loss: fake_driver.Loss, again_after: ?u32) !u32 {
    start_again();
    fake_driver.driver.loss = loss;
    try run_app(std.testing.allocator);
    const count = fake_driver.driver.loss_calls;
    var recovered_count: u32 = 0;
    for (0..count) |call| {
        start_again();
        fake_driver.driver.loss = loss;
        fake_driver.driver.loss_at = @intCast(call);
        if (again_after) |calls_between| {
            fake_driver.driver.loss_again_at = @as(u32, @intCast(call)) + calls_between;
        }
        const result = run_app(std.testing.allocator);
        try std.testing.expect(calls.lost != null);
        try expect_clean();
        // Before the app runs there is nothing to recover.
        if (calls.lost_while_starting) {
            try std.testing.expectError(switch (loss) {
                .device => error.DeviceLost,
                .surface => error.SurfaceLostKHR,
            }, result);
            continue;
        }
        result catch |failure| {
            std.debug.print("{?s} lost the {t}: {t}\n", .{ calls.lost, loss, failure });
            return failure;
        };
        if (fake_driver.driver.devices_created == 1) continue;
        recovered_count += 1;
        // What is on the screen comes from the device that exists, so the scene was drawn again.
        if (wish == .animate or calls.lost_while_closing) continue;
        try std.testing.expect(fake_driver.driver.present_count > 0);
        // And so were its glyphs, because the new atlases were empty.
        try std.testing.expectEqual(2, fake_driver.driver.copied_count);
    }
    return recovered_count;
}

test "faults: an app recovers from a device or a surface lost in any call" {
    defer wish = .animate;
    for ([_]gpuzi.Wish{ .animate, .rest }) |each| {
        wish = each;
        for (std.enums.values(fake_driver.Loss)) |loss| {
            const recovered_count = try lose_at_each_call(loss, null);
            try std.testing.expect(recovered_count >= 4);
        }
    }
}

test "faults: a device lost again while recovering is recovered too" {
    for (std.enums.values(fake_driver.Loss)) |loss| {
        // Enough to go through a whole recovery and the first frame after it.
        for (1..12) |calls_between| {
            const recovered_count = try lose_at_each_call(loss, @intCast(calls_between));
            try std.testing.expect(recovered_count >= 4);
        }
    }
}

test "faults: a device that is always lost is an error, after a few attempts" {
    for (std.enums.values(fake_driver.Loss)) |loss| {
        for (1..20) |call| {
            start_again();
            fake_driver.driver.loss = loss;
            fake_driver.driver.loss_at = @intCast(call);
            fake_driver.driver.loss_forever = true;
            // Giving up has to come from the app, not from its window being closed.
            fake_wayland.compositor.commits_before_close = std.math.maxInt(u32);
            const result = run_app(std.testing.allocator);
            try expect_clean();
            if (result) |_| return error.LossIgnored else |failure| {
                try std.testing.expect(failure == error.DeviceLost or
                    failure == error.SurfaceLostKHR);
            }
            try std.testing.expect(fake_driver.driver.devices_created <= 1 + gpu.recoveries_max);
        }
    }
}

test "faults: a failure while recovering is still an error, and leaves nothing behind" {
    start_again();
    fake_driver.driver.loss = .device;
    fake_driver.driver.loss_at = 12;
    try run_app(std.testing.allocator);
    try std.testing.expectEqual(2, fake_driver.driver.devices_created);
    const count = calls.count;
    for (0..count) |call| {
        start_again();
        fake_driver.driver.loss = .device;
        fake_driver.driver.loss_at = 12;
        calls.fails_at = @intCast(call);
        const reported = if (run_app(std.testing.allocator)) |_| false else |_| true;
        try std.testing.expect(reported or calls.failed_while_closing or calls.failed == null or
            ignored_on_purpose());
        try expect_clean();
    }
}

/// A recovery waits for a device that is gone, and goes on whatever the answer is.
fn ignored_on_purpose() bool {
    for ([_][]const u8{ "vkDeviceWaitIdle", "vkWaitForFences" }) |name| {
        if (std.mem.eql(u8, name, calls.failed.?)) return true;
    }
    return false;
}

test "faults: a compositor that sends nonsense does not stop the app" {
    start_again();
    fake_wayland.compositor.hostile = true;
    try run_app(std.testing.allocator);
    try expect_clean();
    try std.testing.expect(fake_wayland.compositor.commit_count >= 6);
}

test {
    _ = @import("calls.zig");
}
