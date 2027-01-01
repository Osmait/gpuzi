//! What a Mac does for an app besides its window (ADR 0053): dialogs of files, links, and whether
//! the person prefers light or dark. The books are the ones of `Desktop`, which has no bus here, so
//! the app hears the same answers in the same order as on Linux.
//!
//! The notices are in `notices.zig`.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const Books = @import("../desktop.zig").Desktop;
const DesktopNews = @import("../desktop.zig").DesktopNews;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacGlobalShortcuts = @import("global_shortcuts.zig").MacGlobalShortcuts;
const MacNotices = @import("notices.zig").MacNotices;
const MacScreens = @import("screens.zig").MacScreens;
const MacTray = @import("tray.zig").MacTray;
const PollList = @import("../poll_list.zig").PollList;
const SecretJob = @import("secrets.zig").Job;
const ask_keychain = @import("secrets.zig").ask_keychain;
const objc = stdx.objc;
const post_wake = @import("window.zig").post_wake;
const shared_application = @import("window.zig").shared_application;
const send = objc.send;
const text_of = objc.text_of;
const windows_max = @import("../event.zig").windows_max;
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

extern const NSAppearanceNameAqua: Id;
extern const NSAppearanceNameDarkAqua: Id;
extern const _NSConcreteStackBlock: opaque {};
extern fn fnmatch([*:0]const u8, [*:0]const u8, c_int) callconv(.c) c_int;

/// `FNM_CASEFOLD`. The disks of a Mac do not tell "a.PNG" from "a.png" either.
const any_case: c_int = 0x10;
/// Of one answer, as on Linux.
const paths_max = 256;
const response_ok: isize = 1;
const observed = "effectiveAppearance";

/// What the system is asked for. A test puts its own, so that nothing is opened.
pub const Calls = struct {
    /// Also a file, which is a link to it.
    open_link: *const fn (Id) void = &open_in_workspace,
    set_badge: *const fn (Id) void = &MacDesktop.set_dock_label,
    show_in_folder: *const fn (Id) void = &show_in_finder,
    /// The window and the file may be null: nowhere, and none.
    tell_file: *const fn (window: Id, stdx.FileWish, url: Id) void = &tell_system_of_file,
    /// Runs in a thread of its own, so it touches nothing but its job.
    ask_secret: SecretJob.Ask = &ask_keychain,
    /// The window may be null. `handler` is copied, and called once with the answer.
    show_panel: *const fn (panel: Id, window: Id, handler: *const Handler) void = &show_as_sheet,
};

