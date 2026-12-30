//! Which part of a window is different in a new frame. What did not change is not painted again.
//!
//! It is one box around all that changed. It may be larger than what is different, and never
//! smaller, or something of an earlier frame would stay on the screen.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Primitive = scene.Primitive;
const Size = @import("frame_schedule.zig").Size;
const assert = stdx.assert;

/// Whole pixels inside of an image.
pub const Area = struct { x: u32, y: u32, width: u32, height: u32 };

pub const Damage = struct {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,

    /// Farther than any window reaches, and small enough to add something to it.
    const far = 1 << 20;
    pub const nothing: Damage = .{ .left = far, .top = far, .right = -far, .bottom = -far };
    pub const everything: Damage = .{ .left = -far, .top = -far, .right = far, .bottom = far };

    pub fn joined(one: Damage, other: Damage) Damage {
        return .{
            .left = @min(one.left, other.left),
            .top = @min(one.top, other.top),
            .right = @max(one.right, other.right),
            .bottom = @max(one.bottom, other.bottom),
        };
    }

    /// What has to be painted to go from one frame to the next one, with the same background and
    /// the same glyphs in their places. A video shows something else each time, and nothing in its
    /// shape says it.
    pub fn between(old: []const Primitive, new: []const Primitive, has_videos: bool) Damage {
        var damage: Damage = .nothing;
        if (has_videos) for (new) |*shape| {
            if (shape.kind == .video) damage = damage.joined(box_of(shape));
        };
        if (old.len == new.len) {
            for (old, new) |*before, *now| {
                if (is_same(before, now)) continue;
                if (damage.holds(&before.clip) and damage.holds(&now.clip)) continue;
                damage = damage.joined(box_of(before)).joined(box_of(now));
            }
            return damage;
        }
        // Something came or left, and all that is after it has another place in the list.
        const least = @min(old.len, new.len);
        var head: usize = 0;
        while (head < least and is_same(&old[head], &new[head])) head += 1;
        var tail: usize = 0;
        while (tail < least - head and is_same(
            &old[old.len - 1 - tail],
            &new[new.len - 1 - tail],
        )) tail += 1;
        for ([_][]const Primitive{
            old[head .. old.len - tail],
            new[head .. new.len - tail],
        }) |list| for (list) |*shape| {
            if (!damage.holds(&shape.clip)) damage = damage.joined(box_of(shape));
        };
        return damage;
    }

    /// Whether all that a shape with this clip may paint is in it already. What scrolls has the
    /// same clip many times, and its first shapes fill it.
    fn holds(damage: *const Damage, clip: *const scene.Clip) bool {
        const Edges = @Vector(4, f32);
        const inner: Edges = .{ clip.left, clip.top, -clip.right, -clip.bottom };
        const outer: Edges = .{ damage.left, damage.top, -damage.right, -damage.bottom };
        return @reduce(.And, outer <= inner - @as(Edges, @splat(1)));
    }

    /// All that the shaders may paint of a shape. They paint no pixel that is farther from the
    /// clip than one, nor from the quad that they make around it.
    pub fn box_of(shape: *const Primitive) Damage {
        const x, const y, const width, const height = shape.bounds;
        const is_posed = shape.kind == .picture and shape.name & 63 >= 32;
        const has_quad = @backingInt(shape.kind) < @backingInt(scene.Kind.letter) or is_posed;
        var box: Damage = undefined;
        if (has_quad) {
            const blur = if (shape.kind == .shadow) shape.parameters[1] else 0;
            const is_turned = is_posed or shape.parameters[2] != 0;
            // However it is turned, no corner is farther from the center than this.
            const around = @sqrt(width * width + height * height) / 2;
            const margin = if (is_turned) 2 + 1.5 * blur else 1 + blur;
            const reach_x = margin + if (is_turned) around else width / 2;
            const reach_y = margin + if (is_turned) around else height / 2;
            const center_x = x + width / 2;
            const center_y = y + height / 2;
            box = .{
                .left = center_x - reach_x,
                .top = center_y - reach_y,
                .right = center_x + reach_x,
                .bottom = center_y + reach_y,
            };
        } else {
            // A letter is as large as it is in the atlas, and starts in a whole pixel.
            const of_atlas = shape.kind == .letter;
            const across = if (of_atlas) shape.parameters[2] else width;
            const down = if (of_atlas) shape.parameters[3] else height;
            box = .{
                .left = x - 1,
                .top = y - 1,
                .right = x + across + 1,
                .bottom = y + down + 1,
            };
        }
        const clipped: Damage = .{
            .left = @max(box.left, shape.clip.left - 1, -far),
            .top = @max(box.top, shape.clip.top - 1, -far),
            .right = @min(box.right, shape.clip.right + 1, far),
            .bottom = @min(box.bottom, shape.clip.bottom + 1, far),
        };
        // What the clip hides whole changes nothing, and it could be far from everything.
        const is_seen = clipped.left < clipped.right and clipped.top < clipped.bottom;
        return if (is_seen) clipped else .nothing;
    }

    /// The pixels that it touches. Null when they are all of them. There is always one at least,
    /// because an image has to be drawn to be shown.
    pub fn area_in(damage: Damage, size: Size) ?Area {
        assert(!size.is_empty());
        const left = whole(@floor(damage.left), size.width - 1);
        const top = whole(@floor(damage.top), size.height - 1);
        const right = @max(left + 1, whole(@ceil(damage.right), size.width));
        const bottom = @max(top + 1, whole(@ceil(damage.bottom), size.height));
        const area: Area = .{ .x = left, .y = top, .width = right - left, .height = bottom - top };
        const is_all = area.width == size.width and area.height == size.height;
        return if (is_all) null else area;
    }

    fn whole(place: f32, last: u32) u32 {
        return @intFromFloat(std.math.clamp(place, 0, @as(f32, @floatFromInt(last))));
    }
};

