//! The part of CoreFoundation that this layer calls. What a function with "Create" or "Copy" in its
//! name gives has to be released; the rest is lent.

pub const Ref = *const opaque {};
pub const Index = isize;
pub const Range = extern struct { location: Index, length: Index };

pub const string_utf8: u32 = 0x0800_0100;
pub const number_f64: Index = 13;

pub const KeyCallbacks = opaque {};
pub const ValueCallbacks = opaque {};
pub extern const kCFTypeDictionaryKeyCallBacks: KeyCallbacks;
pub extern const kCFTypeDictionaryValueCallBacks: ValueCallbacks;
pub extern const kCFRunLoopCommonModes: Ref;

pub extern fn CFRelease(Ref) callconv(.c) void;
pub extern fn CFBooleanGetValue(Ref) callconv(.c) u8;
pub extern fn CFRetain(Ref) callconv(.c) Ref;
pub extern fn CFArrayGetCount(Ref) callconv(.c) Index;
pub extern fn CFArrayGetValueAtIndex(Ref, Index) callconv(.c) Ref;
pub extern fn CFCharacterSetIsLongCharacterMember(Ref, u32) callconv(.c) u8;
pub extern fn CFNumberCreate(?Ref, Index, *const anyopaque) callconv(.c) ?Ref;
pub extern fn CFDictionaryCreate(
    ?Ref,
    [*]const Ref,
    [*]const Ref,
    Index,
    *const KeyCallbacks,
    *const ValueCallbacks,
) callconv(.c) ?Ref;
pub extern fn CFStringCreateWithCString(?Ref, [*:0]const u8, u32) callconv(.c) ?Ref;
pub extern fn CFStringGetCString(Ref, [*]u8, Index, u32) callconv(.c) u8;
pub extern fn CFURLGetFileSystemRepresentation(Ref, u8, [*]u8, Index) callconv(.c) u8;

pub const DescriptorContext = extern struct {
    version: Index = 0,
    info: ?*anyopaque,
    retain: ?*const anyopaque = null,
    release: ?*const anyopaque = null,
    describe: ?*const anyopaque = null,
};
pub const DescriptorCallback = *const fn (Ref, usize, ?*anyopaque) callconv(.c) void;
pub const descriptor_read: usize = 1;
pub extern fn CFFileDescriptorCreate(
    ?Ref,
    c_int,
    u8,
    DescriptorCallback,
    *const DescriptorContext,
) callconv(.c) ?Ref;
pub extern fn CFFileDescriptorEnableCallBacks(Ref, usize) callconv(.c) void;
pub extern fn CFFileDescriptorInvalidate(Ref) callconv(.c) void;
pub extern fn CFFileDescriptorCreateRunLoopSource(?Ref, Ref, Index) callconv(.c) ?Ref;
pub extern fn CFRunLoopGetMain() callconv(.c) Ref;
pub extern fn CFRunLoopAddSource(Ref, Ref, Ref) callconv(.c) void;
pub extern fn CFRunLoopRemoveSource(Ref, Ref, Ref) callconv(.c) void;
