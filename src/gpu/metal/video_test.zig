//! The frames that a Mac decodes look the same as the ones that are copied (ADR 0130).

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Id = objc.Id;
const Offscreen = @import("offscreen.zig").Offscreen;
const Videos = @import("../videos.zig").Videos;
const bit = @import("../videos.zig").bit;
const objc = stdx.objc;
const send = objc.send;

extern fn CVPixelBufferCreate(Id, usize, usize, u32, Id, *Id) callconv(.c) i32;
extern fn CVPixelBufferLockBaseAddress(Id, u64) callconv(.c) i32;
extern fn CVPixelBufferUnlockBaseAddress(Id, u64) callconv(.c) i32;
extern fn CVPixelBufferGetBaseAddressOfPlane(Id, usize) callconv(.c) [*]u8;
extern fn CVPixelBufferGetBytesPerRowOfPlane(Id, usize) callconv(.c) usize;
extern fn CVPixelBufferGetIOSurface(Id) callconv(.c) Id;
extern const kCVPixelBufferIOSurfacePropertiesKey: Id;

const side = 16;
const full_range = 0x34323066; // "420f"
const packed_kind = 0x42475241; // "BGRA"
const row_bytes = side;

fn nobody() callconv(.c) void {}

fn create(kind: u32, attributes: Id) !*anyopaque {
    var made: Id = null;
    if (CVPixelBufferCreate(null, side, side, kind, attributes, &made) != 0) {
        return error.NoPixelBuffer;
    }
    return @ptrCast(made.?);
}

/// What a buffer needs for the graphics card to read it where it is.
fn with_surface() Id {
    const nothing = send(Id, objc.class("NSDictionary"), "dictionary", .{});
    return send(Id, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{
        nothing, kCVPixelBufferIOSurfacePropertiesKey,
    });
}

fn fill(given: *anyopaque, planes: []const []const u8) void {
    const buffer: Id = @ptrCast(given);
    _ = CVPixelBufferLockBaseAddress(buffer, 0);
    defer _ = CVPixelBufferUnlockBaseAddress(buffer, 0);
    for (planes, 0..) |plane, index| {
        const to = CVPixelBufferGetBaseAddressOfPlane(buffer, index);
        const stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, index);
        const seen: usize = if (planes.len == 1) side * 4 else row_bytes;
        for (0..plane.len / seen) |row| {
            @memcpy(to[row * stride ..][0..seen], plane[row * seen ..][0..seen]);
        }
    }
}

const Stage = struct {
    offscreen: Offscreen,
    content: scene.Scene,

    fn init(device: *Device) !Stage {
        const allocator = std.testing.allocator;
        const shapes_max = 3;
        return .{
            .offscreen = try .init(allocator, device, .{
                .size = .{ .width = side, .height = side },
                .primitives_max = shapes_max,
                .glyphs = .smallest,
            }),
            .content = try .init(allocator, shapes_max),
        };
    }

    fn deinit(stage: *Stage) void {
        stage.content.deinit(std.testing.allocator);
        stage.offscreen.deinit(std.testing.allocator);
    }

    fn draw(stage: *Stage, videos: *const Videos, to: *[side * side * 4]u8) !void {
        const slot = stage.offscreen.start();
        stage.content.clear();
        const video = &videos.all[0];
        stage.offscreen.glyphs.videos = videos;
        stage.offscreen.glyphs.videos_named = bit(0);
        try stage.content.add_video_in(.{
            .bounds = .{ .x = 0, .y = 0, .width = side, .height = side },
            .index = 0,
            .texels = @backingInt(video.texels),
            .size = .{ video.width, video.height },
        }, .everywhere);
        const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
        try stage.offscreen.submit(slot, black, stage.content.items());
        @memcpy(to, try stage.offscreen.wait(slot));
    }
};

fn expect_same(one: []const u8, other: []const u8) !void {
    for (one, other) |a, b| if (@max(a, b) - @min(a, b) > 1) return error.AnotherPicture;
}

