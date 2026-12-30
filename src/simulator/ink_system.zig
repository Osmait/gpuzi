//! Changes what a window shows in every way, and compares what `runtime.KeptInk` paints with
//! painting the same from nothing, byte by byte. The fonts and the images are invented here. The
//! atlas is the real one, so small that letters leave it all the time.

const std = @import("std");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

const shapes_max = 48;
const names_count = 24;
/// These have nothing to show, as a space.
const empty_every = 7;
const bytes_max = 1_024;
/// The most that an image becomes.
const boxes_max = 5;
const scales = [_]f32{ 1, 1.25, 2 };

pub const InkSystem = struct {
    pub const name = "ink";
    pub const checks = [_][]const u8{
        "kept_equals_painted_again",
        "nobody_is_left_out",
        "what_does_not_fit_leaves_the_rest",
    };
    /// Places that do not fit wrap around, so any event is right.
    pub const Event = union(enum) {
        insert: struct { place: u32, count: u32, seed: u32 },
        remove: struct { place: u32, count: u32 },
        /// Another shape, or one word of the same one.
        change: struct { place: u32, seed: u32 },
        scale: u32,
        /// Builds a frame, in so many pieces.
        draw: struct { pieces: u32, is_abandoned: bool },
        finish: u32,
        lose_device,
        /// Its window closes, and another one opens in its place.
        open_again,
        /// The images that move show another picture.
        pass_time,
    };
    pub const Options = struct { limits: gpu.Glyphs.Limits };
    pub const Situation = enum {
        letter_kept,
        letter_moved_in_the_list,
        letter_missing,
        letter_came_later,
        letter_left_the_atlas,
        abandoned,
        device_lost,
        opened_again,
        scale_changed,
        image_moved,
        image_left_out,
        image_fits_again,
        one_word_changed,
    };

    options: Options,
    glyphs: gpu.Glyphs,
    staging: [gpu.frames_in_flight][]u8,
    is_flying: [gpu.frames_in_flight]bool = @splat(false),
    kept: runtime.KeptInk,
    shapes: [shapes_max]scene.Primitive = undefined,
    count: u32 = 0,
    scale: f32 = 1,
    time: u32 = 0,
    painted: scene.Scene,
    again: scene.Scene,
    has_missing: bool = false,
    is_other_list: bool = false,
    was_left_out: bool = false,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        return .{ .limits = .{
            .letters_side = prng.between(1, 8) * gpu.atlas_tile_side,
            .letters_max = prng.between(1, 40),
            .pictures_side = gpu.atlas_tile_side,
            .pictures_max = 1,
            .upload_bytes = prng.between(64, bytes_max),
            .uploads_max = prng.between(1, 16),
        } };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !InkSystem {
        var staging: [gpu.frames_in_flight][]u8 = undefined;
        for (&staging) |*bytes| bytes.* = try arena.alloc(u8, options.limits.upload_bytes);
        return .{
            .options = options,
            .glyphs = try .init(arena, options.limits),
            .staging = staging,
            .kept = try .init(arena, shapes_max),
            // There is always room for one shape of each, and not always for a whole image.
            .painted = try .init(arena, shapes_max + options.limits.letters_max % 4 * 6),
            .again = try .init(arena, 2 * shapes_max),
            .situations = situations,
        };
    }

    pub fn random_event(_: *const InkSystem, prng: *stdx.Prng) Event {
        const seed: u32 = @truncate(prng.next());
        const place = prng.below(shapes_max);
        return switch (prng.below(100)) {
            0...14 => .{ .insert = .{ .place = place, .count = prng.between(1, 8), .seed = seed } },
            15...24 => .{ .remove = .{ .place = place, .count = prng.between(1, 8) } },
            25...39 => .{ .change = .{ .place = place, .seed = seed } },
            40...42 => .{ .scale = prng.below(scales.len) },
            43...72 => .{ .draw = .{
                .pieces = prng.between(1, 3),
                .is_abandoned = prng.chance(15),
            } },
            73...94 => .{ .finish = prng.below(gpu.frames_in_flight) },
            95 => .lose_device,
            96 => .open_again,
            else => .pass_time,
        };
    }

    pub fn simpler(event: Event) ?Event {
        var less = event;
        switch (less) {
            inline .insert, .remove => |*some| if (some.count == 1) return null else {
                some.count -= 1;
            },
            .draw => |*some| if (some.is_abandoned) {
                some.is_abandoned = false;
            } else if (some.pieces == 1) return null else {
                some.pieces -= 1;
            },
            .change, .scale, .finish, .lose_device, .open_again, .pass_time => return null,
        }
        return less;
    }

    pub fn apply(system: *InkSystem, arena: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .insert => |some| system.add(some.place, some.count, some.seed),
            .remove => |some| system.remove_some(some.place, some.count),
            .change => |change| if (system.count > 0) {
                system.change_shape(&system.shapes[change.place % system.count], change.seed);
            },
            .scale => |index| {
                const scale = scales[index % scales.len];
                if (scale != system.scale) system.note(.scale_changed);
                system.scale = scale;
            },
            .draw => |some| try system.draw(some.pieces, some.is_abandoned),
            .finish => |index| {
                const slot = index % gpu.frames_in_flight;
                if (system.is_flying[slot]) system.glyphs.rendered(slot);
                system.is_flying[slot] = false;
            },
            .lose_device => {
                system.glyphs.forget_all();
                system.is_flying = @splat(false);
                system.note(.device_lost);
            },
            .open_again => {
                system.glyphs = try .init(arena, system.options.limits);
                system.is_flying = @splat(false);
                system.note(.opened_again);
            },
            .pass_time => system.time += 1,
        }
        return std.hash.Wyhash.hash(system.count, std.mem.sliceAsBytes(system.painted.items()));
    }

    fn note(system: *InkSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }

    fn change_shape(system: *InkSystem, shape: *scene.Primitive, seed: u32) void {
        if (seed % 2 == 0) {
            shape.* = random_shape(seed);
            return;
        }
        var prng: stdx.Prng = .init(seed);
        const amount: f32 = @floatFromInt(prng.between(1, 9));
        system.note(.one_word_changed);
        switch (prng.below(13)) {
            0...3 => |index| shape.bounds[index] = amount * 4,
            // The radius, the border or the blur, the turn, and what only a gradient has.
            4...7 => |index| shape.parameters[index - 4] = amount / 8,
            8 => shape.clip.left = amount,
            9 => shape.clip.top = amount,
            10 => shape.clip.right = 30 + amount,
            11 => shape.clip.bottom = 30 + amount,
            else => shape.border_color.green +%= 1,
        }
    }

    fn add(system: *InkSystem, place_wanted: u32, count_wanted: u32, seed: u32) void {
        const count = @min(count_wanted, shapes_max - system.count);
        const place = place_wanted % (system.count + 1);
        const after = system.shapes[place..system.count];
        @memmove(system.shapes[place + count ..][0..after.len], after);
        for (system.shapes[place..][0..count], 0..) |*shape, index| {
            shape.* = random_shape(seed +% @as(u32, @intCast(index)));
        }
        system.count += count;
        if (count > 0) system.is_other_list = true;
    }

    fn remove_some(system: *InkSystem, place_wanted: u32, count_wanted: u32) void {
        if (system.count == 0) return;
        const place = place_wanted % system.count;
        const count = @min(count_wanted, system.count - place);
        const after = system.shapes[place + count .. system.count];
        @memmove(system.shapes[place..][0..after.len], after);
        system.count -= count;
        system.is_other_list = true;
    }

    fn draw(system: *InkSystem, pieces: u32, is_abandoned: bool) !void {
        const slot = for (system.is_flying, 0..) |is_flying, index| {
            if (!is_flying) break index;
        } else return;
        system.glyphs.start_frame(@intCast(slot), system.staging[slot]);
        if (is_abandoned) {
            try system.paint(pieces);
            system.glyphs.start_again();
            system.note(.abandoned);
        }
        try system.paint(pieces);
        system.glyphs.submitted(@intCast(slot));
        system.is_flying[slot] = true;
    }

    fn paint(system: *InkSystem, pieces: u32) !void {
        const source = system.shapes[0..system.count];
        var painter: Painter = .{ .glyphs = &system.glyphs, .scale = system.scale };
        painter.time = system.time;
        system.painted.clear();
        system.kept.start(&system.glyphs, source, system.scale);
        var first: u32 = 0;
        for (0..pieces) |index| {
            const end: u32 = @intCast(source.len * (index + 1) / pieces);
            try system.kept.paint(&painter, source[first..end], first, &system.painted);
            first = end;
        }
        assert(first == source.len);
        // Before anybody else asks for the letters.
        try system.glyphs.check_drawn(system.painted.items());
        try system.compare(&painter);
    }

    /// Everything once more, without `KeptInk`. A letter that this frame did not find either has to
    /// be one that it asked for.
    fn compare(system: *InkSystem, painter: *const Painter) !void {
        system.again.clear();
        var letters_count: u32 = 0;
        var missing_count: u32 = 0;
        var left_out_count: u32 = 0;
        for (system.shapes[0..system.count], 1..) |shape, number| {
            if (shape.kind == .named_image) {
                // Each one that follows may need its place.
                const room = system.painted.primitives.len - (system.count - number);
                var boxes: [boxes_max]scene.Primitive = undefined;
                const some = boxes_of(&shape, system.time, &boxes);
                if (system.again.count + some.len > room) {
                    left_out_count += 1;
                } else try system.again.add_scaled(some, system.scale);
                continue;
            }
            if (shape.kind != .named_glyph) {
                try system.again.add_scaled(&.{shape}, system.scale);
                continue;
            }
            const letter: Letter = .of(&shape, system.scale);
            const entry = system.glyphs.find(.letter, letter.key) orelse {
                // Nobody has to ask again for what shows nothing.
                if (!letter.is_seen(&shape, system.scale)) continue;
                if (!painter.asked.isSet(shape.name)) return error.LetterLeftOut;
                missing_count += 1;
                continue;
            };
            letters_count += 1;
            if (entry.is_empty()) continue;
            try system.again.add_glyph_in(letter.at(entry, &shape), clip_of(&shape, system.scale));
        }
        const actual = std.mem.sliceAsBytes(system.painted.items());
        const expected = std.mem.sliceAsBytes(system.again.items());
        if (!std.mem.eql(u8, actual, expected)) return error.KeptSomethingElse;
        if (system.kept.left_out_count != left_out_count) return error.LeftOutCountDiffers;
        if (left_out_count > 0) system.note(.image_left_out);
        if (left_out_count == 0 and system.was_left_out) system.note(.image_fits_again);
        system.was_left_out = left_out_count > 0;
        const kept_count = letters_count -| painter.found_count;
        if (kept_count > 0) system.note(.letter_kept);
        if (kept_count > 0 and system.is_other_list) system.note(.letter_moved_in_the_list);
        if (system.glyphs.atlas_of(.letter).evicted_count > 0) system.note(.letter_left_the_atlas);
        if (system.has_missing and missing_count == 0) system.note(.letter_came_later);
        if (missing_count > 0) system.note(.letter_missing);
        if (painter.has_image and system.time > 0) system.note(.image_moved);
        system.has_missing = missing_count > 0;
        system.is_other_list = false;
    }
};