pub const MacDesktop = struct {
    books: Books,
    /// False with a script, and with a bus that a test brings. Then the books do everything.
    is_own: bool,
    is_scripted: bool,
    calls: Calls = .{},
    notices: MacNotices = .{},
    screens: MacScreens = .{},
    tray: MacTray = .{},
    shortcuts: MacGlobalShortcuts = .{},
    asked: [windows_max]Asked = @splat(.{}),
    /// Hears that the person changed what they prefer. Null until the first wait.
    listener: Id = null,
    hears_power: bool,
    hears_notice_access: bool,
    /// The question that the keychain has.
    secret_job: ?*SecretJob = null,

    pub const Options = Books.Options;

    pub fn init(allocator: std.mem.Allocator, options: Options) error{OutOfMemory}!MacDesktop {
        const is_own = !options.is_scripted and options.address == null;
        var asked = options;
        // Of a bus that some other program may have on this Mac nothing is wanted.
        if (is_own) asked.address = "";
        // Nor of a second one.
        if (is_own) asked.hears_power = false;
        // The center of the system says it, not a bus.
        if (is_own) asked.hears_notice_access = false;
        return .{
            .books = try .init(allocator, asked),
            .is_own = is_own,
            .is_scripted = options.is_scripted,
            .hears_power = is_own and options.hears_power,
            .hears_notice_access = is_own and options.hears_notice_access,
        };
    }

    pub fn deinit(desktop: *MacDesktop, allocator: std.mem.Allocator) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        for (&desktop.asked) |*asked| asked.close();
        // The keychain may still ask the person. Nobody waits for that any more.
        if (desktop.secret_job) |job| job.leave();
        if (desktop.listener) |listener| {
            send(void, shared_application(), "removeObserver:forKeyPath:", .{
                listener, objc.string(observed),
            });
            const workspace = send(Id, objc.class("NSWorkspace"), "sharedWorkspace", .{});
            const center = send(Id, workspace, "notificationCenter", .{});
            send(void, center, "removeObserver:", .{listener});
            const others = send(Id, objc.class("NSNotificationCenter"), "defaultCenter", .{});
            send(void, others, "removeObserver:", .{listener});
            objc.set_owner(listener, null);
            objc.release(listener);
        }
        if (desktop.is_own) desktop.set_badge(0);
        desktop.notices.deinit();
        desktop.screens.deinit();
        desktop.tray.deinit();
        desktop.shortcuts.deinit();
        desktop.books.deinit(allocator);
        desktop.* = undefined;
    }

    // What the app asks for.

    /// As the one of `Desktop`. `parent` is the number of the window, from `MacWindow.name_of`.
    pub fn choose_files(
        desktop: *MacDesktop,
        window: WindowIndex,
        parent: []const u8,
        asked: stdx.FilesAsked,
    ) bool {
        if (!desktop.is_own) return desktop.books.choose_files(window, parent, asked);
        const dialog = desktop.books.start_dialog(window) orelse return false;
        const pool: objc.Pool = .start();
        defer pool.end();
        const place = &desktop.asked[window.index()];
        place.start(desktop, window, asked) catch {
            dialog.state = .answered;
            dialog.answer = .failed;
            return true;
        };
        dialog.state = .open;
        place.over = objc.retain(window_of(parent));
        const handler: Handler = .{ .hearer = objc.retain(place.hearer) };
        desktop.calls.show_panel(place.panel, place.over, &handler);
        return true;
    }

    /// As the one of `Desktop`. The window is gone, and its dialog closes with it.
    pub fn forget(desktop: *MacDesktop, window: WindowIndex) void {
        if (!desktop.is_own) return desktop.books.forget(window);
        const dialog = &desktop.books.dialogs[window.index()];
        if (dialog.state != .open) return;
        const pool: objc.Pool = .start();
        defer pool.end();
        desktop.asked[window.index()].close();
        dialog.state = .answered;
        dialog.answer = .cancelled;
    }

    /// As the one of `Desktop`, with the keychain.
    pub fn ask_secret(desktop: *MacDesktop, asked: stdx.SecretAsked) bool {
        if (!desktop.is_own) return desktop.books.ask_secret(asked);
        const secrets = &desktop.books.secrets;
        if (secrets.state != .idle) return false;
        secrets.kind = asked.kind;
        secrets.state = .elsewhere;
        if (asked.is_good()) {
            desktop.secret_job = .start(asked, desktop.calls.ask_secret);
        }
        if (desktop.secret_job == null) secrets.end(.failed);
        return true;
    }

    /// As the one of `Desktop`.
    pub fn show_screen(desktop: *MacDesktop, parent: []const u8, asked: stdx.ScreenAsked) bool {
        if (!desktop.is_own) return desktop.books.show_screen(parent, asked);
        const screen = &desktop.books.screens[asked.video];
        if (!screen.is_idle()) return false;
        const pool: objc.Pool = .start();
        defer pool.end();
        screen.pretend();
        desktop.screens.ask(&desktop.books, asked);
        desktop.own_hearers();
        return true;
    }

    pub fn stop_screen(desktop: *MacDesktop, video: stdx.VideoIndex) void {
        desktop.books.stop_screen(video);
        if (!desktop.is_own) return;
        const pool: objc.Pool = .start();
        defer pool.end();
        desktop.screens.stop(video);
    }

    pub fn screen_frame(desktop: *const MacDesktop, video: stdx.VideoIndex) ?stdx.VideoFrame {
        return desktop.books.screen_frame(video);
    }

    pub fn close_secret(desktop: *MacDesktop) void {
        desktop.books.close_secret();
    }

    fn hear_keychain(desktop: *MacDesktop) void {
        const job = desktop.secret_job orelse return;
        if (!job.is_done.load(.acquire)) return;
        const room = &job.room;
        stdx.assert(desktop.books.secrets.room.put(room.account_of(), room.secret_of()));
        desktop.books.secrets.end(job.answer);
        desktop.secret_job = null;
        job.leave();
    }

    /// In whatever the person opens links with. Nobody says whether it worked.
    pub fn open_link(desktop: *MacDesktop, parent: []const u8, link: []const u8) void {
        if (!desktop.is_own) return desktop.books.open_link(parent, link);
        if (!is_link(link)) return;
        const pool: objc.Pool = .start();
        defer pool.end();
        const name = "URLWithString:encodingInvalidCharacters:";
        const url = send(Id, objc.class("NSURL"), name, .{
            text_of(link), objc.bool_of(true),
        }) orelse return;
        desktop.calls.open_link(url);
    }

    /// In the program that the person opens such files with. Nobody says whether it worked.
    pub fn open_file(desktop: *MacDesktop, parent: []const u8, path: []const u8) void {
        if (!desktop.is_own) return desktop.books.open_file(parent, path);
        const pool: objc.Pool = .start();
        defer pool.end();
        desktop.calls.open_link(place_of(path) orelse return);
    }

    /// In the Finder, with the file chosen there.
    pub fn show_in_folder(desktop: *MacDesktop, parent: []const u8, path: []const u8) void {
        if (!desktop.is_own) return desktop.books.show_in_folder(parent, path);
        const pool: objc.Pool = .start();
        defer pool.end();
        desktop.calls.show_in_folder(place_of(path) orelse return);
    }

    /// An empty path is for no file. One that is not there changes nothing.
    pub fn tell_file(
        desktop: *MacDesktop,
        parent: []const u8,
        wish: stdx.FileWish,
        path: []const u8,
    ) void {
        if (!desktop.is_own) return desktop.books.tell_file(parent, wish, path);
        const pool: objc.Pool = .start();
        defer pool.end();
        const url = place_of(path);
        if (url == null and (path.len > 0 or wish == .recent)) return;
        desktop.calls.tell_file(window_of(parent), wish, url);
    }

    /// All windows have the same tile in the Dock.
    pub fn set_badge(desktop: *MacDesktop, count: u32) void {
        if (!desktop.is_own) return desktop.books.set_badge(count);
        if (desktop.books.badge_count == count) return;
        const pool: objc.Pool = .start();
        defer pool.end();
        var room: [10]u8 = undefined;
        const label = std.fmt.bufPrint(&room, "{d}", .{count}) catch unreachable;
        desktop.calls.set_badge(if (count == 0) null else text_of(label));
        desktop.books.badge_count = count;
    }

    fn set_dock_label(label: Id) void {
        const tile = send(Id, shared_application(), "dockTile", .{});
        send(void, tile, "setBadgeLabel:", .{label});
    }

    /// Without a bundle it closes at once, as on a Linux without notices.
    pub fn show_notice(desktop: *MacDesktop, notice: stdx.Notice) u32 {
        const ticket = desktop.books.show_notice(notice);
        if (!desktop.is_own) return ticket;
        const pool: objc.Pool = .start();
        defer pool.end();
        if (desktop.notices.show(&desktop.books, ticket, notice)) desktop.own_hearers();
        return ticket;
    }

    /// It was moved to its place after `init`.
    fn own_hearers(desktop: *MacDesktop) void {
        for ([_]Id{
            desktop.notices.hearer,
            desktop.screens.hearer,
            desktop.tray.hearer,
            desktop.shortcuts.hearer,
        }) |hearer| if (hearer != null) objc.set_owner(hearer, desktop);
    }

    pub fn has_tray(desktop: *const MacDesktop) bool {
        return desktop.books.has_tray();
    }

    pub fn shown_tray(desktop: *const MacDesktop) ?stdx.Tray {
        return desktop.books.shown_tray();
    }

    pub fn asked_shortcuts(desktop: *const MacDesktop) []const stdx.GlobalShortcut {
        return desktop.books.asked_shortcuts();
    }

    /// As the one of `Desktop`, at the end of the bar of menus. It is there in the next wait: an
    /// app may ask before it runs, when there is no bar for it yet.
    pub fn show_tray(desktop: *MacDesktop, tray: ?stdx.Tray) error{TrayFull}!void {
        if (!desktop.is_own) return desktop.books.show_tray(tray);
        try desktop.books.tray.?.fill(tray);
        desktop.tray.is_late = true;
    }

    /// As the one of `Desktop`. The keys are taken in the next wait too.
    pub fn ask_global_shortcuts(
        desktop: *MacDesktop,
        asked: []const stdx.GlobalShortcut,
    ) error{ShortcutsFull}!void {
        if (!desktop.is_own) return desktop.books.ask_global_shortcuts(asked);
        try desktop.books.shortcuts.fill(asked);
        desktop.shortcuts.is_late = true;
    }

    pub fn close_notice(desktop: *MacDesktop, ticket: u32) void {
        if (!desktop.is_own) return desktop.books.close_notice(ticket);
        const pool: objc.Pool = .start();
        defer pool.end();
        desktop.notices.close(&desktop.books, ticket);
    }

    /// The system already starts an app only once, and gives the links to that one.
    pub fn give_to_first(
        desktop: *MacDesktop,
        arguments: []const [:0]const u8,
    ) error{LinksRefused}!bool {
        return desktop.books.give_to_first(arguments);
    }

    /// The system has what the app asked for as soon as it was asked.
    pub fn leave(desktop: *MacDesktop) void {
        desktop.books.leave();
    }

    pub fn take_token(desktop: *MacDesktop) ?[:0]const u8 {
        if (!desktop.is_own) return desktop.books.take_token();
        defer desktop.notices.raises = false;
        // The system already brought the app to the front. No word is needed to raise the window.
        return if (desktop.notices.raises) "" else null;
    }

    /// The system brings the app to the front by itself when it is opened again.
    pub fn take_call(desktop: *MacDesktop) ?[:0]const u8 {
        return if (desktop.is_own) desktop.take_token() else desktop.books.take_call();
    }

    // The loop of the app.

    pub fn is_behind(desktop: *const MacDesktop) bool {
        return desktop.books.is_behind();
    }

    pub fn prepare_wait(desktop: *MacDesktop, list: *PollList) void {
        if (!desktop.is_own) return desktop.books.prepare_wait(list);
        const pool: objc.Pool = .start();
        defer pool.end();
        if (desktop.listener == null) desktop.listen();
        // It was moved to its place after `init`.
        objc.set_owner(desktop.listener, desktop);
        if (desktop.books.tray) |*books| desktop.tray.show(books);
        desktop.shortcuts.take(&desktop.books.shortcuts);
        desktop.own_hearers();
        desktop.hear_keychain();
    }

    pub fn after_wait(desktop: *MacDesktop, list: *const PollList) void {
        if (!desktop.is_own) return desktop.books.after_wait(list);
        desktop.hear_keychain();
    }

    pub fn pump(desktop: *MacDesktop, time_ns: u64, queue: *EventQueue) void {
        if (!desktop.is_own) return desktop.books.pump(time_ns, queue);
        var list: PollList = .{};
        desktop.prepare_wait(&list);
        desktop.deliver(time_ns, queue);
    }

    pub fn deliver(desktop: *const MacDesktop, time_ns: u64, queue: *EventQueue) void {
        desktop.books.deliver(time_ns, queue);
    }

    pub fn hears(desktop: *MacDesktop, news: DesktopNews) bool {
        return desktop.books.hears(news);
    }

    pub fn is_choosing(desktop: *const MacDesktop, window: WindowIndex) bool {
        return desktop.books.is_choosing(window);
    }

    // Light or dark.

    fn listen(desktop: *MacDesktop) void {
        const class = objc.define("GpuziAppearance", "NSObject", &.{
            .{
                .name = "observeValueForKeyPath:ofObject:change:context:",
                .types = "v@:@@@^v",
                .function = @ptrCast(&on_appearance),
            },
            .{ .name = "motionChanged:", .types = "v@:@", .function = @ptrCast(&on_motion) },
            .{ .name = "cameBack:", .types = "v@:@", .function = @ptrCast(&on_return) },
            .{ .name = "willSleep:", .types = "v@:@", .function = @ptrCast(&on_sleep) },
            .{ .name = "didWake:", .types = "v@:@", .function = @ptrCast(&on_wake) },
            .{ .name = "powerSaid:", .types = "v@:@", .function = @ptrCast(&on_power_said) },
            .{ .name = "powerChanged:", .types = "v@:@", .function = @ptrCast(&on_power) },
        });
        const listener = send(Id, send(Id, class, "alloc", .{}), "init", .{});
        const nothing: ?*anyopaque = null;
        send(void, shared_application(), "addObserver:forKeyPath:options:context:", .{
            listener, objc.string(observed), @as(usize, 0), nothing,
        });
        const workspace = send(Id, objc.class("NSWorkspace"), "sharedWorkspace", .{});
        const center = send(Id, workspace, "notificationCenter", .{});
        send(void, center, "addObserver:selector:name:object:", .{
            listener,
            objc.selector("motionChanged:"),
            objc.string("NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification"),
            @as(Id, null),
        });
        desktop.listener = listener;
        desktop.read_scheme();
        desktop.read_motion();
        if (desktop.hears_power) desktop.listen_to_power(center);
        if (desktop.hears_notice_access) desktop.listen_to_access();
    }

    /// The person changes it in the settings of the system, so it is asked again when they come
    /// back to the app.
    fn listen_to_access(desktop: *MacDesktop) void {
        const others = send(Id, objc.class("NSNotificationCenter"), "defaultCenter", .{});
        send(void, others, "addObserver:selector:name:object:", .{
            desktop.listener,
            objc.selector("cameBack:"),
            objc.string("NSApplicationDidBecomeActiveNotification"),
            @as(Id, null),
        });
        desktop.ask_access();
    }

    fn ask_access(desktop: *MacDesktop) void {
        if (desktop.notices.ask_access()) {
            desktop.own_hearers();
        } else desktop.hear_access(.blocked);
    }

    pub fn hear_access(desktop: *MacDesktop, access: stdx.NoticeAccess) void {
        if (desktop.hears_notice_access) desktop.books.notice_access.hear(access);
    }

    fn listen_to_power(desktop: *MacDesktop, workspace_center: Id) void {
        const others = send(Id, objc.class("NSNotificationCenter"), "defaultCenter", .{});
        inline for (.{
            .{ workspace_center, "willSleep:", "NSWorkspaceWillSleepNotification" },
            .{ workspace_center, "didWake:", "NSWorkspaceDidWakeNotification" },
            .{ others, "powerSaid:", "NSProcessInfoPowerStateDidChangeNotification" },
            .{ others, "powerSaid:", "NSProcessInfoThermalStateDidChangeNotification" },
        }) |each| send(void, each[0], "addObserver:selector:name:object:", .{
            desktop.listener, objc.selector(each[1]), objc.string(each[2]), @as(Id, null),
        });
        desktop.read_power();
    }

    fn read_power(desktop: *MacDesktop) void {
        const process = send(Id, objc.class("NSProcessInfo"), "processInfo", .{});
        const saves = send(objc.Bool, process, "isLowPowerModeEnabled", .{});
        desktop.books.power_news.save(objc.is_yes(saves));
        const said = send(isize, process, "thermalState", .{});
        const heat: stdx.Heat = switch (said) {
            1 => .fair,
            2 => .serious,
            3 => .critical,
            else => .usual,
        };
        if (heat == desktop.books.heat) return;
        desktop.books.heat = heat;
        desktop.books.heat_is_news = true;
    }

    fn read_motion(desktop: *MacDesktop) void {
        const workspace = send(Id, objc.class("NSWorkspace"), "sharedWorkspace", .{});
        const said = send(objc.Bool, workspace, "accessibilityDisplayShouldReduceMotion", .{});
        desktop.books.reduces_motion.hear(objc.is_yes(said));
    }

    fn read_scheme(desktop: *MacDesktop) void {
        const now = send(Id, shared_application(), observed, .{});
        const both = [_]Id{ NSAppearanceNameAqua, NSAppearanceNameDarkAqua };
        // Those with more contrast count as one of the two.
        const names = send(Id, objc.class("NSArray"), "arrayWithObjects:count:", .{
            @as([*]const Id, &both), both.len,
        });
        const best = send(Id, now, "bestMatchFromAppearancesWithNames:", .{names});
        const is_dark = objc.is_yes(send(objc.Bool, NSAppearanceNameDarkAqua, "isEqual:", .{best}));
        desktop.books.scheme.hear(if (is_dark) .dark else .light);
    }
};

