//! Photos of each kind through the app, as large as they are: some of them half clear over a fill,
//! one that was taken on its side, and the first frame of one that moves. And photos with round
//! corners, larger than they are.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const samples = @import("photo_samples");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");

pub const all = [_]Case{
    .{ .name = "photos", .build = photos },
    .{ .name = "photos_round_and_larger", .build = photos_round_and_larger },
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
    ui.show(try ui.store.create(Rounded, .{ .state = .{
        .opaque_photo = opaque_photo,
        .clear = clear,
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
    for (&images, files) |*image, bytes| {
        const name = try ui.load_image(bytes);
        const size = ui.images.size_of(name).?;
        image.* = .{ .image = name, .width = size[0], .height = size[1] };
    }
    ui.show(try ui.store.create(Window, .{ .state = .{ .images = images } }));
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