fn is_same(one: *const Primitive, other: *const Primitive) bool {
    const Bytes = @Vector(@sizeOf(Primitive), u8);
    const a: Bytes = std.mem.asBytes(one).*;
    const b: Bytes = std.mem.asBytes(other).*;
    return @reduce(.And, a == b);
}

const no_clip: scene.Clip = .{ .left = 0, .top = 0, .right = 1_000, .bottom = 1_000 };

fn test_box(x: f32, y: f32, width: f32, height: f32) Primitive {
    return .{
        .bounds = .{ x, y, width, height },
        .clip = no_clip,
        .parameters = @splat(0),
        .color = .{ .red = 1, .green = 2, .blue = 3 },
        .border_color = .transparent,
        .kind = .rectangle,
    };
}

test "damage: what is farther than any window is inside of everything" {
    var shape = test_box(5, 5, 10, 3_000_000);
    shape.clip = .{ .left = -4e6, .top = -4e6, .right = 4e6, .bottom = 4e6 };
    const changed: Damage = .between(&.{}, &.{shape}, false);
    try std.testing.expectEqual(Damage.everything.bottom, changed.bottom);
    try std.testing.expectEqual(Damage.everything, changed.joined(.everything));
    shape.bounds[1] = 2_000_000;
    try std.testing.expectEqual(Damage.nothing, Damage.between(&.{}, &.{shape}, false));
}

test "damage: two frames that are the same change one pixel, because an image has to be drawn" {
    const shapes = [_]Primitive{ test_box(1, 2, 3, 4), test_box(50, 60, 7, 8) };
    const damage: Damage = .between(&shapes, &shapes, false);
    try std.testing.expectEqual(Damage.nothing, damage);
    const area = damage.area_in(.{ .width = 100, .height = 90 }).?;
    try std.testing.expectEqual(1, area.width * area.height);
}

