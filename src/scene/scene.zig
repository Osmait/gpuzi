//! What a frame looks like: a list of primitives in paint order. Knows nothing about the GPU.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const color_profile = @import("color_profile.zig");
/// Reads PNG files into pixels, with no memory of its own.
pub const png = @import("png.zig");

/// Pictures of files of every kind with pixels, and those that move.
pub const photo = @import("photo.zig");
pub const Movie = @import("movie.zig").Movie;

/// Reads SVG files and draws them at any size, with no memory of its own.
pub const svg = @import("svg.zig");

/// Works out how much of each pixel the shapes of a drawing cover.
pub const strips = @import("strips.zig");
pub const cuts = @import("cuts.zig");

/// The shapes of a drawing: how they are written, and how they are read again.
pub const drawing = @import("drawing.zig");

/// Of a drawing, and of a line of an SVG.
pub const Matrix = @import("svg_path.zig").Matrix;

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

    /// The one that looks as this one of sRGB does, for an app whose colors are others.
    pub fn from_srgb(color: Color, colors: stdx.Colors) Color {
        const shown = colors.from_srgb(.{ color.red, color.green, color.blue });
        return .{ .red = shown[0], .green = shown[1], .blue = shown[2], .alpha = color.alpha };
    }

    /// With this part of its alpha, from 0 to 1. One outside of that, as a spring gives when it
    /// goes over its place, is the nearest of both. What is no number changes nothing.
    pub fn faded(color: Color, opacity: f32) Color {
        if (opacity == 1) return color;
        var result = color;
        const alpha: f32 = @floatFromInt(color.alpha);
        result.alpha = @intFromFloat(@round(std.math.clamp(alpha * opacity, 0, alpha)));
        return result;
    }
};

pub const Rectangle = struct {
    bounds: Rect,
    color: Color,
    radius: f32 = 0,
    border_width: f32 = 0,
    border_color: Color = .transparent,
    /// Around its center, in radians, clockwise on the screen.
    turn: f32 = 0,
    gradient: ?Gradient = null,
    /// Instead of `radius`.
    corners: ?Corners = null,
    /// Instead of `border_width`.
    sides: ?Sides = null,
    /// Its border is made of dashes three times as long as it is wide, with two between them. They
    /// grow or shrink a little so that each side has the same at both ends.
    is_dashed: bool = false,
};

/// A line that goes up and down inside its bounds, such as the one under a word that is wrong.
pub const Wave = struct {
    /// A whole wave is twice as long as they are tall. It always starts in the middle.
    bounds: Rect,
    color: Color,
    thickness: f32,
};

/// From the color of a box, on one side of it, to another one on the opposite side. The colors are
/// mixed with their alpha, so one that fades does not turn gray on the way.
pub const Gradient = struct {
    to: Color,
    /// Where it goes, in radians. 0 is to the right, and it grows clockwise on the screen.
    angle: f32 = down,

    pub const right: f32 = 0;
    pub const down: f32 = std.math.pi / 2.0;
};

/// What is painted again and again over the fill of a box, in one color. It starts in its top left
/// corner, and turns with it.
pub const Pattern = union(enum) {
    stripes: Stripes,
    /// As those of a board to play on. The first one is painted, and the ones beside it are not.
    squares: Squares,

    pub const Stripes = struct {
        color: Color,
        width: f32,
        /// From one to the next.
        gap: f32,
        /// Where they go, in radians. 0 is to the right, and it grows clockwise on the screen.
        angle: f32 = slash,
        /// How far they are moved, to the right of where they go. Going from 0 to their width and
        /// their gap together, again and again, they move without an end.
        shift: f32 = 0,
    };
    pub const Squares = struct { color: Color, side: f32 };

    pub const slash: f32 = -std.math.pi / 4.0;
    pub const backslash: f32 = std.math.pi / 4.0;

    pub fn color(pattern: Pattern) Color {
        return switch (pattern) {
            inline else => |some| some.color,
        };
    }

    pub fn faded(pattern: Pattern, opacity: f32) Pattern {
        var result = pattern;
        switch (result) {
            inline else => |*some| some.color = some.color.faded(opacity),
        }
        return result;
    }
};

pub const PatternedBox = struct {
    bounds: Rect,
    pattern: Pattern,
    radius: f32 = 0,
    /// Instead of `radius`.
    corners: ?Corners = null,
    turn: f32 = 0,
};

/// How an image is drawn away from its place. What is around it and where it is clicked stay, so it
/// may change at every frame without another layout.
pub const Pose = struct {
    x: f32 = 0,
    y: f32 = 0,
    /// Of its size, around its center. Its pixels are those of its size without this, so an image
    /// that stays large is sharper with a larger box.
    scale: f32 = 1,
    /// Around its center, in radians, clockwise.
    turn: f32 = 0,

    pub const still: Pose = .{};

    pub fn is_still(pose: Pose) bool {
        return std.meta.eql(pose, still);
    }
};

/// The radius of each one.
pub const Corners = struct {
    top_left: f32 = 0,
    top_right: f32 = 0,
    bottom_right: f32 = 0,
    bottom_left: f32 = 0,

    pub fn all(radius: f32) Corners {
        return .{
            .top_left = radius,
            .top_right = radius,
            .bottom_right = radius,
            .bottom_left = radius,
        };
    }

    fn array(corners: Corners) [4]f32 {
        return .{
            corners.top_left, corners.top_right, corners.bottom_right, corners.bottom_left,
        };
    }
};

/// How wide the border of each one is.
pub const Sides = struct {
    left: f32 = 0,
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,

    fn array(sides: Sides) [4]f32 {
        return .{ sides.left, sides.top, sides.right, sides.bottom };
    }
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
    /// Instead of `radius`.
    corners: ?Corners = null,
};

