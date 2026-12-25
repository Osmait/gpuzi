//! Makes each call to C and to the GPU fail, one at a time. Every failure must come back as an
//! error, and leave nothing behind. Only a lost device or surface is different: the app has to
//! recover from it by itself.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const gpuzi = @import("gpuzi");
const fake_driver = @import("fake_driver.zig");
const fake_popups = @import("fake_popups.zig");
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

/// Whether an app whose swapchain or pipeline could not be created tries once more.
var retries = false;
var retried_count: u32 = 0;
/// Whether the app draws all the time, or only when it has to.
var wish: gpuzi.low.Wish = .animate;
/// As if another window drew with the same device.
var has_other_window = false;

/// The frames that had a time of the GPU, and those whose time was not the right one.
var timed_count: u32 = 0;
var mistimed_count: u32 = 0;

fn hear_times(times: gpuzi.Times) void {
    const gpu_ns = times.gpu_ns orelse return;
    timed_count += 1;
    if (gpu_ns != fake_driver.frame_ns) mistimed_count += 1;
}

fn may_try_again() bool {
    const names = [_][]const u8{
        "vkCreateSwapchainKHR",
        "vkGetSwapchainImagesKHR",
        "vkCreateImageView",
        "vkCreateSemaphore",
        "vkCreateFence",
        "vkCreateShaderModule",
        "vkCreateGraphicsPipelines",
    };
    for (names) |name| if (std.mem.eql(u8, name, calls.failed orelse return false)) return true;
    return false;
}

