//! Photos of each kind through the app, as large as they are: some of them half clear over a fill,
//! one that was taken on its side, and the first frame of one that moves.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const samples = @import("photo_samples");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");

pub const all = [_]Case{.{ .name = "photos", .build = photos }};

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
    // The one that moves is seen, so it wants to go on.
    if (view.timers.?.deadline(view.context) == null) return error.NothingMoves;
}
