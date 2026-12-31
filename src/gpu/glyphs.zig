//! The glyphs that a target can draw: an atlas of letters, one of pictures, and the pixels that
//! travel to the GPU with the next frame. The app looks up and adds glyphs between `start` and
//! `finish` of its target. Everything else here is for the targets.
//!
//! Nothing here knows about Vulkan. A target reads `uploads` and copies.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Atlas = @import("atlas.zig").Atlas;
const AtlasUse = @import("atlas.zig").Use;
const Entry = @import("atlas.zig").Entry;
const frames_in_flight = @import("frame_schedule.zig").frames_in_flight;
const atlas_entries_max = @import("atlas.zig").entries_max;
const atlas_side_max = @import("atlas.zig").side_max;
const tile_side = @import("atlas.zig").tile_side;
const Cut = scene.cuts.Cut;
const Room = scene.cuts.Room;
const Videos = @import("videos.zig").Videos;
const VideoSet = @import("videos.zig").VideoSet;
const shown_in = @import("videos.zig").shown_in;
const assert = stdx.assert;

pub const Kind = enum(u1) {
    /// One byte per texel: how much of it the ink covers.
    letter,
    /// Red, green, blue and alpha, with the colors already multiplied by alpha.
    picture,

    pub fn bytes_per_texel(kind: Kind) u32 {
        return switch (kind) {
            .letter => 1,
            .picture => 4,
        };
    }
};

/// The drawing of a glyph, made by whoever knows the font.
pub const Bitmap = struct {
    width: u32,
    height: u32,
    /// Returned with the glyph each time.
    offset: [2]i16 = .{ 0, 0 },
    /// Row after row, from top to bottom.
    pixels: []const u8,
    /// From the start of a row to the start of the next one, in bytes.
    stride: u32,
};

/// Pixels that have to reach the atlas before the frame is drawn. No two of a frame overlap.
pub const Upload = struct {
    key: u128,
    /// Where they are in the memory of the frame.
    start: u32,
    entry: Entry,
    kind: Kind,
    /// When it is not zero, what is there are so many `scene.cuts.Cut`, of which the graphics card
    /// makes the pixels.
    cuts_count: u32 = 0,
};

/// Vulkan wants a copy to start at a multiple of the size of a texel.
const alignment = 4;

/// Wide enough for a large letter with stripes, in tiles of the atlas.
const refused_columns = 32;
/// Some 2,000 letters of a usual size, or four pictures of 512 pixels.
const height_first = 512;
const nobody_refused = std.math.maxInt(u16);
/// Of frames in a row without room for all that is new. A second, on most screens.
const short_max = 60;

/// How many `Glyphs` this program ever made, in any thread.
var made_count: std.atomic.Value(u64) = .init(0);

/// A glyph of an earlier frame, with the place that it had.
pub const Use = packed struct(u64) { place: AtlasUse, kind: Kind };

/// What each number of `Glyphs.Limits` takes.
pub const limit_rules = .{
    .letters_side = side_rule,
    .letters_max = entries_rule,
    .pictures_side = side_rule,
    .pictures_max = entries_rule,
    .upload_bytes = stdx.LimitRule{},
    .upload_bytes_max = stdx.LimitRule{},
    .uploads_max = stdx.LimitRule{},
};
const side_rule: stdx.LimitRule = .{
    .least = tile_side,
    .most = atlas_side_max,
    .step = tile_side,
};
const entries_rule: stdx.LimitRule = .{ .most = atlas_entries_max };

/// How tall the texture of a target is at first, in texels. Before each frame it looks at
/// `wanted_height`.
pub fn first_height(limits: *const Glyphs.Limits, kind: Kind) u32 {
    return @min(limits.side(kind), height_first);
}

