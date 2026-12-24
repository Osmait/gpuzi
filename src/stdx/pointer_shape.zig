//! The shape of the pointer over an element. The names are the ones of CSS, which the cursor shape
//! protocol of Wayland also uses.

pub const PointerShape = enum(u8) {
    default,
    /// Over something that does something when clicked, such as a link.
    pointer,
    text,
    wait,
    progress,
    help,
    crosshair,
    move,
    not_allowed,
    grab,
    grabbing,
    ew_resize,
    ns_resize,
    nesw_resize,
    nwse_resize,
    col_resize,
    row_resize,
    zoom_in,
    zoom_out,
    /// It is not seen while it is there.
    none,
};
