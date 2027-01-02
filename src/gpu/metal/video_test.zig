//! The frames that a Mac decodes look the same as the ones that are copied (ADR 0130).

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Device = @import("device.zig").Device;
const Id = objc.Id;
const Offscreen = @import("offscreen.zig").Offscreen;
const Videos = @import("../videos.zig").Videos;
const Window = @import("window.zig").Window;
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

/// The graphics card of a virtual Mac, as those of GitHub. When it is asked to read rows that it
/// cannot, the system ends the program there, and in any other Mac it says no.
fn is_virtual(device: *const Device) bool {
    return std.mem.indexOf(u8, &device.name, "Paravirtual") != null;
}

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
            counts[@intFromBool(is_taken)] += 1;
            // What is taken is always drawn, so one taken by mistake is still found there.
            if (!is_taken and is_virtual(&device)) continue;
            try show_anyway(&videos, buffer, kind);
            var seen: [side * side * 4]u8 = undefined;
            // It does not end anything, whatever its rows are.
            try stage.draw(&videos, &seen);
            const is_right = if (expect_same(&copied, &seen)) true else |_| false;
            try std.testing.expectEqual(is_right, is_taken);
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
    // There nobody hears a no, so there is nothing to leave out.
    if (is_virtual(&device)) return;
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

/// How many textures the function of the shaders that has this name reads.
fn count_textures(device: *const Device, comptime painter: [:0]const u8) !usize {
    const descriptor = objc.new("MTLRenderPipelineDescriptor");
    defer objc.release(descriptor);
    inline for (.{
        .{ "setVertexFunction:", "primitive_vertex" }, .{ "setFragmentFunction:", painter },
    }) |each| {
        const name = objc.string(each[1]);
        const function = send(Id, device.library, "newFunctionWithName:", .{name});
        defer objc.release(function);
        send(void, descriptor, each[0], .{function});
    }
    const attachments = send(Id, descriptor, "colorAttachments", .{});
    const attachment = send(Id, attachments, "objectAtIndexedSubscript:", .{@as(usize, 0)});
    const rgba8: usize = 70;
    send(void, attachment, "setPixelFormat:", .{rgba8});
    const says_bindings: usize = 1;
    var reflection: Id = null;
    var failure: Id = null;
    const pipeline = send(
        Id,
        device.handle,
        "newRenderPipelineStateWithDescriptor:options:reflection:error:",
        .{ descriptor, says_bindings, @as(*Id, &reflection), @as(*Id, &failure) },
    ) orelse return error.ShaderRefused;
    defer objc.release(pipeline);
    const bindings = send(Id, reflection, "fragmentBindings", .{});
    var count: usize = 0;
    for (0..send(usize, bindings, "count", .{})) |index| {
        const binding = send(Id, bindings, "objectAtIndex:", .{index});
        const texture: isize = 2;
        if (send(isize, binding, "type", .{}) != texture) continue;
        if (!objc.is_yes(send(objc.Bool, binding, "isUsed", .{}))) continue;
        count += @max(1, send(usize, binding, "arrayLength", .{}));
    }
    return count;
}

test "metal: what paints a window without videos reads none" {
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    // The letters and the pictures. For what else it may read the driver keeps some MB.
    try std.testing.expectEqual(2, try count_textures(&device, "primitive_fragment"));
    const with_videos = try count_textures(&device, "primitive_fragment_with_videos");
    try std.testing.expectEqual(2 + 2 * stdx.videos_max, with_videos);
}

test "metal: a video comes and goes, and what is beside it stays as it was" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const width = 96;
    const height = 32;
    var offscreen: Offscreen = try .init(allocator, &device, .{
        .size = .{ .width = width + side, .height = height },
        .primitives_max = 8,
        .glyphs = .smallest,
    });
    defer offscreen.deinit(allocator);
    var content: scene.Scene = try .init(allocator, 8);
    defer content.deinit(allocator);
    const blue: scene.Color = .{ .red = 20, .green = 90, .blue = 200, .alpha = 190 };
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
    try content.add_shadow(.{
        .bounds = .{ .x = 6, .y = 6, .width = 20, .height = 16 },
        .color = blue,
        .radius = 5,
        .blur = 5,
    });
    try content.add_rectangle(.{
        .bounds = .{ .x = 30.5, .y = 4, .width = 20, .height = 22 },
        .color = blue,
        .radius = 7,
        .border_width = 1.5,
        .border_color = white,
        .turn = 0.3,
    });
    try content.add_rectangle(.{
        .bounds = .{ .x = 54, .y = 4, .width = 18, .height = 22 },
        .color = blue,
        .radius = 4,
        .gradient = .{ .to = white },
    });
    try content.add_pattern(.{
        .bounds = .{ .x = 75, .y = 4, .width = 18, .height = 22 },
        .radius = 3,
        .pattern = .{ .stripes = .{ .color = blue, .width = 2, .gap = 3 } },
    });
    const picture: Picture = .init();
    const room: stdx.VideoRoom = .{ .width_max = side, .height_max = side, .kind = .pixels };
    var videos: Videos = try .init(allocator, .{ room, null, null, null });
    defer videos.deinit(allocator);
    try videos.show(0, .{ .width = side, .height = side, .what = picture.what(packed_kind) });
    const shapes_count = content.items().len;
    try content.add_video_in(.{
        .bounds = .{ .x = width, .y = 0, .width = side, .height = side },
        .index = 0,
        .texels = @backingInt(videos.all[0].texels),
        .size = .{ side, side },
    }, .everywhere);

    var first: [(width + side) * height * 4]u8 = undefined;
    for ([_]bool{ false, true, true, false, true }, 0..) |has_video, index| {
        const slot = offscreen.start();
        if (has_video) {
            offscreen.glyphs.videos = &videos;
            offscreen.glyphs.videos_named = bit(0);
        }
        const shapes = content.items()[0 .. shapes_count + @intFromBool(has_video)];
        const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
        try offscreen.submit(slot, black, shapes);
        const seen = try offscreen.wait(slot);
        if (index == 0) {
            @memcpy(&first, seen);
            // Nobody who shows none pays for what paints them.
            try std.testing.expectEqual(null, offscreen.renderer.pipeline_with_videos);
        }
        for (0..height) |row| {
            const start = row * (width + side) * 4;
            const beside = seen[start..][0 .. width * 4];
            try std.testing.expectEqualSlices(u8, first[start..][0 .. width * 4], beside);
        }
        // In its middle.
        const place = (8 * (width + side) + width + 8) * 4;
        const is_seen = !std.mem.eql(u8, seen[place..][0..3], &.{ 0, 0, 0 });
        try std.testing.expectEqual(has_video, is_seen);
    }
}

