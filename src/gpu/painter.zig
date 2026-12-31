//! Draws a scene without a graphics card: the first image of a window, while the card opens (ADR
//! 0159). It says the same as `shaders/primitive.vert` and `shaders/primitive.frag`, in the same
//! order and with the same names, for eight pixels at once. The golden images compare both.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Entry = @import("atlas.zig").Entry;
const Kind = @import("glyphs.zig").Kind;
const Size = @import("frame_schedule.zig").Size;
const Upload = @import("glyphs.zig").Upload;
const Primitive = scene.Primitive;
const assert = stdx.assert;

const lanes = 8;
const Many = @Vector(lanes, f32);
const Ints = @Vector(lanes, i32);
const Bools = @Vector(lanes, bool);
/// Red, green, blue and alpha of eight pixels, from zero to one and multiplied by the alpha.
const Colors = [4]Many;

const zero: Many = @splat(0);
const one: Many = @splat(1);
const half: Many = @splat(0.5);
/// The middle of each of eight pixels.
const middles: Many = .{ 0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5 };

/// How many times the whole image may be painted over. With more than this the card is there
/// before.
const layers_max = 24;

pub const Painter = struct {
    /// Row after row, with the colors multiplied by the alpha.
    pixels: []u32,
    size: Size,
    order: Order,
    /// The pixels of all the letters and pictures that the scene shows.
    uploads: []const Upload,
    staging: []const u8,
    /// The upload of the last glyph, because the pieces of a drawing are in the same one.
    last: u32 = 0,
    work_left: u64 = 0,

    /// Of the bytes of a pixel, in memory.
    pub const Order = enum { rgba, bgra };

    /// False when it can not, and then what is in `pixels` means nothing.
    pub fn paint(
        painter: *Painter,
        background: scene.Color,
        primitives: []const Primitive,
    ) bool {
        const area = @as(u64, painter.size.width) * painter.size.height;
        assert(painter.pixels.len == area);
        for (primitives) |*primitive| switch (primitive.kind) {
            .video, .striped_letter => return false,
            .named_glyph, .named_image, .named_drawing => return false,
            else => {},
        };
        painter.work_left = layers_max * area;
        @memset(painter.pixels, painter.packed_pixel(multiplied(background)));
        for (primitives) |*primitive| if (!painter.paint_one(primitive)) return false;
        return true;
    }

    fn paint_one(painter: *Painter, primitive: *const Primitive) bool {
        const shape = Shape.of(primitive);
        const box = shape.pixels_in(painter.size) orelse return true;
        const work = @as(u64, box.right - box.left) * (box.bottom - box.top);
        if (work > painter.work_left) return false;
        painter.work_left -= work;
        const texels: ?Texels = switch (primitive.kind) {
            .letter, .strip => painter.find_texels(.letter, primitive) orelse return false,
            .picture => painter.find_texels(.picture, primitive) orelse return false,
            else => null,
        };
        for (box.top..box.bottom) |y| painter.paint_row(&shape, texels, &box, @intCast(y));
        return true;
    }

    fn paint_row(
        painter: *Painter,
        shape: *const Shape,
        texels: ?Texels,
        box: *const Box,
        y: u32,
    ) void {
        const row = painter.pixels[@as(usize, y) * painter.size.width ..][0..painter.size.width];
        var x = box.left;
        if (shape.even_part(box, y)) |part| {
            while (x < part.left) x = painter.paint_some(shape, texels, row, x, part.left, y);
            painter.fill(row[part.left..part.right], shape.color);
            x = part.right;
        }
        while (x < box.right) x = painter.paint_some(shape, texels, row, x, box.right, y);
    }

    /// Up to eight pixels from here on. Returns where the next ones start.
    fn paint_some(
        painter: *const Painter,
        shape: *const Shape,
        texels: ?Texels,
        row: []u32,
        x: u32,
        end: u32,
        y: u32,
    ) u32 {
        const count = @min(lanes, end - x);
        const at: Many = @as(Many, @splat(@floatFromInt(x))) + middles;
        const middle = @as(f32, @floatFromInt(y)) + 0.5;
        const seen = shape.shade(texels, at, middle);
        const place = row[x..][0..count];
        if (count == lanes) {
            place[0..lanes].* = painter.mix(place[0..lanes].*, seen);
            return x + count;
        }
        var some: [lanes]u32 = @splat(0);
        @memcpy(some[0..count], place);
        some = painter.mix(some, seen);
        @memcpy(place, some[0..count]);
        return x + count;
    }

    /// The same color in all of them.
    fn fill(painter: *const Painter, row: []u32, color: [4]f32) void {
        if (color[3] >= 1) return @memset(row, painter.packed_pixel(color));
        const seen: Colors = .{
            @splat(color[0]), @splat(color[1]), @splat(color[2]), @splat(color[3]),
        };
        var x: usize = 0;
        while (x + lanes <= row.len) : (x += lanes) {
            row[x..][0..lanes].* = painter.mix(row[x..][0..lanes].*, seen);
        }
        for (row[x..]) |*pixel| {
            pixel.* = painter.mix(@splat(pixel.*), seen)[0];
        }
    }

    inline fn mix(
        painter: *const Painter,
        before: @Vector(lanes, u32),
        seen: Colors,
    ) @Vector(lanes, u32) {
        const rest = one - seen[3];
        const full: Many = @splat(255);
        var after: @Vector(lanes, u32) = @splat(0);
        inline for (0..4) |part| {
            const by: @Vector(lanes, u5) = @splat(painter.shift_of(part));
            const old = (before >> by) & @as(@Vector(lanes, u32), @splat(255));
            const sum = seen[part] * full + @as(Many, @floatFromInt(old)) * rest;
            const whole: @Vector(lanes, u32) = @intFromFloat(clamp(sum, zero, full) + half);
            after |= whole << by;
        }
        return after;
    }

    fn packed_pixel(painter: *const Painter, color: [4]f32) u32 {
        var pixel: u32 = 0;
        for (color, 0..) |part, index| {
            const whole: u32 = @intFromFloat(part * 255 + 0.5);
            pixel |= whole << painter.shift_of(@intCast(index));
        }
        return pixel;
    }

    /// Where a part of a color is in its number, on a computer that writes the low byte first.
    inline fn shift_of(painter: *const Painter, part: u32) u5 {
        const place: u5 = switch (painter.order) {
            .rgba => @intCast(part * 8),
            .bgra => if (part == 3) 24 else @intCast(16 - part * 8),
        };
        return if (@import("builtin").cpu.arch.endian() == .little) place else 24 - place;
    }

    /// Null for one that is not among the new ones.
    fn find_texels(painter: *Painter, kind: Kind, primitive: *const Primitive) ?Texels {
        const x: u32 = @intFromFloat(primitive.parameters[0]);
        const y: u32 = @intFromFloat(primitive.parameters[1]);
        const count: u32 = @intCast(painter.uploads.len);
        for (0..count) |step| {
            const index: u32 = @intCast((painter.last + step) % count);
            const upload = &painter.uploads[index];
            if (upload.kind != kind or !holds(&upload.entry, x, y)) continue;
            painter.last = index;
            // They come with a device, and then nobody paints here.
            assert(upload.cuts_count == 0);
            return .{ .entry = upload.entry, .bytes = painter.staging[upload.start..] };
        }
        return null;
    }
};

