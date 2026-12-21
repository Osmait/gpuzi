//! What a frame looks like: a list of primitives in paint order. Knows nothing about the GPU.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Reads PNG files into pixels, with no memory of its own.
pub const png = @import("png.zig");

/// Deeper nesting than this in one window is a mistake in the app.
pub const clip_depth_max = 32;

/// In pixels of the window, with the origin at the top left.
pub const Rect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,

    fn check(rect: Rect) void {
        assert(std.math.isFinite(rect.x));
        assert(std.math.isFinite(rect.y));
        assert(std.math.isFinite(rect.width));
        assert(std.math.isFinite(rect.height));
        assert(rect.width >= 0);
        assert(rect.height >= 0);
    }
};

/// Straight alpha: the shader multiplies.
pub const Color = extern struct {
    red: u8,
    green: u8,
    blue: u8,
    alpha: u8 = 255,

    pub const transparent: Color = .{ .red = 0, .green = 0, .blue = 0, .alpha = 0 };
};

pub const Rectangle = struct {
    bounds: Rect,
    color: Color,
    radius: f32 = 0,
    border_width: f32 = 0,
    border_color: Color = .transparent,
    /// Around its center, in radians, clockwise on the screen.
    turn: f32 = 0,
};

pub const Shadow = struct {
    /// Of what casts the shadow, already moved by its offset.
    bounds: Rect,
    color: Color,
    radius: f32 = 0,
    /// How far it fades, outwards and inwards.
    blur: f32,
    /// Around its center, in radians, clockwise on the screen.
    turn: f32 = 0,
};

/// A piece of a line from one point to another, with round ends so that the pieces of a line of
/// many points meet without gaps.
pub fn segment(from: [2]f32, to: [2]f32, width: f32, color: Color) Rectangle {
    assert(width > 0);
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    const length = @sqrt(dx * dx + dy * dy) + width;
    return .{
        .bounds = .{
            .x = (from[0] + to[0] - length) / 2,
            .y = (from[1] + to[1] - width) / 2,
            .width = length,
            .height = width,
        },
        .color = color,
        .radius = width / 2,
        .turn = std.math.atan2(dy, dx),
    };
}

/// A piece of an atlas, drawn at the size it has there.
pub const Glyph = struct {
    bounds: Rect,
    /// Where it is in the atlas, in whole texels.
    source: Rect,
    /// Tints a letter. Of a picture only its alpha counts.
    color: Color,
    is_picture: bool = false,
    /// Multiplies the colors of a picture: white leaves them as they are, and makes a white mask
    /// take this color. It travels as the border color, which a picture does not have.
    tint: Color = .{ .red = 255, .green = 255, .blue = 255 },
};

/// A glyph before it has a picture. Whoever knows the scale of the screen gives it one, and changes
/// it for a `Glyph`.
pub const NamedGlyph = struct {
    /// On the line where the letters stand.
    x: f32,
    y: f32,
    size: f32,
    /// The font and the glyph. The scene does not look inside.
    name: u32,
    color: Color,
};

/// An image before it has a picture, as `NamedGlyph` is a letter.
pub const NamedImage = struct {
    bounds: Rect,
    /// Which image. The scene does not look inside.
    name: u32,
    /// Of it only the alpha counts.
    color: Color = .{ .red = 255, .green = 255, .blue = 255, .alpha = 255 },
};

pub const Kind = enum(u32) {
    rectangle = 0,
    shadow = 1,
    /// One byte per texel says how much of it is covered. `color` is the ink.
    letter = 2,
    /// A glyph with its own colors, such as an emoji.
    picture = 3,
    /// Never reaches the graphics card.
    named_glyph = 4,
    /// Never reaches it either: it becomes a picture at the size of the screen.
    named_image = 5,
};

/// The instance that the GPU reads. ADR 0004 fixes its size.
pub const Primitive = extern struct {
    bounds: [4]f32,
    clip: Clip,
    /// Rectangle: radius, border width and turn. Shadow: radius, blur and turn. Letter and
    /// picture: the corner and the size in the atlas, in texels.
    parameters: [4]f32,
    color: Color,
    border_color: Color,
    kind: Kind,
    /// Of a `NamedGlyph` or a `NamedImage`.
    name: u32 = 0,

    comptime {
        assert(@sizeOf(Primitive) == 64);
    }
};

