//! The clock that everything in this layer measures with. It knows no window, so whoever only
//! needs the time does not import one.

const std = @import("std");

/// Monotonic, with no relation to the time of day.
pub const now_ns = @import("system.zig").now_ns;

test "clock: it never goes back" {
    const before_ns = now_ns();
    try std.testing.expect(now_ns() >= before_ns);
}

test "clock: what the window is made of does not import the window" {
    // Only `system.zig` chooses it. All the others are below.
    inline for (.{
        "channels.zig",        "input_method.zig",     "keyboard.zig",
        "pointer.zig",         "poll_list.zig",        "popups.zig",
        "seat.zig",            "sources.zig",          "touch.zig",
        "wall_clock.zig",      "wayland_drag.zig",     "wayland_clipboard.zig",
        "macos/clipboard.zig", "macos/drag.zig",       "macos/input_method.zig",
        "macos/surface.zig",   "macos/wall_clock.zig", "macos/window.zig",
    }) |path| {
        const text = @embedFile(path);
        try std.testing.expectEqual(null, std.mem.find(u8, text, "wayland.zig\")"));
    }
}
