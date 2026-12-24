//! The scenes that have a reference image. Small, and each one about a single thing.

const std = @import("std");
const scene = @import("scene");
const Color = scene.Color;
const Scene = scene.Scene;

pub const width = 160;
pub const height = 120;
pub const primitives_max = 1_000;
pub const background: Color = .{ .red = 24, .green = 24, .blue = 37 };

const red: Color = .{ .red = 243, .green = 100, .blue = 130 };
const green: Color = .{ .red = 120, .green = 210, .blue = 140 };
const blue: Color = .{ .red = 100, .green = 150, .blue = 250 };
const white: Color = .{ .red = 240, .green = 240, .blue = 250 };
const black: Color = .{ .red = 0, .green = 0, .blue = 0 };

pub const Case = struct { name: []const u8, build: *const fn (*Scene) error{SceneFull}!void };

pub const all = [_]Case{
    .{ .name = "empty", .build = empty },
    .{ .name = "rectangles", .build = rectangles },
    .{ .name = "borders", .build = borders },
    .{ .name = "transparency", .build = transparency },
    .{ .name = "shadows", .build = shadows },
    .{ .name = "clipping", .build = clipping },
    .{ .name = "thousand", .build = thousand },
    .{ .name = "lines", .build = lines },
    .{ .name = "fills", .build = fills },
    .{ .name = "dashes", .build = dashes },
    .{ .name = "inner_shadows", .build = inner_shadows },
    .{ .name = "patterns", .build = patterns },
};

fn rect(x: f32, y: f32, rect_width: f32, rect_height: f32) scene.Rect {
    return .{ .x = x, .y = y, .width = rect_width, .height = rect_height };
}

fn with_alpha(color: Color, alpha: u8) Color {
    return .{ .red = color.red, .green = color.green, .blue = color.blue, .alpha = alpha };
}

fn empty(_: *Scene) error{SceneFull}!void {}

/// On and between pixels, sharp and rounded, and with more radius than fits.
fn rectangles(target: *Scene) error{SceneFull}!void {
    try target.add_rectangle(.{ .bounds = rect(10, 10, 40, 30), .color = red });
    try target.add_rectangle(.{ .bounds = rect(60.5, 10.5, 40, 30), .color = green });
    try target.add_rectangle(.{ .bounds = rect(110, 10, 40, 30), .color = blue, .radius = 8 });
    try target.add_rectangle(.{ .bounds = rect(10, 50, 60, 24), .color = white, .radius = 100 });
    try target.add_rectangle(.{ .bounds = rect(80, 50, 50, 50), .color = red, .radius = 25 });
    for (0..8) |index| {
        const offset: f32 = @floatFromInt(index);
        const x = 10 + offset * 6;
        try target.add_rectangle(.{ .bounds = rect(x, 84, 1, 20), .color = white });
    }
}

fn borders(target: *Scene) error{SceneFull}!void {
    for (0..3) |index| {
        const step: f32 = @floatFromInt(index);
        const x = 10 + step * 48;
        try target.add_rectangle(.{
            .bounds = rect(x, 10, 40, 44),
            .color = blue,
            .radius = step * 7,
            .border_width = 1 + step * 2,
            .border_color = white,
        });
        try target.add_rectangle(.{
            .bounds = rect(x, 64, 40, 44),
            .color = .transparent,
            .radius = step * 7,
            .border_width = 1 + step * 2,
            .border_color = green,
        });
    }
}

/// The order matters: each one covers part of the ones before.
fn transparency(target: *Scene) error{SceneFull}!void {
    const colors = [_]Color{ red, green, blue, white };
    for (colors, 0..) |color, index| {
        const step: f32 = @floatFromInt(index);
        try target.add_rectangle(.{
            .bounds = rect(15 + step * 22, 15 + step * 12, 60, 50),
            .color = with_alpha(color, 128),
            .radius = 6,
        });
    }
}

