//! What an app draws freely, through the app: a chart that follows the size of its element, stars
//! with each rule, every end and corner of a line, dashes, a pie, an ellipse, a gradient, one that
//! is cut and one that is half clear.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const Case = @import("glyph_cases.zig").Case;
const cases = @import("cases.zig");

pub const all = [_]Case{.{ .name = "paths", .build = paths }};

const red: scene.Color = .{ .red = 230, .green = 70, .blue = 60 };
const blue: scene.Color = .{ .red = 80, .green = 150, .blue = 250 };
const yellow: scene.Color = .{ .red = 240, .green = 200, .blue = 60 };
const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };

const Window = struct {
    const Context = core.Context(Window);
    const Style = @FieldType(core.Element, "style");

    state: struct {} = .{},

    pub fn describe(_: *const Window, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(4), .gap = 4 } });
        try chart(builder);
        try builder.open(.{ .style = .{ .direction = .row, .gap = 4 } });
        try star(builder, .nonzero);
        try star(builder, .evenodd);
        try pie(builder);
        try ends(builder);
        builder.close();
        try builder.open(.{ .style = .{ .direction = .row, .gap = 4 } });
        try dashes(builder);
        try corners(builder);
        try cut(builder);
        builder.close();
        builder.close();
    }

    fn sized(width: f32, height: f32) Style {
        return .{
            .width = .{ .points = width },
            .height = .{ .points = height },
            .shrink = 0,
        };
    }

    /// In numbers of its own: 10 across and 1 down.
    fn chart(builder: *core.Builder) !void {
        const values = [_]f32{ 0.7, 0.5, 0.6, 0.2, 0.35, 0.3, 0.75, 0.6, 0.15, 0.4, 0.1 };
        var pen = try builder.open_drawing(.{
            .style = .{ .height = .{ .points = 38 }, .padding = .all(3), .shrink = 0 },
            .fill = .{ .red = 30, .green = 34, .blue = 44 },
            .radius = 4,
        }, .{ .space = .{ 10, 1 } });
        for (values, 0..) |value, x| try pen.line(.{ @floatFromInt(x), value });
        try pen.line(.{ 10, 1 });
        try pen.line(.{ 0, 1 });
        try pen.close();
        var clear = blue;
        clear.alpha = 0;
        var half = blue;
        half.alpha = 160;
        try pen.paint(.{ .fill = .{ .color = half, .gradient = .{ .to = clear } } });
        for (values, 0..) |value, x| try pen.line(.{ @floatFromInt(x), value });
        try pen.paint(.{ .line = .{ .color = blue, .width = 2, .join = .round, .cap = .round } });
        // Over the drawing, as any other child.
        try builder.leaf(.{ .style = sized(10, 4), .fill = yellow, .radius = 2 });
        builder.close();
    }

    fn star(builder: *core.Builder, rule: scene.drawing.Rule) !void {
        var pen = try builder.open_drawing(.{ .style = sized(34, 34) }, .{ .space = .{ 2, 2 } });
        for (0..5) |index| {
            const turn = @as(f32, @floatFromInt(index)) * 4 * std.math.pi / 5.0;
            try pen.line(.{ 1 + 0.95 * @sin(turn), 1 - 0.95 * @cos(turn) });
        }
        try pen.close();
        try pen.paint(.{
            .fill = .{ .color = red, .rule = rule, .gradient = .{ .to = yellow, .angle = 0 } },
            .line = .{ .color = white, .width = 1 },
        });
        builder.close();
    }

    fn pie(builder: *core.Builder) !void {
        const element: core.Element = .{ .style = sized(34, 34), .opacity = 0.5 };
        var pen = try builder.open_drawing(element, .{ .space = .{ 2, 2 } });
        const starts = [_]f32{ -1.5, 0.4, 2.9, 4.783 };
        for (starts[0..3], starts[1..], [_]scene.Color{ red, blue, yellow }) |from, to, color| {
            try pen.move(.{ 1, 1 });
            try pen.arc(.{ 1, 1 }, .{ 1, 1 }, from, to);
            try pen.close();
            try pen.paint(.{ .fill = .{ .color = color } });
        }
        try pen.ellipse(.{ 1, 1 }, .{ 0.5, 0.25 });
        try pen.paint(.{ .fill = .{ .color = white } });
        builder.close();
    }

    /// In points, because nothing says how many numbers it measures.
    fn ends(builder: *core.Builder) !void {
        var pen = try builder.open_drawing(.{ .style = sized(34, 34) }, .{});
        for ([_]scene.drawing.Cap{ .butt, .round, .square }, 0..) |cap, index| {
            const y = 6 + 11 * @as(f32, @floatFromInt(index));
            try pen.move(.{ 6, y });
            try pen.line(.{ 28, y });
            try pen.paint(.{ .line = .{ .color = blue, .width = 7, .cap = cap } });
            try pen.move(.{ 6, y });
            try pen.line(.{ 28, y });
            try pen.paint(.{ .line = .{ .color = white } });
        }
        builder.close();
    }

    fn dashes(builder: *core.Builder) !void {
        var pen = try builder.open_drawing(.{ .style = sized(44, 34) }, .{});
        try pen.move(.{ 2, 30 });
        try pen.cubic(.{ 10, -10 }, .{ 30, 50 }, .{ 42, 4 });
        try pen.paint(.{ .line = .{ .color = yellow, .width = 2, .dashes = &.{ 5, 3 } } });
        try pen.move(.{ 2, 4 });
        try pen.quadratic(.{ 22, 40 }, .{ 42, 20 });
        const dots: []const f32 = &.{ 0, 5 };
        try pen.paint(.{ .line = .{ .color = red, .width = 3, .cap = .round, .dashes = dots } });
        builder.close();
    }

    fn corners(builder: *core.Builder) !void {
        var pen = try builder.open_drawing(.{ .style = sized(58, 34) }, .{});
        for ([_]scene.drawing.Join{ .miter, .round, .bevel }, 0..) |join, index| {
            const x = 4 + 18 * @as(f32, @floatFromInt(index));
            try pen.move(.{ x, 30 });
            try pen.line(.{ x + 6, 8 });
            try pen.line(.{ x + 12, 30 });
            try pen.paint(.{ .line = .{ .color = blue, .width = 5, .join = join, .miter = 8 } });
        }
        builder.close();
    }

    /// Larger than its element, which cuts it, and the box around cuts both.
    fn cut(builder: *core.Builder) !void {
        try builder.open(.{ .style = sized(30, 34), .clips = true });
        var pen = try builder.open_drawing(.{ .style = sized(60, 24) }, .{});
        try pen.ellipse(.{ 20, 12 }, .{ 17, 15 });
        try pen.paint(.{
            .fill = .{ .color = red, .gradient = .{ .to = blue } },
            .line = .{ .color = white, .width = 3 },
        });
        builder.close();
        builder.close();
    }
};

fn paths(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var ui: runtime.Ui = try .init(gpa, .{ .entities = &.{.of(Window, 1)}, .fonts = null });
    defer ui.deinit(gpa);
    ui.show(try ui.create(Window, .{}));
    const view = ui.view();
    const wish = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{
            .size = .{ .width = cases.width, .height = cases.height },
            .scale_120 = 120,
        },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.DrawingsMissing;
    if (ui.inner.drawings.refused_count > 0) return error.DrawingRefused;
}
