//! What an element is, for somebody who does not see it (ADR 0051).
//!
//! A view says it with `Builder.say`. Nothing is kept of it between frames: it is asked for again
//! when a screen reader wants to know (`reading.zig`).

const HandlerOf = @import("handler.zig").HandlerOf;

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
    /// A number that is written, or changed in steps.
    number_field,
    progress_bar,
    /// Shows one of several, and opens a list of them.
    combo_box,
    text_field,
    text_area,
    menu_item,
    menu_item_check,
    tab,
    list_item,
    /// Of a tree. How deep it is goes in `Access.level`.
    tree_item,
    /// Of a table, with its place in `Access.cell`.
    cell,
    column_header,
    row_header,
    separator,
    tooltip,
    /// Something that has to be known now, such as why it did not work.
    alert,
    /// How things are, such as the last line of a window.
    status,
    // From here on they hold others.
    window,
    group,
    radio_group,
    list,
    tree,
    /// How many it has goes in `Access.cells`.
    table,
    table_row,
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
    /// Some of what it stands for is checked and some is not.
    is_mixed: bool = false,
    /// It is not ready yet.
    is_busy: bool = false,
    /// It has to be filled.
    is_required: bool = false,
    /// What is written in it cannot be taken.
    is_wrong: bool = false,
    /// It is read, and not written.
    is_read_only: bool = false,
    /// Several of what is inside may be chosen at once.
    is_multiple: bool = false,
    // The frame knows the rest.
    takes_focus: bool = false,
    has_focus: bool = false,
    /// Some of it is inside the window, and not cut by what is around it.
    is_seen: bool = false,
    /// Nothing out of it takes input.
    is_modal: bool = false,
};

pub const Access = struct {
    role: Role,
    /// Empty when the texts inside are its name. It is copied.
    name: []const u8 = "",
    /// What else there is to know, which is said after the rest. It is copied, as all these texts.
    description: []const u8 = "",
    /// The keys that do the same, as people write them. It only tells: `Keys` is what hears them.
    shortcut: []const u8 = "",
    /// Always the same in every language, for the programs that test an app from outside.
    id: []const u8 = "",
    states: States = .{},
    value: ?Value = null,
    /// Its place among others of its kind, when not all of them are described, as in a long list.
    row: ?Row = null,
    /// Of a cell or a header.
    cell: ?Cell = null,
    /// Of a table: how many there are, also of those that are not described.
    cells: ?Cells = null,
    /// How deep it is, from 1: of a heading, or of an item of a tree. Zero says nothing.
    level: u8 = 0,
    orientation: ?Orientation = null,

    pub const Value = struct {
        now: f32,
        min: f32 = 0,
        max: f32 = 1,
        /// How much one step changes. Zero when nobody knows.
        step: f32 = 0,
        /// What is said in place of the number, such as "medium".
        text: []const u8 = "",
        /// Who puts another one, for who does it by voice and not with the keys or the mouse.
        on_set: ?HandlerOf(f32) = null,
    };

    pub const Row = struct { index: u32, count: u32 };

    /// Both from zero.
    pub const Cell = struct { row: u32, column: u32 };

    pub const Cells = struct { rows: u32, columns: u32 };

    pub const Orientation = enum { horizontal, vertical };
};