fn shadows(target: *Scene) error{SceneFull}!void {
    try target.add_rectangle(.{ .bounds = rect(0, 0, width, height), .color = white });
    for (0..3) |index| {
        const step: f32 = @floatFromInt(index);
        const card = rect(14 + step * 48, 20, 36, 30);
        try target.add_shadow(.{
            .bounds = rect(card.x, card.y + 2 + step, card.width, card.height),
            .color = with_alpha(black, 120),
            .radius = 4,
            .blur = 4 + step * 5,
        });
        try target.add_rectangle(.{ .bounds = card, .color = white, .radius = 4 });
    }
    const alone = rect(40, 76, 80, 26);
    try target.add_shadow(.{ .bounds = alone, .color = blue, .radius = 13, .blur = 10 });
}

/// Whole and fractional clips, nested, over every kind of primitive.
fn clipping(target: *Scene) error{SceneFull}!void {
    target.push_clip(rect(10, 10, 60, 100));
    try target.add_rectangle(.{ .bounds = rect(0, 0, width, 40), .color = red, .radius = 20 });
    target.push_clip(rect(30, 30, 100, 60));
    try target.add_rectangle(.{ .bounds = rect(0, 0, width, height), .color = green });
    target.pop_clip();
    try target.add_rectangle(.{ .bounds = rect(0, 100, width, 40), .color = blue });
    target.pop_clip();

    target.push_clip(rect(90.5, 20.5, 40, 40));
    try target.add_rectangle(.{ .bounds = rect(80, 0, 80, 80), .color = white });
    target.pop_clip();
    target.push_clip(rect(90, 70, 30, 40));
    try target.add_shadow(.{ .bounds = rect(100, 80, 40, 20), .color = red, .blur = 10 });
    target.pop_clip();
}

/// As many as criteria G1.4 and G1.5 ask for.
fn thousand(target: *Scene) error{SceneFull}!void {
    const columns = 40;
    for (0..primitives_max) |index| {
        const column: f32 = @floatFromInt(index % columns);
        const row: f32 = @floatFromInt(index / columns);
        try target.add_rectangle(.{
            .bounds = rect(column * 4, row * 4.8, 3.5, 4),
            .color = .{
                .red = @truncate(index * 3),
                .green = @truncate(index * 5),
                .blue = @truncate(index * 7),
            },
            .radius = 1,
        });
    }
}

/// Segments of a chart, thin and thick, and boxes, borders and shadows that turn around their
/// center.
fn lines(target: *Scene) error{SceneFull}!void {
    const points = [_][2]f32{
        .{ 8, 50 },  .{ 24, 20 },  .{ 40, 38 }, .{ 56, 12 },  .{ 72, 44 },
        .{ 88, 30 }, .{ 104, 34 }, .{ 120, 8 }, .{ 152, 26 },
    };
    for (points[0 .. points.len - 1], points[1..]) |from, to| {
        try target.add_rectangle(scene.segment(from, to, 1.5, white));
    }
    try target.add_rectangle(scene.segment(.{ 10, 64 }, .{ 70, 70 }, 6, green));
    try target.add_rectangle(scene.segment(.{ 80, 70 }, .{ 82, 58 }, 4, red));
    const turns = [_]f32{ std.math.pi / 6.0, std.math.pi / 4.0, -std.math.pi / 3.0 };
    for (turns, 0..) |turn, index| {
        const step: f32 = @floatFromInt(index);
        const box = rect(14 + step * 48, 84, 28, 20);
        try target.add_shadow(.{
            .bounds = rect(box.x, box.y + 3, box.width, box.height),
            .color = with_alpha(black, 160),
            .radius = 4,
            .blur = 4,
            .turn = turn,
        });
        try target.add_rectangle(.{
            .bounds = box,
            .color = blue,
            .radius = step * 4,
            .border_width = 2,
            .border_color = white,
            .turn = turn,
        });
    }
}