test "damage: what moves is painted where it was and where it is" {
    const still = test_box(500, 500, 10, 10);
    const before = [_]Primitive{ still, test_box(10, 20, 30, 40), still };
    const now = [_]Primitive{ still, test_box(100, 20, 30, 40), still };
    const area = Damage.between(&before, &now, false).area_in(.{ .width = 900, .height = 900 });
    try std.testing.expectEqual(Area{ .x = 9, .y = 19, .width = 122, .height = 42 }, area.?);
}

test "damage: what comes in the middle of the list changes nothing of what was around it" {
    const first = test_box(500, 500, 10, 10);
    const last = test_box(700, 10, 10, 10);
    const before = [_]Primitive{ first, last };
    const now = [_]Primitive{ first, test_box(10, 20, 30, 40), last };
    const expected: Damage = .{ .left = 9, .top = 19, .right = 41, .bottom = 61 };
    try std.testing.expectEqual(expected, Damage.between(&before, &now, false));
    try std.testing.expectEqual(expected, Damage.between(&now, &before, false));
    // All that there was is gone.
    const none = Damage.between(&now, &.{}, false);
    try std.testing.expectEqual(@as(f32, 711), none.right);
}

test "damage: what is left out because it is inside already would have changed nothing" {
    var prng: stdx.Prng = .init(4);
    var lists: [2][12]Primitive = undefined;
    for (0..2_000) |_| {
        for (&lists) |*list| for (list) |*shape| {
            const x: f32 = @floatFromInt(prng.below(60));
            const y: f32 = @floatFromInt(prng.below(60));
            shape.* = test_box(x, y, @floatFromInt(prng.below(40)), 9);
            // Few clips, as in a window, and some of them hide what they clip.
            const edge: f32 = @floatFromInt(10 * prng.below(5));
            shape.clip = .{ .left = edge, .top = edge, .right = edge + 30, .bottom = edge + 30 };
        };
        const old = lists[0][0 .. lists[0].len - prng.below(3)];
        const new = &lists[1];
        const is_as_long = old.len == new.len;
        for (old, new[0..old.len]) |*before, *now| {
            if (is_as_long and prng.below(3) == 0) now.* = before.*;
            // With another length all of them count, from the first one that differs.
            if (!is_as_long) now.color.red = 9;
        }
        if (!is_as_long) new[new.len - 1].color.red = 9;
        var expected: Damage = .nothing;
        for (old, 0..) |*shape, index| {
            if (is_as_long and is_same(shape, &new[index])) continue;
            expected = expected.joined(Damage.box_of(shape));
        }
        for (new, 0..) |*shape, index| {
            if (is_as_long and is_same(&old[index], shape)) continue;
            expected = expected.joined(Damage.box_of(shape));
        }
        try std.testing.expectEqual(expected, Damage.between(old, new, false));
    }
}

test "damage: a video is painted again though its shape is the same" {
    var video = test_box(10, 20, 30, 40);
    video.kind = .video;
    const shapes = [_]Primitive{ test_box(500, 500, 10, 10), video };
    try std.testing.expectEqual(Damage.box_of(&video), Damage.between(&shapes, &shapes, true));
}

test "damage: what the clip hides changes nothing, and what is larger than the window all of it" {
    var hidden = test_box(5_000, 5_000, 10, 10);
    const size: Size = .{ .width = 100, .height = 90 };
    try std.testing.expectEqual(Damage.nothing, Damage.box_of(&hidden));
    hidden.clip = .{ .left = 0, .top = 0, .right = 9_000, .bottom = 9_000 };
    try std.testing.expect(Damage.box_of(&hidden).area_in(size) != null);
    const large = test_box(-10, -10, 500, 500);
    try std.testing.expectEqual(null, Damage.box_of(&large).area_in(size));
    try std.testing.expectEqual(null, Damage.everything.area_in(size));
}
