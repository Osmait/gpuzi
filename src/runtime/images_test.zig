//! Images from a file to the screen, through the same app as everything else.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const images_file = @import("images.zig");
const smaller = @import("smaller.zig");
const Images = images_file.Images;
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
    const image = try ui.images.load(file);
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

const Fitted = struct {
    const Context = core.Context(Fitted);

    state: struct { image: core.Image, paint: core.Paint },

    pub fn describe(it: *const Fitted, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 20 }, .height = .{ .points = 20 } },
            .image = it.state.image,
            .paint = &it.state.paint,
        });
        builder.close();
    }
};

test "images: one in a box of another shape is stretched, whole, or cut on two of its sides" {
    const allocator = std.testing.allocator;
    // Four columns, each one of another red.
    var pixels: [4 * 4]u8 = undefined;
    for (0..4) |index| pixels[index * 4 ..][0..4].* = .{ @intCast(60 * index), 0, 0, 255 };
    for ([_]struct { fit: scene.ImageFit, bounds: [4]f32, reds: [2]u8 }{
        .{ .fit = .fill, .bounds = .{ 0, 0, 20, 20 }, .reds = .{ 0, 180 } },
        .{ .fit = .contain, .bounds = .{ 0, 8, 20, 5 }, .reds = .{ 0, 180 } },
        // Of the 80 pixels that all of it would take, the 20 in the middle.
        .{ .fit = .cover, .bounds = .{ 0, 0, 20, 20 }, .reds = .{ 62, 118 } },
    }) |case| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Fitted, 1)},
            .fonts = null,
            .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 64 },
        });
        defer ui.deinit(allocator);
        const image = try ui.images.load_rgba(&pixels, 4, 1);
        ui.show(try ui.store.create(Fitted, .{ .state = .{
            .image = image,
            .paint = .{ .fit = case.fit },
        } }));
        var app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 40, .height = 40 },
            .primitives_max = 16,
        });
        defer app.deinit(allocator);
        try app.run(ui.view(), &.{.{ .time_ns = 1 }});
        try expect_equal(1, app.target.count);
        try expect_equal(case.bounds, app.target.primitives[0].bounds);
        const drawn = ui.images.drawn[0 .. 20 * 4 * 4];
        try std.testing.expectApproxEqAbs(@as(f32, case.reds[0]), @as(f32, drawn[0]), 1);
        try std.testing.expectApproxEqAbs(@as(f32, case.reds[1]), @as(f32, drawn[19 * 4]), 1);
    }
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
    const first = try ui.images.load(three);
    // Four bytes are left, and a second one of three pixels needs twelve.
    try std.testing.expectError(error.ImagesFull, ui.images.load(three));
    const one = try encode(allocator, 1, 1, white[0..4]);
    defer allocator.free(one);
    const broken = try allocator.dupe(u8, one);
    defer allocator.free(broken);
    // In the compressed data, which the sum of its chunk then contradicts.
    broken[broken.len - 20] ^= 1;
    try std.testing.expectError(error.Damaged, ui.images.load(broken));
    const words = "not a picture, but long enough to be";
    try std.testing.expectError(error.NotAnImage, ui.images.load(words));
    _ = try ui.images.load(one);
    try std.testing.expectError(error.ImagesFull, ui.images.load(one));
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
    const image = try ui.images.load_rgba(&red_and_clear, 2, 1);
    try expect_equal([2]u32{ 2, 1 }, ui.images.size_of(image).?);
    const kept = ui.images.pixels[0..8];
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 0, 128, 128 }, kept);
    try std.testing.expectError(error.WrongSize, ui.images.load_rgba(&red_and_clear, 3, 1));
    try std.testing.expectError(error.WrongSize, ui.images.load_rgba(&.{}, 0, 0));
    const large: [72]u8 = @splat(255);
    try std.testing.expectError(error.ImagesFull, ui.images.load_rgba(&large, 6, 3));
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
    const image = try ui.images.load("\xef\xbb\xbf \n" ++ drawing);
    try expect_equal([2]u32{ 20, 10 }, ui.images.size_of(image).?);
    try expect_equal(0, ui.images.pixels_room.used);
    for ([_]u32{ 2, 40, 256 }) |side| {
        const drawn = ui.images.draw(image, .{ side, side }, null, null).?;
        const row = drawn.pixels[(side - 1) * side * 4 ..];
        try std.testing.expectEqualSlices(u8, &.{ 128, 0, 0, 128 }, row[0..4]);
        try std.testing.expectEqualSlices(u8, &.{ 128, 0, 0, 128 }, row[side * 2 - 4 ..][0..4]);
        try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, row[side * 2 ..][0..4]);
    }
    // One that is refused leaves the room as it was.
    const used = ui.images.drawings_room.used;
    try std.testing.expectError(error.NotAnImage, ui.images.load("<html></html>"));
    try std.testing.expectError(error.Damaged, ui.images.load(drawing[0 .. drawing.len - 1]));
    const words = "<svg width='1' height='1'><text>a</text></svg>";
    try std.testing.expectError(error.Unsupported, ui.images.load(words));
    try expect_equal(used, ui.images.drawings_room.used);
    _ = try ui.images.load(drawing);
    try std.testing.expectError(error.ImagesFull, ui.images.load(drawing));
    try expect_equal(2, ui.images.count);
}

test "images: an svg that is larger than what is drawn of it keeps its shape and fills its box" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Photo, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .drawings_bytes_max = 280, .drawn_side_max = 100 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load(drawing);
    // In its last row, the left half has a color and the right one is clear.
    const size = [2]u32{ 400, 200 };
    for ([_]u32{ 0, 128, 256 }) |x| {
        const part: images_file.Part = .{ .x = x, .y = 128, .width = 128, .height = 72 };
        const drawn = ui.images.draw(image, size, part, null).?;
        const row = drawn.pixels[71 * 128 * 4 ..];
        for ([_]u32{ 0, 60, 127 }) |column| {
            const expected: [4]u8 = if (x + column < 200) .{ 128, 0, 0, 128 } else @splat(0);
            try expect_equal(expected, row[column * 4 ..][0..4].*);
        }
    }
    ui.show(try ui.store.create(Photo, .{ .state = .{ .image = image } }));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 300, .height = 1_000 },
        .primitives_max = 64,
    });
    defer app.deinit(allocator);
    for (1..12) |time_ns| _ = try draws(&app, &ui, time_ns);
    var area: f32 = 0;
    for (app.shown()) |piece| {
        area += piece.bounds[2] * piece.bounds[3];
        try std.testing.expect(piece.bounds[0] + piece.bounds[2] <= 300);
        try std.testing.expect(piece.bounds[1] + piece.bounds[3] <= 1_000);
    }
    try expect_equal(300 * 1_000, area);
}

