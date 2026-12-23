//! What touches, on a screen with one and a half pixels for each unit: no line of what is behind it
//! is seen between two boxes nor between two images. And a clear border over a plain box and over
//! one with a gradient, which have to look the same.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");

pub const all = [_]Case{
    .{ .name = "edges", .build = edges },
};

const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
const blue: scene.Color = .{ .red = 40, .green = 90, .blue = 220 };
const line: scene.Color = .{ .red = 255, .green = 255, .blue = 255, .alpha = 64 };

/// Red on the left and green on the right, cut by a slanted line.
const flag = "<svg width='40' height='20'><rect width='40' height='20' fill='#c03030'/>" ++
    "<path d='M15 0H40V20H25Z' fill='#30a050'/></svg>";

const Window = struct {
    state: struct { tile: core.Image, flag: core.Image },

    pub fn describe(
        window: *const Window,
        _: *const core.Context(Window),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .direction = .row, .gap = 5, .padding = .all(3) } });
        try builder.open(.{ .style = .{ .width = .{ .points = 40 }, .gap = 5, .shrink = 0 } });
        try builder.open(.{});
        for (0..5) |_| try builder.leaf(.{
            .style = .{ .height = .{ .points = 7 }, .shrink = 0 },
            .fill = white,
        });
        builder.close();
        try builder.open(.{ .style = .{ .direction = .row } });
        for (0..7) |_| try builder.leaf(.{
            .style = .{ .height = .{ .points = 9 }, .grow = 1 },
            .fill = white,
        });
        builder.close();
        try builder.open(.{ .style = .{ .direction = .row } });
        for (0..5) |_| try builder.leaf(.{
            .style = .{ .width = .{ .points = 7 }, .height = .{ .points = 9 }, .shrink = 0 },
            .image = window.state.tile,
        });
        builder.close();
        builder.close();
        try builder.open(.{ .style = .{ .gap = 5, .align_items = .start } });
        for ([_]?scene.Gradient{ null, .{ .to = blue } }) |gradient| try builder.leaf(.{
            .style = .{ .width = .{ .points = 40 }, .height = .{ .points = 16 }, .shrink = 0 },
            .fill = blue,
            .paint = &.{ .gradient = gradient },
            .border_width = 4,
            .border_color = line,
        });
        // Larger than what is drawn of it.
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 48 }, .height = .{ .points = 24 }, .shrink = 0 },
            .image = window.state.flag,
        });
        builder.close();
        builder.close();
    }
};

fn edges(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var ui: runtime.Ui = try .init(gpa, .{
        .entities = &.{.of(Window, 1)},
        .fonts = null,
        .images = .{
            .count_max = 2,
            .pixels_bytes_max = 64,
            .drawings_bytes_max = 4 << 10,
            .drawn_side_max = 48,
        },
    });
    defer ui.deinit(gpa);
    const tile = try ui.inner.images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
    const large = (try ui.load_image(flag)).image;
    ui.show(try ui.create(Window, .{ .state = .{ .tile = tile, .flag = large } }));
    const view = ui.view();
    const wish = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = cases.width, .height = cases.height },
            .scale_120 = 180,
        },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.ImagesMissing;
}
