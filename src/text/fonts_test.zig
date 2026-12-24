//! The fonts of `tests/fonts`, opened, shaped and drawn.

const std = @import("std");
const files = @import("test_fonts");
const fonts_zig = @import("fonts.zig");
const FontId = fonts_zig.FontId;
const Fonts = fonts_zig.Fonts;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const Case = struct {
    fonts: Fonts = undefined,
    latin: FontId = undefined,
    arabic: FontId = undefined,
    emoji: FontId = undefined,

    fn init(case: *Case) !void {
        try case.fonts.init(std.testing.allocator, .{ .fonts = 3 });
        errdefer case.deinit();
        case.latin = try case.fonts.open(.{ .bytes = files.latin });
        case.arabic = try case.fonts.open(.{ .bytes = files.arabic });
        case.emoji = try case.fonts.open(.{ .bytes = files.emoji });
    }

    fn deinit(case: *Case) void {
        case.fonts.deinit(std.testing.allocator);
    }

    fn shape(case: *Case, font: FontId, script: *const [4]u8, text: []const u8) fonts_zig.Shaped {
        const is_arabic = std.mem.eql(u8, script, "Arab");
        return case.fonts.shape(font, .{
            .text = text,
            .offset = 0,
            .size = @intCast(text.len),
            .direction = if (is_arabic) .right_to_left else .left_to_right,
            .script = script.*,
        });
    }
};

test "fonts: a letter and its accents are one glyph, and kerning moves letters closer" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const composed = case.shape(case.latin, "Latn", "ế").glyph(0);
    const pieces = case.shape(case.latin, "Latn", "e\u{302}\u{301}");
    try expect_equal(1, pieces.count());
    try expect_equal(composed.index, pieces.glyph(0).index);

    const one = case.shape(case.latin, "Latn", "T").glyph(0).advance;
    const other = case.shape(case.latin, "Latn", "o").glyph(0).advance;
    const pair = case.shape(case.latin, "Latn", "To");
    try expect(pair.glyph(0).advance + pair.glyph(1).advance < one + other);
}

test "fonts: a text turns off what its font does by itself" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const one = case.shape(case.latin, "Latn", "T").glyph(0).advance;
    const usual = case.shape(case.latin, "Latn", "To").glyph(0).advance;
    try expect(usual < one);
    const off = [_]fonts_zig.Feature{
        .{ .tag = "zzzz".* },
        .{ .tag = "kern".*, .value = 0 },
    };
    const apart = case.fonts.shape(case.latin, .{
        .text = "To",
        .offset = 0,
        .size = 2,
        .direction = .left_to_right,
        .script = "Latn".*,
        .features = &off,
    });
    try expect_equal(one, apart.glyph(0).advance);
}

test "fonts: arabic letters join, and come from left to right" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const alone = case.shape(case.arabic, "Arab", "س").glyph(0).index;
    const word = case.shape(case.arabic, "Arab", "سسس");
    try expect_equal(3, word.count());
    for (0..3) |index| {
        const glyph = word.glyph(@intCast(index));
        try expect(glyph.index != alone);
        // Two bytes each, and the last one of the text is on the left.
        try expect_equal(4 - 2 * index, glyph.cluster);
    }
}

test "fonts: what a font lacks is the glyph zero, and can be asked before" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    try expect(case.fonts.has_character(case.latin, 'a'));
    try expect(!case.fonts.has_character(case.latin, 0x0645));
    try expect(case.fonts.has_character(case.arabic, 0x0645));
    try expect(case.fonts.has_character(case.emoji, 0x1f600));
    try expect_equal(0, case.shape(case.latin, "Arab", "م").glyph(0).index);
}

test "fonts: a family of three people joined is one picture" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const family = case.shape(case.emoji, "Zsye", "👨\u{200d}👩\u{200d}👧");
    try expect_equal(1, family.count());
    try expect(family.glyph(0).index != 0);
    try expect(family.glyph(0).advance > 1);
}

test "fonts: measures are in em" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const measures = case.fonts.measures(case.latin);
    try expect_equal(1.069, measures.ascent);
    try expect_equal(0.293, measures.descent);
    try expect_equal(0, measures.line_gap);
}

