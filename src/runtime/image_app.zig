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
    /// The clock of the view, which only goes on with each frame. Its timers hear it too.
    now_ns: u64 = 0,

    pub const side_max = gpu.Offscreen.side_max;

    pub const Options = struct {
        /// In units of the app. No side may have more than `side_max` pixels, or fewer on a small
        /// GPU: then it is `error.ImageTooLarge`.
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
        /// What the numbers of the pixels are, as `Ui.Options.colors`.
        colors: stdx.Colors = .srgb,

        /// The file of the image, for whoever calls to free. It says which colors it has. A PNG
        /// keeps them without the alpha in them, so where it is nearly clear they are rounded.
        pub fn to_png(image: Image, allocator: std.mem.Allocator) ![]u8 {
            const room_size = scene.png.encode_room_size(image.width, image.height);
            // What does not get smaller takes what it had and a little for each piece of it.
            const file_size_max = room_size + room_size / 1024 + 4096;
            const room = try stdx.reserve(allocator, u8, room_size + file_size_max);
            defer stdx.release(allocator, room);
            const file = try scene.png.encode_for(
                image.pixels,
                image.width,
                image.height,
                room,
                image.colors,
            );
            return allocator.dupe(u8, file);
        }
    };

    /// In place, because the target points to the device. The view is `ui.view()`, of a `Ui` that
    /// no window shows. What an open window has is painted by `Context.paint_window`.
    pub fn init(
        app: *ImageApp,
        allocator: std.mem.Allocator,
        options: Options,
        view: View,
    ) !void {
        assert(options.size.width > 0 and options.size.height > 0);
        stdx.check_limits("ImageApp.Options.glyphs", options.glyphs, gpu.glyph_limit_rules);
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
        const wanted = to_pixels(app.geometry);
        const limit = gpu.Offscreen.side_max_of(&app.device);
        if (@max(wanted.width, wanted.height) > limit) return error.ImageTooLarge;
        app.target = try .init(allocator, &app.device, .{
            .size = wanted,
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
    /// painted as it is after two seconds of its own clock. While an app runs with the same `Ui`
    /// it is `error.InWindow`. After another error only `deinit` is left to do here, and the `Ui`
    /// may be painted by a new one of these.
    pub fn draw(app: *ImageApp, view: View) !Image {
        if (view.is_in_window) |is_in_window| if (is_in_window(view.context)) return error.InWindow;
        // It may have been in a window, or painted by another one of these.
        if (view.timers) |timers| if (timers.now) |now| {
            app.now_ns = @max(app.now_ns, now(view.context));
        };
        for (0..frames_max) |index| {
            const slot = app.target.start();
            // The view waits to hear what became of its frame. It may be painted again, by another
            // one of these or in a window.
            errdefer if (view.outcome) |tell| {
                _ = tell(view.context, .main, .lost);
            };
            app.content.clear();
            if (view.timers) |timers| _ = timers.pass(view.context, app.now_ns);
            const wish = try view.draw(view.context, .{
                .time_ns = app.now_ns,
                .geometry = app.geometry,
                .glyphs = &app.target.glyphs,
            }, &app.content);
            try app.target.submit(slot, app.background, app.content.items());
            const pixels = try app.target.wait(slot);
            if (view.outcome) |tell| _ = tell(view.context, .main, .taken);
            app.now_ns += frame_ns;
            if (wish != .rest and index + 1 < frames_max) continue;
            return .{
                .width = app.target.size.width,
                .height = app.target.size.height,
                .pixels = pixels,
                .colors = view.colors,
            };
        }
        unreachable;
    }
};

test "image app: an image as a PNG has the same colors, but for what is nearly clear" {
    const allocator = std.testing.allocator;
    const size = [2]u32{ 60, 40 };
    var pixels: [size[0] * size[1] * 4]u8 = undefined;
    for (0..size[0] * size[1]) |index| {
        const alpha: u8 = @truncate(index * 7);
        pixels[index * 4 ..][0..4].* = .{ @truncate(index), @truncate(index / 3), 200, alpha };
    }
    scene.png.premultiply(&pixels);
    const image: ImageApp.Image = .{ .width = size[0], .height = size[1], .pixels = &pixels };
    const file = try image.to_png(allocator);
    defer allocator.free(file);

    const header = try scene.png.read_header(file);
    try std.testing.expectEqual(size, .{ header.width, header.height });
    const room = try allocator.alloc(u8, scene.png.room_size(header, file.len));
    defer allocator.free(room);
    var back: [pixels.len]u8 = undefined;
    _ = try scene.png.decode(file, room, &back);
    // Without the alpha in them: this one is half clear, and its blue is what it was.
    try std.testing.expectEqual([2]u8{ 200, 126 }, .{ back[18 * 4 + 2], back[18 * 4 + 3] });
    scene.png.premultiply(&back);
    try std.testing.expectEqualSlices(u8, &pixels, &back);
}

test "image app: a PNG says which numbers its colors have" {
    const allocator = std.testing.allocator;
    const red = [4]u8{ 234, 51, 35, 255 };
    for ([_]stdx.Colors{ .srgb, .display_p3 }) |colors| {
        const image: ImageApp.Image = .{
            .width = 1,
            .height = 1,
            .pixels = &red,
            .colors = colors,
        };
        const file = try image.to_png(allocator);
        defer allocator.free(file);
        const room_size = scene.png.room_size(try scene.png.read_header(file), file.len);
        const room = try allocator.alloc(u8, room_size);
        defer allocator.free(room);
        var back: [4]u8 = undefined;
        // On a screen that shows as many colors, only those of Display P3 are the same numbers.
        _ = try scene.png.decode_for(file, room, &back, .display_p3);
        try std.testing.expectEqual(colors == .display_p3, std.mem.eql(u8, &red, &back));
    }
}

test "image app: what cannot be made smaller has room for its file too" {
    const allocator = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(3);
    const pixels = try allocator.alloc(u8, 300 * 200 * 4);
    defer allocator.free(pixels);
    prng.random().bytes(pixels);
    for (pixels, 0..) |*byte, index| if (index % 4 == 3) {
        byte.* = 255;
    };
    const image: ImageApp.Image = .{ .width = 300, .height = 200, .pixels = pixels };
    const file = try image.to_png(allocator);
    defer allocator.free(file);
    try std.testing.expect(file.len > pixels.len * 3 / 4);
}