/// Plays the part of the fonts and of the images.
const Painter = struct {
    glyphs: *gpu.Glyphs,
    scale: f32,
    time: u32 = 0,
    asked: std.StaticBitSet(names_count) = .empty,
    found_count: u32 = 0,
    has_image: bool = false,

    pub fn glyph(painter: *Painter, shape: scene.Primitive) runtime.FoundLetter {
        painter.asked.set(shape.name);
        const letter: Letter = .of(&shape, painter.scale);
        const pixels: [64]u8 = @splat(@truncate(shape.name));
        const entry = painter.glyphs.find(.letter, letter.key) orelse
            painter.glyphs.add(.letter, letter.key, .{
                .width = letter.side,
                .height = letter.side,
                .pixels = &pixels,
                .stride = letter.side,
            }) catch return .missing;
        painter.found_count += 1;
        if (entry.is_empty()) return .nothing;
        return .{ .letter = .{
            .glyph = letter.at(entry, &shape),
            .use = painter.glyphs.use_of(.letter, letter.key),
        } };
    }

    pub fn known_letter(
        painter: *Painter,
        shape: *const scene.Primitive,
        clip: scene.Clip,
        to: runtime.KnownLetter.Places,
    ) runtime.KnownLetter {
        const letter: Letter = .of(shape, painter.scale);
        const entry, const use = painter.glyphs.find_to_keep(.letter, letter.key) orelse
            return .unknown;
        painter.asked.set(shape.name);
        painter.found_count += 1;
        if (entry.is_empty()) return .nothing;
        return to.write(letter.at(entry, shape), clip, use);
    }

    pub fn image(
        painter: *Painter,
        shape: scene.Primitive,
        target: *scene.Scene,
    ) error{SceneFull}!void {
        painter.has_image = true;
        var boxes: [boxes_max]scene.Primitive = undefined;
        // One by one, so that some of them are there when the next one does not fit.
        for (boxes_of(&shape, painter.time, &boxes)) |box| {
            try target.add_scaled(&.{box}, painter.scale);
        }
    }

    pub fn drawing(_: *Painter, _: scene.Primitive, _: *scene.Scene) error{SceneFull}!void {
        unreachable;
    }

    /// `glyph` never says that one is large.
    pub fn large_glyph(_: *Painter, _: scene.Primitive, _: *scene.Scene) error{SceneFull}!void {
        unreachable;
    }
};