test "fonts: bytes that are not a font are refused, and one too many too" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const result = case.fonts.open(.{ .bytes = files.latin });
    try std.testing.expectError(error.TooManyFonts, result);

    var fonts: Fonts = undefined;
    try fonts.init(std.testing.allocator, .{ .fonts = 4 });
    defer fonts.deinit(std.testing.allocator);
    for ([_][]const u8{ "", "not a font", files.latin[0..200], files.latin[0..40_000] }) |bytes| {
        try std.testing.expectError(error.BadFont, fonts.open(.{ .bytes = bytes }));
    }
    try std.testing.expectError(error.BadFont, fonts.open(.{ .bytes = files.latin, .index = 7 }));
    _ = try fonts.open(.{ .bytes = files.latin });
}

test "fonts: little memory for FreeType is an error and leaves nothing behind" {
    var opened = false;
    for (0..10) |power| {
        var fonts: Fonts = undefined;
        const heap_size = @as(u32, 1 << 10) << @intCast(power);
        fonts.init(std.testing.allocator, .{ .fonts = 1, .heap_size = heap_size }) catch continue;
        defer fonts.deinit(std.testing.allocator);
        const font = fonts.open(.{ .bytes = files.emoji }) catch |failure| {
            try expect(failure == error.OutOfMemory or failure == error.BadFont);
            continue;
        };
        _ = font;
        opened = true;
    }
    try expect(opened);
}

/// How much ink there is in each column.
fn columns(bitmap: fonts_zig.Bitmap, sums: []u32) []u32 {
    @memset(sums[0..bitmap.width], 0);
    for (0..bitmap.height) |row| {
        const line = bitmap.pixels[row * bitmap.width ..][0..bitmap.width];
        for (line, sums[0..bitmap.width]) |pixel, *sum| sum.* += pixel;
    }
    return sums[0..bitmap.width];
}

test "fonts: a letter is drawn over its line, and a step moves it less than a pixel" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const glyph = case.shape(case.latin, "Latn", "l").glyph(0).index;
    var edge_before: f32 = undefined;
    // The ink of a column that is covered from side to side.
    var whole: f32 = undefined;
    for (0..fonts_zig.steps_per_pixel) |step| {
        const bitmap = case.fonts.draw(case.latin, .{
            .glyph = glyph,
            .size_64 = 20 * 64,
            .step = @intCast(step),
        }).?;
        try expect(!bitmap.is_picture);
        // It stands on the line and goes up some three quarters of its size.
        try expect_equal(0, bitmap.top + @as(i32, @intCast(bitmap.height)));
        try expect(bitmap.height >= 14 and bitmap.height <= 17);
        var storage: [32]u32 = undefined;
        const sums = columns(bitmap, &storage);
        if (step == 0) whole = @floatFromInt(sums[1]);
        // What the first column lacks is how far inside it the letter starts.
        const first: f32 = @floatFromInt(sums[0]);
        const edge = @as(f32, @floatFromInt(bitmap.left)) + 1 - first / whole;
        if (step > 0) try std.testing.expectApproxEqAbs(edge_before + 0.25, edge, 0.01);
        edge_before = edge;
    }
}

test "fonts: a space has no picture, and an emoji has its own colors at any size" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    const space = case.shape(case.latin, "Latn", " ").glyph(0).index;
    try expect_equal(null, case.fonts.draw(case.latin, .{ .glyph = space, .size_64 = 640 }));
    const smile = case.shape(case.emoji, "Zsye", "😀").glyph(0).index;
    for ([_]u32{ 8, 16, 48, 200 }) |size| {
        const bitmap = case.fonts.draw(case.emoji, .{ .glyph = smile, .size_64 = size * 64 }).?;
        try expect(bitmap.is_picture);
        try expect(bitmap.width >= size and bitmap.width <= size * 3 / 2);
        try expect_equal(bitmap.width * bitmap.height * 4, bitmap.pixels.len);
        const middle = (bitmap.height / 4 * bitmap.width + bitmap.width / 2) * 4;
        const pixel = bitmap.pixels[middle..][0..4];
        // Yellow.
        try expect(pixel[0] > 200 and pixel[1] > 150 and pixel[2] < 120);
        try expect_equal(255, pixel[3]);
    }
}

test "fonts: no number of a glyph can break it" {
    var case: Case = .{};
    try case.init();
    defer case.deinit();
    for ([_]FontId{ case.latin, case.arabic, case.emoji }) |font| {
        for ([_]u32{ 0, 39, 996, 5_000, 0xffff, 0xffffff }) |glyph| {
            for ([_]u32{ 1, 64, 14 * 64 + 1, 512 * 64 }) |size_64| {
                _ = case.fonts.draw(font, .{ .glyph = glyph, .size_64 = size_64 });
            }
        }
    }
}