pub const Glyphs = struct {
    atlases: std.EnumArray(Kind, Atlas),
    upload_list: []Upload,
    upload_count: u32 = 0,
    /// Lent by the target for the frame being built. The GPU reads it, so nobody reads it here.
    staging: []u8 = &.{},
    staging_used: u32 = 0,
    /// How much the next frames should be lent.
    staging_wanted: u32,
    /// How many frames in a row had no bytes left for a letter or a shape.
    short_count: u32 = 0,
    lacks_letter_bytes: bool = false,
    /// Set by the target before each frame: it takes `add_cuts` too.
    takes_cuts: bool = false,
    /// Set by who would like to give some. A target that can takes them some frames later.
    wants_cuts: bool = false,
    /// How much of it images took.
    images_used: u32 = 0,
    /// What the last piece took of it, until it is added.
    share_last: u32 = 0,
    limits: Limits,
    /// The letters that are asked for have three columns for each pixel. Set by the target, which
    /// changes it between two frames when its window becomes clear or solid. The ones that are here
    /// stay as they are, so who asks for one says which of both it wants.
    is_striped: bool = false,
    /// No other one of this program has it, not even one that takes its place in memory later. A
    /// `Use` is only good for the one that gave it.
    id: u64,
    /// The one being built, or the last one that was.
    frame: u64 = 0,
    is_building: bool = false,
    /// The frame that the GPU reads from each slot.
    slots: [frames_in_flight]?u64 = @splat(null),
    /// Something was left out of this frame, and the reason may be gone in the next one.
    lacks_staging: bool = false,
    /// Something in this frame takes the place of what is on its way.
    has_stand_in: bool = false,
    lacks_room: std.EnumArray(Kind, bool) = .initFill(false),
    /// The size of the last picture that had no room in this frame.
    refused: ?[2]u32 = null,
    /// The size of a picture that no frame may bring, which was left out of this one.
    too_large: ?[2]u32 = null,
    /// How tall the lowest letter was that had no room in this frame, for each width, both in
    /// tiles. The last one is for all that are wider.
    refused_letters: [refused_columns]u16 = @splat(nobody_refused),
    /// How many times everything was lost.
    loss_count: u32 = 0,
    /// Set by whoever paints one of them in this frame. They go to the graphics card with the
    /// glyphs, and there is room for each one apart from what a frame may bring.
    videos: ?*const Videos = null,
    /// The ones that this frame names, or the last one that was built.
    videos_named: VideoSet = .empty,

    /// What a frame shows, from back to front, and the new glyphs that it needs for that.
    pub const Content = struct {
        background: scene.Color,
        primitives: []const scene.Primitive,
        uploads: []const Upload,
        videos: ?*const Videos = null,
        /// The ones that this frame names, and the popups that are drawn after it.
        videos_named: VideoSet = .empty,
    };

    /// The defaults are the ones of docs/budgets/phase-3.md.
    pub const Limits = struct {
        /// Of the square where the letters are kept, in pixels: a multiple of 8, up to 4,096.
        letters_side: u32 = 2_048,
        /// From 1 to 65,534.
        letters_max: u32 = 16_384,
        /// The same two for images, drawings and letters of many colors.
        pictures_side: u32 = 1_024,
        pictures_max: u32 = 2_048,
        /// Pixels that one frame may bring, in bytes. The others come with the next one.
        upload_bytes: u32 = 256 * 1_024,
        /// Until where it grows when that happens in one frame after another, as with drawings that
        /// are new each time: the next one would never bring what is missing.
        upload_bytes_max: u32 = 4 * 1_024 * 1_024,
        uploads_max: u32 = 4_096,

        /// For a target that draws no text.
        pub const smallest: Limits = .{
            .letters_side = 8,
            .letters_max = 1,
            .pictures_side = 8,
            .pictures_max = 1,
            .upload_bytes = alignment,
            .upload_bytes_max = alignment,
            .uploads_max = 1,
        };

        pub fn side(limits: Limits, kind: Kind) u32 {
            return switch (kind) {
                .letter => limits.letters_side,
                .picture => limits.pictures_side,
            };
        }
    };

    pub fn init(allocator: std.mem.Allocator, limits: Limits) std.mem.Allocator.Error!Glyphs {
        assert(limits.upload_bytes > 0);
        assert(limits.uploads_max > 0);
        var letters: Atlas = try .init(allocator, .{
            .side = limits.letters_side,
            .entries_max = limits.letters_max,
        });
        errdefer letters.deinit(allocator);
        var pictures: Atlas = try .init(allocator, .{
            .side = limits.pictures_side,
            .entries_max = limits.pictures_max,
        });
        errdefer pictures.deinit(allocator);
        // Here and not in each target: one that forgot it would write below its texture.
        letters.start_small(first_height(&limits, .letter));
        pictures.start_small(first_height(&limits, .picture));
        return .{
            .atlases = .init(.{ .letter = letters, .picture = pictures }),
            .upload_list = try stdx.reserve(allocator, Upload, limits.uploads_max),
            .limits = limits,
            .staging_wanted = limits.upload_bytes,
            .id = made_count.fetchAdd(1, .monotonic) + 1,
        };
    }

    /// How tall a texture has to be before the next frame. `grown` or `cannot_grow` follows.
    pub fn wanted_height(glyphs: *const Glyphs, kind: Kind) ?u32 {
        return glyphs.atlases.getPtrConst(kind).wanted_height();
    }

    pub fn height_now(glyphs: *const Glyphs, kind: Kind) u32 {
        return glyphs.atlases.getPtrConst(kind).height_now();
    }

    /// It is so tall now, and has what it had.
    pub fn grown(glyphs: *Glyphs, kind: Kind) void {
        glyphs.atlas_of(kind).grown();
    }

    /// There was no memory for it. From now on it lets go of more, as with a lower limit.
    pub fn cannot_grow(glyphs: *Glyphs, kind: Kind) void {
        glyphs.atlas_of(kind).cannot_grow();
    }

    pub fn deinit(glyphs: *Glyphs, allocator: std.mem.Allocator) void {
        stdx.release(allocator, glyphs.upload_list);
        for (&glyphs.atlases.values) |*atlas| atlas.deinit(allocator);
        glyphs.* = undefined;
    }

    /// Where the glyph is, good for the frame being built and for no other. Null means that it has
    /// to be drawn and added, because it is new, had to leave, or was lost with the device.
    pub fn find(glyphs: *Glyphs, kind: Kind, key: u128) ?Entry {
        assert(glyphs.is_building);
        return glyphs.atlas_of(kind).find(key, glyphs.frame);
    }

    /// Whether it is there, without using it, so that several threads may look at once.
    pub fn has(glyphs: *const Glyphs, kind: Kind, key: u128) bool {
        return glyphs.atlases.getPtrConst(kind).contains(key);
    }

    /// As `find`, and what `use_again` wants in the next frames. It is looked for only once.
    pub fn find_to_keep(glyphs: *Glyphs, kind: Kind, key: u128) ?struct { Entry, Use } {
        assert(glyphs.is_building);
        const entry, const place = glyphs.atlas_of(kind).find_to_keep(key, glyphs.frame) orelse
            return null;
        return .{ entry, .{ .kind = kind, .place = place } };
    }

    /// Of a glyph that this frame found or added, for the next ones.
    pub fn use_of(glyphs: *Glyphs, kind: Kind, key: u128) Use {
        assert(glyphs.is_building);
        return .{ .kind = kind, .place = glyphs.atlas_of(kind).use_of(key) };
    }

    /// As `find`, without looking for it. False when it has to be asked for with `find` again.
    pub fn use_again(glyphs: *Glyphs, use: Use) bool {
        assert(glyphs.is_building);
        return glyphs.atlas_of(use.kind).use_again(use.place, glyphs.frame);
    }

    /// Adds a glyph that `find` did not find. The pixels are copied before it returns.
    ///
    /// Both errors leave a frame that can be shown without this glyph. `UploadsFull` is about every
    /// new glyph of this frame, so there is no need to draw more of them. `AtlasFull` is about this
    /// one, and a smaller one may still fit. At the end `wants_another_frame` says what to do.
    pub fn add(
        glyphs: *Glyphs,
        kind: Kind,
        key: u128,
        bitmap: Bitmap,
    ) error{ UploadsFull, AtlasFull }!Entry {
        assert(glyphs.is_building);
        const share = glyphs.share_last;
        glyphs.share_last = 0;
        // Asking for another frame would not help.
        if (!glyphs.may_hold(kind, bitmap.width, bitmap.height)) return error.AtlasFull;
        const row_bytes = bitmap.width * kind.bytes_per_texel();
        const size = row_bytes * bitmap.height;
        if (size > 0) {
            assert(bitmap.stride >= row_bytes);
            assert(bitmap.pixels.len >= bitmap.stride * (bitmap.height - 1) + row_bytes);
            const lacks_bytes = size > glyphs.staging.len - glyphs.staging_used;
            if (lacks_bytes and kind == .letter) glyphs.lacks_letter_bytes = true;
            if (lacks_bytes or glyphs.upload_count == glyphs.upload_list.len) {
                glyphs.lacks_staging = true;
                return error.UploadsFull;
            }
        }
        const entry = try glyphs.reserve(kind, key, bitmap, share);
        if (size > 0) glyphs.upload(kind, key, entry, bitmap);
        return entry;
    }

    /// A place in the atlas. `share` is what its piece of an image took of this frame.
    fn reserve(
        glyphs: *Glyphs,
        kind: Kind,
        key: u128,
        bitmap: Bitmap,
        share: u32,
    ) error{ UploadsFull, AtlasFull }!Entry {
        const atlas = glyphs.atlas_of(kind);
        return atlas.reserve(key, .{
            .width = bitmap.width,
            .height = bitmap.height,
            .offset = bitmap.offset,
        }, glyphs.frame) catch |failure| {
            if (atlas.wanted_height() != null) {
                // The next frame has room for it.
                if (kind == .picture) glyphs.images_used -= share;
                glyphs.lacks_staging = true;
                return error.UploadsFull;
            }
            glyphs.lacks_room.set(kind, true);
            if (kind == .letter) glyphs.note_refused_letter(bitmap.width, bitmap.height);
            if (kind == .picture) {
                glyphs.refused = .{ bitmap.width, bitmap.height };
                // It brings nothing. If it counted, the next one would seem to wait for its turn.
                glyphs.images_used -= share;
            }
            return failure;
        };
    }

    /// Where the cuts of this frame go: what is left, but for some letters. Null when the target
    /// takes none. Until `close_room` nothing else may be added.
    pub fn open_room(glyphs: *const Glyphs) ?Room {
        assert(glyphs.is_building);
        if (!glyphs.takes_cuts) return null;
        const left = glyphs.staging[glyphs.staging_used..];
        const count = (left.len -| glyphs.limits.upload_bytes / 4) / @sizeOf(Cut);
        const cuts: [*]Cut = @ptrCast(@alignCast(left.ptr));
        return .{ .cuts = cuts[0..count] };
    }

    /// Returns where the first of its cuts is. When there was no room for all of them, the next
    /// frame has more.
    pub fn close_room(glyphs: *Glyphs, room: *const Room) u32 {
        const start = glyphs.staging_used;
        const asked = room.asked.raw;
        const used = @min(asked, room.cuts.len);
        glyphs.staging_used += @intCast(used * @sizeOf(Cut));
        if (asked > used) {
            const wanted = start +| asked *| @sizeOf(Cut) +| glyphs.limits.upload_bytes / 4;
            const most = @max(glyphs.limits.upload_bytes, glyphs.limits.upload_bytes_max);
            while (glyphs.staging_wanted < @min(wanted, most)) {
                glyphs.staging_wanted = @min(glyphs.staging_wanted *| 2, most);
            }
        }
        return start;
    }

    /// As `add`, for a letter whose pixels the graphics card makes of what is in the room. `start`
    /// is the one that `close_room` gave.
    pub fn add_cuts(
        glyphs: *Glyphs,
        key: u128,
        sheet: *const scene.cuts.Sheet,
        start: u32,
    ) error{ UploadsFull, AtlasFull }!Entry {
        assert(glyphs.is_building and glyphs.takes_cuts);
        assert(sheet.count > 0 and sheet.width > 0);
        if (!glyphs.may_hold(.letter, sheet.width, sheet.height)) return error.AtlasFull;
        if (glyphs.upload_count == glyphs.upload_list.len) {
            glyphs.lacks_staging = true;
            return error.UploadsFull;
        }
        const entry = try glyphs.reserve(.letter, key, .{
            .width = sheet.width,
            .height = sheet.height,
            .pixels = &.{},
            .stride = 0,
        }, 0);
        glyphs.upload_list[glyphs.upload_count] = .{
            .key = key,
            .start = start + sheet.start * @sizeOf(Cut),
            .entry = entry,
            .kind = .letter,
            .cuts_count = sheet.count,
        };
        glyphs.upload_count += 1;
        return entry;
    }

    /// Asked before each new piece of an image, with its bytes. An image may need many frames, so a
    /// quarter of what each one brings is left for letters and drawings. The first piece of a frame
    /// may always come. False when it has to wait for another frame.
    pub fn take_image_share(glyphs: *Glyphs, size: u32) bool {
        assert(glyphs.is_building);
        // Of what it is at first: with more, a frame would take longer to bring them.
        const share = glyphs.limits.upload_bytes - glyphs.limits.upload_bytes / 4;
        if (glyphs.images_used > 0 and size > share -| glyphs.images_used) {
            glyphs.lacks_staging = true;
            return false;
        }
        glyphs.images_used += size;
        glyphs.share_last = size;
        return true;
    }

    /// Whether one that was not larger had no room already in this frame. Until the next one there
    /// is only less, so this one does not have to be drawn to know it. Also one that no frame may
    /// bring: it takes no share, or those after it would wait for their turn for ever.
    pub fn refuses_picture(glyphs: *Glyphs, width: u32, height: u32) bool {
        if (!glyphs.may_hold(.picture, width, height)) {
            glyphs.too_large = .{ width, height };
            return true;
        }
        const refused = glyphs.refused orelse return false;
        return width >= refused[0] and height >= refused[1];
    }

    fn note_refused_letter(glyphs: *Glyphs, width: u32, height: u32) void {
        // One without pixels only lacks a place in the list.
        if (width == 0 or height == 0) return;
        const columns = std.math.divCeil(u32, width, tile_side) catch unreachable;
        const rows = std.math.divCeil(u32, height, tile_side) catch unreachable;
        if (columns > refused_columns) return;
        for (glyphs.refused_letters[columns - 1 ..]) |*lowest| lowest.* = @min(lowest.*, rows);
    }

    /// The same as `refuses_picture`, for a letter. It looks at every size that was refused.
    pub fn refuses_letter(glyphs: *const Glyphs, width: u32, height: u32) bool {
        assert(width > 0 and height > 0);
        const columns = std.math.divCeil(u32, width, tile_side) catch unreachable;
        const rows = std.math.divCeil(u32, height, tile_side) catch unreachable;
        return rows >= glyphs.refused_letters[@min(columns, refused_columns) - 1];
    }

    /// False for what is too large for every frame, also for one with nothing else.
    pub fn may_hold(glyphs: *const Glyphs, kind: Kind, width: u32, height: u32) bool {
        const atlas = glyphs.atlases.getPtrConst(kind);
        if (width > atlas.side or height > atlas.height_most()) return false;
        return width * kind.bytes_per_texel() * height <= glyphs.limits.upload_bytes;
    }

    /// Whether the pictures that come now may only take room that the frame before did not use.
    /// What it showed and this one has not asked for yet would leave otherwise.
    pub fn spare_shown(glyphs: *Glyphs, is_spared: bool) void {
        assert(glyphs.is_building);
        const all = std.math.maxInt(u64);
        glyphs.atlas_of(.picture).spared_from = if (is_spared) glyphs.frame - 1 else all;
    }

    /// Whether so many pieces of an image have room when nothing else is there.
    pub fn may_hold_pieces(glyphs: *const Glyphs, count: u32, side: u32) bool {
        const atlas = glyphs.atlases.getPtrConst(.picture);
        return (atlas.side / side) * (atlas.height_most() / side) >= count;
    }

    fn upload(glyphs: *Glyphs, kind: Kind, key: u128, entry: Entry, bitmap: Bitmap) void {
        const row_bytes = bitmap.width * kind.bytes_per_texel();
        const start = glyphs.staging_used;
        assert(start % alignment == 0);
        for (0..bitmap.height) |row| {
            const target = glyphs.staging[start + row * row_bytes ..][0..row_bytes];
            @memcpy(target, bitmap.pixels[row * bitmap.stride ..][0..row_bytes]);
        }
        const end = std.mem.alignForward(u32, start + row_bytes * bitmap.height, alignment);
        glyphs.staging_used = @intCast(@min(end, glyphs.staging.len));
        glyphs.upload_list[glyphs.upload_count] = .{
            .key = key,
            .start = start,
            .entry = entry,
            .kind = kind,
        };
        glyphs.upload_count += 1;
    }

    /// Whether drawing the same again soon would show a glyph that was left out of this frame.
    /// Asked after the last `add`. False when the content alone is more than fits, so an app that
    /// obeys it does not draw forever.
    pub fn wants_another_frame(glyphs: *const Glyphs) bool {
        assert(glyphs.is_building);
        if (glyphs.lacks_staging) return true;
        if (glyphs.has_stand_in) return true;
        // The atlas that refused keeps only what some frame needs. What an earlier frame holds is
        // free once the GPU has finished it.
        for (std.enums.values(Kind)) |kind| {
            if (!glyphs.lacks_room.get(kind)) continue;
            if (glyphs.atlases.getPtrConst(kind).holds_others(glyphs.frame)) return true;
        }
        return false;
    }

    /// Whether pictures were left out of this frame, and drawing it again will not bring them: what
    /// is seen at once is more than what their atlas holds.
    pub fn has_too_many_pictures(glyphs: *const Glyphs) bool {
        return glyphs.lacks_room.get(.picture) and !glyphs.wants_another_frame();
    }

    /// The same for letters, and for the shapes of drawings, which are in their atlas.
    pub fn has_too_many_letters(glyphs: *const Glyphs) bool {
        return glyphs.lacks_room.get(.letter) and !glyphs.wants_another_frame();
    }

    /// For an app that gives up what it was drawing and draws something else in the same frame.
    /// What was found or added before has to be asked for again.
    pub fn start_again(glyphs: *Glyphs) void {
        assert(glyphs.is_building);
        // Their pixels never reached the atlas.
        for (glyphs.uploads()) |each| glyphs.atlas_of(each.kind).forget(each.key);
        glyphs.start_number();
    }

    fn start_number(glyphs: *Glyphs) void {
        // A new number, so that what only the abandoned attempt used can leave.
        glyphs.frame += 1;
        glyphs.is_building = true;
        glyphs.upload_count = 0;
        glyphs.staging_used = 0;
        glyphs.images_used = 0;
        glyphs.share_last = 0;
        glyphs.refused = null;
        glyphs.too_large = null;
        glyphs.refused_letters = @splat(nobody_refused);
        glyphs.videos = null;
        glyphs.videos_named = .empty;
        glyphs.lacks_staging = false;
        glyphs.lacks_letter_bytes = false;
        glyphs.has_stand_in = false;
        glyphs.lacks_room = .initFill(false);
        glyphs.release();
    }

    /// `staging` belongs to the slot, whose last frame has to be finished. It should have
    /// `staging_wanted` bytes, and may have fewer when there is no memory for them.
    pub fn start_frame(glyphs: *Glyphs, slot: u32, staging: []u8) void {
        assert(glyphs.slots[slot] == null);
        assert(staging.len >= glyphs.limits.upload_bytes);
        // Before the new memory replaces the one of a frame that never ended.
        if (glyphs.is_building) glyphs.start_again() else glyphs.start_number();
        glyphs.staging = staging;
    }

    /// The first frame is built before the target has memory to lend (ADR 0083). This is the one
    /// that it has now, not smaller than the other.
    pub fn move_staging(glyphs: *Glyphs, staging: []u8) void {
        assert(glyphs.is_building);
        assert(staging.len >= glyphs.staging.len);
        const used = glyphs.staging_used;
        @memcpy(staging[0..used], glyphs.staging[0..used]);
        glyphs.staging = staging;
    }

    /// What the target has to copy before it draws this frame.
    pub fn uploads(glyphs: *const Glyphs) []const Upload {
        return glyphs.upload_list[0..glyphs.upload_count];
    }

    /// The frame, once it is painted, for whoever draws it.
    pub fn to_draw(
        glyphs: *const Glyphs,
        background: scene.Color,
        primitives: []const scene.Primitive,
    ) Content {
        return .{
            .background = background,
            .primitives = primitives,
            .uploads = glyphs.uploads(),
            .videos = glyphs.videos,
            .videos_named = glyphs.videos_named,
        };
    }

    /// The GPU has the frame, with its uploads.
    pub fn submitted(glyphs: *Glyphs, slot: u32) void {
        assert(glyphs.is_building);
        assert(glyphs.slots[slot] == null);
        glyphs.slots[slot] = glyphs.frame;
        glyphs.is_building = false;
        glyphs.upload_count = 0;
        glyphs.staging = &.{};
        glyphs.note_bytes();
    }

    /// Much that is new at once comes in two frames or three, and that is all. What goes on is what
    /// changes all the time.
    fn note_bytes(glyphs: *Glyphs) void {
        if (!glyphs.lacks_letter_bytes) {
            glyphs.short_count = 0;
            return;
        }
        glyphs.short_count +|= 1;
        const most = @max(glyphs.limits.upload_bytes, glyphs.limits.upload_bytes_max);
        if (glyphs.short_count > 1) glyphs.staging_wanted = @min(glyphs.staging_wanted *| 2, most);
    }

    /// Whether letters or shapes were missing for so many frames that they will not come.
    pub fn has_too_many_bytes(glyphs: *const Glyphs) bool {
        return glyphs.short_count >= short_max;
    }

    /// The GPU finished the frame of this slot. The frames may come in any order.
    pub fn rendered(glyphs: *Glyphs, slot: u32) void {
        assert(glyphs.slots[slot] != null);
        glyphs.slots[slot] = null;
        glyphs.release();
    }

    /// Lets go of what is older than every frame that is still needed.
    fn release(glyphs: *Glyphs) void {
        var oldest = glyphs.frame + @intFromBool(!glyphs.is_building);
        for (glyphs.slots) |slot| oldest = @min(oldest, slot orelse oldest);
        for (&glyphs.atlases.values) |*atlas| atlas.frame_finished(oldest - 1);
    }

    /// How many ever had to leave their place, where another one may be since then.
    pub fn evicted_count(glyphs: *const Glyphs) u64 {
        var count: u64 = 0;
        for (&glyphs.atlases.values) |*atlas| count += atlas.evicted_count;
        return count;
    }

    /// The device is gone, with both atlases and every frame. All glyphs have to be added again.
    pub fn forget_all(glyphs: *Glyphs) void {
        for (&glyphs.atlases.values) |*atlas| atlas.forget_all();
        glyphs.slots = @splat(null);
        glyphs.is_building = false;
        glyphs.upload_count = 0;
        glyphs.staging = &.{};
        glyphs.takes_cuts = false;
        glyphs.loss_count += 1;
    }

    /// For tests: every glyph of a frame has to be one that this frame asked for, whole and at its
    /// own size. Otherwise somebody kept an old place, which may belong to another glyph now.
    pub fn check_drawn(glyphs: *const Glyphs, content: []const scene.Primitive) !void {
        assert(glyphs.is_building);
        try glyphs.check_in_frame(content);
    }

    /// The same for what a popup draws after the frame of its window was submitted.
    pub fn check_submitted(glyphs: *const Glyphs, content: []const scene.Primitive) !void {
        assert(!glyphs.is_building);
        try glyphs.check_in_frame(content);
    }

    fn check_in_frame(glyphs: *const Glyphs, content: []const scene.Primitive) !void {
        for (content) |primitive| {
            const atlas = switch (primitive.kind) {
                .rectangle, .shadow, .gradient, .frame, .inner_shadow, .pattern => continue,
                .video => {
                    try glyphs.check_video(&primitive);
                    continue;
                },
                .letter, .striped_letter => glyphs.atlases.getPtrConst(.letter),
                .picture => glyphs.atlases.getPtrConst(.picture),
                .strip => {
                    try glyphs.check_strip(&primitive);
                    continue;
                },
                // Whoever draws it forgot to look for its picture.
                .named_glyph, .named_image, .named_drawing => return error.GlyphNotInAtlas,
            };
            const source = primitive.parameters;
            const side: f32 = @floatFromInt(atlas.side);
            if (!(source[0] < side and source[1] < side)) return error.GlyphNotInAtlas;
            if (@floor(source[0]) != source[0]) return error.GlyphNotInAtlas;
            if (@floor(source[1]) != source[1]) return error.GlyphNotInAtlas;
            const x: u32 = @intFromFloat(source[0]);
            const y: u32 = @intFromFloat(source[1]);
            const entry = atlas.used_at(x, y, glyphs.frame) orelse return error.GlyphNotInAtlas;
            if (source[2] != @as(f32, @floatFromInt(entry.width))) return error.GlyphCut;
            if (source[3] != @as(f32, @floatFromInt(entry.height))) return error.GlyphCut;
            // Only one that says so, or a mistake would not show.
            if (primitive.kind == .picture and scene.Glyph.is_stretched_in(&primitive)) continue;
            const columns: f32 = if (primitive.kind == .striped_letter) 3 else 1;
            if (primitive.bounds[2] * columns != source[2]) return error.GlyphStretched;
            if (primitive.bounds[3] != source[3]) return error.GlyphStretched;
        }
    }

    /// One that nobody named does not go to the graphics card.
    fn check_video(glyphs: *const Glyphs, primitive: *const scene.Primitive) !void {
        if (glyphs.videos == null) return error.VideoNotNamed;
        if (!glyphs.videos_named.isSet(shown_in(primitive))) return error.VideoNotNamed;
    }

    /// A strip is a piece of a sheet, and all that it reads has to be inside of it.
    fn check_strip(glyphs: *const Glyphs, strip: *const scene.Primitive) !void {
        const atlas = glyphs.atlases.getPtrConst(.letter);
        const x = strip.parameters[0];
        const y = strip.parameters[1];
        const width = if (strip.parameters[3] == 0) 1 else strip.bounds[2];
        if (@floor(x) != x or @floor(y) != y) return error.GlyphNotInAtlas;
        const sheet = atlas.used_around(x, y, glyphs.frame) orelse return error.GlyphNotInAtlas;
        const source = sheet.source();
        const right = source.x + source.width;
        const bottom = source.y + source.height;
        if (x + width > right or y + strip.bounds[3] > bottom) return error.GlyphCut;
    }

    pub fn atlas_of(glyphs: *Glyphs, kind: Kind) *Atlas {
        return glyphs.atlases.getPtr(kind);
    }
};