const Letter = struct {
    key: u128,
    side: u32,

    fn of(shape: *const scene.Primitive, scale: f32) Letter {
        const size: u32 = @intFromFloat(@round(scale * 4));
        const is_empty = shape.name % empty_every == 0;
        return .{
            .key = @as(u128, shape.name) << 32 | size,
            .side = if (is_empty) 0 else @min(size, 8),
        };
    }

    fn is_seen(letter: Letter, shape: *const scene.Primitive, scale: f32) bool {
        const side: u16 = @intCast(letter.side);
        const anywhere: gpu.Glyph = .{
            .x = 0,
            .y = 0,
            .width = side,
            .height = side,
            .offset = .{ 0, 0 },
        };
        if (anywhere.is_empty()) return false;
        const box: scene.Clip = .from(letter.at(anywhere, shape).bounds);
        return !box.intersect(clip_of(shape, scale)).is_empty();
    }

    fn at(letter: Letter, entry: gpu.Glyph, shape: *const scene.Primitive) scene.Glyph {
        const scale: f32 = @floatFromInt(@as(u32, @truncate(letter.key)));
        return .{
            .bounds = .{
                .x = @round(shape.bounds[0] * scale / 4),
                .y = @round(shape.bounds[1] * scale / 4),
                .width = @floatFromInt(entry.width),
                .height = @floatFromInt(entry.height),
            },
            .source = entry.source(),
            .color = shape.color,
        };
    }
};

