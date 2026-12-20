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
