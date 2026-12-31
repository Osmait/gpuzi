//! Works out how much each shape of a drawing covers, at the size of this screen, and remembers it.
//! The pixels stay among the letters, in the memory of the graphics card. What is kept here says
//! which piece of them goes where, so a drawing that does not change costs what it takes to look
//! at its points, also when it scrolls or has another color.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const KeptShapes = @import("kept_shapes.zig").KeptShapes;
const Part = @import("shape_crew.zig").Part;
const ShapeCrew = @import("shape_crew.zig").ShapeCrew;
const cut_key = @import("shape_crew.zig").cut_key;
const helpers_most = @import("shape_crew.zig").helpers_most;
const drawing = scene.drawing;
const strips = scene.strips;
const Matrix = scene.Matrix;
const assert = stdx.assert;

pub const Drawings = struct {
    raster: strips.Raster,
    kept: KeptShapes,
    /// Null without helpers.
    crew: ?*ShapeCrew,
    /// See `Limits`.
    ahead_words: u32,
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
        /// Threads that help with the shapes of an image with many of them. There are never more
        /// than half of what the computer has, and none starts before it is needed. Zero for none.
        helpers: u32 = 3,
        /// From how much on, in words of `drawing_words`. Waking them up for less takes longer.
        ahead_words: u32 = 8_192,

        /// For an app that does not draw freely, or only small things.
        pub const smallest: Limits = .{
            .shapes_max = 4,
            .strips_max = 256,
            .helpers = 0,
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
        var kept: KeptShapes = try .init(allocator, limits.shapes_max, limits.strips_max);
        errdefer kept.deinit(allocator);
        assert(limits.helpers <= helpers_most);
        return .{
            .raster = raster,
            .kept = kept,
            .crew = if (limits.helpers == 0)
                null
            else
                try .create(allocator, limits.raster, limits.helpers),
            .ahead_words = limits.ahead_words,
        };
    }

    pub fn deinit(drawings: *Drawings, allocator: std.mem.Allocator) void {
        if (drawings.crew) |crew| crew.destroy(allocator);
        drawings.raster.deinit(allocator);
        drawings.kept.deinit(allocator);
        drawings.* = undefined;
    }

    /// Before the drawings of an image, of one of so many windows that show something.
    pub fn start_image(drawings: *Drawings, windows_count: u32) void {
        drawings.kept.start_image(windows_count);
        // The words of another image may be in the same place.
        if (drawings.crew) |crew| crew.clear();
    }

    /// Says that a drawing will be painted, before any of them is. False when no more fit.
    pub fn look_ahead(drawings: *Drawings, shapes: drawing.Shapes, place: Place) bool {
        const crew = drawings.crew.?;
        if (place.width == 0 or place.height == 0) return true;
        if (!crew.start_drawing(shapes.words, place)) return false;
        var parts: Parts = .{ .shapes = shapes, .place = place };
        while (parts.next()) |next| switch (next) {
            .boxes => {},
            .part => |part| if (!crew.add(&part.outline, part.rule)) return false,
        };
        return true;
    }

    /// Works out what `look_ahead` was told, with help.
    pub fn work_ahead(drawings: *Drawings, glyphs: *gpu.Glyphs) void {
        drawings.crew.?.work(&drawings.raster, &drawings.kept, glyphs);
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
        const done = if (drawings.crew) |crew| crew.parts_of(shapes.words, &place) else &.{};
        var done_count: u32 = 0;
        var parts: Parts = .{ .shapes = shapes, .place = place };
        while (parts.next()) |next| switch (next) {
            .boxes => |boxes| try add_boxes(boxes, place, target),
            .part => |*part| {
                const ahead = if (done_count < done.len) &done[done_count] else null;
                done_count += 1;
                try painter.add(part, ahead);
            },
        };
        if (painter.is_missing) return error.UploadsFull;
    }

    /// What a drawing is painted with, in its order: what is inside of each shape, and then its
    /// line.
    const Parts = struct {
        shapes: drawing.Shapes,
        place: Place,
        /// The line of the shape whose inside was the last one.
        line: ?Painted = null,

        const Painted = struct {
            outline: strips.Outline,
            rule: strips.Rule,
            color: scene.Color,
            gradient: ?scene.Gradient,
        };
        const Next = union(enum) { boxes: []const drawing.Box, part: Painted };

        fn next(parts: *Parts) ?Next {
            if (parts.line) |line| {
                parts.line = null;
                return .{ .part = line };
            }
            while (parts.shapes.next()) |some| {
                const shape = switch (some) {
                    .shape => |shape| shape,
                    .boxes => |boxes| return .{ .boxes = boxes },
                };
                const line: ?Painted = if (shape.line) |line| .{
                    .outline = outline_of(&shape, parts.place, shape.line_of()),
                    // A line that goes over itself is not lighter there.
                    .rule = .nonzero,
                    .color = line.color,
                    .gradient = line.gradient,
                } else null;
                const fill = shape.fill orelse return .{ .part = line orelse continue };
                parts.line = line;
                return .{ .part = .{
                    .outline = outline_of(&shape, parts.place, null),
                    .rule = fill.rule,
                    .color = fill.color,
                    .gradient = fill.gradient,
                } };
            }
            return null;
        }
    };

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
    pub const Piece = struct {
        corner: [2]f64,
        size: [2]u32,

        const step_max = 1_024;

        pub fn of(outline: *const strips.Outline, place: Place, sides_max: [2]u32) ?Piece {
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

        /// `ahead` is the same part, when somebody looked at it before.
        fn add(
            painter: *Painter,
            part: *const Parts.Painted,
            ahead: ?*const Part,
        ) error{SceneFull}!void {
            const place = painter.place;
            const look: Look = .of(part.color, part.gradient, place);
            if (look.is_clear()) return;
            const drawings = painter.drawings;
            const rule = part.rule;
            const piece = if (ahead) |some|
                some.answer.piece orelse return
            else
                Piece.of(&part.outline, place, drawings.raster.sides_max()) orelse return;
            var outline = part.outline;
            outline.grid.?.corner = piece.corner;
            const key = if (ahead) |some| some.answer.key else key_of(&outline, rule, piece.size);
            const known = drawings.kept.find(key);
            if (known) |kept| if (kept.is_refused) return drawings.count_refused();
            const entry = painter.glyphs.find(.letter, key);
            if (known != null and entry != null) {
                return drawings.show(known.?, entry.?, look, place, piece.corner, painter.target);
            }
            const known_result = if (ahead) |some| some.answer.result else .none;
            const wants_cuts = painter.glyphs.takes_cuts and rule == .nonzero;
            if (wants_cuts and outline.line != null) {
                const cut = if (known_result == .cut) &known_result.cut else null;
                if (try painter.add_cut(key ^ cut_key, cut, look, piece.corner)) return;
            }
            if (entry == null and painter.is_full) {
                painter.is_missing = true;
                return;
            }
            drawings.drawn_count += 1;
            const width, const height = piece.size;
            const result = if (known_result == .drawn)
                known_result.drawn
            else
                drawings.raster.draw(width, height, rule, &outline) catch {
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

        /// A line that the graphics card worked out before, or that it gets now when `sheet` is not
        /// null. False when the line has to be drawn here.
        fn add_cut(
            painter: *Painter,
            key: u128,
            sheet: ?*const scene.cuts.Sheet,
            look: Look,
            corner: [2]f64,
        ) error{SceneFull}!bool {
            const drawings = painter.drawings;
            const place = painter.place;
            const known = drawings.kept.find(key);
            const entry = painter.glyphs.find(.letter, key);
            if (known != null and entry != null) {
                try drawings.show(known.?, entry.?, look, place, corner, painter.target);
                return true;
            }
            const new = sheet orelse return false;
            drawings.drawn_count += 1;
            const start = drawings.crew.?.room_start;
            const added = entry orelse painter.glyphs.add_cuts(key, new, start) catch |failure| {
                if (failure == error.AtlasFull) drawings.refused_count += 1;
                if (failure == error.UploadsFull) {
                    painter.is_full = true;
                    painter.is_missing = true;
                }
                return true;
            };
            const kept = drawings.kept.keep(key, new.strips);
            try drawings.show(kept, added, look, place, corner, painter.target);
            return true;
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
pub fn key_of(outline: *const strips.Outline, rule: strips.Rule, size: [2]u32) u128 {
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
