//! Works out how much each shape of a drawing covers, at the size of this screen, and remembers it.
//! The pixels stay among the letters, in the memory of the graphics card. What is kept here says
//! which piece of them goes where, so a drawing that does not change costs what it takes to look
//! at its points, also when it scrolls or has another color.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const drawing = scene.drawing;
const strips = scene.strips;
const Matrix = scene.Matrix;
const assert = stdx.assert;

pub const Drawings = struct {
    raster: strips.Raster,
    /// Around and around: the newest ones take the place of the oldest.
    strips: []strips.Strip,
    /// How many were ever kept. The next one goes at the rest of dividing it by their room.
    written: u64 = 0,
    kept: []Kept,
    /// How many shapes were worked out, for who wants to know what a drawing costs.
    drawn_count: u64 = 0,
    /// How many shapes were not shown because they have more than the limits.
    refused_count: u64 = 0,

    pub const Limits = struct {
        /// Shapes whose strips are remembered. A multiple of `ways`.
        shapes_max: u32 = 1_024,
        strips_max: u32 = 32_768,
        raster: strips.Limits = .{},

        /// For an app that does not draw freely, or only small things.
        pub const smallest: Limits = .{
            .shapes_max = ways,
            .strips_max = 256,
            .raster = .{
                .width_max = 256,
                .height_max = 256,
                .edges_max = 256,
                .strips_max = 256,
                .sheet_size = 8 * 1_024,
            },
        };
    };

    /// A shape may be in one of these places, which its key says.
    const ways = 4;

    const Kept = struct {
        /// Zero when there is nothing.
        key: u128 = 0,
        first: u64 = 0,
        count: u32 = 0,
    };

    /// Where a drawing goes, in pixels.
    pub const Place = struct {
        /// The corner of its element, on a whole pixel.
        corner: [2]f32,
        width: u32,
        height: u32,
        clip: scene.Clip,
        opacity: f32,
        /// From the numbers of the drawing to points, from the corner.
        before: Matrix,
        scale: f32,
    };

    const Failure = error{ SceneFull, UploadsFull };

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Drawings {
        assert(limits.shapes_max >= ways and limits.shapes_max % ways == 0);
        // What was just worked out is always there.
        assert(limits.strips_max >= limits.raster.strips_max);
        var raster: strips.Raster = try .init(allocator, limits.raster);
        errdefer raster.deinit(allocator);
        const all = try allocator.alloc(strips.Strip, limits.strips_max);
        errdefer allocator.free(all);
        const kept = try allocator.alloc(Kept, limits.shapes_max);
        @memset(kept, .{});
        return .{ .raster = raster, .strips = all, .kept = kept };
    }

    pub fn deinit(drawings: *Drawings, allocator: std.mem.Allocator) void {
        drawings.raster.deinit(allocator);
        allocator.free(drawings.strips);
        allocator.free(drawings.kept);
        drawings.* = undefined;
    }

    /// Adds every shape of a drawing. After `UploadsFull` the ones that are missing have to wait
    /// for another frame.
    pub fn paint(
        drawings: *Drawings,
        shapes: drawing.Shapes,
        place: Place,
        glyphs: *gpu.Glyphs,
        target: *scene.Scene,
    ) Failure!void {
        if (place.width == 0 or place.height == 0) return;
        var rest = shapes;
        while (rest.next()) |shape| {
            if (shape.fill) |fill| {
                const outline = outline_of(&shape, place, null);
                const look: Look = .of(fill.color, fill.gradient, place);
                try drawings.add(&outline, fill.rule, look, place, glyphs, target);
            }
            if (shape.line) |line| {
                const outline = outline_of(&shape, place, shape.line_of());
                const look: Look = .of(line.color, line.gradient, place);
                // A line that goes over itself is not lighter there.
                try drawings.add(&outline, .nonzero, look, place, glyphs, target);
            }
        }
    }

    fn outline_of(
        shape: *const drawing.Shape,
        place: Place,
        line: @FieldType(strips.Outline, "line"),
    ) strips.Outline {
        return .{
            .words = shape.outline,
            .line = line,
            .before = place.before,
            .matrix = .{ .a = place.scale, .d = place.scale },
        };
    }

    fn add(
        drawings: *Drawings,
        outline: *const strips.Outline,
        rule: strips.Rule,
        look: Look,
        place: Place,
        glyphs: *gpu.Glyphs,
        target: *scene.Scene,
    ) Failure!void {
        if (look.is_clear()) return;
        const key = key_of(outline, rule, place);
        const known = drawings.find(key);
        const entry = glyphs.find(.letter, key);
        if (known != null and entry != null) {
            return drawings.show(known.?, entry.?, look, place, target);
        }
        drawings.drawn_count += 1;
        const result = drawings.raster.draw(place.width, place.height, rule, outline) catch {
            drawings.refused_count += 1;
            return;
        };
        const added = entry orelse glyphs.add(.letter, key, .{
            .width = result.width,
            .height = result.height,
            .pixels = result.pixels,
            .stride = strips.sheet_width,
        }) catch |failure| switch (failure) {
            error.UploadsFull => return error.UploadsFull,
            // The others may still fit.
            error.AtlasFull => {
                drawings.refused_count += 1;
                return;
            },
        };
        // The same shape gives the same strips, so an entry that was there is still right.
        return drawings.show(drawings.keep(key, result.strips), added, look, place, target);
    }

    fn show(
        drawings: *const Drawings,
        kept: Kept,
        sheet: gpu.Glyph,
        look: Look,
        place: Place,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const source = sheet.source();
        for (0..kept.count) |index| {
            const strip = drawings.strips[(kept.first + index) % drawings.strips.len];
            const x: f32 = @floatFromInt(strip.x);
            const y: f32 = @floatFromInt(strip.y);
            try target.add_strip_in(.{
                .bounds = .{
                    .x = place.corner[0] + x,
                    .y = place.corner[1] + y,
                    .width = @floatFromInt(strip.width),
                    .height = @floatFromInt(strip.height),
                },
                .source = .{
                    source.x + @as(f32, @floatFromInt(strip.sheet[0])),
                    source.y + @as(f32, @floatFromInt(strip.sheet[1])),
                },
                .is_even = strip.is_even,
                .color = look.color,
                .to = look.to,
                .part = look.part + x * look.slope[0] + y * look.slope[1],
                .slope = look.slope,
            }, place.clip);
        }
    }

    fn set_of(drawings: *Drawings, key: u128) []Kept {
        const sets = @divExact(drawings.kept.len, ways);
        const set: usize = @intCast(@as(u64, @truncate(key)) % sets);
        return drawings.kept[set * ways ..][0..ways];
    }

    fn find(drawings: *Drawings, key: u128) ?Kept {
        for (drawings.set_of(key)) |kept| {
            if (kept.key != key) continue;
            // Newer ones may have been written over its strips.
            return if (drawings.written - kept.first <= drawings.strips.len) kept else null;
        }
        return null;
    }

    fn keep(drawings: *Drawings, key: u128, all: []const strips.Strip) Kept {
        assert(all.len <= drawings.strips.len);
        const set = drawings.set_of(key);
        var place = &set[0];
        for (set) |*kept| {
            if (kept.key == key) {
                place = kept;
                break;
            }
            if (kept.first < place.first) place = kept;
        }
        place.* = .{ .key = key, .first = drawings.written, .count = @intCast(all.len) };
        for (all) |strip| {
            drawings.strips[drawings.written % drawings.strips.len] = strip;
            drawings.written += 1;
        }
        return place.*;
    }
};

