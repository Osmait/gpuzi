//! Makes each call to C and to the GPU fail, one at a time. Every failure must come back as an
//! error, and leave nothing behind. Only a lost device or surface is different: the app has to
//! recover from it by itself.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const gpuzi = @import("gpuzi");
const fake_driver = @import("fake_driver.zig");
const fake_popups = @import("fake_popups.zig");
const fake_wayland = @import("fake_wayland.zig");
const fake_system = @import("fake_system.zig");
const fake_typist = @import("fake_typist.zig");
const fake_xkbcommon = @import("fake_xkbcommon.zig");
const typing = @import("typing.zig");
const calls = &@import("calls.zig").calls;

pub const white: gpuzi.Color = .{ .red = 255, .green = 255, .blue = 255 };
pub const bounds: gpuzi.Rect = .{ .x = 0, .y = 0, .width = 4, .height = 4 };

/// The largest window that an app hears about, written here again on purpose.
pub const side_max = 16_384;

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
pub fn run_app(allocator: std.mem.Allocator) anyerror!void {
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

pub const glyph_limits: gpu.Glyphs.Limits = .{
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

pub const place: gpuzi.testing.Point = .{ .x = 2.5, .y = 2.5 };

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

/// Whether whoever draws without a window wants to know how long it took.
pub var times_offscreen = true;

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
        .times_frames = times_offscreen,
    });
    defer offscreen.deinit(allocator);
    const slot = offscreen.start();
    try content.add_rectangle(.{ .bounds = bounds, .color = white });
    try add_glyph(&offscreen.glyphs, &content, .letter, 1);
    try offscreen.submit(slot, white, content.items());
    _ = try offscreen.wait(slot);
    const duration_ns = try offscreen.duration_ns(slot);
    if (!times_offscreen and duration_ns != null) return error.NobodyAskedForTheTime;
}

var descriptors_before: u32 = 0;

pub fn start_again() void {
    calls.* = .{};
    fake_driver.driver = .{};
    fake_wayland.compositor = .{};
    fake_popups.desk = .{};
    fake_typist.start_again();
    fake_system.start_again();
    fake_xkbcommon.alive = .initFill(0);
    descriptors_before = fake_system.open_descriptors();
}

