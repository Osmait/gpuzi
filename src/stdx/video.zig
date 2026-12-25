//! Images that another part of the app makes many times each second, such as a video, a camera or
//! the screen of somebody else (ADR 0130). They are kept as they come, and the graphics card
//! turns them into colors.

const std = @import("std");
const assert = @import("assert.zig").assert;

/// How many an app shows at the same time.
pub const videos_max = 4;
pub const VideoIndex = std.math.IntFittingRange(0, videos_max - 1);

/// What is kept for one of them, for as long as the app runs. It may be larger than the largest
/// image of a graphics card, which is of 4,096 pixels on each side at least, and of 16,384 in most
/// of them. Then a frame that is larger than that image is not shown, and the log says it once.
pub const VideoRoom = struct {
    /// Of the largest frame. A larger one is refused.
    width_max: u32,
    height_max: u32,
    kind: Kind,

    /// `pixels` takes four bytes for each pixel, and `planes` one and a half.
    pub const Kind = enum { pixels, planes };

    pub const side_max = 8_192;

    pub fn is_right(room: VideoRoom) bool {
        return room.width_max > 0 and room.width_max <= side_max and
            room.height_max > 0 and room.height_max <= side_max;
    }

    pub fn bytes_max(room: VideoRoom) u32 {
        return bytes_of(room.kind, room.width_max, room.height_max);
    }

    /// Of a frame of this size as it is kept, where its rows follow each other.
    pub fn bytes_of(kind: Kind, width: u32, height: u32) u32 {
        assert(width <= side_max and height <= side_max);
        return switch (kind) {
            .pixels => width * height * 4,
            .planes => colors_start(width, height) + 2 * half(width) * half(height),
        };
    }

    /// The plane of the colors comes after the one of the light, where a graphics card can copy
    /// from.
    pub fn colors_start(width: u32, height: u32) u32 {
        return std.mem.alignForward(u32, width * height, 4);
    }
};

/// Of a plane of colors, which has one for every two pixels across and down.
pub fn half(side: u32) u32 {
    return (side + 1) / 2;
}

