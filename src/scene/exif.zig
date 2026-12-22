//! What a camera says of a photo besides its pixels. Only how it was held matters to show it.

const std = @import("std");

/// How the pixels of a file have to be turned to be seen as it was taken. The numbers are the ones
/// of the format.
pub const Orientation = enum(u4) {
    upright = 1,
    mirrored = 2,
    upside_down = 3,
    upside_down_mirrored = 4,
    left_mirrored = 5,
    /// Its top is on the right side of the file.
    right = 6,
    right_mirrored = 7,
    left = 8,

    /// Whether the width is seen as the height.
    pub fn swaps_sides(orientation: Orientation) bool {
        return @backingInt(orientation) >= 5;
    }

    /// Where the pixel of a file is seen, when the file measures `width` and `height`.
    pub fn place(orientation: Orientation, x: u32, y: u32, width: u32, height: u32) [2]u32 {
        const right_x = width - 1 - x;
        const bottom_y = height - 1 - y;
        return switch (orientation) {
            .upright => .{ x, y },
            .mirrored => .{ right_x, y },
            .upside_down => .{ right_x, bottom_y },
            .upside_down_mirrored => .{ x, bottom_y },
            .left_mirrored => .{ y, x },
            .right => .{ bottom_y, x },
            .right_mirrored => .{ bottom_y, right_x },
            .left => .{ y, right_x },
        };
    }
};

/// From the data of a TIFF, which is how it is kept. What is wrong or missing is upright: it is no
/// reason not to show a photo.
pub fn orientation_of(data: []const u8) Orientation {
    if (data.len < 8) return .upright;
    const order: std.builtin.Endian = if (std.mem.startsWith(u8, data, "II*\x00"))
        .little
    else if (std.mem.startsWith(u8, data, "MM\x00*"))
        .big
    else
        return .upright;
    const start = std.mem.readInt(u32, data[4..8], order);
    if (start > data.len or data.len - start < 2) return .upright;
    const list = data[start..];
    const count = std.mem.readInt(u16, list[0..2], order);
    for (0..count) |index| {
        const at = 2 + index * 12;
        if (at + 12 > list.len) return .upright;
        const entry = list[at..][0..12];
        if (std.mem.readInt(u16, entry[0..2], order) != 0x0112) continue;
        // One number of 16 bits.
        if (std.mem.readInt(u16, entry[2..4], order) != 3) return .upright;
        const value = std.mem.readInt(u16, entry[8..10], order);
        if (value < 1 or value > 8) return .upright;
        return @fromBackingInt(@as(u4, @intCast(value)));
    }
    return .upright;
}

test "exif: the orientation is found in both orders, and damage is upright" {
    const big = "MM\x00*\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06\x00\x00";
    try std.testing.expectEqual(.right, orientation_of(big));
    const little = "II*\x00\x08\x00\x00\x00\x01\x00" ++
        "\x12\x01\x03\x00\x01\x00\x00\x00\x03\x00\x00\x00";
    try std.testing.expectEqual(.upside_down, orientation_of(little));
    for (0..big.len) |size| _ = orientation_of(big[0..size]);
    try std.testing.expectEqual(.upright, orientation_of("MM\x00*\xff\xff\xff\xff"));
}

test "exif: every corner goes to its place" {
    // A file of 3 x 2 whose corner is seen in each one of the four.
    const Case = struct { Orientation, [2]u32 };
    const cases = [_]Case{
        .{ .upright, .{ 0, 0 } },        .{ .mirrored, .{ 2, 0 } },
        .{ .upside_down, .{ 2, 1 } },    .{ .upside_down_mirrored, .{ 0, 1 } },
        .{ .left_mirrored, .{ 0, 0 } },  .{ .right, .{ 1, 0 } },
        .{ .right_mirrored, .{ 1, 2 } }, .{ .left, .{ 0, 2 } },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], case[0].place(0, 0, 3, 2));
}
