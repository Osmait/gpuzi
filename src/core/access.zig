//! What an element is, for somebody who does not see it (ADR 0051).
//!
//! A view says it with `Builder.say`. Nothing is kept of it between frames: it is asked for again
//! when a screen reader wants to know (`reading.zig`).

/// What people know it as. A screen reader says it after the name, and it decides which keys it
/// teaches.
pub const Role = enum(u8) {
    /// Only text. What an element with a text is when it says nothing else.
    label,
    heading,
    link,
    image,
    button,
    /// Opens a menu.
    menu_button,
    check_box,
    switch_,
    radio_button,
    slider,
    progress_bar,
    /// Shows one of several, and opens a list of them.
    combo_box,
    text_field,
    text_area,
    menu_item,
    menu_item_check,
    tab,
    list_item,
    separator,
    tooltip,
    // From here on they hold others.
    window,
    group,
    radio_group,
    list,
    menu,
    tab_list,
    tool_bar,
    dialog,

    /// Whether the texts inside are read by themselves. Of the others, they are the name.
    pub fn holds(role: Role) bool {
        return @backingInt(role) >= @backingInt(Role.window);
    }

    pub fn is_written_in(role: Role) bool {
        return role == .text_field or role == .text_area;
    }
};

pub const States = packed struct(u16) {
    /// It is there and does not answer now.
    is_disabled: bool = false,
    /// Of a check box, a switch, a radio button or an entry of a menu.
    is_checked: bool = false,
    /// Of a row, a tab or an option.
    is_chosen: bool = false,
    /// It opens and closes, and whether it is open.
    can_open: bool = false,
    is_open: bool = false,
    /// What it shows is only a hint of what to write there.
    is_empty: bool = false,
    // The frame knows the rest.
    takes_focus: bool = false,
    has_focus: bool = false,
    /// Some of it is inside the window, and not cut by what is around it.
    is_seen: bool = false,
    _: u7 = 0,
};

pub const Access = struct {
    role: Role,
    /// Empty when the texts inside are its name. It is copied.
    name: []const u8 = "",
    states: States = .{},
    value: ?Value = null,
    /// Of a long list, where only the rows that are seen are described.
    row: ?Row = null,

    pub const Value = struct { now: f32, min: f32 = 0, max: f32 = 1 };

    pub const Row = struct { index: u32, count: u32 };
};