/// A window from opening to closing: six frames, with a change of size and one of scale.
fn run_app(allocator: std.mem.Allocator) anyerror!void {
    var app: gpuzi.App = undefined;
    var drawing: Drawing = .{ .wish = wish, .glyphs = &app.target.glyphs };
    const view: gpuzi.low.View = .{
        .context = &drawing,
        .draw = &Drawing.draw,
        .input = &Drawing.receive,
        .primitives_max = 4,
    };
    try app.init(allocator, .{
        .title = "faults",
        .app_id = "dev.gpuzi.faults",
        .limits = .{
            .glyphs = glyph_limits,
            .clipboard_bytes_max = 16,
        },
        .vulkan = .{ .loader = &fake_driver.loader },
        .in_threads = false,
        // So that the driver is asked for its times too.
        .on_frame = &hear_times,
    }, view);
    if (has_other_window) app.device.windows_count += 1;
    defer if (has_other_window) {
        has_other_window = false;
    };
    calls.running = true;
    const result = if (app.run()) |_| {} else |failure| retry: {
        if (!retries or !may_try_again()) break :retry failure;
        retried_count += 1;
        break :retry app.run();
    };
    calls.closing = true;
    if (has_other_window) app.device.windows_count -= 1;
    app.deinit();
    try result;
    // After a failure these would pass for the error that the app should have given.
    if (calls.failed != null) return;
    if (drawing.size_max > side_max) return error.AppGotTheWrongSize;
    if (fake_wayland.compositor.hostile or wish == .rest) return;
    if (drawing.count < 4) return error.AppDrewTooLittle;
    if (drawing.width_last != 450) return error.AppMissedTheSize;
    try std.testing.expectEqualSlices(gpuzi.testing.Input, &mouse_expected, drawing.heard_slice());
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

const place: gpuzi.testing.Point = .{ .x = 2.5, .y = 2.5 };

/// What the mouse of the fake compositor does, as the app should hear it.
const mouse_expected = [_]gpuzi.testing.Input{
    .{ .pointer_entered = place },
    .{ .pointer_moved = place },
    .{ .button_pressed = .left },
    .{ .button_released = .left },
    .{ .scrolled = place },
    .pointer_left,
    .{ .pointer_entered = place },
};

const Drawing = struct {
    heard: [16]gpuzi.testing.Input = undefined,
    heard_count: u32 = 0,
    count: u32 = 0,
    width_last: u32 = 0,
    size_max: u32 = 0,
    wish: gpuzi.low.Wish,
    glyphs: *gpu.Glyphs,

    fn draw(
        context: *anyopaque,
        frame: gpuzi.low.Frame,
        target: *gpuzi.low.Scene,
    ) error{SceneFull}!gpuzi.low.Wish {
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

    fn receive(context: *anyopaque, event: gpuzi.low.InputEvent) gpuzi.low.Reaction {
        const drawing: *Drawing = @ptrCast(@alignCast(context));
        if (drawing.heard_count < drawing.heard.len) {
            drawing.heard[drawing.heard_count] = event.input;
            drawing.heard_count += 1;
        }
        return .same;
    }

    fn heard_slice(drawing: *const Drawing) []const gpuzi.testing.Input {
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
    fake_popups.desk = .{};
    fake_typist.start_again();
    fake_system.start_again();
    fake_xkbcommon.alive = .initFill(0);
    descriptors_before = fake_system.open_descriptors();
}

fn expect_clean() !void {
    if (calls.misuse) |name| {
        std.debug.print("{?s} failed and {s} was used after its end\n", .{ calls.failed, name });
        return error.ObjectMisused;
    }
    // The other side of each pipe and of each socket is not of the app.
    fake_typist.start_again();
    fake_system.hang_up();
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

test "faults: the time of a frame is right with a counter of few bits, and there may be none" {
    for ([_]u32{ 36, 0 }) |bits| {
        start_again();
        timed_count = 0;
        mistimed_count = 0;
        fake_driver.driver.time_bits = bits;
        try run_app(std.testing.allocator);
        try expect_clean();
        try std.testing.expectEqual(bits > 0, timed_count > 0);
        try std.testing.expectEqual(bits > 0, fake_driver.driver.times_asked > 0);
        try std.testing.expectEqual(0, mistimed_count);
    }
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

test "faults: an app goes on after a swapchain or a pipeline that could not be created" {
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

/// A window with a popup as tall as the largest image.
fn draw_tall_popup(allocator: std.mem.Allocator) anyerror!void {
    var display: u32 = 0;
    var surfaces: [2]u32 = @splat(0);
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .in_threads = false,
    });
    defer device.deinit();
    const size: gpu.Size = .{ .width = 8, .height = 8 };
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surfaces[0],
        .size = size,
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    var started = (try window.start()).?;
    if (!try window.end_opening(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{});
    // Nothing is reserved for popups before the first one.
    const popup_frames = &window.renderer.?.popup_frames;
    for (popup_frames) |*frame| try std.testing.expectEqual(0, frame.instances.bytes.len);
    _ = try window.draw_popup(0, .{
        .surface = &surfaces[1],
        .size = .{ .width = 8, .height = fake_driver.image_side_max },
        .offset = .{ 0, 0 },
        .primitives = &.{},
    });
    try std.testing.expect(popup_frames[0].instances.bytes.len > 0);
    try std.testing.expectEqual(0, popup_frames[1].instances.bytes.len);
}

test "faults: an image larger than the device can draw is an error, and leaves nothing" {
    const allocator = std.testing.allocator;
    start_again();
    var ui: gpuzi.Ui = try .init(allocator, .{ .entities = &.{.of(Blank, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    ui.show(try ui.create(Blank, .{}));
    const side = fake_driver.image_side_max;
    for ([_]u32{ side / 2 + 1, side / 2 }) |height| {
        var app: gpuzi.ImageApp = undefined;
        const result = app.init(allocator, .{
            .size = .{ .width = 4, .height = height },
            .scale_120 = 240,
            .loader = &fake_driver.loader,
        }, ui.view());
        if (height > side / 2) {
            try std.testing.expectError(error.ImageTooLarge, result);
        } else {
            try result;
            app.deinit(allocator);
        }
        try expect_clean();
    }
}

const Blank = struct {
    state: struct {} = .{},

    const Context = gpuzi.Context(Blank);

    pub fn describe(_: *const Blank, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.leaf(.{ .style = .{ .grow = 1 } });
    }
};

test "faults: a popup may be as large as the device can draw" {
    start_again();
    try draw_tall_popup(std.testing.allocator);
    try expect_clean();
}

/// What a window shows, painted into a picture right after its frame.
fn paint_window(allocator: std.mem.Allocator) anyerror!void {
    var display: u32 = 0;
    var surface: u32 = 0;
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .in_threads = false,
    });
    defer device.deinit();
    const size: gpu.Size = .{ .width = 8, .height = 6 };
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surface,
        .size = size,
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    var is_open = true;
    defer if (is_open) window.deinit(allocator);
    var started = (try window.start()).?;
    if (!try window.end_opening(&started)) return error.DeviceLost;
    if (!try window.finish(started, white, &.{})) return error.DeviceLost;
    // The first one makes what the next ones use again.
    for (0..2) |_| {
        var picture = window.paint(white, &.{}) catch |failure| {
            // The next frame would draw with what is gone.
            const is_known = failure != error.DeviceLost or window.schedule.lost;
            return if (is_known) failure else error.WindowDoesNotKnow;
        };
        picture.deinit();
    }
    var picture = try window.paint(white, &.{});
    defer picture.deinit();
    calls.closing = true;
    window.deinit(allocator);
    is_open = false;
    // The images of a window have blue first here.
    const pixel = fake_driver.pixel;
    try std.testing.expectEqual(size, picture.size);
    try std.testing.expectEqual(size.width * size.height * 4, picture.bytes().len);
    for (0..size.width * size.height) |index| {
        const expected = [4]u8{ pixel[2], pixel[1], pixel[0], pixel[3] };
        try std.testing.expectEqual(expected, picture.bytes()[index * 4 ..][0..4].*);
    }
}

test "faults: a window is painted into a picture, and any call for it may fail" {
    try fail_each_call(&paint_window, 60);
}

test "faults: a window whose device is lost while it is painted knows it" {
    start_again();
    fake_driver.driver.loss = .device;
    try paint_window(std.testing.allocator);
    const count = fake_driver.driver.loss_calls;
    try std.testing.expect(count > 6);
    for (0..count) |call| {
        start_again();
        fake_driver.driver.loss = .device;
        fake_driver.driver.loss_at = @intCast(call);
        const result = paint_window(std.testing.allocator);
        try expect_clean();
        if (!calls.lost_while_closing) try std.testing.expectError(error.DeviceLost, result);
    }
}

/// Something that floats and is longer than any image, in both directions one after the other.
const Tall = struct {
    size: [2]f32,

    fn draw(
        _: *anyopaque,
        _: gpuzi.low.Frame,
        target: *gpuzi.low.Scene,
    ) error{SceneFull}!gpuzi.low.Wish {
        for (0..2) |_| try target.add_rectangle(.{ .bounds = bounds, .color = white });
        return .animate;
    }

    fn floats(context: *anyopaque, _: gpuzi.WindowIndex, written: *[4]gpuzi.low.Float) u32 {
        const tall: *const Tall = @ptrCast(@alignCast(context));
        const box: gpuzi.low.FloatBox = .{
            .x = 0,
            .y = 0,
            .width = tall.size[0],
            .height = tall.size[1],
        };
        written[0] = .{ .box = box, .first = 1, .count = 1 };
        return 1;
    }
};

test "faults: a popup shows no more than its image, which the device can draw" {
    const side = fake_driver.image_side_max;
    // More than the device can draw, and more than any window has.
    for ([_]f32{ side + 1, 3 * side }) |length| for (0..2) |axis| {
        start_again();
        var tall: Tall = .{ .size = .{ 8, 8 } };
        tall.size[axis] = length;
        var app: gpuzi.App = undefined;
        try app.init(std.testing.allocator, .{
            .title = "tall",
            .app_id = "dev.gpuzi.tall",
            .limits = .{ .glyphs = glyph_limits, .clipboard_bytes_max = 16 },
            .vulkan = .{ .loader = &fake_driver.loader },
            .in_threads = false,
        }, .{
            .context = &tall,
            .draw = &Tall.draw,
            .floats = &Tall.floats,
            .primitives_max = 4,
        });
        {
            defer app.deinit();
            try app.run();
            try std.testing.expectEqual(null, calls.misuse);
            const popup = fake_popups.desk.open_one(0).?;
            const surface = popup.xdg_surface.surface.?;
            const image = surface.image.?;
            // The last scale is one and a half. What is left is as large as it would be.
            const units = side * 2 / 3;
            try std.testing.expectEqual(units, surface.destination.?[axis]);
            try std.testing.expectEqual((units * 3 + 1) / 2, image[axis]);
            try std.testing.expectEqual(image, surface.part.?);
        }
        try expect_clean();
    };
}

test "faults: what floats over a bar is drawn inside where there are no windows" {
    start_again();
    fake_wayland.compositor.lacks = "xdg_wm_base";
    var tall: Tall = .{ .size = .{ 8, 8 } };
    var app: gpuzi.App = undefined;
    try app.init(std.testing.allocator, .{
        .title = "bar",
        .app_id = "dev.gpuzi.bar",
        .linux = .{ .layer = .{ .edge = .top, .size = .{ .width = 0, .height = 32 } } },
        .limits = .{ .glyphs = glyph_limits, .clipboard_bytes_max = 16 },
        .vulkan = .{ .loader = &fake_driver.loader },
        .in_threads = false,
    }, .{
        .context = &tall,
        .draw = &Tall.draw,
        .floats = &Tall.floats,
        .primitives_max = 4,
    });
    {
        defer app.deinit();
        try app.run();
        try std.testing.expectEqual(0, fake_popups.desk.popup_count);
        try std.testing.expect(fake_wayland.compositor.commit_count >= 6);
    }
    try expect_clean();
}

/// Draws a popup again and again while the compositor answers nothing, as when it is not seen.
fn draw_unseen_popup(allocator: std.mem.Allocator) !void {
    var display: u32 = 0;
    var surfaces: [2]u32 = @splat(0);
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .in_threads = false,
    });
    defer device.deinit();
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surfaces[0],
        .size = .{ .width = 8, .height = 8 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    var started = (try window.start()).?;
    if (!try window.end_opening(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{});
    try std.testing.expectEqual(!fake_driver.driver.has_only_fifo, window.can_show_popups());
    if (!window.can_show_popups()) return;
    const before = fake_driver.driver.present_count;
    for (0..8) |_| _ = try window.draw_popup(0, .{
        .surface = &surfaces[1],
        .size = .{ .width = 8, .height = 8 },
        .offset = .{ 0, 0 },
        .primitives = &.{},
    });
    try std.testing.expect(fake_driver.driver.present_count > before + 1);
}

/// A popup whose images are all taken for a while.
fn draw_late_popup(allocator: std.mem.Allocator) !void {
    var display: u32 = 0;
    var surfaces: [2]u32 = @splat(0);
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .in_threads = false,
    });
    defer device.deinit();
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surfaces[0],
        .size = .{ .width = 8, .height = 8 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    var started = (try window.start()).?;
    if (!try window.end_opening(&started)) return error.DeviceLost;
    try std.testing.expect(try window.finish(started, white, &.{}));
    const driver = &fake_driver.driver;
    driver.late_at = driver.window_calls;
    driver.late_count = 3;
    for (0..4) |step| {
        const is_drawn = try window.draw_popup(0, .{
            .surface = &surfaces[1],
            .size = .{ .width = 8, .height = 8 },
            .offset = .{ 0, 0 },
            .primitives = &.{},
        });
        try std.testing.expectEqual(step == 3, is_drawn);
    }
    try std.testing.expectEqual(0, driver.late_waits_count);
}

/// A window of X11, whose size changes while the app draws with the one before.
fn draw_in_x11(allocator: std.mem.Allocator) !void {
    var display: u32 = 0;
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .x11_visual = 33,
        .in_threads = false,
    });
    defer device.deinit();
    const driver = &fake_driver.driver;
    driver.window_size = .{ .width = 8, .height = 8 };
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = @ptrFromInt(0x40_0001),
        .size = .{ .width = 8, .height = 8 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    var started = (try window.start()).?;
    if (!try window.end_opening(&started)) return error.DeviceLost;
    try std.testing.expect(window.can_show_popups());
    try std.testing.expect(try window.finish(started, white, &.{}));
    window.taken();
    // The server made it larger, and the app has not heard it yet.
    driver.window_size.width = 12;
    driver.outdated_at = driver.window_calls;
    try std.testing.expectEqual(null, try window.start());
    try std.testing.expectEqual(null, try window.start());
    window.resize(.{ .width = 12, .height = 8 });
    started = (try window.start()).?;
    try std.testing.expect(try window.finish(started, white, &.{}));
}

test "faults: a window of X11 that changed its size is drawn when the app hears it" {
    start_again();
    fake_driver.driver.has_no_mailbox = true;
    try draw_in_x11(std.testing.allocator);
    try expect_clean();
}

test "faults: a popup without a free image is drawn as soon as there is one" {
    start_again();
    try draw_late_popup(std.testing.allocator);
    try expect_clean();
}

test "faults: a popup that nobody sees never stops the app" {
    for ([_]bool{ false, true }) |has_only_fifo| {
        start_again();
        fake_driver.driver.has_only_fifo = has_only_fifo;
        try draw_unseen_popup(std.testing.allocator);
        try std.testing.expectEqual(0, fake_driver.driver.waits_count);
        try expect_clean();
    }
}

/// A popup that draws more frames than images it has, changes its size, and then goes to another
/// surface, as when another menu opens in its place.
fn draw_popups(allocator: std.mem.Allocator) anyerror!void {
    var display: u32 = 0;
    var surfaces: [3]u32 = @splat(0);
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .in_threads = false,
    });
    defer device.deinit();
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surfaces[0],
        .size = .{ .width = 8, .height = 8 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    var started = (try window.start()).?;
    if (!try window.end_opening(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{});
    var content: scene.Scene = try .init(allocator, 4);
    defer content.deinit(allocator);
    try content.add_rectangle(.{ .bounds = bounds, .color = white });
    for (0..15) |step| _ = try window.draw_popup(0, .{
        .surface = &surfaces[if (step < 10) 1 else 2],
        .size = .{ .width = if (step < 5) 8 else 16, .height = 8 },
        .offset = .{ 0, 0 },
        .primitives = content.items(),
    });
    // From here on an error has nobody to go to.
    calls.closing = true;
}

/// A popup with another size in each frame, while its last image is still on the screen.
fn draw_changing_popup(allocator: std.mem.Allocator) anyerror!void {
    var display: u32 = 0;
    var surfaces: [2]u32 = @splat(0);
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .in_threads = false,
    });
    defer device.deinit();
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surfaces[0],
        .size = .{ .width = 8, .height = 8 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    var started = (try window.start()).?;
    if (!try window.end_opening(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{});
    for (0..9) |step| {
        const is_drawn = try window.draw_popup(0, .{
            .surface = &surfaces[1],
            .size = .{ .width = 8, .height = @intCast(8 + step / 2) },
            .offset = .{ 0, 0 },
            .primitives = &.{},
        });
        if (!is_drawn and calls.failed == null) return error.PopupNotDrawn;
    }
    calls.closing = true;
}

test "faults: the images of a popup that changes its size are not waited for" {
    start_again();
    fake_driver.driver.keeps_shown = true;
    try draw_changing_popup(std.testing.allocator);
    try std.testing.expectEqual(1 + 9, fake_driver.driver.present_count);
    try expect_clean();
}

test "faults: every call of a popup may fail" {
    try fail_each_call(&draw_popups, 150);
}

test "faults: a popup that changes at the wrong moment is drawn again" {
    start_again();
    try draw_popups(std.testing.allocator);
    const count = fake_driver.driver.window_calls;
    const present_count = fake_driver.driver.present_count;
    try std.testing.expectEqual(1 + 15, present_count);
    // The first two are of the window.
    for (2..count) |call| {
        start_again();
        fake_driver.driver.outdated_at = @intCast(call);
        try draw_popups(std.testing.allocator);
        try std.testing.expectEqual(present_count - 1, fake_driver.driver.present_count);
        try expect_clean();
    }
}

/// The images of a window are made again twice with the same size, while its commands are kept for
/// each image. So the last ones have the handles of the first ones.
fn draw_with_other_images(allocator: std.mem.Allocator) !void {
    var display: u32 = 0;
    var surface: u32 = 0;
    var device: gpu.Device = undefined;
    device.prepare(.{
        .loader = &fake_driver.loader,
        .display = &display,
        .in_threads = false,
    });
    defer device.deinit();
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surface,
        .size = .{ .width = 8, .height = 8 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    const driver = &fake_driver.driver;
    for (0..48) |step| {
        if (step == 16 or step == 32) driver.outdated_at = driver.window_calls;
        var started = try window.start() orelse continue;
        if (!try window.end_opening(&started)) return error.DeviceLost;
        _ = try window.finish(started, white, &.{});
        window.taken();
        _ = try window.check();
    }
    try std.testing.expect(driver.present_count > 40);
    // Three swapchains with three images each.
    try std.testing.expectEqual(9, driver.images_count);
}

test "faults: commands that were recorded for an image are never sent for another one" {
    start_again();
    try draw_with_other_images(std.testing.allocator);
    try expect_clean();
}

test "faults: a window whose driver may wait only draws what the compositor asked for" {
    start_again();
    fake_driver.driver.has_only_fifo = true;
    try run_app(std.testing.allocator);
    try std.testing.expect(fake_driver.driver.present_count > 1);
    try std.testing.expectEqual(0, fake_driver.driver.waits_count);
    try expect_clean();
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
    // After the change of size its images have room, so the compositor is told what to show.
    try std.testing.expect(fake_wayland.compositor.part_count > 0);
    for (0..count) |call| {
        start_again();
        fake_driver.driver.outdated_at = @intCast(call);
        try run_app(std.testing.allocator);
        try expect_clean();
    }
}

test "faults: a compositor that gives no image for a moment does not end the app" {
    start_again();
    try run_app(std.testing.allocator);
    const count = fake_driver.driver.window_calls;
    var late_waits_count: u32 = 0;
    for (0..count) |call| {
        start_again();
        fake_driver.driver.late_at = @intCast(call);
        fake_driver.driver.late_count = 3;
        try run_app(std.testing.allocator);
        try std.testing.expectEqual(1, fake_driver.driver.devices_created);
        // Only the first time stops the app, and the others only ask.
        try std.testing.expect(fake_driver.driver.late_waits_count <= 1);
        late_waits_count += fake_driver.driver.late_waits_count;
        try expect_clean();
    }
    try std.testing.expect(late_waits_count > 4);
}

test "faults: with the memory of the GPU full, that of the computer is used" {
    start_again();
    fake_driver.driver.first_memory_is_full = true;
    try run_app(std.testing.allocator);
    try expect_clean();
}

test "faults: an image that comes back and never ends its presentation counts as lost" {
    start_again();
    fake_driver.driver.presents_end_late = true;
    try run_app(std.testing.allocator);
    try expect_clean();
    const count = fake_driver.driver.stuck_calls;
    var recovered_count: u32 = 0;
    for (0..count) |call| {
        start_again();
        fake_driver.driver.presents_end_late = true;
        fake_driver.driver.stuck_at = @intCast(call);
        try run_app(std.testing.allocator);
        try expect_clean();
        recovered_count += fake_driver.driver.devices_created - 1;
    }
    try std.testing.expect(recovered_count > 0);
}

test "faults: a GPU that does not end the work of a popup counts as lost" {
    start_again();
    try draw_popups(std.testing.allocator);
    const count = fake_driver.driver.stuck_calls;
    try std.testing.expect(count > 4);
    for (0..count) |call| {
        start_again();
        fake_driver.driver.stuck_at = @intCast(call);
        try draw_popups(std.testing.allocator);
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
            try std.testing.expectError(error.DeviceLost, result);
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
    for ([_]gpuzi.low.Wish{ .animate, .rest }) |each| {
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

test "faults: a device that is lost while two windows draw with it is an error" {
    for (1..20) |call| {
        start_again();
        has_other_window = true;
        fake_driver.driver.loss = .device;
        fake_driver.driver.loss_at = @intCast(call);
        fake_wayland.compositor.commits_before_close = std.math.maxInt(u32);
        try std.testing.expectError(error.DeviceLost, run_app(std.testing.allocator));
        try expect_clean();
    }
}

test "faults: of two devices, the one that cannot show windows is not chosen" {
    start_again();
    fake_driver.driver.has_unfit_device = true;
    // Nothing is created from the other one, or its owner would not be alive.
    try run_app(std.testing.allocator);
    try expect_clean();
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
                try std.testing.expectEqual(error.DeviceLost, failure);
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

/// The screen of the bar. Null takes any.
var bar_output: ?[]const u8 = null;

/// What a bar hears besides its surface.
const Ears = struct {
    channels: *gpuzi.Channels,
    heard: [32]u8 = undefined,
    size: u32 = 0,
    closed_count: u32 = 0,
    time_count: u32 = 0,
    draw_count: u32 = 0,
    size_max: u32 = 0,

    fn draw(
        context: *anyopaque,
        frame: gpuzi.low.Frame,
        target: *gpuzi.low.Scene,
    ) error{SceneFull}!gpuzi.low.Wish {
        const ears: *Ears = @ptrCast(@alignCast(context));
        ears.draw_count += 1;
        const size = frame.geometry.size;
        ears.size_max = @max(ears.size_max, size.width, size.height);
        try target.add_rectangle(.{ .bounds = bounds, .color = white });
        return .animate;
    }

    fn hear(context: *anyopaque, message: gpuzi.low.Message) gpuzi.low.Reaction {
        const ears: *Ears = @ptrCast(@alignCast(context));
        if (!ears.channels.hear(message)) return .same;
        switch (message.what) {
            .line => {
                @memcpy(ears.heard[ears.size..][0..message.bytes.len], message.bytes);
                ears.size += @intCast(message.bytes.len);
                // It may have hung up already, and then this goes nowhere.
                ears.channels.send(.of(0), "thanks");
            },
            .lost => {},
            .closed => ears.closed_count += 1,
        }
        return .same;
    }

    fn tell_time(context: *anyopaque, _: u64) gpuzi.low.Reaction {
        const ears: *Ears = @ptrCast(@alignCast(context));
        ears.time_count += 1;
        return .same;
    }
};

/// A bar from opening to closing, with the time of day and another program.
fn run_bar(allocator: std.mem.Allocator) anyerror!void {
    var sources: gpuzi.low.Sources = try .init(allocator, .{
        .time_of_day = true,
        .channels = &.{32},
    });
    defer sources.deinit(allocator);
    var ears: Ears = .{ .channels = &sources.channels };
    sources.channels.open(.of(0), "program", .lines);
    var app: gpuzi.App = undefined;
    try app.init(allocator, .{
        .title = "bar",
        .app_id = "dev.gpuzi.bar",
        .linux = .{ .layer = .{
            .edge = .bottom,
            .size = .{ .width = 0, .height = 32 },
            .reserved = 40,
            .depth = .overlay,
            .keyboard = .on_demand,
            .output = bar_output,
        } },
        .limits = .{
            .glyphs = glyph_limits,
            .clipboard_bytes_max = 16,
        },
        .vulkan = .{ .loader = &fake_driver.loader },
        .in_threads = false,
    }, .{
        .context = &ears,
        .draw = &Ears.draw,
        .sources = &sources,
        .message = &Ears.hear,
        .time_of_day = &Ears.tell_time,
        .primitives_max = 4,
    });
    calls.running = true;
    const result = app.run();
    calls.closing = true;
    app.deinit();
    try result;
    // Whatever happened with the other program, the app hears the end, and only once.
    try std.testing.expectEqual(1, ears.closed_count);
    // Twice when the test runs across the minute.
    try std.testing.expect(ears.time_count >= 1);
    if (ears.size_max > side_max) return error.AppGotTheWrongSize;
    if (calls.failed != null) return;
    try std.testing.expectEqualStrings("hellogoodbye", ears.heard[0..ears.size]);
    if (fake_wayland.compositor.hostile) return;
    if (ears.draw_count < 4) return error.AppDrewTooLittle;
    const bottom_left_right = 2 | 4 | 8;
    const asked: fake_wayland.LayerAsked = .{
        .depth = 3,
        .has_output = bar_output != null,
        .width = 0,
        .height = 32,
        .anchor = bottom_left_right,
        .reserved = 40,
        .keyboard = 2,
        .acknowledged = 8,
    };
    try std.testing.expectEqual(asked, fake_wayland.compositor.layer);
    if (std.mem.eql(u8, fake_wayland.compositor.lacks, "xdg_wm_base")) return;
    // The first window is a layer, and the compositor still knows that the app is alive.
    try std.testing.expect(fake_wayland.compositor.ping > 1);
    try std.testing.expectEqual(fake_wayland.compositor.ping, fake_wayland.compositor.pong);
}

/// A program that goes away is something that the app hears, and not an error.
fn is_heard_instead() bool {
    for ([_][]const u8{ "socket", "connect", "send", "recv" }) |name| {
        if (std.mem.eql(u8, name, calls.failed.?)) return true;
    }
    return false;
}

test "faults: every call of a bar may fail, and another program never stops it" {
    defer bar_output = null;
    for ([_]?[]const u8{ null, fake_wayland.output_name }) |output| {
        bar_output = output;
        start_again();
        try run_bar(std.testing.allocator);
        try expect_clean();
        const count = calls.count;
        try std.testing.expect(count >= 100);
        var heard_count: u32 = 0;
        for (0..count) |call| {
            start_again();
            calls.fails_at = @intCast(call);
            const result = run_bar(std.testing.allocator);
            try expect_clean();
            // The minute changed in one of the two and not in the other, which is a read more.
            if (calls.failed == null) {
                try result;
                try std.testing.expect(call + 8 >= count);
                continue;
            }
            if (is_heard_instead()) {
                heard_count += 1;
                try result;
                continue;
            }
            if (calls.failed_while_closing or typing.is_tolerated(calls.failed.?)) continue;
            const reported = if (result) |_| false else |_| true;
            if (reported) continue;
            std.debug.print("{?s} failed and nobody noticed\n", .{calls.failed});
            return error.FailureIgnored;
        }
        // One of each, and several reads.
        try std.testing.expect(heard_count >= 6);
    }
}

test "faults: every allocation of a bar may fail" {
    const attempt = struct {
        fn run(allocator: std.mem.Allocator) !void {
            start_again();
            try run_bar(allocator);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, attempt.run, .{});
}

test "faults: a compositor without layers, without the screen or that closes at once says so" {
    const Case = struct {
        lacks: []const u8 = "",
        output: ?[]const u8 = null,
        closes: bool = false,
        failure: anyerror,
    };
    defer bar_output = null;
    for ([_]Case{
        .{ .lacks = "zwlr_layer_shell_v1", .failure = error.LayerShellMissing },
        .{ .output = "OTHER-1", .failure = error.OutputMissing },
        .{ .output = "", .failure = error.OutputMissing },
        .{ .lacks = "wl_output", .output = "FAKE-1", .failure = error.OutputMissing },
        .{ .lacks = "wl_compositor", .failure = error.NoDesktop },
        .{ .closes = true, .failure = error.WindowRefused },
    }) |case| {
        start_again();
        fake_wayland.compositor.lacks = case.lacks;
        fake_wayland.compositor.closes_at_once = case.closes;
        bar_output = case.output;
        try std.testing.expectError(case.failure, run_bar(std.testing.allocator));
        try expect_clean();
    }
    // A bar does not need what only windows use.
    start_again();
    bar_output = null;
    fake_wayland.compositor.lacks = "xdg_wm_base";
    try run_bar(std.testing.allocator);
    try expect_clean();
}

test "faults: a window says that time has passed, at the moment and not before" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "bar",
        .app_id = "dev.gpuzi.bar",
        .size = .{ .width = 8, .height = 8 },
    });
    defer window.deinit();
    const deadline_ns = platform.now_ns() + 50 * std.time.ns_per_ms;
    // The compositor of this test always has something to read, so nothing here sleeps.
    const passed_ns = passed: for (0..calls_for_a_moment) |_| {
        try window.wait(.{ .deadline_ns = deadline_ns });
        while (queue.pop()) |entry| if (entry.event == .time_passed) break :passed entry.time_ns;
    } else return error.TimeStoodStill;
    try std.testing.expect(passed_ns >= deadline_ns);
    for (0..10) |_| try window.wait(.{});
    while (queue.pop()) |entry| try std.testing.expect(entry.event != .time_passed);
}

test "faults: a popup never goes while one that opened later is there" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "menus",
        .app_id = "dev.gpuzi.menus",
        .size = .{ .width = 90, .height = 90 },
    });
    {
        defer window.deinit();
        try std.testing.expect(try is_told_size(&window));
        const wide: platform.PopupBox = .{ .x = 5, .y = 5, .width = 30, .height = 9 };
        var tall = wide;
        tall.height = 30;
        for ([_][]const platform.PopupBox{
            &.{ wide, tall, wide },
            &.{ wide, tall },
            // Only the first one changes, and only the last one.
            &.{ tall, tall },
            &.{ tall, wide },
            &.{wide},
            &.{},
            &.{ wide, tall, wide },
        }) |boxes| {
            try window.show_popups(.main, boxes);
            var count: u32 = 0;
            for (fake_wayland.compositor.proxies) |proxy| {
                count += @intFromBool(proxy.alive and std.mem.eql(u8, proxy.name, "xdg_popup"));
            }
            try std.testing.expectEqual(boxes.len, count);
        }
    }
    try std.testing.expectEqual(null, calls.misuse);
}

test "faults: a popup is asked for where its float is, as far as it still touches its window" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "bar",
        .app_id = "dev.gpuzi.bar",
        .size = .{ .width = 90, .height = 90 },
    });
    {
        defer window.deinit();
        try std.testing.expect(try is_told_size(&window));
        fake_popups.desk.window = .{ 90, 90 };
        // Inside, on the last row, just under it, with a gap, beyond both edges, and before each
        // of the first ones. With only a corner in common they would not touch.
        for ([_][2][2]i32{
            .{ .{ 5, 7 }, .{ 5, 7 } },
            .{ .{ 5, 89 }, .{ 5, 89 } },
            .{ .{ 5, 90 }, .{ 5, 90 } },
            .{ .{ 5, 94 }, .{ 5, 90 } },
            .{ .{ 94, 5 }, .{ 90, 5 } },
            .{ .{ 120, 200 }, .{ 89, 90 } },
            .{ .{ -30, 7 }, .{ -30, 7 } },
            .{ .{ -34, 7 }, .{ -30, 7 } },
            .{ .{ -12, -40 }, .{ -12, -9 } },
            .{ .{ -40, -40 }, .{ -29, -9 } },
        }) |case| {
            const corner, const touching = case;
            const box: platform.PopupBox = .{
                .x = @floatFromInt(corner[0]),
                .y = @floatFromInt(corner[1]),
                .width = 30,
                .height = 9,
            };
            try window.show_popups(.main, &.{box});
            const popup = fake_popups.desk.open_one(0).?;
            try std.testing.expectEqual(touching, popup.place);
            try std.testing.expectEqual([2]i32{ 30, 9 }, popup.size);
            try window.wait(.{});
            try std.testing.expect(window.popup_state(.main, 0) == .ready);
        }
    }
    try std.testing.expectEqual(null, calls.misuse);
}

/// What a tooltip shows, without letters.
const Note = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Note, _: *const gpuzi.Context(Note), builder: *gpuzi.Builder) !void {
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 40 }, .height = .{ .points = 20 } },
            .fill = white,
        });
    }
};