const dot: Bitmap = .{ .width = 8, .height = 8, .pixels = &@as([64]u8, @splat(9)), .stride = 8 };
const tiny: Glyphs.Limits = .{
    .letters_side = 16,
    .letters_max = 8,
    .pictures_side = 8,
    .pictures_max = 2,
    .upload_bytes = 128,
    .uploads_max = 8,
};

test "glyphs: nothing gets a place beyond the height that every texture has at first" {
    const allocator = std.testing.allocator;
    const limits: Glyphs.Limits = .{ .letters_side = 2_048, .pictures_side = 256 };
    var glyphs: Glyphs = try .init(allocator, limits);
    defer glyphs.deinit(allocator);
    // The second time as for another window, which gets the ones of a window that was closed.
    for (0..2) |_| {
        for (std.enums.values(Kind)) |kind| {
            try std.testing.expectEqual(first_height(&limits, kind), glyphs.height_now(kind));
        }
        glyphs.forget_all();
    }
}

test "glyphs: the pixels of a frame are exactly full and one too many" {
    const allocator = std.testing.allocator;
    var glyphs: Glyphs = try .init(allocator, tiny);
    defer glyphs.deinit(allocator);
    var staging: [128]u8 = undefined;
    glyphs.start_frame(0, &staging);
    try std.testing.expect(!glyphs.wants_another_frame());
    _ = try glyphs.add(.letter, 0, dot);
    _ = try glyphs.add(.letter, 1, dot);
    try std.testing.expectError(error.UploadsFull, glyphs.add(.letter, 2, dot));
    try std.testing.expect(!glyphs.atlas_of(.letter).contains(2));
    // A space needs no pixels.
    _ = try glyphs.add(.letter, 3, .{ .width = 0, .height = 0, .pixels = "", .stride = 0 });
    try std.testing.expect(glyphs.wants_another_frame());
    try std.testing.expectEqual(2, glyphs.uploads().len);
    glyphs.submitted(0);
    glyphs.start_frame(1, &staging);
    _ = try glyphs.add(.letter, 2, dot);
    try std.testing.expect(!glyphs.wants_another_frame());
}