pub const VideoFrame = struct {
    width: u32,
    height: u32,
    what: What,
    colors: Colors = .{},

    /// Rows from the top one. Each one starts `row_bytes` after the one before.
    pub const Plane = struct { bytes: []const u8, row_bytes: u32 };

    pub const What = union(enum) {
        /// Four bytes for each pixel: red, green, blue and one that is not looked at.
        rgba: Plane,
        /// The same with the blue one first, as the screen of a desktop comes.
        bgra: Plane,
        /// The light of each pixel, and then two bytes for the color of every four pixels. What
        /// graphics cards decode to.
        nv12: struct { light: Plane, color: Plane },
        /// The same with both colors apart. What most decoders give.
        i420: struct { light: Plane, blue: Plane, red: Plane },
        /// A `CVPixelBuffer` of a Mac, which is not copied and needs no room. It is kept until
        /// another frame comes. It has to have an `IOSurface`, as the ones of the system do, and be
        /// of the kinds `BGRA`, `420v`, `420f`, `x420` or `xf20`. When a program made it with rows
        /// that the graphics card cannot read, it is `Unsupported`. It says itself what its colors
        /// are.
        mac_buffer: *anyopaque,
    };

    /// How light and color become red, green and blue. Only for planes.
    pub const Colors = struct {
        matrix: Matrix = .bt709,
        /// Whether black is 0 and white is 255. In most videos they are 16 and 235.
        is_full_range: bool = false,

        /// `bt601` is of old and small videos, and `bt2020` of the ones with more colors.
        pub const Matrix = enum(u2) { bt601, bt709, bt2020 };
    };

    pub const Error = error{
        /// A side of zero, or fewer bytes than its rows say.
        WrongVideoFrame,
        /// The app reserved no room for it, a smaller one, or one of the other kind.
        NoRoomForVideo,
        /// This system has no such frames, or its graphics card cannot read this one where it is.
        Unsupported,
    };

    /// Null for one that has no bytes here.
    fn kind(frame: *const VideoFrame) ?VideoRoom.Kind {
        return switch (frame.what) {
            .rgba, .bgra => .pixels,
            .nv12, .i420 => .planes,
            .mac_buffer => null,
        };
    }

    /// Copies what is seen of it, one row after the other. Returns how many bytes that is.
    pub fn copy(frame: *const VideoFrame, room: ?VideoRoom, to: []u8) Error!u32 {
        const own = frame.kind() orelse return error.Unsupported;
        const kept = room orelse return error.NoRoomForVideo;
        assert(kept.is_right());
        assert(to.len == kept.bytes_max());
        const width = frame.width;
        const height = frame.height;
        if (width == 0 or height == 0) return error.WrongVideoFrame;
        if (kept.kind != own) return error.NoRoomForVideo;
        if (width > kept.width_max or height > kept.height_max) return error.NoRoomForVideo;
        const across = half(width);
        const down = half(height);
        const size = VideoRoom.bytes_of(own, width, height);
        const start = VideoRoom.colors_start(width, height);
        switch (frame.what) {
            .rgba, .bgra => |plane| try copy_plane(plane, width * 4, height, to[0..size]),
            .nv12 => |planes| {
                const colors = to[start..size];
                try check(planes.color, across * 2, down);
                try copy_plane(planes.light, width, height, to[0 .. width * height]);
                try copy_plane(planes.color, across * 2, down, colors);
            },
            .i420 => |planes| {
                const colors = to[start..size];
                try check(planes.blue, across, down);
                try check(planes.red, across, down);
                try copy_plane(planes.light, width, height, to[0 .. width * height]);
                for (0..down) |row| {
                    const blue = planes.blue.bytes[row * planes.blue.row_bytes ..][0..across];
                    const red = planes.red.bytes[row * planes.red.row_bytes ..][0..across];
                    const both = colors[row * across * 2 ..][0 .. across * 2];
                    _ = interleave(blue, red, both);
                }
            },
            .mac_buffer => unreachable,
        }
        return size;
    }

    /// The last row may end where what is seen of it does.
    fn check(plane: Plane, row_seen: u32, rows: u32) error{WrongVideoFrame}!void {
        if (plane.row_bytes < row_seen) return error.WrongVideoFrame;
        const least = @as(u64, plane.row_bytes) * (rows - 1) + row_seen;
        if (plane.bytes.len < least) return error.WrongVideoFrame;
    }

    fn copy_plane(plane: Plane, row_seen: u32, rows: u32, to: []u8) error{WrongVideoFrame}!void {
        assert(to.len == @as(usize, row_seen) * rows);
        try check(plane, row_seen, rows);
        if (plane.row_bytes == row_seen) return @memcpy(to, plane.bytes[0..to.len]);
        for (0..rows) |row| {
            const from = plane.bytes[row * plane.row_bytes ..][0..row_seen];
            @memcpy(to[row * row_seen ..][0..row_seen], from);
        }
    }
};

/// One of each in turn, many at the same time: a frame of 4K has two million of each. Returns how
/// many of each were left at the end, which go one by one.
fn interleave(first: []const u8, second: []const u8, to: []u8) usize {
    assert(first.len == second.len);
    assert(to.len == first.len * 2);
    const lanes = 16;
    const Many = @Vector(lanes, u8);
    var index: usize = 0;
    while (index + lanes <= first.len) : (index += lanes) {
        const ones: Many = first[index..][0..lanes].*;
        const others: Many = second[index..][0..lanes].*;
        to[index * 2 ..][0 .. lanes * 2].* = std.simd.interlace(.{ ones, others });
    }
    for (first[index..], second[index..], index..) |one, other, at| {
        to[at * 2 ..][0..2].* = .{ one, other };
    }
    return first.len - index;
}

test "video: only the last colors of a row are put together one by one" {
    const first: [100]u8 = @splat(1);
    const second: [100]u8 = @splat(2);
    var to: [200]u8 = undefined;
    for (0..first.len + 1) |count| {
        const left = interleave(first[0..count], second[0..count], to[0 .. count * 2]);
        try std.testing.expect(left < 16);
        for (to[0 .. count * 2], 0..) |byte, index| {
            try std.testing.expectEqual(index % 2 + 1, byte);
        }
    }
}

