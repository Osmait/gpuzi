//! Painting only what changed gives the same picture as painting all of it. `check` looks at what
//! `Damage` says: every pixel that is different has to be inside. It goes for every system.
//! `window_images.zig` paints only that, in the window of a Mac.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");

pub const size: gpu.Size = .{ .width = 120, .height = 90 };
pub const shapes_max = 24;
const glyph_side = 8;
const frames_count = 600;
const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };

/// A list of shapes of any kind that changes a little from one frame to the next one.
pub const Changing = struct {
    prng: std.Random.DefaultPrng,
    shapes: [shapes_max]Shape = undefined,
    count: u32 = 0,
    /// How many glyphs there are to choose from.
    keys_count: u32,

    const Shape = struct { primitive: scene.Primitive, key: u32 };

    pub fn step(changing: *Changing) void {
        const random = changing.prng.random();
        for (0..random.uintAtMost(u32, 3)) |_| switch (random.uintLessThan(u32, 4)) {
            0 => if (changing.count < shapes_max) changing.insert(),
            1 => if (changing.count > 0) changing.remove(),
            else => if (changing.count > 0) {
                const index = random.uintLessThan(u32, changing.count);
                changing.shapes[index] = changing.any_shape();
            },
        };
    }

    fn insert(changing: *Changing) void {
        const index = changing.prng.random().uintAtMost(u32, changing.count);
        const after = changing.shapes[index .. changing.count + 1];
        @memmove(after[1..], after[0 .. after.len - 1]);
        changing.shapes[index] = changing.any_shape();
        changing.count += 1;
    }

    fn remove(changing: *Changing) void {
        const index = changing.prng.random().uintLessThan(u32, changing.count);
        const after = changing.shapes[index..changing.count];
        @memmove(after[0 .. after.len - 1], after[1..]);
        changing.count -= 1;
    }

    fn between(changing: *Changing, least: f32, most: f32) f32 {
        const part = changing.prng.random().float(f32);
        const place = least + part * (most - least);
        // Most of what an app draws is in whole pixels.
        return if (changing.prng.random().boolean()) @round(place) else place;
    }

    fn any_shape(changing: *Changing) Shape {
        const random = changing.prng.random();
        const kinds = [_]scene.Kind{
            .rectangle, .shadow,  .gradient, .frame,
            .pattern,   .letter,  .picture,  .inner_shadow,
            .letter,    .picture,
        };
        const kind = kinds[random.uintLessThan(usize, kinds.len)];
        const is_turned = random.uintLessThan(u32, 3) == 0;
        const is_cut = random.uintLessThan(u32, 3) == 0;
        const left = changing.between(0, 80);
        const top = changing.between(0, 60);
        const is_glyph = kind == .letter or kind == .picture;
        const is_posed = kind == .picture and is_turned;
        const has_own_size = !is_glyph or is_posed;
        return .{
            .key = random.uintLessThan(u32, changing.keys_count),
            .primitive = .{
                .bounds = .{
                    changing.between(-20, 110),
                    changing.between(-20, 80),
                    if (has_own_size) changing.between(1, 50) else glyph_side,
                    if (has_own_size) changing.between(1, 40) else glyph_side,
                },
                .clip = if (is_cut) .{
                    .left = left,
                    .top = top,
                    .right = left + changing.between(1, 40),
                    .bottom = top + changing.between(1, 40),
                } else .everywhere,
                .parameters = .{
                    changing.between(0, 12),
                    changing.between(0, 6),
                    if (is_turned) changing.between(-4, 4) else 0,
                    if (kind == .rectangle and !is_turned) 0 else changing.between(0, 5),
                },
                .color = any_color(random),
                .border_color = if (kind == .picture) white else any_color(random),
                .kind = kind,
                // The bit that says that a picture is posed, and which part of a turn it has.
                .name = if (is_posed) 32 | @as(u32, random.int(u16)) << 16 else 0,
            },
        };
    }

    fn any_color(random: std.Random) scene.Color {
        return .{
            .red = random.int(u8),
            .green = random.int(u8),
            .blue = random.int(u8),
            .alpha = if (random.boolean()) 255 else random.int(u8),
        };
    }

    /// The shapes as a frame has them, with their glyphs where they are now.
    pub fn build(changing: *const Changing, glyphs: *gpu.Glyphs, room: []scene.Primitive) !u32 {
        for (changing.shapes[0..changing.count], room[0..changing.count]) |*shape, *target| {
            target.* = shape.primitive;
            const kind: gpu.GlyphKind = switch (shape.primitive.kind) {
                .letter => .letter,
                .picture => .picture,
                else => continue,
            };
            // Each one is a color of its own, so a wrong one is seen.
            const shade: u8 = @intCast(40 + shape.key * 53 % 210);
            const pixels: [glyph_side * glyph_side * 4]u8 = @splat(shade);
            const glyph = glyphs.find(kind, shape.key) orelse try glyphs.add(kind, shape.key, .{
                .width = glyph_side,
                .height = glyph_side,
                .pixels = &pixels,
                .stride = glyph_side * kind.bytes_per_texel(),
            });
            const source = glyph.source();
            target.parameters = .{ source.x, source.y, source.width, source.height };
        }
        return changing.count;
    }
};

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = shapes_max,
    });
    defer offscreen.deinit(arena);
    const background: scene.Color = .{ .red = 30, .green = 40, .blue = 50 };
    var changing: Changing = .{ .prng = .init(7), .keys_count = 6 };
    var before: [shapes_max]scene.Primitive = undefined;
    var before_count: u32 = 0;
    const seen = try arena.alloc(u8, size.width * size.height * 4);
    var parts_count: u32 = 0;
    var different_count: u32 = 0;
    for (0..frames_count) |turn| {
        changing.step();
        const slot = offscreen.start();
        var now: [shapes_max]scene.Primitive = undefined;
        const count = try changing.build(&offscreen.glyphs, &now);
        try offscreen.submit(slot, background, now[0..count]);
        const pixels = try offscreen.wait(slot);
        const damage: gpu.Damage = .between(before[0..before_count], now[0..count], false);
        if (turn > 0) if (damage.area_in(size)) |area| {
            parts_count += 1;
            different_count += try check_outside(seen, pixels, area);
        };
        @memcpy(seen, pixels);
        @memcpy(before[0..count], now[0..count]);
        before_count = count;
    }
    // Otherwise nothing was looked at.
    if (parts_count < frames_count / 2) return error.AlwaysWhole;
    if (different_count < frames_count) return error.NothingChanged;
}

/// Returns how many pixels are different inside.
fn check_outside(before: []const u8, now: []const u8, area: anytype) !u32 {
    var count: u32 = 0;
    for (0..size.height) |y| for (0..size.width) |x| {
        const at = (y * size.width + x) * 4;
        if (std.mem.eql(u8, before[at..][0..4], now[at..][0..4])) continue;
        const is_across = x >= area.x and x < area.x + area.width;
        if (!is_across or y < area.y or y >= area.y + area.height) return error.ChangedOutside;
        count += 1;
    };
    return count;
}
