//! The frames that a Mac decodes look the same as the ones that are copied (ADR 0130).

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Id = objc.Id;
const Offscreen = @import("offscreen.zig").Offscreen;
const Videos = @import("../videos.zig").Videos;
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

    fn draw(stage: *Stage, videos: *const Videos, to: *[side * side * 4]u8) !void {
        const slot = stage.offscreen.start();
        stage.content.clear();
        const video = &videos.all[0];
        stage.offscreen.glyphs.videos = videos;
        stage.offscreen.glyphs.videos_named = 1;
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
    var stage: Stage = .{
        .offscreen = try .init(allocator, &device, .{
            .size = .{ .width = side, .height = side },
            .primitives_max = 1,
            .glyphs = .smallest,
        }),
        .content = try .init(allocator, 1),
    };
    defer stage.offscreen.deinit(allocator);
    defer stage.content.deinit(allocator);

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
    var stage: Stage = .{
        .offscreen = try .init(allocator, &device, .{
            .size = .{ .width = side, .height = side },
            .primitives_max = 1,
            .glyphs = .smallest,
        }),
        .content = try .init(allocator, 1),
    };
    defer stage.offscreen.deinit(allocator);
    defer stage.content.deinit(allocator);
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