fn holds(entry: *const Entry, x: u32, y: u32) bool {
    return x >= entry.x and x - entry.x < entry.width and
        y >= entry.y and y - entry.y < entry.height;
}

/// The pixels of one glyph, by their place in the atlas.
const Texels = struct {
    entry: Entry,
    bytes: []const u8,

    /// Of how much is covered.
    inline fn covered(texels: *const Texels, x: Ints, y: i32) Many {
        const entry = &texels.entry;
        const row: usize = @intCast(std.math.clamp(y - entry.y, 0, entry.height - 1));
        var seen: [lanes]f32 = undefined;
        for (&seen, @as([lanes]i32, x)) |*each, column| {
            const place: usize = @intCast(std.math.clamp(column - entry.x, 0, entry.width - 1));
            each.* = @floatFromInt(texels.bytes[row * entry.width + place]);
        }
        return @as(Many, seen) / @as(Many, @splat(255));
    }

    inline fn color(texels: *const Texels, x: Ints, y: Ints) Colors {
        const entry = &texels.entry;
        var seen: [4][lanes]f32 = undefined;
        inline for (0..lanes) |lane| {
            const row: usize = @intCast(std.math.clamp(y[lane] - entry.y, 0, entry.height - 1));
            const column: usize = @intCast(std.math.clamp(x[lane] - entry.x, 0, entry.width - 1));
            const from = texels.bytes[(row * entry.width + column) * 4 ..][0..4];
            for (&seen, from) |*part, byte| part[lane] = @floatFromInt(byte);
        }
        var colors: Colors = undefined;
        for (&colors, seen) |*part, some| part.* = @as(Many, some) / @as(Many, @splat(255));
        return colors;
    }
};

