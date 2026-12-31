//! The windows of Linux: in the compositor of Wayland, or in X11 where there is none (ADR 0134).

const std = @import("std");
const stdx = @import("stdx");
const Clipboard = @import("clipboard.zig").Clipboard;
const EventQueue = @import("event.zig").EventQueue;
const Geometry = @import("event.zig").Geometry;
const Patience = @import("sources.zig").Patience;
const PopupBox = @import("popups.zig").Box;
const PopupShown = @import("popups.zig").Shown;
const PopupState = @import("popups.zig").State(*anyopaque);
const Size = stdx.Size;
const WaylandWindow = @import("wayland.zig").WaylandWindow;
const WindowIndex = stdx.WindowIndex;
const Writing = @import("writing.zig").Writing;
const X11Window = @import("x11/window.zig").X11Window;
const window_options = @import("window_options.zig");

pub const LinuxWindow = union(enum) {
    wayland: WaylandWindow,
    x11: X11Window,

    pub const Options = window_options.Options;
    pub const WindowOptions = window_options.WindowOptions;

    /// In place, because both keep pointers to themselves.
    pub fn init(window: *LinuxWindow, queue: *EventQueue, options: Options) !void {
        return window.init_with(queue, options, null);
    }

    /// With the libraries of X11 that a test pretends to have.
    fn init_with(
        window: *LinuxWindow,
        queue: *EventQueue,
        options: Options,
        libraries: ?X11Window.Libraries,
    ) !void {
        const has_x11 = is_set("DISPLAY");
        // Without its name libwayland looks for one anyway, which the person may not want.
        if (is_set("WAYLAND_DISPLAY") or is_set("WAYLAND_SOCKET") or !has_x11) {
            window.* = .{ .wayland = undefined };
            if (window.wayland.init(queue, options)) return else |failure| {
                if (failure != error.ConnectFailed or !has_x11) return failure;
            }
        }
        window.* = .{ .x11 = undefined };
        if (libraries) |some| return window.x11.init_with(queue, options, some);
        try window.x11.init(queue, options);
    }

    fn is_set(name: [*:0]const u8) bool {
        const value = std.c.getenv(name) orelse return false;
        return value[0] != 0;
    }

    pub fn deinit(window: *LinuxWindow) void {
        switch (window.*) {
            inline else => |*some| some.deinit(),
        }
        window.* = undefined;
    }

    pub fn is_x11(window: *const LinuxWindow) bool {
        return window.* == .x11;
    }

    pub fn open(window: *LinuxWindow, which: WindowIndex, options: WindowOptions) !void {
        switch (window.*) {
            inline else => |*some| try some.open(which, options),
        }
    }

    pub fn close_window(window: *LinuxWindow, which: WindowIndex) void {
        switch (window.*) {
            inline else => |*some| some.close_window(which),
        }
    }

    pub fn clipboard_access(window: *LinuxWindow) Clipboard {
        return switch (window.*) {
            inline else => |*some| some.clipboard_access(),
        };
    }

    pub fn handles(window: *const LinuxWindow) window_options.Handles {
        return window.handles_of(.main);
    }

    pub fn handles_of(window: *const LinuxWindow, which: WindowIndex) window_options.Handles {
        return switch (window.*) {
            inline else => |*some| some.handles_of(which),
        };
    }

    pub fn geometry(window: *const LinuxWindow) Geometry {
        return window.geometry_of(.main);
    }

    pub fn geometry_of(window: *const LinuxWindow, which: WindowIndex) Geometry {
        return switch (window.*) {
            inline else => |*some| some.geometry_of(which),
        };
    }

    pub fn hide_window(window: *LinuxWindow, which: WindowIndex) void {
        switch (window.*) {
            inline else => |*some| some.hide_window(which),
        }
    }

    pub fn takes_frames(window: *const LinuxWindow, which: WindowIndex) bool {
        return switch (window.*) {
            inline else => |*some| some.takes_frames(which),
        };
    }

    /// In X11 an image is as large as its window.
    pub fn crops(window: *const LinuxWindow, which: WindowIndex) bool {
        return switch (window.*) {
            .wayland => |*some| some.crops(which),
            .x11 => false,
        };
    }

    pub fn wait(window: *LinuxWindow, patience: Patience) !void {
        switch (window.*) {
            inline else => |*some| try some.wait(patience),
        }
    }

    pub fn prepare_commit(window: *LinuxWindow, which: WindowIndex, drawn: Size) !void {
        switch (window.*) {
            inline else => |*some| try some.prepare_commit(which, drawn),
        }
    }

    /// In X11 a window waits for the graphics card.
    pub fn lend_image(window: *LinuxWindow, which: WindowIndex, size: Size) ?[]u32 {
        return switch (window.*) {
            .wayland => |*some| some.lend_image(which, size),
            .x11 => null,
        };
    }

    pub fn show_image(window: *LinuxWindow, which: WindowIndex, size: Size) void {
        switch (window.*) {
            .wayland => |*some| some.show_image(which, size),
            .x11 => unreachable,
        }
    }

    pub fn drop_image(window: *LinuxWindow, which: WindowIndex) void {
        switch (window.*) {
            .wayland => |*some| some.drop_image(which),
            .x11 => unreachable,
        }
    }

    /// In X11 what was asked for does not wait for a frame.
    pub fn commit(window: *LinuxWindow, which: WindowIndex) void {
        switch (window.*) {
            .wayland => |*some| some.commit(which),
            .x11 => {},
        }
    }

    pub fn show_popups(window: *LinuxWindow, which: WindowIndex, boxes: []const PopupBox) !void {
        switch (window.*) {
            inline else => |*some| try some.show_popups(which, boxes),
        }
    }

    pub fn popup_state(window: *const LinuxWindow, which: WindowIndex, index: u32) PopupState {
        return switch (window.*) {
            inline else => |*some| some.popup_state(which, index),
        };
    }

    pub fn prepare_popup(
        window: *LinuxWindow,
        which: WindowIndex,
        index: u32,
        shown: PopupShown,
    ) void {
        switch (window.*) {
            .wayland => |*some| some.prepare_popup(which, index, shown),
            .x11 => {},
        }
    }

    pub fn popup_drawn(window: *LinuxWindow, which: WindowIndex, index: u32) void {
        switch (window.*) {
            .wayland => |*some| some.popup_drawn(which, index),
            .x11 => {},
        }
    }

    /// Without an input method in X11 yet: what the keys and the accents write arrives.
    pub fn tell_writing(window: *LinuxWindow, writing: ?Writing) void {
        switch (window.*) {
            .wayland => |*some| some.tell_writing(writing),
            .x11 => {},
        }
    }

    pub fn raise(window: *LinuxWindow, which: WindowIndex, word: [:0]const u8) void {
        switch (window.*) {
            inline else => |*some| some.raise(which, word),
        }
    }

    pub fn control(window: *LinuxWindow, which: WindowIndex, command: stdx.WindowCommand) void {
        switch (window.*) {
            inline else => |*some| some.control(which, command),
        }
    }

    pub fn name_of(window: *const LinuxWindow, which: WindowIndex) []const u8 {
        return switch (window.*) {
            inline else => |*some| some.name_of(which),
        };
    }

    pub fn tell_pointer(window: *LinuxWindow, shape: stdx.PointerShape) void {
        switch (window.*) {
            inline else => |*some| some.tell_pointer(shape),
        }
    }
};

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;

