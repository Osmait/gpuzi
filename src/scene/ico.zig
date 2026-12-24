//! Reads the icons and the cursors of Windows, which have the same picture in several sizes. The
//! largest one is read.

const std = @import("std");
const bmp = @import("bmp.zig");
const photo_target = @import("photo_target.zig");
const png = @import("png.zig");

pub const Error = error{ NotIcon, Damaged, TooLarge, Unsupported, NoRoom };

pub const Header = struct {
    width: u32,
    height: u32,
    picture: union(enum) { png: png.Header, bmp: bmp.Header },
    /// The file of the picture, without the others.
    data: []const u8,

    fn is_better(header: *const Header, other: *const Header) bool {
        const size = @as(u64, header.width) * header.height;
        const other_size = @as(u64, other.width) * other.height;
        return size > other_size or (size == other_size and header.bits() > other.bits());
    }

    fn bits(header: *const Header) u32 {
        return switch (header.picture) {
            // One is made for this only when it is the good one.
            .png => 64,
            .bmp => |of| of.bits,
        };
    }
};

pub fn is_likely(bytes: []const u8) bool {
    const is_kind = std.mem.startsWith(u8, bytes, "\x00\x00\x01\x00") or
        std.mem.startsWith(u8, bytes, "\x00\x00\x02\x00");
    // Another format starts with the same bytes, and has zeros here.
    return is_kind and (bytes.len < 6 or std.mem.readInt(u16, bytes[4..6], .little) > 0);
}

/// Of the largest picture, and of those the one with more colors. One that cannot be read is as if
/// it were not there, unless no other can.
pub fn read_header(bytes: []const u8) Error!Header {
    if (!is_likely(bytes)) return error.NotIcon;
    if (bytes.len < 6) return error.Damaged;
    const count = std.mem.readInt(u16, bytes[4..6], .little);
    var best: ?Header = null;
    var failure: Error = error.Damaged;
    for (0..count) |index| {
        const at = 6 + index * 16;
        if (at + 16 > bytes.len) break;
        // What the list says of the sizes is not always true, and the pictures say it too.
        const header = read_picture(bytes, bytes[at..][0..16]) catch |found| {
            failure = found;
            continue;
        };
        if (best == null or header.is_better(&best.?)) best = header;
    }
    return best orelse failure;
}

fn read_picture(bytes: []const u8, entry: *const [16]u8) Error!Header {
    const size = std.mem.readInt(u32, entry[8..12], .little);
    const start = std.mem.readInt(u32, entry[12..16], .little);
    if (start > bytes.len or size > bytes.len - start) return error.Damaged;
    const data = bytes[start..][0..size];
    if (png.is_likely(data)) {
        const header = png.read_header(data) catch |failure| return switch (failure) {
            error.NotPng => error.Damaged,
            else => |other| other,
        };
        return .{
            .width = header.width,
            .height = header.height,
            .picture = .{ .png = header },
            .data = data,
        };
    }
    const header = bmp.read_icon(data) catch |failure| return switch (failure) {
        error.NotBmp => error.Damaged,
        else => |other| other,
    };
    return .{
        .width = header.width,
        .height = header.height,
        .picture = .{ .bmp = header },
        .data = data,
    };
}

pub fn room_size(header: *const Header) usize {
    return switch (header.picture) {
        .png => |of| png.room_size(of, header.data.len),
        .bmp => 0,
    };
}

pub fn decode(
    header: *const Header,
    room: []u8,
    target: *const photo_target.Target,
) Error!void {
    switch (header.picture) {
        .png => _ = png.decode(header.data, room, target.pixels) catch |failure|
            return switch (failure) {
                error.NotPng => error.Damaged,
                else => |other| other,
            },
        .bmp => |*of| bmp.decode(of, target) catch |failure| return switch (failure) {
            error.NotBmp => error.Damaged,
            else => |other| other,
        },
    }
}