/// Whole pixels. The right and the bottom ones are not in it.
const Box = struct { left: u32, top: u32, right: u32, bottom: u32 };

/// A primitive as the vertex shader hands it on.
const Shape = struct {
    kind: scene.Kind,
    parameters: [4]f32,
    /// Both with the colors multiplied by the alpha.
    color: [4]f32,
    other_color: [4]f32,
    /// As it is written, from zero to one.
    border: [4]f32,
    clip: scene.Clip,
    radii: [4]f32,
    slope: [2]f32,
    half_size: [2]f32,
    origin: [2]f32,
    cosine: f32,
    sine: f32,
    is_posed: bool,
    /// What the quad covers: left, top, right and bottom.
    quad: [4]f32,

    fn of(primitive: *const Primitive) Shape {
        const x, const y, const width, const height = primitive.bounds;
        const reductions: [4]u8 = @bitCast(primitive.name);
        const parameters = primitive.parameters;
        const kind = primitive.kind;
        const half_size: [2]f32 = .{ width * 0.5, height * 0.5 };
        const is_glyph = @backingInt(kind) >= @backingInt(scene.Kind.letter);
        const is_posed = kind == .picture and reductions[0] >= 32;
        const steps: f32 = @floatFromInt(@as(u32, reductions[2]) + @as(u32, reductions[3]) * 256);
        const turned = if (is_posed)
            steps * (std.math.tau / 65_536.0)
        else if (is_glyph) 0 else parameters[2];
        var shape: Shape = .{
            .kind = kind,
            .parameters = parameters,
            .color = multiplied(primitive.color),
            .other_color = multiplied(primitive.border_color),
            .border = straight(primitive.border_color),
            .clip = primitive.clip,
            .radii = undefined,
            .slope = slope_of(primitive, reductions),
            .half_size = half_size,
            .origin = .{ x + half_size[0], y + half_size[1] },
            .cosine = @cos(turned),
            .sine = @sin(turned),
            .is_posed = is_posed,
            .quad = undefined,
        };
        const fitting = @min(half_size[0], half_size[1]);
        for (&shape.radii, reductions) |*radius, reduction| {
            const part = 1 - @as(f32, @floatFromInt(reduction)) / 255;
            radius.* = @min(parameters[0] * part, fitting);
        }
        if (is_glyph and !is_posed) {
            shape.origin = .{ @floor(x + 0.5), @floor(y + 0.5) };
            const has_own_size = kind != .letter;
            shape.quad = .{
                shape.origin[0],
                shape.origin[1],
                shape.origin[0] + (if (has_own_size) width else parameters[2]),
                shape.origin[1] + (if (has_own_size) height else parameters[3]),
            };
        } else {
            const margin = 1 + (if (kind == .shadow) parameters[1] else 0);
            const reach: [2]f32 = .{ half_size[0] + margin, half_size[1] + margin };
            const across = @abs(shape.cosine) * reach[0] + @abs(shape.sine) * reach[1];
            const down = @abs(shape.sine) * reach[0] + @abs(shape.cosine) * reach[1];
            shape.quad = .{
                shape.origin[0] - across, shape.origin[1] - down,
                shape.origin[0] + across, shape.origin[1] + down,
            };
        }
        return shape;
    }

    fn slope_of(primitive: *const Primitive, reductions: [4]u8) [2]f32 {
        const border = std.mem.toBytes(primitive.border_color);
        const numbers: [2]u16 = @bitCast(border);
        const whole: [2]f32 = .{ @floatFromInt(numbers[0]), @floatFromInt(numbers[1]) };
        return switch (primitive.kind) {
            .picture => .{ @floatFromInt(reductions[0]), 0 },
            .pattern => .{ whole[0] * (std.math.tau / 65_536.0), whole[1] / 65_536.0 },
            .inner_shadow => .{ half_of(numbers[0]), half_of(numbers[1]) },
            else => some: {
                const halves: [2]u16 = @bitCast(reductions);
                break :some .{ half_of(halves[0]), half_of(halves[1]) };
            },
        };
    }

    fn half_of(bits: u16) f32 {
        return @floatCast(@as(f16, @bitCast(bits)));
    }

    /// The pixels whose middle is in the quad and which the clip may let through. Null for none.
    fn pixels_in(shape: *const Shape, size: Size) ?Box {
        const clip = &shape.clip;
        const left = @max(shape.quad[0], clip.left - 1, 0);
        const top = @max(shape.quad[1], clip.top - 1, 0);
        const right = @min(shape.quad[2], clip.right + 1, @as(f32, @floatFromInt(size.width)));
        const bottom = @min(shape.quad[3], clip.bottom + 1, @as(f32, @floatFromInt(size.height)));
        // Written so that what is not a number is left out too.
        if (!(left < right and top < bottom)) return null;
        const box: Box = .{
            .left = @intFromFloat(@ceil(left - 0.5)),
            .top = @intFromFloat(@ceil(top - 0.5)),
            .right = @intFromFloat(@ceil(right - 0.5)),
            .bottom = @intFromFloat(@ceil(bottom - 0.5)),
        };
        return if (box.left < box.right and box.top < box.bottom) box else null;
    }

    /// The pixels of a row that have the color of the rectangle and nothing else. It is most of
    /// what a window shows.
    fn even_part(shape: *const Shape, box: *const Box, y: u32) ?struct { left: u32, right: u32 } {
        if (shape.kind != .rectangle or shape.parameters[3] > 0) return null;
        if (shape.sine != 0 or shape.cosine != 1) return null;
        const clip = &shape.clip;
        const middle = @as(f32, @floatFromInt(y)) + 0.5;
        const below = shape.half_size[1] - @abs(middle - shape.origin[1]);
        const edge = @max(shape.parameters[1], 0) + 1;
        if (below < edge or middle < clip.top + 1 or middle > clip.bottom - 1) return null;
        const corner = @max(shape.radii[0], shape.radii[1], shape.radii[2], shape.radii[3]);
        const inset = if (below > corner + 1) edge else @max(edge, corner + 1);
        const low = @max(shape.origin[0] - shape.half_size[0] + inset, clip.left + 1);
        const high = @min(shape.origin[0] + shape.half_size[0] - inset, clip.right - 1);
        if (!(high - low >= 1) or high <= 0) return null;
        const left = @max(box.left, @as(u32, @intFromFloat(@ceil(@max(low, 0)))));
        const right = @min(box.right, @as(u32, @intFromFloat(@min(high, 1 << 24))));
        return if (left < right) .{ .left = left, .right = right } else null;
    }

    fn shade(shape: *const Shape, texels: ?Texels, x: Many, y: f32) Colors {
        const clip = &shape.clip;
        const inside_x = smaller(x - all(clip.left), all(clip.right) - x);
        const inside = smaller(inside_x, all(@min(y - clip.top, clip.bottom - y)));
        const visible = coverage(-inside);
        const from_x = x - all(shape.origin[0]);
        const from_y = y - shape.origin[1];
        var local: Pair = .{
            all(shape.cosine) * from_x + all(shape.sine * from_y),
            all(shape.cosine * from_y) - all(shape.sine) * from_x,
        };
        if (shape.is_posed) {
            local[0] += all(shape.half_size[0]);
            local[1] += all(shape.half_size[1]);
        }
        return times(switch (shape.kind) {
            .rectangle => shape.rectangle(local),
            .shadow => shape.shadow(local),
            .gradient => shape.gradient(local),
            .inner_shadow => shape.inner_shadow(local),
            .pattern => shape.pattern(local),
            .frame => shape.frame(local),
            .strip => shape.strip(&texels.?, local),
            .letter => shape.letter(&texels.?, local),
            .picture => shape.any_picture(&texels.?, local),
            else => unreachable,
        }, visible);
    }

    /// Distance from the edge in pixels, negative inside.
    fn rounded_box(shape: *const Shape, local: Pair, radius: Many) Many {
        return box_distance(.{
            @abs(local[0]) - all(shape.half_size[0]) + radius,
            @abs(local[1]) - all(shape.half_size[1]) + radius,
        }) - radius;
    }

    /// The one of these four that belongs to the corner on this side of a center.
    fn of_corner(shape: *const Shape, side: Pair) Many {
        const r = &shape.radii;
        const top = choose(side[0] < zero, all(r[0]), all(r[1]));
        const bottom = choose(side[0] < zero, all(r[3]), all(r[2]));
        return choose(side[1] < zero, top, bottom);
    }

    fn covers(shape: *const Shape, local: Pair) Many {
        return coverage(shape.rounded_box(local, shape.of_corner(local)));
    }

    fn wave(shape: *const Shape, local: Pair) Colors {
        const thickness = shape.parameters[3];
        const height = @max(shape.half_size[1] - thickness * 0.5, 0);
        const turn = std.math.pi / @max(2 * shape.half_size[1], 1e-6);
        const along = (local[0] + all(shape.half_size[0])) * all(turn);
        const slope_there = all(height * turn) * @cos(along);
        const away = @abs(local[1] - all(height) * @sin(along)) /
            @sqrt(one + slope_there * slope_there);
        const outside = @abs(local[0]) - all(shape.half_size[0]);
        return times(even(shape.color), coverage(larger(away - all(thickness * 0.5), outside)));
    }

    fn rectangle(shape: *const Shape, local: Pair) Colors {
        if (shape.parameters[3] > 0) return shape.wave(local);
        const width = shape.parameters[1];
        const distance = shape.rounded_box(local, shape.of_corner(local));
        var body = even(shape.color);
        if (width > 0) {
            const line = even(shape.other_color);
            const inner = coverage(distance + all(width));
            for (&body, line) |*part, over| {
                const both = over + part.* * (one - line[3]);
                part.* = both + (part.* - both) * inner;
            }
        }
        return times(body, coverage(distance));
    }

    fn gradient(shape: *const Shape, local: Pair) Colors {
        const across = @cos(shape.parameters[3]);
        const down = @sin(shape.parameters[3]);
        const reach = shape.half_size[0] * @abs(across) + shape.half_size[1] * @abs(down);
        const along = local[0] * all(across) + local[1] * all(down);
        const part = clamp(along / all(@max(2 * reach, 1e-6)) + half, zero, one);
        return times(shape.between(part), shape.covers(local));
    }

    fn between(shape: *const Shape, part: Many) Colors {
        var colors: Colors = undefined;
        for (&colors, shape.color, shape.other_color) |*each, from, to| {
            each.* = all(from) + all(to - from) * part;
        }
        return colors;
    }

    fn dash(shape: *const Shape, local: Pair) Many {
        const wanted = shape.parameters[3];
        if (wanted <= 0) return one;
        const radius = shape.of_corner(local);
        const straight_x = all(shape.half_size[0]) - radius;
        const straight_y = all(shape.half_size[1]) - radius;
        const q: Pair = .{ @abs(local[0]) - straight_x, @abs(local[1]) - straight_y };
        const bend = radius * all(std.math.pi / 2.0);
        const whole = straight_x + bend + straight_y;
        var angle: Many = undefined;
        inline for (0..lanes) |lane| angle[lane] = std.math.atan2(q[0][lane], q[1][lane]);
        const is_top = q[1] > q[0] + all(0.01);
        const side = choose(is_top, @abs(local[0]), whole - @abs(local[1]));
        const is_bend = smaller(q[0], q[1]) > zero;
        const along = choose(is_bend, straight_x + radius * angle, side);
        const period = whole / larger(@floor(whole / all(wanted) + half), one);
        const place = along / period;
        const away = @abs(place - @floor(place + half)) - all(0.3);
        return coverage(away * period);
    }

    fn frame(shape: *const Shape, local: Pair) Colors {
        var inset: [4]f32 = undefined;
        for (&inset, shape.border) |*each, part| {
            const width = part * shape.parameters[1];
            each.* = if (width == 0) -1 else width;
        }
        const low: [2]f32 = .{ inset[0] - shape.half_size[0], inset[1] - shape.half_size[1] };
        const high: [2]f32 = .{ shape.half_size[0] - inset[2], shape.half_size[1] - inset[3] };
        const from: Pair = .{
            local[0] - all((low[0] + high[0]) * 0.5),
            local[1] - all((low[1] + high[1]) * 0.5),
        };
        const corner = shape.of_corner(from);
        const beside_x = choose(from[0] < zero, all(inset[0]), all(inset[2]));
        const beside_y = choose(from[1] < zero, all(inset[1]), all(inset[3]));
        const radius: Pair = .{ larger(corner - beside_x, zero), larger(corner - beside_y, zero) };
        const q: Pair = .{
            @abs(from[0]) - all((high[0] - low[0]) * 0.5) + radius[0],
            @abs(from[1]) - all((high[1] - low[1]) * 0.5) + radius[1],
        };
        const flat = larger(q[0] - radius[0], q[1] - radius[1]);
        // Something else than zero where it is not used, so that nothing is divided by it.
        const is_round = smaller(smaller(q[0], q[1]), smaller(radius[0], radius[1])) > zero;
        const wide: Pair = .{ choose(is_round, radius[0], one), choose(is_round, radius[1], one) };
        const near = length(.{ q[0] / wide[0], q[1] / wide[1] });
        const steep = length(.{ q[0] / (wide[0] * wide[0]), q[1] / (wide[1] * wide[1]) });
        const bent = near * (near - one) / choose(is_round, steep, one);
        const inner = choose(is_round, bent, flat);
        const ink = shape.covers(local) * (one - coverage(inner)) * shape.dash(local);
        return times(even(shape.color), ink);
    }

    fn shadow(shape: *const Shape, local: Pair) Colors {
        const blur = shape.parameters[1];
        const fitting = @min(shape.half_size[0], shape.half_size[1]);
        const radius = smaller(larger(shape.of_corner(local), all(blur)), all(fitting));
        const distance = shape.rounded_box(local, radius);
        return times(even(shape.color), one - smoothstep(blur, distance));
    }

    fn inner_shadow(shape: *const Shape, local: Pair) Colors {
        const spread = shape.parameters[3];
        const at: Pair = .{ local[0] - all(shape.slope[0]), local[1] - all(shape.slope[1]) };
        const hole: [2]f32 = .{ shape.half_size[0] - spread, shape.half_size[1] - spread };
        const blur = @max(shape.parameters[1], 0.5);
        const corner = larger(shape.of_corner(at) - all(spread), zero);
        const most = @max(@min(hole[0], hole[1]), 0);
        const radius = clamp(larger(corner, all(shape.parameters[1])), zero, all(most));
        const distance = box_distance(.{
            @abs(at[0]) - all(hole[0]) + radius,
            @abs(at[1]) - all(hole[1]) + radius,
        }) - radius;
        return times(even(shape.color), smoothstep(blur, distance) * shape.covers(local));
    }

    fn pattern(shape: *const Shape, local: Pair) Colors {
        const x = local[0] + all(shape.half_size[0]);
        const y = local[1] + all(shape.half_size[1]);
        const width = shape.parameters[1];
        const every = shape.parameters[3];
        const covered = if (every > 0) stripes: {
            const across = x * all(-@sin(shape.slope[0])) + y * all(@cos(shape.slope[0]));
            const place = (across - all(width * 0.5)) / all(every) - all(shape.slope[1]);
            const away = @abs(place - @floor(place + half)) * all(every);
            break :stripes smaller(coverage(away - all(width * 0.5)), all(width));
        } else squares: {
            const first_x = square_side(x, width);
            const first_y = square_side(y, width);
            break :squares (one - first_y) + (first_y - (one - first_y)) * first_x;
        };
        return times(even(shape.color), covered * shape.covers(local));
    }

    fn square_side(at: Many, width: f32) Many {
        const turn = at + all(width * 0.5);
        const whole = all(2 * width) * @floor(turn / all(2 * width));
        const beside = @abs(turn - whole - all(width)) - all(width * 0.5);
        return clamp(half - beside, zero, one);
    }

    fn letter(shape: *const Shape, texels: *const Texels, local: Pair) Colors {
        const x = to_ints(all(shape.parameters[0]) + @floor(local[0]));
        const y: i32 = @intFromFloat(shape.parameters[1] + @floor(local[1][0]));
        return times(even(shape.color), texels.covered(x, y));
    }

    fn strip(shape: *const Shape, texels: *const Texels, local: Pair) Colors {
        const step = all(shape.parameters[3]);
        const x = to_ints(all(shape.parameters[0]) + @floor(local[0]) * step);
        const y: i32 = @intFromFloat(shape.parameters[1] + @floor(local[1][0]));
        const along = local[0] * all(shape.slope[0]) + local[1] * all(shape.slope[1]);
        const part = clamp(all(shape.parameters[2]) + along, zero, one);
        return times(shape.between(part), texels.covered(x, y));
    }

    fn any_picture(shape: *const Shape, texels: *const Texels, local: Pair) Colors {
        if (shape.is_posed) return shape.posed_picture(texels, local);
        const is_own_size = 2 * shape.half_size[0] == shape.parameters[2] and
            2 * shape.half_size[1] == shape.parameters[3];
        if (!is_own_size) return shape.stretched_picture(texels, local);
        const x = to_ints(all(shape.parameters[0]) + @floor(local[0]));
        const y = to_ints(all(shape.parameters[1]) + @floor(local[1]));
        return shape.tinted(texels.color(x, y));
    }

    fn tinted(shape: *const Shape, seen: Colors) Colors {
        var colors: Colors = undefined;
        for (&colors, seen, 0..) |*each, part, index| {
            const tint = if (index < 3) shape.border[index] else 1;
            each.* = part * all(tint * shape.color[3]);
        }
        return colors;
    }

    fn stretched_picture(shape: *const Shape, texels: *const Texels, local: Pair) Colors {
        var low: [2]Ints = undefined;
        var high: [2]Ints = undefined;
        var part: Pair = undefined;
        inline for (0..2) |way| {
            const size = shape.parameters[2 + way];
            const place = local[way] * all(size / (2 * shape.half_size[way])) - half;
            const before = @floor(place);
            const from = all(shape.parameters[way]);
            part[way] = place - before;
            low[way] = to_ints(from + clamp(before, zero, all(size - 1)));
            high[way] = to_ints(from + clamp(before + one, zero, all(size - 1)));
        }
        const above = mixed(texels.color(low[0], low[1]), texels.color(high[0], low[1]), part[0]);
        const below = mixed(texels.color(low[0], high[1]), texels.color(high[0], high[1]), part[0]);
        return shape.tinted(mixed(above, below, part[1]));
    }

    fn posed_picture(shape: *const Shape, texels: *const Texels, local: Pair) Colors {
        const bits = @as(u32, @intFromFloat(shape.slope[0] + 0.5)) >> 1;
        const right = all(2 * shape.half_size[0]) - local[0];
        const bottom = all(2 * shape.half_size[1]) - local[1];
        const beside = [4]Many{ local[0], local[1], right, bottom };
        var seen = one;
        for (beside, 0..) |side, index| {
            const is_soft = bits & @as(u32, 1) << @intCast(index) != 0;
            const each = if (is_soft)
                clamp(side + half, zero, one)
            else if (index < 2)
                choose(side >= zero, one, zero)
            else
                choose(side > zero, one, zero);
            seen = smaller(seen, each);
        }
        return times(shape.stretched_picture(texels, local), seen);
    }
};