/// The view of a window is as large as the window, so what is smaller goes in here.
const Corner = struct {
    state: struct { view: stdx.Handle },

    pub fn describe(
        corner: *const Corner,
        _: *const gpuzi.Context(Corner),
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = corner.state.view });
        builder.close();
    }
};

/// A tooltip around something of 50 by 50, over which the pointer rests from the start. How many
/// popups were opened until nothing happened for a while. It has to be seen at `top`.
fn run_tooltip(allocator: std.mem.Allocator, top: i32) !u32 {
    fake_popups.desk.pointer = .{ 10, 45 };
    // One that blinks has to end too.
    fake_wayland.compositor.commits_before_close = 30;
    var ui: gpuzi.Ui = try .init(allocator, .{
        .entities = &.{ .of(Corner, 1), .of(gpuzi.Tooltip, 1), .of(Note, 2) },
        .limits = .{ .primitives = 16 },
        .fonts = null,
    });
    defer ui.deinit(allocator);
    const tooltip = try ui.create(gpuzi.Tooltip, .{ .data = .{
        .content = (try ui.create(Note, .{})).view(),
        .view = (try ui.create(Note, .{})).view(),
        .wait_ns = 20 * std.time.ns_per_ms,
        .style = .{ .width = .{ .points = 50 }, .height = .{ .points = 50 } },
    } });
    ui.show(try ui.create(Corner, .{ .state = .{ .view = tooltip.view() } }));
    var app: gpuzi.App = undefined;
    try app.init(allocator, .{
        .title = "tooltip",
        .app_id = "dev.gpuzi.tooltip",
        .limits = .{ .glyphs = glyph_limits, .clipboard_bytes_max = 16 },
        .vulkan = .{ .loader = &fake_driver.loader },
        .in_threads = false,
    }, ui.view());
    defer app.deinit();
    try app.run();
    if (fake_popups.desk.popup_count > 1) return fake_popups.desk.popup_count;
    const popup = fake_popups.desk.open_one(0) orelse return error.TooltipClosed;
    try std.testing.expect(popup.is_seen);
    try std.testing.expectEqual(top, popup.place[1]);
    return 1;
}

