//! A picture that moves, of a GIF or a WebP file: one frame at a time over the last one. The file
//! stays in memory, and nothing of the frames that are not seen.

const std = @import("std");
const stdx = @import("stdx");
const gif = @import("gif.zig");
const png = @import("png.zig");
const webp = @import("webp.zig");
const assert = stdx.assert;

pub const Error = error{ Damaged, TooLarge, Unsupported, NoRoom };

/// Browsers show for a tenth of a second the frames that say less than this, because old programs
/// wrote any number there.
const milliseconds_min = 11;
const milliseconds_usual = 100;

const Box = struct { x: u32 = 0, y: u32 = 0, width: u32 = 0, height: u32 = 0 };

/// It only has numbers, so the file may move in memory between one frame and the next.
pub const Movie = struct {
    kind: enum { gif, webp },
    width: u32,
    height: u32,
    /// Where the first frame is in the file, and the next one.
    start: u64,
    at: u64,
    /// How many times it is still seen. Null is for ever.
    times_left: ?u32,
    /// What has to be done with the last frame before the next one, and where it is.
    after: gif.After = .stays,
    box: Box = .{},
    /// How many were painted this time.
    frame_count: u32 = 0,

    /// Null for a file with one frame, which is a picture like any other, and for another kind.
    pub fn init(bytes: []const u8) Error!?Movie {
        if (gif.is_likely(bytes)) return init_gif(bytes);
        if (!webp.is_likely(bytes)) return null;
        const header = try header_of(bytes);
        const movement = header.movement orelse return null;
        return .{
            .kind = .webp,
            .width = header.width,
            .height = header.height,
            .start = movement.start,
            .at = movement.start,
            .times_left = if (movement.times == 0) null else movement.times,
        };
    }

    fn init_gif(bytes: []const u8) Error!?Movie {
        const header = gif.read_header(bytes) catch |failure| return switch (failure) {
            error.TooLarge => error.TooLarge,
            error.NotGif, error.Damaged => error.Damaged,
        };
        var at = header.start;
        _ = try next_gif(bytes, &at, &header);
        const second = next_gif(bytes, &at, &header) catch null;
        if (second == null) return null;
        return .{
            .kind = .gif,
            .width = header.width,
            .height = header.height,
            .start = header.start,
            .at = header.start,
            .times_left = if (header.times == 0) null else header.times,
        };
    }

    fn next_gif(bytes: []const u8, at: *u64, header: *const gif.Header) Error!?gif.Frame {
        return gif.next_frame(bytes, at, header) catch return error.Damaged;
    }

    fn header_of(bytes: []const u8) Error!webp.Header {
        return webp.read_header(bytes) catch |failure| switch (failure) {
            error.NotWebp => unreachable,
            else => |other| return other,
        };
    }

    /// Of `canvas`, and of `behind`.
    pub fn canvas_size(movie: *const Movie) usize {
        return @as(usize, movie.width) * movie.height * 4;
    }

    /// Where a frame is read before it goes over the others.
    pub fn room_size(movie: *const Movie) usize {
        if (movie.kind == .gif) return 0;
        // No frame is larger than the canvas.
        return webp.room_size_max(movie.width, movie.height) + movie.canvas_size();
    }

    /// Paints the next frame, whose colors are multiplied by their alpha, and returns for how many
    /// milliseconds it is seen. Null after the last one, and then nothing changes. A damaged frame
    /// changes nothing of the canvas either: the one before it is still whole.
    ///
    /// `behind` keeps what is under a frame that will be taken away. Both must be as they were
    /// left.
    pub fn step(
        movie: *Movie,
        bytes: []const u8,
        canvas: []u8,
        behind: []u8,
        room: []u8,
    ) Error!?u32 {
        assert(canvas.len == movie.canvas_size() and behind.len == canvas.len);
        // Once for this time, and once more for the first one of the next.
        for (0..2) |_| {
            const said = switch (movie.kind) {
                .gif => try movie.step_gif(bytes, canvas, behind),
                .webp => try movie.step_webp(bytes, canvas, behind, room),
            };
            if (said) |milliseconds| {
                movie.frame_count += 1;
                if (milliseconds < milliseconds_min) return milliseconds_usual;
                return milliseconds;
            }
            if (movie.frame_count == 0) return error.Damaged;
            if (movie.times_left) |*times| {
                if (times.* <= 1) return null;
                times.* -= 1;
            }
            movie.at = movie.start;
            movie.frame_count = 0;
        }
        return error.Damaged;
    }

    /// Leaves the canvas as the last frame says, and remembers this one.
    fn prepare(movie: *Movie, canvas: []u8, behind: []u8, box: Box, after: gif.After) void {
        if (movie.frame_count == 0) {
            @memset(canvas, 0);
        } else switch (movie.after) {
            .stays => {},
            .is_cleared => movie.each_row(movie.box, canvas, null),
            .goes_back => movie.each_row(movie.box, canvas, behind),
        }
        movie.box = box;
        movie.after = after;
        if (after == .goes_back) movie.each_row(box, behind, canvas);
    }

    /// Clears a box, or copies it from another canvas.
    fn each_row(movie: *const Movie, box: Box, target: []u8, source: ?[]const u8) void {
        const width = @min(box.width, movie.width -| box.x) * 4;
        const bottom = @min(movie.height, box.y + box.height);
        for (@min(box.y, bottom)..bottom) |y| {
            const start = (y * movie.width + box.x) * 4;
            // Out of it on the right.
            if (width == 0) return;
            const row = target[start..][0..width];
            if (source) |other| @memcpy(row, other[start..][0..width]) else @memset(row, 0);
        }
    }

    fn step_gif(movie: *Movie, bytes: []const u8, canvas: []u8, behind: []u8) Error!?u32 {
        const header = gif.read_header(bytes) catch |failure| return switch (failure) {
            error.TooLarge => error.TooLarge,
            error.NotGif, error.Damaged => error.Damaged,
        };
        const frame = try next_gif(bytes, &movie.at, &header) orelse return null;
        // Before anything changes. Who shows this frame may have drawn only a part of it.
        gif.check(&frame) catch return error.Damaged;
        const box: Box = .{
            .x = frame.x,
            .y = frame.y,
            .width = frame.width,
            .height = frame.height,
        };
        movie.prepare(canvas, behind, box, frame.after);
        // It has no colors that are half clear, so they are already multiplied.
        gif.paint(&frame, &header, canvas) catch unreachable;
        return frame.milliseconds;
    }

    fn step_webp(
        movie: *Movie,
        bytes: []const u8,
        canvas: []u8,
        behind: []u8,
        room: []u8,
    ) Error!?u32 {
        const header = try header_of(bytes);
        const found = webp.next_frame(bytes, &movie.at, &header) catch |failure| switch (failure) {
            error.NotWebp => unreachable,
            else => |other| return other,
        };
        const frame = found orelse return null;
        const size = @as(usize, frame.width) * frame.height * 4;
        if (room.len < size) return error.NoRoom;
        const pixels = room[0..size];
        webp.decode(&frame, room[size..], &.{
            .pixels = pixels,
            .width = frame.width,
            .height = frame.height,
        }, .none) catch |failure| switch (failure) {
            error.NotWebp => unreachable,
            else => |other| return other,
        };
        png.premultiply(pixels);
        movie.prepare(canvas, behind, .{
            .x = frame.x,
            .y = frame.y,
            .width = frame.width,
            .height = frame.height,
        }, if (frame.is_cleared) .is_cleared else .stays);
        const stride = @as(usize, frame.width) * 4;
        for (0..frame.height) |y| {
            const start = ((frame.y + y) * movie.width + frame.x) * 4;
            const row = canvas[start..][0..stride];
            const above = pixels[y * stride ..][0..stride];
            if (frame.is_over) put_over(row, above) else @memcpy(row, above);
        }
        return frame.milliseconds;
    }
};