const Tiles = struct {
    const Context = core.Context(Tiles);
    const count = 8;

    state: struct { image: core.Image },

    pub fn describe(it: *const Tiles, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .row, .align_items = .start } });
        for (0..count) |_| try builder.leaf(.{
            .style = .{ .width = .{ .points = 33 }, .height = .{ .points = 33 }, .shrink = 0 },
            .image = it.state.image,
        });
        builder.close();
    }
};

test "images: those side by side leave no gap between them on any screen" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Tiles, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
    ui.show(try ui.store.create(Tiles, .{ .state = .{ .image = image } }));
    for ([_]u32{ 120, 150, 180, 210 }) |scale_120| {
        var app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 600, .height = 100 },
            .scale_120 = scale_120,
            .primitives_max = 64,
        });
        defer app.deinit(allocator);
        for (1..4) |step| _ = try draws(&app, &ui, app.queue.time_last_ns + step);
        const tiles = app.shown();
        try expect_equal(Tiles.count, tiles.len);
        for (tiles[0 .. tiles.len - 1], tiles[1..]) |tile, next| {
            try expect_equal(next.bounds[0], tile.bounds[0] + tile.bounds[2]);
        }
    }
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
    const red = try ui.images.load_rgba(&.{ 255, 0, 0, 255 }, 1, 1);
    const greens = try ui.images.load_rgba(&@as([16]u8, @splat(100)), 2, 2);
    const blue = try ui.images.load_rgba(&.{ 0, 0, 255, 255 }, 1, 1);
    try std.testing.expectError(error.ImagesFull, ui.images.load_rgba(&.{ 1, 1, 1, 1 }, 1, 1));
    try std.testing.expect(images.forget(greens));
    try std.testing.expect(!images.forget(greens));
    try expect_equal(null, images.size_of(greens));
    try expect_equal(null, images.draw(greens, .{ 1, 1 }, null, null));
    try expect_equal(null, images.encode(greens));
    const whites = try ui.images.load_rgba(&@as([16]u8, @splat(255)), 4, 1);
    try std.testing.expect(whites != greens);
    try expect_equal(null, images.size_of(greens));
    try expect_equal([2]u32{ 4, 1 }, images.size_of(whites).?);
    // The others are what they were, wherever they are now.
    const as_red = images.draw(red, .{ 1, 1 }, null, null).?.pixels[0..4].*;
    try expect_equal([4]u8{ 255, 0, 0, 255 }, as_red);
    const as_blue = images.draw(blue, .{ 1, 1 }, null, null).?.pixels[0..4].*;
    try expect_equal([4]u8{ 0, 0, 255, 255 }, as_blue);
    const white: [4]u8 = @splat(255);
    try expect_equal(white, images.draw(whites, .{ 1, 1 }, null, null).?.pixels[0..4].*);
}

fn draws(app: *HeadlessApp, ui: *Ui, time_ns: u64) ![]const scene.Primitive {
    try app.run(ui.view(), &.{.{ .time_ns = time_ns }});
    return app.shown();
}

const Photo = struct {
    const Context = core.Context(Photo);

    state: struct { image: core.Image, is_seen: bool = true },

    pub fn describe(it: *const Photo, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        if (it.state.is_seen) try builder.leaf(.{
            .style = .{ .width = .{ .points = 300 }, .height = .{ .points = 1_000 }, .shrink = 0 },
            .image = it.state.image,
        });
        builder.close();
    }
};

test "images: a large one goes in pieces, and only those that are seen" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Photo, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
    ui.show(try ui.store.create(Photo, .{ .state = .{ .image = image } }));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 200, .height = 260 },
        .scale_120 = 120,
        .primitives_max = 64,
    });
    defer app.deinit(allocator);
    // What a frame may bring of images, and then the rest.
    try expect_equal(3, (try draws(&app, &ui, 1)).len);
    const pieces = try draws(&app, &ui, 2);
    // Two of the three columns, and three of the eight rows.
    try expect_equal(6, pieces.len);
    for (pieces) |piece| {
        try expect_equal(128, piece.bounds[2]);
        try expect_equal(128, piece.bounds[3]);
        try expect_equal(0, @mod(piece.bounds[1], 128));
    }
}

test "images: the pieces that are late do not wait for the pace" {
    const allocator = std.testing.allocator;
    // Without the focus, a frame of the screen each 16 ms.
    var script: [12]platform.Moment = undefined;
    for (&script, 1..) |*moment, number| {
        moment.* = .{ .time_ns = number * 16 * std.time.ns_per_ms };
    }
    var counts: [2][script.len]usize = undefined;
    for (&counts, [_]u64{ 0, 250 * std.time.ns_per_ms }) |*seen, inactive_ns| {
        for (seen, 1..) |*count, taken| {
            var ui: Ui = try .init(allocator, .{
                .entities = &.{.of(Photo, 1)},
                .fonts = null,
                .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 1_024 },
            });
            defer ui.deinit(allocator);
            const image = try ui.images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
            ui.show(try ui.store.create(Photo, .{ .state = .{ .image = image } }));
            var app: HeadlessApp = try .init(allocator, .{
                .size = .{ .width = 300, .height = 900 },
                .primitives_max = 64,
                .pace = .{ .inactive_ns = inactive_ns },
            });
            defer app.deinit(allocator);
            try app.run(ui.view(), script[0..taken]);
            count.* = app.shown().len;
        }
    }
    try std.testing.expectEqualSlices(usize, &counts[0], &counts[1]);
    // All of them: three columns and eight rows, which did not come in one frame.
    try expect_equal(24, counts[0][script.len - 1]);
    try std.testing.expect(counts[0][0] < 24);
}

/// A red pixel for 50 ms and a blue one for 200 ms, again and again.
const blinking = "GIF89a\x01\x00\x01\x00\x80\x00\x00\xff\x00\x00\x00\x00\xff" ++
    "!\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00" ++
    "!\xf9\x04\x00\x05\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x44\x01\x00" ++
    "!\xf9\x04\x00\x14\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x4c\x01\x00;";

