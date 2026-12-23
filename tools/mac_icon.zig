//! The icon of the bundles that `mac_app` makes: three boxes that float one over the other, as what
//! gpuzi draws. It is drawn from its shapes at each size, so no picture is kept anywhere.

const std = @import("std");
const png = @import("png");

const Color = [4]f32;

/// A box with round corners, in parts of the side of the icon.
const Shape = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    radius: f32,
    /// At its top and at its bottom.
    top: Color,
    bottom: Color,
    /// How far its edge fades. Zero for a clean one.
    blur: f32 = 0,
};

/// From the back to the front. The first one leaves the margin that the icons of a Mac have.
const shapes = [_]Shape{
    .{
        .x = 0.098,
        .y = 0.098,
        .width = 0.804,
        .height = 0.804,
        .radius = 0.18,
        .top = .{ 0.20, 0.23, 0.42, 1 },
        .bottom = .{ 0.08, 0.09, 0.18, 1 },
    },
    .{
        .x = 0.21,
        .y = 0.24,
        .width = 0.40,
        .height = 0.30,
        .radius = 0.055,
        .top = .{ 0.36, 0.42, 0.70, 1 },
        .bottom = .{ 0.28, 0.33, 0.58, 1 },
    },
    shadow_of(0.31, 0.35, 0.40, 0.30),
    .{
        .x = 0.31,
        .y = 0.35,
        .width = 0.40,
        .height = 0.30,
        .radius = 0.055,
        .top = .{ 0.35, 0.80, 0.78, 1 },
        .bottom = .{ 0.20, 0.62, 0.66, 1 },
    },
    shadow_of(0.41, 0.46, 0.40, 0.30),
    .{
        .x = 0.41,
        .y = 0.46,
        .width = 0.40,
        .height = 0.30,
        .radius = 0.055,
        .top = .{ 1.00, 0.80, 0.45, 1 },
        .bottom = .{ 0.97, 0.60, 0.33, 1 },
    },
};

fn shadow_of(x: f32, y: f32, width: f32, height: f32) Shape {
    const dark: Color = .{ 0, 0, 0, 0.45 };
    return .{
        .x = x,
        .y = y + 0.012,
        .width = width,
        .height = height,
        .radius = 0.055,
        .top = dark,
        .bottom = dark,
        .blur = 0.05,
    };
}

/// The name that the format gives to each size in pixels. Some sizes have two: as they are, and as
/// a smaller one for a sharp screen.
const Entry = struct { name: *const [4]u8, side: u32 };
const entries = [_]Entry{
    .{ .name = "ic11", .side = 32 },  .{ .name = "ic12", .side = 64 },
    .{ .name = "ic07", .side = 128 }, .{ .name = "ic13", .side = 256 },
    .{ .name = "ic08", .side = 256 }, .{ .name = "ic14", .side = 512 },
    .{ .name = "ic09", .side = 512 }, .{ .name = "ic10", .side = 1_024 },
};

/// An `icns`: a name and a size, and then the same for each picture, which is a PNG.
pub fn create(arena: std.mem.Allocator) ![]const u8 {
    var file: std.Io.Writer.Allocating = .init(arena);
    var last_side: u32 = 0;
    var picture: []const u8 = "";
    try file.writer.writeAll("icns" ++ "\x00\x00\x00\x00");
    for (entries) |entry| {
        if (entry.side != last_side) picture = try png.encode(arena, .{
            .width = entry.side,
            .height = entry.side,
            .pixels = try draw(arena, entry.side),
        });
        last_side = entry.side;
        try file.writer.writeAll(entry.name);
        try file.writer.writeInt(u32, @intCast(picture.len + 8), .big);
        try file.writer.writeAll(picture);
    }
    const bytes = file.written();
    std.mem.writeInt(u32, bytes[4..8], @intCast(bytes.len), .big);
    return bytes;
}

fn draw(arena: std.mem.Allocator, side: u32) ![]const u8 {
    const pixels = try arena.alloc(u8, side * side * 4);
    const unit = 1 / @as(f32, @floatFromInt(side));
    for (0..side) |row| for (0..side) |column| {
        const x = (@as(f32, @floatFromInt(column)) + 0.5) * unit;
        const y = (@as(f32, @floatFromInt(row)) + 0.5) * unit;
        const color = color_at(x, y, unit);
        for (pixels[(row * side + column) * 4 ..][0..4], color) |*byte, part| {
            byte.* = @intFromFloat(@round(std.math.clamp(part, 0, 1) * 255));
        }
    };
    return pixels;
}

/// Not multiplied by how solid it is, as a PNG wants it.
fn color_at(x: f32, y: f32, unit: f32) Color {
    var color: Color = .{ 0, 0, 0, 0 };
    for (shapes) |shape| {
        const fade = @max(unit, shape.blur);
        const covered = std.math.clamp(0.5 - distance(shape, x, y) / fade, 0, 1);
        const down = std.math.clamp((y - shape.y) / shape.height, 0, 1);
        const alpha = covered * shape.top[3];
        const both = alpha + color[3] * (1 - alpha);
        if (both == 0) continue;
        for (color[0..3], shape.top[0..3], shape.bottom[0..3]) |*part, top, bottom| {
            const over = top + (bottom - top) * down;
            part.* = (over * alpha + part.* * color[3] * (1 - alpha)) / both;
        }
        color[3] = both;
    }
    return color;
}

/// From the edge of a box with round corners. Negative inside.
fn distance(shape: Shape, x: f32, y: f32) f32 {
    const from_x = @abs(x - shape.x - shape.width / 2) - shape.width / 2 + shape.radius;
    const from_y = @abs(y - shape.y - shape.height / 2) - shape.height / 2 + shape.radius;
    const outside = std.math.hypot(@max(from_x, 0), @max(from_y, 0));
    return outside + @min(@max(from_x, from_y), 0) - shape.radius;
}

test "mac icon: every size is there, whole, and its corners are clear" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const bytes = try create(arena.allocator());
    try std.testing.expectEqualStrings("icns", bytes[0..4]);
    try std.testing.expectEqual(bytes.len, std.mem.readInt(u32, bytes[4..8], .big));
    var at: usize = 8;
    for (entries) |entry| {
        try std.testing.expectEqualStrings(entry.name, bytes[at..][0..4]);
        const size = std.mem.readInt(u32, bytes[at + 4 ..][0..4], .big);
        const image = try png.decode(arena.allocator(), bytes[at + 8 .. at + size]);
        try std.testing.expectEqual(entry.side, image.width);
        try std.testing.expectEqual(entry.side, image.height);
        try std.testing.expectEqual(0, image.pixels[3]);
        const middle = (entry.side / 2 * entry.side + entry.side / 2) * 4;
        try std.testing.expectEqual(255, image.pixels[middle + 3]);
        at += size;
    }
    try std.testing.expectEqual(bytes.len, at);
}
