//! Makes the picture of an emoji as large as the letters around it.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// With the colors multiplied by the alpha: blue, green, red and alpha as FreeType gives it, or in
/// the order of the target, as an image of the app.
pub const Source = struct {
    bytes: []const u8,
    pitch: u32,
    width: u32,
    height: u32,
    order: enum { bgra, rgba } = .bgra,
    /// How much of the picture it has, when its last row and column are only a part of a pixel, as
    /// in a copy that was made smaller. Null for all of it.
    reach: ?[2]f32 = null,
};

/// Red, green, blue and alpha, also with the colors multiplied, and no empty bytes between rows.
pub const Target = struct {
    pixels: []u8,
    width: u32,
    height: u32,
    /// Only this part of it, which is then all that `pixels` has.
    part: ?Part = null,

    pub const Part = struct { x: u32, y: u32, width: u32, height: u32 };
};

/// Each pixel is the average of the part of the source that it covers. Of a picture that is made
/// larger, it covers as much as one pixel of the source around its middle, so that it goes from
/// one to the next in a straight line and does not show its squares.
pub fn resize(source: Source, target: Target) void {
    assert(source.width > 0);
    assert(source.height > 0);
    assert(source.pitch >= source.width * 4);
    assert(target.width > 0);
    assert(target.height > 0);
    const part: Target.Part = target.part orelse
        .{ .x = 0, .y = 0, .width = target.width, .height = target.height };
    assert(part.x + part.width <= target.width and part.y + part.height <= target.height);
    assert(target.pixels.len >= part.width * part.height * 4);
    const reach = source.reach orelse
        .{ @as(f32, @floatFromInt(source.width)), @as(f32, @floatFromInt(source.height)) };
    for (0..part.height) |row| {
        const vertical = covered(part.y + @as(u32, @intCast(row)), target.height, reach[1]);
        for (0..part.width) |column| {
            const across = part.x + @as(u32, @intCast(column));
            const horizontal = covered(across, target.width, reach[0]);
            const color = average(source, vertical, horizontal);
            const bytes = switch (source.order) {
                .bgra => reordered(color),
                .rgba => in_order(color),
            };
            target.pixels[(row * part.width + column) * 4 ..][0..4].* = bytes;
        }
    }
}

/// Part of a row or of a column, in pixels of the source.
const Span = struct { from: f32, to: f32 };

fn covered(index: u32, count_target: u32, end: f32) Span {
    const step = end / @as(f32, @floatFromInt(count_target));
    const from = @as(f32, @floatFromInt(index)) * step;
    if (step >= 1) return .{ .from = from, .to = @min(from + step, end) };
    const middle = from + step / 2;
    return .{ .from = @max(middle - 0.5, 0), .to = @min(middle + 0.5, end) };
}

const Color = @Vector(4, f32);

fn average(source: Source, vertical: Span, horizontal: Span) Color {
    var sum: Color = @splat(0);
    var total: f32 = 0;
    const rows = pixels_of(vertical, source.height);
    const columns = pixels_of(horizontal, source.width);
    for (rows.first..rows.end) |row| {
        const line = source.bytes[row * source.pitch ..];
        const weight_row = shared(vertical, row);
        for (columns.first..columns.end) |column| {
            const weight = weight_row * shared(horizontal, column);
            const pixel: @Vector(4, u8) = line[column * 4 ..][0..4].*;
            sum += @as(Color, @floatFromInt(pixel)) * @as(Color, @splat(weight));
            total += weight;
        }
    }
    return if (total > 0) sum / @as(Color, @splat(total)) else @splat(0);
}

fn pixels_of(span: Span, count: u32) struct { first: u32, end: u32 } {
    const first: u32 = @min(@as(u32, @intFromFloat(span.from)), count - 1);
    const end: u32 = @min(@as(u32, @intFromFloat(@ceil(span.to))), count);
    return .{ .first = first, .end = @max(end, first + 1) };
}

/// How much of a pixel is inside the span.
fn shared(span: Span, index: usize) f32 {
    const from: f32 = @floatFromInt(index);
    return @max(0, @min(span.to, from + 1) - @max(span.from, from));
}

fn reordered(color: Color) [4]u8 {
    return .{ to_byte(color[2]), to_byte(color[1]), to_byte(color[0]), to_byte(color[3]) };
}