test "images: one that moves goes on at its time, and only while it is seen" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Photo, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 256, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load(blinking);
    try expect_equal([2]u32{ 1, 1 }, ui.images.size_of(image).?);
    const page = try ui.store.create(Photo, .{ .state = .{ .image = image } });
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 10, .height = 10 },
        .primitives_max = 64,
    });
    defer app.deinit(allocator);
    const ms = std.time.ns_per_ms;
    const view = ui.view();
    _ = try draws(&app, &ui, 1);
    try expect_equal(50 * ms, view.timers.?.deadline(view.context));
    // The frame that comes, when it comes, and until when it is seen.
    const Step = struct { time_ns: u64, color: [4]u8, due_ns: u64 };
    const red = [4]u8{ 255, 0, 0, 255 };
    const blue = [4]u8{ 0, 0, 255, 255 };
    for ([_]Step{
        .{ .time_ns = 40 * ms, .color = red, .due_ns = 50 * ms },
        .{ .time_ns = 51 * ms, .color = blue, .due_ns = 250 * ms },
        .{ .time_ns = 251 * ms, .color = red, .due_ns = 300 * ms },
        // Three more times on the way.
        .{ .time_ns = 900 * ms, .color = blue, .due_ns = 1_000 * ms },
    }) |step| {
        const time_ns = @max(step.time_ns, app.queue.time_last_ns);
        _ = try draws(&app, &ui, time_ns);
        try expect_equal(step.color, ui.images.draw(image, .{ 1, 1 }, null, null).?.pixels[0..4].*);
        try expect_equal(step.due_ns, view.timers.?.deadline(view.context));
    }
    // So late that it starts to count again.
    _ = ui.images.show(image, 5_000 * ms);
    try expect_equal(5_050 * ms, ui.images.take_due());
    {
        var lease = ui.store.lease(page).?;
        defer lease.release();
        lease.value.state.is_seen = false;
        lease.context.notify();
    }
    _ = try draws(&app, &ui, 6_000 * ms);
    try expect_equal(null, view.timers.?.deadline(view.context));
    // It ends well too when it is forgotten.
    try std.testing.expect(ui.images.forget(image));
    try expect_equal(0, ui.images.pixels_room.used);
}

test "images: one that moves stops at the frame before a damaged one, with its pixels" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Photo, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 256, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    // The second frame says a blue pixel and then a code that is of nothing.
    const file = "GIF89a\x02\x00\x01\x00\x80\x00\x00\xff\x00\x00\x00\x00\xff" ++
        "!\xf9\x04\x00\x05\x00\x00\x00,\x00\x00\x00\x00\x02\x00\x01\x00\x00\x02\x02\x04\x00\x00" ++
        "!\xf9\x04\x00\x05\x00\x00\x00,\x00\x00\x00\x00\x02\x00\x01\x00\x00\x02\x02\xcc\x01\x00;";
    const image = try ui.images.load(file);
    const first = ui.images.show(image, 0);
    const size = [2]u32{ 2, 1 };
    const before = ui.images.draw(image, size, null, null).?.pixels[0..8].*;
    try expect_equal([8]u8{ 255, 0, 0, 255, 255, 0, 0, 255 }, before);
    try std.testing.expect(ui.images.take_due() != null);
    // The atlas keeps the pieces of a number, so the same number has to have the same pixels.
    try expect_equal(first, ui.images.show(image, 60 * std.time.ns_per_ms));
    try expect_equal(before, ui.images.draw(image, size, null, null).?.pixels[0..8].*);
    // Nothing more comes, so nobody wakes up for it.
    try expect_equal(null, ui.images.take_due());
}

test "images: one that turns or grows keeps its pieces, and one that moves is sharp" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Fitted, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 64 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load_rgba(&@as([16]u8, @splat(200)), 2, 2);
    const fitted = try ui.store.create(Fitted, .{ .state = .{
        .image = image,
        .paint = .{ .corners = .all(4) },
    } });
    ui.show(fitted);
    // At this scale its box is not in whole pixels.
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 200, .height = 200 },
        .scale_120 = 150,
        .primitives_max = 16,
    });
    defer app.deinit(allocator);
    _ = try draws(&app, &ui, 1);
    var pieces_count: ?u32 = null;
    for (0..40) |step| {
        const part: f32 = @floatFromInt(step);
        const is_moved = step % 2 == 0;
        const pose: scene.Pose = if (is_moved)
            .{ .x = part / 3, .y = 40 }
        else
            .{ .x = 40, .y = 40, .scale = 1 + part / 40, .turn = part / 5 };
        {
            var lease = ui.store.lease(fitted).?;
            defer lease.release();
            lease.value.state.paint.pose = pose;
            lease.context.notify();
        }
        const shown = try draws(&app, &ui, 2 + step);
        // Four, for its four corners.
        try expect_equal(4, shown.len);
        for (shown) |piece| {
            try expect_equal(.picture, piece.kind);
            try expect_equal(!is_moved, scene.Glyph.is_stretched_in(&piece));
        }
        // They are the same ones for every pose.
        const count = app.target.glyphs.atlas_of(.picture).count;
        try expect_equal(pieces_count orelse count, count);
        pieces_count = count;
    }
}

const Film = struct {
    const Context = core.Context(Film);

    state: struct {
        image: core.Image,
        size: [2]f32 = .{ 480, 270 },
        /// One that does not move, and takes room.
        beside: ?core.Image = null,
    },

    pub fn describe(it: *const Film, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        const width, const height = it.state.size;
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = width },
                .height = .{ .points = height },
                .shrink = 0,
            },
            .image = it.state.image,
        });
        if (it.state.beside) |image| try builder.leaf(.{
            .style = .{ .width = .{ .points = 320 }, .height = .{ .points = 384 }, .shrink = 0 },
            .image = image,
        });
        var pen = try builder.open_drawing(.{
            .style = .{ .width = .{ .points = 200 }, .height = .{ .points = 20 }, .shrink = 0 },
        }, .{});
        try pen.line(.{ 0, 5 });
        try pen.line(.{ 190, 15 });
        try pen.paint(.{ .line = .{ .color = .{ .red = 9, .green = 9, .blue = 9 } } });
        builder.close();
        builder.close();
    }
};

/// The key of the only piece of an image that is there.
fn key_at(glyphs: *gpu.Glyphs, place: [2]f32) !u128 {
    for (glyphs.atlas_of(.picture).slots) |*slot| {
        if (slot.life == 0 or slot.entry.width == 0) continue;
        const corner: [2]f32 = .{ @floatFromInt(slot.entry.x), @floatFromInt(slot.entry.y) };
        if (std.meta.eql(corner, place)) return slot.key;
    }
    return error.NothingThere;
}

test "images: a large one that moves is seen whole, and leaves room for what comes after it" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Film, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 256, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load(blinking);
    ui.show(try ui.store.create(Film, .{ .state = .{ .image = image } }));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 960, .height = 800 },
        .scale_120 = 240,
        .primitives_max = 256,
    });
    defer app.deinit(allocator);
    const pieces_count = 8 * 5;
    var last: u32 = 0;
    var changes_count: u32 = 0;
    // Which pieces are seen: now, and when the frame before was about to end.
    var keys: [pieces_count]u128 = @splat(0);
    var keys_before = keys;
    for (0..200) |step| {
        const shown = try draws(&app, &ui, 1 + step * 16 * std.time.ns_per_ms);
        const now = ui.images.moving[0].movie.frame_count;
        if (now != last and step > 0) {
            changes_count += 1;
            // Every piece was the one of its own frame. One that did not arrive in time would
            // still be one of the frame before.
            for (keys, keys_before) |key, before| try std.testing.expect(key != before);
            keys_before = keys;
        }
        last = now;
        var count: u32 = 0;
        var strips_count: u32 = 0;
        for (shown) |item| switch (item.kind) {
            .picture => {
                keys[count] = try key_at(&app.target.glyphs, item.parameters[0..2].*);
                count += 1;
            },
            .strip => strips_count += 1,
            else => {},
        };
        // The drawing is there from the first one, and the image when it had time to arrive.
        try std.testing.expect(strips_count > 0);
        if (changes_count > 0) try expect_equal(pieces_count, count);
    }
    // It goes on, although not as fast as it wants.
    try std.testing.expect(changes_count >= 8);
}

