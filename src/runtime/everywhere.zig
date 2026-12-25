//! What an app hears when none of its windows has the focus, and also when it has none: its icon in
//! the tray, and the shortcuts that it hears in any app. Each of them has one listener, the one of
//! who asked last.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");

const no_tray = "an app showed a tray, and `Ui.Options.sources.desktop.tray` is null";
const no_desktop = "an app asked for shortcuts, and `Ui.Options.sources.desktop` is null";

pub const Everywhere = struct {
    on_tray: ?core.HandlerOf(stdx.TrayNews) = null,
    on_shortcuts: ?core.HandlerOf(stdx.GlobalShortcutNews) = null,

    pub fn show_tray(
        everywhere: *Everywhere,
        sources: *platform.Sources,
        shown: stdx.Tray,
        listener: core.HandlerOf(stdx.TrayNews),
    ) error{TrayFull}!void {
        const desktop = if (sources.desktop) |*some| some else @panic(no_tray);
        if (!desktop.has_tray()) @panic(no_tray);
        try desktop.show_tray(shown);
        everywhere.on_tray = listener;
    }

    /// Nothing else is heard of it.
    pub fn hide_tray(everywhere: *Everywhere, sources: *platform.Sources) void {
        const desktop = if (sources.desktop) |*some| some else return;
        if (!desktop.has_tray()) return;
        desktop.show_tray(null) catch unreachable;
        everywhere.on_tray = null;
    }

    pub fn ask_global_shortcuts(
        everywhere: *Everywhere,
        sources: *platform.Sources,
        asked: []const stdx.GlobalShortcut,
        listener: core.HandlerOf(stdx.GlobalShortcutNews),
    ) error{ShortcutsFull}!void {
        const desktop = if (sources.desktop) |*some| some else @panic(no_desktop);
        try desktop.ask_global_shortcuts(asked);
        everywhere.on_shortcuts = listener;
    }

    pub fn hear(
        everywhere: *const Everywhere,
        store: *core.Store,
        news: platform.DesktopNews,
    ) void {
        switch (news) {
            .tray => |tray| if (everywhere.on_tray) |listener| {
                _ = store.dispatch(listener.with(tray));
            },
            .global_shortcut => |said| if (everywhere.on_shortcuts) |listener| {
                _ = store.dispatch_told(listener.with(said.news), said.keys);
            },
            else => unreachable,
        }
    }
};
