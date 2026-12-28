//! The images of an app: read once into memory reserved at the start, and drawn into the atlas at
//! the size that the screen asks for. A PNG and a photo are kept as their pixels, and an SVG as its
//! shapes, so that it is sharp at every size. One that moves is kept as its file and the frame that
//! is seen, and its next frame is only read when somebody paints it.
//!
//! One that is forgotten leaves its room to the next one, and its name is never of another. The
//! others stay where they are until one comes that needs the room of several.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const smaller = @import("smaller.zig");
const Room = @import("room.zig").Room;
const assert = stdx.assert;
const photo = scene.photo;
const png = scene.png;
const svg = scene.svg;

/// Of the photos that are read.
const photo_side_max = png.side_max;
/// Four of these are what a frame brings with the usual limits, so that a photo that has just come
/// takes a little of each frame and not all of one.
const piece_side_max = 128;
/// A file of an SVG says its shapes in fewer bytes than what is kept of them. The rest is what
/// programs write of themselves.
const svg_size_factor = 16;
/// A quarter more than what may be used is reserved for the pixels, and for the copies. Without it,
/// a store that is full of photos of many sizes has the room of the next one in pieces, and all of
/// them move every two or three photos.
const spare_share = 4;

/// Of an image, in the pixels of the screen.
pub const Part = text.PicturePart;

/// The round corner of an image that a piece of it has.
pub const Corner = struct {
    radius: f32,
    /// From the piece to the sides of the image that meet in the corner, in pixels.
    distance: [2]u32,
    is_right: bool,
    is_low: bool,

    /// Clears what is out of it, as much of each pixel as a box with the same corner does.
    fn cut(corner: Corner, pixels: []u8, part: Part) void {
        const reach: u32 = @intFromFloat(@ceil(corner.radius));
        const height = @min(part.height, reach -| corner.distance[1]);
        const width = @min(part.width, reach -| corner.distance[0]);
        for (0..height) |down| for (0..width) |across| {
            const row = if (corner.is_low) part.height - 1 - down else down;
            const column = if (corner.is_right) part.width - 1 - across else across;
            const x = corner.from_middle(corner.distance[0] + across);
            const y = corner.from_middle(corner.distance[1] + down);
            if (@min(x, y) <= 0) continue;
            const covered = std.math.clamp(0.5 + corner.radius - @sqrt(x * x + y * y), 0, 1);
            for (pixels[(row * part.width + column) * 4 ..][0..4]) |*byte| {
                byte.* = @intFromFloat(@as(f32, @floatFromInt(byte.*)) * covered + 0.5);
            }
        };
    }

    /// From the middle of the circle to the one of a pixel, towards the side.
    fn from_middle(corner: Corner, index: usize) f32 {
        return corner.radius - @as(f32, @floatFromInt(index)) - 0.5;
    }
};

/// What each number of `Images.Limits` takes.
pub const limit_rules = .{
    .count_max = stdx.LimitRule{ .least = 0, .most = std.math.maxInt(u16) },
    .pixels_bytes_max = stdx.LimitRule.any,
    .file_bytes_max = stdx.LimitRule.any,
    // A photo is never kept so small, and says so when it is loaded.
    .kept_side_max = stdx.LimitRule.any,
    .photo_pixels_max = stdx.LimitRule.any,
    .drawings_bytes_max = stdx.LimitRule.any,
    .drawn_side_max = stdx.LimitRule{},
};