const Pair = [2]Many;

inline fn all(value: f32) Many {
    return @splat(value);
}

inline fn even(color: [4]f32) Colors {
    return .{ all(color[0]), all(color[1]), all(color[2]), all(color[3]) };
}

inline fn times(colors: Colors, by: Many) Colors {
    return .{ colors[0] * by, colors[1] * by, colors[2] * by, colors[3] * by };
}

inline fn mixed(from: Colors, to: Colors, part: Many) Colors {
    var colors: Colors = undefined;
    for (&colors, from, to) |*each, a, b| each.* = a + (b - a) * part;
    return colors;
}

inline fn choose(which: Bools, yes: Many, no: Many) Many {
    return @select(f32, which, yes, no);
}

inline fn smaller(a: Many, b: Many) Many {
    return choose(a < b, a, b);
}

inline fn larger(a: Many, b: Many) Many {
    return choose(a > b, a, b);
}

inline fn clamp(value: Many, low: Many, high: Many) Many {
    return smaller(larger(value, low), high);
}

/// How much of a pixel lies inside an edge at this distance.
inline fn coverage(distance: Many) Many {
    return clamp(half - distance, zero, one);
}

inline fn length(way: Pair) Many {
    return @sqrt(way[0] * way[0] + way[1] * way[1]);
}

