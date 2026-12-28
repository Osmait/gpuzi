//! The images that a window of a Mac gives to its layer (ADR 0149). `ImageSet` decides which one,
//! and here are the objects of the system.

const std = @import("std");
const stdx = @import("stdx");
const Choice = @import("../image_set.zig").ImageSet.Choice;
const Damage = @import("../damage.zig").Damage;
const Device = @import("device.zig").Device;
const Format = @import("format.zig").Format;
const Id = objc.Id;
const ImageBits = @import("../image_set.zig").ImageBits;
const ImageSet = @import("../image_set.zig").ImageSet;
const Size = @import("../frame_schedule.zig").Size;
const color_space_of = @import("color_space.zig").color_space_of;
const images_max = @import("../image_set.zig").images_max;
const objc = stdx.objc;
const release_space = @import("color_space.zig").CGColorSpaceRelease;
const send = objc.send;
const usage_read = @import("renderer.zig").usage_read;
const usage_target = @import("renderer.zig").usage_target;
const assert = stdx.assert;

/// Memory that the graphics card draws in, and that the screen reads from another program.
const Memory = *opaque {};
extern fn IOSurfaceCreate(about: Id) callconv(.c) ?Memory;
extern fn IOSurfaceIsInUse(Memory) callconv(.c) u8;
extern fn IOSurfaceSetPurgeable(Memory, state: u32, before: ?*u32) callconv(.c) c_int;
extern fn IOSurfaceSetValue(Memory, name: Id, value: *anyopaque) callconv(.c) void;
extern fn CGColorSpaceCopyPropertyList(*anyopaque) callconv(.c) ?*anyopaque;
extern fn CFRelease(*anyopaque) callconv(.c) void;

const kept: u32 = 0;
const may_be_taken: u32 = 1;
const was_taken: u32 = 2;
/// "BGRA", as the system writes the four letters.
const pixel_format: u32 = 0x42475241;

/// From a corner, and how large.
const Region = extern struct {
    all: [6]u64,

    fn whole(size: Size) Region {
        return .{ .all = .{ 0, 0, 0, size.width, size.height, 1 } };
    }
};

const Image = struct { memory: ?Memory = null, texture: Id = null };

pub const LayerImages = struct {
    set: ImageSet = .{},
    images: [images_max]Image = @splat(.{}),

    pub const Drawn = struct { index: u32, texture: Id };

    /// Lets go of all of them. The layer and what is still drawn keep the ones that they need.
    pub fn forget_all(images: *LayerImages) void {
        for (&images.images) |*image| release(image);
        images.set.forget_all();
    }

    /// Where the next frame goes. Null when the screen has not let go of any yet.
    pub fn choose(images: *LayerImages) ?Choice {
        return images.set.choose(images.in_use());
    }

    /// Makes the chosen one ready to be drawn in.
    pub fn take(
        images: *LayerImages,
        choice: Choice,
        device: *const Device,
        size: Size,
        colors: stdx.Colors,
    ) Device.Error!Drawn {
        const image = &images.images[choice.index];
        switch (choice.what) {
            .use => {},
            .wake => {
                var before: u32 = kept;
                const result = IOSurfaceSetPurgeable(image.memory.?, kept, &before);
                if (result != 0 or before == was_taken) images.set.lost_pixels(choice.index);
            },
            .create => {
                release(image);
                image.* = try create(device, size, colors);
            },
        }
        return .{ .index = choice.index, .texture = image.texture };
    }

    /// What `take` gave is drawn by a frame that the graphics card already has in order.
    pub fn show(images: *const LayerImages, layer: Id) void {
        const memory = images.images[images.set.shown.?].memory.?;
        // Otherwise the system goes from one image to the next one little by little.
        const transaction = objc.class("CATransaction");
        send(void, transaction, "begin", .{});
        send(void, transaction, "setDisableActions:", .{objc.bool_of(true)});
        send(void, layer, "setContents:", .{@as(Id, @ptrCast(@alignCast(memory)))});
        send(void, transaction, "commit", .{});
    }

    /// Nobody draws, so the memory of what is not seen may be used for something else.
    pub fn rest(images: *LayerImages) void {
        if (!images.set.is_restless()) return;
        var resting = images.set.rest(images.in_use()).iterator(.{});
        while (resting.next()) |index| {
            _ = IOSurfaceSetPurgeable(images.images[index].memory.?, may_be_taken, null);
        }
    }

    fn in_use(images: *const LayerImages) ImageBits {
        var result: ImageBits = .empty;
        for (&images.images, 0..) |*image, index| {
            const memory = image.memory orelse continue;
            if (IOSurfaceIsInUse(memory) != 0) result.set(index);
        }
        return result;
    }

    /// As if another program had used the memory of those that rest. Returns how many. For tests.
    pub fn empty_resting(images: *LayerImages, size: Size, garbage: []const u8) u32 {
        assert(garbage.len == size.width * size.height * 4);
        var count: u32 = 0;
        for (&images.images, &images.set.images) |*image, *kept_by_set| {
            if (kept_by_set.state != .resting) continue;
            const name = "replaceRegion:mipmapLevel:withBytes:bytesPerRow:";
            send(void, image.texture, name, .{
                Region.whole(size),
                @as(usize, 0),
                @as(*const anyopaque, garbage.ptr),
                @as(usize, size.width) * 4,
            });
            _ = IOSurfaceSetPurgeable(image.memory.?, was_taken, null);
            count += 1;
        }
        return count;
    }

    /// Row after row without gaps, blue first. For tests: nobody may be drawing in it.
    pub fn read_shown(images: *const LayerImages, size: Size, pixels: []u8) void {
        assert(pixels.len == size.width * size.height * 4);
        const texture = images.images[images.set.shown.?].texture;
        const name = "getBytes:bytesPerRow:fromRegion:mipmapLevel:";
        send(void, texture, name, .{
            @as(*anyopaque, pixels.ptr),
            @as(usize, size.width) * 4,
            Region.whole(size),
            @as(usize, 0),
        });
    }
};