pub const Images = struct {
    entries: []Entry,
    /// All of the entries before this one are in use, or can never be used again.
    free_from: u16 = 0,
    /// Of a name, for which of the entries it is.
    index_bits: u5,
    count: u32 = 0,
    /// Of every image, with their colors multiplied by their alpha.
    pixels: []u8,
    pixels_room: Room,
    /// How much of `pixels` may be taken. The rest is only there so that a hole is found.
    pixels_max: u32,
    /// Of the large ones, at a part of their size, for their thumbnails.
    copies: []u8,
    copies_room: Room,
    /// Where a file is decoded.
    room: []u8,
    /// The shapes of every SVG.
    drawings: []u32,
    drawings_room: Room,
    /// Where an SVG is drawn.
    drawing_room: []u32,
    file_size_max: u32,
    /// What the numbers of the pixels are, except those of one that moves, which are of sRGB until
    /// it goes to the atlas.
    colors: stdx.Colors = .srgb,
    /// Where an SVG is drawn for the atlas, or a piece of another image.
    drawn: []u8,
    /// Which SVG is in `drawn` as it was drawn, for the next piece of it.
    whole: ?Whole = null,
    /// Where a piece of an SVG is made larger. Empty without them.
    stretched: []u8,
    drawn_side_max: u32,
    kept_side_max: u32,
    /// What the ones that move are doing, in the same places as `entries`.
    moving: []Moving,
    /// What still names one of these draws nothing from then on.
    forgotten_count: u32 = 0,
    /// One of those that move was painted since `take_due`.
    has_moved: bool = false,

    /// None by default, so that an app without images reserves nothing.
    pub const Limits = struct {
        count_max: u32 = 0,
        /// Of all of them, four bytes for each pixel. An SVG takes none. A fourteenth more is
        /// reserved for copies of the large ones, from which their thumbnails are made. And a
        /// quarter more of both, so that the others hardly ever have to move when one is loaded.
        /// Images of one size never write in it, so then it takes addresses and no memory. With
        /// many sizes all of it may be used.
        pixels_bytes_max: u32 = 0,
        /// Of the largest PNG file, and of the largest file of one that moves. An SVG may also be
        /// larger, up to 16 times `drawings_bytes_max`.
        file_bytes_max: u32 = 0,
        /// The longest side that is kept of a photo, in pixels: of a JPEG, WebP, BMP, TIFF, ICO or
        /// PNM file. A larger one is kept at a half, a quarter or an eighth of its size, so as not
        /// to give it more memory than it can show. A PNG and what moves are always kept whole. So
        /// is a GIF of one frame, which is `error.TooLarge` when it is larger than this.
        kept_side_max: u32 = photo_side_max,
        /// Of the largest photo of those same files, which is read whole and then kept smaller.
        /// Zero when none is larger than what `pixels_bytes_max` holds. It reserves 9 bytes for
        /// each pixel, or 12 when `kept_side_max` is said.
        photo_pixels_max: u32 = 0,
        /// Of the shapes of every SVG together: an icon of a theme takes 1 KiB, more or less.
        drawings_bytes_max: u32 = 0,
        /// The longest side at which an SVG is drawn, in pixels. On the screen it may be larger,
        /// and then it is less sharp. All images go in pieces to the atlas of pictures.
        /// That one has 1,024 pixels on each side, and a window full of photos needs more: see
        /// `pictures_side` and `upload_bytes` in the limits of the glyphs.
        drawn_side_max: u32 = 256,
    };

    /// On the screen. More is painted at this size.
    pub const side_max = 64 * piece_side_max;

    const Whole = struct { image: core.Image, size: [2]u32 };

    pub const Error = core.ImageError;
    pub const PixelsError = core.PixelsError;

    const Entry = struct {
        width: u32 = 0,
        height: u32 = 0,
        /// In `pixels`, or in `drawings`, and how much of it.
        offset: u32 = 0,
        size: u32 = 0,
        /// The same in `copies`.
        copies_offset: u32 = 0,
        copies_size: u32 = 0,
        kind: enum { none, pixels, drawing, moving } = .none,
        /// How many were here before. Once it is `generations_max`, nothing is kept here again:
        /// it would have the name of one that is gone.
        generation: u32 = 0,
    };

    const Moving = struct {
        movie: scene.Movie,
        file_size: u32,
        /// When the next frame comes. Null until it is painted for the first time.
        due_ns: ?u64 = null,
        /// For how long the frame that is seen now is.
        milliseconds: u32,
        is_over: bool = false,
        /// The number of the frame before, whose pixels may still be in the atlas.
        before: u16 = 0,
        /// Since `take_due`. It may be in several places of a window.
        is_painted: bool = false,
        /// Some piece of it did not arrive in time, now and the last time that it was painted.
        lacks_pieces: bool = false,
        waits: bool = false,

        fn frame(moving: *const Moving) u16 {
            return @truncate(moving.movie.frame_count);
        }
    };

    /// What a `core.Image` is. The index takes only the bits that it needs, below the generation,
    /// so an app that shows one new picture after another never runs out of names.
    const Name = struct { index: u32, generation: u32 };

    /// The first one that is not of an image that was loaded.
    const names_end = @backingInt(core.Image.native_view(stdx.native_views_max - 1));

    fn name_of(images: *const Images, image: core.Image) Name {
        const number = @backingInt(image);
        const bits = images.index_bits;
        return .{ .index = number - (number >> bits << bits), .generation = number >> bits };
    }

    /// Public for the tests.
    pub fn generations_max(images: *const Images) u32 {
        return names_end >> images.index_bits;
    }

    pub fn init(allocator: std.mem.Allocator, limits: Limits) !Images {
        assert(limits.drawn_side_max > 0);
        assert(limits.count_max <= std.math.maxInt(u16));
        const entries = try stdx.reserve(allocator, Entry, limits.count_max);
        errdefer stdx.release(allocator, entries);
        @memset(entries, .{});
        const pixels = try stdx.reserve(allocator, u8, with_spare(limits.pixels_bytes_max));
        errdefer stdx.release(allocator, pixels);
        const copies_size = with_spare(limits.pixels_bytes_max / smaller.share);
        const copies = try stdx.reserve(allocator, u8, copies_size);
        errdefer stdx.release(allocator, copies);
        const room = try stdx.reserve(allocator, u8, room_size_max(limits));
        errdefer stdx.release(allocator, room);
        const side = if (limits.count_max == 0) 0 else limits.drawn_side_max;
        const drawn_side = if (limits.drawings_bytes_max == 0) 0 else side;
        const piece_side: u32 = if (limits.count_max == 0) 0 else piece_side_max;
        const drawn_size = @max(drawn_side * drawn_side, piece_side * piece_side) * 4;
        const drawn = try stdx.reserve(allocator, u8, drawn_size);
        errdefer stdx.release(allocator, drawn);
        const moving = try stdx.reserve(allocator, Moving, limits.count_max);
        errdefer stdx.release(allocator, moving);
        const drawings = try stdx.reserve(allocator, u32, limits.drawings_bytes_max / 4);
        errdefer stdx.release(allocator, drawings);
        const stretched_side: u32 = if (drawings.len == 0) 0 else piece_side;
        const stretched = try stdx.reserve(allocator, u8, stretched_side * stretched_side * 4);
        errdefer stdx.release(allocator, stretched);
        const drawing_side = if (drawings.len == 0) 0 else side;
        const drawing_room = try stdx.reserve(allocator, u32, svg.room_size(drawing_side));
        errdefer stdx.release(allocator, drawing_room);
        const count_max = limits.count_max;
        var pixels_room: Room = try .init(allocator, @intCast(pixels.len), count_max);
        errdefer pixels_room.deinit(allocator);
        var copies_room: Room = try .init(allocator, @intCast(copies.len), count_max);
        errdefer copies_room.deinit(allocator);
        return .{
            .entries = entries,
            .index_bits = @intCast(std.math.log2_int_ceil(u32, @max(1, limits.count_max))),
            .pixels = pixels,
            .pixels_room = pixels_room,
            .pixels_max = limits.pixels_bytes_max,
            .copies = copies,
            .copies_room = copies_room,
            .room = room,
            .drawings = drawings,
            .drawings_room = try .init(allocator, @intCast(drawings.len), count_max),
            .drawing_room = drawing_room,
            .file_size_max = limits.file_bytes_max,
            .drawn = drawn,
            .stretched = stretched,
            .drawn_side_max = limits.drawn_side_max,
            .kept_side_max = limits.kept_side_max,
            .moving = moving,
        };
    }

    pub fn deinit(images: *Images, allocator: std.mem.Allocator) void {
        images.drawings_room.deinit(allocator);
        images.copies_room.deinit(allocator);
        images.pixels_room.deinit(allocator);
        stdx.release(allocator, images.moving);
        stdx.release(allocator, images.drawing_room);
        stdx.release(allocator, images.drawings);
        stdx.release(allocator, images.stretched);
        stdx.release(allocator, images.drawn);
        stdx.release(allocator, images.room);
        stdx.release(allocator, images.copies);
        stdx.release(allocator, images.pixels);
        stdx.release(allocator, images.entries);
        images.* = undefined;
    }

    /// Places are of 32 bits, so with nearly all that they can say there is less to spare.
    fn with_spare(size: u32) u32 {
        return size +| size / spare_share;
    }

    /// Enough for any file that fits, of any kind. Rows of a PNG of 16 bits are twice their pixels.
    /// A progressive JPEG in four inks takes eight bytes for each pixel, of blocks that may go out
    /// of the picture, and a little more. A WebP takes less, and some room for its codes. A TIFF of
    /// 16 bits and with alpha takes eight too, when it is all one piece. The picture that is then
    /// made smaller is four more.
    fn room_size_max(limits: Limits) usize {
        if (limits.count_max == 0) return 0;
        const rows_max: usize = png.side_max * 7;
        const png_size = stdx.zlib.window_size + limits.file_bytes_max +
            2 * @as(usize, limits.pixels_bytes_max) + rows_max;
        const count: usize = @max(limits.pixels_bytes_max / 4, limits.photo_pixels_max);
        // Of the usual shapes. A photo as long as a ribbon may need more than what it is given.
        const around: usize = 64 * @as(usize, std.math.sqrt(count)) + 1_024;
        const each: usize = if (limits.kept_side_max < photo_side_max) 12 else 9;
        return @max(png_size, each * (count + around) + 128 * 1_024);
    }

    /// Null when there are as many as there may be. Nothing is taken yet.
    fn free_slot(images: *const Images) ?u16 {
        for (images.entries[images.free_from..], images.free_from..) |*entry, index| {
            const is_spent = entry.generation == images.generations_max();
            if (entry.kind == .none and !is_spent) return @intCast(index);
        }
        return null;
    }

    fn keep(images: *Images, slot: u16, entry: Entry) core.Image {
        const place = &images.entries[slot];
        assert(place.kind == .none and entry.kind != .none);
        // It is the first one that was free.
        assert(slot >= images.free_from);
        images.free_from = slot + 1;
        const generation = place.generation;
        place.* = entry;
        place.generation = generation;
        images.count += 1;
        const number = generation << images.index_bits | slot;
        assert(number < names_end);
        return @fromBackingInt(number);
    }

    /// Null for one that does not exist, or that was forgotten.
    pub fn find(images: *const Images, image: core.Image) ?*Entry {
        const name = images.name_of(image);
        if (name.index >= images.entries.len) return null;
        const entry = &images.entries[name.index];
        if (entry.kind == .none or entry.generation != name.generation) return null;
        return entry;
    }

    /// Gives its room to others. What still names it draws nothing new. False if it was not there.
    pub fn forget(images: *Images, image: core.Image) bool {
        const entry = images.find(image) orelse return false;
        const gone = entry.*;
        entry.* = .{ .generation = gone.generation + 1 };
        images.free_from = @min(images.free_from, images.name_of(image).index);
        images.count -= 1;
        images.forgotten_count +%= 1;
        switch (gone.kind) {
            .none => unreachable,
            .pixels, .moving => {
                images.pixels_room.give_back(gone.offset, gone.size);
                images.copies_room.give_back(gone.copies_offset, gone.copies_size);
            },
            .drawing => images.drawings_room.give_back(gone.offset, gone.size),
        }
        return true;
    }

    /// Where there is room for so many bytes of pixels. When they are free but not together, the
    /// others move. Nothing is taken yet.
    fn find_pixels(images: *Images, size: usize) error{ImagesFull}!u32 {
        if (size > images.pixels_max - images.pixels_room.used) return error.ImagesFull;
        if (images.pixels_room.find(@intCast(size))) |offset| return offset;
        images.pixels_room.join(u8, images.pixels);
        for (images.entries) |*entry| switch (entry.kind) {
            .none, .drawing => {},
            .pixels, .moving => entry.offset = images.pixels_room.joined(entry.offset),
        };
        return images.pixels_room.end;
    }

    /// The same for the copies, which always have enough for those of all the images.
    fn find_copies(images: *Images, size: u32) u32 {
        if (images.copies_room.find(size)) |offset| return offset;
        images.copies_room.join(u8, images.copies);
        for (images.entries) |*entry| if (entry.copies_size > 0) {
            entry.copies_offset = images.copies_room.joined(entry.copies_offset);
        };
        return images.copies_room.find(size).?;
    }

    fn join_drawings(images: *Images) void {
        images.drawings_room.join(u32, images.drawings);
        for (images.entries) |*entry| if (entry.kind == .drawing) {
            entry.offset = images.drawings_room.joined(entry.offset);
        };
    }

    /// The file of a PNG with this image, for other programs. It is there until the next image is
    /// loaded, encoded or painted. Null for an image that does not exist, and for one that does not
    /// fit. Of one that moves it is the frame that is seen.
    pub fn encode(images: *Images, image: core.Image) ?[]const u8 {
        const entry = (images.find(image) orelse return null).*;
        const pixels = switch (entry.kind) {
            .none => unreachable,
            .pixels, .moving => images.pixels[entry.offset..][0 .. entry.width * entry.height * 4],
            .drawing => drawn: {
                // Nobody says at which size it is wanted, so it is its own.
                if (@max(entry.width, entry.height) > images.drawn_side_max) return null;
                if (@min(entry.width, entry.height) == 0) return null;
                break :drawn images.draw_whole(image, entry.width, entry.height).?.pixels;
            },
        };
        if (@max(entry.width, entry.height) > png.side_max) return null;
        const colors = if (entry.kind == .moving) .srgb else images.colors;
        return png.encode_for(pixels, entry.width, entry.height, images.room, colors) catch null;
    }

    /// Keeps the image of a file of any kind that the guide names until it is forgotten.
    pub fn load(images: *Images, bytes: []const u8) Error!core.Image {
        if (photo.is_likely(bytes)) {
            const moving = scene.Movie.init(bytes) catch |failure| return known(failure);
            if (moving) |movie| return images.load_moving(bytes, movie);
            return images.load_photo(bytes);
        }
        if (!svg.is_likely(bytes)) return error.NotAnImage;
        return images.load_svg(bytes);
    }

    fn load_photo(images: *Images, bytes: []const u8) Error!core.Image {
        const header = photo.read_header(bytes) catch |failure| return known(failure);
        const slot = images.free_slot() orelse return error.ImagesFull;
        const is_png = header.kind == .png;
        if (is_png and bytes.len > images.file_size_max) return error.ImagesFull;
        const reduction = if (is_png)
            .none
        else
            header.reduction_for(images.kept_side_max) orelse return error.TooLarge;
        const size = header.pixels_size(reduction);
        const room_size = header.room_size(reduction);
        if (room_size > images.room.len) return error.ImagesFull;
        const offset = try images.find_pixels(size);
        const pixels = images.pixels[offset..][0..size];
        const room = images.room[0..room_size];
        photo.decode_for(bytes, &header, room, pixels, reduction, images.colors) catch |failure|
            return known(failure);
        // A JPEG says nothing of being clear.
        if (header.kind != .jpeg) png.premultiply(pixels);
        const width = reduction.of(header.width);
        return images.keep_pixels(slot, offset, width, reduction.of(header.height));
    }

    fn known(failure: photo.Error) Error {
        return switch (failure) {
            // Whoever asks looked at its first bytes.
            error.NotPhoto => unreachable,
            // It had what one of its size may take, so a larger room for images changes nothing.
            error.NoRoom => error.Unsupported,
            else => |other| other,
        };
    }

    /// The frame that is seen, room for what is under it, and the file.
    fn load_moving(images: *Images, bytes: []const u8, movie: scene.Movie) Error!core.Image {
        const slot = images.free_slot() orelse return error.ImagesFull;
        if (bytes.len > images.file_size_max) return error.ImagesFull;
        const size = 2 * movie.canvas_size() + bytes.len;
        if (movie.room_size() > images.room.len) return error.ImagesFull;
        const offset = try images.find_pixels(size);
        const place = images.pixels[offset..][0..size];
        @memcpy(place[2 * movie.canvas_size() ..], bytes);
        const moving = &images.moving[slot];
        moving.* = .{ .movie = movie, .file_size = @intCast(bytes.len), .milliseconds = 0 };
        // Its first frame has to be right, and then the others may not be.
        moving.milliseconds = try images.step(moving, place) orelse return error.Damaged;
        images.pixels_room.take(offset, @intCast(size));
        return images.keep(slot, .{
            .width = movie.width,
            .height = movie.height,
            .offset = offset,
            .size = @intCast(size),
            .kind = .moving,
        });
    }

    fn step(images: *Images, moving: *Moving, place: []u8) Error!?u32 {
        const size = moving.movie.canvas_size();
        const file = place[2 * size ..];
        assert(file.len == moving.file_size);
        const before = place[size..][0..size];
        return moving.movie.step(file, place[0..size], before, images.room) catch |failure| {
            return known(failure);
        };
    }

    /// When the images that were painted since the last time want to be painted again.
    pub fn take_due(images: *Images) ?u64 {
        if (!images.has_moved) return null;
        images.has_moved = false;
        var first: ?u64 = null;
        for (images.entries, images.moving) |*entry, *moving| {
            if (entry.kind != .moving or !moving.is_painted) continue;
            moving.is_painted = false;
            // Its pieces bring the next frame. Its time may be gone already, and nobody may wait
            // for a time that is gone.
            if (moving.is_over or moving.lacks_pieces) continue;
            first = @min(first orelse moving.due_ns.?, moving.due_ns.?);
        }
        return first;
    }

    /// Two numbers that tell the frame that is seen now, and the one before it, from others of the
    /// same image. An image that moves goes on here, so one that nobody sees does nothing.
    pub fn show(images: *Images, image: core.Image, now_ns: u64) [2]u16 {
        const entry = images.find(image) orelse return .{ 0, 0 };
        if (entry.kind != .moving) return .{ 0, 0 };
        const moving = &images.moving[images.name_of(image).index];
        if (!moving.is_painted) {
            moving.is_painted = true;
            images.has_moved = true;
            moving.waits = moving.lacks_pieces;
            moving.lacks_pieces = false;
        }
        const lasts = @as(u64, moving.milliseconds) * std.time.ns_per_ms;
        const due_ns = moving.due_ns orelse now_ns + lasts;
        moving.due_ns = due_ns;
        if (!moving.is_over and !moving.waits and now_ns >= due_ns) {
            const before = moving.frame();
            const place = images.pixels[entry.offset..][0..entry.size];
            // One frame each time: nobody sees the ones that are late.
            if (images.step(moving, place) catch null) |milliseconds| {
                moving.before = before;
                moving.milliseconds = milliseconds;
                const next_ns = due_ns + @as(u64, milliseconds) * std.time.ns_per_ms;
                const late_ns = now_ns + @as(u64, milliseconds) * std.time.ns_per_ms;
                moving.due_ns = if (next_ns > now_ns) next_ns else late_ns;
            } else moving.is_over = true;
        }
        return .{ moving.frame(), moving.before };
    }

    /// Some piece of what `show` said did not arrive in time, so the next frame has to wait for it.
    pub fn wait(images: *Images, image: core.Image) void {
        const entry = images.find(image) orelse return;
        if (entry.kind != .moving) return;
        images.moving[images.name_of(image).index].lacks_pieces = true;
    }

    fn load_svg(images: *Images, bytes: []const u8) Error!core.Image {
        const slot = images.free_slot() orelse return error.ImagesFull;
        const size_max = @max(images.file_size_max, svg_size_factor * 4 * images.drawings.len);
        if (bytes.len > size_max) return error.ImagesFull;
        // Nobody knows how much it takes until it is read.
        var place = images.drawings_room.largest();
        var words: svg.Words = .{ .all = images.drawings[place.start..][0..place.size] };
        const size = svg.read(bytes, &words) catch |first| again: {
            if (first != error.NoRoom) return known_of_svg(first);
            if (place.size == images.drawings_room.free()) return error.ImagesFull;
            images.join_drawings();
            place = images.drawings_room.largest();
            words = .{ .all = images.drawings[place.start..][0..place.size] };
            break :again svg.read(bytes, &words) catch |failure| return known_of_svg(failure);
        };
        images.drawings_room.take(place.start, words.used);
        return images.keep(slot, .{
            .width = @intFromFloat(@ceil(size.width)),
            .height = @intFromFloat(@ceil(size.height)),
            .offset = place.start,
            .size = words.used,
            .kind = .drawing,
        });
    }

    fn known_of_svg(failure: svg.Error) Error {
        return switch (failure) {
            error.NoRoom => error.ImagesFull,
            error.NotSvg => error.NotAnImage,
            else => |other| other,
        };
    }

    /// They are already in their place, which `find_pixels` said.
    fn keep_pixels(images: *Images, slot: u16, offset: u32, width: u32, height: u32) core.Image {
        const size = width * height * 4;
        images.pixels_room.take(offset, size);
        const copies_size = smaller.size_of(width, height);
        const copies_offset = images.find_copies(copies_size);
        images.copies_room.take(copies_offset, copies_size);
        const copies = images.copies[copies_offset..][0..copies_size];
        smaller.make(images.pixels[offset..][0..size], width, height, copies);
        return images.keep(slot, .{
            .width = width,
            .height = height,
            .offset = offset,
            .size = size,
            .copies_offset = copies_offset,
            .copies_size = copies_size,
            .kind = .pixels,
        });
    }

    /// Red, green, blue and alpha, row after row, as an app made them: for drawings of its own,
    /// such as icons of a few pixels. They are kept as those of a file are.
    pub fn load_rgba(
        images: *Images,
        pixels: []const u8,
        width: u32,
        height: u32,
    ) PixelsError!core.Image {
        if (width == 0 or height == 0) return error.WrongSize;
        if (width > png.side_max or height > png.side_max) return error.WrongSize;
        const size = @as(usize, width) * height * 4;
        if (pixels.len != size) return error.WrongSize;
        const slot = images.free_slot() orelse return error.ImagesFull;
        const offset = try images.find_pixels(size);
        const kept = images.pixels[offset..][0..size];
        @memcpy(kept, pixels);
        png.premultiply(kept);
        return images.keep_pixels(slot, offset, width, height);
    }

    /// Of its pixels, or the one that an SVG says for itself.
    pub fn size_of(images: *const Images, image: core.Image) ?[2]u32 {
        const entry = images.find(image) orelse return null;
        return .{ entry.width, entry.height };
    }

    /// With its own size.
    pub fn load_with_size(images: *Images, bytes: []const u8) Error!core.LoadedImage {
        const image = try images.load(bytes);
        const size = images.size_of(image).?;
        return .{ .image = image, .width = size[0], .height = size[1] };
    }

    /// The longest side of the pieces of an image that has this size on the screen.
    pub fn side_of_pieces(images: *const Images, image: core.Image, size: [2]u32) ?u32 {
        const entry = images.find(image) orelse return null;
        return switch (entry.kind) {
            .none => unreachable,
            // Its shapes are gone through again for each one, so it is not cut if it is small.
            .drawing => if (images.draws_at(size)) images.drawn_side_max else piece_side_max,
            .pixels, .moving => piece_side_max,
        };
    }

    /// Whether an SVG is drawn at this size, and not smaller.
    fn draws_at(images: *const Images, size: [2]u32) bool {
        return @max(size[0], size[1]) <= images.drawn_side_max;
    }

    /// A piece of an image that has this size on the screen, for the atlas of pictures, or all of a
    /// small one. Null for an image that does not exist.
    pub fn draw(
        images: *Images,
        image: core.Image,
        size: [2]u32,
        piece: ?Part,
        corner: ?Corner,
    ) ?gpu.Bitmap {
        const part: Part = piece orelse .{ .x = 0, .y = 0, .width = size[0], .height = size[1] };
        const drawn = images.draw_part(image, size, part) orelse return null;
        const is_stretched = drawn.pixels.ptr == images.stretched.ptr;
        if (corner) |round| {
            round.cut(if (is_stretched) images.stretched else images.drawn, part);
        }
        return drawn;
    }

    fn draw_part(images: *Images, image: core.Image, size: [2]u32, part: Part) ?gpu.Bitmap {
        const entry = (images.find(image) orelse return null).*;
        if (entry.kind == .drawing) {
            if (!images.draws_at(size)) return images.stretch(image, size, part);
            const whole = images.draw_whole(image, size[0], size[1]) orelse return null;
            return images.keep_part(whole, part);
        }
        assert(part.width <= piece_side_max and part.height <= piece_side_max);
        images.whole = null;
        const drawn = images.drawn[0 .. part.width * part.height * 4];
        text.resize_picture(images.source_for(&entry, size), .{
            .pixels = drawn,
            .width = size[0],
            .height = size[1],
            .part = part,
        });
        // Not before, because the next frame is painted over this one.
        if (entry.kind == .moving) images.colors.convert_srgb(drawn);
        return .{
            .width = part.width,
            .height = part.height,
            .pixels = drawn,
            .stride = part.width * 4,
        };
    }

    /// A piece of an SVG that is larger than what is drawn of it. It is drawn once at the largest
    /// size with the shape of its box, and the pieces are made of that.
    fn stretch(images: *Images, image: core.Image, size: [2]u32, part: Part) gpu.Bitmap {
        const inner = shrunk(size, images.drawn_side_max);
        const wanted: Whole = .{ .image = image, .size = inner };
        if (!std.meta.eql(images.whole, wanted)) {
            _ = images.draw_whole(image, inner[0], inner[1]);
            images.whole = wanted;
        }
        const pixels = images.stretched[0 .. part.width * part.height * 4];
        text.resize_picture(.{
            .bytes = images.drawn[0 .. inner[0] * inner[1] * 4],
            .pitch = inner[0] * 4,
            .width = inner[0],
            .height = inner[1],
            .order = .rgba,
        }, .{ .pixels = pixels, .width = size[0], .height = size[1], .part = part });
        return .{
            .width = part.width,
            .height = part.height,
            .pixels = pixels,
            .stride = part.width * 4,
        };
    }

    /// The image, or the copy of it that has enough for this size.
    pub fn source_for(images: *const Images, entry: *const Entry, size: [2]u32) text.PictureSource {
        const copies = images.copies[entry.copies_offset..][0..entry.copies_size];
        if (smaller.choose(copies, entry.width, entry.height, size)) |copy| return .{
            .bytes = copy.pixels,
            .pitch = copy.width * 4,
            .width = copy.width,
            .height = copy.height,
            .order = .rgba,
            .reach = copy.reach,
        };
        const stride = entry.width * 4;
        return .{
            .bytes = images.pixels[entry.offset..][0 .. stride * entry.height],
            .pitch = stride,
            .width = entry.width,
            .height = entry.height,
            .order = .rgba,
        };
    }

    /// Leaves only that part of what has just been drawn, with no empty bytes between its rows.
    fn keep_part(images: *Images, whole: gpu.Bitmap, part: Part) gpu.Bitmap {
        assert(part.x + part.width <= whole.width and part.y + part.height <= whole.height);
        const row_size = part.width * 4;
        for (0..part.height) |row| {
            const from = (part.y + row) * whole.stride + part.x * 4;
            // Never after where it comes from, so what is still to be moved is not lost.
            const target = images.drawn[row * row_size ..][0..row_size];
            std.mem.copyForwards(u8, target, images.drawn[from..][0..row_size]);
        }
        return .{
            .width = part.width,
            .height = part.height,
            .pixels = images.drawn[0 .. row_size * part.height],
            .stride = row_size,
        };
    }

    fn draw_whole(images: *Images, image: core.Image, width: u32, height: u32) ?gpu.Bitmap {
        const entry = (images.find(image) orelse return null).*;
        assert(entry.kind == .drawing);
        assert(width > 0 and height > 0);
        assert(width <= images.drawn_side_max and height <= images.drawn_side_max);
        images.whole = null;
        const drawn = images.drawn[0 .. width * height * 4];
        const words = images.drawings[entry.offset..];
        svg.draw(words, images.drawing_room, drawn, width, height);
        images.colors.convert_srgb(drawn);
        return .{ .width = width, .height = height, .pixels = drawn, .stride = width * 4 };
    }
};

/// The largest size with the same shape whose longest side is this one.
fn shrunk(size: [2]u32, longest: u32) [2]u32 {
    const most: u64 = @max(size[0], size[1]);
    assert(longest > 0 and most >= longest);
    var result: [2]u32 = undefined;
    for (&result, size) |*side, wanted| {
        side.* = @intCast(@max(1, (@as(u64, wanted) * longest + most / 2) / most));
    }
    return result;
}