/// Corners instead of a size, so that intersecting is a minimum and a maximum.
pub const Clip = extern struct {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,

    /// Cuts nothing that a window can show. Finite, so that scaling it stays a number.
    pub const everywhere: Clip = .{ .left = -far, .top = -far, .right = far, .bottom = far };
    const far: f32 = 1 << 24;

    fn from(rect: Rect) Clip {
        return .{
            .left = rect.x,
            .top = rect.y,
            .right = rect.x + rect.width,
            .bottom = rect.y + rect.height,
        };
    }

    fn intersect(clip: Clip, other: Clip) Clip {
        return .{
            .left = @max(clip.left, other.left),
            .top = @max(clip.top, other.top),
            .right = @min(clip.right, other.right),
            .bottom = @min(clip.bottom, other.bottom),
        };
    }

    fn is_empty(clip: Clip) bool {
        return clip.left >= clip.right or clip.top >= clip.bottom;
    }
};

pub const Scene = struct {
    primitives: []Primitive,
    count: u32 = 0,
    clips: [clip_depth_max]Clip = undefined,
    clip_count: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!Scene {
        assert(capacity > 0);
        return .{ .primitives = try allocator.alloc(Primitive, capacity) };
    }

    pub fn deinit(scene: *Scene, allocator: std.mem.Allocator) void {
        allocator.free(scene.primitives);
        scene.* = undefined;
    }

    /// Starts again with an empty window. Every clip must have been popped.
    pub fn clear(scene: *Scene) void {
        assert(scene.clip_count == 0);
        scene.count = 0;
    }

    /// In paint order: the first one is at the back.
    pub fn items(scene: *const Scene) []const Primitive {
        return scene.primitives[0..scene.count];
    }

    /// What is added until `pop_clip` shows only inside `rect` and inside the clips around it.
    pub fn push_clip(scene: *Scene, rect: Rect) void {
        rect.check();
        assert(scene.clip_count < clip_depth_max);
        scene.clips[scene.clip_count] = scene.current_clip().intersect(.from(rect));
        scene.clip_count += 1;
    }

    pub fn pop_clip(scene: *Scene) void {
        assert(scene.clip_count > 0);
        scene.clip_count -= 1;
    }

    fn current_clip(scene: *const Scene) Clip {
        if (scene.clip_count > 0) return scene.clips[scene.clip_count - 1];
        const far = std.math.floatMax(f32);
        return .{ .left = -far, .top = -far, .right = far, .bottom = far };
    }

    pub fn add_rectangle(scene: *Scene, rectangle: Rectangle) error{SceneFull}!void {
        rectangle.bounds.check();
        assert(rectangle.radius >= 0);
        assert(rectangle.border_width >= 0);
        assert(std.math.isFinite(rectangle.turn));
        try scene.add(turned(.from(rectangle.bounds), rectangle.turn), .{
            .bounds = corner_and_size(rectangle.bounds),
            .clip = scene.current_clip(),
            .parameters = .{ rectangle.radius, rectangle.border_width, rectangle.turn, 0 },
            .color = rectangle.color,
            .border_color = rectangle.border_color,
            .kind = .rectangle,
        });
    }

    pub fn add_shadow(scene: *Scene, shadow: Shadow) error{SceneFull}!void {
        shadow.bounds.check();
        assert(shadow.radius >= 0);
        assert(shadow.blur > 0);
        assert(std.math.isFinite(shadow.turn));
        var reach: Clip = turned(.from(shadow.bounds), shadow.turn);
        reach.left -= shadow.blur;
        reach.top -= shadow.blur;
        reach.right += shadow.blur;
        reach.bottom += shadow.blur;
        try scene.add(reach, .{
            .bounds = corner_and_size(shadow.bounds),
            .clip = scene.current_clip(),
            .parameters = .{ shadow.radius, shadow.blur, shadow.turn, 0 },
            .color = shadow.color,
            .border_color = .transparent,
            .kind = .shadow,
        });
    }

    pub fn add_glyph(scene: *Scene, glyph: Glyph) error{SceneFull}!void {
        return scene.add_glyph_in(glyph, scene.current_clip());
    }

    /// With a clip that was worked out in another scene. The ones of this one do not cut it.
    pub fn add_glyph_in(scene: *Scene, glyph: Glyph, clip: Clip) error{SceneFull}!void {
        glyph.bounds.check();
        glyph.source.check();
        assert(glyph.source.x >= 0);
        assert(glyph.source.y >= 0);
        try scene.add(.from(glyph.bounds), .{
            .bounds = corner_and_size(glyph.bounds),
            .clip = clip,
            .parameters = corner_and_size(glyph.source),
            .color = glyph.color,
            .border_color = if (glyph.is_picture) glyph.tint else .transparent,
            .kind = if (glyph.is_picture) .picture else .letter,
        });
    }

    /// Nobody knows yet how far its picture reaches, so it counts as seen when some part of three
    /// times its size around it is.
    pub fn add_named_glyph(scene: *Scene, glyph: NamedGlyph) error{SceneFull}!void {
        assert(std.math.isFinite(glyph.x));
        assert(std.math.isFinite(glyph.y));
        assert(glyph.size > 0);
        const reach: Clip = .{
            .left = glyph.x - glyph.size,
            .top = glyph.y - 2 * glyph.size,
            .right = glyph.x + 2 * glyph.size,
            .bottom = glyph.y + glyph.size,
        };
        try scene.add(reach, .{
            .bounds = .{ glyph.x, glyph.y, glyph.size, 0 },
            .clip = scene.current_clip(),
            .parameters = @splat(0),
            .color = glyph.color,
            .border_color = .transparent,
            .kind = .named_glyph,
            .name = glyph.name,
        });
    }

    pub fn add_named_image(scene: *Scene, image: NamedImage) error{SceneFull}!void {
        const bounds = image.bounds;
        assert(std.math.isFinite(bounds.x) and std.math.isFinite(bounds.y));
        assert(bounds.width >= 0 and bounds.height >= 0);
        if (bounds.width == 0 or bounds.height == 0) return;
        try scene.add(.from(bounds), .{
            .bounds = .{ bounds.x, bounds.y, bounds.width, bounds.height },
            .clip = scene.current_clip(),
            .parameters = @splat(0),
            .color = image.color,
            .border_color = .transparent,
            .kind = .named_image,
            .name = image.name,
        });
    }

    /// Adds what another scene holds, `scale` times larger. The clips of this one do not cut it.
    pub fn add_scaled(scene: *Scene, others: []const Primitive, scale: f32) error{SceneFull}!void {
        assert(std.math.isFinite(scale));
        assert(scale > 0);
        assert(scene.clip_count == 0);
        if (others.len > scene.primitives.len - scene.count) return error.SceneFull;
        for (others, scene.primitives[scene.count..][0..others.len]) |other, *primitive| {
            // A glyph has to be drawn again at its new size, not made larger.
            assert(other.kind == .rectangle or other.kind == .shadow);
            primitive.* = other;
            for (&primitive.bounds) |*length| length.* *= scale;
            // The last two are a turn and nothing, which do not grow.
            for (primitive.parameters[0..2]) |*length| length.* *= scale;
            primitive.clip = .{
                .left = other.clip.left * scale,
                .top = other.clip.top * scale,
                .right = other.clip.right * scale,
                .bottom = other.clip.bottom * scale,
            };
        }
        scene.count += @intCast(others.len);
    }

    /// `reach` is everything the primitive can paint. What cannot be seen takes no place.
    fn add(scene: *Scene, reach: Clip, primitive: Primitive) error{SceneFull}!void {
        if (reach.intersect(primitive.clip).is_empty()) return;
        if (scene.count == scene.primitives.len) return error.SceneFull;
        scene.primitives[scene.count] = primitive;
        scene.count += 1;
    }
};

