//! Makes the picture of an emoji as large as the letters around it.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

/// As FreeType gives it: blue, green, red and alpha, with the colors multiplied by the alpha.
pub const Source = struct { bytes: []const u8, pitch: u32, width: u32, height: u32 };

/// Red, green, blue and alpha, with straight alpha and no empty bytes between rows.
pub const Target = struct { pixels: []u8, width: u32, height: u32 };

/// Each pixel is the average of the part of the source that it covers. That is right to make a
/// picture smaller, which is what happens: fonts have them larger than a text. Made larger, it
/// shows its squares.
pub fn resize(source: Source, target: Target) void {
    assert(source.width > 0);
    assert(source.height > 0);
    assert(source.pitch >= source.width * 4);
    assert(target.width > 0);
    assert(target.height > 0);
    assert(target.pixels.len >= target.width * target.height * 4);
    for (0..target.height) |row| {
        const vertical = covered(@intCast(row), target.height, source.height);
        for (0..target.width) |column| {
            const horizontal = covered(@intCast(column), target.width, source.width);
            const color = average(source, vertical, horizontal);
            target.pixels[(row * target.width + column) * 4 ..][0..4].* = straight(color);
        }
    }
}

/// Part of a row or of a column, in pixels of the source.
const Span = struct { from: f32, to: f32 };

fn covered(index: u32, count_target: u32, count_source: u32) Span {
    const step = @as(f32, @floatFromInt(count_source)) / @as(f32, @floatFromInt(count_target));
    const from = @as(f32, @floatFromInt(index)) * step;
    return .{ .from = from, .to = @min(from + step, @as(f32, @floatFromInt(count_source))) };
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

fn straight(color: Color) [4]u8 {
    const alpha = color[3];
    if (alpha < 0.5) return @splat(0);
    const scale = 255 / alpha;
    return .{
        to_byte(color[2] * scale),
        to_byte(color[1] * scale),
        to_byte(color[0] * scale),
        to_byte(alpha),
    };
}

fn to_byte(value: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(value, 0, 255)));
}

test "pictures: the same size only changes the order of the colors and the alpha" {
    const bytes = [_]u8{ 10, 20, 30, 255, 0, 0, 100, 128, 9, 9, 9, 9 };
    var pixels: [8]u8 = undefined;
    // The last four bytes of the row are not part of the picture.
    resize(
        .{ .bytes = &bytes, .pitch = 12, .width = 2, .height = 1 },
        .{ .pixels = &pixels, .width = 2, .height = 1 },
    );
    try std.testing.expectEqualSlices(u8, &.{ 30, 20, 10, 255, 199, 0, 0, 128 }, &pixels);
}

test "pictures: half the size is the average, and what is transparent gives no color" {
    const bytes = [_]u8{ 0, 0, 200, 255, 0, 0, 100, 255, 0, 0, 0, 0, 0, 0, 0, 0 };
    var pixels: [4]u8 = undefined;
    resize(
        .{ .bytes = &bytes, .pitch = 8, .width = 2, .height = 2 },
        .{ .pixels = &pixels, .width = 1, .height = 1 },
    );
    try std.testing.expectEqualSlices(u8, &.{ 150, 0, 0, 128 }, &pixels);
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