test "metal: a small frame in a large room takes staging for the frame, and a decoded one none" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    const room: stdx.VideoRoom = .{ .width_max = 1_024, .height_max = 4_096, .kind = .pixels };
    var videos: Videos = try .init(allocator, .{ room, null, null, null });
    defer videos.deinit(allocator);

    var stage: Stage = try .init(&device);
    defer stage.deinit();
    const buffer = try create(packed_kind, with_surface());
    defer objc.release(@ptrCast(buffer));
    const picture: Picture = .init();
    picture.put_in(buffer, packed_kind);
    try videos.show(0, .{ .width = 0, .height = 0, .what = .{ .mac_buffer = buffer } });
    var seen: [side * side * 4]u8 = undefined;
    try stage.draw(&videos, &seen);
    for (&stage.offscreen.renderer.videos.?.staging) |*each| {
        try std.testing.expectEqual(0, each.bytes.len);
    }

    try videos.show(0, .{
        .width = side,
        .height = side,
        .what = picture.what(packed_kind),
    });
    var copied: [side * side * 4]u8 = undefined;
    try stage.draw(&videos, &copied);
    try expect_same(&seen, &copied);
    const staging = &stage.offscreen.renderer.videos.?.staging;
    // Slot 1 copied the small frame; slot 0 only saw the decoded buffer.
    try std.testing.expectEqual(0, staging[0].bytes.len);
    try std.testing.expectEqual(1 << 20, staging[1].bytes.len);

    // Growing beyond one step works and copies the whole frame.
    const tall = 512;
    const pixels = try allocator.alloc(u8, 1_024 * tall * 4);
    defer allocator.free(pixels);
    @memset(pixels, 0);
    for (0..1_024 * tall) |index| {
        pixels[index * 4 + 0] = 40;
        pixels[index * 4 + 1] = 180;
        pixels[index * 4 + 2] = 90;
        pixels[index * 4 + 3] = 255;
    }
    try videos.show(0, .{
        .width = 1_024,
        .height = tall,
        .what = .{ .rgba = .{ .bytes = pixels, .row_bytes = 1_024 * 4 } },
    });
    try stage.draw(&videos, &copied);
    try std.testing.expectEqual(2 << 20, staging[0].bytes.len);
    try std.testing.expectEqualSlices(u8, &.{ 40, 180, 90, 255 }, copied[0..4]);
}

test "metal: video textures are let go of after no video is named, and a video comes back whole" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    const room: stdx.VideoRoom = .{ .width_max = side, .height_max = side, .kind = .pixels };
    var videos: Videos = try .init(allocator, .{ room, null, null, null });
    defer videos.deinit(allocator);
    const picture: Picture = .init();
    try videos.show(0, .{ .width = side, .height = side, .what = picture.what(packed_kind) });

    var stage: Stage = try .init(&device);
    defer stage.deinit();
    var first: [side * side * 4]u8 = undefined;
    try stage.draw(&videos, &first);
    const renderer = &stage.offscreen.renderer;
    try std.testing.expect(renderer.videos != null);
    try std.testing.expectEqual(null, renderer.videos_deadline_ns());

    const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
    // A frame without a video starts the countdown, but does not release at once.
    _ = try stage.offscreen.draw(black, &.{});
    const deadline = renderer.videos_deadline_ns().?;
    renderer.rest_videos(deadline - 1);
    try std.testing.expect(renderer.videos != null);

    // While a frame is still on its way to the graphics card, nothing is released, and the next
    // deadline moves past `now` so the loop does not spin.
    const slot = stage.offscreen.start();
    try stage.offscreen.submit(slot, black, &.{});
    renderer.rest_videos(deadline);
    try std.testing.expect(renderer.videos != null);
    const retry = renderer.videos_deadline_ns().?;
    try std.testing.expect(retry > deadline);
    _ = try stage.offscreen.wait(slot);

    // Once the graphics card is done and the retry time has passed, the textures go.
    renderer.rest_videos(retry - 1);
    try std.testing.expect(renderer.videos != null);
    renderer.rest_videos(retry);
    try std.testing.expectEqual(null, renderer.videos);
    try std.testing.expectEqual(null, renderer.videos_deadline_ns());

    // The same video (without a new frame) is copied whole when it comes back.
    var again: [side * side * 4]u8 = undefined;
    try stage.draw(&videos, &again);
    try std.testing.expect(renderer.videos != null);
    try std.testing.expectEqual(null, renderer.videos_deadline_ns());
    try std.testing.expectEqualSlices(u8, &first, &again);
}

