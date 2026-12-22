//! Images from a file to the screen, through the same app as everything else.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const Picture = struct {
    const Context = core.Context(Picture);

    state: struct { image: core.Image },

    pub fn describe(it: *const Picture, _: *const Context, builder: *core.Builder) !void {
        // Not as the root, which takes the whole window.
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 20 }, .height = .{ .points = 10 } },
            .image = it.state.image,
        });
        builder.close();
    }
};

/// The smallest PNG that the decoder reads: 8-bit RGBA, without filters.
fn encode(allocator: std.mem.Allocator, width: u32, height: u32, pixels: []const u8) ![]u8 {
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(allocator);
    for (0..height) |row| {
        try rows.append(allocator, 0);
        try rows.appendSlice(allocator, pixels[row * width * 4 ..][0 .. width * 4]);
    }
    const data = try stdx.zlib.deflate(allocator, rows.items);
    defer allocator.free(data);
    var file: std.ArrayList(u8) = .empty;
    errdefer file.deinit(allocator);
    try file.appendSlice(allocator, "\x89PNG\r\n\x1a\n");
    var header: [13]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], width, .big);
    std.mem.writeInt(u32, header[4..8], height, .big);
    header[8..13].* = .{ 8, 6, 0, 0, 0 };
    for ([_]struct { name: *const [4]u8, data: []const u8 }{
        .{ .name = "IHDR", .data = &header },
        .{ .name = "IDAT", .data = data },
        .{ .name = "IEND", .data = "" },
    }) |chunk| {
        var number: [4]u8 = undefined;
        std.mem.writeInt(u32, &number, @intCast(chunk.data.len), .big);
        try file.appendSlice(allocator, &number);
        try file.appendSlice(allocator, chunk.name);
        try file.appendSlice(allocator, chunk.data);
        var crc: std.hash.Crc32 = .init();
        crc.update(chunk.name);
        crc.update(chunk.data);
        std.mem.writeInt(u32, &number, crc.final(), .big);
        try file.appendSlice(allocator, &number);
    }
    return file.toOwnedSlice(allocator);
}

test "images: one is drawn as a picture at the size of the screen, on whole pixels" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 1024 },
    });
    defer ui.deinit(allocator);
    const red_and_blue = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255 };
    const file = try encode(allocator, 2, 1, &red_and_blue);
    defer allocator.free(file);
    const image = try ui.load_image(file);
    try expect_equal([2]u32{ 2, 1 }, ui.images.size_of(image).?);
    ui.show(try ui.store.create(Picture, .{ .state = .{ .image = image } }));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 40, .height = 20 },
        .scale_120 = 180,
        .primitives_max = 16,
    });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = 1 }});
    // The recorder refuses a picture that is not in the atlas at exactly that size.
    try expect_equal(1, app.target.count);
    const picture = app.target.primitives[0];
    try expect_equal(.picture, picture.kind);
    try expect_equal([4]f32{ 0, 0, 30, 15 }, picture.bounds);
    try expect_equal(30, picture.parameters[2]);
    try expect_equal(15, picture.parameters[3]);
}

test "images: a wrong file or one too many is an error, and what was kept stays" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 2, .pixels_bytes_max = 16, .file_bytes_max = 1024 },
    });
    defer ui.deinit(allocator);
    const white: [12]u8 = @splat(255);
    const three = try encode(allocator, 3, 1, &white);
    defer allocator.free(three);
    const first = try ui.load_image(three);
    // Four bytes are left, and a second one of three pixels needs twelve.
    try std.testing.expectError(error.ImagesFull, ui.load_image(three));
    const one = try encode(allocator, 1, 1, white[0..4]);
    defer allocator.free(one);
    const broken = try allocator.dupe(u8, one);
    defer allocator.free(broken);
    // In the compressed data, which the sum of its chunk then contradicts.
    broken[broken.len - 20] ^= 1;
    try std.testing.expectError(error.Damaged, ui.load_image(broken));
    const words = "not a picture, but long enough to be";
    try std.testing.expectError(error.NotPng, ui.load_image(words));
    _ = try ui.load_image(one);
    try std.testing.expectError(error.ImagesFull, ui.load_image(one));
    try expect_equal([2]u32{ 3, 1 }, ui.images.size_of(first).?);
    try expect_equal(null, ui.images.size_of(@fromBackingInt(@intCast(2))));
}

