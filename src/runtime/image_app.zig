//! An app that is painted into an image instead of a window: for a file, for a preview, or for
//! comparing what a test saw. It is the same GPU code as in a window, without a desktop.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const Outcome = @import("loop.zig").Outcome;
const View = @import("loop.zig").View;
const to_pixels = @import("loop.zig").to_pixels;
const system_loader = @import("runtime.zig").system_loader;
const assert = stdx.assert;

/// How many frames something that moves, or a picture that is being read, gets to finish.
const frames_max = 120;
const frame_ns = 16 * std.time.ns_per_ms;

pub const ImageApp = struct {
    device: gpu.Device,
    target: gpu.Offscreen,
    content: scene.Scene,
    geometry: platform.Geometry,
    background: scene.Color,
    /// The clock of the view, which only goes on with each frame.
    now_ns: u64 = 0,

    pub const Options = struct {
        /// In units of the app.
        size: platform.Size,
        /// In parts of 120: 240 has twice as many pixels on each side.
        scale_120: u32 = 120,
        background: scene.Color = .transparent,
        glyphs: gpu.Glyphs.Limits = .{},
        /// Stripes are only right for an image that is seen on a screen, at its own size.
        smoothing: stdx.Smoothing = .gray,
        /// Another way to find the driver, for tests. Null for the one of the system.
        loader: ?gpu.Loader = null,
        /// The processor instead of the GPU, which gives the same bytes in every computer that has
        /// the same version of it.
        in_software: bool = false,
    };

    pub const Image = struct {
        width: u32,
        height: u32,
        /// RGBA, row after row, with the colors multiplied by the alpha. Until the next one.
        pixels: []const u8,
    };

    /// In place, because the target points to the device. The view is `ui.view()`.
    pub fn init(
        app: *ImageApp,
        allocator: std.mem.Allocator,
        options: Options,
        view: View,
    ) !void {
        assert(options.size.width > 0 and options.size.height > 0);
        const size: platform.Size = .{
            .width = platform.Geometry.pixels_of(options.size.width, options.scale_120),
            .height = platform.Geometry.pixels_of(options.size.height, options.scale_120),
        };
        app.* = .{
            .device = undefined,
            .target = undefined,
            .content = try .init(allocator, view.primitives_max),
            .geometry = .{ .size = size, .scale_120 = options.scale_120 },
            .background = options.background,
        };
        errdefer app.content.deinit(allocator);
        try app.device.init(.{
            .loader = options.loader orelse system_loader,
            .prefer = if (options.in_software) .software else .fastest,
        });
        errdefer app.device.deinit();
        app.target = try .init(allocator, &app.device, .{
            .size = to_pixels(app.geometry),
            .primitives_max = view.primitives_max,
            .glyphs = options.glyphs,
            .smoothing = options.smoothing,
        });
    }

    pub fn deinit(app: *ImageApp, allocator: std.mem.Allocator) void {
        app.target.deinit(allocator);
        app.device.deinit();
        app.content.deinit(allocator);
        app.* = undefined;
    }

    /// Paints until the view rests, as a window would after a while. One that never rests is
    /// painted as it is after two seconds of its own clock.
    pub fn draw(app: *ImageApp, view: View) !Image {
        for (0..frames_max) |index| {
            const slot = app.target.start();
            app.content.clear();
            const wish = try view.draw(view.context, .{
                .time_ns = app.now_ns,
                .geometry = app.geometry,
                .glyphs = &app.target.glyphs,
            }, &app.content);
            try app.target.submit(slot, app.background, app.content.items());
            const pixels = try app.target.wait(slot);
            if (view.outcome) |tell| _ = tell(view.context, .main, .taken);
            app.now_ns += frame_ns;
            if (wish == .animate and index + 1 < frames_max) continue;
            return .{
                .width = app.target.size.width,
                .height = app.target.size.height,
                .pixels = pixels,
            };
        }
        unreachable;
    }
};
