//! The menus that a Mac shows at the top of the screen, and the one of its Dock (ADR 0113).

const std = @import("std");
const Action = @import("action.zig").Action;
const Shortcut = @import("action.zig").Shortcut;

pub const AppMenu = struct {
    /// Of the first menu the system shows the name of the app instead.
    title: [:0]const u8,
    items: []const AppMenuItem,
};

pub const AppMenuItem = union(enum) {
    /// Between two groups.
    line,
    /// Another menu, which opens at the side.
    menu: AppMenu,
    /// Gray while nobody answers it, and done as if its shortcut was pressed. The shortcut is
    /// written beside it.
    action: struct {
        title: [:0]const u8,
        action: Action,
        is_checked: bool = false,
        /// Gray, whoever answers it. In the menu of a `Tray` nothing else makes it so.
        is_disabled: bool = false,
    },
    /// The system does it.
    system: struct { title: [:0]const u8, does: SystemItem },

    /// For example `.of("Open…", Action.open)`.
    pub fn of(title: [:0]const u8, action: anytype) AppMenuItem {
        return .{ .action = .{ .title = title, .action = .of(action) } };
    }
};

pub const SystemItem = enum {
    /// The window with the name, the icon and the version, which come from the bundle.
    about,
    /// What other apps offer for what is chosen here.
    services,
    hide,
    hide_others,
    show_all,
    /// As when the first window is closed.
    quit,
    minimize,
    zoom,
    full_screen,
    close,
    /// Emoji and symbols, which are written where the caret is.
    symbols,
    next_tab,
    previous_tab,
    /// All the windows as tabs of one.
    merge_tabs,
};

/// What an app has in both places. It has to stay while the app runs.
pub const AppMenus = struct {
    bar: []const AppMenu = &.{},
    /// Over the ones that the Dock puts there itself.
    dock: []const AppMenuItem = &.{},
};

/// The same, and what a menu asks before it opens.
pub const AppMenusAsked = struct {
    menus: AppMenus,
    shortcuts: []const Shortcut,
    context: *anyopaque,
    /// Whether somebody answers this action now.
    can_do: *const fn (*anyopaque, Action) bool,
};

/// How many menus may be one inside of another.
pub const menu_depth_max = 8;

/// The keys of an action, in one press. The first ones that are written for it.
pub fn stroke_of_action(list: []const Shortcut, action: Action) ?@import("stroke.zig").Stroke {
    for (list) |shortcut| {
        if (shortcut.then == null and std.meta.eql(shortcut.action, action)) return shortcut.stroke;
    }
    return null;
}

test "app menu: an action is shown with its first shortcut of one press" {
    const Sample = enum { open, close };
    const o = try @import("stroke.zig").Stroke.parse("ctrl+o");
    const k = try @import("stroke.zig").Stroke.parse("ctrl+k");
    const list = [_]Shortcut{
        .{ .stroke = k, .then = o, .action = .of(Sample.open) },
        .{ .stroke = o, .action = .of(Sample.open) },
    };
    try std.testing.expectEqual(o, stroke_of_action(&list, .of(Sample.open)).?);
    try std.testing.expectEqual(null, stroke_of_action(&list, .of(Sample.close)));
}