test "faults: a tooltip that the desktop moves under the pointer stays open" {
    // Under what it is about, or as far down as there is room.
    for ([_]?i32{ null, 56 }, [_]i32{ 54, 56 - 20 }) |bottom, top| {
        start_again();
        fake_popups.desk.bottom = bottom;
        try std.testing.expectEqual(1, try run_tooltip(std.testing.allocator, top));
        try expect_clean();
    }
}

test "faults: the tooltip of what ends where its window ends is seen beside the window" {
    start_again();
    fake_wayland.compositor.width_later = 52;
    fake_popups.desk.window = .{ 52, 52 };
    // It would be at 54, and the desktop closes what is apart from the window.
    try std.testing.expectEqual(1, try run_tooltip(std.testing.allocator, 52));
    try expect_clean();
}

/// Shows an image in the first popup, as the loop does, and says whether the pointer is in it.
fn is_pointer_in_popup(window: *platform.Window, boxes: []const platform.PopupBox) !bool {
    try window.show_popups(.main, boxes);
    try window.wait(.{});
    const surface = window.popup_state(.main, 0).ready;
    const size: platform.Size = .{ .width = 30, .height = 9 };
    window.prepare_popup(.main, 0, .{ .drawn = size, .size = size });
    fake_wayland.show(surface, .{ size.width, size.height });
    try window.wait(.{});
    return @as(?*anyopaque, fake_popups.desk.over.?) == surface;
}

test "faults: a popup lets the pointer through only while its box says so" {
    start_again();
    const allocator = std.testing.allocator;
    const desk = &fake_popups.desk;
    desk.pointer = .{ 10, 10 };
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "menus",
        .app_id = "dev.gpuzi.menus",
        .size = .{ .width = 90, .height = 90 },
    });
    {
        defer window.deinit();
        try std.testing.expect(try is_told_size(&window));
        const menu: platform.PopupBox = .{ .x = 5, .y = 5, .width = 30, .height = 9 };
        var text = menu;
        text.takes_input = false;
        try std.testing.expect(!try is_pointer_in_popup(&window, &.{text}));
        const surface = desk.open_one(0).?.xdg_surface.surface;
        // A menu in the same surface.
        try window.show_popups(.main, &.{});
        try std.testing.expect(try is_pointer_in_popup(&window, &.{menu}));
        try std.testing.expectEqual(surface, desk.open_one(0).?.xdg_surface.surface);
        try std.testing.expectEqual(2, desk.popup_count);
        // What is shown may change what it answers, and the popup stays where it is.
        try std.testing.expect(!try is_pointer_in_popup(&window, &.{text}));
        try std.testing.expect(try is_pointer_in_popup(&window, &.{menu}));
        try std.testing.expectEqual(2, desk.popup_count);
    }
    try std.testing.expectEqual(null, calls.misuse);
}

