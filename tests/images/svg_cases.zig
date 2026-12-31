//! Small drawings, each of which looks at one thing, and how other programs draw them. What gpuzi
//! refuses is said by name, with why, so nothing is drawn wrong and nothing is refused by accident.

const std = @import("std");
const scene = @import("scene");
const svg = scene.svg;

const Case = struct {
    name: []const u8,
    file: []const u8,
    pixels: []const u8 = "",
    /// It asks for something that gpuzi does not draw, and says so.
    refused: bool = false,
};
const cases: []const Case = @import("svg_cases");

/// In pixels, and in blocks of as many. Other programs smooth an edge in other ways, so what is
/// compared is the mean of each block.
const side = 64;
const block = 8;
const across = side / block;
const ground = 150;
/// Of 255.
const farthest = 12;
const words_max = 1 << 16;

pub const Counts = struct { same: u32 = 0, refused: u32 = 0 };

pub fn every_case(arena: std.mem.Allocator) !Counts {
    const words_room = try arena.alloc(u32, words_max);
    const other_room = try arena.alloc(u32, words_max);
    const room = try arena.alloc(u32, svg.room_size(side));
    const pixels = try arena.alloc(u8, side * side * 4);
    var counts: Counts = .{};
    var wrong: u32 = 0;
    for (cases) |case| {
        var words: svg.Words = .{ .all = words_room };
        const result = svg.read(case.file, &words);
        if (case.refused) {
            if (result != error.Unsupported) return error.NoLongerRefused;
            counts.refused += 1;
            continue;
        }
        _ = result catch |failure| {
            wrong += 1;
            const said = "images: {s} is refused, {t}: {s}\n";
            std.debug.print(said, .{ case.name, failure, case.file });
            continue;
        };
        var others: svg.Words = .{ .all = other_room };
        if (!try is_same_in_quotes(arena, case.file, &words, &others)) {
            wrong += 1;
            const said = "images: {s} is another one in quotes: {s}\n";
            std.debug.print(said, .{ case.name, case.file });
            continue;
        }
        svg.draw(words.all[0..words.used], room, pixels, side, side);
        var expected: [across * across * 3]u8 = undefined;
        try std.base64.standard.Decoder.decode(&expected, case.pixels);
        const far = farthest_block(pixels, &expected);
        if (far <= farthest) {
            counts.same += 1;
            continue;
        }
        wrong += 1;
        std.debug.print("images: {s} is {d} away: {s}\n", .{ case.name, far, case.file });
    }
    if (wrong > 0) return error.DrawnAsNobodyElse;
    return counts;
}

/// A browser that writes a page again puts what a `url` has in quotes, which are `&quot;` there.
fn is_same_in_quotes(
    arena: std.mem.Allocator,
    file: []const u8,
    expected: *const svg.Words,
    words: *svg.Words,
) !bool {
    const start = "url(#";
    if (std.mem.indexOf(u8, file, start) == null) return true;
    var written: std.Io.Writer.Allocating = .init(arena);
    var rest = file;
    while (std.mem.indexOf(u8, rest, start)) |at| {
        const end = std.mem.indexOfScalarPos(u8, rest, at, ')') orelse break;
        const name = rest[at + "url(".len .. end];
        try written.writer.print("{s}url(&quot;{s}&quot;)", .{ rest[0..at], name });
        rest = rest[end + 1 ..];
    }
    try written.writer.writeAll(rest);
    _ = svg.read(written.written(), words) catch return false;
    return std.mem.eql(u32, expected.all[0..expected.used], words.all[0..words.used]);
}

fn farthest_block(pixels: []const u8, expected: []const u8) u32 {
    var far: u32 = 0;
    for (0..across * across) |index| {
        var sums: [3]u32 = @splat(0);
        for (0..block * block) |place| {
            const x = index % across * block + place % block;
            const y = index / across * block + place / block;
            const pixel = pixels[(y * side + x) * 4 ..][0..4];
            const under = ground * (255 - @as(u32, pixel[3]));
            for (&sums, pixel[0..3]) |*sum, part| sum.* += part + (under + 127) / 255;
        }
        for (sums, expected[index * 3 ..][0..3]) |sum, wanted| {
            const mean = (sum + block * block / 2) / (block * block);
            far = @max(far, @max(mean, wanted) - @min(mean, wanted));
        }
    }
    return far;
}
