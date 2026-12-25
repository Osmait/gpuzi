//! A picture of the app as the system wants it.

const std = @import("std");
const stdx = @import("stdx");
const objc = stdx.objc;
const send = objc.send;
const Id = objc.Id;
const assert = stdx.assert;

extern const NSDeviceRGBColorSpace: Id;

const not_multiplied: usize = 2;

/// `side` is how wide and tall it is shown, in points. Whoever asks releases it. Null when the
/// system has no memory for it.
pub fn image_of(pixels: stdx.WindowIcon.Pixels, side: f64) Id {
    assert((stdx.WindowIcon{ .pixels = pixels }).is_right());
    const count: isize = pixels.side;
    const kind = objc.class("NSBitmapImageRep");
    const made = send(Id, kind, "alloc", .{});
    const make = "initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:" ++
        "samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bitmapFormat:" ++
        "bytesPerRow:bitsPerPixel:";
    const no_planes: ?*anyopaque = null;
    const picture = send(Id, made, make, .{
        no_planes,           count,                 count,
        @as(isize, 8),       @as(isize, 4),         objc.bool_of(true),
        objc.bool_of(false), NSDeviceRGBColorSpace, not_multiplied,
        count * 4,           @as(isize, 32),
    }) orelse return null;
    defer objc.release(picture);
    const bytes = send(?[*]u8, picture, "bitmapData", .{}) orelse return null;
    @memcpy(bytes[0..pixels.bytes.len], pixels.bytes);
    const size: objc.Size = .{ .width = side, .height = side };
    send(void, picture, "setSize:", .{size});
    const image = send(Id, send(Id, objc.class("NSImage"), "alloc", .{}), "initWithSize:", .{
        size,
    }) orelse return null;
    send(void, image, "addRepresentation:", .{picture});
    return image;
}

test "mac picture: it has the pixels of the app and the size that it is shown with" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const pixel = [4]u8{ 10, 20, 30, 40 };
    const pixels: [4][4]u8 = @splat(pixel);
    const image = image_of(.{ .side = 2, .bytes = std.mem.asBytes(&pixels) }, 18);
    defer objc.release(image);
    try std.testing.expectEqual(18, send(objc.Size, image, "size", .{}).width);
    const all = send(Id, image, "representations", .{});
    const picture = send(Id, all, "firstObject", .{});
    try std.testing.expectEqual(2, send(isize, picture, "pixelsWide", .{}));
    const bytes = send(?[*]u8, picture, "bitmapData", .{}).?;
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&pixels), bytes[0..16]);
}