test "images: the pieces of one that moves change all at once" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Film, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 256, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load(blinking);
    ui.show(try ui.store.create(Film, .{ .state = .{ .image = image, .size = .{ 320, 240 } } }));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 640, .height = 600 },
        .scale_120 = 240,
        .primitives_max = 256,
    });
    defer app.deinit(allocator);
    // Two frames of it have room at the same time, and one is more than what a frame brings.
    var keys: [5 * 4]u128 = @splat(0);
    var changes_count: u32 = 0;
    var is_whole = false;
    for (0..200) |step| {
        const shown = try draws(&app, &ui, 1 + step * 16 * std.time.ns_per_ms);
        var count: u32 = 0;
        var changed_count: u32 = 0;
        for (shown) |item| {
            if (item.kind != .picture) continue;
            const key = try key_at(&app.target.glyphs, item.parameters[0..2].*);
            changed_count += @intFromBool(key != keys[count]);
            keys[count] = key;
            count += 1;
        }
        if (is_whole) {
            try expect_equal(keys.len, count);
            if (changed_count > 0) try expect_equal(keys.len, changed_count);
            changes_count += @intFromBool(changed_count > 0);
        }
        is_whole = count == keys.len;
    }
    // One lasts 50 ms and the other one 200, and to arrive takes some more.
    try std.testing.expect(changes_count >= 16);
}

test "images: one that moves goes on when others take the room of its next frame" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Film, 1)},
        .fonts = null,
        .images = .{ .count_max = 2, .pixels_bytes_max = 256, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    const image = try ui.images.load(blinking);
    const beside = try ui.images.load_rgba(&@as([16]u8, @splat(200)), 2, 2);
    ui.show(try ui.store.create(Film, .{
        .state = .{ .image = image, .size = .{ 320, 240 }, .beside = beside },
    }));
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 640, .height = 1_300 },
        .scale_120 = 240,
        .primitives_max = 256,
    });
    defer app.deinit(allocator);
    // Of the 64 that have room, 30 are of the other one. 14 are left for the next 20.
    const pieces_count = 20;
    var last: u32 = 0;
    var changes_count: u32 = 0;
    var keys: [pieces_count]u128 = @splat(0);
    var keys_before = keys;
    var is_whole = false;
    for (0..400) |step| {
        const shown = try draws(&app, &ui, 1 + step * 16 * std.time.ns_per_ms);
        const now = ui.images.moving[0].movie.frame_count;
        if (now != last and step > 0) {
            changes_count += 1;
            // Every piece of the frame before was seen.
            for (keys, keys_before) |key, before| try std.testing.expect(key != before);
            keys_before = keys;
        }
        last = now;
        var count: u32 = 0;
        for (shown) |item| {
            if (item.kind != .picture) continue;
            if (count < pieces_count) {
                keys[count] = try key_at(&app.target.glyphs, item.parameters[0..2].*);
            }
            count += 1;
        }
        // Once both are there, nothing is missing on the way.
        if (is_whole) try expect_equal(pieces_count + 30, count);
        is_whole = count == pieces_count + 30;
    }
    try std.testing.expect(is_whole);
    try std.testing.expect(changes_count >= 16);
}

/// One of 1000 by 1000 for a printer, in four inks. There is nothing in its blocks, which takes one
/// bit for the average of each one, and one more for its end when it is not progressive.
fn inks(comptime is_progressive: bool) [16_000]u8 {
    const ones: [64]u8 = @splat(1);
    const zeros: [15]u8 = @splat(0);
    const frame = "\x00\x14\x08\x03\xe8\x03\xe8\x04" ++
        "\x01\x11\x00" ++ "\x02\x11\x00" ++ "\x03\x11\x00" ++ "\x04\x11\x00";
    const start = "\xff\xd8" ++ "\xff\xdb\x00\x43\x00" ++ ones ++
        (if (is_progressive) "\xff\xc2" else "\xff\xc0") ++ frame ++
        "\xff\xc4\x00\x14\x00\x01" ++ zeros ++ "\x00" ++
        "\xff\xc4\x00\x14\x10\x01" ++ zeros ++ "\x00" ++
        "\xff\xda\x00\x0e\x04" ++ "\x01\x00\x02\x00\x03\x00\x04\x00" ++
        (if (is_progressive) "\x00\x00\x00" else "\x00\x3f\x00");
    var file: [16_000]u8 = @splat(0);
    file[0..start.len].* = start.*;
    file[file.len - 2 ..].* = "\xff\xd9".*;
    return file;
}

test "images: a progressive photo in four inks loads where one that is not does" {
    const allocator = std.testing.allocator;
    for ([_][16_000]u8{ inks(false), inks(true) }) |file| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Picture, 1)},
            .fonts = null,
            .images = .{
                .count_max = 1,
                .pixels_bytes_max = 4_000_000,
                .file_bytes_max = 131_072,
            },
        });
        defer ui.deinit(allocator);
        const image = try ui.images.load(&file);
        try expect_equal([2]u32{ 1_000, 1_000 }, ui.images.size_of(image).?);
    }
}

test "images: a photo of another kind is kept smaller too, and a file of text is one" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{
            .count_max = 2,
            .pixels_bytes_max = 64 * 64 * 4,
            .file_bytes_max = 1_024,
            .kept_side_max = 60,
            .photo_pixels_max = 100 * 40,
        },
    });
    defer ui.deinit(allocator);
    // A BMP of 24 bits, all of one color.
    var file: [54 + 100 * 3 * 40]u8 = @splat(90);
    @memset(file[0..54], 0);
    file[0..2].* = "BM".*;
    file[10] = 54;
    file[14] = 40;
    file[18] = 100;
    file[22] = 40;
    file[26] = 1;
    file[28] = 24;
    const image = try ui.images.load(&file);
    try expect_equal([2]u32{ 50, 20 }, ui.images.size_of(image).?);
    const small = try ui.images.load("P2 2 1 9\n0 9\n");
    try expect_equal([2]u32{ 2, 1 }, ui.images.size_of(small).?);
    try std.testing.expectError(error.Unsupported, ui.images.load("II+\x00\x08\x00\x00\x00"));
}