test "metal: a frame of the system looks as the same one that is copied" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    var stage: Stage = try .init(&device);
    defer stage.deinit();

    const attributes = with_surface();
    var light: [side * side]u8 = undefined;
    for (&light, 0..) |*each, index| each.* = @intCast(index % 251);
    var colors: [side * side / 2]u8 = undefined;
    for (&colors, 0..) |*each, index| each.* = @intCast(60 + index);
    var pixels: [side * side * 4]u8 = undefined;
    for (&pixels, 0..) |*each, index| each.* = @intCast(index * 7 % 256);

    for ([_]stdx.VideoRoom.Kind{ .planes, .pixels }) |kind| {
        var videos: Videos = try .init(allocator, .{
            .{ .width_max = side, .height_max = side, .kind = kind }, null, null, null,
        });
        defer videos.deinit(allocator);
        // What a window has is as large as the rooms of its app, which here are two.
        if (stage.offscreen.renderer.videos) |*old| old.deinit();
        stage.offscreen.renderer.videos = null;
        try videos.show(0, .{ .width = side, .height = side, .what = switch (kind) {
            .planes => .{ .nv12 = .{
                .light = .{ .bytes = &light, .row_bytes = row_bytes },
                .color = .{ .bytes = &colors, .row_bytes = row_bytes },
            } },
            .pixels => .{ .bgra = .{ .bytes = &pixels, .row_bytes = side * 4 } },
        }, .colors = .{ .is_full_range = true } });
        var copied: [side * side * 4]u8 = undefined;
        try stage.draw(&videos, &copied);
        const buffer = try create(if (kind == .planes) full_range else packed_kind, attributes);
        defer objc.release(@ptrCast(buffer));
        fill(buffer, if (kind == .planes) &.{ &light, &colors } else &.{&pixels});
        // It says its own size.
        try videos.show(0, .{ .width = 0, .height = 0, .what = .{ .mac_buffer = buffer } });
        var read: [side * side * 4]u8 = undefined;
        for (0..3) |_| {
            try stage.draw(&videos, &read);
            try expect_same(&copied, &read);
        }
        const loose = try create(packed_kind, null);
        defer objc.release(@ptrCast(loose));
        const refused = videos.show(0, .{
            .width = side,
            .height = side,
            .what = .{ .mac_buffer = loose },
        });
        try std.testing.expectError(error.Unsupported, refused);
    }
}

extern fn CVPixelBufferCreateWithIOSurface(Id, Id, Id, *Id) callconv(.c) i32;

/// Properties of memory that a program makes by itself, with the names of the system.
const Properties = struct {
    all: Id,

    fn init() Properties {
        return .{ .all = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{}) };
    }

    fn put(properties: Properties, comptime name: [:0]const u8, value: usize) void {
        const number = send(Id, objc.class("NSNumber"), "numberWithUnsignedLong:", .{value});
        properties.put_object(name, number);
    }

    fn put_object(properties: Properties, comptime name: [:0]const u8, object: Id) void {
        send(void, properties.all, "setObject:forKey:", .{ object, objc.string(name) });
    }
};

/// A buffer whose rows have these bytes, also when the system would not make it so.
fn create_with_rows(kind: u32, rows_bytes: usize) !*anyopaque {
    const everywhere: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
    const found = std.c.dlsym(everywhere, "IOSurfaceCreate") orelse return error.NoSurfaces;
    const make: *const fn (Id) callconv(.c) Id = @ptrCast(@alignCast(found));
    const properties: Properties = .init();
    properties.put("IOSurfaceWidth", side);
    properties.put("IOSurfaceHeight", side);
    properties.put("IOSurfacePixelFormat", kind);
    if (kind == packed_kind) {
        properties.put("IOSurfaceBytesPerElement", 4);
        properties.put("IOSurfaceBytesPerRow", rows_bytes);
    } else {
        const planes = send(Id, objc.class("NSMutableArray"), "array", .{});
        // Each one starts in a page of its own, so only the rows may be wrong.
        const page = 16 * 1_024;
        for (0..2) |index| {
            const plane: Properties = .init();
            plane.put("IOSurfacePlaneWidth", side / (index + 1));
            plane.put("IOSurfacePlaneHeight", side / (index + 1));
            plane.put("IOSurfacePlaneBytesPerElement", index + 1);
            plane.put("IOSurfacePlaneBytesPerRow", rows_bytes);
            plane.put("IOSurfacePlaneOffset", index * page);
            plane.put("IOSurfacePlaneSize", page);
            send(void, planes, "addObject:", .{plane.all});
        }
        properties.put_object("IOSurfacePlaneInfo", planes);
        properties.put("IOSurfaceAllocSize", 2 * page);
    }
    const surface = make(properties.all) orelse return error.NoSurfaces;
    defer objc.release(surface);
    var made: Id = null;
    if (CVPixelBufferCreateWithIOSurface(null, surface, null, &made) != 0) {
        return error.NoPixelBuffer;
    }
    return @ptrCast(made.?);
}

