//! A shortcut that an app hears also while another one has the focus. The desktop decides about it,
//! and on some of them the person does.

const std = @import("std");
const Action = @import("action.zig").Action;
const ActionMark = @import("action.zig").ActionMark;
const Stroke = @import("stroke.zig").Stroke;

pub const GlobalShortcut = struct {
    /// Which one it is for the app.
    action: Action,
    /// And for the desktop, which may keep under it what the person chose from one run of the app
    /// to the next. So it is always the same.
    name: []const u8,
    /// What it does, for the person who decides about it.
    description: []const u8,
    /// The keys that the app would like. The person may choose others.
    stroke: Stroke,

    pub const name_max = 63;
    /// How many an app may have, whatever it asks for at the start.
    pub const count_max = 64;

    /// For example `.of("Show the notes", Global.show, "ctrl+alt+n")`. The desktop knows it by the
    /// name of the value. Keys that are not a shortcut do not compile.
    pub fn of(
        description: []const u8,
        action: anytype,
        comptime keys: []const u8,
    ) GlobalShortcut {
        return .{
            .action = .of(action),
            .name = @tagName(action),
            .description = description,
            .stroke = comptime Stroke.parse(keys) catch |failure| {
                @compileError("\"" ++ keys ++ "\" is not a shortcut: " ++ @errorName(failure));
            },
        };
    }
};

/// What became of a shortcut that was asked for, or that somebody pressed it.
pub const GlobalShortcutNews = packed struct(u64) {
    what: What,
    unused: u8 = 0,
    /// Of its action.
    value: u16,
    group: u32,

    pub const What = enum(u8) {
        /// It is heard from now on. `Context.told` has its keys as this desktop writes them, to
        /// show them to the person: they may not be the ones that the app asked for. It is told
        /// again when they change.
        ready,
        /// It is not heard: the person said no, or somebody else has the keys. Also later, when
        /// the person takes it from the app.
        refused,
        /// This desktop has nothing like it.
        missing,
        /// The person pressed it, whatever app has the focus.
        pressed,
    };

    pub fn of(what: What, action: Action) GlobalShortcutNews {
        const mark: ActionMark = .of(action);
        return .{ .what = what, .value = mark.value, .group = mark.group };
    }

    /// Which one it is about. Null when it belongs to another enum.
    pub fn as(news: GlobalShortcutNews, comptime Actions: type) ?Actions {
        const mark: ActionMark = .{ .value = news.value, .group = news.group };
        return mark.as(Actions);
    }
};

test "global shortcut: the news say which one they are about, by its name in the app" {
    const Global = enum { show, pause };
    const Other = enum { show, pause };
    const asked: GlobalShortcut = .of("Pause", Global.pause, "ctrl+alt+p");
    try std.testing.expectEqualStrings("pause", asked.name);
    const news: GlobalShortcutNews = .of(.pressed, asked.action);
    try std.testing.expectEqual(Global.pause, news.as(Global).?);
    try std.testing.expectEqual(null, news.as(Other));
}
