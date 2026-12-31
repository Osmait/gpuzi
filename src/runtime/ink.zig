//! Turns what the interface wants to show, in its own units, into pixels of this screen. Boxes only
//! grow. Letters are drawn again at their new size, and kept in the memory of the graphics card for
//! the next frames.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const Drawings = @import("drawings.zig").Drawings;
const Images = @import("images.zig").Images;
const Corner = @import("images.zig").Corner;
const Part = @import("images.zig").Part;
const Found = @import("kept_ink.zig").Found;
const KnownLetter = @import("kept_ink.zig").KnownLetter;
const KeptInk = @import("kept_ink.zig").KeptInk;
const LetterSizes = @import("letter_sizes.zig").LetterSizes;
const Shown = @import("whole_images.zig").Shown;
const Stretch = @import("whole_images.zig").Stretch;
const WholeImages = @import("whole_images.zig").WholeImages;
const assert = stdx.assert;

/// What tells one drawing of a glyph from another. An image is a picture too, so it says so.
const Key = packed struct(u128) {
    name: u32,
    /// In 64ths of a pixel. Of an image, its width and its height in pixels.
    size: u32,
    /// Where it starts inside a pixel. Of an image, whether it covers the box that `size` is of.
    step: u2 = 0,
    is_image: bool = false,
    /// Of an image with round corners, which is cut in other pieces.
    is_round: bool = false,
    /// Which of its pieces, and which frame of one that moves. A large emoji has pieces too.
    piece: u16 = 0,
    frame: u16 = 0,
    /// Of a letter with a column for each stripe of a pixel.
    is_striped: bool = false,
    /// Of the only corner that the piece has, in 256ths of a pixel.
    radius: u26 = 0,
    /// Set in the keys of `drawings.zig`, which has its own.
    is_drawing: bool = false,
};

const steps = text.steps_per_pixel;
/// The pieces of a large emoji, as the ones of a photo.
const glyph_piece_side = 128;
/// Of the outline of a large letter. The ones of Chinese have some hundreds of points.
const letter_words_max = 4_096;

/// What letters and images come from. Either may be missing in an app that has none.
pub const Sources = struct {
    fonts: ?*text.Fonts = null,
    images: ?*Images = null,
    drawings: ?*Drawings = null,
    /// What the names of the drawings mean, which each window has its own.
    drawn: ?*const core.Drawings = null,
    videos: ?*const gpu.Videos = null,
    /// What the numbers of the window are.
    colors: stdx.Colors = .srgb,
    /// Where to write the place of each view of the system that is in this frame.
    native_places: ?*[stdx.native_views_max]?stdx.NativePlace = null,
    /// For the images that move.
    now_ns: u64 = 0,
};

/// Adds `source` to `target`, `scale` times larger. `kept.start` got what it is a piece of, and
/// `first` is where it starts there. True when some letter or image did not arrive in time and
/// drawing the same again would show it.
pub fn paint(
    sources: Sources,
    glyphs: *gpu.Glyphs,
    kept: *KeptInk,
    source: []const scene.Primitive,
    first: u32,
    target: *scene.Scene,
) error{SceneFull}!bool {
    assert(std.math.isFinite(kept.scale));
    assert(kept.scale > 0);
    var painter: Painter = .{ .sources = sources, .glyphs = glyphs, .scale = kept.scale };
    painter.whole_images = &kept.whole_images;
    painter.letter_sizes = &kept.letter_sizes;
    try kept.paint(&painter, source, first, target);
    return glyphs.wants_another_frame();
}

/// Before `paint`, for all that is in an image: works out the shapes of its drawings with help,
/// when there are many.
pub fn prepare_drawings(
    drawings: *Drawings,
    drawn: *const core.Drawings,
    glyphs: *gpu.Glyphs,
    scale: f32,
    source: []const scene.Primitive,
) void {
    if (drawings.crew == null or drawn.words_used < drawings.ahead_words) return;
    for (source) |*primitive| {
        if (primitive.kind != .named_drawing) continue;
        const place = place_of(primitive, drawn, scale);
        // What does not fit is worked out when it is painted.
        if (!drawings.look_ahead(drawn.shapes_of(primitive.name), place)) break;
    }
    drawings.work_ahead(glyphs);
}

/// Where a drawing goes. It starts at a whole pixel, so that what is known of it is good until its
/// size changes.
fn place_of(
    primitive: *const scene.Primitive,
    drawn: *const core.Drawings,
    scale: f32,
) Drawings.Place {
    const inside = primitive.parameters;
    const space = drawn.space_of(primitive.name) orelse inside[2..4].*;
    return .{
        .corner = .{
            @round(primitive.bounds[0] * scale),
            @round(primitive.bounds[1] * scale),
        },
        .width = to_pixels(primitive.bounds[2] * scale),
        .height = to_pixels(primitive.bounds[3] * scale),
        .clip = scene.clip_in_pixels(primitive.clip, scale),
        .opacity = @as(f32, @floatFromInt(primitive.color.alpha)) / 255,
        .before = .{
            .a = if (space[0] > 0) inside[2] / space[0] else 1,
            .d = if (space[1] > 0) inside[3] / space[1] else 1,
            .e = inside[0],
            .f = inside[1],
        },
        .scale = scale,
    };
}

