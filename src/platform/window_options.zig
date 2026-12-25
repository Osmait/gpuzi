//! What is said of a window to open it, and what the graphics card is told of one that is open. The
//! same in every system, so that a field that is added is added once.

const stdx = @import("stdx");
const ClipboardMemory = @import("clipboard.zig").ClipboardMemory;
const Size = @import("event.zig").Size;

/// Of the app and its first window.
pub const Options = struct {
    title: [*:0]const u8,
    /// Of the desktop files of Linux. On a Mac it is written in the bundle of the app.
    app_id: [*:0]const u8,
    /// The desktop may choose another. A layer has its own.
    size: Size,
    /// To copy and paste. It must outlive the window.
    clipboard: ?*ClipboardMemory = null,
    /// Null for a normal window. There is none on a Mac nor on Windows.
    layer: ?stdx.Layer = null,
    title_bar: stdx.TitleBarBy = .desktop,
    /// Zero for no limit.
    size_min: Size = .{ .width = 0, .height = 0 },
    /// Whether it hears the pointer.
    takes_input: bool = true,
    backdrop: stdx.Backdrop = .solid,
    /// Where it takes the whole screen, if it does. The desktop places the rest.
    display: ?stdx.DisplayIndex = null,
    /// Nothing of it is on Linux nor on Windows.
    mac: stdx.MacOptions = .{},
};

/// Another window of the same app.
pub const WindowOptions = struct {
    title: [*:0]const u8,
    app_id: [*:0]const u8,
    size: Size,
    /// A child of the first window, of a fixed size, which the desktop keeps over it.
    dialog: bool = false,
    title_bar: stdx.TitleBarBy = .desktop,
    size_min: Size = .{ .width = 0, .height = 0 },
    takes_input: bool = true,
    layer: ?stdx.Layer = null,
    backdrop: stdx.Backdrop = .solid,
    display: ?stdx.DisplayIndex = null,
};

/// For the graphics card. In X11 the display is the connection, the surface is a number, and it has
/// to know how the screen shows colors.
pub const Handles = struct {
    display: *anyopaque,
    surface: *anyopaque,
    /// Only in X11.
    x11_visual: ?u32 = null,
};
