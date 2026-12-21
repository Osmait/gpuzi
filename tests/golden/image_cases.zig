//! Images read from PNG files and drawn through the app: as large as they are, smaller, stretched,
//! half transparent over a fill, tinted, and cut by a box around them.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");
const png = @import("png.zig");

pub const all = [_]Case{
    .{ .name = "decoded_images", .build = decoded_images },
};

const side = 16;

const Window = struct {
    state: struct { opaque_image: core.Image, faded: core.Image },

    pub fn describe(
        window: *const Window,
        _: *const core.Context(Window),
        builder: *core.Builder,
    ) !void {
        const solid = window.state.opaque_image;
        const faded = window.state.faded;
        try builder.open(.{ .style = .{ .padding = .all(6), .gap = 6, .align_items = .start } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 6, .align_items = .start } });
        try image(builder, solid, side, side, .transparent);
        try image(builder, solid, side / 2, side / 2, .transparent);
        try image(builder, solid, 3 * side, side, .transparent);
        try image(builder, faded, 2 * side, 2 * side, .{ .red = 200, .green = 60, .blue = 60 });
        builder.close();
        // Tinted: the white frame and the diagonal take the color, and the rest is darker.
        try builder.leaf(.{
            .style = .{ .width = .{ .points = side }, .height = .{ .points = side } },
            .image = solid,
            .tint = .{ .red = 90, .green = 200, .blue = 250 },
        });
        // Its box is smaller than the image, and cuts it.
        try builder.open(.{
            .style = .{ .width = .{ .points = 40 }, .height = .{ .points = 20 } },
            .clips = true,
        });
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = 3 * side },
                .height = .{ .points = 3 * side },
                .shrink = 0,
            },
            .image = solid,
        });
        builder.close();
        builder.close();
    }

    fn image(
        builder: *core.Builder,
        which: core.Image,
        width: f32,
        height: f32,
        fill: scene.Color,
    ) !void {
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = width },
                .height = .{ .points = height },
                .padding = if (fill.alpha > 0) .all(2) else .{},
            },
            .fill = fill,
            .image = which,
        });
    }
};

fn decoded_images(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{.of(Window, 1)},
        .fonts = null,
        .images = .{
            .count_max = 2,
            .pixels_bytes_max = 2 * side * side * 4,
            .file_bytes_max = 8_192,
        },
    });
    defer ui.deinit(gpa);
    const opaque_image = try ui.load_image(try png.encode(arena, try squares(arena, 255)));
    const faded = try ui.load_image(try png.encode(arena, try squares(arena, 128)));
    ui.show(try ui.store.create(Window, .{ .state = .{
        .opaque_image = opaque_image,
        .faded = faded,
    } }));
    const view = ui.view();
    const wish = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = cases.width, .height = cases.height },
            .scale_120 = 120,
        },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.ImagesMissing;
}

/// Four colored quarters, a white frame and a diagonal, so that a wrong row, column or order of
/// channels shows.
fn squares(arena: std.mem.Allocator, alpha: u8) !png.Image {
    const pixels = try arena.alloc(u8, side * side * 4);
    for (0..side) |y| for (0..side) |x| {
        const edge = x == 0 or y == 0 or x == side - 1 or y == side - 1;
        const color: [3]u8 = if (edge or x == y)
            .{ 255, 255, 255 }
        else if (x < side / 2 and y < side / 2)
            .{ 230, 50, 50 }
        else if (y < side / 2)
            .{ 50, 200, 80 }
        else if (x < side / 2)
            .{ 60, 90, 230 }
        else
            .{ 240, 200, 40 };
        pixels[(y * side + x) * 4 ..][0..4].* = .{ color[0], color[1], color[2], alpha };
    };
    return .{ .width = side, .height = side, .pixels = pixels };
}
