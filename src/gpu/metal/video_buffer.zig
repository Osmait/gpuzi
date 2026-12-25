//! The frames that a Mac decodes, which stay in the memory of the graphics card (ADR 0130). In any
//! other system there are none.

const builtin = @import("builtin");
const std = @import("std");
const stdx = @import("stdx");
const Format = @import("format.zig").Format;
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
extern fn CVPixelBufferGetBytesPerRow(buffer: Id) callconv(.c) usize;
extern fn CVPixelBufferGetBytesPerRowOfPlane(buffer: Id, plane: usize) callconv(.c) usize;
extern fn MTLCreateSystemDefaultDevice() callconv(.c) Id;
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

    /// What each of its planes is for Metal. Null for one that nobody keeps.
    pub fn formats(kind: Kind) ?[]const Format {
        return switch (kind) {
            .bgra => &.{.bgra8},
            .planes_8, .planes_8_full => &.{ .r8, .rg8 },
            .planes_10, .planes_10_full => &.{ .r16, .rg16 },
            _ => null,
        };
    }
};

/// How many bytes the rows of a buffer have to be a multiple of, for each format. The graphics card
/// says it, and it is asked once.
pub const RowSteps = struct {
    all: std.EnumArray(Format, usize) = .initFill(1),
    is_known: bool = false,

    fn learn(steps: *RowSteps) void {
        steps.is_known = true;
        // Without one nothing is drawn, and nothing is refused.
        const device = MTLCreateSystemDefaultDevice() orelse return;
        defer objc.release(device);
        for (std.enums.values(Format)) |format| {
            const step = objc.send(usize, device, "minimumLinearTextureAlignmentForPixelFormat:", .{
                @as(usize, @backingInt(format)),
            });
            steps.all.set(format, @max(step, 1));
        }
    }

    /// Whether the graphics card can read a buffer where it is. The system makes all of them
    /// right, but a program may give it memory with rows of its own.
    fn take(steps: *RowSteps, buffer: Id, formats: []const Format) bool {
        if (!steps.is_known) steps.learn();
        for (formats, 0..) |format, plane| {
            const row_bytes = if (formats.len == 1)
                CVPixelBufferGetBytesPerRow(buffer)
            else
                CVPixelBufferGetBytesPerRowOfPlane(buffer, plane);
            if (row_bytes % steps.all.get(format) != 0) return false;
        }
        return true;
    }
};

pub fn kind_of(buffer: Id) Kind {
    return @fromBackingInt(CVPixelBufferGetPixelFormatType(buffer));
}

/// Keeps it, and says in `video` what it is.
pub fn keep(video: *Video, given: *anyopaque, steps: *RowSteps) stdx.VideoFrame.Error!void {
    if (!is_mac) return error.Unsupported;
    const buffer: Id = @ptrCast(given);
    const kind = kind_of(buffer);
    const formats = kind.formats() orelse return error.Unsupported;
    // Only the ones that have it can be read by the graphics card.
    if (CVPixelBufferGetIOSurface(buffer) == null) return error.Unsupported;
    const width = CVPixelBufferGetWidth(buffer);
    const height = CVPixelBufferGetHeight(buffer);
    if (width == 0 or height == 0) return error.WrongVideoFrame;
    const side_max = stdx.VideoRoom.side_max;
    if (width > side_max or height > side_max) return error.NoRoomForVideo;
    if (!steps.take(buffer, formats)) return error.Unsupported;
    video.width = @intCast(width);
    video.height = @intCast(height);
    // Its texture knows that the blue one is first.
    video.texels = if (kind == .bgra) .rgba else .of(.{
        .matrix = matrix_of(buffer),
        .is_full_range = kind == .planes_8_full or kind == .planes_10_full,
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
