//! Photos of each kind through the app, as large as they are: some of them half clear over a fill,
//! one that was taken on its side, and the first frame of one that moves. And photos with round
//! corners, larger than they are.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");
const samples = @import("photo_samples");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");

pub const all = [_]Case{
    .{ .name = "photos", .build = photos },
    .{ .name = "photos_round_and_larger", .build = photos_round_and_larger },
    .{ .name = "posed_images", .build = posed_images },
    .{ .name = "videos", .build = videos },
};

const files = [_][]const u8{
    samples.jpeg,  samples.progressive, samples.ink,
    samples.lossy, samples.clear,       samples.lossless,
    samples.still, samples.moving,      samples.turned,
};

const Window = struct {
    const Context = core.Context(Window);

    state: struct { images: [files.len]core.LoadedImage },

    pub fn describe(window: *const Window, _: *const Context, builder: *core.Builder) !void {
        const images = &window.state.images;
        try builder.open(.{ .style = .{ .padding = .all(2), .gap = 2 } });
        for (0..3) |row| {
            try builder.open(.{
                .style = .{ .direction = .row, .gap = 3, .align_items = .start },
                .fill = .{ .red = 60, .green = 70, .blue = 90 },
            });
            for (images[row * 3 ..][0..3]) |image| try builder.leaf(.{
                .style = .{
                    .width = .{ .points = @floatFromInt(image.width) },
                    .height = .{ .points = @floatFromInt(image.height) },
                    .shrink = 0,
                },
                .image = image.image,
            });
            builder.close();
        }
        builder.close();
    }
};

/// A round one, one with a corner of each kind inside a round card, one half clear, and one that is
/// wide enough to be painted in many pieces.
const Rounded = struct {
    const Context = core.Context(Rounded);
    const blue: scene.Color = .{ .red = 60, .green = 90, .blue = 160 };

    state: struct { opaque_photo: core.Image, clear: core.Image },

    pub fn describe(rounded: *const Rounded, _: *const Context, builder: *core.Builder) !void {
        const photo = rounded.state.opaque_photo;
        try builder.open(.{ .style = .{ .padding = .all(4), .gap = 4 } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 4 } });
        try one(builder, 46, 46, .{ .image = photo, .radius = 99 });
        try one(builder, 52, 46, .{
            .image = photo,
            .fill = blue,
            .style = .{ .padding = .all(4) },
            .paint = &.{ .corners = .{ .top_left = 20, .bottom_right = 12, .bottom_left = 4 } },
        });
        try one(builder, 46, 46, .{ .image = rounded.state.clear, .fill = blue, .radius = 10 });
        builder.close();
        try one(builder, 151, 61, .{ .image = photo, .radius = 24 });
        builder.close();
    }

    fn one(builder: *core.Builder, width: f32, height: f32, look: core.Element) !void {
        var element = look;
        element.style.width = .{ .points = width };
        element.style.height = .{ .points = height };
        element.style.shrink = 0;
        try builder.leaf(element);
    }
};

/// Turned, larger, smaller and moved, each one over the box where it is laid out. The large one is
/// painted in many pieces, and nothing may be seen where they meet.
const Posed = struct {
    const Context = core.Context(Posed);

    state: struct { photo: core.Image, clear: core.Image },

    pub fn describe(posed: *const Posed, _: *const Context, builder: *core.Builder) !void {
        const photo = posed.state.photo;
        const clear = posed.state.clear;
        try builder.open(.{ .style = .{ .padding = .all(10), .gap = 14 } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 14 } });
        try one(builder, 24, 24, .{ .image = photo }, .{ .turn = 0.4 });
        try one(builder, 24, 24, .{ .image = photo, .radius = 6 }, .{ .scale = 1.4 });
        try one(builder, 24, 24, .{ .image = photo }, .{ .x = 5.4, .y = -5.4 });
        const tint: scene.Color = .{ .red = 90, .green = 250, .blue = 120 };
        try one(builder, 24, 24, .{ .image = clear, .tint = tint }, .{ .scale = 0.6, .turn = -2 });
        builder.close();
        try one(builder, 136, 40, .{ .image = photo, .radius = 12 }, .{ .turn = 0.2, .y = 6 });
        builder.close();
    }

    fn one(
        builder: *core.Builder,
        width: f32,
        height: f32,
        look: core.Element,
        pose: scene.Pose,
    ) !void {
        var element = look;
        element.fill = .{ .red = 60, .green = 90, .blue = 160 };
        element.paint = &.{ .pose = pose, .fit = .cover };
        try Rounded.one(builder, width, height, element);
    }
};

fn posed_images(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{.of(Posed, 1)},
        .fonts = null,
        .images = .{
            .count_max = 2,
            .pixels_bytes_max = 64 << 10,
            .file_bytes_max = 16 << 10,
        },
    });
    defer ui.deinit(gpa);
    const photo = try ui.load_image(samples.jpeg);
    const clear = try ui.load_image(samples.clear);
    ui.show(try ui.create(Posed, .{ .state = .{ .photo = photo.image, .clear = clear.image } }));
    try draw(&ui, target, glyphs);
}