fn on_appearance(
    listener: Id,
    _: objc.Selector,
    _: Id,
    _: Id,
    _: Id,
    _: ?*anyopaque,
) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, listener) orelse return;
    desktop.read_scheme();
    post_wake(shared_application());
}

fn on_return(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, listener) orelse return;
    desktop.ask_access();
    // Without a center it is known at once.
    post_wake(shared_application());
}

fn on_sleep(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    tell_sleep(listener, true);
}

fn on_wake(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    tell_sleep(listener, false);
}

fn tell_sleep(listener: Id, falls: bool) void {
    const desktop = objc.owner_of(MacDesktop, listener) orelse return;
    desktop.books.power_news.sleep(falls);
    post_wake(shared_application());
}

/// In whatever thread the system likes, so the app hears it in its own.
fn on_power_said(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const name = "performSelectorOnMainThread:withObject:waitUntilDone:";
    const waits = objc.bool_of(false);
    send(void, listener, name, .{ objc.selector("powerChanged:"), @as(Id, null), waits });
}

fn on_power(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, listener) orelse return;
    desktop.read_power();
    post_wake(shared_application());
}

fn on_motion(listener: Id, _: objc.Selector, _: Id) callconv(.c) void {
    const desktop = objc.owner_of(MacDesktop, listener) orelse return;
    desktop.read_motion();
    post_wake(shared_application());
}

