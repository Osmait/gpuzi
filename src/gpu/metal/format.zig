//! What the pixels of a texture are. It is apart because who takes a video asks for it too, also in
//! a system without Metal.

/// The values of `MTLPixelFormat`. None of them converts from sRGB, as with Vulkan.
pub const Format = enum(usize) {
    r8 = 10,
    r16 = 20,
    rg8 = 30,
    rg16 = 60,
    rgba8 = 70,
    bgra8 = 80,
};
