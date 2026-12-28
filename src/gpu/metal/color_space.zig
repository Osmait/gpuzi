//! What the numbers of a picture mean for a Mac.

const stdx = @import("stdx");

extern const kCGColorSpaceSRGB: *const opaque {};
extern const kCGColorSpaceDisplayP3: *const opaque {};
extern fn CGColorSpaceCreateWithName(*const anyopaque) callconv(.c) ?*anyopaque;
pub extern fn CGColorSpaceRelease(?*anyopaque) callconv(.c) void;

/// Whoever asks releases it.
pub fn color_space_of(colors: stdx.Colors) ?*anyopaque {
    return CGColorSpaceCreateWithName(switch (colors) {
        .srgb => kCGColorSpaceSRGB,
        .display_p3 => kCGColorSpaceDisplayP3,
    });
}