inline fn box_distance(q: Pair) Many {
    const outside = length(.{ larger(q[0], zero), larger(q[1], zero) });
    return outside + smaller(larger(q[0], q[1]), zero);
}

/// From nothing at `-blur` to one at `blur`.
inline fn smoothstep(blur: f32, distance: Many) Many {
    const part = clamp((distance + all(blur)) / all(@max(2 * blur, 1e-6)), zero, one);
    return part * part * (all(3) - all(2) * part);
}

/// Far away from what any image has it is still a number.
inline fn to_ints(value: Many) Ints {
    return @intFromFloat(clamp(value, all(-(1 << 24)), all(1 << 24)));
}

fn straight(color: scene.Color) [4]f32 {
    var parts: [4]f32 = undefined;
    for (&parts, [4]u8{ color.red, color.green, color.blue, color.alpha }) |*part, byte| {
        part.* = @as(f32, @floatFromInt(byte)) / 255;
    }
    return parts;
}

fn multiplied(color: scene.Color) [4]f32 {
    var parts = straight(color);
    for (parts[0..3]) |*part| part.* *= parts[3];
    return parts;
}

fn painter_of(pixels: []u32, width: u32) Painter {
    return .{
        .pixels = pixels,
        .size = .{ .width = width, .height = @intCast(pixels.len / width) },
        .order = .bgra,
        .uploads = &.{},
        .staging = &.{},
    };
}