/// On the inside of a box, as if light came in through it and its edge were higher.
pub const InnerShadow = struct {
    /// Of the box that it is inside of, without its border.
    bounds: Rect,
    color: Color,
    radius: f32 = 0,
    /// Instead of `radius`.
    corners: ?Corners = null,
    /// How far it fades from its edge, to both sides.
    blur: f32 = 0,
    /// Where the light goes: with a `y` of 2 the shadow is under the top edge.
    x: f32 = 0,
    y: f32 = 0,
    /// How much further in it comes from every side.
    spread: f32 = 0,
    /// Around the center of the box, in radians, clockwise on the screen.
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
    /// A letter with three texels for each pixel, so `source` is three times as wide.
    is_striped: bool = false,
    /// A picture that is as large as `bounds` say, and not as in the atlas. For a moment, while the
    /// one of the right size is on its way.
    is_stretched: bool = false,
    /// A picture whose `bounds` are not in whole pixels. It is stretched too.
    posed: ?Posed = null,
    /// Multiplies the colors of a picture: white leaves them as they are, and makes a white mask
    /// take this color. It travels as the border color, which a picture does not have.
    tint: Color = .{ .red = 255, .green = 255, .blue = 255 },

    pub const Posed = struct {
        /// One that `exact_turn` gave, or the pieces of an image would not meet.
        turn: f32,
        /// Its sides that are an edge of the image. Two pieces meet in the others.
        soft: Soft,
    };

    /// In the bits of the name of the primitive that the shaders read.
    pub const Soft = packed struct(u4) { left: bool, top: bool, right: bool, bottom: bool };

    const Name = packed struct(u32) {
        is_stretched: bool,
        soft: Soft = @bitCast(@as(u4, 0)),
        is_posed: bool = false,
        _: u10 = 0,
        turn: u16 = 0,
    };

    fn name(glyph: *const Glyph) u32 {
        const posed = glyph.posed orelse
            return @bitCast(Name{ .is_stretched = glyph.is_stretched });
        assert(glyph.is_picture);
        return @bitCast(Name{
            .is_stretched = true,
            .soft = posed.soft,
            .is_posed = true,
            .turn = turn_steps(posed.turn),
        });
    }

    /// Whether its size may be another one than in the atlas.
    pub fn is_stretched_in(primitive: *const Primitive) bool {
        return @as(Name, @bitCast(primitive.name)).is_stretched;
    }

    fn kind(glyph: *const Glyph) Kind {
        assert(!(glyph.is_picture and glyph.is_striped));
        assert(glyph.is_picture or !glyph.is_stretched);
        if (glyph.is_picture) return .picture;
        return if (glyph.is_striped) .striped_letter else .letter;
    }
};

/// A glyph before it has a picture. Whoever knows the scale of the screen gives it one, and changes
/// it for a `Glyph`.
pub const NamedGlyph = struct {
    /// On the line where the letters stand.
    x: f32,
    y: f32,
    size: f32,
    /// How far the next letter goes after it. A few are more than ten times as wide as their size.
    advance: f32 = 0,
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
    corners: Corners = .{},
    fit: ImageFit = .fill,
    pose: Pose = .still,

    /// What whoever paints it reads of its primitive.
    pub const Look = struct { radii: [4]f32, fit: ImageFit, scale: f32, turn: f32, is_posed: bool };

    pub fn look_of(primitive: *const Primitive) Look {
        assert(primitive.kind == .named_image);
        const radius, const scale, const turn, const code = primitive.parameters;
        var radii: [4]f32 = undefined;
        const reductions = std.mem.asBytes(&primitive.border_color);
        for (&radii, reductions) |*each, reduction| {
            each.* = radius * @as(f32, @floatFromInt(255 - reduction)) / 255;
        }
        const whole: u8 = @intFromFloat(code);
        return .{
            .radii = radii,
            .fit = @fromBackingInt(whole % fits_count),
            .scale = scale,
            .turn = turn,
            .is_posed = whole >= fits_count,
        };
    }

    const fits_count: u8 = std.enums.values(ImageFit).len;
};

/// Added to what a shader knows of a video. It has eight kinds of texels.
const wide_video = 8 * Video.count_max;

/// What a video shows. Its pixels are apart from the ones of glyphs and images.
pub const Video = struct {
    bounds: Rect,
    /// A `stdx.VideoIndex`. Both of these are plain numbers because apps write them (`gpuzi.low`),
    /// and what they have may be a `u8`, which neither that type nor an enum takes.
    index: u8,
    /// A `gpu.VideoTexels`. The scene does not look inside.
    texels: u8,
    /// In texels.
    size: [2]u32,
    corners: Corners = .{},
    alpha: u8 = 255,
    turn: f32 = 0,
    /// It fills the box, and what is left over on two of its sides is not seen.
    covers: bool = false,
    /// The window has the numbers of Display P3, and a video those of sRGB.
    is_wide: bool = false,

    /// The shaders have as many.
    pub const count_max = 4;
};

/// What an image does in a box that has not its shape.
pub const ImageFit = enum(u8) {
    /// It is stretched to the shape of the box.
    fill,
    /// It is whole, in the middle, and leaves some of the box empty.
    contain,
    /// It fills the box, and what is left over on two of its sides is not seen.
    cover,
};

pub const Kind = enum(u32) {
    rectangle = 0,
    shadow = 1,
    /// A rectangle without border that goes to the color in `border_color`.
    gradient = 2,
    /// Only a border, with its own width on each side.
    frame = 3,
    /// What is inside a box and outside of the same box moved and made smaller.
    inner_shadow = 4,
    /// Stripes or squares in a box.
    pattern = 5,
    /// What a video shows, in a box (ADR 0130).
    video = 6,
    /// One byte per texel says how much of it is covered. `color` is the ink.
    letter = 7,
    /// A glyph with its own colors, such as an emoji.
    picture = 8,
    /// A piece of a drawing, as tall as `strips.rows`. How much of it is covered is among the
    /// letters. Its color goes to the one in `border_color` along the whole drawing.
    strip = 9,
    /// A letter with three texels for each pixel: how much of its red, its green and its blue
    /// stripe is covered.
    striped_letter = 10,
    /// Never reaches the graphics card.
    named_glyph = 11,
    /// Never reaches it either: it becomes a picture at the size of the screen.
    named_image = 12,
    /// Nor this one: it becomes strips.
    named_drawing = 13,
};

