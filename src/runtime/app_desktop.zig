//! What the app asks of the desktop, and who hears what it says: the look of the computer, the
//! files that the person chose, a secret, a screen of another program, a notice, a menu and a link.
//!
//! Each answer is for the window that it was asked from. Only `tell` runs a handler, and it wants
//! to know which one that is.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const answering = @import("answering.zig");
const Everywhere = @import("everywhere.zig").Everywhere;
const Ui = @import("ui.zig").Ui;
const WindowIndex = stdx.WindowIndex;

/// Who hears the pictures of the screens: `Ui.hear_screens`.
pub const ScreenHearer = struct {
    context: *anyopaque,
    hear: *const fn (*anyopaque, stdx.VideoIndex, *const stdx.VideoFrame) void,
};

/// Who asked for something, and from which window.
fn Asked(comptime Answer: type) type {
    return struct {
        handler: core.HandlerOf(Answer),
        window: WindowIndex,

        /// The first one takes the place of a window that closed.
        fn forget(asked: *@This(), window: WindowIndex) void {
            if (asked.window == window) asked.window = .main;
        }
    };
}

pub const AppDesktop = struct {
    colors_listener: ?core.HandlerOf(stdx.ColorScheme) = null,
    sleep_listener: ?core.HandlerOf(bool) = null,
    links_listener: ?core.Handler = null,
    /// What the system shows of the app outside of its windows.
    menus: ?stdx.AppMenus = null,
    /// Which change of the shortcuts the menus of the system show.
    shortcuts_shown: u32 = 0,
    /// Who hears what was chosen in the dialog of each window, also when it closed meanwhile.
    on_files: [platform.windows_max]?Asked(stdx.FilesAnswer) = @splat(null),
    on_secret: ?Asked(stdx.SecretAnswer) = null,
    /// Who asked for a screen of another program, for each video.
    on_screens: [stdx.videos_max]?ScreenListener = @splat(null),
    screen_hearer: ?ScreenHearer = null,
    notice_listeners: [platform.notices_max]NoticeListener = @splat(.{}),
    everywhere: Everywhere = .{},

    const ScreenListener = struct {
        asked: Asked(stdx.ScreenNews),
        /// That it was told last.
        size: [2]u16 = @splat(0),
    };

    const NoticeListener = struct {
        /// Zero when nobody uses this one.
        ticket: u32 = 0,
        /// Its window shows it, and a press on the notice brings that one to the front.
        asked: Asked(stdx.NoticeNews) = .{ .handler = undefined, .window = .main },
    };

    /// What a view may ask for.
    pub fn access(ui: *Ui) core.DesktopAccess {
        return .{
            .context = ui,
            .choose_files = &choose_files,
            .ask_secret = &ask_secret,
            .show_screen = &show_screen,
            .stop_screen = &stop_screen,
            .open_link = &open_link,
            .open_file = &open_file,
            .show_in_folder = &show_in_folder,
            .tell_file = &tell_file,
            .show_notice = &show_notice,
            .set_badge = &set_badge,
            .close_notice = &close_notice,
            .show_tray = &show_tray,
            .hide_tray = &hide_tray,
            .ask_global_shortcuts = &ask_global_shortcuts,
        };
    }

    /// Runs what the app has for an answer, in the window that it was asked from. Null is for what
    /// nobody asked: it is of the window where the person writes, because the mouse may be over
    /// any other on its way to a menu. False when the app is stopped, and hears nothing.
    fn tell(ui: *Ui, asked_from: ?WindowIndex, handler: core.Handler, told: []const u8) bool {
        if (answering.is_stopped(ui)) return false;
        const window = asked_from orelse ui.focus_window;
        answering.turn_to(ui, answering.still_open(ui, window));
        // Whoever would hear it may be gone.
        _ = ui.store.dispatch_told(handler, told);
        return true;
    }

    /// It closed, and another one may open in its place, which asked for none of this. A notice
    /// stays when its window is gone, and what was asked is still answered.
    pub fn forget_window(desktop: *AppDesktop, window: WindowIndex) void {
        for (&desktop.on_files) |*one| if (one.*) |*asked| asked.forget(window);
        if (desktop.on_secret) |*asked| asked.forget(window);
        for (&desktop.on_screens) |*one| if (one.*) |*listener| listener.asked.forget(window);
        for (&desktop.notice_listeners) |*one| one.asked.forget(window);
    }

    /// Whether the app may have changed.
    pub fn hear(desktop: *AppDesktop, ui: *Ui, news: platform.DesktopNews) bool {
        const store = &ui.store;
        switch (news) {
            .color_scheme => |scheme| {
                store.color_scheme = scheme;
                store.wake_desktop_readers();
                const listener = desktop.colors_listener orelse return true;
                _ = tell(ui, null, listener.with(scheme), "");
            },
            .reduces_motion, .text_scale, .title_buttons, .saves_power => keep(store, news),
            .heat, .keyboard_layout, .display, .notice_access => keep(store, news),
            .sleeps => |sleeps| {
                const listener = desktop.sleep_listener orelse return false;
                return tell(ui, null, listener.with(sleeps), "");
            },
            .menu => |action| {
                // Whoever answered when the menu opened may be gone.
                const frame = ui.frame_of(answering.window_of_keys(ui));
                return tell(ui, null, frame.answer(action) orelse return false, "");
            },
            .links => |links| {
                // Also when nothing was given: then the person only wants to see the app.
                if (ui.sources.desktop) |*some| if (some.take_call()) |word| {
                    ui.raise(.main, word);
                };
                return tell_links(ui, desktop.links_listener orelse return false, links);
            },
            .files => |files| {
                const listener = &desktop.on_files[files.window.index()];
                const asked = listener.* orelse return false;
                listener.* = null;
                return tell(ui, asked.window, asked.handler.with(files.answer), files.paths);
            },
            .secret => |secret| desktop.hear_secret(ui, secret.answer, secret.told),
            .screen => |screen| desktop.hear_screen(ui, screen),
            .notice => |notice| desktop.hear_notice(ui, notice),
            .tray => |tray| {
                const listener = desktop.everywhere.on_tray orelse return false;
                return tell(ui, null, listener.with(tray), "");
            },
            .global_shortcut => |said| {
                const listener = desktop.everywhere.on_shortcuts orelse return false;
                return tell(ui, null, listener.with(said.news), said.keys);
            },
        }
        return true;
    }

    /// What the views read when they are described.
    fn keep(store: *core.Store, news: platform.DesktopNews) void {
        switch (news) {
            .reduces_motion => |reduces| store.reduces_motion = reduces,
            .text_scale => |scale| store.text_scale = scale,
            .title_buttons => |buttons| store.title_buttons = buttons,
            .saves_power => |saves| store.saves_power = saves,
            .heat => |heat| store.heat = heat,
            .notice_access => |said| store.notice_access = said,
            .keyboard_layout => |name| store.keyboard_layout = .of(name),
            .display => |display| store.displays[display.number] = .parse(display.told),
            else => unreachable,
        }
        store.wake_desktop_readers();
    }

    /// The system writes a file as a link, with a space as `%20`. The app hears its path.
    fn tell_links(ui: *Ui, listener: core.Handler, links: []const u8) bool {
        // The last one may come without what ends it.
        var room: [platform.links_size_max + 1]u8 = undefined;
        // A path with its mark is shorter than its link, so what fits as links fits so too.
        if (links.len > platform.links_size_max) {
            stdx.log.warn("{d} bytes of links are too many to open", .{links.len});
            return false;
        }
        var size: usize = 0;
        var each = std.mem.tokenizeScalar(u8, links, 0);
        while (each.next()) |link| {
            if (std.ascii.isControl(link[0])) continue;
            if (platform.path_of(link, room[size + 1 ..][0 .. link.len - 1])) |path_size| {
                room[size] = stdx.Links.file_mark;
                size += 1 + path_size;
            } else {
                @memcpy(room[size..][0..link.len], link);
                room[size + link.len] = 0;
                size += link.len + 1;
            }
        }
        return tell(ui, null, listener, room[0..size]);
    }

    fn hear_secret(
        desktop: *AppDesktop,
        ui: *Ui,
        answer: stdx.SecretAnswer,
        told: []const u8,
    ) void {
        // The one that hears it may ask for the next one, which goes where this one was.
        var room: [stdx.secret_told_max]u8 = undefined;
        @memcpy(room[0..told.len], told);
        defer std.crypto.secureZero(u8, room[0..told.len]);
        ui.sources.desktop.?.close_secret();
        const asked = desktop.on_secret orelse return;
        desktop.on_secret = null;
        _ = tell(ui, asked.window, asked.handler.with(answer), room[0..told.len]);
    }

    fn hear_screen(desktop: *AppDesktop, ui: *Ui, news: stdx.ScreenNews) void {
        const video = news.video;
        const listener = if (desktop.on_screens[video]) |*one| one else return;
        var told = news;
        if (news.what == .shown) {
            const size = [2]u16{ news.width, news.height };
            if (desktop.show_picture(ui, video, size)) {
                if (std.meta.eql(listener.size, size)) return;
                listener.size = size;
            } else {
                ui.sources.desktop.?.stop_screen(video);
                told = .{ .what = .too_large, .video = video };
            }
        }
        const asked = listener.asked;
        if (told.what != .shown) {
            ui.show_video(video, null) catch unreachable;
            desktop.on_screens[video] = null;
        }
        _ = tell(ui, asked.window, asked.handler.with(told), "");
    }

    /// False when it does not fit. A recording only has its size.
    fn show_picture(
        desktop: *const AppDesktop,
        ui: *Ui,
        video: stdx.VideoIndex,
        size: [2]u16,
    ) bool {
        if (!ui.videos.fits_screen(video, size[0], size[1])) return false;
        const frame = ui.sources.desktop.?.screen_frame(video) orelse return true;
        if (desktop.screen_hearer) |hearer| hearer.hear(hearer.context, video, &frame);
        ui.show_video(video, frame) catch return false;
        return true;
    }

    fn hear_notice(desktop: *AppDesktop, ui: *Ui, news: stdx.NoticeNews) void {
        if (answering.is_stopped(ui)) return;
        const listener = for (&desktop.notice_listeners) |*one| {
            if (one.ticket == news.ticket) break one;
        } else return;
        const asked = listener.asked;
        if (news.what == .opened) if (ui.sources.desktop.?.take_token()) |token| {
            ui.raise(asked.window, token);
        };
        if (news.what == .closed) listener.* = .{};
        _ = tell(ui, asked.window, asked.handler.with(news), "");
    }

    pub fn show_menus(desktop: *AppDesktop, ui: *Ui) void {
        desktop.shortcuts_shown = ui.store.shortcuts_change;
        const menus = desktop.menus orelse return;
        const opener = ui.opener orelse return;
        const set = opener.set_menus orelse return;
        set(opener.context, .{
            .menus = menus,
            .shortcuts = ui.store.shortcuts,
            .context = ui,
            .can_do = &can_do,
        });
    }

    fn can_do(context: *anyopaque, action: core.Action) bool {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (answering.is_stopped(ui)) return false;
        return ui.frame_of(answering.window_of_keys(ui)).answer(action) != null;
    }

    /// What the desktop calls the window whose input is being answered.
    fn name_here(ui: *Ui) []const u8 {
        const opener = ui.opener orelse return "";
        return opener.name(opener.context, ui.at);
    }

    fn choose_files(
        context: *anyopaque,
        asked: stdx.FilesAsked,
        listener: core.HandlerOf(stdx.FilesAnswer),
    ) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const desktop = &ui.sources.desktop.?;
        if (!desktop.choose_files(ui.at, name_here(ui), asked)) {
            stdx.log.warn("window {d} waits for the files of another dialog", .{ui.at});
            return;
        }
        ui.desktop.on_files[ui.at.index()] = .{ .handler = listener, .window = ui.at };
    }

    fn ask_secret(
        context: *anyopaque,
        asked: stdx.SecretAsked,
        listener: core.HandlerOf(stdx.SecretAnswer),
    ) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.sources.desktop.?.ask_secret(asked)) {
            stdx.log.warn("the app waits for the answer about another secret", .{});
            // Later, as every answer: one that asks again at once would go around without end.
            _ = ui.store.timers.after(listener.with(.failed), 0) catch .none;
            return;
        }
        ui.desktop.on_secret = .{ .handler = listener, .window = ui.at };
    }

    fn show_screen(
        context: *anyopaque,
        asked: stdx.ScreenAsked,
        listener: core.HandlerOf(stdx.ScreenNews),
    ) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        if (!ui.sources.desktop.?.show_screen(name_here(ui), asked)) {
            stdx.log.warn("video {d} shows a screen already", .{asked.video});
            return;
        }
        ui.desktop.on_screens[asked.video] = .{
            .asked = .{ .handler = listener, .window = ui.at },
        };
    }

    fn stop_screen(context: *anyopaque, video: stdx.VideoIndex) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        const listener = &ui.desktop.on_screens[video];
        if (listener.* == null) return;
        listener.* = null;
        ui.sources.desktop.?.stop_screen(video);
        ui.show_video(video, null) catch unreachable;
    }

    fn open_link(context: *anyopaque, link: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.open_link(name_here(ui), link);
    }

    fn open_file(context: *anyopaque, path: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.open_file(name_here(ui), path);
    }

    fn show_in_folder(context: *anyopaque, path: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.show_in_folder(name_here(ui), path);
    }

    fn tell_file(context: *anyopaque, wish: stdx.FileWish, path: []const u8) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.tell_file(name_here(ui), wish, path);
    }

    fn show_notice(
        context: *anyopaque,
        notice: stdx.Notice,
        listener: core.HandlerOf(stdx.NoticeNews),
    ) u32 {
        const ui: *Ui = @ptrCast(@alignCast(context));
        stdx.check_limits("Notice", .{ .buttons = notice.buttons.len }, .{
            .buttons = stdx.LimitRule{ .least = 0, .most = stdx.Notice.buttons_max },
        });
        const ticket = ui.sources.desktop.?.show_notice(notice);
        // The same one that the desktop forgets when there are too many.
        var free = &ui.desktop.notice_listeners[0];
        for (&ui.desktop.notice_listeners) |*one| if (one.ticket < free.ticket) {
            free = one;
        };
        free.* = .{ .ticket = ticket, .asked = .{ .handler = listener, .window = ui.at } };
        return ticket;
    }

    fn set_badge(context: *anyopaque, count: u32) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.set_badge(count);
    }

    fn close_notice(context: *anyopaque, ticket: u32) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.sources.desktop.?.close_notice(ticket);
    }

    fn show_tray(
        context: *anyopaque,
        shown: stdx.Tray,
        listener: core.HandlerOf(stdx.TrayNews),
    ) error{TrayFull}!void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.desktop.everywhere.show_tray(&ui.sources, shown, listener);
    }

    fn hide_tray(context: *anyopaque) void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        ui.desktop.everywhere.hide_tray(&ui.sources);
    }

    fn ask_global_shortcuts(
        context: *anyopaque,
        asked: []const stdx.GlobalShortcut,
        listener: core.HandlerOf(stdx.GlobalShortcutNews),
    ) error{ShortcutsFull}!void {
        const ui: *Ui = @ptrCast(@alignCast(context));
        return ui.desktop.everywhere.ask_global_shortcuts(&ui.sources, asked, listener);
    }
};