/// The colors of a shape, and how they change from one pixel of the drawing to the next.
const Look = struct {
    color: scene.Color,
    to: scene.Color,
    /// In the corner of the drawing.
    part: f32 = 0,
    slope: [2]f32 = .{ 0, 0 },

    fn of(color: scene.Color, gradient: ?scene.Gradient, place: Drawings.Place) Look {
        const first = faded(color, place.opacity);
        const some = gradient orelse return .{ .color = first, .to = first };
        const half: [2]f32 = .{
            @as(f32, @floatFromInt(place.width)) / 2,
            @as(f32, @floatFromInt(place.height)) / 2,
        };
        const direction: [2]f32 = .{ @cos(some.angle), @sin(some.angle) };
        // As in the shader for a box: from one of its corners to the opposite one.
        const reach = half[0] * @abs(direction[0]) + half[1] * @abs(direction[1]);
        const slope: [2]f32 = .{ direction[0] / (2 * reach), direction[1] / (2 * reach) };
        return .{
            .color = first,
            .to = faded(some.to, place.opacity),
            .part = 0.5 - half[0] * slope[0] - half[1] * slope[1],
            .slope = slope,
        };
    }

    fn is_clear(look: Look) bool {
        return look.color.alpha == 0 and look.to.alpha == 0;
    }
};

fn faded(color: scene.Color, opacity: f32) scene.Color {
    var result = color;
    result.alpha = @intFromFloat(@round(@as(f32, @floatFromInt(color.alpha)) * opacity));
    return result;
}

/// What changes the pixels, and nothing else. No letter has its first bit.
fn key_of(outline: *const strips.Outline, rule: strips.Rule, place: Drawings.Place) u128 {
    const before = place.before;
    var numbers = [_]u32{
        place.width,
        place.height,
        @bitCast(place.scale),
        @bitCast(before.a),
        @bitCast(before.d),
        @bitCast(before.e),
        @bitCast(before.f),
        @backingInt(rule),
        0,
        0,
        0,
        0,
        0,
        0,
    };
    assert(before.b == 0 and before.c == 0);
    var dashes: []const u32 = &.{};
    if (outline.line) |line| {
        numbers[8..14].* = .{
            // So that a line is never the same as what is inside.
            1,
            @bitCast(line.width),
            @backingInt(line.cap),
            @backingInt(line.join),
            @bitCast(line.miter),
            @bitCast(line.offset),
        };
        dashes = line.dashes;
    }
    var halves: [2]u64 = undefined;
    for (&halves, [_]u64{ 0x6a09e667f3bcc908, 0xbb67ae8584caa73b }) |*half, seed| {
        var hash: std.hash.Wyhash = .init(seed);
        hash.update(std.mem.sliceAsBytes(&numbers));
        hash.update(std.mem.sliceAsBytes(dashes));
        hash.update(std.mem.sliceAsBytes(outline.words));
        half.* = hash.final();
    }
    return @as(u128, 1) << 127 | @as(u128, halves[0]) << 64 | halves[1];
}