/// The instance that the GPU reads. ADR 0004 fixes its size.
pub const Primitive = extern struct {
    bounds: [4]f32,
    clip: Clip,
    /// Rectangle: radius, border width, turn and, when it is a wave, how thick its line is.
    /// Shadow: radius, blur and turn. Gradient: radius, whether its edge is under a border, turn
    /// and angle. Frame: radius, the widest side, turn and how far each dash is from the next one.
    /// Inner shadow: radius, blur, turn and spread.
    /// Letter and picture: the corner and the size in the atlas, in texels. Strip: the corner in
    /// the atlas, how far its first corner is from one color to the other, and how many texels each
    /// pixel goes ahead. Named drawing: the box inside its padding, from the corner of its bounds.
    /// Pattern: radius, how wide a stripe or a square is, turn and how far each stripe is from the
    /// next one, or zero for squares.
    /// Video: radius, which one with how its texels become colors, turn, and whether it covers its
    /// box.
    /// Named image: radius, scale, turn and its `ImageFit`, with one more of each when it is posed.
    parameters: [4]f32,
    color: Color,
    /// Gradient: the other color. Frame: left, top, right and bottom, as a part of the widest one.
    /// Inner shadow: how far it is moved across and down, in 16 bits each, before the box turns.
    /// Pattern: where its stripes go, and how far they are moved, in 16 bits each: which part of a
    /// turn, and of the way to the next one. Video: its width and its height in texels, in 16 bits
    /// each. Named image: how much smaller than the radius each corner is.
    border_color: Color,
    kind: Kind,
    /// Of a `NamedGlyph`, a `NamedImage` or a `NamedDrawing`. A picture has a `Glyph.Name`, which
    /// is zero if each texel is a pixel. A strip has how much its
    /// color changes for each pixel across and down, in 16 bits each. The other shapes have how
    /// much smaller than the radius each corner is, one byte for each, from the top left one and
    /// clockwise.
    name: u32 = 0,

    comptime {
        assert(@sizeOf(Primitive) == 64);
    }

    /// Of an upright box whose edge is seen. What turns goes over the pixels anyway, a shadow has
    /// no edge, and what is under a border has to stay under it.
    fn has_whole_pixels(primitive: *const Primitive) bool {
        return switch (primitive.kind) {
            .rectangle, .frame, .inner_shadow, .pattern => primitive.parameters[2] == 0,
            .gradient => primitive.parameters[2] == 0 and primitive.parameters[1] == 0,
            else => false,
        };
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

    pub fn from(rect: Rect) Clip {
        return .{
            .left = rect.x,
            .top = rect.y,
            .right = rect.x + rect.width,
            .bottom = rect.y + rect.height,
        };
    }

    pub fn moved(clip: Clip, x: f32, y: f32) Clip {
        return .{
            .left = clip.left + x,
            .top = clip.top + y,
            .right = clip.right + x,
            .bottom = clip.bottom + y,
        };
    }

    pub fn intersect(clip: Clip, other: Clip) Clip {
        return .{
            .left = @max(clip.left, other.left),
            .top = @max(clip.top, other.top),
            .right = @min(clip.right, other.right),
            .bottom = @min(clip.bottom, other.bottom),
        };
    }

    pub fn is_empty(clip: Clip) bool {
        return clip.left >= clip.right or clip.top >= clip.bottom;
    }
};

/// What an element draws freely, until it is known how many pixels it takes.
pub const NamedDrawing = struct {
    /// Nothing is painted outside.
    bounds: Rect,
    /// Where the numbers of the drawing are.
    inside: Rect,
    /// Whoever paints it knows what this means.
    name: u32,
    opacity: f32 = 1,
};

/// A piece of a drawing that is in the atlas of the letters.
pub const StripOfDrawing = struct {
    /// In whole pixels, and no taller than `strips.rows`.
    bounds: Rect,
    /// Its corner in the atlas, in whole texels.
    source: [2]f32,
    /// Only the first column is in the atlas. The others are equal.
    is_even: bool,
    color: Color,
    /// The other end of its gradient, or the same color.
    to: Color,
    /// How far its corner is from one color to the other, and how much that changes for each pixel
    /// across and down.
    part: f32 = 0,
    slope: [2]f32 = .{ 0, 0 },
};

pub const Scene = struct {
    primitives: []Primitive,
    count: u32 = 0,
    clips: [clip_depth_max]Clip = undefined,
    clip_count: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!Scene {
        assert(capacity > 0);
        return .{ .primitives = try stdx.reserve(allocator, Primitive, capacity) };
    }

    pub fn deinit(scene: *Scene, allocator: std.mem.Allocator) void {
        stdx.release(allocator, scene.primitives);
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
        // Not the largest number there is, which would have no end once it is in pixels.
        return .everywhere;
    }

    pub fn add_rectangle(scene: *Scene, rectangle: Rectangle) error{SceneFull}!void {
        rectangle.bounds.check();
        assert(rectangle.radius >= 0);
        assert(rectangle.border_width >= 0);
        assert(std.math.isFinite(rectangle.turn));
        // Almost every one. A border that is the same all around is mixed with the inside of the
        // box in one shape.
        if (rectangle.gradient != null or rectangle.sides != null or rectangle.is_dashed) {
            return scene.add_in_two(rectangle);
        }
        const rounding: Rounding = .of(rectangle.radius, rectangle.corners, rectangle.bounds);
        try scene.add(turned(.from(rectangle.bounds), rectangle.turn), .{
            .bounds = corner_and_size(rectangle.bounds),
            .clip = scene.current_clip(),
            .parameters = .{ rounding.radius, rectangle.border_width, rectangle.turn, 0 },
            .color = rectangle.color,
            .border_color = rectangle.border_color,
            .kind = .rectangle,
            .name = rounding.reductions,
        });
    }

    /// The inside and then the border, because one shape has no room for all of it.
    fn add_in_two(scene: *Scene, rectangle: Rectangle) error{SceneFull}!void {
        const clip = scene.current_clip();
        const width = rectangle.border_width;
        const sides: Sides = rectangle.sides orelse
            .{ .left = width, .top = width, .right = width, .bottom = width };
        const widest = @max(sides.left, sides.top, sides.right, sides.bottom);
        assert(widest >= 0 and @min(sides.left, sides.top, sides.right, sides.bottom) >= 0);
        const has_border = widest > 0 and rectangle.border_color.alpha > 0;
        const to = if (rectangle.gradient) |gradient| gradient.to else rectangle.color;
        if (rectangle.color.alpha > 0 or to.alpha > 0) {
            // Under the middle of an opaque border, or the inside would be seen along the edge.
            const is_whole = has_border and !rectangle.is_dashed;
            const hides = is_whole and rectangle.border_color.alpha == 255;
            var inner = under(rectangle, if (hides) sides else .{});
            inner.bounds = carried(inner.bounds, rectangle.bounds, rectangle.turn);
            const rounding: Rounding = .of(inner.radius, inner.corners, inner.bounds);
            const angle = if (rectangle.gradient) |gradient| gradient.angle else 0;
            assert(std.math.isFinite(angle));
            try scene.add(turned(.from(inner.bounds), rectangle.turn), .{
                .bounds = corner_and_size(inner.bounds),
                .clip = clip,
                // The second one is not zero when its edge is hidden. No shader reads it.
                .parameters = .{
                    rounding.radius,
                    if (hides) under_border else 0,
                    rectangle.turn,
                    angle,
                },
                .color = rectangle.color,
                .border_color = to,
                .kind = .gradient,
                .name = rounding.reductions,
            });
        }
        if (!has_border) return;
        const rounding: Rounding = .of(rectangle.radius, rectangle.corners, rectangle.bounds);
        const parts = sides.array();
        try scene.add(turned(.from(rectangle.bounds), rectangle.turn), .{
            .bounds = corner_and_size(rectangle.bounds),
            .clip = clip,
            .parameters = .{
                rounding.radius,
                widest,
                rectangle.turn,
                if (rectangle.is_dashed) widest * dash_period else 0,
            },
            .color = rectangle.border_color,
            .border_color = .{
                .red = part_of(parts[0], widest),
                .green = part_of(parts[1], widest),
                .blue = part_of(parts[2], widest),
                .alpha = part_of(parts[3], widest),
            },
            .kind = .frame,
            .name = rounding.reductions,
        });
    }

    pub fn add_wave(scene: *Scene, wave: Wave) error{SceneFull}!void {
        wave.bounds.check();
        assert(std.math.isFinite(wave.thickness));
        assert(wave.thickness > 0);
        try scene.add(.from(wave.bounds), .{
            .bounds = corner_and_size(wave.bounds),
            .clip = scene.current_clip(),
            .parameters = .{ 0, 0, 0, wave.thickness },
            .color = wave.color,
            .border_color = .transparent,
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
        const rounding: Rounding = .of(shadow.radius, shadow.corners, shadow.bounds);
        try scene.add(reach, .{
            .bounds = corner_and_size(shadow.bounds),
            .clip = scene.current_clip(),
            .parameters = .{ rounding.radius, shadow.blur, shadow.turn, 0 },
            .color = shadow.color,
            .border_color = .transparent,
            .kind = .shadow,
            .name = rounding.reductions,
        });
    }

    pub fn add_inner_shadow(scene: *Scene, shadow: InnerShadow) error{SceneFull}!void {
        shadow.bounds.check();
        assert(shadow.radius >= 0 and shadow.blur >= 0);
        assert(std.math.isFinite(shadow.spread) and std.math.isFinite(shadow.turn));
        const rounding: Rounding = .of(shadow.radius, shadow.corners, shadow.bounds);
        // The light does not turn with the box, and the shader works before it turns.
        const cosine = @cos(shadow.turn);
        const sine = @sin(shadow.turn);
        try scene.add(turned(.from(shadow.bounds), shadow.turn), .{
            .bounds = corner_and_size(shadow.bounds),
            .clip = scene.current_clip(),
            .parameters = .{ rounding.radius, shadow.blur, shadow.turn, shadow.spread },
            .color = shadow.color,
            .border_color = halves(.{
                cosine * shadow.x + sine * shadow.y,
                cosine * shadow.y - sine * shadow.x,
            }),
            .kind = .inner_shadow,
            .name = rounding.reductions,
        });
    }

    pub fn add_pattern(scene: *Scene, box: PatternedBox) error{SceneFull}!void {
        box.bounds.check();
        assert(box.radius >= 0);
        assert(std.math.isFinite(box.turn));
        var width: f32 = undefined;
        var period: f32 = 0;
        var way: [2]u16 = .{ 0, 0 };
        switch (box.pattern) {
            .stripes => |stripes| {
                assert(stripes.gap > 0);
                assert(std.math.isFinite(stripes.angle) and std.math.isFinite(stripes.shift));
                width = stripes.width;
                period = stripes.width + stripes.gap;
                // Stripes that go straight down are only straight when their angle is exact.
                way = .{ turn_steps(stripes.angle), steps_of(stripes.shift / period) };
            },
            .squares => |squares| width = squares.side,
        }
        assert(width > 0 and std.math.isFinite(width + period));
        const rounding: Rounding = .of(box.radius, box.corners, box.bounds);
        try scene.add(turned(.from(box.bounds), box.turn), .{
            .bounds = corner_and_size(box.bounds),
            .clip = scene.current_clip(),
            .parameters = .{ rounding.radius, width, box.turn, period },
            .color = box.pattern.color(),
            .border_color = std.mem.bytesToValue(Color, std.mem.asBytes(&way)),
            .kind = .pattern,
            .name = rounding.reductions,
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
        const box: Clip = .from(glyph.bounds);
        try scene.add(if (glyph.posed) |posed| turned(box, posed.turn) else box, .{
            .bounds = corner_and_size(glyph.bounds),
            .clip = clip,
            .parameters = corner_and_size(glyph.source),
            .color = glyph.color,
            .border_color = if (glyph.is_picture) glyph.tint else .transparent,
            .kind = glyph.kind(),
            .name = glyph.name(),
        });
    }

    /// Whole already in the pixels of the screen, with a clip that was worked out in another scene.
    pub fn add_video_in(scene: *Scene, video: Video, clip: Clip) error{SceneFull}!void {
        video.bounds.check();
        assert(std.math.isFinite(video.turn));
        assert(video.index < Video.count_max);
        const rounding: Rounding = .of(0, video.corners, video.bounds);
        const sides = [2]u16{ @intCast(video.size[0]), @intCast(video.size[1]) };
        assert(sides[0] > 0 and sides[1] > 0);
        try scene.add(turned(.from(video.bounds), video.turn), .{
            .bounds = corner_and_size(video.bounds),
            .clip = clip,
            .parameters = .{
                rounding.radius,
                @floatFromInt(@as(u32, video.texels) * Video.count_max + video.index +
                    if (video.is_wide) wide_video else @as(u32, 0)),
                video.turn,
                if (video.covers) 1 else 0,
            },
            .color = .{ .red = 255, .green = 255, .blue = 255, .alpha = video.alpha },
            .border_color = std.mem.bytesToValue(Color, std.mem.asBytes(&sides)),
            .kind = .video,
            .name = rounding.reductions,
        });
    }

    /// Nobody knows yet how far its picture reaches, so it counts as seen when some part of three
    /// times its size around it is, or of all that it moves the next one.
    pub fn add_named_glyph(scene: *Scene, glyph: NamedGlyph) error{SceneFull}!void {
        assert(std.math.isFinite(glyph.x));
        assert(std.math.isFinite(glyph.y));
        assert(glyph.size > 0);
        assert(std.math.isFinite(glyph.advance));
        const reach: Clip = .{
            .left = glyph.x - glyph.size,
            .top = glyph.y - 2 * glyph.size,
            .right = glyph.x + glyph.size + @max(glyph.size, glyph.advance),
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
        var bounds = image.bounds;
        const pose = image.pose;
        assert(std.math.isFinite(pose.scale) and std.math.isFinite(pose.turn));
        assert(pose.scale >= 0);
        bounds.x += pose.x;
        bounds.y += pose.y;
        assert(std.math.isFinite(bounds.x) and std.math.isFinite(bounds.y));
        assert(bounds.width >= 0 and bounds.height >= 0);
        if (bounds.width == 0 or bounds.height == 0 or pose.scale == 0) return;
        const rounding: Rounding = .of(0, image.corners, bounds);
        const fit = @backingInt(image.fit) +
            if (pose.is_still()) 0 else NamedImage.fits_count;
        const seen: Clip = .from(.{
            .x = bounds.x + bounds.width * (1 - pose.scale) / 2,
            .y = bounds.y + bounds.height * (1 - pose.scale) / 2,
            .width = bounds.width * pose.scale,
            .height = bounds.height * pose.scale,
        });
        try scene.add(turned(seen, pose.turn), .{
            .bounds = corner_and_size(bounds),
            .clip = scene.current_clip(),
            .parameters = .{ rounding.radius, pose.scale, pose.turn, @floatFromInt(fit) },
            .color = image.color,
            .border_color = std.mem.bytesToValue(Color, std.mem.asBytes(&rounding.reductions)),
            .kind = .named_image,
            .name = image.name,
        });
    }

    pub fn add_named_drawing(scene: *Scene, named: NamedDrawing) error{SceneFull}!void {
        named.bounds.check();
        const opacity: u8 = @intFromFloat(@round(255 * named.opacity));
        try scene.add(.from(named.bounds), .{
            .bounds = corner_and_size(named.bounds),
            .clip = scene.current_clip(),
            .parameters = .{
                named.inside.x - named.bounds.x,
                named.inside.y - named.bounds.y,
                named.inside.width,
                named.inside.height,
            },
            .color = .{ .red = 255, .green = 255, .blue = 255, .alpha = opacity },
            .border_color = .transparent,
            .kind = .named_drawing,
            .name = named.name,
        });
    }

    /// With a clip that was worked out in another scene. The ones of this one do not cut it.
    pub fn add_strip_in(scene: *Scene, strip: StripOfDrawing, clip: Clip) error{SceneFull}!void {
        strip.bounds.check();
        assert(strip.bounds.height <= strips.rows);
        assert(@min(strip.source[0], strip.source[1]) >= 0);
        try scene.add(.from(strip.bounds), .{
            .bounds = corner_and_size(strip.bounds),
            .clip = clip,
            .parameters = .{
                strip.source[0],
                strip.source[1],
                strip.part,
                if (strip.is_even) 0 else 1,
            },
            .color = strip.color,
            .border_color = strip.to,
            .kind = .strip,
            .name = @bitCast([2]f16{ @floatCast(strip.slope[0]), @floatCast(strip.slope[1]) }),
        });
    }

    /// A box of one color in this clip, and not in the ones of this scene.
    pub fn add_box_in(
        scene: *Scene,
        bounds: Rect,
        radius: f32,
        color: Color,
        clip: Clip,
    ) error{SceneFull}!void {
        bounds.check();
        assert(radius >= 0 and std.math.isFinite(radius));
        try scene.add(.from(bounds), .{
            .bounds = corner_and_size(bounds),
            .clip = clip,
            .parameters = .{ radius, 0, 0, 0 },
            .color = color,
            .border_color = .transparent,
            .kind = .rectangle,
        });
    }

    /// Adds what another scene holds, in the pixels of a screen that has `scale` of them for each
    /// unit. The clips of this one do not cut it.
    pub fn add_scaled(scene: *Scene, others: []const Primitive, scale: f32) error{SceneFull}!void {
        assert(std.math.isFinite(scale));
        assert(scale > 0);
        assert(scene.clip_count == 0);
        if (others.len > scene.primitives.len - scene.count) return error.SceneFull;
        for (others, scene.primitives[scene.count..][0..others.len]) |other, *primitive| {
            // A glyph has to be drawn again at its new size, not made larger.
            assert(@backingInt(other.kind) < @backingInt(Kind.letter));
            primitive.* = other;
            primitive.bounds = if (other.has_whole_pixels())
                edges_in_pixels(other.bounds, scale)
            else
                @as(@Vector(4, f32), other.bounds) * @as(@Vector(4, f32), @splat(scale));
            // The third one is a turn, and the last one of a gradient is an angle.
            for (primitive.parameters[0..2]) |*length| length.* *= scale;
            if (other.kind != .gradient) primitive.parameters[3] *= scale;
            if (other.kind == .inner_shadow) {
                const way = std.mem.bytesToValue([2]f16, std.mem.asBytes(&other.border_color));
                primitive.border_color = halves(.{ way[0] * scale, way[1] * scale });
            }
            primitive.clip = clip_in_pixels(other.clip, scale);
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

/// What `add_glyph_in` adds for a letter, or null when its clip hides all of it. For who writes
/// it in more than one place.
pub inline fn letter_in(letter: Glyph, clip: Clip) ?Primitive {
    assert(!letter.is_picture and letter.posed == null);
    letter.bounds.check();
    letter.source.check();
    assert(letter.source.x >= 0 and letter.source.y >= 0);
    if (Clip.from(letter.bounds).intersect(clip).is_empty()) return null;
    return .{
        .bounds = corner_and_size(letter.bounds),
        .clip = clip,
        .parameters = corner_and_size(letter.source),
        .color = letter.color,
        .border_color = .transparent,
        .kind = if (letter.is_striped) .striped_letter else .letter,
        .name = 0,
    };
}

/// Two numbers where a color would be.
fn halves(pair: [2]f32) Color {
    const small = [2]f16{ @floatCast(pair[0]), @floatCast(pair[1]) };
    return std.mem.bytesToValue(Color, std.mem.asBytes(&small));
}

const turns_count = 1 << 16;

/// Every quarter of a turn is exact.
fn turn_steps(turn: f32) u16 {
    return steps_of(@as(f64, turn) / std.math.tau);
}

/// What is left after the whole ones, in 65,536 parts of one.
fn steps_of(count: f64) u16 {
    const part = @mod(count, 1);
    return @truncate(@as(u32, @intFromFloat(@round(part * turns_count))));
}

/// The closest turn that a picture can have, which is less than a pixel away in any screen.
pub fn exact_turn(turn: f32) f32 {
    const step: f32 = @floatFromInt(turn_steps(turn));
    return step * (std.math.tau / @as(f32, turns_count));
}

/// The upright box around a box turned around its center.
pub fn turned(box: Clip, turn: f32) Clip {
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

/// The largest radius, and how much smaller each corner is, as a part of it. So it is as exact in a
/// large box as in a small one, it grows with the scale by itself, and zero is four equal corners.
const Rounding = struct {
    radius: f32,
    reductions: u32,

    fn of(radius: f32, corners: ?Corners, box: Rect) Rounding {
        var each = (corners orelse return .{ .radius = radius, .reductions = 0 }).array();
        // The shader cuts them to half of this. A number that is much larger, to say as round as it
        // can be, would leave the small ones without any part of it. The box may grow by a pixel.
        const limit = @min(box.width, box.height) + 1;
        for (&each) |*corner| {
            assert(corner.* >= 0 and std.math.isFinite(corner.*));
            corner.* = @min(corner.*, limit);
        }
        const largest = @max(each[0], each[1], each[2], each[3]);
        if (largest == 0) return .{ .radius = 0, .reductions = 0 };
        var reductions: [4]u8 = undefined;
        for (&reductions, each) |*reduction, corner| reduction.* = 255 - part_of(corner, largest);
        return .{ .radius = largest, .reductions = @bitCast(reductions) };
    }
};

fn part_of(length: f32, largest: f32) u8 {
    return @intFromFloat(@round(255 * length / largest));
}

/// The same box up to the middle of its border.
fn under(rectangle: Rectangle, sides: Sides) Rectangle {
    var result = rectangle;
    const left = @min(sides.left, rectangle.bounds.width) / 2;
    const right = @min(sides.right, rectangle.bounds.width) / 2;
    const top = @min(sides.top, rectangle.bounds.height) / 2;
    const bottom = @min(sides.bottom, rectangle.bounds.height) / 2;
    result.bounds = .{
        .x = rectangle.bounds.x + left,
        .y = rectangle.bounds.y + top,
        .width = @max(0, rectangle.bounds.width - left - right),
        .height = @max(0, rectangle.bounds.height - top - bottom),
    };
    const corners: Corners = rectangle.corners orelse .all(rectangle.radius);
    result.corners = .{
        .top_left = @max(0, corners.top_left - @max(left, top)),
        .top_right = @max(0, corners.top_right - @max(right, top)),
        .bottom_right = @max(0, corners.bottom_right - @max(right, bottom)),
        .bottom_left = @max(0, corners.bottom_left - @max(left, bottom)),
    };
    return result;
}

const under_border: f32 = 1;
/// In times the width of the border: three for the dash and two up to the next one.
const dash_period: f32 = 5;

/// Where a box that is inside of another one goes when both turn as one. Each shape turns around
/// its own center, and that one goes around the center of the other.
pub fn carried(inner: Rect, outer: Rect, turn: f32) Rect {
    if (turn == 0) return inner;
    const away_x = inner.x + inner.width / 2 - outer.x - outer.width / 2;
    const away_y = inner.y + inner.height / 2 - outer.y - outer.height / 2;
    var result = inner;
    result.x += @cos(turn) * away_x - @sin(turn) * away_y - away_x;
    result.y += @sin(turn) * away_x + @cos(turn) * away_y - away_y;
    return result;
}

/// A corner and a size, with each edge on the closest whole pixel. Two boxes that touch have the
/// same edge there, so nothing is seen between them. A thin one never disappears (ADR 0092).
pub fn edges_in_pixels(bounds: [4]f32, scale: f32) [4]f32 {
    var result: [4]f32 = undefined;
    for (0..2) |axis| {
        const from = @round(bounds[axis] * scale);
        const to = @round((bounds[axis] + bounds[axis + 2]) * scale);
        result[axis] = from;
        result[axis + 2] = @max(to - from, 1);
    }
    return result;
}

/// The box of an image inside its own, as large as it can be with this shape. Never less than a
/// pixel of the screen, which has `scale` of them for each unit.
pub fn contained(bounds: [4]f32, size: [2]u32, scale: f32) [4]f32 {
    const width: f32 = @floatFromInt(size[0]);
    const height: f32 = @floatFromInt(size[1]);
    const share = @min(bounds[2] / width, bounds[3] / height);
    const sides = [2]f32{ @max(width * share, 1 / scale), @max(height * share, 1 / scale) };
    return .{
        bounds[0] + (bounds[2] - sides[0]) / 2,
        bounds[1] + (bounds[3] - sides[1]) / 2,
        sides[0],
        sides[1],
    };
}

/// How large an image of this size is when it covers a box, in pixels. No side is longer than
/// `side_max`, and one that would be is not as long as its shape asks for.
pub fn covering(box: [2]u32, size: [2]u32, side_max: u32) [2]u32 {
    assert(box[0] <= side_max and box[1] <= side_max);
    // As tall as the box, or as wide.
    const wide = std.math.divCeil(u64, @as(u64, box[1]) * size[0], size[1]) catch unreachable;
    if (wide >= box[0]) return .{ @intCast(@min(wide, side_max)), box[1] };
    const tall = std.math.divCeil(u64, @as(u64, box[0]) * size[1], size[0]) catch unreachable;
    return .{ box[0], @intCast(std.math.clamp(tall, box[1], side_max)) };
}

test "scene: an image in a box of another shape is whole, or leaves nothing of it empty" {
    const expect_equal = std.testing.expectEqual;
    try expect_equal([4]f32{ 10, 25, 40, 10 }, contained(.{ 10, 10, 40, 40 }, .{ 80, 20 }, 1));
    try expect_equal([4]f32{ 25, 10, 10, 40 }, contained(.{ 10, 10, 40, 40 }, .{ 5, 20 }, 1));
    try expect_equal([4]f32{ 0, 4.75, 10, 0.5 }, contained(.{ 0, 0, 10, 10 }, .{ 9_000, 1 }, 2));
    try expect_equal([2]u32{ 160, 40 }, covering(.{ 40, 40 }, .{ 80, 20 }, 1_000));
    try expect_equal([2]u32{ 40, 160 }, covering(.{ 40, 40 }, .{ 5, 20 }, 1_000));
    try expect_equal([2]u32{ 40, 40 }, covering(.{ 40, 40 }, .{ 7, 7 }, 1_000));
    try expect_equal([2]u32{ 1_000, 40 }, covering(.{ 40, 40 }, .{ 9_000, 1 }, 1_000));
    try expect_equal([2]u32{ 40, 1_000 }, covering(.{ 40, 40 }, .{ 1, 9_000 }, 1_000));
    // Never smaller than the box, however it is rounded.
    for (1..60) |width| for (1..60) |height| {
        const size = covering(.{ 17, 23 }, .{ @intCast(width), @intCast(height) }, 1_000);
        try std.testing.expect(size[0] >= 17 and size[1] >= 23);
        try std.testing.expect(size[0] == 17 or size[1] == 23);
    };
}

/// A clip ends where the box that it is of does.
pub fn clip_in_pixels(clip: Clip, scale: f32) Clip {
    return .{
        .left = @round(clip.left * scale),
        .top = @round(clip.top * scale),
        .right = @round(clip.right * scale),
        .bottom = @round(clip.bottom * scale),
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
    try std.testing.expectEqual([4]f32{ 2, 3, 4, 6 }, added.bounds);
    try std.testing.expectEqual([4]f32{ 3, 1.5, 0, 0 }, added.parameters);
    const clip: Clip = .{ .left = 0, .top = 2, .right = 15, .bottom = 17 };
    try std.testing.expectEqual(clip, added.clip);
    try second.add_scaled(first.items(), 1);
    try std.testing.expectError(error.SceneFull, second.add_scaled(first.items(), 1));
    try std.testing.expectEqual(3, second.items().len);
}

test "scene: boxes that touch have the same edge in pixels, and their clips too" {
    const rows_count = 40;
    var units: Scene = try .init(std.testing.allocator, rows_count);
    defer units.deinit(std.testing.allocator);
    var pixels: Scene = try .init(std.testing.allocator, rows_count);
    defer pixels.deinit(std.testing.allocator);
    const sides = [_]f32{ 0.3, 1, 33, 200.0 / 7.0 };
    for ([_]f32{ 1, 1.25, 1.5, 1.75, 2, 2.4 }) |scale| for (sides) |side| {
        units.clear();
        pixels.clear();
        for (0..rows_count) |index| {
            const start = 0.4 + @as(f32, @floatFromInt(index)) * side;
            const bounds: Rect = .{ .x = 3, .y = start, .width = 10, .height = side };
            units.push_clip(bounds);
            defer units.pop_clip();
            const gradient: ?Gradient = if (index % 2 == 0) null else .{ .to = white };
            try units.add_rectangle(.{ .bounds = bounds, .color = white, .gradient = gradient });
        }
        try pixels.add_scaled(units.items(), scale);
        for (pixels.items(), 0..) |row, index| {
            try std.testing.expectEqual(@round(row.bounds[1]), row.bounds[1]);
            try std.testing.expect(row.bounds[3] >= 1);
            if (side * scale < 1) continue;
            try std.testing.expectEqual(row.bounds[1], row.clip.top);
            try std.testing.expectEqual(row.bounds[1] + row.bounds[3], row.clip.bottom);
            if (index == 0) continue;
            const above = pixels.items()[index - 1].bounds;
            try std.testing.expectEqual(above[1] + above[3], row.bounds[1]);
        }
    };
}

test "scene: what turns, a shadow and what is under a border keep their place between pixels" {
    var units: Scene = try .init(std.testing.allocator, 4);
    defer units.deinit(std.testing.allocator);
    var pixels: Scene = try .init(std.testing.allocator, 4);
    defer pixels.deinit(std.testing.allocator);
    const bounds: Rect = .{ .x = 1, .y = 1, .width = 5, .height = 5 };
    try units.add_rectangle(.{ .bounds = bounds, .color = white, .turn = 0.5 });
    try units.add_shadow(.{ .bounds = bounds, .color = white, .blur = 3 });
    try units.add_rectangle(.{
        .bounds = bounds,
        .color = white,
        .gradient = .{ .to = white },
        .border_width = 1,
        .border_color = .{ .red = 0, .green = 0, .blue = 0 },
    });
    try pixels.add_scaled(units.items(), 1.25);
    for (pixels.items()[0..2]) |item| {
        try std.testing.expectEqual([4]f32{ 1.25, 1.25, 6.25, 6.25 }, item.bounds);
    }
    try std.testing.expectEqual([4]f32{ 1.875, 1.875, 5, 5 }, pixels.items()[2].bounds);
    try std.testing.expectEqual([4]f32{ 1, 1, 7, 7 }, pixels.items()[3].bounds);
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
    // Without any it still has an end once it is in the pixels of a dense screen.
    try scene.add_rectangle(square(0, 0, 200));
    const none = scene.items()[2].clip;
    try std.testing.expectEqual(Clip.everywhere, none);
    for ([_]f32{ none.left, none.top, none.right, none.bottom }) |edge| {
        try std.testing.expect(std.math.isFinite(edge * 16));
    }
}

test "scene: a dashed border is a shape apart, and what is inside is not hidden under it" {
    var scene: Scene = try .init(std.testing.allocator, 4);
    defer scene.deinit(std.testing.allocator);
    var box = square(0, 0, 20);
    box.border_width = 2;
    box.border_color = white;
    box.is_dashed = true;
    try scene.add_rectangle(box);
    const items = scene.items();
    try std.testing.expectEqual(2, items.len);
    try std.testing.expectEqual([4]f32{ 0, 0, 20, 20 }, items[0].bounds);
    try std.testing.expectEqual(.frame, items[1].kind);
    try std.testing.expectEqual(10, items[1].parameters[3]);

    // On a denser screen its dashes and a wave grow as the rest does.
    var pixels: Scene = try .init(std.testing.allocator, 4);
    defer pixels.deinit(std.testing.allocator);
    const line: Rect = .{ .x = 0, .y = 30, .width = 20, .height = 4 };
    try scene.add_wave(.{ .bounds = line, .color = white, .thickness = 1 });
    try pixels.add_scaled(scene.items(), 2);
    try std.testing.expectEqual(20, pixels.items()[1].parameters[3]);
    try std.testing.expectEqual(2, pixels.items()[2].parameters[3]);
}

test "scene: stripes that go straight down, or straight across, have an exact angle" {
    var scene: Scene = try .init(std.testing.allocator, 1);
    defer scene.deinit(std.testing.allocator);
    const quarter = std.math.pi / 2.0;
    // Where they go, how far they are moved with twenty pixels from one to the next, and both in
    // parts of 65,536.
    for ([_]struct { f32, f32, [2]u16 }{
        .{ 0, 0, .{ 0, 0 } },
        .{ quarter, 5, .{ 1 << 14, 1 << 14 } },
        .{ 2 * quarter, 10, .{ 1 << 15, 1 << 15 } },
        .{ -quarter, -5, .{ 3 << 14, 3 << 14 } },
        .{ 5 * quarter, 45, .{ 1 << 14, 1 << 14 } },
        // So close to a whole one that it is none.
        .{ -1e-6, -1e-6, .{ 0, 0 } },
        .{ std.math.pi / 4.0, 20, .{ 1 << 13, 0 } },
    }) |case| {
        const angle, const shift, const expected = case;
        scene.clear();
        try scene.add_pattern(.{
            .bounds = .{ .x = 0, .y = 0, .width = 9, .height = 9 },
            .pattern = .{ .stripes = .{
                .color = .{ .red = 1, .green = 2, .blue = 3 },
                .width = 1,
                .gap = 19,
                .angle = angle,
                .shift = shift,
            } },
        });
        const way = std.mem.bytesToValue(
            [2]u16,
            std.mem.asBytes(&scene.items()[0].border_color),
        );
        try std.testing.expectEqual(expected, way);
    }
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
    _ = @import("jpeg.zig");
    _ = photo;
    _ = Movie;
    _ = @import("exif.zig");
    _ = @import("gif.zig");
    _ = @import("lzw.zig");
    _ = @import("bmp.zig");
    _ = @import("ico.zig");
    _ = @import("pnm.zig");
    _ = @import("tiff.zig");
    _ = @import("webp_lossy.zig");
    _ = @import("samples.zig");
    _ = @import("photo_target.zig");
    _ = @import("webp.zig");
    _ = @import("jpeg_transform.zig");
    _ = svg;
    _ = strips;
    _ = cuts;
    _ = @import("straight.zig");
    _ = drawing;
}

test "scene: only what one shape has no room for takes two" {
    var scene: Scene = try .init(std.testing.allocator, 8);
    defer scene.deinit(std.testing.allocator);
    var box = square(0, 0, 40);
    box.border_width = 2;
    box.border_color = .{ .red = 9, .green = 9, .blue = 9 };
    box.corners = .{ .top_left = 8, .bottom_right = 4 };
    try scene.add_rectangle(box);
    try std.testing.expectEqual(1, scene.count);
    try std.testing.expectEqual(8, scene.items()[0].parameters[0]);
    // As large as the radius, nothing, half of it and nothing.
    const reductions: [4]u8 = @bitCast(scene.items()[0].name);
    try std.testing.expectEqual([4]u8{ 0, 255, 127, 255 }, reductions);
    scene.clear();
    box.sides = .{ .bottom = 4 };
    try scene.add_rectangle(box);
    try std.testing.expectEqual(2, scene.count);
    try std.testing.expectEqual([4]f32{ 0, 0, 40, 38 }, scene.items()[0].bounds);
    try std.testing.expectEqual(.frame, scene.items()[1].kind);
    try std.testing.expectEqual([4]f32{ 0, 0, 40, 40 }, scene.items()[1].bounds);
    // A border that is not there leaves the inside alone.
    scene.clear();
    box.sides = .{};
    try scene.add_rectangle(box);
    try std.testing.expectEqual(1, scene.count);
    try std.testing.expectEqual(.gradient, scene.items()[0].kind);
}

/// How round each corner is painted, as `primitive.vert` works it out.
fn painted_corners(primitive: *const Primitive) [4]f32 {
    const half = @min(primitive.bounds[2], primitive.bounds[3]) / 2;
    const reductions: [4]u8 = @bitCast(primitive.name);
    var result: [4]f32 = undefined;
    for (&result, reductions) |*corner, reduction| {
        const part = 1 - @as(f32, @floatFromInt(reduction)) / 255;
        corner.* = @min(primitive.parameters[0] * part, half);
    }
    return result;
}

test "scene: a corner is as round as it is said, however round the others are" {
    var scene: Scene = try .init(std.testing.allocator, 8);
    defer scene.deinit(std.testing.allocator);
    var prng: stdx.Prng = .init(7);
    for (0..2_000) |_| {
        scene.clear();
        const width: f32 = @floatFromInt(1 + prng.below(400));
        const height: f32 = @floatFromInt(1 + prng.below(400));
        const half = @min(width, height) / 2;
        var corners: [4]f32 = undefined;
        for (&corners) |*corner| corner.* = switch (prng.below(4)) {
            0 => 0,
            1 => 9_999,
            2 => std.math.floatMax(f32) / 4,
            else => half * @as(f32, @floatFromInt(prng.below(100))) / 100,
        };
        const said: Corners = .{
            .top_left = corners[0],
            .top_right = corners[1],
            .bottom_right = corners[2],
            .bottom_left = corners[3],
        };
        const bounds: Rect = .{ .x = 0, .y = 0, .width = width, .height = height };
        const color: Color = .{ .red = 1, .green = 2, .blue = 3 };
        try scene.add_rectangle(.{ .bounds = bounds, .color = color, .corners = said });
        try scene.add_shadow(.{ .bounds = bounds, .color = color, .corners = said, .blur = 2 });
        try scene.add_rectangle(.{
            .bounds = bounds,
            .color = color,
            .corners = said,
            .border_width = 1,
            .border_color = color,
            .is_dashed = true,
        });
        for (scene.items()) |*primitive| {
            if (primitive.kind == .gradient) continue;
            for (painted_corners(primitive), corners) |painted, corner| {
                // A step of a byte of the shorter side.
                const step = (2 * half + 1) / 255;
                try std.testing.expectApproxEqAbs(@min(corner, half), painted, step);
            }
        }
    }
}

test "scene: a letter is there while any of its width is inside, however wide it is" {
    var scene: Scene = try .init(std.testing.allocator, 4);
    defer scene.deinit(std.testing.allocator);
    const size = 10;
    for ([_]f32{ 0, 5, 20, 122 }) |advance| {
        for (0..400) |place| {
            const x = @as(f32, @floatFromInt(place)) - 200;
            scene.clear();
            scene.push_clip(.{ .x = 0, .y = 0, .width = 100, .height = 40 });
            defer scene.pop_clip();
            try scene.add_named_glyph(.{
                .x = x,
                .y = 20,
                .size = size,
                .advance = advance,
                .name = 1,
                .color = .{ .red = 1, .green = 2, .blue = 3 },
            });
            const is_inside = x + advance > 0 and x < 100;
            if (is_inside) try std.testing.expectEqual(1, scene.count);
            // And one that is far is not.
            const is_far = x + advance + size < 0 or x > 100 + size;
            if (is_far and advance >= size) try std.testing.expectEqual(0, scene.count);
        }
    }
}

test "scene: what is inside of a border turns with its box, also when its sides are not equal" {
    const allocator = std.testing.allocator;
    var scene: Scene = try .init(allocator, 4);
    defer scene.deinit(allocator);
    // Half a turn, so what was on the left is on the right.
    for ([_]f32{ 0, std.math.pi }) |turn| {
        scene.clear();
        try scene.add_rectangle(.{
            .bounds = .{ .x = 100, .y = 100, .width = 40, .height = 20 },
            .color = white,
            .border_color = white,
            .sides = .{ .left = 8, .bottom = 4 },
            .turn = turn,
        });
        const inside = scene.items()[0].bounds;
        const center = [2]f32{ inside[0] + inside[2] / 2, inside[1] + inside[3] / 2 };
        const side: f32 = if (turn == 0) 1 else -1;
        try std.testing.expectApproxEqAbs(120 + side * 2, center[0], 0.001);
        try std.testing.expectApproxEqAbs(110 - side * 1, center[1], 0.001);
    }
}