/// The dialog of one window.
const Asked = struct {
    desktop: ?*MacDesktop = null,
    window: WindowIndex = .main,
    kind: stdx.FilesAsked.Kind = .open,
    panel: Id = null,
    /// The one below the panel, if there is any.
    over: Id = null,
    /// Who hears the panel. It stays for its last call when all this is gone.
    hearer: Id = null,
    /// Texts such as `*.png`. Null when any file will do.
    patterns: Id = null,

    fn start(
        asked: *Asked,
        desktop: *MacDesktop,
        window: WindowIndex,
        wanted: stdx.FilesAsked,
    ) error{NoPanel}!void {
        asked.forget();
        errdefer asked.forget();
        const is_save = wanted.kind == .save;
        const panel = if (is_save)
            send(Id, objc.class("NSSavePanel"), "savePanel", .{})
        else
            send(Id, objc.class("NSOpenPanel"), "openPanel", .{});
        if (panel == null) return error.NoPanel;
        asked.* = .{
            .desktop = desktop,
            .window = window,
            .kind = wanted.kind,
            .panel = objc.retain(panel),
            .hearer = send(Id, send(Id, hearer_class(), "alloc", .{}), "init", .{}),
            .patterns = if (is_save) null else patterns_of(wanted.filters),
        };
        objc.set_owner(asked.hearer, asked);
        asked.prepare(wanted);
    }

    fn prepare(asked: *Asked, wanted: stdx.FilesAsked) void {
        const panel = asked.panel;
        const yes = objc.bool_of(true);
        // A sheet has no title bar, so what it is for is said inside.
        send(void, panel, "setTitle:", .{text_of(wanted.title)});
        send(void, panel, "setMessage:", .{text_of(wanted.title)});
        send(void, panel, "setCanCreateDirectories:", .{yes});
        switch (wanted.kind) {
            .open => {},
            .open_many => send(void, panel, "setAllowsMultipleSelection:", .{yes}),
            .folder => {
                send(void, panel, "setCanChooseDirectories:", .{yes});
                send(void, panel, "setCanChooseFiles:", .{objc.bool_of(false)});
            },
            .save => {
                if (wanted.name.len > 0) {
                    send(void, panel, "setNameFieldStringValue:", .{text_of(wanted.name)});
                }
                // What is written is what the app is told.
                send(void, panel, "setExtensionHidden:", .{objc.bool_of(false)});
            },
        }
        if (wanted.folder.len > 0) {
            const folder = send(Id, objc.class("NSURL"), "fileURLWithPath:isDirectory:", .{
                text_of(wanted.folder), yes,
            });
            send(void, panel, "setDirectoryURL:", .{folder});
        }
        if (asked.patterns != null) send(void, panel, "setDelegate:", .{asked.hearer});
    }

    /// Without an answer.
    fn close(asked: *Asked) void {
        const panel = asked.panel orelse return;
        // Before it closes, because that is an answer too, and nobody waits for it.
        objc.set_owner(asked.hearer, null);
        const is_open = send(objc.Bool, panel, "isVisible", .{});
        if (objc.is_yes(is_open)) send(void, panel, "cancel:", .{@as(Id, null)});
        asked.forget();
    }

    /// Nothing more is heard of it. While it answers it is still on the screen, and it goes away by
    /// itself afterwards.
    fn forget(asked: *Asked) void {
        if (asked.hearer != null) objc.set_owner(asked.hearer, null);
        send(void, asked.panel, "setDelegate:", .{@as(Id, null)});
        objc.release(asked.patterns);
        objc.release(asked.hearer);
        objc.release(asked.panel);
        objc.release(asked.over);
        asked.* = .{};
    }

    fn finish(asked: *Asked, response: isize) void {
        const pool: objc.Pool = .start();
        defer pool.end();
        const dialog = &asked.desktop.?.books.dialogs[asked.window.index()];
        assert(dialog.state == .open);
        dialog.answer = if (response == response_ok)
            read_paths(asked.chosen(), dialog.paths, &dialog.size)
        else
            .cancelled;
        dialog.state = .answered;
        // The system does not give the keys back to the window by itself.
        send(void, asked.panel, "orderOut:", .{@as(Id, null)});
        send(void, asked.over, "makeKeyWindow", .{});
        asked.forget();
        post_wake(shared_application());
    }

    fn chosen(asked: *const Asked) Id {
        if (asked.kind != .save) return send(Id, asked.panel, "URLs", .{});
        const url = send(Id, asked.panel, "URL", .{}) orelse return null;
        return send(Id, objc.class("NSArray"), "arrayWithObject:", .{url});
    }

    /// Of the name of a file, without its folders.
    fn takes(asked: *const Asked, name: [:0]const u8) bool {
        for (0..send(usize, asked.patterns, "count", .{})) |index| {
            const pattern = send(Id, asked.patterns, "objectAtIndex:", .{index});
            if (fnmatch(objc.bytes_of(pattern), name, any_case) == 0) return true;
        }
        return false;
    }
};