/// A WebP of 64 x 64 pixels, with more groups of codes than it may have. Each one says one color.
const ManyCodes = struct {
    bytes: [8_192]u8 = @splat(0),
    bits: u32 = 8 * (20 + 5),

    fn put(codes: *ManyCodes, value: u32, size: u32) void {
        for (0..size) |index| {
            const bit: u8 = @intCast(value >> @intCast(index) & 1);
            codes.bytes[codes.bits / 8] |= bit << @intCast(codes.bits % 8);
            codes.bits += 1;
        }
    }

    /// A code with one symbol, or with two.
    fn code(codes: *ManyCodes, symbols: []const u8) void {
        codes.put(1, 1);
        codes.put(@intCast(symbols.len - 1), 1);
        codes.put(1, 1);
        for (symbols) |symbol| codes.put(symbol, 8);
    }

    fn write(codes: *ManyCodes) []const u8 {
        const last = 1_000;
        // Squares of four pixels, and the first one has the last of the groups.
        codes.put(0b100, 3);
        codes.put(0, 4);
        codes.code(&.{ 0, last & 0xff });
        codes.code(&.{ 0, last >> 8 });
        for (0..3) |_| codes.code(&.{0});
        for (0..16 * 16) |index| codes.put(if (index == 0) 0b11 else 0, 2);
        for (0..last + 1) |_| for ("\xc8\x0a\x14\xff\x00") |symbol| codes.code(&.{symbol});
        const size = std.mem.alignForward(u32, codes.bits / 8 + 1, 2);
        codes.bytes[0..4].* = "RIFF".*;
        std.mem.writeInt(u32, codes.bytes[4..8], size - 8, .little);
        codes.bytes[8..16].* = "WEBPVP8L".*;
        std.mem.writeInt(u32, codes.bytes[16..20], size - 20, .little);
        codes.bytes[20] = 0x2f;
        std.mem.writeInt(u32, codes.bytes[21..25], 63 | 63 << 14, .little);
        return codes.bytes[0..size];
    }
};

test "images: one that no limit has room for does not say that they are full" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 1 << 20, .file_bytes_max = 16 << 10 },
    });
    defer ui.deinit(allocator);
    var codes: ManyCodes = .{};
    try std.testing.expectError(error.Unsupported, ui.images.load(codes.write()));
}

test "images: a damaged photo is refused, and leaves the room as it was" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 2, .pixels_bytes_max = 256, .file_bytes_max = 1_024 },
    });
    defer ui.deinit(allocator);
    try std.testing.expectError(error.Damaged, ui.images.load("\xff\xd8\xff\xe0"));
    try std.testing.expectError(error.Damaged, ui.images.load(blinking[0..60]));
    try std.testing.expectError(error.Damaged, ui.images.load("RIFF\x00\x00\x00\x00WEBPVP8 "));
    try expect_equal(0, ui.images.count);
    try expect_equal(0, ui.images.pixels_room.used);
}

test "images: a round corner is the same in one piece as in many" {
    const gpa = std.testing.allocator;
    var ui: Ui = try .init(gpa, .{
        .entities = &.{.of(Picture, 1)},
        .images = .{ .count_max = 1, .pixels_bytes_max = 4, .file_bytes_max = 64 },
    });
    defer ui.deinit(gpa);
    const image = try ui.images.load_rgba(&.{ 255, 255, 255, 255 }, 1, 1);
    const side = 40;
    const radius = 12.5;
    for ([_]bool{ false, true }) |is_right| for ([_]bool{ false, true }) |is_low| {
        const whole = ui.images.draw(image, .{ side, side }, null, .{
            .radius = radius,
            .distance = .{ 0, 0 },
            .is_right = is_right,
            .is_low = is_low,
        }).?;
        var kept: [side * side * 4]u8 = undefined;
        @memcpy(&kept, whole.pixels);
        // The pixel of the corner is out of it, and the opposite one is not touched.
        const across: u32 = if (is_right) side - 1 else 0;
        const down: u32 = if (is_low) side - 1 else 0;
        try expect_equal(0, kept[(down * side + across) * 4]);
        try expect_equal(255, kept[((side - 1 - down) * side + side - 1 - across) * 4]);
        var index: u32 = 0;
        while (index < side * side) : (index += 1) {
            const x = index % side;
            const y = index / side;
            const pixel = ui.images.draw(
                image,
                .{ side, side },
                .{ .x = x, .y = y, .width = 1, .height = 1 },
                .{
                    .radius = radius,
                    .distance = .{
                        if (is_right) side - 1 - x else x,
                        if (is_low) side - 1 - y else y,
                    },
                    .is_right = is_right,
                    .is_low = is_low,
                },
            ).?;
            try expect_equal(kept[index * 4 ..][0..4].*, pixel.pixels[0..4].*);
        }
    };
}

test "images: a thumbnail comes from a smaller copy, and looks the same" {
    const allocator = std.testing.allocator;
    const side = 512;
    var images: Images = try .init(allocator, .{
        .count_max = 2,
        .pixels_bytes_max = 2 * side * side * 4,
    });
    defer images.deinit(allocator);
    const pixels = try allocator.alloc(u8, side * side * 4);
    defer allocator.free(pixels);
    for (0..side) |y| for (0..side) |x| {
        const color = [4]u8{ @truncate(x / 2), @truncate(y / 2), @truncate((x ^ y) / 4), 255 };
        pixels[(y * side + x) * 4 ..][0..4].* = color;
    };
    const first = try images.load_rgba(pixels, side, side);
    const second = try images.load_rgba(pixels, side, side);
    // Another one takes the place of the first one, with its copies, and the second one stays as it
    // was.
    try std.testing.expect(images.forget(first));
    const black = try allocator.alloc(u8, pixels.len);
    defer allocator.free(black);
    @memset(black, 0);
    _ = try images.load_rgba(black, side, side);
    for ([_]u32{ 32, 50, 128, 200 }) |small| {
        const whole = try allocator.alloc(u8, small * small * 4);
        defer allocator.free(whole);
        @import("text").resize_picture(.{
            .bytes = pixels,
            .pitch = side * 4,
            .width = side,
            .height = side,
            .order = .rgba,
        }, .{ .pixels = whole, .width = small, .height = small });
        const part: images_file.Part = .{ .x = 0, .y = 0, .width = @min(small, 128), .height = 1 };
        const drawn = images.draw(second, .{ small, small }, part, null).?.pixels;
        for (drawn, whole[0..drawn.len]) |one, other| {
            try std.testing.expect(@max(one, other) - @min(one, other) <= 2);
        }
    }
    // From the least copy, a pixel goes through no more than a few.
    const entry = images.entries[1];
    try expect_equal(32, images.source_for(&entry, .{ 32, 32 }).width);
    try expect_equal(128, images.source_for(&entry, .{ 33, 33 }).width);
    try expect_equal(side, images.source_for(&entry, .{ 129, 129 }).width);
}