test "metal: a popup can show a video after video textures were let go of" {
    const allocator = std.testing.allocator;
    var device: Device = undefined;
    device.init(.{ .loader = &nobody }) catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const pool: objc.Pool = .start();
    defer pool.end();
    const room: stdx.VideoRoom = .{ .width_max = side, .height_max = side, .kind = .pixels };
    var videos: Videos = try .init(allocator, .{ room, null, null, null });
    defer videos.deinit(allocator);
    const picture: Picture = .init();
    try videos.show(0, .{ .width = side, .height = side, .what = picture.what(packed_kind) });

    var stage: Stage = try .init(&device);
    defer stage.deinit();
    var expected: [side * side * 4]u8 = undefined;
    try stage.draw(&videos, &expected);
    const renderer = &stage.offscreen.renderer;
    const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
    _ = try stage.offscreen.draw(black, &.{});
    renderer.rest_videos(renderer.videos_deadline_ns().?);
    try std.testing.expectEqual(null, renderer.videos);

    // Now a popup names the video while `renderer.videos` is null.
    const picture_target = &stage.offscreen.pictures[0].?;
    try renderer.draw_popup(0, .{
        .texture = picture_target.texture,
        .size = stage.offscreen.size,
        .after = .{ .copy_to = picture_target.pixels.handle },
    }, black, .{ .all = &videos, .named = bit(0) }, stage.content.items());
    try renderer.wait_popup(0);
    try std.testing.expect(renderer.videos != null);
    try std.testing.expectEqual(null, renderer.videos_deadline_ns());
    try std.testing.expectEqualSlices(u8, &expected, picture_target.bytes());
}

test "metal: a still window asks for one deadline to let go of videos, without waking before" {
    const allocator = std.testing.allocator;
    const pool: objc.Pool = .start();
    defer pool.end();
    var device: Device = undefined;
    device.prepare(.{ .loader = &nobody });
    device.open() catch |failure| switch (failure) {
        error.MetalMissing => return error.SkipZigTest,
        else => return failure,
    };
    defer device.deinit();
    const layer = objc.new("CALayer");
    defer objc.release(layer);
    var window: Window = try .init(allocator, &device, .{
        .surface = @ptrCast(layer.?),
        .size = .{ .width = side, .height = side },
        .primitives_max = 4,
        .glyphs = .smallest,
    });
    defer window.deinit(allocator);
    const room: stdx.VideoRoom = .{ .width_max = side, .height_max = side, .kind = .pixels };
    var videos: Videos = try .init(allocator, .{ room, null, null, null });
    defer videos.deinit(allocator);
    const picture: Picture = .init();
    try videos.show(0, .{ .width = side, .height = side, .what = picture.what(packed_kind) });
    var content: scene.Scene = try .init(allocator, 4);
    defer content.deinit(allocator);
    try content.add_video_in(.{
        .bounds = .{ .x = 0, .y = 0, .width = side, .height = side },
        .index = 0,
        .texels = @backingInt(videos.all[0].texels),
        .size = .{ side, side },
    }, .everywhere);
    const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };

    const first = (try window.start()).?;
    window.glyphs.videos = &videos;
    window.glyphs.videos_named = bit(0);
    try std.testing.expect(try window.finish(first, black, content.items(), .everything));
    window.taken();
    try std.testing.expectEqual(null, window.rest_deadline_ns());

    const second = while (true) {
        _ = try window.check();
        if (try window.start()) |started| break started;
        _ = std.c.nanosleep(&.{ .sec = 0, .nsec = std.time.ns_per_ms }, null);
    };
    try std.testing.expect(try window.finish(second, black, &.{}, .everything));
    window.taken();
    try std.testing.expect(window.rest_deadline_ns() != null);

    // Wait for frames and layer images to settle; the video deadline stays without polling.
    while (window.is_rendering()) {
        _ = try window.check();
        _ = std.c.nanosleep(&.{ .sec = 0, .nsec = 10 * std.time.ns_per_ms }, null);
    }
    try std.testing.expect(!window.is_rendering());
    try std.testing.expect(window.rest_deadline_ns() != null);
    try std.testing.expect(window.renderer.?.videos != null);
}