fn release(image: *Image) void {
    objc.release(image.texture);
    if (image.memory) |memory| CFRelease(memory);
    image.* = .{};
}

fn create(device: *const Device, size: Size, colors: stdx.Colors) Device.Error!Image {
    assert(!size.is_empty());
    const pool: objc.Pool = .start();
    defer pool.end();
    const about = objc.new("NSMutableDictionary");
    defer objc.release(about);
    for ([_]struct { Id, u32 }{
        .{ objc.string("IOSurfaceWidth"), size.width },
        .{ objc.string("IOSurfaceHeight"), size.height },
        .{ objc.string("IOSurfaceBytesPerElement"), 4 },
        // As far apart as any graphics card of a Mac asks for.
        .{ objc.string("IOSurfaceBytesPerRow"), std.mem.alignForward(u32, size.width * 4, 256) },
        .{ objc.string("IOSurfacePixelFormat"), pixel_format },
    }) |pair| {
        const value = send(Id, objc.class("NSNumber"), "numberWithUnsignedInt:", .{pair[1]});
        send(void, about, "setObject:forKey:", .{ value, pair[0] });
    }
    var image: Image = .{ .memory = IOSurfaceCreate(about) orelse return error.OutOfDeviceMemory };
    errdefer release(&image);
    // Without it the numbers would be the ones of each screen, whose red is another red.
    const space = color_space_of(colors);
    defer release_space(space);
    if (CGColorSpaceCopyPropertyList(space.?)) |list| {
        defer CFRelease(list);
        IOSurfaceSetValue(image.memory.?, objc.string("IOSurfaceColorSpace"), list);
    }
    const name = "texture2DDescriptorWithPixelFormat:width:height:mipmapped:";
    const wanted = send(Id, objc.class("MTLTextureDescriptor"), name, .{
        @as(usize, @backingInt(Format.bgra8)),
        @as(usize, size.width),
        @as(usize, size.height),
        objc.bool_of(false),
    });
    send(void, wanted, "setUsage:", .{usage_read | usage_target});
    image.texture = send(Id, device.handle, "newTextureWithDescriptor:iosurface:plane:", .{
        wanted, image.memory.?, @as(usize, 0),
    }) orelse return error.OutOfDeviceMemory;
    return image;
}
