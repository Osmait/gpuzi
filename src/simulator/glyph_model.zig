//! Plays the part of the app, the textures and the GPU for `gpu.Glyphs`. It decides by itself which
//! glyphs have to be there, and shares no code with what it checks. From the atlas it only takes
//! the size of a tile, to know what "there is no room" means.
//!
//! The textures remember which glyph each texel belongs to. An upload changes them at once, which
//! is the earliest that a GPU could do it, and the frames in flight still have to find their
//! glyphs.

const std = @import("std");
const stdx = @import("stdx");
const gpu = @import("gpu");

const Situation = @import("gpu_system.zig").GpuSystem.Situation;

const tile_side = gpu.atlas_tile_side;
const keys_count = 40;
const side_max = 48;
const tiles_max = side_max / tile_side;
const bytes_max = 2_048;
const Set = std.StaticBitSet(keys_count);
/// In whole tiles, row after row.
const Grid = [tiles_max][tiles_max]bool;

/// What an app shows in one frame.
pub const Text = struct {
    seed: u32 = 0,
    count: u32 = 0,
    /// What happens before the frame that counts.
    before: enum { nothing, repeats, abandons } = .nothing,
    /// Built before there is memory of the device, as the first frame of a window (ADR 0083).
    is_early: bool = false,

    const count_max = 14;

    pub fn random(prng: *stdx.Prng) Text {
        var text: Text = .{
            // Few different ones, so that some come back.
            .seed = prng.below(64),
            .count = prng.below(count_max + 1),
            .before = switch (prng.below(10)) {
                0 => .repeats,
                1 => .abandons,
                else => .nothing,
            },
        };
        // From a copy, so that the texts of older seeds stay the same.
        var copy = prng.*;
        var extra: stdx.Prng = .init(copy.next() ^ 0x9e37_79b9_7f4a_7c15);
        text.is_early = extra.below(8) == 0;
        return text;
    }

    pub fn simpler(text: Text) ?Text {
        var other = text;
        if (text.before != .nothing) {
            other.before = .nothing;
        } else if (text.is_early) {
            other.is_early = false;
        } else if (text.count > 0) {
            other.count -= 1;
        } else return null;
        return other;
    }
};

const Known = struct {
    place: gpu.Glyph,
    /// The last attempt that asked for it.
    used: u64,
};

/// Of a texture, in texels.
const Height = struct {
    first: u32,
    now: u32,
    /// The GPU had no memory for a taller one.
    is_last: bool = false,

    /// From what the limits are, so that older seeds go on giving the same limits.
    fn of(limits: gpu.Glyphs.Limits, kind: gpu.GlyphKind) Height {
        const tiles = limits.side(kind) / tile_side;
        const rows = 1 + (limits.letters_max + limits.uploads_max) % tiles;
        return .{ .first = rows * tile_side, .now = rows * tile_side };
    }
};

const Flying = struct {
    number: u64,
    drawn: Set,
    /// Of the pixels that the GPU may still be reading.
    staging_digest: u64,
};

