//! The scenes with glyphs that have a reference image. Their bitmaps are made here, so no font can
//! change them.

const gpu = @import("gpu");
const scene = @import("scene");
const Color = scene.Color;
const Glyphs = gpu.Glyphs;
const Scene = scene.Scene;

pub const Case = struct {
    name: []const u8,
    build: *const fn (*Scene, *Glyphs) anyerror!void,
};

pub const all = [_]Case{
    .{ .name = "letters", .build = letters },
    .{ .name = "pictures", .build = pictures },
    .{ .name = "pictures_stretched", .build = stretched },
    .{ .name = "glyph_clipping", .build = clipping },
    .{ .name = "glyph_neighbours", .build = neighbours },
    .{ .name = "glyph_fractions", .build = fractions },
    .{ .name = "glyph_many", .build = many },
};

const red: Color = .{ .red = 243, .green = 100, .blue = 130 };
const green: Color = .{ .red = 120, .green = 210, .blue = 140 };
const white: Color = .{ .red = 255, .green = 255, .blue = 255 };
const black: Color = .{ .red = 0, .green = 0, .blue = 0 };

const disc_side = 24;
const ramp_width = 32;
const ramp_height = 12;

/// A letter O: the coverage goes from nothing to everything within one pixel.
const disc: [disc_side * disc_side]u8 = draw: {
    @setEvalBranchQuota(20_000);
    var pixels: [disc_side * disc_side]u8 = undefined;
    for (&pixels, 0..) |*pixel, index| {
        const x = @as(f32, index % disc_side) + 0.5 - disc_side / 2;
        const y = @as(f32, index / disc_side) + 0.5 - disc_side / 2;
        const distance = @sqrt(x * x + y * y);
        const ring = 2.5 - @abs(distance - 8.5);
        pixel.* = @round(255 * @max(0, @min(1, ring)));
    }
    break :draw pixels;
};

/// Every eighth of coverage, from left to right, and a full last column to see where it ends.
const ramp: [ramp_width * ramp_height]u8 = draw: {
    var pixels: [ramp_width * ramp_height]u8 = undefined;
    for (&pixels, 0..) |*pixel, index| {
        const x = index % ramp_width;
        pixel.* = if (x == ramp_width - 1) 255 else x / 4 * 36;
    }
    break :draw pixels;
};

/// Four colors, each one fading out towards the right, already multiplied by alpha.
const flag: [16 * 16 * 4]u8 = draw: {
    @setEvalBranchQuota(20_000);
    const rows = [_][3]u32{ .{ 255, 0, 0 }, .{ 0, 255, 0 }, .{ 0, 0, 255 }, .{ 255, 255, 255 } };
    var pixels: [16 * 16 * 4]u8 = undefined;
    for (0..16 * 16) |index| {
        const alpha = 255 - index % 16 * 17;
        for (rows[index / 16 / 4], 0..) |channel, position| {
            pixels[index * 4 + position] = channel * alpha / 255;
        }
        pixels[index * 4 + 3] = alpha;
    }
    break :draw pixels;
};

const full: [8 * 8]u8 = @splat(255);

fn rect(x: f32, y: f32, width: f32, height: f32) scene.Rect {
    return .{ .x = x, .y = y, .width = width, .height = height };
}

fn with_alpha(color: Color, alpha: u8) Color {
    return .{ .red = color.red, .green = color.green, .blue = color.blue, .alpha = alpha };
}

fn place(target: *Scene, glyph: gpu.Glyph, x: f32, y: f32, color: Color) !void {
    const source = glyph.source();
    try target.add_glyph(.{
        .bounds = rect(x, y, source.width, source.height),
        .source = source,
        .color = color,
    });
}

fn place_picture(target: *Scene, glyph: gpu.Glyph, x: f32, y: f32, alpha: u8) !void {
    const source = glyph.source();
    try target.add_glyph(.{
        .bounds = rect(x, y, source.width, source.height),
        .source = source,
        // Only the alpha counts, so this red must not be seen.
        .color = with_alpha(red, alpha),
        .is_picture = true,
    });
}