/// Shows an image in each popup that may have one, as the loop does.
fn show_in_popups(
    window: *platform.Window,
    which: gpuzi.WindowIndex,
    boxes: []const platform.PopupBox,
) !void {
    try window.show_popups(which, boxes);
    for (boxes, 0..) |box, index| {
        const surface = switch (window.popup_state(which, @intCast(index))) {
            .ready => |surface| surface,
            .waiting => continue,
            .none => return error.PopupGone,
        };
        const size = box.size();
        window.prepare_popup(which, @intCast(index), .{ .drawn = size, .size = size });
        fake_wayland.show(surface, .{ size.width, size.height });
    }
    try window.wait(.{});
}

test "faults: a popup that changes its box moves there, and is seen all the time" {
    // The second one is too old for that, and opens them again.
    for ([_]u32{ 3, 2 }) |version| {
        start_again();
        const desk = &fake_popups.desk;
        fake_wayland.compositor.version = version;
        desk.pointer = .{ 10, 20 };
        const allocator = std.testing.allocator;
        var queue: platform.EventQueue = try .init(allocator, 64);
        defer queue.deinit(allocator);
        var window: platform.Window = undefined;
        try window.init(&queue, .{
            .title = "menus",
            .app_id = "dev.gpuzi.menus",
            .size = .{ .width = 90, .height = 90 },
        });
        {
            defer window.deinit();
            try std.testing.expect(try is_told_size(&window));
            const menu: platform.PopupBox = .{ .x = 5, .y = 5, .width = 30, .height = 30 };
            const submenu: platform.PopupBox = .{ .x = 35, .y = 9, .width = 20, .height = 9 };
            for (0..2) |_| try show_in_popups(&window, .main, &.{ menu, submenu });
            try std.testing.expectEqual(2, desk.popup_count);
            // Lower, shorter, and both. The menu under the submenu goes first.
            for ([_][2]f32{ .{ 9, 30 }, .{ 9, 14 }, .{ 11, 40 } }) |change| {
                var moved = menu;
                moved.y = change[0];
                moved.height = change[1];
                for (0..2) |_| {
                    try show_in_popups(&window, .main, &.{ moved, submenu });
                    if (version < 3) continue;
                    for (0..2) |number| {
                        try std.testing.expect(desk.open_one(@intCast(number)).?.is_seen);
                    }
                }
                const popup = desk.open_one(0).?;
                const top: i32 = @intFromFloat(change[0]);
                try std.testing.expectEqual([2]i32{ 5, top }, popup.place);
                try std.testing.expectEqual(moved.size().height, @as(u32, @intCast(popup.size[1])));
                // The pointer rests, so the app must not hear that it moved.
                const point = queue.state.pointer.?;
                try std.testing.expectEqual(platform.Point{ .x = 10, .y = 20 }, point);
                while (queue.pop()) |_| {}
            }
            const opened: u32 = if (version < 3) 2 * 4 else 2;
            try std.testing.expectEqual(opened, desk.popup_count);
        }
        try std.testing.expectEqual(null, calls.misuse);
    }
}

test "faults: what does not fit in the socket leaves as soon as there is room" {
    start_again();
    const compositor = &fake_wayland.compositor;
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "crowded",
        .app_id = "dev.gpuzi.crowded",
        .size = .{ .width = 90, .height = 90 },
    });
    defer window.deinit();
    // The app sleeps until somebody speaks, and not whenever it could write.
    try window.wait(.{});
    try std.testing.expectEqual(null, fake_system.system.written_to);
    compositor.is_full = true;
    for (0..2) |_| {
        try window.wait(.{});
        try std.testing.expectEqual(compositor.descriptor, fake_system.system.written_to);
    }
    compositor.is_full = false;
    try window.wait(.{});
    try std.testing.expectEqual(null, fake_system.system.written_to);
}

/// A mouse and a keyboard whose events say which one they are.
const Hands = struct {
    const left = 0x110;
    const right = 0x111;

    fn plug(capabilities: u32) void {
        fake_wayland.send(fake_wayland.find("wl_seat").?, 0, &.{.{ .number = capabilities }});
    }

    fn click(serial: u32, button: u32, is_down: bool) void {
        fake_wayland.send(fake_wayland.find("wl_pointer").?, 3, &.{
            .{ .number = serial },
            .{ .number = 0 },
            .{ .number = button },
            .{ .number = @intFromBool(is_down) },
        });
    }

    fn write(serial: u32) void {
        for ([_]u32{ 1, 0 }) |state| fake_wayland.send(fake_wayland.find("wl_keyboard").?, 3, &.{
            .{ .number = serial }, .{ .number = 0 }, .{ .number = 30 }, .{ .number = state },
        });
    }

    fn leave() void {
        const pointer = fake_wayland.find("wl_pointer").?;
        fake_wayland.send(pointer, 1, &.{ .{ .number = 0 }, .{ .pointer = pointer } });
    }

    fn expect_grab(window: *platform.Window, serial: u32) !void {
        for ([_]stdx.WindowCommand{ .move, .{ .pull = .left } }) |command| {
            fake_wayland.compositor.grab_serial = null;
            window.control(.main, command);
            try std.testing.expectEqual(serial, fake_wayland.compositor.grab_serial);
        }
    }
};

test "faults: a window is moved with the press that is held, whatever came after it" {
    start_again();
    // Nobody else touches anything.
    fake_typist.typist = .{ .writes = true, .turn = fake_typist.turns };
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "moved",
        .app_id = "dev.gpuzi.moved",
        .size = .{ .width = 90, .height = 90 },
    });
    defer window.deinit();
    const mouse = 1;
    const keyboard = 2;
    Hands.plug(mouse | keyboard);
    Hands.click(10, Hands.left, true);
    Hands.write(11);
    try Hands.expect_grab(&window, 10);
    // Another button changes nothing while the first one is down.
    Hands.click(12, Hands.right, true);
    try Hands.expect_grab(&window, 10);
    Hands.click(13, Hands.right, false);
    try Hands.expect_grab(&window, 10);
    // With nothing held the last thing that was done is the best proof that there is.
    Hands.click(14, Hands.left, false);
    try Hands.expect_grab(&window, 14);
    // The first one may also go up first.
    Hands.click(15, Hands.left, true);
    Hands.click(16, Hands.right, true);
    Hands.click(17, Hands.left, false);
    try Hands.expect_grab(&window, 15);
    Hands.click(18, Hands.right, false);
    // What was held when the pointer left, or when the mouse was unplugged, is not any more.
    Hands.click(20, Hands.left, true);
    Hands.leave();
    Hands.write(21);
    try Hands.expect_grab(&window, 21);
    Hands.click(22, Hands.left, true);
    Hands.plug(keyboard);
    Hands.write(23);
    try Hands.expect_grab(&window, 23);
    Hands.plug(mouse | keyboard);
    Hands.click(24, Hands.right, true);
    Hands.click(25, Hands.right, false);
    Hands.write(26);
    try Hands.expect_grab(&window, 26);
}

fn is_told_size(window: *platform.Window) !bool {
    try window.wait(.{});
    var told = false;
    while (window.wayland.queue.pop()) |entry| told = told or entry.event == .geometry;
    return told;
}

test "faults: a configuration with the same size is answered at once, and nothing is drawn" {
    start_again();
    const compositor = &fake_wayland.compositor;
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "bar",
        .app_id = "dev.gpuzi.bar",
        .size = .{ .width = 8, .height = 8 },
        .layer = .{ .size = .{ .width = 8, .height = 8 } },
    });
    defer window.deinit();
    // The first one waits for the first frame, also when the app knew the size.
    try std.testing.expect(try is_told_size(&window));
    compositor.configures = true;
    try std.testing.expect(!try is_told_size(&window));
    try std.testing.expectEqual(0, compositor.layer.acknowledged);
    try window.prepare_commit(.main, .{ .width = 8, .height = 8 });
    try std.testing.expect(compositor.layer.acknowledged > 0);

    // The compositor changes the size after that frame, and then says the same again. Only the
    // next frame has the new one, so the answer waits for it.
    compositor.layer.acknowledged = 0;
    window.commit(.main);
    try std.testing.expect(try is_told_size(&window));
    compositor.configures = true;
    try std.testing.expect(!try is_told_size(&window));
    try std.testing.expectEqual(0, compositor.layer.acknowledged);
    try window.prepare_commit(.main, .{ .width = 8, .height = 8 });
    try std.testing.expect(compositor.layer.acknowledged > 0);
    window.commit(.main);

    compositor.layer.acknowledged = 0;
    compositor.configures = true;
    try std.testing.expect(!try is_told_size(&window));
    try std.testing.expect(compositor.layer.acknowledged > 0);
}

/// Waits once, and returns the time of day that came.
fn hear_time(window: *platform.Window, sources: *platform.Sources) !i64 {
    try window.wait(.{ .sources = sources });
    var told: ?i64 = null;
    while (window.wayland.queue.pop()) |entry| switch (entry.event) {
        .time_of_day => |seconds| told = @intCast(seconds),
        else => {},
    };
    return told orelse error.TimeNotTold;
}

fn real_seconds() i64 {
    var time: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.REALTIME, &time);
    return time.sec;
}

/// The alarm is for the end of this minute, or of the one before if it has just ended.
fn expect_alarm_soon() !void {
    const left_s = fake_system.system.alarm_s - real_seconds();
    try std.testing.expect(left_s >= 0);
    try std.testing.expect(left_s <= std.time.s_per_min);
}

const ClockCase = struct {
    /// How many alarms in a row find that somebody set the clock.
    sets: u32,
    step_s: i64 = 0,
    /// Whether the kernel says it.
    is_told: bool = true,
    /// Whether the alarm is right in the end.
    is_calm: bool,
};