/// The upright box around a box turned around its center.
fn turned(box: Clip, turn: f32) Clip {
    if (turn == 0) return box;
    const half_width = (box.right - box.left) / 2;
    const half_height = (box.bottom - box.top) / 2;
    const cosine = @abs(@cos(turn));
    const sine = @abs(@sin(turn));
    const reach_x = cosine * half_width + sine * half_height;
    const reach_y = sine * half_width + cosine * half_height;
    const center_x = box.left + half_width;
    const center_y = box.top + half_height;
    return .{
        .left = center_x - reach_x,
        .top = center_y - reach_y,
        .right = center_x + reach_x,
        .bottom = center_y + reach_y,
    };
}

fn corner_and_size(rect: Rect) [4]f32 {
    return .{ rect.x, rect.y, rect.width, rect.height };
}

const white: Color = .{ .red = 255, .green = 255, .blue = 255 };

fn square(x: f32, y: f32, side: f32) Rectangle {
    return .{ .bounds = .{ .x = x, .y = y, .width = side, .height = side }, .color = white };
}

test "scene: a glyph says where it goes and where it comes from" {
    var scene: Scene = try .init(std.testing.allocator, 2);
    defer scene.deinit(std.testing.allocator);
    const bounds: Rect = .{ .x = 1, .y = 2, .width = 7, .height = 9 };
    const source: Rect = .{ .x = 30, .y = 40, .width = 7, .height = 9 };
    try scene.add_glyph(.{ .bounds = bounds, .source = source, .color = white });
    try scene.add_glyph(.{
        .bounds = bounds,
        .source = source,
        .color = white,
        .is_picture = true,
    });
    try std.testing.expectEqual([4]f32{ 1, 2, 7, 9 }, scene.items()[0].bounds);
    try std.testing.expectEqual([4]f32{ 30, 40, 7, 9 }, scene.items()[0].parameters);
    try std.testing.expectEqual(.letter, scene.items()[0].kind);
    try std.testing.expectEqual(.picture, scene.items()[1].kind);
}

