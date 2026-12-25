//! Checks the profiles of color. Each file of `tests/profiles` has next to it a PNG with what
//! LittleCMS shows of it on a screen that is sRGB, or with its own colors when its profile is one
//! that is not read. Then thousands of damaged profiles are read, and none may crash.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const photo = scene.photo;
const png = scene.png;
const Profile = scene.color_profile.Profile;

pub const Counts = struct { files: u32 = 0, refused: u32 = 0, read: u32 = 0 };

const file_size_max = 1 << 16;
/// A step of a color near white is this much light. It is rounded twice on its way.
const wide_light_max = 0.009;
const changes_per_profile = 4_000;
const ending = ".expected";

pub fn every_file(arena: std.mem.Allocator, io: std.Io, path: []const u8) !Counts {
    var directory = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer directory.close(io);
    var counts: Counts = .{};
    var iterator = directory.iterate();
    while (try iterator.next(io)) |entry| {
        if (std.mem.endsWith(u8, entry.name, ending)) continue;
        const limit: std.Io.Limit = .limited(file_size_max);
        const bytes = try directory.readFileAlloc(io, entry.name, arena, limit);
        const expected_name = try std.fmt.allocPrint(arena, "{s}" ++ ending, .{entry.name});
        const expected_bytes = try directory.readFileAlloc(io, expected_name, arena, limit);
        errdefer std.debug.print("images: {s}\n", .{entry.name});
        const expected = try decode_png(arena, expected_bytes);
        const pixels = if (png.read_header(bytes)) |_|
            (try decode_png(arena, bytes)).pixels
        else |_|
            try decode_photo(arena, bytes, &counts);
        try compare(pixels, expected.pixels, difference_max(bytes, entry.name));
        try check_wide(arena, bytes, pixels);
        counts.files += 1;
    }
    return counts;
}

/// Read for a screen of Display P3 and then turned into sRGB, it is what was read for sRGB. Not
/// where sRGB cut what it cannot show, because P3 cut less of it.
fn check_wide(arena: std.mem.Allocator, bytes: []const u8, expected: []const u8) !void {
    const header = try photo.read_header(bytes);
    const pixels = try arena.alloc(u8, header.pixels_size(.none));
    const room = try arena.alloc(u8, header.room_size(.none));
    try photo.decode_for(bytes, &header, room, pixels, .none, .display_p3);
    Profile.show_from(.display_p3, .srgb, pixels);
    for (0..pixels.len / 4) |index| {
        const wanted = expected[index * 4 ..][0..3];
        if (std.mem.indexOfAny(u8, wanted, &.{ 0, 255 }) != null) continue;
        for (pixels[index * 4 ..][0..3], wanted) |shown, value| {
            // As light: near black, several numbers are as far as one is near white.
            if (@abs(light_of(shown) - light_of(value)) > wide_light_max) {
                std.debug.print("images: {d} and not {d}\n", .{ shown, value });
                return error.WideColorsDiffer;
            }
        }
    }
}

fn light_of(number: u8) f32 {
    return stdx.light_of(@as(f32, @floatFromInt(number)) / 255);
}

fn decode_png(arena: std.mem.Allocator, bytes: []const u8) !png.Image {
    const header = try png.read_header(bytes);
    const room = try arena.alloc(u8, png.room_size(header, bytes.len));
    const pixels = try arena.alloc(u8, png.pixels_size(header));
    return png.decode(bytes, room, pixels);
}

fn decode_photo(arena: std.mem.Allocator, bytes: []const u8, counts: *Counts) ![]const u8 {
    const header = try photo.read_header(bytes);
    const pixels = try arena.alloc(u8, header.pixels_size(.none));
    const room = try arena.alloc(u8, header.room_size(.none));
    try photo.decode(bytes, &header, room, pixels, .none);
    const profile = switch (header.kind) {
        .jpeg => |of| of.profile,
        .webp => |of| of.profile,
        else => null,
    };
    try damage(arena, profile orelse return error.ProfileMissing, counts);
    return pixels;
}

/// Without loss, one for the rounding of each program. Two readers of a file with loss differ in
/// up to three, and changing the colors makes that larger where they are dark.
fn difference_max(bytes: []const u8, name: []const u8) u32 {
    const has_loss = std.mem.startsWith(u8, bytes, "\xff\xd8") or
        std.mem.indexOf(u8, name, "lossy") != null;
    return if (has_loss) 6 else 1;
}

fn compare(pixels: []const u8, expected: []const u8, most: u32) !void {
    if (pixels.len != expected.len) return error.SizeDiffers;
    var found: u32 = 0;
    for (pixels, expected) |one, other| found = @max(found, @max(one, other) - @min(one, other));
    if (found <= most) return;
    std.debug.print("images: {d} away from the color that it should be\n", .{found});
    return error.ColorsDiffer;
}

/// Cut at every length, and with bytes changed.
fn damage(arena: std.mem.Allocator, bytes: []const u8, counts: *Counts) !void {
    for (0..bytes.len) |length| read(bytes[0..length], counts);
    const pieces = [_][]const u8{
        "\x00\x00\x00\x00", "\xff\xff\xff\xff", "\x7f\xff\xff\xff", "\x80\x00\x00\x00",
        "curv",             "para",             "GRAY",             "RGB ",
        "\x00\x01",         "\x00\x04",         "\xff",             "\x00",
    };
    var prng = stdx.Prng.init(bytes.len);
    const copy = try arena.dupe(u8, bytes);
    for (0..changes_per_profile) |_| {
        @memcpy(copy, bytes);
        for (0..prng.between(1, 4)) |_| {
            const piece = pieces[prng.below(pieces.len)];
            const at = prng.below(@intCast(copy.len + 1 -| piece.len));
            if (at + piece.len <= copy.len) @memcpy(copy[at..][0..piece.len], piece);
        }
        read(copy, counts);
    }
}

fn read(bytes: []const u8, counts: *Counts) void {
    var pixels = [_]u8{ 0, 0, 0, 0, 1, 2, 3, 4, 128, 5, 250, 255, 255, 255, 255, 255 };
    var was_read = false;
    for ([_]scene.color_profile.Space{ .gray, .rgb }) |space| {
        const profile = Profile.read(bytes, space) orelse continue;
        profile.convert(&pixels);
        was_read = true;
    }
    if (was_read) counts.read += 1 else counts.refused += 1;
}