test "faults: whoever sets the clock while the alarm is set does not stop the time" {
    const always = std.math.maxInt(u32);
    // More than any time zone, so that the time which is told shows it.
    const back_s = -2 * std.time.s_per_day;
    for ([_]ClockCase{
        .{ .sets = 1, .step_s = back_s, .is_calm = true },
        .{ .sets = 1, .step_s = back_s, .is_told = false, .is_calm = true },
        .{ .sets = always, .is_calm = false },
        .{ .sets = always, .step_s = back_s, .is_calm = false },
    }) |case| {
        start_again();
        try expect_time_told(case);
        try expect_clean();
    }
}

fn expect_time_told(case: ClockCase) !void {
    const allocator = std.testing.allocator;
    var sources: platform.Sources = try .init(allocator, .{ .time_of_day = true });
    defer sources.deinit(allocator);
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    queue.want(sources.wanted());
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "bar",
        .app_id = "dev.gpuzi.bar",
        .size = .{ .width = 8, .height = 8 },
    });
    defer window.deinit();
    fake_system.system.clock_sets = case.sets;
    fake_system.system.clock_step_s = case.step_s;
    fake_system.system.is_clock_set_told = case.is_told;
    const told = try hear_time(&window, &sources);
    try std.testing.expect(@abs(told - real_seconds()) < std.time.s_per_day);
    // An alarm that may be wrong is not left alone: the next wait does not sleep.
    try std.testing.expectEqual(!case.is_calm, sources.is_behind());
    if (case.is_calm or case.step_s == 0) try expect_alarm_soon();
    if (case.is_calm) return;
    fake_system.system.clock_sets = 0;
    _ = try hear_time(&window, &sources);
    try std.testing.expect(!sources.is_behind());
    try expect_alarm_soon();
}

test "faults: a bar lives on while somebody sets the clock all the time" {
    start_again();
    fake_system.system.clock_sets = std.math.maxInt(u32);
    try run_bar(std.testing.allocator);
    try expect_clean();
}

/// Each question for the time takes a millisecond, and each wait asks at least once.
const calls_for_a_moment = 60;

test "faults: sizes that make no sense do not stop a bar" {
    start_again();
    fake_wayland.compositor.hostile = true;
    try run_bar(std.testing.allocator);
    try expect_clean();
    try std.testing.expect(fake_wayland.compositor.commit_count >= 6);
}

/// So many boxes the first time, and one from then on.
const Crowd = struct {
    const Context = gpuzi.Context(Crowd);

    state: struct { count: u32 },

    pub fn describe(crowd: *const Crowd, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{});
        for (0..crowd.state.count) |_| try builder.leaf(.{});
        builder.close();
    }
};

test "faults: the system hears of small pages, and of the memory that a long description leaves" {
    const allocator = std.testing.allocator;
    const system = &fake_system.system;
    start_again();
    var ui: gpuzi.Ui = try .init(allocator, .{ .entities = &.{.of(Crowd, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    // Nearly everything that it reserves is in large pieces.
    try std.testing.expect(system.small_bytes > 4 << 20);
    const crowd = try ui.create(Crowd, .{ .state = .{ .count = 12_000 } });
    ui.show(crowd);
    var app: gpuzi.testing.HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    for (0..64) |step| {
        try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
        try std.testing.expect(step > 8 or system.returned_bytes == 0);
        var lease = ui.lease(crowd).?;
        defer lease.release();
        lease.value.state.count = 1;
        lease.context.notify();
    }
    try std.testing.expect(system.returned_bytes > 1 << 20);
}

test {
    _ = @import("calls.zig");
}

const last_window: gpuzi.WindowIndex = .of(platform.windows_max - 1);
const panel: stdx.Layer = .{
    .edge = .bottom,
    .size = .{ .width = 40, .height = 8 },
    .reserved = 8,
    .depth = .bottom,
    .output = fake_wayland.output_name,
};

/// A window of the usual ones, and a panel that lets the clicks through as the last one.
fn open_panel(window: *platform.Window, queue: *platform.EventQueue) !void {
    try window.init(queue, .{
        .title = "editor",
        .app_id = "dev.gpuzi.editor",
        .size = .{ .width = 90, .height = 90 },
    });
    errdefer window.deinit();
    fake_wayland.compositor.configures = true;
    try window.open(last_window, .{
        .title = "panel",
        .app_id = "dev.gpuzi.editor",
        .size = .{ .width = 40, .height = 8 },
        .layer = panel,
        .takes_input = false,
    });
}

fn run_panel(allocator: std.mem.Allocator) anyerror!void {
    var queue: platform.EventQueue = try .init(allocator, 512);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try open_panel(&window, &queue);
    window.close_window(last_window);
    window.deinit();
}

test "faults: every call of a panel beside a window may fail" {
    try fail_each_call(&run_panel, 20);
}

/// Whether the pointer can be in this window after its next commit.
fn hears_pointer(window: *platform.Window, which: gpuzi.WindowIndex) bool {
    const surface = window.handles_of(which).surface;
    const proxy: *fake_wayland.Proxy = @ptrCast(@alignCast(surface));
    return proxy.next_takes_input;
}

test "faults: the menu of any panel opens in a popup, which hears the mouse" {
    start_again();
    const desk = &fake_popups.desk;
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 128);
    defer queue.deinit(allocator);
    queue.want(.{ .windows = platform.windows_max });
    var window: platform.Window = undefined;
    try open_panel(&window, &queue);
    {
        defer window.deinit();
        const menu: platform.PopupBox = .{ .x = 5, .y = 8, .width = 30, .height = 20 };
        try window.show_popups(last_window, &.{menu});
        try std.testing.expect(window.popup_state(last_window, 0) == .waiting);
        while (queue.pop()) |_| {}
        for (0..2) |_| try show_in_popups(&window, last_window, &.{menu});
        const told = while (queue.pop()) |news| {
            if (news.event == .popups_changed) break news.window;
        } else null;
        try std.testing.expectEqual(last_window, told);
        // One of the first window too, that opened later and goes later. It is not in the way.
        const beside: platform.PopupBox = .{ .x = 60, .y = 60, .width = 30, .height = 20 };
        for (0..2) |_| try show_in_popups(&window, .main, &.{beside});
        desk.pointer = .{ 10, 20 };
        for (0..2) |_| try show_in_popups(&window, last_window, &.{menu});
        try std.testing.expectEqual(2, desk.popup_count);
        try std.testing.expectEqual(last_window, queue.state.pointer_window);
        const point = queue.state.pointer.?;
        try std.testing.expectEqual(platform.Point{ .x = 10, .y = 20 }, point);
        while (queue.pop()) |_| {}
        window.close_window(last_window);
        try std.testing.expect(window.popup_state(.main, 0) != .none);
    }
    try std.testing.expectEqual(null, calls.misuse);
}

test "faults: any window may be a panel, which changes its place while it is open" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try open_panel(&window, &queue);
    {
        defer window.deinit();
        const asked = &fake_wayland.compositor.layer;
        // The numbers are those of the protocol: the bottom one, and the edge at the bottom.
        try std.testing.expectEqual(1, asked.depth);
        try std.testing.expectEqual(2, asked.anchor);
        try std.testing.expectEqual(8, asked.reserved);
        try std.testing.expect(asked.has_output);
        try std.testing.expect(!hears_pointer(&window, last_window));
        try std.testing.expect(hears_pointer(&window, .main));

        window.control(last_window, .{ .layer = .{
            .edge = .left,
            .size = .{ .width = 30, .height = 0 },
            .margin = .{ .top = 5, .right = 6, .bottom = 7, .left = 8 },
            .reserved = null,
            .depth = .overlay,
            .keyboard = .exclusive,
        } });
        const changed: fake_wayland.LayerAsked = .{
            .depth = 3,
            .has_output = true,
            .width = 30,
            .anchor = 1 | 2 | 4,
            .reserved = -1,
            .margin = .{ 5, 6, 7, 8 },
            .keyboard = 1,
            .acknowledged = asked.acknowledged,
        };
        try std.testing.expectEqual(changed, asked.*);
        window.control(last_window, .{ .size = .{ .width = 50, .height = 60 } });
        try std.testing.expectEqual(.{ 50, 60 }, .{ asked.width, asked.height });
        // It is no window, and a window is no part of the desktop.
        window.control(last_window, .{ .maximize = true });
        window.control(.main, .{ .layer = panel });
        try std.testing.expectEqual(.{ 50, 60 }, .{ asked.width, asked.height });
    }
    try expect_clean();
}

test "faults: a panel that changes its size to one from edge to edge is held at both" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "dock",
        .app_id = "dev.gpuzi.dock",
        .size = .{ .width = 40, .height = 200 },
        .layer = .{ .edge = .left, .size = .{ .width = 40, .height = 200 } },
    });
    {
        defer window.deinit();
        const asked = &fake_wayland.compositor.layer;
        const top = 1;
        const bottom = 2;
        const left = 4;
        const right = 8;
        try std.testing.expectEqual(left, asked.anchor);
        // What is asked for counts at once only after the first frame.
        try window.prepare_commit(.main, .{ .width = 40, .height = 200 });
        window.commit(.main);
        const Step = struct { platform.Size, u32 };
        for ([_]Step{
            .{ .{ .width = 40, .height = 0 }, left | top | bottom },
            .{ .{ .width = 0, .height = 200 }, left | right },
            .{ .{ .width = 0, .height = 0 }, left | right | top | bottom },
            .{ .{ .width = 40, .height = 200 }, left },
        }) |step| {
            window.control(.main, .{ .size = step[0] });
            try std.testing.expectEqual(null, calls.misuse);
            const size: platform.Size = .{ .width = asked.width, .height = asked.height };
            try std.testing.expectEqual(step[0], size);
            try std.testing.expectEqual(step[1], asked.anchor);
        }
        // It keeps the rest of what it was told last.
        window.control(.main, .{ .layer = .{
            .edge = .bottom,
            .size = .{ .width = 0, .height = 30 },
            .margin = .{ .top = 5, .right = 6, .bottom = 7, .left = 8 },
            .reserved = 30,
        } });
        window.control(.main, .{ .size = .{ .width = 90, .height = 1 << 30 } });
        try std.testing.expectEqual(.{ 90, side_max }, .{ asked.width, asked.height });
        try std.testing.expectEqual(bottom, asked.anchor);
        try std.testing.expectEqual(30, asked.reserved);
        try std.testing.expectEqual([4]u32{ 5, 6, 7, 8 }, asked.margin);
    }
    try expect_clean();
}

