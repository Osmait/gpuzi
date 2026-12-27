//! Shows frames in the layer of a window of a Mac. `FrameSchedule` decides, as with Vulkan. What
//! it calls a swapchain is here the size of the images that the layer lends.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Format = @import("renderer.zig").Format;
const Frame = @import("../frame_schedule.zig").Frame;
const FrameSchedule = @import("../frame_schedule.zig").FrameSchedule;
const Glyphs = @import("../glyphs.zig").Glyphs;
const ImageQueue = @import("../image_queue.zig").ImageQueue;
const Id = objc.Id;
const Picture = @import("picture.zig").Picture;
const Popup = @import("popups.zig").Popup;
const PopupDraw = @import("../popups.zig").PopupDraw;
const Renderer = @import("renderer.zig").Renderer;
const Size = @import("../frame_schedule.zig").Size;
const frames_in_flight = @import("../frame_schedule.zig").frames_in_flight;
const objc = stdx.objc;
const picture_slot = @import("renderer.zig").picture_slot;
const popups_max = @import("../popups.zig").popups_max;
const send = objc.send;
const swap_red_and_blue = @import("../picture_pixels.zig").swap_red_and_blue;
const assert = stdx.assert;

const ColorSpace = *const opaque {};
extern const kCGColorSpaceSRGB: *const opaque {};
extern const kCGColorSpaceDisplayP3: *const opaque {};
extern fn CGColorSpaceCreateWithName(*const anyopaque) callconv(.c) ?ColorSpace;
extern fn CGColorSpaceRelease(?ColorSpace) callconv(.c) void;

/// Recover, choose the size of the images, and draw.
const steps_max = 3;

