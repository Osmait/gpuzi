//! Turns what the interface wants to show, in its own units, into pixels of this screen. Boxes only
//! grow. Letters are drawn again at their new size, and kept in the memory of the graphics card for
//! the next frames.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const assert = stdx.assert;

/// What tells one drawing of a glyph from another.
const Key = packed struct(u128) {
    name: u32,
    /// In 64ths of a pixel.
    size: u32,
    /// Where it starts inside a pixel.
    step: u2,
    _: u62 = 0,
};

const steps = text.steps_per_pixel;

/// Adds `source` to `target`, `scale` times larger. True when some letter did not arrive in time
/// and drawing the same again would show it.
pub fn paint(
    fonts: *text.Fonts,
    glyphs: *gpu.Glyphs,
    source: []const scene.Primitive,
    scale: f32,
    target: *scene.Scene,
) error{SceneFull}!bool {
    assert(std.math.isFinite(scale));
    assert(scale > 0);
    var painter: Painter = .{ .fonts = fonts, .glyphs = glyphs, .scale = scale };
    for (source) |primitive| {
        if (primitive.kind == .named_glyph) {
            const glyph = painter.glyph(primitive) orelse continue;
            try target.add_glyph_in(glyph, scaled_clip(primitive.clip, scale));
        } else {
            try target.add_scaled(&.{primitive}, scale);
        }
    }
    return glyphs.wants_another_frame();
}

const Painter = struct {
    fonts: *text.Fonts,
    glyphs: *gpu.Glyphs,
    scale: f32,
    /// This frame can bring no more pixels, so there is no need to draw letters for it.
    is_full: bool = false,

    fn glyph(painter: *Painter, primitive: scene.Primitive) ?scene.Glyph {
        const name: text.Name = @bitCast(primitive.name);
        const font: text.FontId = @fromBackingInt(name.font);
        const is_picture = painter.fonts.has_pictures(font);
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
        const bitmap = painter.fonts.draw(font, .{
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