test "faults: a panel opens with the size of its layer, also from edge to edge" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    const size: platform.Size = .{ .width = 0, .height = 32 };
    // The first window and another one.
    try window.init(&queue, .{
        .title = "bar",
        .app_id = "dev.gpuzi.bar",
        .size = size,
        .layer = .{ .size = size },
    });
    {
        defer window.deinit();
        const asked = &fake_wayland.compositor.layer;
        try std.testing.expectEqual(.{ 0, 32 }, .{ asked.width, asked.height });
        asked.* = .{};
        fake_wayland.compositor.configures = true;
        try window.open(last_window, .{
            .title = "bar",
            .app_id = "dev.gpuzi.bar",
            .size = size,
            .layer = .{ .size = size },
        });
        try std.testing.expectEqual(.{ 0, 32 }, .{ asked.width, asked.height });
    }
    try expect_clean();
}

test "faults: an app gives its window another size, and lets the clicks through" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "note",
        .app_id = "dev.gpuzi.note",
        .size = .{ .width = 90, .height = 90 },
    });
    {
        defer window.deinit();
        try std.testing.expect(try is_told_size(&window));
        window.control(.main, .{ .size = .{ .width = 70, .height = 50 } });
        const size: platform.Size = .{ .width = 70, .height = 50 };
        try std.testing.expectEqual(size, window.geometry().size);
        const told = queue.pop().?.event.geometry;
        try std.testing.expectEqual(size, told.size);
        // The same again is no news, and what no window can measure is brought to what one can.
        window.control(.main, .{ .size = size });
        try std.testing.expectEqual(null, queue.pop());
        window.control(.main, .{ .size = .{ .width = 0, .height = 1 << 30 } });
        const least: platform.Size = .{ .width = 1, .height = side_max };
        try std.testing.expectEqual(least, window.geometry().size);

        // The desktop that says of every window that it is tiled is asked, and it answers.
        try window.prepare_commit(.main, least);
        window.commit(.main);
        fake_wayland.say_tiled(80, 80);
        while (queue.pop()) |_| {}
        const compositor = &fake_wayland.compositor;
        compositor.seen_limits = null;
        window.control(.main, .{ .size = size });
        const both = [2]u32{ size.width, size.height };
        try std.testing.expectEqual([2][2]u32{ both, both }, compositor.seen_limits);
        try std.testing.expectEqual([2]u32{ 0, 0 }, compositor.least);
        try std.testing.expectEqual([2]u32{ 0, 0 }, compositor.most);
        try std.testing.expectEqual(80, window.geometry().size.width);
        // The limit that the app gave last is the one that stays, also when it is none.
        for ([_]platform.Size{
            .{ .width = 40, .height = 30 }, .{ .width = 0, .height = 0 },
        }) |limit| {
            window.control(.main, .{ .size_min = limit });
            window.control(.main, .{ .size = size });
            try std.testing.expectEqual([2]u32{ limit.width, limit.height }, compositor.least);
            try std.testing.expectEqual([2]u32{ 0, 0 }, compositor.most);
        }

        for ([_]bool{ false, true }) |takes_input| {
            window.control(.main, .{ .takes_input = takes_input });
            try std.testing.expectEqual(takes_input, hears_pointer(&window, .main));
        }
        for ([_]bool{ true, false }) |is_hidden| {
            fake_wayland.say_hidden(is_hidden);
            try std.testing.expectEqual(is_hidden, window.geometry().state.is_hidden);
        }
    }
    try expect_clean();
}

test "faults: a window knows the screen that it is in, also after touching another one" {
    start_again();
    fake_wayland.compositor.has_second_screen = true;
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 128);
    defer queue.deinit(allocator);
    queue.want(.{ .windows = platform.windows_max });
    var window: platform.Window = undefined;
    try open_panel(&window, &queue);
    {
        defer window.deinit();
        const Step = struct { screen: u32, is_in: bool, display: ?u8 };
        for ([_]gpuzi.WindowIndex{ .main, last_window }) |which| {
            const surface = window.handles_of(which).surface;
            for ([_]Step{
                .{ .screen = 0, .is_in = true, .display = 0 },
                // A corner of it goes to the other one, and comes back.
                .{ .screen = 1, .is_in = true, .display = 1 },
                .{ .screen = 1, .is_in = false, .display = 0 },
                // All of it goes there, and then to nowhere.
                .{ .screen = 1, .is_in = true, .display = 1 },
                .{ .screen = 0, .is_in = false, .display = 1 },
                .{ .screen = 1, .is_in = false, .display = null },
                .{ .screen = 0, .is_in = true, .display = 0 },
                .{ .screen = 1, .is_in = true, .display = 1 },
            }) |step| {
                while (queue.pop()) |_| {}
                fake_wayland.say_in_screen(surface, step.screen, step.is_in);
                const told = while (queue.pop()) |entry| {
                    if (entry.event == .geometry and entry.window == which) {
                        break entry.event.geometry.state.display;
                    }
                } else window.geometry_of(which).state.display;
                try std.testing.expectEqual(step.display, told);
                const now = window.geometry_of(which).state.display;
                try std.testing.expectEqual(step.display, now);
            }
        }
        // Both windows are in both.
        while (queue.pop()) |_| {}
        fake_wayland.unplug_second_screen();
        var told_count: u32 = 0;
        while (queue.pop()) |entry| {
            if (entry.event != .geometry) continue;
            try std.testing.expectEqual(0, entry.event.geometry.state.display);
            told_count += 1;
        }
        try std.testing.expectEqual(2, told_count);
        fake_wayland.say_in_screen(window.handles_of(.main).surface, 1, false);
        try std.testing.expectEqual(0, window.geometry_of(.main).state.display);
    }
    try expect_clean();
}

const icon_pixels = [_]u8{ 255, 128, 0, 255 } ++ @as([12]u8, @splat(90));
const icons_given = [_]@FieldType(fake_wayland.IconAsked, "given"){
    .pixels, .name, .of_the_app,
};
const icons_all = [_]gpuzi.WindowIcon{
    .{ .pixels = .{ .side = 2, .bytes = &icon_pixels } },
    .{ .name = "folder" },
    .app,
};

fn run_icons(allocator: std.mem.Allocator) anyerror!void {
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "chat",
        .app_id = "dev.gpuzi.chat",
        .size = .{ .width = 90, .height = 90 },
    });
    defer window.deinit();
    const asked = &fake_wayland.compositor.icon;
    for (icons_all, icons_given) |icon, given| {
        const before = asked.given;
        window.control(.main, .{ .icon = icon });
        if (asked.given == given) continue;
        // One that cannot be made leaves the window as it was, and the app goes on.
        try std.testing.expectEqual(before, asked.given);
        return error.IconMissing;
    }
}

test "faults: every call that gives an icon to a window may fail" {
    try fail_each_call(&run_icons, 20);
}

test "faults: a window has an icon of its own, and then the one of the app again" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "chat",
        .app_id = "dev.gpuzi.chat",
        .size = .{ .width = 90, .height = 90 },
    });
    {
        defer window.deinit();
        const asked = &fake_wayland.compositor.icon;
        for (icons_all, icons_given) |icon, given| {
            window.control(.main, .{ .icon = icon });
            try std.testing.expectEqual(given, asked.given);
        }
        try std.testing.expectEqual([3]u32{ 2, 8, 0 }, asked.buffer);
        try std.testing.expectEqual(0xffff_8000, asked.first_pixel);
        try std.testing.expectEqualStrings("folder", std.mem.sliceTo(&asked.name, 0));
        // What is not a square of that side is not given.
        window.control(.main, .{ .icon = .{ .pixels = .{ .side = 3, .bytes = &icon_pixels } } });
        window.control(.main, .{ .icon = .{ .name = "" } });
        try std.testing.expectEqual(.of_the_app, asked.given);
    }
    try expect_clean();
}

const HiddenCase = struct {
    queue: platform.EventQueue,
    window: platform.Window,

    fn init(case: *HiddenCase, allocator: std.mem.Allocator, layer: ?platform.Layer) !void {
        case.queue = try .init(allocator, 128);
        errdefer case.queue.deinit(allocator);
        try case.window.init(&case.queue, .{
            .title = "notes",
            .app_id = "dev.gpuzi.notes",
            .size = .{ .width = 90, .height = 80 },
            .size_min = .{ .width = 40, .height = 30 },
            .layer = layer,
        });
        // Past everything that the desktop does by itself after some frames.
        fake_wayland.compositor.commit_count = 10;
        fake_wayland.compositor.commits_before_close = 1000;
    }

    fn deinit(case: *HiddenCase, allocator: std.mem.Allocator) void {
        case.window.deinit();
        case.queue.deinit(allocator);
    }

    fn show(case: *HiddenCase, which: stdx.WindowIndex) !void {
        if (!case.window.takes_frames(which)) return error.NotPlaced;
        const size = case.window.geometry_of(which).size;
        try case.window.prepare_commit(which, size);
        fake_wayland.show(case.window.handles_of(which).surface, .{ size.width, size.height });
    }

    /// The desktop says how large it is, or lets the app choose.
    fn place(case: *HiddenCase, width: u32) !void {
        fake_wayland.compositor.width = width;
        fake_wayland.compositor.configures = true;
        try case.window.wait(.{ .timeout_ms = 0 });
    }

    fn count(case: *HiddenCase, kind: std.meta.Tag(platform.Event)) u32 {
        var found: u32 = 0;
        while (case.queue.pop()) |entry| found += @intFromBool(entry.event == kind);
        return found;
    }

    fn expect_title(title: []const u8) !void {
        const told = std.mem.sliceTo(&fake_wayland.compositor.title, 0);
        try std.testing.expectEqualStrings(title, told);
    }
};

fn run_hidden(allocator: std.mem.Allocator) anyerror!void {
    var case: HiddenCase = undefined;
    try case.init(allocator, null);
    defer case.deinit(allocator);
    try case.show(.main);
    case.window.hide_window(.main);
    case.window.raise(.main, "");
    try case.place(0);
    try case.show(.main);
}