pub const Window = struct {
    device: *Device,
    options: Options,
    schedule: FrameSchedule,
    /// Null until the first frame, and after a recovery that failed.
    renderer: ?Renderer = null,
    glyphs: Glyphs,
    durations: [frames_in_flight]?u64 = @splat(null),
    popups: [popups_max]Popup = @splat(.{}),
    queue: ImageQueue = .{},
    is_behind: bool = false,

    pub const Options = struct {
        /// The `CAMetalLayer`. It must outlive the window.
        surface: *anyopaque,
        size: Size,
        /// Only for a compositor that shows a part of an image. A layer shows all of it.
        crops: bool = false,
        /// Its layer already says it.
        is_clear: bool = false,
        /// Without it, `take_duration_ns` is always null.
        times_frames: bool = false,
        primitives_max: u32,
        glyphs: Glyphs.Limits = .{},
        /// Always grays here, as in the rest of the system.
        smoothing: stdx.Smoothing = .gray,
        /// What the numbers of what is drawn are.
        colors: stdx.Colors = .srgb,
    };

    /// A frame that only needs its content.
    pub const Started = Frame;

    /// The first window, with a device that was only prepared.
    pub fn init(
        allocator: std.mem.Allocator,
        device: *Device,
        options: Options,
    ) std.mem.Allocator.Error!Window {
        assert(device.windows_count == 0);
        const glyphs: Glyphs = try .init(allocator, options.glyphs);
        device.windows_count = 1;
        return .{
            .device = device,
            .options = options,
            .schedule = .init(options.size),
            .glyphs = glyphs,
        };
    }

    /// With Vulkan a thread does it, because it is slow. Here the first frame does.
    pub fn start_opening(_: *Window) void {}

    /// The device and what this window has in it. Asking again after a failure tries once more.
    pub fn need_open(window: *Window) Renderer.Error!void {
        if (!window.device.is_open) try window.device.open();
        if (window.renderer == null) try window.create_objects();
    }

    /// With glyphs reserved before, for a window that opens while the app runs (ADR 0041).
    pub fn attach(device: *Device, options: Options, glyphs: Glyphs) Renderer.Error!Window {
        var window: Window = .{
            .device = device,
            .options = options,
            .schedule = .init(options.size),
            .glyphs = glyphs,
        };
        try window.create_objects();
        device.windows_count += 1;
        return window;
    }

    /// Its glyphs are given back for the next one.
    pub fn detach(window: *Window) Glyphs {
        window.destroy_objects();
        window.device.windows_count -= 1;
        var glyphs = window.glyphs;
        glyphs.forget_all();
        window.* = undefined;
        return glyphs;
    }

    pub fn deinit(window: *Window, allocator: std.mem.Allocator) void {
        var glyphs = window.detach();
        glyphs.deinit(allocator);
    }

    fn create_objects(window: *Window) Renderer.Error!void {
        assert(window.renderer == null);
        window.renderer = try .init(window.device, .bgra8, .{
            .primitives_max = window.options.primitives_max,
            .glyphs = window.options.glyphs,
        });
        prepare_layer(window.layer_of(), window.device, window.options.colors);
    }

    fn destroy_objects(window: *Window) void {
        if (window.renderer) |*renderer| renderer.deinit();
        window.renderer = null;
        window.durations = @splat(null);
    }

    fn layer_of(window: *const Window) Id {
        return @ptrCast(window.options.surface);
    }

    fn recover(window: *Window) Renderer.Error!void {
        // The other windows would keep objects of the device that is gone.
        if (window.device.windows_count > 1) return error.DeviceLost;
        window.schedule.recovery_started();
        window.glyphs.forget_all();
        window.destroy_objects();
        try window.device.reopen();
        try window.create_objects();
        window.schedule.recovered();
    }

    pub fn frame_size(window: *const Window) Size {
        return window.schedule.window;
    }

    /// A layer that is too large gives no image, and nothing is told of its size.
    pub fn limited(_: *const Window, size: Size) Size {
        return size;
    }

    pub fn resize(window: *Window, size: Size) void {
        window.options.size = size;
        window.schedule.resize(size);
    }

    pub fn set_clear(window: *Window, is_clear: bool) void {
        window.options.is_clear = is_clear;
    }

    /// The layer shows its frames in order, and never one instead of another.
    pub fn can_replace(_: *const Window) bool {
        return false;
    }

    /// A layer without a free image says so, and nobody waits.
    pub fn can_show_popups(_: *const Window) bool {
        return true;
    }

    /// The screen is ready for another frame.
    pub fn taken(window: *Window) void {
        window.schedule.taken();
    }

    /// Null when there is nothing to do yet. Otherwise `finish` must follow.
    pub fn start(window: *Window) Renderer.Error!?Started {
        if (window.schedule.window.is_empty()) return null;
        // A lost one is opened again below, or given up.
        if (!window.schedule.lost) {
            try window.need_open();
            _ = try window.check();
        }
        for (0..steps_max) |_| switch (window.schedule.next()) {
            .wait => return null,
            .recover => try window.recover(),
            .give_up => return error.DeviceLost,
            .create_swapchain => |request| {
                set_image_size(window.layer_of(), request.size);
                window.schedule.swapchain_created(request.index);
                while (window.schedule.reclaim()) |_| {}
            },
            .draw => |frame| {
                window.glyphs.start_frame(frame.slot, window.renderer.?.staging(frame.slot));
                return frame;
            },
        };
        return null;
    }

    /// Returns false if the frame will not be seen.
    pub fn finish(
        window: *Window,
        frame: Started,
        background: scene.Color,
        content: []const scene.Primitive,
    ) Renderer.Error!bool {
        const pool: objc.Pool = .start();
        defer pool.end();
        window.schedule.submitted(frame);
        // As late as it can be, because the layer has only three to lend.
        const asked_ns = now_ns();
        const drawable = send(Id, window.layer_of(), "nextDrawable", .{}) orelse {
            // Its glyphs never left, so the next frame starts with the same ones to bring.
            window.schedule.rendered(frame.slot);
            window.schedule.released(frame.swapchain);
            return false;
        };
        if (window.queue.waited(now_ns() - asked_ns)) window.is_behind = true;
        window.renderer.?.draw(frame.slot, .{
            .texture = send(Id, drawable, "texture", .{}),
            .size = window.frame_size(),
            .after = .{ .present = drawable },
        }, window.glyphs.to_draw(background, content)) catch |failure| {
            if (failure != error.DeviceLost) return failure;
            window.schedule.device_lost();
            return false;
        };
        window.glyphs.submitted(frame.slot);
        return true;
    }

    /// The next refresh should pass without a frame, once: all of them are seen one later.
    pub fn take_behind(window: *Window) bool {
        defer window.is_behind = false;
        return window.is_behind;
    }

    /// Draws a popup after a frame that `finish` accepted. Returns false when it keeps the last
    /// image that it had.
    pub fn draw_popup(window: *Window, index: u32, content: PopupDraw) Renderer.Error!bool {
        assert(index < popups_max);
        const renderer = &(window.renderer orelse return false);
        const popup = &window.popups[index];
        return popup.draw(window.device, renderer, index, window.options.colors, content, .{
            .all = window.glyphs.videos,
            .named = window.glyphs.videos_named,
        }) catch |failure| {
            if (failure != error.DeviceLost) return failure;
            window.schedule.device_lost();
            return false;
        };
    }

    /// What a frame that `finish` accepted had, painted again into a picture with what floats over
    /// it. Waits for the graphics card. Whoever calls ends the picture, which does not need the
    /// window.
    pub fn paint(
        window: *Window,
        background: scene.Color,
        content: []const scene.Primitive,
    ) (Renderer.Error || Picture.Error)!Picture {
        // What floats in it may have lost it after that frame.
        if (window.schedule.lost) return error.DeviceLost;
        return window.try_paint(background, content) catch |failure| {
            if (failure == error.DeviceLost) window.schedule.device_lost();
            return failure;
        };
    }

    fn try_paint(
        window: *Window,
        background: scene.Color,
        content: []const scene.Primitive,
    ) (Renderer.Error || Picture.Error)!Picture {
        const renderer = &window.renderer.?;
        var picture: Picture = try .init(window.device, window.frame_size(), .bgra8);
        // What is still being drawn keeps what it needs.
        errdefer picture.deinit();
        try renderer.draw_popup(picture_slot, .{
            .texture = picture.texture,
            .size = picture.size,
            .after = .{ .copy_to = picture.pixels.handle },
        }, background, .{
            .all = window.glyphs.videos,
            .named = window.glyphs.videos_named,
        }, content);
        try renderer.wait_popup(picture_slot);
        swap_red_and_blue(picture.bytes());
        picture.is_display_p3 = window.options.colors == .display_p3;
        return picture;
    }

    pub fn is_rendering(window: *const Window) bool {
        return window.schedule.is_rendering();
    }

    /// Hears about the frames in progress. Returns false if the device was lost, and with it
    /// perhaps what is on the screen.
    pub fn check(window: *Window) Renderer.Error!bool {
        if (window.schedule.lost) return false;
        const renderer = &(window.renderer orelse return true);
        for (window.schedule.slots, 0..) |swapchain, index| {
            const slot: u32 = @intCast(index);
            const is_finished = if (swapchain == null) false else renderer.is_finished(slot) catch {
                window.schedule.device_lost();
                return false;
            };
            if (!is_finished) continue;
            if (window.options.times_frames) {
                window.durations[slot] = try renderer.duration_ns(slot);
            }
            window.schedule.rendered(slot);
            window.glyphs.rendered(slot);
            // The layer keeps the books of its images, so they are given back at once.
            window.schedule.released(swapchain.?);
        }
        while (window.schedule.reclaim()) |_| {}
        return true;
    }

    /// How long the graphics card took for a frame that finished since the last call.
    pub fn take_duration_ns(window: *Window) ?u64 {
        for (&window.durations) |*duration| {
            const value = duration.* orelse continue;
            duration.* = null;
            return value;
        }
        return null;
    }
};

fn now_ns() u64 {
    var time: std.c.timespec = undefined;
    assert(std.c.clock_gettime(.MONOTONIC, &time) == 0);
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

/// Before anything is drawn in a layer, which has no device until then.
pub fn prepare_layer(layer: Id, device: *const Device, colors: stdx.Colors) void {
    send(void, layer, "setDevice:", .{device.handle});
    send(void, layer, "setPixelFormat:", .{@as(usize, @backingInt(Format.bgra8))});
    // Without one the numbers would be the ones of each screen, whose red is another red.
    const space = CGColorSpaceCreateWithName(switch (colors) {
        .srgb => kCGColorSpaceSRGB,
        .display_p3 => kCGColorSpaceDisplayP3,
    });
    defer CGColorSpaceRelease(space);
    send(void, layer, "setColorspace:", .{space});
}

pub fn set_image_size(layer: Id, size: Size) void {
    const wanted: objc.Size = .{
        .width = @floatFromInt(size.width),
        .height = @floatFromInt(size.height),
    };
    send(void, layer, "setDrawableSize:", .{wanted});
}