test "video: the colors of any width are put together as one by one, and nothing beside them" {
    const width_max = 100;
    const height = 6;
    const down = height / 2;
    const row_bytes = width_max / 2 + 3;
    // None is as the one before it, nor as the one of the other color.
    var blue: [row_bytes * down]u8 = undefined;
    var red: [row_bytes * down]u8 = undefined;
    for (&blue, &red, 0..) |*b, *r, index| {
        b.* = @truncate(index * 7);
        r.* = @truncate(index * 11 + 128);
    }
    const light: [width_max * height]u8 = @splat(1);
    const room: VideoRoom = .{ .width_max = width_max, .height_max = height, .kind = .planes };
    for (1..width_max + 1) |wide| {
        const width: u32 = @intCast(wide);
        const frame: VideoFrame = .{ .width = width, .height = height, .what = .{ .i420 = .{
            .light = .{ .bytes = &light, .row_bytes = width },
            .blue = .{ .bytes = &blue, .row_bytes = row_bytes },
            .red = .{ .bytes = &red, .row_bytes = row_bytes },
        } } };
        const untouched = 0xaa;
        var bytes: [width_max * height * 3 / 2]u8 = @splat(untouched);
        const size = try frame.copy(room, &bytes);
        const colors = bytes[VideoRoom.colors_start(width, height)..size];
        const across = half(width);
        try std.testing.expectEqual(across * 2 * down, colors.len);
        for (0..down) |row| for (0..across) |column| {
            const pair = colors[(row * across + column) * 2 ..][0..2];
            const from = row * row_bytes + column;
            try std.testing.expectEqual([2]u8{ blue[from], red[from] }, pair.*);
        };
        for (bytes[size..]) |byte| try std.testing.expectEqual(untouched, byte);
    }
}

test "video: planes are kept one after the other, without what is after each row" {
    const room: VideoRoom = .{ .width_max = 4, .height_max = 4, .kind = .planes };
    var bytes: [24]u8 = undefined;
    try std.testing.expectEqual(24, room.bytes_max());
    // Of 3 by 3, so there are 2 by 2 colors. A nine is never seen.
    const frame: VideoFrame = .{ .width = 3, .height = 3, .what = .{ .i420 = .{
        .light = .{ .bytes = &.{ 1, 2, 3, 9, 4, 5, 6, 9, 7, 8, 0 }, .row_bytes = 4 },
        .blue = .{ .bytes = &.{ 10, 11, 9, 12, 13 }, .row_bytes = 3 },
        .red = .{ .bytes = &.{ 20, 21, 22, 23 }, .row_bytes = 2 },
    } } };
    const light = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 0 };
    const colors = [_]u8{ 10, 20, 11, 21, 12, 22, 13, 23 };
    try std.testing.expectEqual(20, try frame.copy(room, &bytes));
    try std.testing.expectEqualSlices(u8, &light, bytes[0..9]);
    try std.testing.expectEqualSlices(u8, &colors, bytes[12..20]);

    const same: VideoFrame = .{ .width = 3, .height = 3, .what = .{ .nv12 = .{
        .light = frame.what.i420.light,
        .color = .{ .bytes = &.{ 10, 20, 11, 21, 9, 12, 22, 13, 23 }, .row_bytes = 5 },
    } } };
    bytes = @splat(0);
    try std.testing.expectEqual(20, try same.copy(room, &bytes));
    try std.testing.expectEqualSlices(u8, &light, bytes[0..9]);
    try std.testing.expectEqualSlices(u8, &colors, bytes[12..20]);
}

test "video: a frame that is not as it says, or for which there is no room, is refused" {
    const room: VideoRoom = .{ .width_max = 2, .height_max = 2, .kind = .pixels };
    var bytes: [16]u8 = undefined;
    const pixels: [24]u8 = @splat(7);
    const right: VideoFrame = .{
        .width = 2,
        .height = 2,
        .what = .{ .bgra = .{ .bytes = pixels[0..16], .row_bytes = 8 } },
    };
    try std.testing.expectEqual(16, try right.copy(room, &bytes));
    const expect_error = std.testing.expectError;
    try expect_error(error.NoRoomForVideo, right.copy(null, &bytes));

    var wrong = right;
    wrong.what.bgra.bytes = pixels[0..15];
    try expect_error(error.WrongVideoFrame, wrong.copy(room, &bytes));
    wrong.what.bgra = .{ .bytes = &pixels, .row_bytes = 7 };
    try expect_error(error.WrongVideoFrame, wrong.copy(room, &bytes));
    // So long that counting its rows would start again from zero.
    wrong.what.bgra = .{ .bytes = &pixels, .row_bytes = std.math.maxInt(u32) };
    try expect_error(error.WrongVideoFrame, wrong.copy(room, &bytes));
    wrong = right;
    wrong.width = 0;
    try expect_error(error.WrongVideoFrame, wrong.copy(room, &bytes));
    wrong = right;
    wrong.width = 3;
    try expect_error(error.NoRoomForVideo, wrong.copy(room, &bytes));
    wrong = right;
    wrong.what = .{ .nv12 = .{ .light = right.what.bgra, .color = right.what.bgra } };
    try expect_error(error.NoRoomForVideo, wrong.copy(room, &bytes));
}
