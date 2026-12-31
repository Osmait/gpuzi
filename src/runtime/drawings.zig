//! Works out how much each shape of a drawing covers, at the size of this screen, and remembers it.
//! The pixels stay among the letters, in the memory of the graphics card. What is kept here says
//! which piece of them goes where, so a drawing that does not change costs what it takes to look
//! at its points, also when it scrolls or has another color.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const KeptShapes = @import("kept_shapes.zig").KeptShapes;
const drawing = scene.drawing;
const strips = scene.strips;
const Matrix = scene.Matrix;
const assert = stdx.assert;

pub const Drawings = struct {
    raster: strips.Raster,
    kept: KeptShapes,
    /// How many shapes were worked out, for who wants to know what a drawing costs.
    drawn_count: u64 = 0,
    /// How many shapes were not shown because they have more than the limits.
    refused_count: u64 = 0,
    /// Those of them that do not fit alone, however much room the others leave.
    too_large_count: u64 = 0,

    pub const Limits = struct {
        /// Shapes whose strips are remembered.
        shapes_max: u32 = 1_024,
        strips_max: u32 = 32_768,
        raster: strips.Limits = .{},

        /// For an app that does not draw freely, or only small things.
        pub const smallest: Limits = .{
            .shapes_max = 4,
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

        /// What is seen of its element.
        fn seen(place: *const Place) scene.Clip {
            const width: f32 = @floatFromInt(place.width);
            const height: f32 = @floatFromInt(place.height);
            return .{
                .left = @max(place.clip.left, place.corner[0]),
                .top = @max(place.clip.top, place.corner[1]),
                .right = @min(place.clip.right, place.corner[0] + width),
                .bottom = @min(place.clip.bottom, place.corner[1] + height),
            };
        }
    };

    const Failure = error{ SceneFull, UploadsFull };

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Drawings {
        // What was just worked out is always there.
        assert(limits.strips_max >= limits.raster.strips_max);
        var raster: strips.Raster = try .init(allocator, limits.raster);
        errdefer raster.deinit(allocator);
        const kept: KeptShapes = try .init(allocator, limits.shapes_max, limits.strips_max);
        return .{ .raster = raster, .kept = kept };
    }

    pub fn deinit(drawings: *Drawings, allocator: std.mem.Allocator) void {
        drawings.raster.deinit(allocator);
        drawings.kept.deinit(allocator);
        drawings.* = undefined;
    }

    /// Before the drawings of an image, of one of so many windows that show something.
    pub fn start_image(drawings: *Drawings, windows_count: u32) void {
        drawings.kept.start_image(windows_count);
    }

    /// Whether this image has more shapes than are remembered, so some are worked out each time.
    pub fn has_too_many(drawings: *const Drawings) bool {
        return drawings.kept.image > 0 and drawings.kept.full_image == drawings.kept.image;
    }

    /// Adds every shape of a drawing. `is_full` says that this frame brings no more pixels: then,
    /// and after one that gives `UploadsFull`, those whose pixels are there already are added
    /// anyway, and the others have to wait for another frame.
    pub fn paint(
        drawings: *Drawings,
        shapes: drawing.Shapes,
        place: Place,
        is_full: bool,
        glyphs: *gpu.Glyphs,
        target: *scene.Scene,
    ) Failure!void {
        if (place.width == 0 or place.height == 0) return;
        var painter: Painter = .{
            .drawings = drawings,
            .place = place,
            .glyphs = glyphs,
            .target = target,
            .is_full = is_full,
        };
        var rest = shapes;
        while (rest.next()) |next| {
            const shape = switch (next) {
                .shape => |shape| shape,
                .boxes => |boxes| {
                    try add_boxes(boxes, place, target);
                    continue;
                },
            };
            if (shape.fill) |fill| {
                const outline = outline_of(&shape, place, null);
                const look: Look = .of(fill.color, fill.gradient, place);
                try painter.add(&outline, fill.rule, look);
            }
            if (shape.line) |line| {
                const outline = outline_of(&shape, place, shape.line_of());
                const look: Look = .of(line.color, line.gradient, place);
                // A line that goes over itself is not lighter there.
                try painter.add(&outline, .nonzero, look);
            }
        }
        if (painter.is_missing) return error.UploadsFull;
    }

    /// Their edges are on whole pixels, as those of an element.
    fn add_boxes(
        boxes: []const drawing.Box,
        place: Place,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const clip = place.seen();
        const before = place.before;
        const stretch = [2]f64{ before.a, before.d };
        const start = [2]f64{ before.e, before.f };
        for (boxes) |box| {
            const color = faded(box.color, place.opacity);
            if (color.alpha == 0 or box.size[0] == 0 or box.size[1] == 0) continue;
            var edges: [4]f32 = undefined;
            for (0..2) |axis| {
                const near = start[axis] + box.corner[axis] * stretch[axis];
                const far = near + box.size[axis] * stretch[axis];
                edges[axis] = place.corner[axis] + whole_pixel(near * place.scale);
                const end = place.corner[axis] + whole_pixel(far * place.scale);
                edges[axis + 2] = @max(end - edges[axis], 1);
            }
            try target.add_box_in(.{
                .x = edges[0],
                .y = edges[1],
                .width = edges[2],
                .height = edges[3],
            }, @min(box.radius * place.scale, far_away), color, clip);
        }
    }

    /// Further than any screen, and a place that a number can still say to the pixel.
    const far_away = 1 << 22;

    fn whole_pixel(place: f64) f32 {
        return @floatCast(@round(std.math.clamp(place, -far_away, far_away)));
    }

    /// What is worked out of a shape, in pixels from the corner of the drawing. A small one is
    /// worked out whole, and of a large one only what is seen and some more, so that it is not done
    /// again for each step that it scrolls.
    const Piece = struct {
        corner: [2]f64,
        size: [2]u32,

        const step_max = 1_024;

        fn of(outline: *const strips.Outline, place: Place, sides_max: [2]u32) ?Piece {
            const reach = outline.reach() orelse return null;
            const clip = place.seen();
            const seen = [4]f64{
                @as(f64, clip.left) - place.corner[0],
                @as(f64, clip.top) - place.corner[1],
                @as(f64, clip.right) - place.corner[0],
                @as(f64, clip.bottom) - place.corner[1],
            };
            var piece: Piece = undefined;
            for (0..2) |axis| {
                const first = reach[axis];
                const near = @max(first, seen[axis]);
                const far = @min(reach[axis + 2], seen[axis + 2]);
                // Written so that what is not a number is left out too.
                if (!(near < far)) return null;
                const most: f64 = @floatFromInt(sides_max[axis]);
                var step: f64 = step_max;
                const start, const end = while (true) : (step /= 2) {
                    const start = first + @floor((near - first) / step) * step;
                    const all = first + @ceil((far - first) / step) * step;
                    const end = @min(all, reach[axis + 2]);
                    if (end - start <= most) break .{ start, end };
                    // What is seen is wider than all that can be worked out: the rest is cut.
                    if (step == 1) break .{ start, start + most };
                };
                piece.corner[axis] = start;
                piece.size[axis] = @intFromFloat(end - start);
            }
            return piece;
        }
    };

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
            .grid = .{ .scale = place.scale },
        };
    }

    /// The shapes of one drawing, in one frame.
    const Painter = struct {
        drawings: *Drawings,
        place: Place,
        glyphs: *gpu.Glyphs,
        target: *scene.Scene,
        is_full: bool,
        /// Some shape has to wait.
        is_missing: bool = false,

        fn add(
            painter: *Painter,
            whole: *const strips.Outline,
            rule: strips.Rule,
            look: Look,
        ) error{SceneFull}!void {
            if (look.is_clear()) return;
            const drawings = painter.drawings;
            const place = painter.place;
            const piece = Piece.of(whole, place, drawings.raster.sides_max()) orelse return;
            var outline = whole.*;
            outline.grid.?.corner = piece.corner;
            const key = key_of(&outline, rule, piece.size);
            const known = drawings.kept.find(key);
            if (known) |kept| if (kept.is_refused) return drawings.count_refused();
            const entry = painter.glyphs.find(.letter, key);
            if (known != null and entry != null) {
                return drawings.show(known.?, entry.?, look, place, piece.corner, painter.target);
            }
            if (entry == null and painter.is_full) {
                painter.is_missing = true;
                return;
            }
            drawings.drawn_count += 1;
            const width, const height = piece.size;
            const result = drawings.raster.draw(width, height, rule, &outline) catch {
                return drawings.refuse(key);
            };
            const added = entry orelse painter.glyphs.add(.letter, key, .{
                .width = result.width,
                .height = result.height,
                .pixels = result.pixels,
                .stride = strips.sheet_width,
            }) catch |failure| switch (failure) {
                error.UploadsFull => {
                    painter.is_full = true;
                    painter.is_missing = true;
                    return;
                },
                // The others may still fit, and this one too when others leave.
                error.AtlasFull => {
                    if (!painter.glyphs.may_hold(.letter, result.width, result.height)) {
                        return drawings.refuse(key);
                    }
                    drawings.refused_count += 1;
                    return;
                },
            };
            // The same shape gives the same strips, so an entry that was there is still right.
            const kept = drawings.kept.keep(key, result.strips);
            return drawings.show(kept, added, look, place, piece.corner, painter.target);
        }
    };

    fn show(
        drawings: *const Drawings,
        kept: *const KeptShapes.Shape,
        sheet: gpu.Glyph,
        look: Look,
        place: Place,
        corner: [2]f64,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const source = sheet.source();
        const clip = place.seen();
        const left: f32 = @floatCast(corner[0]);
        const top: f32 = @floatCast(corner[1]);
        var steps = drawings.kept.walk(kept);
        while (steps.next()) |piece| for (piece) |strip| {
            const x = left + @as(f32, @floatFromInt(strip.x));
            const y = top + @as(f32, @floatFromInt(strip.y));
            const width: f32 = @floatFromInt(strip.width);
            const height: f32 = @floatFromInt(strip.height);
            const box_x = place.corner[0] + x;
            const box_y = place.corner[1] + y;
            if (box_x >= clip.right or box_x + width <= clip.left) continue;
            if (box_y >= clip.bottom or box_y + height <= clip.top) continue;
            try target.add_strip_in(.{
                .bounds = .{
                    .x = box_x,
                    .y = box_y,
                    .width = width,
                    .height = height,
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
            }, clip);
        };
    }

    fn refuse(drawings: *Drawings, key: u128) void {
        drawings.count_refused();
        drawings.kept.refuse(key);
    }

    fn count_refused(drawings: *Drawings) void {
        drawings.refused_count += 1;
        drawings.too_large_count += 1;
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
fn key_of(outline: *const strips.Outline, rule: strips.Rule, size: [2]u32) u128 {
    var numbers = [_]u32{
        size[0],
        size[1],
        @bitCast(outline.grid.?.scale),
        @backingInt(rule),
        0,
        0,
        0,
        0,
        0,
        0,
    };
    var dashes: []const u32 = &.{};
    if (outline.line) |line| {
        numbers[4..10].* = .{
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
    var hashes = [2]std.hash.Wyhash{ .init(0x6a09e667f3bcc908), .init(0xbb67ae8584caa73b) };
    for (&hashes) |*hash| {
        hash.update(std.mem.sliceAsBytes(&numbers));
        hash.update(std.mem.sliceAsBytes(dashes));
    }
    outline.hash(&hashes);
    return @as(u128, 1) << 127 | @as(u128, hashes[0].final()) << 64 | hashes[1].final();
}
