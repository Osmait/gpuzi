//! What an app and the desktop say to each other about a window. It is here because the layer that
//! talks to the desktop and the one of the views do not know each other.

const std = @import("std");
const DropKind = @import("desktop.zig").DropKind;

/// Which window of the app, of those that `Options.windows` reserved. It is a type of its own so
/// that nothing else that is counted can take its place (ADR 0096).
pub const WindowIndex = enum(u8) {
    /// The one that the app opens with. Closing it ends the app.
    main = 0,
    _,

    pub fn of(number: usize) WindowIndex {
        return @fromBackingInt(@intCast(number));
    }

    pub fn index(window: WindowIndex) u8 {
        return @backingInt(window);
    }
};

/// How the desktop shows a window now. It arrives with its size, so a frame is never drawn with one
/// of them old.
pub const WindowState = struct {
    is_maximized: bool = false,
    is_full_screen: bool = false,
    /// The person writes in it. `Ui` knows it by the focus, and a platform leaves it out.
    is_active: bool = false,
    /// What it measures, in units of the app. `Ui` knows it by the frame, and a platform leaves it
    /// out. Of one element alone it is `Context.size_of`.
    size: [2]f32 = .{ 0, 0 },
    /// The desktop draws a title bar around the window, or the window is of a kind without one.
    /// Otherwise the app draws its own, as with `gpuzi.TitleBar`.
    has_title_bar: bool = true,
    /// Its edges are of the app, so pulling them has to be asked for. `Ui` does it.
    has_own_edges: bool = false,
    /// What the buttons of the system take in the corner at the top left, over what the app draws.
    /// A Mac has them there when the app draws its title bar. Nothing of the app goes below them,
    /// and it draws none of its own. Zero where there are none, as on Linux.
    system_buttons: Size = .{ .width = 0, .height = 0 },
};

/// A copy of the title of a window, cut if it is longer.
pub const WindowTitle = struct {
    bytes: [bytes_max:0]u8 = @splat(0),
    size: u8 = 0,

    pub const bytes_max = 255;

    pub fn of(text: []const u8) WindowTitle {
        var title: WindowTitle = .{};
        var size = @min(text.len, bytes_max);
        // Not in the middle of a letter, which would be no text for the desktop.
        while (size > 0 and size < text.len and text[size] & 0xc0 == 0x80) size -= 1;
        @memcpy(title.bytes[0..size], text[0..size]);
        title.size = @intCast(size);
        return title;
    }

    pub fn slice(title: *const WindowTitle) [:0]const u8 {
        return title.bytes[0..title.size :0];
    }
};

/// Who draws the title bar.
pub const TitleBarBy = enum {
    /// The desktop, where it does. GNOME does not, for example, and there it is of the app.
    desktop,
    /// Always the app, which has something more to put in it.
    app,
};

/// The edge or the corner that is pulled.
pub const WindowEdge = enum {
    top,
    bottom,
    left,
    right,
    top_left,
    top_right,
    bottom_left,
    bottom_right,
};

/// In units of the app, which are pixels only at scale 1.
pub const Size = struct { width: u32, height: u32 };

/// What an app asks of the desktop for one of its windows. The desktop may not do it: a tiling one
/// does not minimize, for example. What it did is seen in `WindowState`.
pub const WindowCommand = union(enum) {
    /// It is copied, and cut after 255 bytes.
    title: [:0]const u8,
    /// In units of the app. Zero for no limit.
    size_min: Size,
    minimize,
    maximize: bool,
    full_screen: bool,
    /// As when the user closes it: closing the first one ends the app.
    close,
    /// The window follows the pointer until the button that is held is let go.
    move,
    /// The same, for an edge.
    pull: WindowEdge,
    /// The menu of the desktop for a window, at a point of it.
    show_menu: [2]i32,
    /// Shows that something here waits for the person, who is in another window. How, the desktop
    /// says: a color in its bar, an icon that jumps, or nothing.
    ask_attention,
    /// While it is so and the window is seen, the screen does not go dark because nobody touches
    /// anything: a video, or a page to read from far away. It ends with the window.
    stay_awake: bool,
    /// Whether what is dragged over the window may be let go where it is now, and as what.
    take_drop: ?DropKind,
};

test "window: a title is copied, and cut between two letters" {
    var room = "notes".*;
    const short: WindowTitle = .of(&room);
    room[0] = 'x';
    try std.testing.expectEqualStrings("notes", short.slice());
    try std.testing.expectEqualStrings("", WindowTitle.of("").slice());
    // 128 letters of 2 bytes are one byte too many.
    const letters: [128][2]u8 = @splat("ñ".*);
    const long: WindowTitle = .of(std.mem.asBytes(&letters));
    try std.testing.expectEqualStrings(std.mem.asBytes(letters[0..127]), long.slice());
}