/// Gradients, a radius for each corner, a border for each side, and all of them at once.
fn fills(target: *Scene) error{SceneFull}!void {
    const right: scene.Gradient = .{ .to = blue, .angle = scene.Gradient.right };
    try target.add_rectangle(.{ .bounds = rect(6, 6, 34, 24), .color = red, .gradient = right });
    // One that fades keeps its color on the way.
    try target.add_rectangle(.{
        .bounds = rect(46, 6, 34, 24),
        .color = white,
        .radius = 8,
        .gradient = .{ .to = .transparent },
    });
    try target.add_rectangle(.{
        .bounds = rect(86, 6, 30, 24),
        .color = green,
        .gradient = .{ .to = black, .angle = std.math.pi / 4.0 },
        .border_width = 2,
        .border_color = white,
        .radius = 6,
    });
    try target.add_rectangle(.{
        .bounds = rect(122, 6, 32, 24),
        .color = blue,
        .corners = .{ .top_left = 12, .bottom_right = 6 },
    });
    try sides(target);
    try mixed(target);
}

fn sides(target: *Scene) error{SceneFull}!void {
    // One with the border around, which is still one shape.
    try target.add_rectangle(.{
        .bounds = rect(6, 38, 34, 30),
        .color = blue,
        .corners = .{ .top_left = 10, .top_right = 10 },
        .border_width = 2,
        .border_color = white,
    });
    try target.add_rectangle(.{
        .bounds = rect(46, 38, 34, 30),
        .color = black,
        .sides = .{ .bottom = 3 },
        .border_color = red,
    });
    try target.add_rectangle(.{
        .bounds = rect(86, 38, 30, 30),
        .color = black,
        .sides = .{ .left = 5, .top = 1, .right = 1, .bottom = 1 },
        .border_color = green,
        .radius = 10,
    });
    // Between two pixels, and only a border.
    try target.add_rectangle(.{
        .bounds = rect(122.5, 38.5, 31, 29),
        .color = .transparent,
        .sides = .{ .top = 4, .right = 2 },
        .border_color = white,
        .radius = 9,
    });
}

/// Borders of dashes, around and on one side, sharp and round, and waves of three thicknesses.
fn dashes(target: *Scene) error{SceneFull}!void {
    for (0..3) |index| {
        const step: f32 = @floatFromInt(index);
        try target.add_rectangle(.{
            .bounds = rect(8 + step * 50, 8, 42, 34),
            .color = if (index == 1) blue else .transparent,
            .radius = step * 8,
            .border_width = 1 + step,
            .border_color = white,
            .is_dashed = true,
        });
    }
    try target.add_rectangle(.{
        .bounds = rect(8, 52, 42, 20),
        .color = .transparent,
        .sides = .{ .bottom = 2 },
        .border_color = green,
        .is_dashed = true,
    });
    try target.add_rectangle(.{
        .bounds = rect(62, 50, 34, 24),
        .color = with_alpha(red, 128),
        .corners = .{ .top_left = 12 },
        .border_width = 2,
        .border_color = white,
        .is_dashed = true,
        .turn = std.math.pi / 6.0,
    });
    for ([_]f32{ 0.75, 1, 2 }, 0..) |thickness, index| {
        const step: f32 = @floatFromInt(index);
        try target.add_wave(.{
            .bounds = rect(8, 84 + step * 11, 100 + step * 20, 4 * thickness),
            .color = red,
            .thickness = thickness,
        });
    }
}

/// Pressed boxes, rings on the inside, light from a corner, and one that turns.
fn inner_shadows(target: *Scene) error{SceneFull}!void {
    try target.add_rectangle(.{ .bounds = rect(0, 0, width, height), .color = white });
    for (0..3) |index| {
        const step: f32 = @floatFromInt(index);
        const box = rect(10 + step * 48, 10, 40, 30);
        try target.add_rectangle(.{ .bounds = box, .color = green, .radius = step * 8 });
        try target.add_inner_shadow(.{
            .bounds = box,
            .color = with_alpha(black, 160),
            .radius = step * 8,
            .blur = 2 + step * 3,
            .y = 1 + step,
        });
    }
    const ring = rect(10, 50, 40, 30);
    try target.add_inner_shadow(.{ .bounds = ring, .color = red, .radius = 10, .spread = 3 });
    const corners: scene.Corners = .{ .top_left = 15, .bottom_right = 15 };
    const lit = rect(58, 50, 40, 30);
    try target.add_rectangle(.{ .bounds = lit, .color = blue, .corners = corners });
    try target.add_inner_shadow(.{
        .bounds = lit,
        .color = with_alpha(black, 200),
        .corners = corners,
        .blur = 4,
        .x = 4,
        .y = 4,
    });
    const turned = rect(108, 52, 36, 26);
    try target.add_rectangle(.{ .bounds = turned, .color = red, .radius = 5, .turn = 0.4 });
    try target.add_inner_shadow(.{
        .bounds = turned,
        .color = black,
        .radius = 5,
        .blur = 3,
        .y = 4,
        .turn = 0.4,
    });
    // More of it than fits: all of the box.
    const full = rect(10, 90, 40, 14);
    try target.add_inner_shadow(.{ .bounds = full, .color = blue, .radius = 4, .spread = 20 });
}