fn add_disc(glyphs: *Glyphs) !gpu.Glyph {
    return glyphs.add(.letter, 1, .{
        .width = disc_side,
        .height = disc_side,
        .pixels = &disc,
        .stride = disc_side,
    });
}

fn add_flag(glyphs: *Glyphs) !gpu.Glyph {
    return glyphs.add(.picture, 2, .{
        .width = 16,
        .height = 16,
        .pixels = &flag,
        .stride = 16 * 4,
    });
}

/// A green one, with a red one before it in the atlas and a blue one after it.
fn add_between_colors(glyphs: *Glyphs) !gpu.Glyph {
    const colors = [_][4]u8{
        .{ 255, 0, 0, 255 },
        .{ 0, 255, 0, 255 },
        .{ 0, 0, 255, 255 },
    };
    var middle: gpu.Glyph = undefined;
    for (colors, 10..) |color, name| {
        const pixels: [64][4]u8 = @splat(color);
        const glyph = try glyphs.add(.picture, name, .{
            .width = 8,
            .height = 8,
            .pixels = @ptrCast(&pixels),
            .stride = 32,
        });
        if (name == 11) middle = glyph;
    }
    if (middle.x != 8) return error.NotNeighbours;
    return middle;
}

/// Every coverage with several inks, over a dark and a light background, and over each other.
fn letters(target: *Scene, glyphs: *Glyphs) !void {
    try target.add_rectangle(.{ .bounds = rect(80, 0, 80, 120), .color = white });
    const ramp_glyph = try glyphs.add(.letter, 0, .{
        .width = ramp_width,
        .height = ramp_height,
        .pixels = &ramp,
        .stride = ramp_width,
    });
    const disc_glyph = try add_disc(glyphs);
    const inks = [_]Color{ white, black, red, with_alpha(green, 128), with_alpha(red, 0) };
    for (inks, 0..) |ink, index| {
        const y = 6 + @as(f32, @floatFromInt(index)) * 16;
        try place(target, ramp_glyph, 8, y, ink);
        try place(target, ramp_glyph, 120, y, ink);
    }
    for (0..7) |index| {
        const step: f32 = @floatFromInt(index);
        const ink = if (index % 2 == 0) red else with_alpha(green, 160);
        try place(target, disc_glyph, 8 + step * 18, 90, ink);
    }
}

fn pictures(target: *Scene, glyphs: *Glyphs) !void {
    try target.add_rectangle(.{ .bounds = rect(80, 0, 80, 120), .color = white });
    const glyph = try add_flag(glyphs);
    for ([_]u8{ 255, 128, 0 }, 0..) |alpha, index| {
        const y = 10 + @as(f32, @floatFromInt(index)) * 26;
        try place_picture(target, glyph, 20, y, alpha);
        try place_picture(target, glyph, 110, y, alpha);
        // Across the border of both backgrounds.
        try place_picture(target, glyph, 72, y, alpha);
    }
}

/// Larger and smaller than in the atlas, and cut. What is beside them there is red and blue, and
/// must not be seen, also at the edges.
fn stretched(target: *Scene, glyphs: *Glyphs) !void {
    const middle = try add_between_colors(glyphs);
    const flag_glyph = try add_flag(glyphs);
    try target.add_rectangle(.{ .bounds = rect(80, 0, 80, 120), .color = white });
    try place_stretched(target, middle, rect(4, 4, 30, 11), 255);
    try place_stretched(target, middle, rect(40, 4, 3, 5), 255);
    try place_stretched(target, middle, rect(50, 4, 8, 21), 128);
    try place_stretched(target, flag_glyph, rect(4, 30, 50, 40), 255);
    try place_stretched(target, flag_glyph, rect(60, 30, 40, 16), 255);
    try place_stretched(target, flag_glyph, rect(110, 30, 9, 7), 255);
    try place_stretched(target, flag_glyph, rect(60, 52, 40, 30), 128);
    target.push_clip(rect(112, 60, 30, 20.5));
    defer target.pop_clip();
    try place_stretched(target, flag_glyph, rect(105, 50, 45, 45), 255);
}