/// The same picture for each test, in the two kinds.
const Picture = struct {
    light: [side * side]u8,
    colors: [side * side / 2]u8,
    pixels: [side * side * 4]u8,

    fn init() Picture {
        var picture: Picture = undefined;
        for (&picture.light, 0..) |*each, index| each.* = @intCast(index * 13 % 251);
        for (&picture.colors, 0..) |*each, index| each.* = @intCast(60 + index);
        for (&picture.pixels, 0..) |*each, index| each.* = @intCast(index * 7 % 256);
        return picture;
    }

    fn put_in(picture: *const Picture, buffer: *anyopaque, kind: u32) void {
        fill(buffer, if (kind == packed_kind)
            &.{&picture.pixels}
        else
            &.{ &picture.light, &picture.colors });
    }

    fn what(picture: *const Picture, kind: u32) stdx.VideoFrame.What {
        return if (kind == packed_kind)
            .{ .bgra = .{ .bytes = &picture.pixels, .row_bytes = side * 4 } }
        else
            .{ .nv12 = .{
                .light = .{ .bytes = &picture.light, .row_bytes = row_bytes },
                .color = .{ .bytes = &picture.colors, .row_bytes = row_bytes },
            } };
    }
};

/// As if `show` had taken it without looking at its rows.
fn show_anyway(videos: *Videos, buffer: *anyopaque, kind: u32) !void {
    try videos.show(0, null);
    const video = &videos.all[0];
    video.buffer = objc.retain(@ptrCast(buffer));
    video.width = side;
    video.height = side;
    video.texels = if (kind == packed_kind) .rgba else .bt709_full;
}

test "metal: a video is taken when the graphics card reads its rows as they are, and only then" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const picture: Picture = .init();
    var counts: [2]u32 = @splat(0);
    for ([_]u32{ packed_kind, full_range }) |kind| {
        var stage: Stage = try .init(&device);
        defer stage.deinit();
        var videos: Videos = try .init(allocator, .{ .{
            .width_max = side,
            .height_max = side,
            .kind = if (kind == packed_kind) .pixels else .planes,
        }, null, null, null });
        defer videos.deinit(allocator);
        try videos.show(0, .{
            .width = side,
            .height = side,
            .what = picture.what(kind),
            .colors = .{ .is_full_range = true },
        });
        var copied: [side * side * 4]u8 = undefined;
        try stage.draw(&videos, &copied);
        for (0..25) |more| {
            const pool: objc.Pool = .start();
            defer pool.end();
            const rows_bytes = if (kind == packed_kind) (side + more) * 4 else side + more;
            const buffer = try create_with_rows(kind, rows_bytes);
            defer objc.release(@ptrCast(buffer));
            picture.put_in(buffer, kind);
            const is_taken = if (videos.show(0, .{
                .width = 0,
                .height = 0,
                .what = .{ .mac_buffer = buffer },
            })) true else |failure| failure != error.Unsupported;
            try show_anyway(&videos, buffer, kind);
            var seen: [side * side * 4]u8 = undefined;
            // It does not end anything, whatever its rows are.
            try stage.draw(&videos, &seen);
            const is_right = if (expect_same(&copied, &seen)) true else |_| false;
            try std.testing.expectEqual(is_right, is_taken);
            counts[@intFromBool(is_taken)] += 1;
        }
    }
    // Both happened, or this test says nothing.
    try std.testing.expect(counts[0] > 0 and counts[1] > 0);
}