test "glyphs: only as many uploads as it was told" {
    const allocator = std.testing.allocator;
    var limits = tiny;
    limits.uploads_max = 1;
    var glyphs: Glyphs = try .init(allocator, limits);
    defer glyphs.deinit(allocator);
    var staging: [128]u8 = undefined;
    glyphs.start_frame(0, &staging);
    _ = try glyphs.add(.letter, 0, dot);
    try std.testing.expectError(error.UploadsFull, glyphs.add(.letter, 1, dot));
}

test "glyphs: rows with a gap between them are copied without it" {
    const allocator = std.testing.allocator;
    var glyphs: Glyphs = try .init(allocator, tiny);
    defer glyphs.deinit(allocator);
    var staging: [128]u8 = @splat(0);
    glyphs.start_frame(0, &staging);
    const pixels = "abc.def";
    _ = try glyphs.add(.letter, 0, .{ .width = 3, .height = 2, .pixels = pixels, .stride = 4 });
    _ = try glyphs.add(.letter, 1, .{ .width = 1, .height = 1, .pixels = "g", .stride = 1 });
    try std.testing.expectEqualStrings("abcdef\x00\x00g", staging[0..9]);
    try std.testing.expectEqual(8, glyphs.uploads()[1].start);
}

test "glyphs: an app that obeys stops asking when its content can never fit" {
    const allocator = std.testing.allocator;
    var glyphs: Glyphs = try .init(allocator, tiny);
    defer glyphs.deinit(allocator);
    var staging: [128]u8 = undefined;
    var frames: u32 = 0;
    while (frames < 10) {
        const slot = frames % frames_in_flight;
        if (glyphs.slots[slot] != null) glyphs.rendered(slot);
        glyphs.start_frame(slot, &staging);
        frames += 1;
        // Four fit, and this is five.
        for (0..5) |key| {
            if (glyphs.find(.letter, key) != null) continue;
            // What does not fit is left out.
            _ = glyphs.add(.letter, key, dot) catch continue;
        }
        if (!glyphs.wants_another_frame()) break;
        glyphs.submitted(slot);
    }
    try std.testing.expectEqual(3, frames);
}

