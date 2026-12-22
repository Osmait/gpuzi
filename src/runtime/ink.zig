//! Turns what the interface wants to show, in its own units, into pixels of this screen. Boxes only
//! grow. Letters are drawn again at their new size, and kept in the memory of the graphics card for
//! the next frames.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const Drawings = @import("drawings.zig").Drawings;
const Images = @import("images.zig").Images;
const Corner = @import("images.zig").Corner;
const Part = @import("images.zig").Part;
const assert = stdx.assert;

/// What tells one drawing of a glyph from another. An image is a picture too, so it says so.
const Key = packed struct(u128) {
    name: u32,
    /// In 64ths of a pixel. Of an image, its width and its height in pixels.
    size: u32,
    /// Where it starts inside a pixel.
    step: u2 = 0,
    is_image: bool = false,
    /// Of an image with round corners, which is cut in other pieces.
    is_round: bool = false,
    /// Which of its pieces, and which frame of one that moves.
    piece: u16 = 0,
    frame: u16 = 0,
    /// Of the only corner that the piece has, in 256ths of a pixel.
    radius: u27 = 0,
    /// Set in the keys of `drawings.zig`, which has its own.
    is_drawing: bool = false,
};

const steps = text.steps_per_pixel;

/// What letters and images come from. Either may be missing in an app that has none.
pub const Sources = struct {
    fonts: ?*text.Fonts = null,
    images: ?*Images = null,
    drawings: ?*Drawings = null,
    /// What the names of the drawings mean, which each window has its own.
    drawn: ?*const core.Drawings = null,
    /// For the images that move.
    now_ns: u64 = 0,
};

/// Adds `source` to `target`, `scale` times larger. True when some letter or image did not arrive
/// in time and drawing the same again would show it.
pub fn paint(
    sources: Sources,
    glyphs: *gpu.Glyphs,
    source: []const scene.Primitive,
    scale: f32,
    target: *scene.Scene,
) error{SceneFull}!bool {
    assert(std.math.isFinite(scale));
    assert(scale > 0);
    var painter: Painter = .{ .sources = sources, .glyphs = glyphs, .scale = scale };
    for (source) |primitive| {
        const glyph = switch (primitive.kind) {
            .named_glyph => painter.glyph(primitive),
            .named_image => {
                try painter.image(primitive, target);
                continue;
            },
            .named_drawing => {
                try painter.drawing(primitive, target);
                continue;
            },
            .rectangle, .shadow, .gradient, .frame, .letter, .picture, .strip => {
                try target.add_scaled(&.{primitive}, scale);
                continue;
            },
        };
        try target.add_glyph_in(glyph orelse continue, scaled_clip(primitive.clip, scale));
    }
    return glyphs.wants_another_frame();
}

