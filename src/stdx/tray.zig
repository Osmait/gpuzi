//! The icon of an app in the corner of the desktop where the ones that go on without a window are:
//! the tray of Linux, and the end of the bar of menus of a Mac.

const std = @import("std");
const Action = @import("action.zig").Action;
const ActionMark = @import("action.zig").ActionMark;
const AppMenuItem = @import("app_menu.zig").AppMenuItem;
const WindowIcon = @import("window.zig").WindowIcon;

pub const Tray = struct {
    /// The name of the app or what it is doing, for who does not see the picture. It is also shown
    /// under the mouse.
    title: []const u8,
    /// On a Mac it is 18 points wide, so 36 pixels are the exact ones for most of their screens.
    /// Others show it with the size of their bar.
    picture: WindowIcon.Pixels,
    /// Only the shape of the picture counts, and the desktop paints it with the color of what is
    /// written in its bar. A Mac does it. Elsewhere the picture is shown as it is.
    is_symbol: bool = false,
    /// The entries of the menu, and none for no menu. Whoever showed the tray hears what is chosen
    /// in it, and not who answers an action in a window, because there may be none. So an entry is
    /// gray only when it says so. The ones that the system does are left out.
    menu: []const AppMenuItem = &.{},
    click: Click = .opens_menu,

    /// What the main button does. The other one always opens the menu.
    pub const Click = enum(u8) {
        /// As the other one. Without a menu it is told.
        opens_menu,
        /// The app hears it. Some desktops open the menu all the same, so what a click does has to
        /// be in the menu too.
        is_told,
    };
};

/// The room that is reserved for it at the start.
pub const TrayOptions = struct {
    /// The most entries of its menu, with the lines, and with the ones of the menus inside of it.
    entries_max: u16 = 32,
    /// The most bytes of its title and of all the entries.
    text_bytes_max: u32 = 2 << 10,
    /// Of the largest picture, in pixels: from 1 to 512.
    side_max: u16 = 64,
};

/// What became of it, or what the person did there.
pub const TrayNews = packed struct(u64) {
    what: What,
    unused: u8 = 0,
    /// Of the action, when it is `chosen`.
    value: u16 = 0,
    group: u32 = 0,

    pub const What = enum(u8) {
        /// This desktop has a tray, and the icon is in it. An app that wants to go on without a
        /// window waits for this one.
        shown,
        /// This desktop has none, or it went away. When there is one later it is `shown`.
        missing,
        /// The person clicked on it.
        pressed,
        /// The person chose an entry of its menu: `as` says which one.
        chosen,
    };

    pub fn of(what: What) TrayNews {
        return .{ .what = what };
    }

    /// For example `.choice(.of(Entry.quit))`.
    pub fn choice(action: Action) TrayNews {
        const mark: ActionMark = .of(action);
        return .{ .what = .chosen, .value = mark.value, .group = mark.group };
    }

    /// What was chosen. Null when nothing was, and when it belongs to another enum.
    pub fn as(news: TrayNews, comptime Actions: type) ?Actions {
        if (news.what != .chosen) return null;
        const mark: ActionMark = .{ .value = news.value, .group = news.group };
        return mark.as(Actions);
    }
};

test "tray: what was chosen is a value of the enum of its entries" {
    const Entry = enum { show, quit };
    const Other = enum { show, quit };
    try std.testing.expectEqual(Entry.quit, TrayNews.choice(.of(Entry.quit)).as(Entry).?);
    try std.testing.expectEqual(null, TrayNews.choice(.of(Entry.quit)).as(Other));
    try std.testing.expectEqual(null, TrayNews.of(.pressed).as(Entry));
}
