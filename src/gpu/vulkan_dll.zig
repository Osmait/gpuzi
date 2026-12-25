//! Where the driver of Vulkan is on Windows. It comes with the graphics card, and there may be
//! none, so it is looked for while the app runs. Without it the app hears that Vulkan is missing.

const std = @import("std");

extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?*anyopaque, u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(*anyopaque, [*:0]const u8) callconv(.winapi) ?*const anyopaque;

const Get = fn (usize, [*:0]const u8) callconv(.winapi) ?*const anyopaque;

/// What the driver calls `vkGetInstanceProcAddr`. Any thread may ask, and all find the same one.
pub fn get(instance: usize, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque {
    const state = struct {
        var found: std.atomic.Value(?*const Get) = .init(null);
    };
    const known = state.found.load(.acquire) orelse known: {
        const file = std.unicode.utf8ToUtf16LeStringLiteral("vulkan-1.dll");
        // Not beside the program, nor in the folder where it was started.
        const only_of_system = 0x0800;
        const library = LoadLibraryExW(file, null, only_of_system) orelse return null;
        const address = GetProcAddress(library, "vkGetInstanceProcAddr") orelse return null;
        const function: *const Get = @ptrCast(@alignCast(address));
        state.found.store(function, .release);
        break :known function;
    };
    return known(instance, name);
}

test "vulkan dll: what nobody has is not found, with a driver or without" {
    try std.testing.expectEqual(null, get(0, "vkNobodyHasThis"));
    try std.testing.expectEqual(get(0, "vkCreateInstance"), get(0, "vkCreateInstance"));
}