fn place_stretched(target: *Scene, glyph: gpu.Glyph, bounds: scene.Rect, alpha: u8) !void {
    try target.add_glyph(.{
        .bounds = bounds,
        .source = glyph.source(),
        .color = with_alpha(red, alpha),
        .is_picture = true,
        .is_stretched = true,
    });
}

/// Whole and fractional clips, and one that leaves a single column.
fn clipping(target: *Scene, glyphs: *Glyphs) !void {
    const disc_glyph = try add_disc(glyphs);
    const flag_glyph = try add_flag(glyphs);
    const clips = [_]scene.Rect{
        rect(16, 16, 12, 60),
        rect(56.5, 20.5, 14, 50),
        rect(98, 0, 1, 120),
        rect(130.25, 30, 60, 30.75),
    };
    for (clips, 0..) |clip, index| {
        const x = 10 + @as(f32, @floatFromInt(index)) * 40;
        target.push_clip(clip);
        try place(target, disc_glyph, x, 12, white);
        try place(target, disc_glyph, x + 0.5, 40, green);
        try place_picture(target, flag_glyph, x + 4, 62, 255);
        target.pop_clip();
    }
}

/// Glyphs that touch each other in the atlas. Only the one in the middle is drawn, so any other
/// color means that the shader read outside it.
fn neighbours(target: *Scene, glyphs: *Glyphs) !void {
    const middle = try add_between_colors(glyphs);
    const empty: [64]u8 = @splat(0);
    const around = try glyphs.add(.letter, 0, .{
        .width = 8,
        .height = 8,
        .pixels = &empty,
        .stride = 8,
    });
    const letter = try glyphs.add(.letter, 1, .{
        .width = 8,
        .height = 8,
        .pixels = &full,
        .stride = 8,
    });
    if (letter.x != 8 or around.x != 0) return error.NotNeighbours;
    for (0..8) |index| {
        const step: f32 = @floatFromInt(index);
        const x = 6 + step * 18 + step / 8;
        try place_picture(target, middle, x, 10 + step / 8, 255);
        try place(target, letter, x, 40 - step / 8, white);
        try place(target, around, x, 70, white);
    }
}

/// Columns of one pixel show at once any pixel that is missing, repeated or mixed with another.
fn fractions(target: *Scene, glyphs: *Glyphs) !void {
    var stripes: [12 * 12]u8 = undefined;
    for (&stripes, 0..) |*pixel, index| {
        const column = index % 12;
        const row = index / 12;
        const is_edge = column == 0 or row == 0 or column == 11 or row == 11;
        pixel.* = if (is_edge or column % 2 == 0) 255 else 0;
    }
    const glyph = try glyphs.add(.letter, 0, .{
        .width = 12,
        .height = 12,
        .pixels = &stripes,
        .stride = 12,
    });
    for (0..8) |index| {
        const step: f32 = @floatFromInt(index);
        const part = step / 8;
        try place(target, glyph, 4 + step * 19 + part, 10, white);
        try place(target, glyph, 4 + step * 19, 40 + part, white);
        // Beyond the left and the upper edge.
        try place(target, glyph, -6 + step * 19 - part, 80, green);
    }
    try place(target, glyph, 100, -6.5, red);
    try place(target, glyph, 154.5, 112.5, red);
}

/// More new glyphs than go in one call to copy them, each one with its own shade and size.
fn many(target: *Scene, glyphs: *Glyphs) !void {
    const columns = 16;
    for (0..columns * 12) |index| {
        const pixels: [64]u8 = @splat(@intCast(64 + index));
        const glyph = try glyphs.add(.letter, index, .{
            .width = @intCast(1 + index % 8),
            .height = @intCast(1 + index / columns % 8),
            .pixels = &pixels,
            .stride = 8,
        });
        const x: f32 = @floatFromInt(index % columns * 10);
        const y: f32 = @floatFromInt(index / columns * 10);
        try place(target, glyph, x, y, white);
    }
}
