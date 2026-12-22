//! Checks the readers of JPEG, WebP and GIF. Each file of `tests/photos` has next to it a PNG with
//! what another program read in it, with the frames of one that moves one below the other. Then
//! thousands of damaged copies are read: each one is refused or gives some pixels, and none may
//! crash, go on for ever or write out of its place.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Movie = scene.Movie;
const photo = scene.photo;
const png = scene.png;

pub const Counts = struct { files: u32 = 0, refused: u32 = 0, read: u32 = 0 };

const file_size_max = 1 << 20;
const changes_per_file = 1_500;
/// Of what a damaged file may ask for. A larger one is left out, as the limits of an app do.
const pixels_max = 1 << 18;
const guard = 64;
const guard_byte = 0xa7;

const Room = struct {
    pixels: []u8,
    behind: []u8,
    room: []u8,

    fn init(arena: std.mem.Allocator) !Room {
        const room: Room = .{
            .pixels = try arena.alloc(u8, pixels_max + guard),
            .behind = try arena.alloc(u8, pixels_max + guard),
            .room = try arena.alloc(u8, 8 * pixels_max + guard),
        };
        for ([_][]u8{ room.pixels, room.behind, room.room }) |part| @memset(part, guard_byte);
        return room;
    }

    /// With the right size for this file, and a guard after it.
    fn take(part: []u8, size: usize) ?[]u8 {
        if (size > part.len - guard) return null;
        @memset(part[size..][0..guard], guard_byte);
        return part[0..size];
    }

    fn check(part: []const u8, size: usize) !void {
        for (part[size..][0..guard]) |byte| if (byte != guard_byte) return error.WroteOutside;
    }
};

pub fn every_file(arena: std.mem.Allocator, io: std.Io, path: []const u8) !Counts {
    var directory = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer directory.close(io);
    const room: Room = try .init(arena);
    var counts: Counts = .{};
    var iterator = directory.iterate();
    while (try iterator.next(io)) |entry| {
        if (std.mem.endsWith(u8, entry.name, ".png")) continue;
        const limit: std.Io.Limit = .limited(file_size_max);
        const bytes = try directory.readFileAlloc(io, entry.name, arena, limit);
        const expected_name = try std.fmt.allocPrint(arena, "{s}.png", .{entry.name});
        const expected_bytes = try directory.readFileAlloc(io, expected_name, arena, limit);
        errdefer std.debug.print("images: {s}\n", .{entry.name});
        const expected = try decode_png(arena, expected_bytes);
        png.premultiply(expected.pixels);
        try check_file(&room, bytes, &expected);
        try damage(arena, &room, bytes, std.hash.Wyhash.hash(0, entry.name), &counts);
        counts.files += 1;
    }
    return counts;
}

fn decode_png(arena: std.mem.Allocator, bytes: []const u8) !png.Image {
    const header = try png.read_header(bytes);
    const room = try arena.alloc(u8, png.room_size(header, bytes.len));
    const pixels = try arena.alloc(u8, png.pixels_size(header));
    return png.decode(bytes, room, pixels);
}

/// How far a byte may be from the one of another program. The format says every number of what has
/// no loss, and only what the colors should be of the rest.
fn difference_max(bytes: []const u8) u32 {
    if (std.mem.startsWith(u8, bytes, "GIF")) return 0;
    if (std.mem.startsWith(u8, bytes, "RIFF")) return 2;
    return 3;
}

fn check_file(room: *const Room, bytes: []const u8, expected: *const png.Image) !void {
    if (try Movie.init(bytes)) |found| {
        var movie = found;
        const size = movie.canvas_size();
        const canvas = room.pixels[0..size];
        const count = expected.pixels.len / size;
        // Again after the last one, when the file says so.
        const times = movie.times_left orelse 1;
        for (0..times * count) |frame| {
            const work = room.room[0..movie.room_size()];
            _ = try movie.step(bytes, canvas, room.behind[0..size], work) orelse
                return error.EndedBefore;
            const seen = expected.pixels[frame % count * size ..][0..size];
            try compare(canvas, seen, difference_max(bytes));
        }
        const work = room.room[0..movie.room_size()];
        if (try movie.step(bytes, canvas, room.behind[0..size], work) != null) {
            return error.WentOnAfterTheEnd;
        }
        return;
    }
    const header = try photo.read_header(bytes);
    const is_same = header.width == expected.width and header.height == expected.height;
    if (!is_same) return error.SizeDiffers;
    const pixels = room.pixels[0..header.pixels_size(.none)];
    try photo.decode(bytes, &header, room.room[0..header.room_size(.none)], pixels, .none);
    png.premultiply(pixels);
    try compare(pixels, expected.pixels, difference_max(bytes));
    if (header.kind == .gif) return;
    // The colors as a whole do not change when it is kept smaller.
    const whole = mean_of(expected.pixels);
    for ([_]photo.Reduction{ .half, .quarter, .eighth }) |reduction| {
        const less = room.pixels[0..header.pixels_size(reduction)];
        const work = room.room[0..header.room_size(reduction)];
        try photo.decode(bytes, &header, work, less, reduction);
        png.premultiply(less);
        for (whole, mean_of(less)) |one, other| {
            if (@abs(one - other) > 8) return error.SmallerOneDiffers;
        }
    }
}

