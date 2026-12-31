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
    var done: u32 = 0;
    while (done < part.width) {
        var columns: Columns = .{};
        while (done + columns.count < part.width) {
            const across = part.x + done + columns.count;
            if (!columns.add(.of(covered(across, target.width, reach[0]), source.width))) break;
        }
        // One pixel of so many of the source that they have no room.
        const is_alone = columns.count == 0;
        for (0..part.height) |row| {
            const down = part.y + @as(u32, @intCast(row));
            const vertical: Reach = .of(covered(down, target.height, reach[1]), source.height);
            const pixels = target.pixels[(row * part.width + done) * 4 ..];
            if (is_alone) {
                const horizontal: Reach = .of(
                    covered(part.x + done, target.width, reach[0]),
                    source.width,
                );
                pixels[0..4].* = in_order(source.order, average(source, vertical, horizontal));
            } else columns.write(source, vertical, pixels[0 .. columns.count * 4]);
        }
        done += @max(columns.count, 1);
    }
}

/// Some columns of the target that are next to each other. For each of its rows, the rows of the
/// source that it covers become one, and then each pixel is made of that one.
const Columns = struct {
    list: [columns_max]Reach = undefined,
    count: u32 = 0,

    const columns_max = 128;
    /// Pixels of the source that all of them cover.
    const room = 1_024;
    const at_once = 8;
    const Line = @Vector(at_once * 4, f32);

    /// False when there is no more room.
    fn add(columns: *Columns, column: Reach) bool {
        if (columns.count == columns_max) return false;
        const first = if (columns.count == 0) column.first else columns.list[0].first;
        if (column.end - first > room) return false;
        columns.list[columns.count] = column;
        columns.count += 1;
        return true;
    }

    fn write(columns: *const Columns, source: Source, vertical: Reach, pixels: []u8) void {
        var line: [room]Color = undefined;
        const list = columns.list[0..columns.count];
        const first = list[0].first;
        join_rows(source, vertical, first, line[0 .. list[list.len - 1].end - first]);
        for (list, 0..) |*column, index| {
            var sum = line[column.first - first] * @as(Color, @splat(column.at_first));
            if (column.end - column.first > 1) {
                for (line[column.first + 1 - first .. column.end - 1 - first]) |whole| sum += whole;
                sum += line[column.end - 1 - first] * @as(Color, @splat(column.at_last));
            }
            const color = sum * @as(Color, @splat(column.share * vertical.share));
            pixels[index * 4 ..][0..4].* = in_order(source.order, color);
        }
    }

    /// `line` starts at the pixel `first` of the source.
    fn join_rows(source: Source, vertical: Reach, first: u32, line: []Color) void {
        for (vertical.first..vertical.end) |row| {
            const bytes = source.bytes[row * source.pitch + first * 4 ..][0 .. line.len * 4];
            const weight = vertical.weight(row);
            const is_first = row == vertical.first;
            var index: usize = 0;
            while (index + at_once <= line.len) : (index += at_once) {
                const some: @Vector(at_once * 4, u8) = bytes[index * 4 ..][0 .. at_once * 4].*;
                const added = @as(Line, @floatFromInt(some)) * @as(Line, @splat(weight));
                const place: *[at_once * 4]f32 = @ptrCast(line[index..][0..at_once]);
                place.* = if (is_first) added else @as(Line, place.*) + added;
            }
            for (line[index..], index..) |*color, column| {
                const pixel: @Vector(4, u8) = bytes[column * 4 ..][0..4].*;
                const added = @as(Color, @floatFromInt(pixel)) * @as(Color, @splat(weight));
                color.* = if (is_first) added else color.* + added;
            }
        }
    }
};

/// What a pixel of the target covers of the source, in one direction. All of each one between the
/// first and the last.
const Reach = struct {
    first: u32,
    end: u32,
    at_first: f32,
    at_last: f32,
    /// One divided by all that it covers. Zero when that is nothing.
    share: f32,

    fn of(span: Span, count: u32) Reach {
        const first: u32 = @min(@as(u32, @intFromFloat(span.from)), count - 1);
        const wanted: u32 = @min(@as(u32, @intFromFloat(@ceil(span.to))), count);
        const end = @max(wanted, first + 1);
        const at_first = shared(span, first);
        const at_last = shared(span, end - 1);
        const whole: f32 = @floatFromInt(end - first -| 2);
        const total = if (end - first == 1) at_first else at_first + whole + at_last;
        return .{
            .first = first,
            .end = end,
            .at_first = at_first,
            .at_last = at_last,
            .share = if (total > 0) 1 / total else 0,
        };
    }

    fn weight(reach: Reach, index: usize) f32 {
        if (index == reach.first) return reach.at_first;
        return if (index == reach.end - 1) reach.at_last else 1;
    }
};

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

fn average(source: Source, vertical: Reach, horizontal: Reach) Color {
    var sum: Color = @splat(0);
    for (vertical.first..vertical.end) |row| {
        const line = source.bytes[row * source.pitch ..];
        var across: Color = @splat(0);
        for (horizontal.first..horizontal.end) |column| {
            const pixel: @Vector(4, u8) = line[column * 4 ..][0..4].*;
            const color: Color = @floatFromInt(pixel);
            across += color * @as(Color, @splat(horizontal.weight(column)));
        }
        sum += across * @as(Color, @splat(vertical.weight(row)));
    }
    return sum * @as(Color, @splat(vertical.share * horizontal.share));
}

/// How much of a pixel is inside the span.
fn shared(span: Span, index: usize) f32 {
    const from: f32 = @floatFromInt(index);
    return @max(0, @min(span.to, from + 1) - @max(span.from, from));
}

fn in_order(order: @FieldType(Source, "order"), color: Color) [4]u8 {
    // Cut after adding a half, which is much faster than rounding.
    const near = @min(@max(color, @as(Color, @splat(0))), @as(Color, @splat(255)));
    const whole: @Vector(4, u8) = @intFromFloat(near + @as(Color, @splat(0.5)));
    return switch (order) {
        .bgra => @shuffle(u8, whole, undefined, [4]i32{ 2, 1, 0, 3 }),
        .rgba => whole,
    };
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

/// What a pixel covers of a row of the source, slowly and exactly.
fn exact(bytes: []const u8, from: f64, to: f64, channel: usize) f64 {
    var sum: f64 = 0;
    for (0..bytes.len / 4) |index| {
        const start: f64 = @floatFromInt(index);
        const inside = @min(to, start + 1) - @max(from, start);
        if (inside > 0) sum += inside * @as(f64, @floatFromInt(bytes[index * 4 + channel]));
    }
    return sum / (to - from);
}

test "pictures: each pixel is the average of what it covers, however much that is" {
    // The first ones cover more than what has room at once.
    const width = 3 * Columns.room;
    var bytes: [width * 4]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index *% 151 >> 3);
    const source: Source = .{
        .bytes = &bytes,
        .pitch = width * 4,
        .width = width,
        .height = 1,
        .order = .rgba,
    };
    for ([_]u32{ 1, 2, 3, 4, 7, 200 }) |across| {
        var pixels: [200 * 4]u8 = undefined;
        resize(source, .{ .pixels = &pixels, .width = across, .height = 1 });
        const step = @as(f64, width) / @as(f64, @floatFromInt(across));
        for (0..across) |column| for (0..4) |channel| {
            const from = @as(f64, @floatFromInt(column)) * step;
            const expected = exact(&bytes, from, from + step, channel);
            const found: f64 = @floatFromInt(pixels[column * 4 + channel]);
            try std.testing.expectApproxEqAbs(expected, found, 0.51);
        };
    }
}