fn put_over(row: []u8, above: []const u8) void {
    var at: usize = 0;
    while (at < row.len) : (at += 4) {
        const rest = 255 - @as(u32, above[at + 3]);
        for (row[at..][0..4], above[at..][0..4]) |*under, over| {
            under.* = @intCast(@min(255, over + (under.* * rest + 127) / 255));
        }
    }
}

test "movie: a damaged frame of a GIF leaves the one before it as it was" {
    // Two by two: a red frame that is cleared after it, and then one that has a right pixel, a blue
    // one, before a code that nobody has said.
    const file = "GIF89a\x02\x00\x02\x00\x80\x00\x00\xff\x00\x00\x00\x00\xff" ++
        "!\xf9\x04\x08\x05\x00\x00\x00,\x00\x00\x00\x00\x02\x00\x02\x00\x00\x02\x02\x04\x00\x00" ++
        "!\xf9\x04\x00\x05\x00\x00\x00,\x00\x00\x00\x00\x02\x00\x02\x00\x00\x02\x02\xcc\x01\x00;";
    var movie = (try Movie.init(file)).?;
    var canvas: [16]u8 = undefined;
    var behind: [16]u8 = undefined;
    try std.testing.expectEqual(50, try movie.step(file, &canvas, &behind, &.{}));
    const red: [4][4]u8 = @splat(.{ 255, 0, 0, 255 });
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&red), &canvas);
    try std.testing.expectError(error.Damaged, movie.step(file, &canvas, &behind, &.{}));
    try std.testing.expectEqual(1, movie.frame_count);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&red), &canvas);
}