const Painter = struct {
    sources: Sources,
    glyphs: *gpu.Glyphs,
    scale: f32,
    /// This frame can bring no more pixels, so there is no need to draw letters for it.
    is_full: bool = false,

    /// At whole pixels, so that it only has to be worked out again when its size changes.
    fn drawing(
        painter: *Painter,
        primitive: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const drawings = painter.sources.drawings orelse return;
        const drawn = painter.sources.drawn orelse return;
        if (painter.is_full) return;
        const scale = painter.scale;
        const x = @round(primitive.bounds[0] * scale);
        const y = @round(primitive.bounds[1] * scale);
        const inside = primitive.parameters;
        const space = drawn.space_of(primitive.name) orelse inside[2..4].*;
        drawings.paint(drawn.shapes_of(primitive.name), .{
            .corner = .{ x, y },
            .width = to_pixels(primitive.bounds[2] * scale),
            .height = to_pixels(primitive.bounds[3] * scale),
            .clip = scaled_clip(primitive.clip, scale),
            .opacity = @as(f32, @floatFromInt(primitive.color.alpha)) / 255,
            .before = .{
                .a = if (space[0] > 0) inside[2] / space[0] else 1,
                .d = if (space[1] > 0) inside[3] / space[1] else 1,
                .e = inside[0],
                .f = inside[1],
            },
            .scale = scale,
        }, painter.glyphs, target) catch |failure| switch (failure) {
            error.SceneFull => return error.SceneFull,
            error.UploadsFull => painter.is_full = true,
        };
    }

    /// At whole pixels, so that it is not blurred. A large one goes in pieces, and the ones that
    /// are not seen are not asked for.
    fn image(
        painter: *Painter,
        primitive: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const images = painter.sources.images orelse return;
        const id: core.Image = @fromBackingInt(@intCast(primitive.name));
        const sides = images.sides_of(id) orelse return;
        const side_max: f32 = @floatFromInt(sides.most);
        const x = @round(primitive.bounds[0] * painter.scale);
        const y = @round(primitive.bounds[1] * painter.scale);
        const size: [2]u32 = .{
            @intFromFloat(std.math.clamp(@round(primitive.bounds[2] * painter.scale), 1, side_max)),
            @intFromFloat(std.math.clamp(@round(primitive.bounds[3] * painter.scale), 1, side_max)),
        };
        const clip = scaled_clip(primitive.clip, painter.scale);
        const frames = images.show(id, painter.sources.now_ns);
        var radii = primitive.parameters;
        for (&radii) |*radius| radius.* *= painter.scale;
        const pieces: Pieces = .init(size, sides.piece, radii);
        for (0..pieces.rows.count * pieces.columns.count) |index| {
            const part = pieces.at(@intCast(index));
            const corner = pieces.corner_of(part);
            const bounds: scene.Rect = .{
                .x = x + @as(f32, @floatFromInt(part.x)),
                .y = y + @as(f32, @floatFromInt(part.y)),
                .width = @floatFromInt(part.width),
                .height = @floatFromInt(part.height),
            };
            if (scene.Clip.from(bounds).intersect(clip).is_empty()) continue;
            var key: Key = .{
                .name = primitive.name,
                .size = size[0] | size[1] << 16,
                .is_image = true,
                .is_round = pieces.is_round,
                .piece = @intCast(index),
                .frame = frames[0],
                .radius = if (corner) |round| @intFromFloat(round.radius * 256) else 0,
            };
            const entry = painter.piece_of(id, key, size, part, corner) orelse before: {
                // It did not arrive in time. The same piece of the last frame is better than none.
                key.frame = frames[1];
                break :before painter.glyphs.find(.picture, @bitCast(key)) orelse continue;
            };
            try target.add_glyph_in(.{
                .bounds = bounds,
                .source = entry.source(),
                // Of an image, the color is its tint, and how clear it is.
                .color = untinted(primitive.color),
                .is_picture = true,
                .tint = primitive.color,
            }, clip);
        }
    }

    fn piece_of(
        painter: *Painter,
        id: core.Image,
        key: Key,
        size: [2]u32,
        part: Part,
        corner: ?Corner,
    ) ?gpu.Glyph {
        if (painter.glyphs.find(.picture, @bitCast(key))) |entry| return entry;
        if (painter.is_full) return null;
        const bitmap = painter.sources.images.?.draw(id, size, part, corner) orelse return null;
        return painter.add(.picture, key, bitmap);
    }

    fn glyph(painter: *Painter, primitive: scene.Primitive) ?scene.Glyph {
        const fonts = painter.sources.fonts orelse return null;
        const name: text.Name = @bitCast(primitive.name);
        const font: text.FontId = @fromBackingInt(name.font);
        const is_picture = fonts.has_pictures(font);
        const size = @round(primitive.bounds[2] * painter.scale * 64);
        // Letters stand on whole pixels, or every line would be blurred in another way. To the
        // sides a quarter of a pixel is enough for the spaces between them to look even.
        const across = @round(primitive.bounds[0] * painter.scale * steps);
        const x = if (is_picture) @round(across / steps) else @floor(across / steps);
        const y = @round(primitive.bounds[1] * painter.scale);
        const key: Key = .{
            .name = primitive.name,
            .size = @intFromFloat(std.math.clamp(size, 1, text.size_max * 64)),
            .step = if (is_picture) 0 else @intFromFloat(across - x * steps),
        };
        const kind: gpu.GlyphKind = if (is_picture) .picture else .letter;
        const entry = painter.glyphs.find(kind, @bitCast(key)) orelse
            painter.draw(kind, font, name.index, key) orelse return null;
        if (entry.is_empty()) return null;
        return .{
            .bounds = .{
                .x = x + @as(f32, @floatFromInt(entry.offset[0])),
                .y = y + @as(f32, @floatFromInt(entry.offset[1])),
                .width = @floatFromInt(entry.width),
                .height = @floatFromInt(entry.height),
            },
            .source = entry.source(),
            .color = primitive.color,
            .is_picture = is_picture,
        };
    }

    fn draw(
        painter: *Painter,
        kind: gpu.GlyphKind,
        font: text.FontId,
        index: u32,
        key: Key,
    ) ?gpu.Glyph {
        if (painter.is_full) return null;
        const bitmap = painter.sources.fonts.?.draw(font, .{
            .glyph = index,
            .size_64 = key.size,
            .step = key.step,
        });
        // What has nothing to show is remembered too, or it would be drawn in every frame.
        const drawn: gpu.Bitmap = if (bitmap) |some| .{
            .width = some.width,
            .height = some.height,
            .offset = .{ to_offset(some.left), to_offset(some.top) },
            .pixels = some.pixels,
            .stride = some.width * kind.bytes_per_texel(),
        } else .{ .width = 0, .height = 0, .pixels = &.{}, .stride = 0 };
        return painter.add(kind, key, drawn);
    }

    fn add(painter: *Painter, kind: gpu.GlyphKind, key: Key, drawn: gpu.Bitmap) ?gpu.Glyph {
        return painter.glyphs.add(kind, @bitCast(key), drawn) catch |failure| switch (failure) {
            error.UploadsFull => {
                painter.is_full = true;
                return null;
            },
            // The others may still fit.
            error.AtlasFull => return null,
        };
    }
};