test "painter: a box with a clip, over a background that is seen through it" {
    var pixels: [20 * 4]u32 = undefined;
    var painter = painter_of(&pixels, 20);
    var primitives: [1]Primitive = undefined;
    var target: scene.Scene = .{ .primitives = &primitives };
    target.push_clip(.{ .x = 2, .y = 1, .width = 15, .height = 2 });
    try target.add_rectangle(.{
        .bounds = .{ .x = 0, .y = 0, .width = 20, .height = 4 },
        .color = .{ .red = 255, .green = 0, .blue = 0, .alpha = 51 },
    });
    target.pop_clip();
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
    try std.testing.expect(painter.paint(white, target.items()));
    for (pixels, 0..) |pixel, index| {
        const column = index % 20;
        const row = index / 20;
        const is_inside = column >= 2 and column < 17 and row >= 1 and row < 3;
        const expected: u32 = if (is_inside) 0xffff_cccc else 0xffff_ffff;
        try std.testing.expectEqual(expected, pixel);
    }
}

test "painter: what it can not draw, and what would take too long, it refuses" {
    var pixels: [16 * 16]u32 = undefined;
    var painter = painter_of(&pixels, 16);
    var primitive = std.mem.zeroes(Primitive);
    primitive.bounds = .{ 0, 0, 16, 16 };
    primitive.clip = .everywhere;
    const many: [layers_max + 1]Primitive = @splat(primitive);
    try std.testing.expect(painter.paint(.transparent, many[0..layers_max]));
    try std.testing.expect(!painter.paint(.transparent, &many));
    // A letter that no upload has, as one of an earlier frame.
    primitive.kind = .letter;
    primitive.parameters = .{ 0, 0, 8, 8 };
    try std.testing.expect(!painter.paint(.transparent, &.{primitive}));
    primitive.kind = .video;
    try std.testing.expect(!painter.paint(.transparent, &.{primitive}));
    // Numbers that are not numbers paint nothing and end nothing.
    primitive.kind = .rectangle;
    primitive.bounds = .{ std.math.nan(f32), 0, std.math.inf(f32), 4 };
    try std.testing.expect(painter.paint(.transparent, &.{primitive}));
}