fn clip_of(shape: *const scene.Primitive, scale: f32) scene.Clip {
    return .{
        .left = @round(shape.clip.left * scale),
        .top = @round(shape.clip.top * scale),
        .right = @round(shape.clip.right * scale),
        .bottom = @round(shape.clip.bottom * scale),
    };
}

/// An image, in one or more boxes whose color says which of its pictures it shows.
fn boxes_of(
    shape: *const scene.Primitive,
    time: u32,
    boxes: *[boxes_max]scene.Primitive,
) []const scene.Primitive {
    const some = boxes[0 .. 1 + shape.name % boxes_max];
    for (some, 0..) |*box, index| {
        box.* = shape.*;
        box.kind = .rectangle;
        box.name = 0;
        box.color.red = @truncate(time);
        box.color.blue = @intCast(index);
    }
    return some;
}

/// The same few letters again and again, some of them out of their clip.
fn random_shape(seed: u32) scene.Primitive {
    var prng: stdx.Prng = .init(seed);
    const x: f32 = @floatFromInt(prng.below(40));
    const y: f32 = @floatFromInt(prng.below(4) * 10);
    const side: f32 = @floatFromInt(prng.between(30, 60));
    const kind: scene.Kind = switch (prng.below(10)) {
        0...6 => .named_glyph,
        7 => .named_image,
        else => .rectangle,
    };
    return .{
        .bounds = .{ x, y, 4, 4 },
        .clip = .{ .left = 0, .top = 0, .right = side, .bottom = side },
        .parameters = @splat(0),
        .color = .{ .red = @truncate(prng.next()), .green = 0, .blue = 0, .alpha = 255 },
        .border_color = .transparent,
        .kind = kind,
        .name = if (kind == .rectangle) 0 else prng.below(names_count),
    };
}