test "faults: every call that hides a window and brings it back may fail" {
    try fail_each_call(&run_hidden, 30);
}

test "faults: a window that was hidden comes back as another one, with all that it was told" {
    start_again();
    const allocator = std.testing.allocator;
    const compositor = &fake_wayland.compositor;
    var case: HiddenCase = undefined;
    try case.init(allocator, null);
    {
        defer case.deinit(allocator);
        const window = &case.window;
        try case.show(.main);
        _ = case.count(.geometry);
        // Twice is the same as once.
        for (0..2) |_| window.hide_window(.main);
        try std.testing.expect(!window.takes_frames(.main));
        try std.testing.expectEqual(1, compositor.emptied_count);
        try std.testing.expectEqual(null, fake_wayland.find("xdg_toplevel"));
        try std.testing.expectEqual(1, case.count(.frame_taken));
        // What it is told meanwhile is of the window that comes back.
        window.control(.main, .{ .title = "other" });
        window.control(.main, .{ .size_min = .{ .width = 50, .height = 20 } });
        window.control(.main, .{ .icon = icons_all[0] });
        window.control(.main, .{ .size = .{ .width = 70, .height = 50 } });
        window.control(.main, .{ .maximize = true });
        window.raise(.main, "");
        try HiddenCase.expect_title("other");
        try std.testing.expectEqual([2]u32{ 50, 20 }, compositor.least);
        try std.testing.expectEqual(.pixels, compositor.icon.given);
        try std.testing.expect(compositor.is_maximized);
        // Until the desktop answers it has no place.
        try std.testing.expect(!window.takes_frames(.main));
        _ = case.count(.geometry);
        try case.place(0);
        const asked: platform.Size = .{ .width = 70, .height = 50 };
        try std.testing.expectEqual(asked, window.geometry().size);
        try std.testing.expect(!window.geometry().state.is_hidden);
        try std.testing.expect(case.count(.geometry) > 0);
        try case.show(.main);

        // The size that it is given while it has all of the screen is for later.
        window.control(.main, .{ .maximize = false });
        fake_wayland.say_whole_screen(500, 400);
        window.control(.main, .{ .size = .{ .width = 60, .height = 40 } });
        try std.testing.expectEqual(500, window.geometry().size.width);
        window.hide_window(.main);
        compositor.whole_screen = .never;
        window.raise(.main, "");
        try std.testing.expectEqual(.any, compositor.whole_screen);
        try std.testing.expect(!compositor.is_maximized);
        try case.place(0);
        const later: platform.Size = .{ .width = 60, .height = 40 };
        try std.testing.expectEqual(later, window.geometry().size);

        // One that comes back just as it was has to be drawn too, so the app hears of it.
        try case.show(.main);
        window.hide_window(.main);
        _ = case.count(.geometry);
        window.raise(.main, "");
        try case.place(0);
        try std.testing.expectEqual(later, window.geometry().size);
        try std.testing.expect(case.count(.geometry) > 0);
    }
    try expect_clean();
}

test "faults: a window that hides before its first frame, a dialog and a layer come back too" {
    start_again();
    const allocator = std.testing.allocator;
    const compositor = &fake_wayland.compositor;
    var case: HiddenCase = undefined;
    try case.init(allocator, null);
    {
        defer case.deinit(allocator);
        const window = &case.window;
        // It never was on the screen, so it is the same window.
        window.hide_window(.main);
        try std.testing.expect(!window.takes_frames(.main));
        window.raise(.main, "");
        try std.testing.expectEqual(0, compositor.emptied_count);
        try std.testing.expect(case.count(.geometry) > 0);
        try case.show(.main);

        compositor.configures = true;
        try window.open(last_window, .{
            .title = "sure?",
            .app_id = "dev.gpuzi.notes",
            .size = .{ .width = 50, .height = 40 },
            .dialog = true,
        });
        try std.testing.expect(compositor.has_parent);
        // It has one size, which only the app changes.
        window.control(last_window, .{ .size_min = .{ .width = 9, .height = 9 } });
        window.control(last_window, .{ .size = .{ .width = 30, .height = 20 } });
        for ([_]bool{ false, true }) |was_hidden| {
            if (was_hidden) {
                try case.show(last_window);
                window.hide_window(last_window);
                window.raise(last_window, "");
                try HiddenCase.expect_title("sure?");
            }
            try std.testing.expectEqual([2]u32{ 30, 20 }, compositor.least);
            try std.testing.expectEqual([2]u32{ 30, 20 }, compositor.most);
            try std.testing.expect(compositor.has_parent);
        }
    }
    try expect_clean();

    start_again();
    const bar: platform.Layer = .{
        .size = .{ .width = 80, .height = 30 },
        .output = fake_wayland.output_name,
    };
    try case.init(allocator, bar);
    {
        defer case.deinit(allocator);
        const window = &case.window;
        try case.show(.main);
        window.hide_window(.main);
        try std.testing.expectEqual(null, fake_wayland.find("zwlr_layer_surface_v1"));
        compositor.layer = .{};
        window.control(.main, .{ .layer = .{ .size = .{ .width = 60, .height = 25 } } });
        window.raise(.main, "");
        try std.testing.expect(compositor.layer.has_output);
        const told = &compositor.layer;
        try std.testing.expectEqual(.{ 60, 25 }, .{ told.width, told.height });
        try std.testing.expect(!window.takes_frames(.main));
        try case.place(60);
        try case.show(.main);
    }
    try expect_clean();
}

/// Opens another window that is not as the first one.
const Opens = struct {
    state: struct { note: gpuzi.Entity(Note) },

    const background: scene.Color = .{ .red = 0, .green = 0, .blue = 255, .alpha = 0 };

    pub fn open(opens: *Opens, context: *gpuzi.Context(Opens)) void {
        context.open_window(.of(1), opens.state.note, .{
            .title = "another",
            .size = .{ .width = 90, .height = 90 },
            .background = background,
            .backdrop = .blurred,
        });
    }

    pub fn describe(_: *const Opens, _: *const gpuzi.Context(Opens), b: *gpuzi.Builder) !void {
        try b.leaf(.{ .fill = white });
    }
};

test "faults: a window that opens later has the background and the backdrop that it asked for" {
    start_again();
    const allocator = std.testing.allocator;
    const compositor = &fake_wayland.compositor;
    compositor.commits_before_close = 30;
    {
        var ui: gpuzi.Ui = try .init(allocator, .{
            .entities = &.{ .of(Opens, 1), .of(Note, 1) },
            .limits = .{ .primitives = 16 },
            .fonts = null,
            .windows = 2,
        });
        defer ui.deinit(allocator);
        const page = try ui.create(Opens, .{ .state = .{ .note = try ui.create(Note, .{}) } });
        ui.show(page);
        _ = try ui.inner.store.timers.after(page.on(.open), std.time.ns_per_ms);
        var app: gpuzi.App = undefined;
        try app.init(allocator, .{
            .title = "opens",
            .app_id = "dev.gpuzi.opens",
            .background = .{ .red = 255, .green = 0, .blue = 0, .alpha = 255 },
            .limits = .{ .glyphs = glyph_limits, .clipboard_bytes_max = 16 },
            .vulkan = .{ .loader = &fake_driver.loader },
            .in_threads = false,
        }, ui.view());
        defer app.deinit();
        try app.run();
    }
    try expect_clean();
    // The first one is solid, so only the other one asked for it.
    try std.testing.expectEqual(true, compositor.is_blurred);
    // Red under one. The other one is clear all over, so its blue does not count.
    const driver = &fake_driver.driver;
    try std.testing.expectEqual(2, driver.backgrounds_count);
    try std.testing.expectEqual([4]f32{ 1, 0, 0, 1 }, driver.backgrounds[0]);
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, driver.backgrounds[1]);
}

test "faults: a window is blurred while it is open, and takes the screen that it chose" {
    start_again();
    const allocator = std.testing.allocator;
    var queue: platform.EventQueue = try .init(allocator, 64);
    defer queue.deinit(allocator);
    var window: platform.Window = undefined;
    try window.init(&queue, .{
        .title = "slides",
        .app_id = "dev.gpuzi.slides",
        .size = .{ .width = 90, .height = 90 },
    });
    {
        defer window.deinit();
        const compositor = &fake_wayland.compositor;
        try std.testing.expectEqual(null, compositor.is_blurred);
        // The second time it has one already.
        for ([_]stdx.Backdrop{ .blurred, .clear, .blurred, .solid }) |backdrop| {
            window.control(.main, .{ .backdrop = backdrop });
            try std.testing.expectEqual(backdrop == .blurred, compositor.is_blurred);
        }

        window.control(.main, .{ .full_screen = true });
        try std.testing.expectEqual(.any, compositor.whole_screen);
        // It only counts once the window takes all of a screen.
        window.control(.main, .{ .full_screen = false });
        compositor.whole_screen = .never;
        window.control(.main, .{ .display = 0 });
        try std.testing.expectEqual(.never, compositor.whole_screen);
        window.control(.main, .{ .full_screen = true });
        try std.testing.expectEqual(.chosen, compositor.whole_screen);
        // One that is not there, and one that nobody could have.
        for ([_]u8{ stdx.displays_max - 1, 255 }) |display| {
            window.control(.main, .{ .display = display });
            window.control(.main, .{ .full_screen = true });
            try std.testing.expectEqual(.any, compositor.whole_screen);
        }
        fake_wayland.say_whole_screen(500, 400);
        window.control(.main, .{ .display = 0 });
        try std.testing.expectEqual(.chosen, compositor.whole_screen);
        // Another window says it when it opens.
        for ([_]?u8{ null, 0 }) |display| {
            compositor.configures = true;
            try window.open(last_window, .{
                .title = "notes",
                .app_id = "dev.gpuzi.slides",
                .size = .{ .width = 90, .height = 90 },
                .display = display,
            });
            window.control(last_window, .{ .full_screen = true });
            const wanted: @TypeOf(compositor.whole_screen) = if (display == null) .any else .chosen;
            try std.testing.expectEqual(wanted, compositor.whole_screen);
            window.close_window(last_window);
        }
    }
    try expect_clean();
}