test "images: forgetting one moves no other, and the next one of its size takes its place" {
    const allocator = std.testing.allocator;
    const side = 300;
    const count = 6;
    var images: Images = try .init(allocator, .{
        .count_max = count,
        .pixels_bytes_max = count * side * side * 4,
        .drawings_bytes_max = 1_024,
    });
    defer images.deinit(allocator);
    const pixels = try allocator.alloc(u8, side * side * 4);
    defer allocator.free(pixels);
    @memset(pixels, 200);
    var shown: [count]core.Image = undefined;
    var places: [count][2]u32 = undefined;
    for (&shown, &places, images.entries) |*image, *place, *entry| {
        image.* = try images.load_rgba(pixels, side, side);
        place.* = .{ entry.offset, entry.copies_offset };
    }
    // As an album does it: the oldest one goes, and another one comes.
    for (0..3 * count) |turn| {
        const slot = turn % count;
        try std.testing.expect(images.forget(shown[slot]));
        for (images.entries, places, 0..) |entry, place, index| {
            if (index == slot) continue;
            try expect_equal(place, [2]u32{ entry.offset, entry.copies_offset });
        }
        shown[slot] = try images.load_rgba(pixels, side, side);
        const entry = images.entries[slot];
        try expect_equal(places[slot], [2]u32{ entry.offset, entry.copies_offset });
    }
    // The shapes of an SVG stay too.
    for (shown[0..2]) |image| try std.testing.expect(images.forget(image));
    const first = try images.load(drawing);
    _ = try images.load(drawing);
    const second = images.entries[1].offset;
    try std.testing.expect(second > 0);
    try std.testing.expect(images.forget(first));
    try expect_equal(second, images.entries[1].offset);
}

/// Opaque, and of another color in each pixel and for each image, so that one out of its place
/// shows.
fn paint_pattern(pixels: []u8, seed: u32) void {
    const first = seed *% 0x9e37_79b9;
    for (0..pixels.len / 4) |index| {
        const color = first +% @as(u32, @intCast(index)) *% 0x0101_6b43 | 0xff00_0000;
        std.mem.writeInt(u32, pixels[index * 4 ..][0..4], color, .little);
    }
}

/// Looks at the pixels of an image and at its copies. The last two are room for what they should
/// be.
fn expect_pattern(
    images: *const Images,
    image: core.Image,
    seed: u32,
    expected: []u8,
    copies: []u8,
) !void {
    const entry = images.find(image).?.*;
    const pixels = images.pixels[entry.offset..][0..entry.size];
    paint_pattern(expected[0..pixels.len], seed);
    try std.testing.expect(std.mem.eql(u8, expected[0..pixels.len], pixels));
    const own = copies[0..smaller.size_of(entry.width, entry.height)];
    smaller.make(pixels, entry.width, entry.height, own);
    const kept = images.copies[entry.copies_offset..][0..entry.copies_size];
    try std.testing.expect(std.mem.eql(u8, own, kept));
}

test "images: a large one gets the room of two small ones that did not touch, copies and all" {
    const allocator = std.testing.allocator;
    const side = 256;
    const size = side * side * 4;
    var images: Images = try .init(allocator, .{ .count_max = 4, .pixels_bytes_max = 4 * size });
    defer images.deinit(allocator);
    const pixels = try allocator.alloc(u8, 2 * size);
    defer allocator.free(pixels);
    const copies = try allocator.alloc(u8, pixels.len / smaller.share);
    defer allocator.free(copies);
    var shown: [4]core.Image = undefined;
    for (&shown, 0..) |*image, seed| {
        paint_pattern(pixels[0..size], @intCast(seed));
        image.* = try images.load_rgba(pixels[0..size], side, side);
    }
    for ([_]u32{ 0, 2 }) |index| try std.testing.expect(images.forget(shown[index]));
    paint_pattern(pixels, 9);
    const large = try images.load_rgba(pixels, 2 * side, side);
    try expect_pattern(&images, large, 9, pixels, copies);
    for ([_]u32{ 1, 3 }) |index| try expect_pattern(&images, shown[index], index, pixels, copies);
}

test "images: each one keeps its pixels while others come and go in any order" {
    const allocator = std.testing.allocator;
    const count_max = 12;
    const pixels_max = 1 << 20;
    var images: Images = try .init(allocator, .{
        .count_max = count_max,
        .pixels_bytes_max = pixels_max,
    });
    defer images.deinit(allocator);
    // Without room to spare, so that they have to move.
    images.pixels_room.capacity = pixels_max;
    images.copies_room.capacity = pixels_max / smaller.share;
    const Kept = struct { image: core.Image, seed: u32, width: u32, height: u32 };
    var kept: [count_max]Kept = undefined;
    var count: u32 = 0;
    const expected = try allocator.alloc(u8, pixels_max);
    defer allocator.free(expected);
    const copies = try allocator.alloc(u8, pixels_max / smaller.share);
    defer allocator.free(copies);
    var prng: stdx.Prng = .init(148);
    var used: u32 = 0;
    var full_count: u32 = 0;
    for (0..200) |turn| {
        if (count > 0 and prng.chance(45)) {
            const index = prng.below(count);
            const gone = kept[index];
            count -= 1;
            kept[index] = kept[count];
            try std.testing.expect(images.forget(gone.image));
            used -= gone.width * gone.height * 4;
        } else {
            // Some are large enough to have copies.
            const least: u32 = if (prng.chance(40)) 256 else 1;
            const width = prng.between(least, 300);
            const height = prng.between(least, 300);
            const size = width * height * 4;
            const seed: u32 = @intCast(turn);
            if (size <= pixels_max) paint_pattern(expected[0..size], seed);
            const loaded = images.load_rgba(expected[0..size], width, height);
            // One fits when all the free room together is enough for it, wherever it is.
            if (used + size > pixels_max or count == count_max) {
                full_count += 1;
                try std.testing.expectError(error.ImagesFull, loaded);
                continue;
            }
            used += size;
            kept[count] = .{ .image = try loaded, .seed = seed, .width = width, .height = height };
            count += 1;
        }
        for (kept[0..count]) |one| {
            try expect_pattern(&images, one.image, one.seed, expected, copies);
        }
    }
    try std.testing.expect(full_count > 10);
}