pub fn expect_clean() !void {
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

pub fn fail_each_call(run: *const fn (std.mem.Allocator) anyerror!void, calls_min: u32) !void {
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

fn paint_image(allocator: std.mem.Allocator, ui: *gpuzi.Ui, width: u32) !void {
    var app: gpuzi.ImageApp = undefined;
    try app.init(allocator, .{
        .size = .{ .width = width, .height = 4 },
        .loader = &fake_driver.loader,
    }, ui.view());
    defer app.deinit(allocator);
    _ = try app.draw(ui.view());
}

test "faults: a view is painted again after any call of its image failed" {
    const allocator = std.testing.allocator;
    var count: u32 = 1;
    var call: u32 = 0;
    var failed_count: u32 = 0;
    while (call < count) : (call += 1) {
        start_again();
        var ui: gpuzi.Ui = try .init(allocator, .{
            .entities = &.{.of(Blank, 1)},
            .fonts = null,
            .limits = .{ .primitives = 64 },
        });
        defer ui.deinit(allocator);
        ui.show(try ui.create(Blank, .{}));
        // The first turn counts them.
        if (call > 0) calls.fails_at = call - 1;
        failed_count += if (paint_image(allocator, &ui, 8)) |_| 0 else |_| 1;
        if (call == 0) count = calls.count + 1;
        try expect_clean();
        start_again();
        // Of another size, so the view has something new to show.
        try paint_image(allocator, &ui, 4);
        try expect_clean();
    }
    try std.testing.expect(failed_count > 30);
}

test "faults: the driver is not asked how long a frame took when nobody wants to know" {
    defer times_offscreen = true;
    for ([_]bool{ true, false }) |is_wanted| {
        times_offscreen = is_wanted;
        start_again();
        try draw_offscreen(std.testing.allocator);
        try expect_clean();
        try std.testing.expectEqual(@intFromBool(is_wanted), fake_driver.driver.query_pools_count);
    }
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
    if (!try window.take_image(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{}, .everything);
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

var loses_before_paint = false;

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
    if (!try window.take_image(&started)) return error.DeviceLost;
    if (!try window.finish(started, white, &.{}, .everything)) return error.DeviceLost;
    // As one of its popups does, which is drawn between both.
    if (loses_before_paint) window.schedule.device_lost();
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

test "faults: a window whose device was lost after its frame says so when it is painted" {
    start_again();
    loses_before_paint = true;
    defer loses_before_paint = false;
    try std.testing.expectError(error.DeviceLost, paint_window(std.testing.allocator));
    try expect_clean();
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
    if (!try window.take_image(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{}, .everything);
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
    if (!try window.take_image(&started)) return error.DeviceLost;
    try std.testing.expect(try window.finish(started, white, &.{}, .everything));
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
    if (!try window.take_image(&started)) return error.DeviceLost;
    try std.testing.expect(window.can_show_popups());
    try std.testing.expect(try window.finish(started, white, &.{}, .everything));
    window.taken();
    // The server made it larger, and the app has not heard it yet.
    driver.window_size.width = 12;
    driver.outdated_at = driver.window_calls;
    started = (try window.start()).?;
    try std.testing.expect(!try window.take_image(&started));
    try std.testing.expectEqual(null, try window.start());
    window.resize(.{ .width = 12, .height = 8 });
    started = (try window.start()).?;
    try std.testing.expect(try window.take_image(&started));
    try std.testing.expect(try window.finish(started, white, &.{}, .everything));
    // And smaller while its images are still good, so that the app asks for a size that it had.
    window.taken();
    driver.window_size.width = 10;
    window.resize(.{ .width = 11, .height = 8 });
    try std.testing.expectEqual(null, try window.start());
    window.resize(.{ .width = 10, .height = 8 });
    started = (try window.start()).?;
    try std.testing.expect(try window.take_image(&started));
    try std.testing.expect(try window.finish(started, white, &.{}, .everything));
    // The same of a popup, which has a size of its own.
    for ([_][2]u32{ .{ 10, 10 }, .{ 11, 10 }, .{ 12, 10 }, .{ 12, 12 } }) |case| {
        const wanted, const now = case;
        driver.window_size.width = now;
        try std.testing.expectEqual(wanted == now, try window.draw_popup(0, .{
            .surface = @ptrFromInt(0x40_0002),
            .size = .{ .width = wanted, .height = 8 },
            .offset = .{ 0, 0 },
            .primitives = &.{},
        }));
    }
}

/// A window that has no size until its first news, which come while the device opens.
fn draw_sized_late(allocator: std.mem.Allocator) !void {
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
        .size = .{ .width = 0, .height = 0 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    try std.testing.expectEqual(null, try window.start());
    // Larger than what the device can draw, which nobody knows yet.
    window.resize(.{ .width = 8, .height = 100_000 });
    var started = (try window.start()).?;
    if (!try window.take_image(&started)) return error.DeviceLost;
    try std.testing.expect(window.frame_size().height < 100_000);
    try std.testing.expect(try window.finish(started, white, &.{}, .everything));
}

/// Frames that change a little, one of them when the one before may never have been seen.
fn draw_changes(allocator: std.mem.Allocator) !void {
    const driver = &fake_driver.driver;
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
        .size = .{ .width = 40, .height = 30 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    const one: gpu.Damage = .{ .left = 2, .top = 3, .right = 6, .bottom = 8 };
    const other: gpu.Damage = .{ .left = 20, .top = 1, .right = 25, .bottom = 4 };
    const Step = struct { gpu.Damage, u32, ?[4]u32 };
    for ([_]Step{
        // Nobody knows what is there, whatever the first frame says of itself.
        .{ one, 1, null },
        .{ one, 0, .{ 2, 3, 4, 5 } },
        // The compositor did not say that it took the last one, so it hears of both.
        .{ other, 1, .{ 2, 1, 23, 7 } },
        // One of the two is still on its way.
        .{ other, 2, .{ 2, 1, 23, 7 } },
        .{ other, 1, .{ 20, 1, 5, 3 } },
        .{ .everything, 1, null },
    }) |step| {
        const change, const taken_count, const expected = step;
        var started = (try window.start()).?;
        if (!try window.take_image(&started)) return error.DeviceLost;
        try std.testing.expect(try window.finish(started, white, &.{}, change));
        for (0..taken_count) |_| window.taken();
        const region = driver.region orelse {
            try std.testing.expect(expected == null or !driver.knows_regions);
            continue;
        };
        const told = expected orelse return error.ToldLess;
        const left: u32 = @intCast(region.offset.x);
        const top: u32 = @intCast(region.offset.y);
        const size = region.extent;
        try std.testing.expectEqual(told, [4]u32{ left, top, size.width, size.height });
    }
}

test "faults: the compositor hears what changed since the last frame that it surely took" {
    for ([_]bool{ true, false }) |knows_regions| {
        start_again();
        fake_driver.driver.knows_regions = knows_regions;
        try draw_changes(std.testing.allocator);
        try expect_clean();
    }
}

/// As the loop does when a frame takes the place of one that waits: `replaced` comes before
/// `finish`.
fn draw_replaced(allocator: std.mem.Allocator) !void {
    const driver = &fake_driver.driver;
    var display: u32 = 0;
    var surface: u32 = 0;
    var device: gpu.Device = undefined;
    device.prepare(.{ .loader = &fake_driver.loader, .display = &display, .in_threads = false });
    defer device.deinit();
    var window: gpu.Window = try .init(allocator, &device, .{
        .surface = &surface,
        .size = .{ .width = 40, .height = 30 },
        .primitives_max = 4,
        .glyphs = glyph_limits,
    });
    defer window.deinit(allocator);
    const one: gpu.Damage = .{ .left = 2, .top = 3, .right = 6, .bottom = 8 };
    const other: gpu.Damage = .{ .left = 20, .top = 1, .right = 25, .bottom = 4 };
    for ([_]gpu.Damage{ .everything, one, other }, 0..) |change, index| {
        var started = (try window.start()).?;
        if (!try window.take_image(&started)) return error.DeviceLost;
        // The first one was taken by the compositor, and the second one is replaced.
        if (index == 1) window.taken();
        if (index == 2) window.replaced();
        try std.testing.expect(try window.finish(started, white, &.{}, change));
    }
    try std.testing.expect(window.can_replace());
    const region = driver.region.?;
    try std.testing.expectEqual(2, region.offset.x);
    try std.testing.expectEqual(23, region.extent.width);
    window.taken();
}

test "faults: the compositor hears again what a replaced frame changed" {
    start_again();
    try draw_replaced(std.testing.allocator);
    try expect_clean();
}

test "faults: a window that hears its size while the device opens is drawn" {
    start_again();
    try draw_sized_late(std.testing.allocator);
    try expect_clean();
}

test "faults: a window of X11 that changed its size is drawn when the app hears it" {
    for ([_]bool{ false, true }) |keeps_shown| {
        start_again();
        fake_driver.driver.has_no_mailbox = true;
        // Then the images of before are still there when others are asked for.
        fake_driver.driver.keeps_shown = keeps_shown;
        try draw_in_x11(std.testing.allocator);
        try expect_clean();
    }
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
    if (!try window.take_image(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{}, .everything);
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
    if (!try window.take_image(&started)) return error.DeviceLost;
    _ = try window.finish(started, white, &.{}, .everything);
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
        if (!try window.take_image(&started)) return error.DeviceLost;
        _ = try window.finish(started, white, &.{}, .everything);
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

test {
    _ = @import("faults_windows.zig");
    _ = @import("script.zig");
}