test "glyphs: a piece of an image that did not fit takes no turn from the next one" {
    const allocator = std.testing.allocator;
    var limits = tiny;
    limits.upload_bytes = 512;
    var glyphs: Glyphs = try .init(allocator, limits);
    defer glyphs.deinit(allocator);
    var staging: [512]u8 = undefined;
    const pixels: [256]u8 = @splat(9);
    var frames: u32 = 0;
    while (frames < 10) {
        const slot = frames % frames_in_flight;
        if (glyphs.slots[slot] != null) glyphs.rendered(slot);
        glyphs.start_frame(slot, &staging);
        frames += 1;
        // The first one takes the whole atlas. The last one is lower, so nobody refused it yet.
        for ([_]u32{ 8, 8, 6 }, 0..) |height, key| {
            if (glyphs.find(.picture, key) != null) continue;
            if (glyphs.refuses_picture(8, height)) continue;
            if (!glyphs.take_image_share(8 * height * 4)) break;
            _ = glyphs.add(.picture, key, .{
                .width = 8,
                .height = height,
                .pixels = &pixels,
                .stride = 32,
            }) catch {
                // Nobody has to draw another one as large to know.
                try std.testing.expect(glyphs.refuses_picture(8, 8));
            };
        }
        if (!glyphs.wants_another_frame()) break;
        glyphs.submitted(slot);
    }
    try std.testing.expect(frames < 10);
}