fn in_order(color: Color) [4]u8 {
    return .{ to_byte(color[0]), to_byte(color[1]), to_byte(color[2]), to_byte(color[3]) };
}

fn to_byte(value: f32) u8 {
    // Cut after adding a half, which is much faster than rounding.
    return @intFromFloat(std.math.clamp(value, 0, 255) + 0.5);
}

test "pictures: the same size only changes the order of the colors" {
    const bytes = [_]u8{ 10, 20, 30, 255, 0, 0, 100, 128, 9, 9, 9, 9 };
    var pixels: [8]u8 = undefined;
    // The last four bytes of the row are not part of the picture.
    resize(
        .{ .bytes = &bytes, .pitch = 12, .width = 2, .height = 1 },
        .{ .pixels = &pixels, .width = 2, .height = 1 },
    );
    try std.testing.expectEqualSlices(u8, &.{ 30, 20, 10, 255, 100, 0, 0, 128 }, &pixels);
}

test "pictures: half the size is the average, and what is transparent gives no color" {
    const bytes = [_]u8{ 0, 0, 200, 255, 0, 0, 100, 255, 0, 0, 0, 0, 0, 0, 0, 0 };
    var pixels: [4]u8 = undefined;
    resize(
        .{ .bytes = &bytes, .pitch = 8, .width = 2, .height = 2 },
        .{ .pixels = &pixels, .width = 1, .height = 1 },
    );
    try std.testing.expectEqualSlices(u8, &.{ 75, 0, 0, 128 }, &pixels);
}

test "pictures: a larger one goes from each color to the next in a straight line" {
    const bytes = [_]u8{ 0, 0, 0, 255, 80, 160, 240, 255 };
    var pixels: [8 * 4]u8 = undefined;
    resize(
        .{ .bytes = &bytes, .pitch = 8, .width = 2, .height = 1, .order = .rgba },
        .{ .pixels = &pixels, .width = 8, .height = 1 },
    );
    // Up to the middle of a pixel of the source there is nothing to go from.
    const reds = [_]u8{ 0, 0, 10, 30, 50, 70, 80, 80 };
    for (reds, 0..) |red, index| {
        const expected = [4]u8{ red, 2 * red, 3 * red, 255 };
        try std.testing.expectEqualSlices(u8, &expected, pixels[index * 4 ..][0..4]);
    }
}

test "pictures: the parts of one are the same as the whole" {
    var bytes: [9 * 7 * 4]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index * 37);
    const source: Source = .{ .bytes = &bytes, .pitch = 36, .width = 9, .height = 7 };
    var whole: [5 * 4 * 4]u8 = undefined;
    resize(source, .{ .pixels = &whole, .width = 5, .height = 4 });
    var piece: [2 * 3 * 4]u8 = undefined;
    const part: Target.Part = .{ .x = 3, .y = 1, .width = 2, .height = 3 };
    resize(source, .{ .pixels = &piece, .width = 5, .height = 4, .part = part });
    for (0..3) |row| {
        const expected = whole[((row + 1) * 5 + 3) * 4 ..][0..8];
        try std.testing.expectEqualSlices(u8, expected, piece[row * 8 ..][0..8]);
    }
}

test "pictures: a plain color stays the same at every size" {
    const bytes: [5 * 7 * 4]u8 = @splat(255);
    var pixels: [12 * 12 * 4]u8 = undefined;
    for (1..13) |width| {
        for (1..13) |height| {
            resize(
                .{ .bytes = &bytes, .pitch = 20, .width = 5, .height = 7 },
                .{ .pixels = &pixels, .width = @intCast(width), .height = @intCast(height) },
            );
            for (pixels[0 .. width * height * 4]) |byte| try std.testing.expectEqual(255, byte);
        }
    }
}

test "pictures: one already in order keeps it, and four pixels make one of their average" {
    const bytes = [_]u8{ 0, 40, 80, 255, 40, 80, 120, 255, 80, 120, 160, 255, 120, 160, 200, 255 };
    var pixels: [4]u8 = undefined;
    resize(
        .{ .bytes = &bytes, .pitch = 8, .width = 2, .height = 2, .order = .rgba },
        .{ .pixels = &pixels, .width = 1, .height = 1 },
    );
    try std.testing.expectEqualSlices(u8, &.{ 60, 100, 140, 255 }, &pixels);
}