fn compare(pixels: []const u8, expected: []const u8, most: u32) !void {
    if (pixels.len != expected.len) return error.SizeDiffers;
    for (pixels, expected) |one, other| {
        if (@max(one, other) - @min(one, other) > most) return error.PixelsDiffer;
    }
}

fn mean_of(pixels: []const u8) [4]f64 {
    var sums: [4]f64 = @splat(0);
    for (pixels, 0..) |byte, index| sums[index % 4] += @floatFromInt(byte);
    for (&sums) |*sum| sum.* /= @floatFromInt(pixels.len / 4);
    return sums;
}

/// Cut at every length, and with bytes changed.
fn damage(
    arena: std.mem.Allocator,
    room: *const Room,
    bytes: []const u8,
    seed: u64,
    counts: *Counts,
) !void {
    for (0..bytes.len) |length| try read(room, bytes[0..length], counts);
    // Lengths, markers and numbers that mean something in some of the formats.
    const pieces = [_][]const u8{
        "\x00",     "\xff", "\xff\xda", "\xff\xc4",         "\xff\xd9",  "\xff\xd0", "\x00\x00",
        "\xff\xff", ",",    ";",        "\x00\x00\x00\x00", "!\xf9\x04", "\x80",     "\x01",
    };
    var prng = stdx.Prng.init(seed);
    const copy = try arena.dupe(u8, bytes);
    for (0..changes_per_file) |_| {
        @memcpy(copy, bytes);
        for (0..prng.between(1, 4)) |_| {
            // The start says how to read the rest.
            const reach: u32 = if (prng.chance(50)) @min(200, copy.len) else @intCast(copy.len);
            const at = prng.below(reach);
            const piece = pieces[prng.below(pieces.len)];
            if (prng.chance(50) or at + piece.len > copy.len) {
                copy[at] = @truncate(prng.next());
            } else {
                @memcpy(copy[at..][0..piece.len], piece);
            }
        }
        try read(room, copy, counts);
    }
}

fn read(room: *const Room, bytes: []const u8, counts: *Counts) !void {
    if (read_still(room, bytes)) |_| {
        counts.read += 1;
    } else |failure| {
        if (failure == error.WroteOutside) return failure;
        counts.refused += 1;
    }
    read_moving(room, bytes) catch |failure| {
        if (failure == error.WroteOutside) return failure;
    };
}

fn read_still(room: *const Room, bytes: []const u8) !void {
    const header = try photo.read_header(bytes);
    for ([_]photo.Reduction{ .none, .quarter }) |reduction| {
        if (reduction != .none and header.kind == .gif) continue;
        const size = header.pixels_size(reduction);
        const pixels = Room.take(room.pixels, size) orelse return error.TooLarge;
        const work_size = header.room_size(reduction);
        const work = Room.take(room.room, work_size) orelse return error.TooLarge;
        const result = photo.decode(bytes, &header, work, pixels, reduction);
        try Room.check(room.pixels, size);
        try Room.check(room.room, work_size);
        try result;
    }
}

fn read_moving(room: *const Room, bytes: []const u8) !void {
    var movie = try Movie.init(bytes) orelse return;
    const size = movie.canvas_size();
    const canvas = Room.take(room.pixels, size) orelse return error.TooLarge;
    const behind = Room.take(room.behind, size) orelse return error.TooLarge;
    const work = Room.take(room.room, movie.room_size()) orelse return error.TooLarge;
    for (0..12) |_| {
        const result = movie.step(bytes, canvas, behind, work);
        try Room.check(room.pixels, size);
        try Room.check(room.behind, size);
        try Room.check(room.room, work.len);
        _ = try result orelse return;
    }
}