/// A TIFF of one color, with 16 bits in each of its four samples and only one strip.
fn deep_tiff(file: *std.ArrayList(u8), side: u16, color: u8) void {
    const data_at = 8 + 2 + 12 * 10 + 4;
    const names = [_][2]u32{
        .{ 256, side },    .{ 257, side }, .{ 258, 16 },   .{ 259, 32_773 }, .{ 262, 2 },
        .{ 273, data_at }, .{ 277, 4 },    .{ 278, side }, .{ 279, 0 },
        // Its fourth sample is an alpha.
             .{ 338, 2 },
    };
    var words: [data_at]u8 = @splat(0);
    words[0..10].* = "II*\x00\x08\x00\x00\x00\x0a\x00".*;
    const size = @as(u32, side) * side * 8;
    const run_count = (size + 127) / 128;
    for (names, 0..) |name, index| {
        const entry = words[10 + index * 12 ..][0..12];
        std.mem.writeInt(u16, entry[0..2], @intCast(name[0]), .little);
        entry[2] = 4;
        entry[4] = 1;
        const value = if (name[0] == 279) 2 * run_count else name[1];
        std.mem.writeInt(u32, entry[8..12], value, .little);
    }
    file.appendSliceAssumeCapacity(&words);
    for (0..run_count) |_| file.appendSliceAssumeCapacity(&.{ 129, color });
}

test "images: a TIFF of 16 bits in one strip has room when it has the pixels that an app allows" {
    const allocator = std.testing.allocator;
    const side = 400;
    var file: std.ArrayList(u8) = try .initCapacity(allocator, 64 << 10);
    defer file.deinit(allocator);
    deep_tiff(&file, side, 0xff);
    var images: Images = try .init(allocator, .{
        .count_max = 1,
        .pixels_bytes_max = side / 2 * side / 2 * 4,
        .kept_side_max = side / 2,
        .photo_pixels_max = side * side,
    });
    defer images.deinit(allocator);
    const image = try images.load_with_size(file.items);
    try expect_equal([2]u32{ side / 2, side / 2 }, [2]u32{ image.width, image.height });
    try std.testing.expect(std.mem.allEqual(u8, images.pixels[0..images.entries[0].size], 0xff));
}

/// Of an app that shows more photos than it keeps, and forgets the oldest one when there is no
/// room for the next one.
const Gallery = struct {
    images: Images,
    shown: std.ArrayList(core.Image) = .empty,
    load_count: u32 = 0,
    /// How many loads moved the pixels of others, and how many moved their copies.
    moves: [2]u32 = @splat(0),

    fn load(gallery: *Gallery, pixels: []const u8, width: u32, height: u32) !void {
        const images = &gallery.images;
        const size = width * height * 4;
        const image = while (true) {
            const places = gallery.last_places();
            const most = images.pixels_max;
            const is_full = size > most - images.pixels_room.used;
            const image = images.load_rgba(pixels[0..size], width, height) catch |failure| {
                // Only when it is not free, however many pieces it is in.
                try expect_equal(error.ImagesFull, failure);
                try std.testing.expect(is_full);
                try std.testing.expect(images.forget(gallery.shown.orderedRemove(0)));
                continue;
            };
            try std.testing.expect(!is_full);
            gallery.load_count += 1;
            for (&gallery.moves, places, gallery.last_places()) |*count, before, after| {
                count.* += @intFromBool(before != after);
            }
            break image;
        };
        gallery.shown.appendAssumeCapacity(image);
        try std.testing.expect(images.pixels_room.used <= images.pixels_max);
    }

    /// Of the pixels and of the copies: the sum of where all of them start, which is less once some
    /// of them moved.
    fn last_places(gallery: *const Gallery) [2]u64 {
        var sums: [2]u64 = @splat(0);
        for (gallery.shown.items) |image| {
            const entry = gallery.images.find(image).?;
            sums[0] += entry.offset;
            sums[1] += entry.copies_offset;
        }
        return sums;
    }
};

test "images: a full store of photos of any size moves the others once in a hundred at most" {
    const allocator = std.testing.allocator;
    const Case = struct { seed: u64, loads: u32, wide: [2]u32, tall: [2]u32 };
    // The shapes are those of photos of 800 to 1,800 by 600 to 1,250. The first ones are too small
    // to have copies.
    for ([_]Case{
        .{ .seed = 180, .loads = 3_000, .wide = .{ 40, 90 }, .tall = .{ 30, 63 } },
        .{ .seed = 181, .loads = 3_000, .wide = .{ 256, 460 }, .tall = .{ 256, 320 } },
    }) |case| {
        const size_max = case.wide[1] * case.tall[1] * 4;
        const pixels = try allocator.alloc(u8, size_max);
        defer allocator.free(pixels);
        @memset(pixels, 255);
        var gallery: Gallery = .{ .images = try .init(allocator, .{
            .count_max = 200,
            .pixels_bytes_max = 30 * size_max,
        }) };
        defer gallery.images.deinit(allocator);
        try gallery.shown.ensureTotalCapacity(allocator, 200);
        defer gallery.shown.deinit(allocator);
        var prng: stdx.Prng = .init(case.seed);
        for (0..case.loads) |_| try gallery.load(
            pixels,
            prng.between(case.wide[0], case.wide[1]),
            prng.between(case.tall[0], case.tall[1]),
        );
        // Many had to go, so it was full.
        try std.testing.expect(gallery.shown.items.len < case.loads / 2);
        for (gallery.moves) |count| try std.testing.expect(count * 100 <= gallery.load_count);
    }
}

test "images: an SVG gets the room of several that are gone, and the others stay sharp" {
    const allocator = std.testing.allocator;
    var images: Images = try .init(allocator, .{ .count_max = 6, .drawings_bytes_max = 4_096 });
    defer images.deinit(allocator);
    const probe = try images.load(drawing);
    const size = images.entries[0].size;
    try std.testing.expect(images.forget(probe));
    // Exactly five fit, and one with a second shape needs more than one.
    images.drawings_room.capacity = 5 * size;
    var shown: [5]core.Image = undefined;
    for (&shown) |*image| image.* = try images.load(drawing);
    try std.testing.expectError(error.ImagesFull, images.load(drawing));
    const shape = "<rect y='5' width='20' height='5' fill='lime'/>";
    const larger = "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='10'>" ++
        shape ++ shape ++ "</svg>";
    try std.testing.expect(images.forget(shown[0]));
    try std.testing.expectError(error.ImagesFull, images.load(larger));
    try std.testing.expect(images.forget(shown[2]));
    const image = try images.load(larger);
    try std.testing.expect(images.entries[0].size > size);
    const low = images.draw(image, .{ 20, 10 }, null, null).?.pixels[9 * 20 * 4 ..];
    try expect_equal([4]u8{ 0, 255, 0, 255 }, low[0..4].*);
    for ([_]u32{ 1, 3, 4 }) |index| {
        const row = images.draw(shown[index], .{ 40, 40 }, null, null).?.pixels[39 * 40 * 4 ..];
        try expect_equal([4]u8{ 128, 0, 0, 128 }, row[0..4].*);
        try expect_equal([4]u8{ 0, 0, 0, 0 }, row[39 * 4 ..][0..4].*);
    }
}