test "scene: what another one holds is added larger, whole or not at all" {
    var first: Scene = try .init(std.testing.allocator, 2);
    defer first.deinit(std.testing.allocator);
    first.push_clip(.{ .x = 0, .y = 1, .width = 10, .height = 10 });
    try first.add_rectangle(.{
        .bounds = .{ .x = 1, .y = 2, .width = 3, .height = 4 },
        .color = white,
        .radius = 2,
        .border_width = 1,
    });
    first.pop_clip();
    var second: Scene = try .init(std.testing.allocator, 3);
    defer second.deinit(std.testing.allocator);
    try second.add_rectangle(square(0, 0, 1));
    try second.add_scaled(first.items(), 1.5);
    const added = second.items()[1];
    try std.testing.expectEqual([4]f32{ 1.5, 3, 4.5, 6 }, added.bounds);
    try std.testing.expectEqual([4]f32{ 3, 1.5, 0, 0 }, added.parameters);
    const clip: Clip = .{ .left = 0, .top = 1.5, .right = 15, .bottom = 16.5 };
    try std.testing.expectEqual(clip, added.clip);
    try second.add_scaled(first.items(), 1);
    try std.testing.expectError(error.SceneFull, second.add_scaled(first.items(), 1));
    try std.testing.expectEqual(3, second.items().len);
}

test "scene: empty, exactly full and one too many" {
    var scene: Scene = try .init(std.testing.allocator, 2);
    defer scene.deinit(std.testing.allocator);
    try std.testing.expectEqual(0, scene.items().len);
    try scene.add_rectangle(square(0, 0, 10));
    try scene.add_rectangle(square(5, 0, 10));
    try std.testing.expectError(error.SceneFull, scene.add_rectangle(square(9, 0, 10)));
    try std.testing.expectEqual(2, scene.items().len);
    try std.testing.expectEqual(5, scene.items()[1].bounds[0]);
    scene.clear();
    try std.testing.expectEqual(0, scene.items().len);
}

test "scene: a clip is the intersection of all the ones around it" {
    var scene: Scene = try .init(std.testing.allocator, 4);
    defer scene.deinit(std.testing.allocator);
    scene.push_clip(.{ .x = 10, .y = 10, .width = 100, .height = 100 });
    scene.push_clip(.{ .x = 50, .y = 0, .width = 100, .height = 40 });
    try scene.add_rectangle(square(0, 0, 200));
    const inner: Clip = .{ .left = 50, .top = 10, .right = 110, .bottom = 40 };
    try std.testing.expectEqual(inner, scene.items()[0].clip);
    scene.pop_clip();
    try scene.add_rectangle(square(0, 0, 200));
    const outer: Clip = .{ .left = 10, .top = 10, .right = 110, .bottom = 110 };
    try std.testing.expectEqual(outer, scene.items()[1].clip);
    scene.pop_clip();
}

test "scene: what cannot be seen takes no place" {
    var scene: Scene = try .init(std.testing.allocator, 1);
    defer scene.deinit(std.testing.allocator);
    try scene.add_rectangle(square(0, 0, 0));
    scene.push_clip(.{ .x = 0, .y = 0, .width = 10, .height = 10 });
    try scene.add_rectangle(square(10, 0, 5));
    scene.push_clip(.{ .x = 20, .y = 0, .width = 10, .height = 10 });
    try scene.add_rectangle(square(0, 0, 50));
    scene.pop_clip();
    try std.testing.expectEqual(0, scene.items().len);

    // The caster is outside and its shadow reaches inside.
    const caster: Rect = .{ .x = 12, .y = 0, .width = 5, .height = 5 };
    try scene.add_shadow(.{ .bounds = caster, .color = white, .blur = 3 });
    try std.testing.expectEqual(1, scene.items().len);
    scene.pop_clip();
}

test {
    _ = png;
}