/// Stripes of each direction, thin ones and moved ones, squares, and both in round and turned
/// boxes.
fn patterns(target: *Scene) error{SceneFull}!void {
    const Stripes = scene.Pattern.Stripes;
    const rows = [_]Stripes{
        .{ .color = red, .width = 4, .gap = 6 },
        .{ .color = green, .width = 3, .gap = 3, .angle = scene.Pattern.backslash },
        .{ .color = blue, .width = 2, .gap = 4, .angle = 0 },
        .{ .color = white, .width = 0.5, .gap = 3.5, .angle = -std.math.pi / 2.0 },
    };
    for (rows, 0..) |stripes, index| {
        const step: f32 = @floatFromInt(index);
        try target.add_pattern(.{
            .bounds = rect(6 + step * 38, 6, 32, 24),
            .pattern = .{ .stripes = stripes },
            .radius = step * 4,
        });
        // A part of the way to the next one, and more than a whole one.
        var moved = stripes;
        moved.shift = 2 + step * 9;
        const box = rect(6 + step * 38, 36, 32, 14);
        try target.add_rectangle(.{ .bounds = box, .color = black });
        try target.add_pattern(.{ .bounds = box, .pattern = .{ .stripes = moved } });
    }
    for ([_]f32{ 1, 5, 6.5 }, 0..) |side, index| {
        const step: f32 = @floatFromInt(index);
        const color = with_alpha(white, 160);
        try target.add_pattern(.{
            .bounds = rect(6 + step * 38, 56, 32, 24),
            .pattern = .{ .squares = .{ .color = color, .side = side } },
            .corners = .{ .top_left = step * 6, .bottom_right = step * 8 },
        });
    }
    const turned = rect(122, 60, 28, 28);
    try target.add_rectangle(.{ .bounds = turned, .color = blue, .turn = 0.5 });
    try target.add_pattern(.{
        .bounds = turned,
        .pattern = .{ .squares = .{ .color = black, .side = 7 } },
        .turn = 0.5,
    });
    try target.add_pattern(.{
        .bounds = rect(12, 90, 90, 18),
        .pattern = .{ .stripes = .{ .color = green, .width = 8, .gap = 8 } },
        .radius = 9,
        .turn = -0.1,
    });
}

fn mixed(target: *Scene) error{SceneFull}!void {
    try target.add_shadow(.{
        .bounds = rect(12, 80, 40, 28),
        .color = black,
        .corners = .{ .top_right = 14, .bottom_left = 14 },
        .blur = 5,
    });
    try target.add_rectangle(.{
        .bounds = rect(12, 78, 40, 28),
        .color = red,
        .gradient = .{ .to = blue },
        .corners = .{ .top_right = 14, .bottom_left = 14 },
        .sides = .{ .left = 3, .bottom = 1 },
        .border_color = with_alpha(white, 128),
    });
    try target.add_rectangle(.{
        .bounds = rect(80, 82, 44, 22),
        .color = green,
        .gradient = .{ .to = red, .angle = scene.Gradient.right },
        .corners = .{ .top_left = 100 },
        .sides = .{ .right = 4 },
        .border_color = white,
        .turn = 0.3,
    });
}