test "images: an app without them reserves nothing for them" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Picture, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    try expect_equal(0, ui.images.pixels.len + ui.images.room.len + ui.images.drawn.len);
    try expect_equal(0, ui.images.drawings.len + ui.images.drawing_room.len);
}

test "images: pixels made by the app are kept as a PNG would be, and a wrong size is refused" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 2, .pixels_bytes_max = 64, .file_bytes_max = 1024 },
    });
    defer ui.deinit(allocator);
    // Half clear, so that keeping it with the colors multiplied shows.
    const red_and_clear = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 128 };
    const image = try ui.load_pixels(&red_and_clear, 2, 1);
    try expect_equal([2]u32{ 2, 1 }, ui.images.size_of(image).?);
    const kept = ui.images.pixels[0..8];
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 0, 128, 128 }, kept);
    try std.testing.expectError(error.WrongSize, ui.load_pixels(&red_and_clear, 3, 1));
    try std.testing.expectError(error.WrongSize, ui.load_pixels(&.{}, 0, 0));
    const large: [72]u8 = @splat(255);
    try std.testing.expectError(error.ImagesFull, ui.load_pixels(&large, 6, 3));
}

const drawing =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="20" height="9.5">
    \\  <rect width="10" height="9.5" fill="red" fill-opacity=".5"/>
    \\</svg>
;

test "images: an svg is drawn at the size asked for, and takes no pixels" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 3, .drawings_bytes_max = 280 },
    });
    defer ui.deinit(allocator);
    const image = try ui.load_image("\xef\xbb\xbf \n" ++ drawing);
    try expect_equal([2]u32{ 20, 10 }, ui.images.size_of(image).?);
    try expect_equal(0, ui.images.pixels_used);
    for ([_]u32{ 2, 40, 256 }) |side| {
        const drawn = ui.images.draw(image, side, side).?;
        const row = drawn.pixels[(side - 1) * side * 4 ..];
        try std.testing.expectEqualSlices(u8, &.{ 128, 0, 0, 128 }, row[0..4]);
        try std.testing.expectEqualSlices(u8, &.{ 128, 0, 0, 128 }, row[side * 2 - 4 ..][0..4]);
        try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, row[side * 2 ..][0..4]);
    }
    // One that is refused leaves the room as it was.
    const used = ui.images.drawings_used;
    try std.testing.expectError(error.NotSvg, ui.load_image("<html></html>"));
    try std.testing.expectError(error.Damaged, ui.load_image(drawing[0 .. drawing.len - 1]));
    const words = "<svg width='1' height='1'><text>a</text></svg>";
    try std.testing.expectError(error.Unsupported, ui.load_image(words));
    try expect_equal(used, ui.images.drawings_used);
    _ = try ui.load_image(drawing);
    try std.testing.expectError(error.ImagesFull, ui.load_image(drawing));
    try expect_equal(2, ui.images.count);
}

test "images: one that is forgotten leaves its room, and its name is of nobody else" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 3, .pixels_bytes_max = 24, .file_bytes_max = 1024 },
    });
    defer ui.deinit(allocator);
    const images = &ui.images;
    const red = try ui.load_pixels(&.{ 255, 0, 0, 255 }, 1, 1);
    const greens = try ui.load_pixels(&@as([16]u8, @splat(100)), 2, 2);
    const blue = try ui.load_pixels(&.{ 0, 0, 255, 255 }, 1, 1);
    try std.testing.expectError(error.ImagesFull, ui.load_pixels(&.{ 1, 1, 1, 1 }, 1, 1));
    try std.testing.expect(images.forget(greens));
    try std.testing.expect(!images.forget(greens));
    try expect_equal(null, images.size_of(greens));
    try expect_equal(null, images.draw(greens, 1, 1));
    try expect_equal(null, images.encode(greens));
    const whites = try ui.load_pixels(&@as([16]u8, @splat(255)), 4, 1);
    try std.testing.expect(whites != greens);
    try expect_equal(null, images.size_of(greens));
    try expect_equal([2]u32{ 4, 1 }, images.size_of(whites).?);
    // The others are what they were, wherever they are now.
    try expect_equal([4]u8{ 255, 0, 0, 255 }, images.draw(red, 1, 1).?.pixels[0..4].*);
    try expect_equal([4]u8{ 0, 0, 255, 255 }, images.draw(blue, 1, 1).?.pixels[0..4].*);
    try expect_equal([4]u8{ 255, 255, 255, 255 }, images.draw(whites, 1, 1).?.pixels[0..4].*);
}