const Painter = struct {
    sources: Sources,
    glyphs: *gpu.Glyphs,
    scale: f32,
    whole_images: *WholeImages = undefined,
    letter_sizes: *LetterSizes = undefined,
    /// This frame can bring no more pixels, so there is no need to draw letters for it.
    is_full: bool = false,
    /// The images took their part of it.
    has_no_share: bool = false,
    /// A piece of the image that is painted now has to wait for another frame.
    waits: bool = false,
    /// The size of the letter that was just asked for, when no frame may bring it.
    too_large: ?[2]u32 = null,

    pub fn drawing(
        painter: *Painter,
        primitive: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const drawings = painter.sources.drawings orelse return;
        const drawn = painter.sources.drawn orelse return;
        const place = place_of(&primitive, drawn, painter.scale);
        const shapes = drawn.shapes_of(primitive.name);
        const glyphs = painter.glyphs;
        const is_full = painter.is_full;
        drawings.paint(shapes, place, is_full, glyphs, target) catch |failure| switch (failure) {
            error.SceneFull => return error.SceneFull,
            error.UploadsFull => painter.is_full = true,
        };
    }

    /// At whole pixels, so that it is not blurred. A large one goes in pieces, and the ones that
    /// are not seen are not asked for.
    pub fn image(
        painter: *Painter,
        primitive: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const id: core.Image = @fromBackingInt(@intCast(primitive.name));
        if (id.video_index()) |index| return painter.video(&primitive, index, target);
        if (id.native_view_index()) |index| return painter.native_view(&primitive, index);
        const images = painter.sources.images orelse return;
        const own_size = images.size_of(id) orelse return;
        const look = scene.NamedImage.look_of(&primitive);
        const fitted: Fitted = .init(&primitive, look, own_size, painter.scale);
        const piece_side = images.side_of_pieces(id, fitted.whole) orelse return;
        const frames = images.show(id, painter.sources.now_ns);
        var radii = look.radii;
        for (&radii) |*radius| radius.* *= painter.scale;
        const placed: Placed = .init(.{
            .name = primitive.name,
            .size = fitted.size,
            .whole = fitted.whole,
            .covers = fitted.covers,
            .radii = radii,
            .piece_side = piece_side,
            .frame = frames[0],
        }, &fitted, scene.clip_in_pixels(primitive.clip, painter.scale));
        const uploads_before = painter.glyphs.uploads().len;
        const first = target.count;
        painter.waits = false;
        const holds = frames[0] != frames[1] and painter.keep_frame(&placed, frames[1]);
        painter.glyphs.spare_shown(holds);
        defer painter.glyphs.spare_shown(false);
        // One that moves stays in this frame until all that is seen of it has arrived. Otherwise
        // the next one would come before, and its last pieces would never be seen.
        defer if (painter.waits) images.wait(id);
        var seen_count: u32 = 0;
        var late_count: u32 = 0;
        for (0..placed.pieces.count()) |index| {
            const part = placed.pieces.at(@intCast(index));
            const box = placed.box_of(part) orelse continue;
            seen_count += 1;
            var key = placed.key_of(@intCast(index), part);
            const entry = painter.glyphs.find(.picture, @bitCast(key)) orelse late: {
                const corner = placed.pieces.corner_of(part);
                if (painter.piece_of(id, key, fitted, part, corner)) |entry| break :late entry;
                late_count += 1;
                // It did not arrive in time. The same piece of the last frame is better than none.
                key.frame = frames[1];
                break :late painter.glyphs.find(.picture, @bitCast(key)) orelse continue;
            };
            try placed.add_piece(part, box, entry, primitive.color, target);
        }
        const frame = painter.glyphs.frame;
        if (seen_count == 0) return;
        if (late_count == 0) return painter.whole_images.remember(&placed.shown, frame);
        const has_progress = painter.glyphs.uploads().len > uploads_before or
            painter.glyphs.lacks_staging;
        const old = painter.whole_images.find(primitive.name, frame) orelse {
            // Otherwise one that moves would go on before its frame was seen.
            if (painter.whole_images.is_freeing(primitive.name)) painter.waits = true;
            return painter.whole_images.note_freed(primitive.name, has_progress);
        };
        if (placed.turned == null) {
            if (holds) {
                target.count = first;
                try painter.hold_frame(&placed, frames[1], primitive.color, target);
            }
            painter.stand_in(&old.shown, &placed, frames[1], primitive.color, target);
        } else painter.stand_in_turned(&old.shown, &placed, primitive.color, first, target);
        old.note_progress(has_progress);
    }

    /// Nothing is painted there: the window puts the view over it.
    fn native_view(
        painter: *Painter,
        primitive: *const scene.Primitive,
        index: stdx.NativeViewIndex,
    ) void {
        const places = painter.sources.native_places orelse return;
        // At whole pixels, as an image. The system blurs all of one that is between two of them.
        const scale: @Vector(4, f32) = @splat(painter.scale);
        const box: @Vector(4, f32) = scene.edges_in_pixels(primitive.bounds, painter.scale);
        const clip = scene.clip_in_pixels(primitive.clip, painter.scale);
        const edges: @Vector(4, f32) = .{ clip.left, clip.top, clip.right, clip.bottom };
        places[index] = .{ .bounds = box / scale, .clip = edges / scale };
    }

    /// It is noted also when it shows nothing yet, because its first frame has to be seen.
    fn video(
        painter: *Painter,
        primitive: *const scene.Primitive,
        index: stdx.VideoIndex,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const videos = painter.sources.videos orelse return;
        painter.glyphs.videos = videos;
        painter.glyphs.videos_named.set(index);
        const shown = &videos.all[index];
        if (!shown.is_live()) return;
        const size = [2]u32{ shown.width, shown.height };
        const scale = painter.scale;
        const look = scene.NamedImage.look_of(primitive);
        const bounds = if (look.fit == .contain)
            scene.contained(primitive.bounds, size, scale)
        else
            primitive.bounds;
        var box = scene.edges_in_pixels(bounds, scale);
        if (look.is_posed) for (0..2) |axis| {
            // Around its own middle, and not in whole pixels, so that it does not jump on its way.
            const length = bounds[axis + 2] * scale * look.scale;
            box[axis] = (bounds[axis] + bounds[axis + 2] / 2) * scale - length / 2;
            box[axis + 2] = length;
        };
        const larger = scale * look.scale;
        try target.add_video_in(.{
            .bounds = .{ .x = box[0], .y = box[1], .width = box[2], .height = box[3] },
            .index = index,
            .texels = @backingInt(shown.texels),
            .size = size,
            .corners = .{
                .top_left = look.radii[0] * larger,
                .top_right = look.radii[1] * larger,
                .bottom_right = look.radii[2] * larger,
                .bottom_left = look.radii[3] * larger,
            },
            .alpha = primitive.color.alpha,
            .turn = look.turn,
            .covers = look.fit == .cover,
            .is_wide = painter.sources.colors == .display_p3,
        }, scene.clip_in_pixels(primitive.clip, scale));
    }

    /// Of one that moves: while its new frame is on its way, the pieces of the one before it are
    /// used before any new piece looks for room, so that they do not leave for it. False when it is
    /// all there, and when there is no room for both: then the old pieces leave one after another.
    fn keep_frame(painter: *Painter, placed: *const Placed, number: u16) bool {
        var is_whole = true;
        var seen_count: u32 = 0;
        for (0..placed.pieces.count()) |index| {
            const part = placed.pieces.at(@intCast(index));
            if (placed.box_of(part) == null) continue;
            const key = placed.key_of(@intCast(index), part);
            is_whole = is_whole and painter.glyphs.has(.picture, @bitCast(key));
            seen_count += 1;
        }
        if (is_whole) return false;
        const side = placed.shown.piece_side;
        if (!painter.glyphs.may_hold_pieces(2 * seen_count, side)) return false;
        // What others show takes room too. That is known when nothing more arrives, and then only
        // the pieces whose new one is there may leave, while that helps.
        const name = placed.shown.name;
        const holds = painter.whole_images.find(name, painter.glyphs.frame) != null;
        if (!holds and !painter.whole_images.is_freeing(name)) return false;
        for (0..placed.pieces.count()) |index| {
            const part = placed.pieces.at(@intCast(index));
            if (placed.box_of(part) == null) continue;
            var key = placed.key_of(@intCast(index), part);
            if (!holds and painter.glyphs.has(.picture, @bitCast(key))) continue;
            key.frame = number;
            _ = painter.glyphs.find(.picture, @bitCast(key));
        }
        return holds;
    }

    /// Of one that moves, each frame is seen when all of it is there, and until then the one before
    /// it. Otherwise a person would see parts of two frames at once. A piece that was not seen in
    /// the frame before, as when a list goes down, is the one of the new frame.
    fn hold_frame(
        painter: *Painter,
        placed: *const Placed,
        number: u16,
        tint: scene.Color,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        for (0..placed.pieces.count()) |index| {
            const part = placed.pieces.at(@intCast(index));
            const box = placed.box_of(part) orelse continue;
            const key = placed.key_of(@intCast(index), part);
            var key_before = key;
            key_before.frame = number;
            const entry = painter.glyphs.find(.picture, @bitCast(key_before)) orelse
                painter.glyphs.find(.picture, @bitCast(key)) orelse continue;
            try placed.add_piece(part, box, entry, tint, target);
        }
        // It takes the room that the new one may need, so somebody has to look again, and the frame
        // after the new one has to wait too.
        painter.glyphs.has_stand_in = true;
        painter.waits = true;
    }

    /// Where a piece is missing, what the image was the last time that it was whole. Only there, so
    /// that a clear one is not painted twice.
    fn stand_in(
        painter: *Painter,
        old: *const Shown,
        placed: *const Placed,
        frame_before: u16,
        tint: scene.Color,
        target: *scene.Scene,
    ) void {
        const before = target.count;
        const pieces: Pieces = .init(old.size, old.piece_side, old.radii);
        for (0..placed.pieces.count()) |index| {
            const part = placed.pieces.at(@intCast(index));
            const box = placed.box_of(part) orelse continue;
            var key = placed.key_of(@intCast(index), part);
            if (painter.glyphs.find(.picture, @bitCast(key)) != null) continue;
            key.frame = frame_before;
            if (painter.glyphs.find(.picture, @bitCast(key)) != null) continue;
            const hole = placed.clip.intersect(.from(box));
            painter.fill_hole(old, &pieces, placed, hole, tint, target) catch {
                // The room is for what has to be there. The image is as it was without this.
                target.count = before;
                return;
            };
        }
        if (target.count > before) painter.glyphs.has_stand_in = true;
    }

    /// The same for one that is turned or larger, whose holes are not upright boxes that a clip
    /// could cut. So all of it is what it was, until all of the new size is there. `first` is where
    /// its new pieces start in `target`.
    fn stand_in_turned(
        painter: *Painter,
        old: *const Shown,
        placed: *const Placed,
        tint: scene.Color,
        first: u32,
        target: *scene.Scene,
    ) void {
        const before = placed.as_large_as(old);
        var seen_count: u32 = 0;
        for (0..before.pieces.count()) |index| {
            const part = before.pieces.at(@intCast(index));
            if (before.box_of(part) == null) continue;
            const key = before.key_of(@intCast(index), part);
            // With a hole of its own it is no better than the new pieces.
            if (painter.glyphs.find(.picture, @bitCast(key)) == null) return;
            seen_count += 1;
        }
        // The room is for what has to be there.
        if (seen_count > target.primitives.len - first) return;
        target.count = first;
        for (0..before.pieces.count()) |index| {
            const part = before.pieces.at(@intCast(index));
            const box = before.box_of(part) orelse continue;
            const key = before.key_of(@intCast(index), part);
            const entry = painter.glyphs.find(.picture, @bitCast(key)).?;
            before.add_piece(part, box, entry, tint, target) catch unreachable;
        }
        painter.glyphs.has_stand_in = true;
    }

    fn fill_hole(
        painter: *Painter,
        old: *const Shown,
        pieces: *const Pieces,
        placed: *const Placed,
        hole: scene.Clip,
        tint: scene.Color,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const across: Stretch = .init(old, &placed.shown, 0);
        const down: Stretch = .init(old, &placed.shown, 1);
        for (0..pieces.rows.count) |row| {
            const rows = pieces.rows.at(@intCast(row));
            const top = placed.corner[1] + down.at(rows[0]);
            const bottom = placed.corner[1] + down.at(rows[0] + rows[1]);
            if (bottom <= hole.top or top >= hole.bottom) continue;
            for (0..pieces.columns.count) |column| {
                const index: u32 = @intCast(row * pieces.columns.count + column);
                const part = pieces.at(index);
                const left = placed.corner[0] + across.at(part.x);
                const right = placed.corner[0] + across.at(part.x + part.width);
                if (right <= hole.left or left >= hole.right) continue;
                const key = piece_key(old, pieces, index, part);
                const entry = painter.glyphs.find(.picture, @bitCast(key)) orelse continue;
                const is_as_large = right - left == @as(f32, @floatFromInt(entry.width)) and
                    bottom - top == @as(f32, @floatFromInt(entry.height));
                try target.add_glyph_in(.{
                    .bounds = .{
                        .x = left,
                        .y = top,
                        .width = right - left,
                        .height = bottom - top,
                    },
                    .source = entry.source(),
                    .color = untinted(tint),
                    .is_picture = true,
                    .is_stretched = !is_as_large,
                    .tint = tint,
                }, hole);
            }
        }
    }

    /// One that is not in the atlas yet. Null when it has to wait.
    fn piece_of(
        painter: *Painter,
        id: core.Image,
        key: Key,
        fitted: Fitted,
        part: Part,
        corner: ?Corner,
    ) ?gpu.Glyph {
        if (painter.glyphs.refuses_picture(part.width, part.height)) return null;
        if (!painter.is_full and !painter.has_no_share) {
            painter.has_no_share = !painter.glyphs.take_image_share(part.width * part.height * 4);
        }
        if (painter.is_full or painter.has_no_share) {
            painter.waits = true;
            return null;
        }
        const images = painter.sources.images.?;
        const inside = fitted.inside(part);
        const bitmap = images.draw(id, fitted.whole, inside, corner) orelse return null;
        // In an atlas with no room for all of it, waiting would not help.
        defer painter.waits = painter.waits or painter.is_full;
        return painter.add(.picture, key, bitmap);
    }

    /// One larger than any picture of a letter, or than what a frame may bring. When its outline
    /// cannot be painted, it is as large as the largest of them, which is better than nothing.
    fn large_letter(
        painter: *Painter,
        primitive: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        if (try painter.outlined(primitive, target)) return;
        const found = switch (painter.picture_of(primitive)) {
            .letter => |letter| letter.glyph,
            .borrowed => |borrowed| borrowed,
            .nothing, .missing => return,
            .large => {
                painter.letter_sizes.left_out = painter.too_large;
                return;
            },
        };
        try target.add_glyph_in(found, scene.clip_in_pixels(primitive.clip, painter.scale));
    }

    /// Paints a letter as something that an app draws. False when it does not fit.
    fn outlined(
        painter: *Painter,
        primitive: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!bool {
        const drawings = painter.sources.drawings orelse return false;
        const name: text.Name = @bitCast(primitive.name);
        var words: [letter_words_max]u32 = undefined;
        var pen: scene.drawing.Writer = .{ .words = &words };
        const font: text.FontId = @fromBackingInt(name.font);
        const traced = painter.sources.fonts.?.trace(font, name.index, &pen) catch return false;
        const reach = traced orelse return true;
        const rule: scene.drawing.Rule = if (reach.is_even_odd) .evenodd else .nonzero;
        pen.paint(.{ .fill = .{ .color = primitive.color, .rule = rule } }) catch return false;
        if (pen.is_wrong) return false;
        const scale = painter.scale;
        const size = primitive.bounds[2] * scale;
        // It starts where a smaller one would.
        const across = @round(primitive.bounds[0] * scale * steps) / steps;
        const x = @floor(across);
        const left = @floor(reach.left * size);
        const top = @floor(reach.top * size);
        const counts = [_]u64{ drawings.refused_count, drawings.too_large_count };
        drawings.paint(.{ .words = words[0..pen.count] }, .{
            .corner = .{ x + left, @round(primitive.bounds[1] * scale) + top },
            .width = to_pixels(@ceil(reach.right * size) + 1 - left),
            .height = to_pixels(@ceil(reach.bottom * size) - top),
            .clip = scene.clip_in_pixels(primitive.clip, scale),
            .opacity = 1,
            .before = .{
                .a = primitive.bounds[2],
                .d = primitive.bounds[2],
                .e = (across - x - left) / scale,
                .f = -top / scale,
            },
            .scale = scale,
        }, painter.is_full, painter.glyphs, target) catch |failure| switch (failure) {
            error.SceneFull => return error.SceneFull,
            error.UploadsFull => painter.is_full = true,
        };
        if (drawings.too_large_count == counts[1]) return true;
        // It is not a drawing of the app that was left out.
        drawings.refused_count, drawings.too_large_count = counts;
        return false;
    }

    /// The pieces of an emoji that is too large to go in one frame, each one with its own place in
    /// the atlas. How large it is, only its font knows. So there are enough pieces for one that is
    /// twice as wide and as tall as its size, and those that have nothing are remembered as empty.
    pub fn large_glyph(
        painter: *Painter,
        primitive: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        const name: text.Name = @bitCast(primitive.name);
        if (!painter.sources.fonts.?.has_pictures(@fromBackingInt(name.font))) {
            return painter.large_letter(primitive, target);
        }
        const across = @round(primitive.bounds[0] * painter.scale * steps);
        const x = @round(across / steps);
        const y = @round(primitive.bounds[1] * painter.scale);
        const size_64 = painter.size_of(&primitive);
        const count = std.math.divCeil(u32, 2 * size_64, glyph_piece_side * 64) catch unreachable;
        const clip = scene.clip_in_pixels(primitive.clip, painter.scale);
        // It is drawn whole, and only once in a frame.
        var bitmap: ?text.Bitmap = null;
        var is_drawn = false;
        for (0..count * count) |index| {
            const key: Key = .{
                .name = primitive.name,
                .size = size_64,
                // The whole glyph has none.
                .piece = @intCast(index + 1),
            };
            const entry = painter.glyphs.find(.picture, @bitCast(key)) orelse added: {
                if (painter.is_full or painter.has_no_share) continue;
                if (!is_drawn) bitmap = painter.sources.fonts.?.draw(
                    @fromBackingInt(name.font),
                    .{ .glyph = name.index, .size_64 = size_64, .step = 0 },
                );
                is_drawn = true;
                const left: u32 = @intCast(index % count * glyph_piece_side);
                const top: u32 = @intCast(index / count * glyph_piece_side);
                const piece = piece_of_glyph(bitmap, left, top);
                if (painter.glyphs.refuses_picture(piece.width, piece.height)) continue;
                const bytes = piece.width * piece.height * 4;
                painter.has_no_share = !painter.glyphs.take_image_share(bytes);
                if (painter.has_no_share) continue;
                break :added painter.add(.picture, key, piece) orelse continue;
            };
            if (entry.is_empty()) continue;
            try target.add_glyph_in(.{
                .bounds = .{
                    .x = x + @as(f32, @floatFromInt(entry.offset[0])),
                    .y = y + @as(f32, @floatFromInt(entry.offset[1])),
                    .width = @floatFromInt(entry.width),
                    .height = @floatFromInt(entry.height),
                },
                .source = entry.source(),
                .color = primitive.color,
                .is_picture = true,
            }, clip);
        }
    }

    fn piece_of_glyph(bitmap: ?text.Bitmap, left: u32, top: u32) gpu.Bitmap {
        const nothing: gpu.Bitmap = .{ .width = 0, .height = 0, .pixels = &.{}, .stride = 0 };
        const whole = bitmap orelse return nothing;
        if (left >= whole.width or top >= whole.height) return nothing;
        const stride = whole.width * 4;
        return .{
            .width = @min(glyph_piece_side, whole.width - left),
            .height = @min(glyph_piece_side, whole.height - top),
            .offset = .{
                to_offset(whole.left + @as(i32, @intCast(left))),
                to_offset(whole.top + @as(i32, @intCast(top))),
            },
            .pixels = whole.pixels[top * stride + left * 4 ..],
            .stride = stride,
        };
    }

    /// Whether it may be more than what one frame brings. With room for less than a piece, cutting
    /// it does not help.
    fn is_large(painter: *const Painter, size_64: u32) bool {
        const side = size_64 * 3 / 2 / 64;
        if (painter.glyphs.may_hold(.picture, side, side)) return false;
        return painter.glyphs.may_hold(.picture, glyph_piece_side, glyph_piece_side);
    }

    fn size_of(painter: *const Painter, primitive: *const scene.Primitive) u32 {
        const size = @round(primitive.bounds[2] * painter.scale * 64);
        return @intFromFloat(std.math.clamp(size, 1, text.size_max * 64));
    }

    pub fn glyph(painter: *Painter, primitive: scene.Primitive) Found {
        if (painter.sources.fonts) |fonts| {
            const name: text.Name = @bitCast(primitive.name);
            const is_letter = !fonts.has_pictures(@fromBackingInt(name.font));
            const size = primitive.bounds[2] * painter.scale;
            if (is_letter and size > text.size_max) return .large;
        }
        return painter.picture_of(primitive);
    }

    /// The same for a letter that is in the atlas already, as most are, without an answer that has
    /// to be read again.
    pub fn known_letter(
        painter: *Painter,
        primitive: *const scene.Primitive,
        clip: scene.Clip,
        to: KnownLetter.Places,
    ) KnownLetter {
        const fonts = painter.sources.fonts orelse return .unknown;
        const name: text.Name = @bitCast(primitive.name);
        if (fonts.has_pictures(@fromBackingInt(name.font))) return .unknown;
        if (primitive.bounds[2] * painter.scale > text.size_max) return .unknown;
        const is_striped = painter.glyphs.is_striped;
        const across = @round(primitive.bounds[0] * painter.scale * steps);
        const x = @floor(across / steps);
        const key: Key = .{
            .name = primitive.name,
            .size = painter.size_of(primitive),
            .step = @intFromFloat(across - x * steps),
            .is_striped = is_striped,
        };
        const entry, const use = painter.glyphs.find_to_keep(.letter, @bitCast(key)) orelse
            return .unknown;
        if (entry.is_empty()) return .nothing;
        var letter: scene.Glyph = .{
            .bounds = .{
                .x = x,
                .y = @round(primitive.bounds[1] * painter.scale),
                .width = 0,
                .height = 0,
            },
            .source = undefined,
            .color = primitive.color,
            .is_striped = is_striped,
        };
        place_letter(&letter, entry);
        return to.write(letter, clip, use);
    }

    fn picture_of(painter: *Painter, primitive: scene.Primitive) Found {
        const fonts = painter.sources.fonts orelse return .missing;
        const name: text.Name = @bitCast(primitive.name);
        const font: text.FontId = @fromBackingInt(name.font);
        const is_picture = fonts.has_pictures(font);
        const is_striped = painter.glyphs.is_striped and !is_picture;
        const size_64 = painter.size_of(&primitive);
        if (is_picture and painter.is_large(size_64)) return .large;
        // Letters stand on whole pixels, or every line would be blurred in another way. To the
        // sides a quarter of a pixel is enough for the spaces between them to look even.
        const across = @round(primitive.bounds[0] * painter.scale * steps);
        const x = if (is_picture) @round(across / steps) else @floor(across / steps);
        const y = @round(primitive.bounds[1] * painter.scale);
        const key: Key = .{
            .name = primitive.name,
            .size = size_64,
            .step = if (is_picture) 0 else @intFromFloat(across - x * steps),
            .is_striped = is_striped,
        };
        const kind: gpu.GlyphKind = if (is_picture) .picture else .letter;
        var found: scene.Glyph = .{
            .bounds = .{ .x = x, .y = y, .width = 0, .height = 0 },
            .source = undefined,
            .color = primitive.color,
            .is_picture = is_picture,
            .is_striped = is_striped,
        };
        if (painter.glyphs.find_to_keep(kind, @bitCast(key))) |kept| {
            const entry, const use = kept;
            if (entry.is_empty()) return .nothing;
            place_letter(&found, entry);
            return .{ .letter = .{ .glyph = found, .use = use } };
        }
        const entry = painter.draw(kind, font, name.index, key) orelse {
            if (painter.too_large != null) return .large;
            // One that only waits for its turn has its own place in the next frame.
            if (is_picture or painter.is_full) return .missing;
            place_letter(&found, painter.beside(key) orelse return .missing);
            return .{ .borrowed = found };
        };
        if (entry.is_empty()) return .nothing;
        place_letter(&found, entry);
        return .{ .letter = .{
            .glyph = found,
            .use = painter.glyphs.use_of(kind, @bitCast(key)),
        } };
    }

    /// `letter` starts where the pen is.
    inline fn place_letter(letter: *scene.Glyph, entry: gpu.Glyph) void {
        letter.bounds.x += @floatFromInt(entry.offset[0]);
        letter.bounds.y += @floatFromInt(entry.offset[1]);
        const columns: u32 = if (letter.is_striped) 3 else 1;
        letter.bounds.width = @floatFromInt(entry.width / columns);
        letter.bounds.height = @floatFromInt(entry.height);
        letter.source = entry.source();
    }

    /// The same letter as it was drawn for another part of a pixel. It is less than a pixel away
    /// from its place, which is better than a hole.
    fn beside(painter: *Painter, key: Key) ?gpu.Glyph {
        var other = key;
        for (0..steps) |step| {
            other.step = @intCast(step);
            const entry = painter.glyphs.find(.letter, @bitCast(other)) orelse continue;
            if (!entry.is_empty()) return entry;
        }
        return null;
    }

    fn draw(
        painter: *Painter,
        kind: gpu.GlyphKind,
        font: text.FontId,
        index: u32,
        key: Key,
    ) ?gpu.Glyph {
        painter.too_large = null;
        if (painter.is_full) return null;
        if (kind == .letter) {
            if (painter.letter_sizes.find(@bitCast(key))) |size| {
                if (painter.is_too_large(size)) return null;
                if (painter.glyphs.refuses_letter(size[0], size[1])) return null;
            }
            painter.letter_sizes.drawn_count += 1;
        }
        const bitmap = painter.sources.fonts.?.draw(font, .{
            .glyph = index,
            .size_64 = key.size,
            .step = key.step,
            .is_striped = key.is_striped,
        });
        // What has nothing to show is remembered too, or it would be drawn in every frame.
        const drawn: gpu.Bitmap = if (bitmap) |some| .{
            .width = some.width,
            .height = some.height,
            .offset = .{ to_offset(some.left), to_offset(some.top) },
            .pixels = some.pixels,
            .stride = some.width * kind.bytes_per_texel(),
        } else .{ .width = 0, .height = 0, .pixels = &.{}, .stride = 0 };
        return painter.add(kind, key, drawn);
    }

    fn add(painter: *Painter, kind: gpu.GlyphKind, key: Key, drawn: gpu.Bitmap) ?gpu.Glyph {
        return painter.glyphs.add(kind, @bitCast(key), drawn) catch |failure| switch (failure) {
            error.UploadsFull => {
                painter.is_full = true;
                return null;
            },
            // The others may still fit.
            error.AtlasFull => {
                if (kind == .letter) {
                    painter.letter_sizes.remember(@bitCast(key), drawn.width, drawn.height);
                    _ = painter.is_too_large(.{ drawn.width, drawn.height });
                }
                return null;
            },
        };
    }

    /// Whether no frame may bring this letter, also one with nothing else. It is noted.
    fn is_too_large(painter: *Painter, size: [2]u32) bool {
        const fits = painter.glyphs.may_hold(.letter, size[0], size[1]);
        painter.too_large = if (fits) null else size;
        return !fits;
    }
};

/// Where an image goes, in whole pixels.
const Fitted = struct {
    corner: [2]f32,
    /// What is seen of it.
    size: [2]u32,
    /// All of it. Only one that covers its box is larger than what is seen.
    whole: [2]u32,
    covers: bool,
    /// Null for one in whole pixels, whose texels are pixels.
    turned: ?Turned,

    /// How far a turned one is from its place. Otherwise the edge between two of its pieces would
    /// often go just through the middle of the pixels, which are then of both pieces or of neither.
    const off_middles = 0.0037;
    /// Of what is stretched too, each side has its own scale.
    const Turned = struct { center: [2]f32, scale: [2]f32, turn: f32 };

    fn init(
        primitive: *const scene.Primitive,
        look: scene.NamedImage.Look,
        own_size: [2]u32,
        scale: f32,
    ) Fitted {
        const fit = look.fit;
        const bounds = if (fit == .contain)
            scene.contained(primitive.bounds, own_size, scale)
        else
            primitive.bounds;
        var edges = scene.edges_in_pixels(bounds, scale);
        // It has the same size wherever it goes, or its pieces would be made again on the way.
        if (look.is_posed) for (edges[2..], bounds[2..4]) |*side, length| {
            side.* = @max(@round(length * scale), 1);
        };
        const turn = scene.exact_turn(look.turn);
        const is_turned = turn != 0 or look.scale != 1;
        const size: [2]u32 = .{
            @intFromFloat(@min(edges[2], Images.side_max)),
            @intFromFloat(@min(edges[3], Images.side_max)),
        };
        const covers = fit == .cover;
        return .{
            .corner = edges[0..2].*,
            .size = size,
            .whole = if (covers) scene.covering(size, own_size, Images.side_max) else size,
            .covers = covers,
            .turned = if (!is_turned) null else .{
                .center = .{
                    (bounds[0] + bounds[2] / 2) * scale + off_middles,
                    (bounds[1] + bounds[3] / 2) * scale + off_middles,
                },
                .scale = @splat(look.scale),
                .turn = turn,
            },
        };
    }

    /// The same piece, from the corner of all of it.
    fn inside(fitted: Fitted, part: Part) Part {
        var result = part;
        result.x += (fitted.whole[0] - fitted.size[0]) / 2;
        result.y += (fitted.whole[1] - fitted.size[1]) / 2;
        return result;
    }
};

/// An image in its place on the screen, in pieces.
const Placed = struct {
    shown: Shown,
    corner: [2]f32,
    clip: scene.Clip,
    pieces: Pieces,
    turned: ?Fitted.Turned,

    fn init(shown: Shown, fitted: *const Fitted, clip: scene.Clip) Placed {
        return .{
            .shown = shown,
            .corner = fitted.corner,
            .clip = clip,
            .pieces = .init(shown.size, shown.piece_side, shown.radii),
            .turned = fitted.turned,
        };
    }

    /// What a turned one was at another size, stretched over the same place.
    fn as_large_as(placed: *const Placed, old: *const Shown) Placed {
        var result = placed.*;
        result.shown = old.*;
        result.pieces = .init(old.size, old.piece_side, old.radii);
        for (&result.turned.?.scale, old.size, placed.shown.size) |*scale, from, to| {
            scale.* *= @as(f32, @floatFromInt(to)) / @as(f32, @floatFromInt(from));
        }
        return result;
    }

    fn posed(placed: *const Placed, part: Part) ?scene.Glyph.Posed {
        const turned = placed.turned orelse return null;
        const size = placed.shown.size;
        return .{ .turn = turned.turn, .soft = .{
            .left = part.x == 0,
            .top = part.y == 0,
            .right = part.x + part.width == size[0],
            .bottom = part.y + part.height == size[1],
        } };
    }

    /// Before it turns around its own center, which goes around the one of the image.
    fn turned_box_of(placed: *const Placed, turned: Fitted.Turned, part: Part) ?scene.Rect {
        const starts = [2]u32{ part.x, part.y };
        const sides = [2]u32{ part.width, part.height };
        var away: [2]f32 = undefined;
        var size: [2]f32 = undefined;
        for (&away, &size, starts, sides, 0..) |*far, *side, start, length, axis| {
            const twice: f32 = @floatFromInt(2 * start + length);
            const whole: f32 = @floatFromInt(placed.shown.size[axis]);
            far.* = (twice - whole) / 2 * turned.scale[axis];
            side.* = @as(f32, @floatFromInt(length)) * turned.scale[axis];
        }
        const cosine = @cos(turned.turn);
        const sine = @sin(turned.turn);
        const box: scene.Rect = .{
            .x = turned.center[0] + cosine * away[0] - sine * away[1] - size[0] / 2,
            .y = turned.center[1] + sine * away[0] + cosine * away[1] - size[1] / 2,
            .width = size[0],
            .height = size[1],
        };
        const reach = scene.turned(.from(box), turned.turn);
        return if (reach.intersect(placed.clip).is_empty()) null else box;
    }

    /// Null when nothing of the piece is seen.
    fn box_of(placed: *const Placed, part: Part) ?scene.Rect {
        if (placed.turned) |turned| return placed.turned_box_of(turned, part);
        const box: scene.Rect = .{
            .x = placed.corner[0] + @as(f32, @floatFromInt(part.x)),
            .y = placed.corner[1] + @as(f32, @floatFromInt(part.y)),
            .width = @floatFromInt(part.width),
            .height = @floatFromInt(part.height),
        };
        return if (scene.Clip.from(box).intersect(placed.clip).is_empty()) null else box;
    }

    fn add_piece(
        placed: *const Placed,
        part: Part,
        box: scene.Rect,
        entry: gpu.Glyph,
        tint: scene.Color,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        try target.add_glyph_in(.{
            .bounds = box,
            .source = entry.source(),
            // Of an image, the color is its tint, and how clear it is.
            .color = untinted(tint),
            .is_picture = true,
            .posed = placed.posed(part),
            .tint = tint,
        }, placed.clip);
    }

    fn key_of(placed: *const Placed, index: u32, part: Part) Key {
        return piece_key(&placed.shown, &placed.pieces, index, part);
    }
};

fn piece_key(shown: *const Shown, pieces: *const Pieces, index: u32, part: Part) Key {
    const corner = pieces.corner_of(part);
    return .{
        .name = shown.name,
        .size = shown.size[0] | shown.size[1] << 16,
        .step = @intFromBool(shown.covers),
        .is_image = true,
        .is_round = pieces.is_round,
        .piece = @intCast(index),
        .frame = shown.frame,
        .radius = if (corner) |round| @intFromFloat(round.radius * 256) else 0,
    };
}

/// How an image is cut to be painted. One with round corners is also cut through its middle, so
/// that no piece has more than one of them.
const Pieces = struct {
    columns: Cut,
    rows: Cut,
    is_round: bool,
    size: [2]u32,
    radii: [4]f32,

    fn init(size: [2]u32, side_max: u32, wanted: [4]f32) Pieces {
        const most = @as(f32, @floatFromInt(@min(size[0], size[1]))) / 2;
        var radii = wanted;
        // As exact as its key, so that what is kept is what would be drawn.
        for (&radii) |*radius| radius.* = @round(@min(radius.*, most) * 256) / 256;
        const is_round = @max(radii[0], radii[1], radii[2], radii[3]) > 0;
        return .{
            .columns = .init(size[0], side_max, is_round),
            .rows = .init(size[1], side_max, is_round),
            .is_round = is_round,
            .size = size,
            .radii = radii,
        };
    }

    fn count(pieces: *const Pieces) u32 {
        return pieces.rows.count * pieces.columns.count;
    }

    fn at(pieces: *const Pieces, index: u32) Part {
        const across = pieces.columns.at(index % pieces.columns.count);
        const down = pieces.rows.at(index / pieces.columns.count);
        return .{ .x = across[0], .y = down[0], .width = across[1], .height = down[1] };
    }

    /// Null when none of it is cut by a corner.
    fn corner_of(pieces: *const Pieces, part: Part) ?Corner {
        if (!pieces.is_round) return null;
        const is_right = part.x >= pieces.columns.half;
        const is_low = part.y >= pieces.rows.half;
        const top: u2 = if (is_right) 1 else 0;
        const radius = pieces.radii[if (is_low) 3 - top else top];
        const reach: u32 = @intFromFloat(@ceil(radius));
        // How far the piece is from the sides that meet in its corner.
        const beside = if (is_right) pieces.size[0] - part.x - part.width else part.x;
        const above = if (is_low) pieces.size[1] - part.y - part.height else part.y;
        if (@max(beside, above) >= reach) return null;
        return .{
            .radius = radius,
            .distance = .{ beside, above },
            .is_right = is_right,
            .is_low = is_low,
        };
    }
};

/// One side of an image, in pieces.
const Cut = struct {
    side_max: u32,
    length: u32,
    /// Where the second half starts. With only one, there where it ends.
    half: u32,
    first_count: u32,
    count: u32,

    fn init(length: u32, side_max: u32, is_halved: bool) Cut {
        // A single pixel has no two halves.
        const half = if (is_halved and length > 1) length / 2 else length;
        const first_count = std.math.divCeil(u32, half, side_max) catch unreachable;
        const others = std.math.divCeil(u32, length - half, side_max) catch unreachable;
        return .{
            .side_max = side_max,
            .length = length,
            .half = half,
            .first_count = first_count,
            .count = first_count + others,
        };
    }

    /// Where the piece starts and how long it is.
    fn at(cut: Cut, index: u32) [2]u32 {
        assert(index < cut.count);
        const is_first = index < cut.first_count;
        const start = if (is_first)
            index * cut.side_max
        else
            cut.half + (index - cut.first_count) * cut.side_max;
        const end = if (is_first) cut.half else cut.length;
        return .{ start, @min(cut.side_max, end - start) };
    }
};

test "ink: the same image, whole and cut to cover, has a name for each" {
    const whole: Shown = .{
        .name = 7,
        .size = .{ 40, 20 },
        .whole = .{ 40, 20 },
        .covers = false,
        .radii = @splat(0),
        .piece_side = 512,
        .frame = 0,
    };
    var cut = whole;
    cut.covers = true;
    cut.whole = .{ 40, 40 };
    const pieces: Pieces = .init(whole.size, whole.piece_side, whole.radii);
    const part = pieces.at(0);
    const key = piece_key(&whole, &pieces, 0, part);
    try std.testing.expectEqual(key, piece_key(&whole, &pieces, 0, part));
    try std.testing.expect(!std.meta.eql(key, piece_key(&cut, &pieces, 0, part)));
}

fn to_pixels(length: f32) u32 {
    return @intFromFloat(std.math.clamp(@round(length), 0, 1 << 24));
}

/// White with the same alpha: how clear it is, with no color of its own.
fn untinted(color: scene.Color) scene.Color {
    return .{ .red = 255, .green = 255, .blue = 255, .alpha = color.alpha };
}

fn to_offset(distance: i32) i16 {
    return @intCast(std.math.clamp(distance, std.math.minInt(i16), std.math.maxInt(i16)));
}