/// How an image is cut to be painted. One with round corners is also cut through its middle, so
/// that no piece has more than one of them.
const Pieces = struct {
    columns: Cut,
    rows: Cut,
    is_round: bool,
    size: [2]u32,
    radii: [4]f32,

    fn init(size: [2]u32, side_max: u32, wanted: [4]f32) Pieces {
        const most = @as(f32, @floatFromInt(@min(size[0], size[1]))) / 2;
        var radii = wanted;
        // As exact as its key, so that what is kept is what would be drawn.
        for (&radii) |*radius| radius.* = @round(@min(radius.*, most) * 256) / 256;
        const is_round = @max(radii[0], radii[1], radii[2], radii[3]) > 0;
        return .{
            .columns = .init(size[0], side_max, is_round),
            .rows = .init(size[1], side_max, is_round),
            .is_round = is_round,
            .size = size,
            .radii = radii,
        };
    }

    fn at(pieces: *const Pieces, index: u32) Part {
        const across = pieces.columns.at(index % pieces.columns.count);
        const down = pieces.rows.at(index / pieces.columns.count);
        return .{ .x = across[0], .y = down[0], .width = across[1], .height = down[1] };
    }

    /// Null when none of it is cut by a corner.
    fn corner_of(pieces: *const Pieces, part: Part) ?Corner {
        if (!pieces.is_round) return null;
        const is_right = part.x >= pieces.columns.half;
        const is_low = part.y >= pieces.rows.half;
        const top: u2 = if (is_right) 1 else 0;
        const radius = pieces.radii[if (is_low) 3 - top else top];
        const reach: u32 = @intFromFloat(@ceil(radius));
        // How far the piece is from the sides that meet in its corner.
        const beside = if (is_right) pieces.size[0] - part.x - part.width else part.x;
        const above = if (is_low) pieces.size[1] - part.y - part.height else part.y;
        if (@max(beside, above) >= reach) return null;
        return .{
            .radius = radius,
            .distance = .{ beside, above },
            .is_right = is_right,
            .is_low = is_low,
        };
    }
};

/// One side of an image, in pieces.
const Cut = struct {
    side_max: u32,
    length: u32,
    /// Where the second half starts. With only one, there where it ends.
    half: u32,
    first_count: u32,
    count: u32,

    fn init(length: u32, side_max: u32, is_halved: bool) Cut {
        // A single pixel has no two halves.
        const half = if (is_halved and length > 1) length / 2 else length;
        const first_count = std.math.divCeil(u32, half, side_max) catch unreachable;
        const others = std.math.divCeil(u32, length - half, side_max) catch unreachable;
        return .{
            .side_max = side_max,
            .length = length,
            .half = half,
            .first_count = first_count,
            .count = first_count + others,
        };
    }

    /// Where the piece starts and how long it is.
    fn at(cut: Cut, index: u32) [2]u32 {
        assert(index < cut.count);
        const is_first = index < cut.first_count;
        const start = if (is_first)
            index * cut.side_max
        else
            cut.half + (index - cut.first_count) * cut.side_max;
        const end = if (is_first) cut.half else cut.length;
        return .{ start, @min(cut.side_max, end - start) };
    }
};

fn to_pixels(length: f32) u32 {
    return @intFromFloat(std.math.clamp(@round(length), 0, 1 << 24));
}

/// White with the same alpha: how clear it is, with no color of its own.
fn untinted(color: scene.Color) scene.Color {
    return .{ .red = 255, .green = 255, .blue = 255, .alpha = color.alpha };
}

fn to_offset(distance: i32) i16 {
    return @intCast(std.math.clamp(distance, std.math.minInt(i16), std.math.maxInt(i16)));
}

fn scaled_clip(clip: scene.Clip, scale: f32) scene.Clip {
    return .{
        .left = clip.left * scale,
        .top = clip.top * scale,
        .right = clip.right * scale,
        .bottom = clip.bottom * scale,
    };
}