test "metal: a video that cannot be drawn is left out, and all the rest is seen" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    var stage: Stage = try .init(&device);
    defer stage.deinit();
    const room: stdx.VideoRoom = .{ .width_max = side, .height_max = side, .kind = .pixels };
    var videos: Videos = try .init(allocator, .{ null, room, null, null });
    defer videos.deinit(allocator);
    const wrong = try create_with_rows(packed_kind, 68);
    defer objc.release(@ptrCast(wrong));
    try show_anyway(&videos, wrong, packed_kind);
    const white: [side * side * 4]u8 = @splat(255);
    try videos.show(1, .{
        .width = side,
        .height = side,
        .what = .{ .rgba = .{ .bytes = &white, .row_bytes = side * 4 } },
    });
    const slot = stage.offscreen.start();
    const half = side / 2;
    const red: scene.Color = .{ .red = 255, .green = 0, .blue = 0 };
    try stage.content.add_rectangle(.{
        .bounds = .{ .x = 0, .y = 0, .width = half, .height = side },
        .color = red,
    });
    stage.offscreen.glyphs.videos = &videos;
    stage.offscreen.glyphs.videos_named = bit(0).unionWith(bit(1));
    for ([_]f32{ 0, half }, 0..) |x, index| try stage.content.add_video_in(.{
        .bounds = .{ .x = x, .y = 0, .width = half, .height = side },
        .index = @intCast(index),
        .texels = @backingInt(videos.all[index].texels),
        .size = .{ side, side },
    }, .everywhere);
    try stage.offscreen.submit(slot, .transparent, stage.content.items());
    const seen = try stage.offscreen.wait(slot);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, seen[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, seen[(side - 1) * 4 ..][0..4]);
}

/// The memory of a buffer, by the number that it has in the system.
const Surfaces = struct {
    find: *const fn (u32) callconv(.c) Id,
    number_of: *const fn (Id) callconv(.c) u32,

    /// CoreVideo brings the library that knows them.
    fn init() !Surfaces {
        const everywhere: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
        const find = std.c.dlsym(everywhere, "IOSurfaceLookup") orelse return error.NoSurfaces;
        const number_of = std.c.dlsym(everywhere, "IOSurfaceGetID") orelse
            return error.NoSurfaces;
        return .{
            .find = @ptrCast(@alignCast(find)),
            .number_of = @ptrCast(@alignCast(number_of)),
        };
    }

    /// How many of them somebody still has. The system gives the number of one that is gone to
    /// another one, so the same number may be there twice.
    fn count(surfaces: Surfaces, numbers: []const u32) u32 {
        var result: u32 = 0;
        for (numbers, 0..) |number, index| {
            if (std.mem.indexOfScalar(u32, numbers[0..index], number) != null) continue;
            const surface = surfaces.find(number);
            result += @intFromBool(surface != null);
            objc.release(surface);
        }
        return result;
    }
};

test "metal: the frames of a video are given back while it plays, and all of them after it" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const surfaces: Surfaces = try .init();
    var stage: Stage = try .init(&device);
    defer stage.deinit();
    var videos: Videos = try .init(allocator, .{
        .{ .width_max = side, .height_max = side, .kind = .pixels }, null, null, null,
    });
    defer videos.deinit(allocator);
    var numbers: [20]u32 = undefined;
    var seen: [side * side * 4]u8 = undefined;
    for (&numbers, 1..) |*number, count| {
        const pool: objc.Pool = .start();
        defer pool.end();
        const kind: u32 = if (count % 2 == 0) full_range else packed_kind;
        const buffer = try create(kind, with_surface());
        defer objc.release(@ptrCast(buffer));
        number.* = surfaces.number_of(CVPixelBufferGetIOSurface(@ptrCast(buffer)));
        try videos.show(0, .{ .width = 0, .height = 0, .what = .{ .mac_buffer = buffer } });
        try stage.draw(&videos, &seen);
        // The one that is shown, and the one that was before.
        try std.testing.expect(surfaces.count(numbers[0..count]) <= 2);
    }
    try std.testing.expect(surfaces.count(&numbers) >= 1);
    try videos.show(0, null);
    // The window goes on without it.
    for (0..2) |_| {
        const slot = stage.offscreen.start();
        const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
        try stage.offscreen.submit(slot, black, &.{});
        _ = try stage.offscreen.wait(slot);
    }
    try std.testing.expectEqual(0, surfaces.count(&numbers));
}
