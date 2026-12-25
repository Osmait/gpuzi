//! The frames that a Mac decodes, which stay in the memory of the graphics card (ADR 0130). In any
//! other system there are none.

const builtin = @import("builtin");
const stdx = @import("stdx");
const Id = objc.Id;
const Texels = videos.Texels;
const Video = videos.Videos.Video;
const objc = stdx.objc;
const videos = @import("../videos.zig");
const assert = stdx.assert;

const is_mac = builtin.os.tag == .macos;

extern fn CVPixelBufferGetPixelFormatType(buffer: Id) callconv(.c) u32;
extern fn CVPixelBufferGetWidth(buffer: Id) callconv(.c) usize;
extern fn CVPixelBufferGetHeight(buffer: Id) callconv(.c) usize;
extern fn CVPixelBufferGetIOSurface(buffer: Id) callconv(.c) Id;
extern fn CVBufferCopyAttachment(buffer: Id, key: Id, mode: ?*u32) callconv(.c) Id;
extern fn CFEqual(one: Id, other: Id) callconv(.c) u8;
extern const kCVImageBufferYCbCrMatrixKey: Id;
extern const kCVImageBufferYCbCrMatrix_ITU_R_601_4: Id;
extern const kCVImageBufferYCbCrMatrix_ITU_R_2020: Id;

/// The kinds of `CVPixelBuffer` that the shaders can read, by their four letters.
pub const Kind = enum(u32) {
    bgra = four("BGRA"),
    planes_8 = four("420v"),
    planes_8_full = four("420f"),
    planes_10 = four("x420"),
    planes_10_full = four("xf20"),
    _,

    fn four(comptime letters: *const [4]u8) u32 {
        return @as(u32, letters[0]) << 24 | @as(u32, letters[1]) << 16 |
            @as(u32, letters[2]) << 8 | letters[3];
    }
};

pub fn kind_of(buffer: Id) Kind {
    return @fromBackingInt(CVPixelBufferGetPixelFormatType(buffer));
}

/// Keeps it, and says in `video` what it is.
pub fn keep(video: *Video, given: *anyopaque) stdx.VideoFrame.Error!void {
    if (!is_mac) return error.Unsupported;
    const buffer: Id = @ptrCast(given);
    const is_full_range = switch (kind_of(buffer)) {
        .bgra, .planes_8, .planes_10 => false,
        .planes_8_full, .planes_10_full => true,
        _ => return error.Unsupported,
    };
    // Only the ones that have it can be read by the graphics card.
    if (CVPixelBufferGetIOSurface(buffer) == null) return error.Unsupported;
    const width = CVPixelBufferGetWidth(buffer);
    const height = CVPixelBufferGetHeight(buffer);
    if (width == 0 or height == 0) return error.WrongVideoFrame;
    const side_max = stdx.VideoRoom.side_max;
    if (width > side_max or height > side_max) return error.NoRoomForVideo;
    video.width = @intCast(width);
    video.height = @intCast(height);
    // Its texture knows that the blue one is first.
    video.texels = if (kind_of(buffer) == .bgra) .rgba else .of(.{
        .matrix = matrix_of(buffer),
        .is_full_range = is_full_range,
    });
    video.buffer = objc.retain(buffer);
}

fn matrix_of(buffer: Id) stdx.VideoFrame.Colors.Matrix {
    const said = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, null);
    if (said == null) return .bt709;
    defer objc.release(said);
    if (CFEqual(said, kCVImageBufferYCbCrMatrix_ITU_R_601_4) != 0) return .bt601;
    if (CFEqual(said, kCVImageBufferYCbCrMatrix_ITU_R_2020) != 0) return .bt2020;
    return .bt709;
}

pub fn release(buffer: Id) void {
    if (is_mac) objc.release(buffer) else assert(buffer == null);
}
