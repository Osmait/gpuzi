//! What is drawn: the same primitives for every variant, in paint order.

const std = @import("std");
const assert = std.debug.assert;

pub const width = 1920;
pub const height = 1080;
pub const rows = 3_000;
pub const glyphs_per_row = 10;
pub const panels = 60;
pub const primitives_max = rows * (1 + glyphs_per_row) + panels;

/// Also the instance of the single pipeline.
pub const Primitive = extern struct {
    rect: [4]f32,
    color: [4]f32,
    border_color: [4]f32 = @splat(0),
    /// Radius, border width, shadow blur, unused.
    shape: [4]f32 = @splat(0),
    uv: [4]f32 = @splat(0),
    /// The kind, and 12 bytes of padding.
    kind: [4]f32,

    pub const rectangle = 0;
    pub const glyph = 1;
};

pub const Rectangle = extern struct {
    rect: [4]f32,
    color: [4]f32,
    border_color: [4]f32,
    shape: [4]f32,
};

pub const Glyph = extern struct { rect: [4]f32, color: [4]f32, uv: [4]f32 };

pub const Kind = enum { list, panels };

pub fn build(kind: Kind, target: *[primitives_max]Primitive) []const Primitive {
    var count: u32 = 0;
    if (kind == .panels) for (0..panels) |index| {
        const step: f32 = @floatFromInt(index);
        target[count] = .{
            .rect = .{ 20 + step * 16, 20 + step * 7, 900, 600 },
            .color = .{ 0.15, 0.15 + step / 200, 0.25, 0.9 },
            .border_color = .{ 0.5, 0.5, 0.6, 1 },
            .shape = .{ 12, 1, 24, 0 },
            .kind = @splat(Primitive.rectangle),
        };
        count += 1;
    };
    for (0..rows) |row| {
        const x: f32 = @floatFromInt(row / 100 * 64);
        const y: f32 = 10.8 * @as(f32, @floatFromInt(row % 100));
        const hue: f32 = @as(f32, @floatFromInt(row % 256)) / 255;
        target[count] = .{
            .rect = .{ x + 1, y + 0.5, 62, 9.8 },
            .color = .{ 0.2, 0.2 + 0.3 * hue, 0.6 - 0.3 * hue, 1 },
            .border_color = .{ 0.8, 0.8, 0.9, 1 },
            .shape = .{ 3, 1, 0, 0 },
            .kind = @splat(Primitive.rectangle),
        };
        count += 1;
        for (0..glyphs_per_row) |column| {
            const left = x + 2 + 6 * @as(f32, @floatFromInt(column));
            const cell = (row * 7 + column) % 256;
            const u = @as(f32, @floatFromInt(cell % 16)) / 16;
            const v = @as(f32, @floatFromInt(cell / 16)) / 16;
            target[count] = .{
                .rect = .{ left, y + 1.5, 5, 8 },
                .color = .{ 1, 1, 1, 1 },
                .uv = .{ u, v, u + 1.0 / 16.0, v + 1.0 / 16.0 },
                .kind = @splat(Primitive.glyph),
            };
            count += 1;
        }
    }
    assert(count <= primitives_max);
    return target[0..count];
}

pub const atlas_size = 512;

/// 256 cells with a ring of a different size in each one: content that is easy to tell apart.
pub fn draw_atlas(target: *[atlas_size * atlas_size]u8) void {
    for (target, 0..) |*texel, index| {
        const x = index % atlas_size;
        const y = index / atlas_size;
        const radius = 4 + @as(f32, @floatFromInt((y / 32 * 16 + x / 32) % 11));
        const dx = @as(f32, @floatFromInt(x % 32)) - 15.5;
        const dy = @as(f32, @floatFromInt(y % 32)) - 15.5;
        const distance = @abs(@sqrt(dx * dx + dy * dy) - radius);
        texel.* = @intFromFloat(255 * std.math.clamp(2.5 - distance, 0, 1));
    }
}