fn hearer_class() objc.Class {
    return objc.define("GpuziPanelHearer", "NSObject", &.{.{
        .name = "panel:shouldEnableURL:",
        .types = "B@:@@",
        .function = @ptrCast(&should_enable),
    }});
}

/// A dialog of a Mac has no list to choose one of the filters, so all of them count.
fn should_enable(hearer: Id, _: objc.Selector, _: Id, url: Id) callconv(.c) objc.Bool {
    const asked = objc.owner_of(Asked, hearer) orelse return objc.bool_of(true);
    if (is_folder(url)) return objc.bool_of(true);
    const name = send(Id, url, "lastPathComponent", .{});
    return objc.bool_of(asked.takes(objc.bytes_of(name)));
}

/// One that the person can go into. An app is a folder too, and they cannot.
fn is_folder(url: Id) bool {
    const manager = send(Id, objc.class("NSFileManager"), "defaultManager", .{});
    const path = send(Id, url, "path", .{});
    var is_directory: objc.Bool = objc.bool_of(false);
    const is_there = send(objc.Bool, manager, "fileExistsAtPath:isDirectory:", .{
        path, &is_directory,
    });
    if (!objc.is_yes(is_there) or !objc.is_yes(is_directory)) return false;
    const workspace = send(Id, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    return !objc.is_yes(send(objc.Bool, workspace, "isFilePackageAtPath:", .{path}));
}

fn patterns_of(filters: []const stdx.FilesAsked.Filter) Id {
    if (filters.len == 0) return null;
    const list = objc.new("NSMutableArray");
    for (filters) |filter| for (filter.patterns) |pattern| {
        send(void, list, "addObject:", .{text_of(pattern)});
    };
    return list;
}

pub fn read_paths(urls: Id, room: []u8, size: *u32) stdx.FilesAnswer {
    const count = send(usize, urls, "count", .{});
    if (count == 0 or count > paths_max) return .failed;
    size.* = 0;
    for (0..count) |index| {
        const url = send(Id, urls, "objectAtIndex:", .{index});
        if (!objc.is_yes(send(objc.Bool, url, "isFileURL", .{}))) return .failed;
        const path = objc.bytes_of(send(Id, url, "path", .{}));
        if (path.len == 0) return .failed;
        const rest = room[size.*..];
        if (path.len + 1 > rest.len) return .failed;
        @memcpy(rest[0 .. path.len + 1], path[0 .. path.len + 1]);
        size.* += @intCast(path.len + 1);
    }
    return .chosen;
}

/// What the portals of Linux take: a whole text that says its scheme, and never a file, which
/// could be a program.
fn is_link(link: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(link)) return false;
    if (std.mem.findScalar(u8, link, 0) != null) return false;
    const end = std.mem.findScalar(u8, link, ':') orelse return false;
    const scheme = link[0..end];
    if (scheme.len == 0 or !std.ascii.isAlphabetic(scheme[0])) return false;
    for (scheme) |byte| switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9', '+', '-', '.' => {},
        else => return false,
    };
    return !std.ascii.eqlIgnoreCase(scheme, "file");
}

