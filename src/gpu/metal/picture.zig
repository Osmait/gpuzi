//! An image in the memory of the graphics card that is drawn like a window, and its pixels where
//! the app can read them. It has the same functions as the one of Vulkan.

const stdx = @import("stdx");
const Buffer = @import("device.zig").Buffer;
const Device = @import("device.zig").Device;
const Format = @import("format.zig").Format;
const Id = objc.Id;
const Size = @import("../frame_schedule.zig").Size;
const create_picture = @import("renderer.zig").create_picture;
const objc = stdx.objc;
const picture_bytes = @import("../picture_pixels.zig").picture_bytes;
const assert = stdx.assert;

pub const Picture = struct {
    size: Size,
    texture: Id = null,
    pixels: Buffer = .{},
    /// Whether the numbers of its colors are those of Display P3, and not those of sRGB.
    is_display_p3: bool = false,

    pub const Error = Device.Error || error{PictureTooLarge};

    pub fn init(device: *const Device, size: Size, format: Format) Error!Picture {
        assert(!size.is_empty());
        const bytes_count = picture_bytes(size) orelse return error.PictureTooLarge;
        var picture: Picture = .{ .size = size };
        errdefer picture.deinit();
        picture.texture = try create_picture(device, size, format);
        picture.pixels = try device.create_buffer(bytes_count);
        return picture;
    }

    /// The graphics card must have finished with it.
    pub fn deinit(picture: *Picture) void {
        picture.pixels.deinit();
        objc.release(picture.texture);
        picture.* = undefined;
    }

    /// Row after row, once the graphics card has finished.
    pub fn bytes(picture: *const Picture) []u8 {
        return picture.pixels.bytes;
    }
};
