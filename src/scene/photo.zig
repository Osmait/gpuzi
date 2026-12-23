//! A picture of a PNG, a JPEG, a WebP or a GIF file, whichever it is. The first frame of one that
//! moves: `movie.zig` has the others.

const std = @import("std");
const color_profile = @import("color_profile.zig");
const exif = @import("exif.zig");
const gif = @import("gif.zig");
const jpeg = @import("jpeg.zig");
const photo_target = @import("photo_target.zig");
const png = @import("png.zig");
const webp = @import("webp.zig");
pub const Reduction = photo_target.Reduction;

pub const Error = error{ NotPhoto, Damaged, TooLarge, Unsupported, NoRoom };

pub const Header = struct {
    /// As it is seen, after turning it.
    width: u32,
    height: u32,
    kind: union(enum) {
        png: struct { header: png.Header, file_size: u64 },
        jpeg: jpeg.Header,
        webp: webp.Header,
        gif: gif.Header,
    },

    fn orientation(header: *const Header) exif.Orientation {
        return switch (header.kind) {
            .jpeg => |of| of.orientation,
            .webp => |of| of.orientation,
            .png, .gif => .upright,
        };
    }

    /// `decode` gives no less than all of it.
    fn is_whole(header: *const Header) bool {
        return header.kind == .gif or header.kind == .png;
    }

    fn profile(header: *const Header) ?color_profile.Profile {
        return switch (header.kind) {
            .jpeg => |*of| switch (of.count) {
                1 => .read(of.profile orelse return null, .gray),
                3 => .read(of.profile orelse return null, .rgb),
                // Of inks, which only have profiles with large tables.
                else => null,
            },
            .webp => |*of| .read(of.profile orelse return null, .rgb),
            .gif => null,
            // Its reader does it, because it is also used alone.
            .png => null,
        };
    }

    /// How much smaller it has to be kept for its longest side not to be more than this. Null when
    /// not even an eighth is enough. A PNG and a GIF are always whole.
    pub fn reduction_for(header: *const Header, side_max: u32) ?Reduction {
        const side = @max(header.width, header.height);
        for (std.enums.values(Reduction)) |reduction| {
            if (reduction.of(side) <= side_max) return reduction;
            if (header.is_whole()) return null;
        }
        return null;
    }

    pub fn pixels_size(header: *const Header, reduction: Reduction) usize {
        return @as(usize, reduction.of(header.width)) * reduction.of(header.height) * 4;
    }

    /// What `decode` needs besides the place of the pixels.
    pub fn room_size(header: *const Header, reduction: Reduction) usize {
        return switch (header.kind) {
            .jpeg => |*of| jpeg.room_size(of, reduction),
            .webp => |*of| webp.room_size(&of.first),
            .png => |*of| png.room_size(of.header, @intCast(of.file_size)),
            .gif => 0,
        };
    }
};

pub fn is_likely(bytes: []const u8) bool {
    return png.is_likely(bytes) or jpeg.is_likely(bytes) or webp.is_likely(bytes) or
        gif.is_likely(bytes);
}

pub fn read_header(bytes: []const u8) Error!Header {
    if (png.is_likely(bytes)) {
        const header = png.read_header(bytes) catch |failure| return common(failure);
        return .{
            .width = header.width,
            .height = header.height,
            .kind = .{ .png = .{ .header = header, .file_size = bytes.len } },
        };
    }
    if (jpeg.is_likely(bytes)) {
        const header = jpeg.read_header(bytes) catch |failure| return common(failure);
        return upright(header.width, header.height, .{ .jpeg = header });
    }
    if (webp.is_likely(bytes)) {
        const header = webp.read_header(bytes) catch |failure| return common(failure);
        return upright(header.width, header.height, .{ .webp = header });
    }
    if (!gif.is_likely(bytes)) return error.NotPhoto;
    const header = gif.read_header(bytes) catch |failure| return common(failure);
    return .{ .width = header.width, .height = header.height, .kind = .{ .gif = header } };
}

fn upright(width: u32, height: u32, kind: @FieldType(Header, "kind")) Header {
    const header: Header = .{ .width = width, .height = height, .kind = kind };
    if (!header.orientation().swaps_sides()) return header;
    return .{ .width = height, .height = width, .kind = kind };
}

fn common(failure: (png.Error || jpeg.Error || webp.Error || gif.Error)) Error {
    return switch (failure) {
        error.NotPng, error.NotJpeg, error.NotWebp, error.NotGif => error.NotPhoto,
        else => |other| other,
    };
}

/// Red, green, blue and alpha, which does not multiply the others, with the colors that the profile
/// of the file says. `header` is the one of `bytes`, `room` holds at least its `room_size`, and
/// `pixels` exactly its `pixels_size`.
pub fn decode(
    bytes: []const u8,
    header: *const Header,
    room: []u8,
    pixels: []u8,
    reduction: Reduction,
) Error!void {
    if (pixels.len != header.pixels_size(reduction)) return error.NoRoom;
    const is_turned = header.orientation().swaps_sides();
    const target: photo_target.Target = .{
        .pixels = pixels,
        .width = reduction.of(if (is_turned) header.height else header.width),
        .height = reduction.of(if (is_turned) header.width else header.height),
        .orientation = header.orientation(),
    };
    switch (header.kind) {
        .png => {
            if (reduction != .none) return error.TooLarge;
            _ = png.decode(bytes, room, pixels) catch |failure| return common(failure);
        },
        .jpeg => jpeg.decode(bytes, room, &target, reduction) catch |failure|
            return common(failure),
        .webp => |*of| {
            // The first frame of one that moves may be smaller than the rest.
            const first = &of.first;
            if (first.width != of.width or first.height != of.height) return error.Unsupported;
            webp.decode(first, room, &target, reduction) catch |failure| return common(failure);
        },
        .gif => |*of| {
            if (reduction != .none) return error.TooLarge;
            @memset(pixels, 0);
            var at = of.start;
            const frame = gif.next_frame(bytes, &at, of) catch |failure| return common(failure);
            gif.paint(&(frame orelse return error.Damaged), of, pixels) catch |failure|
                return common(failure);
        },
    }
    if (header.profile()) |*profile| profile.convert(pixels);
}

test "photo: a file that was cut anywhere after its first bytes is damaged, and still of its kind" {
    const kinds = [_][]const u8{
        "\x89PNG\r\n\x1a\n", "\xff\xd8\xff", "RIFF\x00\x00\x00\x00WEBP", "GIF87a", "GIF89a",
    };
    for (kinds) |first| for (0..40) |more| {
        var bytes: [64]u8 = @splat(0);
        @memcpy(bytes[0..first.len], first);
        const cut = bytes[0 .. first.len + more];
        try std.testing.expect(is_likely(cut));
        if (read_header(cut)) |_| {} else |failure| {
            try std.testing.expect(failure != error.NotPhoto);
        }
    };
}
