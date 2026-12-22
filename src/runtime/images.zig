//! The images of an app: read once into memory reserved at the start, and drawn into the atlas at
//! the size that the screen asks for. A PNG is kept as its pixels, and an SVG as its shapes, so
//! that it is sharp at every size.
//!
//! One that is forgotten leaves its room to the next one, and its name is never of another.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const text = @import("text");
const assert = stdx.assert;
const png = scene.png;
const svg = scene.svg;

pub const Images = struct {
    entries: []Entry,
    count: u32 = 0,
    /// Of every image, one after the other, with their colors multiplied by their alpha.
    pixels: []u8,
    pixels_used: u32 = 0,
    /// Where a file is decoded.
    room: []u8,
    /// The shapes of every SVG, one after the other.
    drawings: []u32,
    drawings_used: u32 = 0,
    /// Where an SVG is drawn.
    drawing_room: []u32,
    file_size_max: u32,
    /// Where an image is made smaller for the atlas.
    drawn: []u8,
    drawn_side_max: u32,

    /// None by default, so that an app without images reserves nothing.
    pub const Limits = struct {
        count_max: u32 = 0,
        /// Of all of them, four bytes for each pixel. An SVG takes none.
        pixels_bytes_max: u32 = 0,
        /// Of the largest PNG file.
        file_bytes_max: u32 = 0,
        /// Of the shapes of every SVG together: an icon of a theme takes 1 KiB, more or less.
        drawings_bytes_max: u32 = 0,
        /// The longest side on the screen, in pixels. More is drawn at this size.
        drawn_side_max: u32 = 256,
    };

    pub const Error = png.Error || error{
        /// It is text with tags, and the first one is not of an SVG.
        NotSvg,
        /// Their room, or how many there may be, was used up.
        ImagesFull,
    };

    pub const PixelsError = error{
        ImagesFull,
        /// Not as many bytes as the width and the height say, or no pixels at all.
        WrongSize,
    };

    const Entry = struct {
        width: u32 = 0,
        height: u32 = 0,
        /// In `pixels`, or in `drawings`, and how much of it.
        offset: u32 = 0,
        size: u32 = 0,
        kind: enum { none, pixels, drawing } = .none,
        /// How many were here before.
        generation: u16 = 0,
    };

    /// What a `core.Image` is.
    const Name = packed struct(u32) { index: u16, generation: u16 };

    pub fn init(allocator: std.mem.Allocator, limits: Limits) !Images {
        assert(limits.drawn_side_max > 0);
        assert(limits.count_max <= std.math.maxInt(u16));
        const entries = try allocator.alloc(Entry, limits.count_max);
        errdefer allocator.free(entries);
        @memset(entries, .{});
        const pixels = try allocator.alloc(u8, limits.pixels_bytes_max);
        errdefer allocator.free(pixels);
        const room = try allocator.alloc(u8, room_size_max(limits));
        errdefer allocator.free(room);
        const side = if (limits.count_max == 0) 0 else limits.drawn_side_max;
        const drawn = try allocator.alloc(u8, side * side * 4);
        errdefer allocator.free(drawn);
        const drawings = try allocator.alloc(u32, limits.drawings_bytes_max / 4);
        errdefer allocator.free(drawings);
        const drawing_side = if (drawings.len == 0) 0 else side;
        const drawing_room = try allocator.alloc(u32, svg.room_size(drawing_side));
        return .{
            .entries = entries,
            .pixels = pixels,
            .room = room,
            .drawings = drawings,
            .drawing_room = drawing_room,
            .file_size_max = limits.file_bytes_max,
            .drawn = drawn,
            .drawn_side_max = limits.drawn_side_max,
        };
    }

    pub fn deinit(images: *Images, allocator: std.mem.Allocator) void {
        allocator.free(images.drawing_room);
        allocator.free(images.drawings);
        allocator.free(images.drawn);
        allocator.free(images.room);
        allocator.free(images.pixels);
        allocator.free(images.entries);
        images.* = undefined;
    }

    /// Enough for any file that fits, of any kind: rows of 16-bit RGBA are twice their pixels.
    fn room_size_max(limits: Limits) usize {
        if (limits.count_max == 0) return 0;
        const rows_max: usize = png.side_max * 7;
        return stdx.zlib.window_size + limits.file_bytes_max +
            2 * @as(usize, limits.pixels_bytes_max) + rows_max;
    }

    /// Null when there are as many as there may be. Nothing is taken yet.
    fn free_slot(images: *const Images) ?u16 {
        for (images.entries, 0..) |entry, index| if (entry.kind == .none) return @intCast(index);
        return null;
    }

    fn keep(images: *Images, slot: u16, entry: Entry) core.Image {
        const place = &images.entries[slot];
        assert(place.kind == .none and entry.kind != .none);
        const generation = place.generation;
        place.* = entry;
        place.generation = generation;
        images.count += 1;
        const name: Name = .{ .index = slot, .generation = generation };
        return @fromBackingInt(@as(u32, @bitCast(name)));
    }

    /// Null for one that does not exist, or that was forgotten.
    fn find(images: *const Images, image: core.Image) ?*Entry {
        const name: Name = @bitCast(@backingInt(image));
        if (name.index >= images.entries.len) return null;
        const entry = &images.entries[name.index];
        if (entry.kind == .none or entry.generation != name.generation) return null;
        return entry;
    }

    /// Gives its room to others. What still names it draws nothing new. False if it was not there.
    pub fn forget(images: *Images, image: core.Image) bool {
        const entry = images.find(image) orelse return false;
        const gone = entry.*;
        entry.* = .{ .generation = gone.generation +% 1 };
        images.count -= 1;
        const end = gone.offset + gone.size;
        // Those after it move, so that what is free is always together.
        switch (gone.kind) {
            .none => unreachable,
            .pixels => {
                const rest = images.pixels[end..images.pixels_used];
                std.mem.copyForwards(u8, images.pixels[gone.offset..][0..rest.len], rest);
                images.pixels_used -= gone.size;
            },
            .drawing => {
                const rest = images.drawings[end..images.drawings_used];
                std.mem.copyForwards(u32, images.drawings[gone.offset..][0..rest.len], rest);
                images.drawings_used -= gone.size;
            },
        }
        for (images.entries) |*other| {
            if (other.kind == gone.kind and other.offset > gone.offset) other.offset -= gone.size;
        }
        return true;
    }

    /// The file of a PNG with this image, for other programs. It is there until the next image is
    /// loaded or encoded. Null for an image that does not exist, and for one that does not fit.
    pub fn encode(images: *Images, image: core.Image) ?[]const u8 {
        const entry = (images.find(image) orelse return null).*;
        const pixels = switch (entry.kind) {
            .none => unreachable,
            .pixels => images.pixels[entry.offset..][0..entry.size],
            .drawing => drawn: {
                // Nobody says at which size it is wanted, so it is its own.
                if (@max(entry.width, entry.height) > images.drawn_side_max) return null;
                if (@min(entry.width, entry.height) == 0) return null;
                break :drawn images.draw(image, entry.width, entry.height).?.pixels;
            },
        };
        return png.encode(pixels, entry.width, entry.height, images.room) catch null;
    }

    /// Keeps the image of a PNG or an SVG file until it is forgotten.
    pub fn load(images: *Images, bytes: []const u8) Error!core.Image {
        return if (svg.is_likely(bytes)) images.load_svg(bytes) else images.load_png(bytes);
    }

    fn load_svg(images: *Images, bytes: []const u8) Error!core.Image {
        const slot = images.free_slot() orelse return error.ImagesFull;
        var words: svg.Words = .{ .all = images.drawings[images.drawings_used..] };
        const size = svg.read(bytes, &words) catch |failure| switch (failure) {
            error.NoRoom => return error.ImagesFull,
            else => |other| return other,
        };
        const offset = images.drawings_used;
        images.drawings_used += words.used;
        return images.keep(slot, .{
            .width = @intFromFloat(@ceil(size.width)),
            .height = @intFromFloat(@ceil(size.height)),
            .offset = offset,
            .size = words.used,
            .kind = .drawing,
        });
    }

    fn load_png(images: *Images, bytes: []const u8) Error!core.Image {
        const header = try png.read_header(bytes);
        const slot = images.free_slot() orelse return error.ImagesFull;
        if (bytes.len > images.file_size_max) return error.ImagesFull;
        const size = png.pixels_size(header);
        if (size > images.pixels.len - images.pixels_used) return error.ImagesFull;
        const room_size = png.room_size(header, bytes.len);
        // The limits keep room for any file that fits them.
        assert(room_size <= images.room.len);
        const pixels = images.pixels[images.pixels_used..][0..size];
        _ = try png.decode(bytes, images.room[0..room_size], pixels);
        png.premultiply(pixels);
        return images.keep_pixels(slot, header.width, header.height);
    }

    /// They are already in their place, after those of all the others.
    fn keep_pixels(images: *Images, slot: u16, width: u32, height: u32) core.Image {
        const offset = images.pixels_used;
        const size = width * height * 4;
        images.pixels_used += size;
        return images.keep(slot, .{
            .width = width,
            .height = height,
            .offset = offset,
            .size = size,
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
        if (size > images.pixels.len - images.pixels_used) return error.ImagesFull;
        const kept = images.pixels[images.pixels_used..][0..size];
        @memcpy(kept, pixels);
        png.premultiply(kept);
        return images.keep_pixels(slot, width, height);
    }

    /// Of its pixels, or the one that an SVG says for itself.
    pub fn size_of(images: *const Images, image: core.Image) ?[2]u32 {
        const entry = images.find(image) orelse return null;
        return .{ entry.width, entry.height };
    }

    /// At this size, for the atlas of pictures. Null for an image that does not exist. Larger
    /// than `drawn_side_max` is drawn that large.
    pub fn draw(images: *Images, image: core.Image, width: u32, height: u32) ?gpu.Bitmap {
        const entry = (images.find(image) orelse return null).*;
        assert(width > 0 and height > 0);
        assert(width <= images.drawn_side_max and height <= images.drawn_side_max);
        const drawn = images.drawn[0 .. width * height * 4];
        switch (entry.kind) {
            .none => unreachable,
            .drawing => {
                const words = images.drawings[entry.offset..];
                svg.draw(words, images.drawing_room, drawn, width, height);
            },
            .pixels => {
                const stride = entry.width * 4;
                text.resize_picture(.{
                    .bytes = images.pixels[entry.offset..][0 .. stride * entry.height],
                    .pitch = stride,
                    .width = entry.width,
                    .height = entry.height,
                    .order = .rgba,
                }, .{ .pixels = images.drawn, .width = width, .height = height });
            },
        }
        return .{
            .width = width,
            .height = height,
            .pixels = drawn,
            .stride = width * 4,
        };
    }
};