/// The same drawing as each kind of frame, and the ways to show one in a box.
const Shown = struct {
    const Context = core.Context(Shown);

    state: struct {},

    pub fn describe(_: *const Shown, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{
            .style = .{ .padding = .all(3), .gap = 3, .direction = .row, .wrap = true },
            .fill = .{ .red = 40, .green = 60, .blue = 90 },
        });
        // Larger than they are, so that what is between two texels is seen.
        for (0..4) |index| try box(builder, @intCast(index), 38, 30, .{});
        try box(builder, 0, 30, 30, .{ .radius = 15, .paint = &.{ .fit = .cover } });
        try box(builder, 1, 38, 38, .{ .radius = 6, .paint = &.{ .fit = .contain } });
        try box(builder, 2, 38, 30, .{ .paint = &.{
            .pose = .{ .turn = 0.4, .scale = 0.8 },
            .corners = .{ .top_left = 9, .bottom_right = 4 },
        } });
        try box(builder, 3, 12, 9, .{ .opacity = 0.5 });
        builder.close();
    }

    fn box(
        builder: *core.Builder,
        index: stdx.VideoIndex,
        width: f32,
        height: f32,
        given: core.Element,
    ) !void {
        var element = given;
        element.image = .video(index);
        element.style.width = .{ .points = width };
        element.style.height = .{ .points = height };
        element.style.shrink = 0;
        try builder.leaf(element);
    }
};

/// Of 7 by 5, so that its last colors are of one pixel. A frame has more in each row and below
/// than what is seen, which is white and must not show.
const VideoSample = struct {
    const width = 7;
    const height = 5;
    const row_bytes = 40;

    pixels: [row_bytes * (height + 1)]u8 = @splat(255),
    light: [row_bytes * (height + 1)]u8 = @splat(255),
    colors: [row_bytes * (height + 1)]u8 = @splat(255),

    fn init() VideoSample {
        var sample: VideoSample = .{};
        for (0..height) |y| for (0..width) |x| {
            const pixel = sample.pixels[y * row_bytes + x * 4 ..][0..4];
            pixel.* = .{ @intCast(x * 40), @intCast(y * 60), if (x == y) 255 else 30, 0 };
            sample.light[y * row_bytes + x] = @intCast(20 + x * 30 + y * 5);
            sample.colors[y / 2 * row_bytes + x / 2 * 2 ..][0..2].* = .{
                @intCast(60 + x / 2 * 50), @intCast(210 - y / 2 * 60),
            };
        };
        return sample;
    }

    fn frame(what: stdx.VideoFrame.What, colors: stdx.VideoFrame.Colors) stdx.VideoFrame {
        return .{ .width = width, .height = height, .what = what, .colors = colors };
    }
};

/// The graphics card copies from what it shows after this returns, so it stays until the end.
var shown_ui: ?runtime.Ui = null;

fn videos(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    if (shown_ui) |*last| last.deinit(std.heap.page_allocator);
    const room: stdx.VideoRoom = .{ .width_max = 16, .height_max = 9, .kind = .pixels };
    var planes = room;
    planes.kind = .planes;
    shown_ui = try .init(std.heap.page_allocator, .{
        .entities = &.{.of(Shown, 1)},
        .fonts = null,
        .videos = .{ room, room, planes, planes },
    });
    const ui = &shown_ui.?;
    const sample: VideoSample = .init();
    const pixels: stdx.VideoFrame.Plane = .{
        .bytes = &sample.pixels,
        .row_bytes = VideoSample.row_bytes,
    };
    const nv12: stdx.VideoFrame.What = .{ .nv12 = .{
        .light = .{ .bytes = &sample.light, .row_bytes = VideoSample.row_bytes },
        .color = .{ .bytes = &sample.colors, .row_bytes = VideoSample.row_bytes },
    } };
    try ui.show_video(0, VideoSample.frame(.{ .rgba = pixels }, .{}));
    try ui.show_video(1, VideoSample.frame(.{ .bgra = pixels }, .{}));
    try ui.show_video(2, VideoSample.frame(nv12, .{}));
    const others: stdx.VideoFrame.Colors = .{ .matrix = .bt601, .is_full_range = true };
    try ui.show_video(3, VideoSample.frame(nv12, others));
    ui.show(try ui.create(Shown, .{ .state = .{} }));
    try draw(ui, target, glyphs);
}

fn photos_round_and_larger(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{.of(Rounded, 1)},
        .fonts = null,
        .images = .{
            .count_max = 2,
            .pixels_bytes_max = 64 << 10,
            .file_bytes_max = 16 << 10,
        },
    });
    defer ui.deinit(gpa);
    const opaque_photo = try ui.load_image(samples.jpeg);
    const clear = try ui.load_image(samples.clear);
    ui.show(try ui.create(Rounded, .{ .state = .{
        .opaque_photo = opaque_photo.image,
        .clear = clear.image,
    } }));
    try draw(&ui, target, glyphs);
}

fn photos(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{.of(Window, 1)},
        .fonts = null,
        .images = .{
            .count_max = files.len,
            .pixels_bytes_max = 256 << 10,
            .file_bytes_max = 16 << 10,
        },
    });
    defer ui.deinit(gpa);
    var images: [files.len]core.LoadedImage = undefined;
    for (&images, files) |*image, bytes| image.* = try ui.load_image(bytes);
    ui.show(try ui.create(Window, .{ .state = .{ .images = images } }));
    try draw(&ui, target, glyphs);
    // The one that moves is seen, so it wants to go on.
    const view = ui.view();
    if (view.timers.?.deadline(view.context) == null) return error.NothingMoves;
}

fn draw(ui: *runtime.Ui, target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const view = ui.view();
    const wish = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = cases.width, .height = cases.height },
            .scale_120 = 120,
        },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.PhotosMissing;
}
