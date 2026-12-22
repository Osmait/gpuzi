//! What an app and the desktop say to each other about a window. It is here because the layer that
//! talks to the desktop and the one of the views do not know each other.

const DropKind = @import("desktop.zig").DropKind;

/// How the desktop shows a window now. It arrives with its size, so a frame is never drawn with one
/// of them old.
pub const WindowState = struct {
    is_maximized: bool = false,
    is_full_screen: bool = false,
    /// The desktop draws a title bar around the window, or the window is of a kind without one.
    /// Otherwise the app draws its own, as with `gpuzi.TitleBar`.
    has_title_bar: bool = true,
    /// Its edges are of the app, so pulling them has to be asked for. `Ui` does it.
    has_own_edges: bool = false,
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

/// What an app asks of the desktop for one of its windows. The desktop may not do it: a tiling one
/// does not minimize, for example. What it did is seen in `WindowState`.
pub const WindowCommand = union(enum) {
    /// It has to stay until the function that asks returns, and for as long as it does not change.
    title: [:0]const u8,
    /// In units of the app. Zero for no limit.
    size_min: [2]u32,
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
    /// Whether what is dragged over the window may be let go where it is now, and as what.
    take_drop: ?DropKind,
    /// To the front and with the focus. Compositors believe it only with a word that they gave to
    /// who the person pressed, such as a notice, which does this by itself.
    raise: [:0]const u8,
};