test "linux: with a Wayland that does not answer, the window opens in X11" {
    const pretended = @import("x11/pretended.zig");
    const names = [_][:0]const u8{ "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "DISPLAY" };
    var before: [names.len]?[:0]u8 = @splat(null);
    defer for (names, before) |name, value| {
        if (value) |some| _ = setenv(name, some, 1) else _ = unsetenv(name);
        if (value) |some| std.testing.allocator.free(some);
    };
    for (names, &before) |name, *value| {
        const found = std.c.getenv(name) orelse continue;
        value.* = try std.testing.allocator.dupeSentinel(u8, std.mem.span(found), 0);
    }
    _ = setenv("WAYLAND_DISPLAY", "/nowhere/wayland-9", 1);
    _ = unsetenv("WAYLAND_SOCKET");
    _ = setenv("DISPLAY", ":nowhere", 1);
    var queue: EventQueue = try .init(std.testing.allocator, 64);
    defer queue.deinit(std.testing.allocator);
    var window: LinuxWindow = undefined;
    try window.init_with(&queue, .{
        .title = "a test",
        .app_id = "gpuzi.test",
        .size = .{ .width = 400, .height = 300 },
    }, .{ .server = pretended.start() });
    defer window.deinit();
    try std.testing.expect(window.is_x11());
}