test "images: an app without letters goes on when the only one that it shows is forgotten" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Picture, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 1024 },
    });
    defer ui.deinit(allocator);
    const white: [4]u8 = @splat(255);
    const file = try encode(allocator, 1, 1, &white);
    defer allocator.free(file);
    const image = try ui.images.load(file);
    ui.show(try ui.store.create(Picture, .{ .state = .{ .image = image } }));
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = 1 }});
    try expect_equal(1, app.shown().len);
    try std.testing.expect(ui.images.forget(image));
    // The element still names it, and the window is painted again.
    try app.run(ui.view(), &.{.{ .time_ns = 2, .event = .{ .input = .{ .reset = .{} } } }});
    try expect_equal(0, app.shown().len);
}

/// As large as its window, and larger than it when the test says so.
const Wall = struct {
    state: struct { image: core.Image, width: f32, height: f32 },

    pub fn describe(it: *const Wall, _: *const core.Context(Wall), builder: *core.Builder) !void {
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = it.state.width },
                .height = .{ .points = it.state.height },
            },
            .image = it.state.image,
        });
    }
};

test "images: one that has more pieces than the atlas is told once, and one that fits is not" {
    const allocator = std.testing.allocator;
    // With the usual atlas, of 1,024 by 1,024 pixels.
    for ([_][2]f32{ .{ 1_024, 768 }, .{ 1_600, 1_200 } }, [_]bool{ false, true }) |size, is_full| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Wall, 1)},
            .fonts = null,
            .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 1_024 },
        });
        defer ui.deinit(allocator);
        const image = try ui.images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
        const state: @FieldType(Wall, "state") = .{
            .image = image,
            .width = size[0],
            .height = size[1],
        };
        ui.show(try ui.store.create(Wall, .{ .state = state }));
        var app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = @intFromFloat(size[0]), .height = @intFromFloat(size[1]) },
            .primitives_max = 256,
        });
        defer app.deinit(allocator);
        // Three pieces in each frame, until all that may come is there.
        for (1..40) |time_ns| _ = try draws(&app, &ui, time_ns);
        // Of 128 by 128, and those of the edges are smaller.
        const pieces: usize = if (is_full) 13 * 10 else 8 * 6;
        try expect_equal(is_full, app.shown().len < pieces);
        try std.testing.expect(app.shown().len >= 48);
        try expect_equal(is_full, ui.windows[0].now.was_atlas_full);
    }
}

test "images: one whose pieces are more than a frame brings is told, and the app rests" {
    const allocator = std.testing.allocator;
    for ([_]u32{ 128 * 128 * 4, 128 * 128 * 4 - 4 }, [_]bool{ false, true }) |bytes, is_told| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Wall, 1)},
            .fonts = null,
            .images = .{ .count_max = 1, .pixels_bytes_max = 64, .file_bytes_max = 1_024 },
        });
        defer ui.deinit(allocator);
        const image = try ui.images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
        const state: @FieldType(Wall, "state") = .{ .image = image, .width = 256, .height = 256 };
        ui.show(try ui.store.create(Wall, .{ .state = state }));
        var app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 256, .height = 256 },
            .glyphs = .{ .upload_bytes = bytes },
        });
        defer app.deinit(allocator);
        var moments: [40]platform.Moment = undefined;
        for (&moments, 1..) |*moment, time_ns| moment.* = .{ .time_ns = time_ns };
        try app.run(ui.view(), &moments);
        try expect_equal(is_told, ui.windows[0].now.was_picture_left_out);
        try std.testing.expect(app.frame_count < 10);
    }
}

test "images: a name is never of another image, however many there were" {
    const allocator = std.testing.allocator;
    const red = [_]u8{ 255, 0, 0, 255 };
    var images: Images = try .init(allocator, .{ .count_max = 1, .pixels_bytes_max = 8 });
    defer images.deinit(allocator);
    const gone = try images.load_rgba(&red, 1, 1);
    try std.testing.expect(images.forget(gone));
    // As many as 16 bits can tell from each other.
    for (1..1 << 16) |_| {
        const next = try images.load_rgba(&red, 1, 1);
        try std.testing.expect(images.forget(next));
    }
    const live = try images.load_rgba(&(red ++ red), 2, 1);
    try expect_equal(null, images.size_of(gone));
    try std.testing.expect(!images.forget(gone));
    try expect_equal([2]u32{ 2, 1 }, images.size_of(live).?);
}

test "images: a place whose names were all used is not used again" {
    const allocator = std.testing.allocator;
    const red = [_]u8{ 255, 0, 0, 255 };
    for ([_]u32{ 1, 2, 3 }) |count| {
        var images: Images = try .init(allocator, .{ .count_max = count, .pixels_bytes_max = 64 });
        defer images.deinit(allocator);
        for (images.entries) |*entry| entry.generation = images.generations_max() - 1;
        for (0..count) |_| {
            const last = try images.load_rgba(&red, 1, 1);
            try expect_equal(null, last.video_index());
            try expect_equal(null, last.native_view_index());
            try std.testing.expect(last != .none and images.forget(last));
        }
        try std.testing.expectError(error.ImagesFull, images.load_rgba(&red, 1, 1));
    }
}

test "images: a new one takes the first place that is free, without looking at the used ones" {
    const allocator = std.testing.allocator;
    const red = [_]u8{ 255, 0, 0, 255 };
    var images: Images = try .init(allocator, .{ .count_max = 6, .pixels_bytes_max = 64 });
    defer images.deinit(allocator);
    var all: [6]core.Image = undefined;
    for (&all, 0..) |*one, index| {
        try expect_equal(index, images.free_from);
        one.* = try images.load_rgba(&red, 1, 1);
    }
    try std.testing.expectError(error.ImagesFull, images.load_rgba(&red, 1, 1));
    // One that failed takes no place.
    for ([_]u16{ 4, 1, 3 }) |index| try std.testing.expect(images.forget(all[index]));
    try expect_equal(1, images.free_from);
    try std.testing.expectError(error.WrongSize, images.load_rgba(&red, 2, 1));
    for ([_]u16{ 1, 3, 4 }) |index| {
        all[index] = try images.load_rgba(&red, 1, 1);
        try expect_equal(index + 1, images.free_from);
        try expect_equal([2]u32{ 1, 1 }, images.size_of(all[index]).?);
    }
    try std.testing.expectError(error.ImagesFull, images.load_rgba(&red, 1, 1));
    for (all) |one| try expect_equal([2]u32{ 1, 1 }, images.size_of(one).?);
}