pub const GlyphModel = struct {
    glyphs: gpu.Glyphs,
    limits: gpu.Glyphs.Limits,
    heights: std.EnumArray(gpu.GlyphKind, Height),
    staging: [gpu.frames_in_flight][]u8,
    early_staging: []u8,
    /// Which glyph each texel belongs to, plus one.
    textures: std.EnumArray(gpu.GlyphKind, [side_max][side_max]u8) =
        .initFill(@splat(@splat(0))),
    known: [keys_count]?Known = @splat(null),
    flying: [gpu.frames_in_flight]?Flying = @splat(null),
    /// Counts attempts, also the ones that nobody will see.
    number: u64 = 0,
    asked: Set = .empty,
    /// Added in this attempt, and not yet on their way to the GPU.
    unsent: Set = .empty,
    left_out: Set = .empty,
    bytes_used: u32 = 0,
    /// What this attempt may bring, and what the next ones should.
    bytes_lent: u32 = 0,
    bytes_wanted: u32,
    bytes_most: u32,
    lacks_letter_bytes: bool = false,
    was_short: bool = false,
    out_of_bytes: bool = false,
    wants_more: bool = false,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_limits(prng: *stdx.Prng) gpu.Glyphs.Limits {
        const bytes = prng.between(64, bytes_max);
        return .{
            .letters_side = prng.between(2, tiles_max) * tile_side,
            .letters_max = prng.between(1, 16),
            .pictures_side = prng.between(1, tiles_max) * tile_side,
            .pictures_max = prng.between(1, 8),
            .upload_bytes = bytes,
            // Also less than at first, which is as without it.
            .upload_bytes_max = prng.between(1, 4 * bytes),
            .uploads_max = prng.between(1, 12),
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        limits: gpu.Glyphs.Limits,
        situations: *std.EnumArray(Situation, u64),
    ) !GlyphModel {
        var staging: [gpu.frames_in_flight][]u8 = undefined;
        const most = @max(limits.upload_bytes, limits.upload_bytes_max);
        for (&staging) |*bytes| bytes.* = try arena.alloc(u8, most);
        var glyphs: gpu.Glyphs = try .init(arena, limits);
        const heights: std.EnumArray(gpu.GlyphKind, Height) = .init(.{
            .letter = .of(limits, .letter),
            .picture = .of(limits, .picture),
        });
        for (std.enums.values(gpu.GlyphKind)) |kind| {
            glyphs.atlas_of(kind).start_small(heights.get(kind).first);
        }
        return .{
            .glyphs = glyphs,
            .limits = limits,
            .heights = heights,
            .bytes_wanted = limits.upload_bytes,
            .bytes_most = most,
            .staging = staging,
            .early_staging = try arena.alloc(u8, limits.upload_bytes),
            .situations = situations,
        };
    }

    /// Builds a frame and gives it to the GPU. Returns false if the app gave it up half way.
    pub fn draw(model: *GlyphModel, text: Text, slot: u32) !bool {
        try model.grow();
        if (model.glyphs.staging_wanted != model.bytes_wanted) return error.WrongBytesWanted;
        const lent = model.staging[slot][0..model.bytes_wanted];
        const staging = if (text.is_early) model.early_staging else lent;
        model.bytes_lent = @intCast(staging.len);
        model.glyphs.start_frame(slot, staging);
        try model.start_attempt();
        if (text.before != .nothing) {
            try model.ask_for(.{ .seed = text.seed + 1, .count = Text.count_max });
            if (text.before == .abandons) {
                model.note(.attempt_abandoned);
                return false;
            }
            model.note(.attempt_repeated);
            model.glyphs.start_again();
            try model.start_attempt();
        }
        try model.ask_for(text);
        try model.check_wish();
        if (text.is_early) {
            model.note(.staging_moved);
            model.glyphs.move_staging(lent);
            // Nobody may look there from now on.
            @memset(model.early_staging, 0xaa);
        }
        try model.submit(slot);
        return true;
    }

    /// What the owner of the textures does before each frame.
    fn grow(model: *GlyphModel) !void {
        for (std.enums.values(gpu.GlyphKind)) |kind| {
            const height = model.heights.getPtr(kind);
            const wanted = model.glyphs.wanted_height(kind) orelse continue;
            if (height.is_last) return error.WantsWhatThereIsNot;
            if (wanted <= height.now or wanted > model.limits.side(kind)) return error.WrongHeight;
            if ((model.number + wanted) % 5 == 0) {
                model.glyphs.cannot_grow(kind);
                height.is_last = true;
                model.note(.texture_not_grown);
                continue;
            }
            model.glyphs.grown(kind);
            height.now = wanted;
            model.note(.texture_grown);
        }
        // Nothing leaves for it, and nothing moves.
        try model.check_presence();
    }

    /// The GPU finished the frame of this slot.
    pub fn finish(model: *GlyphModel, slot: u32) !void {
        const frame = model.flying[slot] orelse return error.FinishedNothing;
        if (digest_of(model.staging[slot]) != frame.staging_digest) {
            return error.UploadOverwritten;
        }
        try model.check_textures(frame);
        model.flying[slot] = null;
        model.glyphs.rendered(slot);
    }

    /// The device is gone, and with it every frame and every texture.
    pub fn forget(model: *GlyphModel) !void {
        model.glyphs.forget_all();
        for (&model.heights.values) |*height| height.* = .{
            .first = height.first,
            .now = height.first,
        };
        model.textures = .initFill(@splat(@splat(0)));
        for (&model.known) |*known| {
            if (known.* != null) model.note(.glyphs_lost);
            known.* = null;
        }
        model.flying = @splat(null);
        model.unsent = .empty;
        try model.check_presence();
    }

    fn note(model: *GlyphModel, situation: Situation) void {
        model.situations.getPtr(situation).* += 1;
    }

    /// What the last attempt added never got its pixels, unless it was submitted.
    fn start_attempt(model: *GlyphModel) !void {
        var lost = model.unsent.iterator(.{});
        while (lost.next()) |key| model.known[key] = null;
        model.unsent = .empty;
        model.asked = .empty;
        model.left_out = .empty;
        model.bytes_used = 0;
        model.out_of_bytes = false;
        model.lacks_letter_bytes = false;
        model.number += 1;
        try model.check_presence();
    }

    fn check_presence(model: *GlyphModel) !void {
        for (model.known, 0..) |known, key| {
            const is_there = model.glyphs.atlas_of(kind_of(key)).contains(name_of(key));
            if (is_there and known == null) return error.GlyphShouldBeGone;
            if (!is_there and known != null) return error.GlyphForgotten;
        }
    }

    fn ask_for(model: *GlyphModel, text: Text) !void {
        var prng: stdx.Prng = .init(text.seed);
        for (0..text.count) |_| try model.ask(prng.below(keys_count));
    }

    fn ask(model: *GlyphModel, key: u32) !void {
        if (model.glyphs.find(kind_of(key), name_of(key))) |place| {
            const known = &(model.known[key] orelse return error.GlyphFromNowhere);
            if (!std.meta.eql(place, known.place)) return error.GlyphMoved;
            if (known.used != model.number) model.note(.glyph_found_again);
            known.used = model.number;
            model.asked.set(key);
            return;
        }
        if (model.known[key] != null) return error.GlyphForgotten;
        const shape = shape_of(key);
        var pixels: [64 * 64 * 4]u8 = undefined;
        const row_bytes = shape.width * kind_of(key).bytes_per_texel();
        // A gap after each row, as the libraries for fonts leave it.
        const stride = row_bytes + key % 3;
        for (0..shape.height) |row| for (0..row_bytes) |column| {
            pixels[row * stride + column] = pixel_of(key, row * row_bytes + column);
        };
        const added = model.glyphs.add(kind_of(key), name_of(key), .{
            .width = shape.width,
            .height = shape.height,
            .offset = shape.offset,
            .pixels = &pixels,
            .stride = stride,
        });
        const size = row_bytes * shape.height;
        if (added) |place| {
            try model.accept(key, shape, size, place);
        } else |failure| {
            model.left_out.set(key);
            switch (failure) {
                error.UploadsFull => try model.check_no_uploads(key, shape, size),
                error.AtlasFull => try model.check_no_room(key, shape, size),
            }
        }
    }

    fn accept(
        model: *GlyphModel,
        key: u32,
        shape: Shape,
        size: u32,
        place: gpu.Glyph,
    ) !void {
        try model.check_thrown(key, shape);
        if (place.width != shape.width or place.height != shape.height) return error.WrongShape;
        if (!std.meta.eql(place.offset, shape.offset)) return error.WrongShape;
        const side = model.limits.side(kind_of(key));
        if (place.x + place.width > side) return error.GlyphOutside;
        const height = model.heights.get(kind_of(key)).now;
        if (place.y + place.height > height) return error.GlyphOutside;
        for (model.known, 0..) |other, index| {
            if (kind_of(index) != kind_of(key)) continue;
            if (overlap(place, (other orelse continue).place)) return error.GlyphsOverlap;
        }
        model.known[key] = .{ .place = place, .used = model.number };
        model.asked.set(key);
        model.left_out.unset(key);
        if (size == 0) return model.note(.glyph_empty);
        if (size > model.bytes_lent - model.bytes_used) return error.TooManyBytes;
        // Each one starts at a multiple of four.
        model.bytes_used = @min(
            model.bytes_lent,
            (model.bytes_used + size + 3) / 4 * 4,
        );
        model.unsent.set(key);
        if (model.unsent.count() > model.limits.uploads_max) return error.TooManyUploads;
    }

    /// Nothing may leave an atlas without need, nor while some frame uses it, nor before something
    /// that was used longer ago.
    fn check_thrown(model: *GlyphModel, key: u32, shape: Shape) !void {
        const kind = kind_of(key);
        const before = model.grid_of(kind);
        const count_before = model.count_of(kind);
        var newest_thrown: u64 = 0;
        for (&model.known, 0..) |*known, index| {
            const glyph = known.* orelse continue;
            if (model.glyphs.atlas_of(kind_of(index)).contains(name_of(index))) continue;
            if (kind_of(index) != kind) return error.WrongAtlasTouched;
            if (model.is_in_use(index)) return error.GlyphThrownWhileInUse;
            newest_thrown = @max(newest_thrown, glyph.used);
            known.* = null;
            model.note(.glyph_thrown_away);
        }
        if (newest_thrown == 0) return;
        const had_slot = count_before < model.max_of(kind);
        if (had_slot and model.fits_in(kind, &before, shape)) {
            return error.GlyphThrownForNothing;
        }
        for (model.known, 0..) |known, index| {
            const glyph = known orelse continue;
            if (kind_of(index) != kind or model.may_be_needed(glyph)) continue;
            if (glyph.used < newest_thrown) return error.OlderGlyphKept;
        }
    }

    fn is_in_use(model: *const GlyphModel, key: usize) bool {
        if (model.asked.isSet(key)) return true;
        for (model.flying) |frame| {
            if ((frame orelse continue).drawn.isSet(key)) return true;
        }
        return false;
    }

    /// Not older than some frame that is not finished. A glyph of an abandoned attempt waits for
    /// the frames before it, although none of them uses it.
    fn may_be_needed(model: *const GlyphModel, glyph: Known) bool {
        var oldest = model.number;
        for (model.flying) |frame| oldest = @min(oldest, (frame orelse continue).number);
        return glyph.used >= oldest;
    }

    fn fits_in(
        model: *const GlyphModel,
        kind: gpu.GlyphKind,
        grid: *const Grid,
        shape: Shape,
    ) bool {
        return fits(grid, shape, model.limits.side(kind), model.heights.get(kind).now);
    }

    /// What leaves for something that still finds no place was not wanted by any frame.
    fn check_no_uploads(model: *GlyphModel, key: u32, shape: Shape, size: u32) !void {
        const kind = kind_of(key);
        try model.check_thrown(key, shape);
        try model.check_presence();
        const has_bytes = size <= model.bytes_lent - model.bytes_used;
        if (!has_bytes and kind == .letter) model.lacks_letter_bytes = true;
        if (has_bytes and model.unsent.count() < model.limits.uploads_max) {
            // It waits for a texture that is taller, which the next frame has.
            if (model.glyphs.wanted_height(kind) == null) return error.UploadRefusedWithRoom;
            const has_slot = model.count_of(kind) < model.max_of(kind);
            const grid = model.grid_of(kind);
            if (has_slot and model.fits_in(kind, &grid, shape)) return error.RefusedWithRoom;
            model.note(.waits_for_height);
        }
        model.out_of_bytes = true;
        model.note(.uploads_full);
    }

    fn check_no_room(model: *GlyphModel, key: u32, shape: Shape, size: u32) !void {
        const kind = kind_of(key);
        const height = model.heights.get(kind);
        const side = model.limits.side(kind);
        const height_most = if (height.is_last) height.now else side;
        const is_too_large = shape.width > side or shape.height > height_most;
        if (is_too_large or size > model.limits.upload_bytes) {
            // It can never be shown, so nobody has to leave and nobody has to try again.
            model.left_out.unset(key);
            model.note(.glyph_too_large);
            return model.check_presence();
        }
        try model.check_thrown(key, shape);
        const has_slot = model.count_of(kind) < model.max_of(kind);
        const grid = model.grid_of(kind);
        if (has_slot and model.fits_in(kind, &grid, shape)) return error.RefusedWithRoom;
        // A taller one has room for it.
        if (has_slot and height.now < height_most) return error.RefusedInsteadOfGrowing;
        var held_count: u32 = 0;
        for (model.known, 0..) |known, index| {
            if (kind_of(index) != kind) continue;
            if (!model.may_be_needed(known orelse continue)) return error.RefusedTooSoon;
            held_count += @intFromBool(!model.asked.isSet(index));
        }
        model.note(.atlas_full);
        if (held_count > 0) model.note(.held_by_late_frame);
    }

    /// Asking for another frame without reason would draw forever. Not asking would leave a hole.
    fn check_wish(model: *GlyphModel) !void {
        model.wants_more = model.glyphs.wants_another_frame();
        if (model.wants_more) {
            model.note(.asked_for_another_frame);
            if (model.left_out.count() == 0 and !model.out_of_bytes) return error.WantsForNothing;
            return;
        }
        if (model.out_of_bytes) return error.HoleForgotten;
        var left_out = model.left_out.iterator(.{});
        while (left_out.next()) |key| {
            for (model.known, 0..) |known, index| {
                if (known == null or kind_of(index) != kind_of(key)) continue;
                if (!model.asked.isSet(index)) return error.HoleForgotten;
            }
        }
    }

    fn submit(model: *GlyphModel, slot: u32) !void {
        const staging = model.staging[slot];
        for (model.glyphs.uploads()) |upload| {
            const key = for (model.known, 0..) |known, index| {
                if (!model.unsent.isSet(index) or kind_of(index) != upload.kind) continue;
                if (std.meta.eql(known.?.place, upload.entry)) break index;
            } else return error.UploadOfNobody;
            model.unsent.unset(key);
            const place = upload.entry;
            const size = place.width * place.height * upload.kind.bytes_per_texel();
            for (staging[upload.start..][0..size], 0..) |byte, index| {
                if (byte != pixel_of(key, index)) return error.WrongPixels;
            }
            const texture = model.textures.getPtr(upload.kind);
            for (texture[place.y..][0..place.height]) |*row| {
                @memset(row[place.x..][0..place.width], @intCast(key + 1));
            }
        }
        if (model.unsent.count() > 0) return error.GlyphWithoutPixels;
        for (model.flying) |other| {
            if ((other orelse continue).drawn.intersectWith(model.asked).count() > 0) {
                model.note(.shared_by_two_frames);
            }
        }
        if (model.flying[slot] != null) return error.SlotInUse;
        model.flying[slot] = .{
            .number = model.number,
            .drawn = model.asked,
            .staging_digest = digest_of(staging),
        };
        model.glyphs.submitted(slot);
        // Once is only much at once. The second time in a row it is something that goes on.
        if (model.lacks_letter_bytes and model.was_short) {
            const wanted = @min(2 * model.bytes_wanted, model.bytes_most);
            if (wanted > model.bytes_wanted) model.note(.staging_grown);
            model.bytes_wanted = wanted;
        }
        model.was_short = model.lacks_letter_bytes;
        for (model.flying) |frame| try model.check_textures(frame orelse continue);
    }

    /// Every glyph of the frame is still where the frame looks for it.
    fn check_textures(model: *const GlyphModel, frame: Flying) !void {
        var drawn = frame.drawn.iterator(.{});
        while (drawn.next()) |key| {
            const place = (model.known[key] orelse return error.GlyphThrownWhileInUse).place;
            const texture = model.textures.getPtrConst(kind_of(key));
            if (place.width == 0) continue;
            for (texture[place.y..][0..place.height]) |*row| {
                for (row[place.x..][0..place.width]) |owner| {
                    if (owner != key + 1) return error.GlyphOverwritten;
                }
            }
        }
    }

    fn count_of(model: *const GlyphModel, kind: gpu.GlyphKind) u32 {
        var count: u32 = 0;
        for (model.known, 0..) |known, key| {
            count += @intFromBool(known != null and kind_of(key) == kind);
        }
        return count;
    }

    fn max_of(model: *const GlyphModel, kind: gpu.GlyphKind) u32 {
        return switch (kind) {
            .letter => model.limits.letters_max,
            .picture => model.limits.pictures_max,
        };
    }

    fn grid_of(model: *const GlyphModel, kind: gpu.GlyphKind) Grid {
        var grid: Grid = @splat(@splat(false));
        for (model.known, 0..) |known, key| {
            const place = (known orelse continue).place;
            if (kind_of(key) != kind or place.width == 0 or place.height == 0) continue;
            for (place.y / tile_side..(place.y + place.height - 1) / tile_side + 1) |row| {
                for (place.x / tile_side..(place.x + place.width - 1) / tile_side + 1) |column| {
                    grid[row][column] = true;
                }
            }
        }
        return grid;
    }
};

const Shape = struct { width: u32, height: u32, offset: [2]i16 };

fn kind_of(key: usize) gpu.GlyphKind {
    return if (key % 4 == 3) .picture else .letter;
}

/// Both halves count, and some names differ only in one of them.
fn name_of(key: usize) u128 {
    return @as(u128, key / 8) << 64 | key % 8;
}

/// The same glyph always looks the same.
fn shape_of(key: u32) Shape {
    const mixed = key *% 2_654_435_761 >> 8;
    const offset: [2]i16 = .{ @intCast(key), -@as(i16, @intCast(key)) };
    const width = 1 + mixed % 16;
    const height = 1 + mixed / 16 % 16;
    return switch (key % 10) {
        0 => .{ .width = 0, .height = key % 3, .offset = offset },
        1 => .{ .width = width + 16, .height = height + 16, .offset = offset },
        2 => .{ .width = 1 + mixed % 60, .height = height, .offset = offset },
        else => .{ .width = width, .height = height, .offset = offset },
    };
}

fn pixel_of(key: usize, index: usize) u8 {
    return @truncate(key * 37 + index * 11 + 1);
}

fn digest_of(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

fn overlap(one: gpu.Glyph, other: gpu.Glyph) bool {
    return one.x < other.x + other.width and other.x < one.x + one.width and
        one.y < other.y + other.height and other.y < one.y + one.height;
}

/// Tries every place.
fn fits(grid: *const Grid, shape: Shape, side: u32, height: u32) bool {
    if (shape.width == 0 or shape.height == 0) return true;
    const columns = (shape.width + tile_side - 1) / tile_side;
    const rows = (shape.height + tile_side - 1) / tile_side;
    const tiles = side / tile_side;
    const height_tiles = height / tile_side;
    if (columns > tiles or rows > height_tiles) return false;
    for (0..height_tiles - rows + 1) |top| {
        for (0..tiles - columns + 1) |left| {
            const is_free = for (grid[top..][0..rows]) |*row| {
                if (std.mem.indexOfScalar(bool, row[left..][0..columns], true) != null) break false;
            } else true;
            if (is_free) return true;
        }
    }
    return false;
}