/// Null when there is no such file, or its name is none that a Mac may have.
fn place_of(path: []const u8) Id {
    if (path.len == 0 or !std.unicode.utf8ValidateSlice(path)) return null;
    if (std.mem.findScalar(u8, path, 0) != null) return null;
    const url = send(Id, objc.class("NSURL"), "fileURLWithPath:", .{text_of(path)});
    const none: Id = null;
    const is_there = send(objc.Bool, url, "checkResourceIsReachableAndReturnError:", .{none});
    return if (objc.is_yes(is_there)) url else null;
}

fn tell_system_of_file(window: Id, wish: stdx.FileWish, url: Id) void {
    assert(!builtin.is_test);
    switch (wish) {
        .recent => {
            const controllers = objc.class("NSDocumentController");
            const files = send(Id, controllers, "sharedDocumentController", .{});
            send(void, files, "noteNewRecentDocumentURL:", .{url});
        },
        .document => send(void, window, "setRepresentedURL:", .{url}),
        .preview => {
            const view = send(Id, window, "firstResponder", .{});
            const name = objc.selector("gpuziPreview:");
            const knows = send(objc.Bool, view, "respondsToSelector:", .{name});
            if (objc.is_yes(knows)) send(void, view, "gpuziPreview:", .{url});
        },
    }
}