test "glyphs: a letter that is not smaller than one without room has none, and others may" {
    const allocator = std.testing.allocator;
    var limits = tiny;
    limits.upload_bytes = 1_024;
    var glyphs: Glyphs = try .init(allocator, limits);
    defer glyphs.deinit(allocator);
    var staging: [1_024]u8 = undefined;
    const pixels: [256]u8 = @splat(9);
    glyphs.start_frame(0, &staging);
    // Of four tiles, only the last one is free.
    _ = try glyphs.add(.letter, 0, .{ .width = 16, .height = 8, .pixels = &pixels, .stride = 16 });
    _ = try glyphs.add(.letter, 1, dot);
    try std.testing.expect(!glyphs.refuses_letter(16, 16));
    const tall: Bitmap = .{ .width = 7, .height = 9, .pixels = &pixels, .stride = 7 };
    try std.testing.expectError(error.AtlasFull, glyphs.add(.letter, 2, tall));
    try std.testing.expect(glyphs.refuses_letter(1, 9));
    try std.testing.expect(glyphs.refuses_letter(4_096, 16));
    try std.testing.expect(!glyphs.refuses_letter(16, 8));
    const wide: Bitmap = .{ .width = 9, .height = 1, .pixels = &pixels, .stride = 9 };
    try std.testing.expectError(error.AtlasFull, glyphs.add(.letter, 3, wide));
    try std.testing.expect(glyphs.refuses_letter(16, 8));
    try std.testing.expect(!glyphs.refuses_letter(8, 8));
    // All that is there is of this frame, so another one would be the same.
    try std.testing.expect(glyphs.has_too_many_letters());
    _ = try glyphs.add(.letter, 4, dot);
    glyphs.submitted(0);
    glyphs.start_frame(1, &staging);
    try std.testing.expect(!glyphs.refuses_letter(16, 16));
    try std.testing.expect(!glyphs.has_too_many_letters());
}

test "glyphs: what an abandoned attempt added is not there, and its place is free" {
    const allocator = std.testing.allocator;
    var glyphs: Glyphs = try .init(allocator, tiny);
    defer glyphs.deinit(allocator);
    var staging: [512]u8 = undefined;
    glyphs.start_frame(0, &staging);
    for (0..4) |key| _ = try glyphs.add(.letter, key, dot);
    glyphs.start_again();
    try std.testing.expectEqual(null, glyphs.find(.letter, 0));
    for (4..8) |key| _ = try glyphs.add(.letter, key, dot);
    // The app failed, and starts the frame from nothing.
    glyphs.start_frame(0, &staging);
    try std.testing.expectEqual(0, glyphs.uploads().len);
    for (0..4) |key| _ = try glyphs.add(.letter, key, dot);
    glyphs.submitted(0);
    glyphs.start_frame(1, &staging);
    try std.testing.expect(glyphs.find(.letter, 0) != null);
    try std.testing.expectError(error.AtlasFull, glyphs.add(.letter, 9, dot));
    glyphs.forget_all();
    glyphs.start_frame(0, &staging);
    try std.testing.expectEqual(null, glyphs.find(.letter, 0));
    try std.testing.expectEqual(1, glyphs.loss_count);
}