/// From the number that `MacWindow.name_of` writes. Null when it is not there any more.
fn window_of(name: []const u8) Id {
    const number = std.fmt.parseInt(isize, name, 10) catch return null;
    return send(Id, shared_application(), "windowWithWindowNumber:", .{number});
}

/// A block of Objective-C, which is what the panel calls when it ends. Whoever keeps it copies it.
pub const Handler = extern struct {
    isa: *const anyopaque = &_NSConcreteStackBlock,
    flags: c_int = 0,
    reserved: c_int = 0,
    invoke: *const fn (*const Handler, isize) callconv(.c) void = &on_answer,
    descriptor: *const Descriptor = &.{ .size = @sizeOf(Handler) },
    /// Kept for this one call.
    hearer: Id,

    const Descriptor = extern struct { reserved: c_ulong = 0, size: c_ulong };
};

fn on_answer(handler: *const Handler, response: isize) callconv(.c) void {
    defer objc.release(handler.hearer);
    if (objc.owner_of(Asked, handler.hearer)) |asked| asked.finish(response);
}

fn open_in_workspace(url: Id) void {
    // No test opens anything on the Mac of the person.
    assert(!builtin.is_test);
    const workspace = send(Id, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    _ = send(objc.Bool, workspace, "openURL:", .{url});
}

fn show_in_finder(url: Id) void {
    assert(!builtin.is_test);
    const workspace = send(Id, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    const urls = send(Id, objc.class("NSArray"), "arrayWithObject:", .{url});
    send(void, workspace, "activateFileViewerSelectingURLs:", .{urls});
}

fn show_as_sheet(panel: Id, window: Id, handler: *const Handler) void {
    assert(!builtin.is_test);
    if (window == null) return send(void, panel, "beginWithCompletionHandler:", .{handler});
    send(void, panel, "beginSheetModalForWindow:completionHandler:", .{ window, handler });
}

test {
    _ = @import("desktop_test.zig");
    _ = @import("global_shortcuts.zig");
    _ = @import("global_shortcuts_test.zig");
    _ = @import("picture.zig");
    _ = @import("tray_test.zig");
}
