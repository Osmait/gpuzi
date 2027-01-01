//! What the desktop does for an app over D-Bus (ADR 0053): it says whether the person prefers
//! light or dark, lets them choose files, opens links and shows notices. Whatever is not there is
//! answered as such, and the app goes on.

const std = @import("std");
const stdx = @import("stdx");
const Bus = @import("bus/bus.zig").Bus;
const EventQueue = @import("event.zig").EventQueue;
const ShortcutBooks = @import("global_shortcuts.zig").ShortcutBooks;
const ShortcutPortal = @import("shortcut_portal.zig").ShortcutPortal;
const shortcut_portal = @import("shortcut_portal.zig");
const TrayBooks = @import("tray.zig").TrayBooks;
const TrayItem = @import("tray_item.zig").TrayItem;
const tray_item = @import("tray_item.zig");
const Head = @import("bus/envelope.zig").Head;
const Instance = @import("instance.zig").Instance;
const Message = @import("bus/envelope.zig").Message;
const Serial = @import("bus/envelope.zig").Serial;
const Owner = @import("bus/owner.zig").Owner;
const PollList = @import("poll_list.zig").PollList;
const Power = @import("power.zig").Power;
const PowerNews = @import("power.zig").PowerNews;
const ScreenCast = @import("screen_cast.zig").ScreenCast;
const Secrets = @import("secrets.zig").Secrets;
const secret_service = @import("secrets.zig").service;
const Reader = @import("bus/reader.zig").Reader;
const is_path = @import("bus/reader.zig").is_path;
const Writer = @import("bus/writer.zig").Writer;
const session_address = @import("bus/address.zig").session_address;
const windows_max = @import("event.zig").windows_max;
const WindowIndex = stdx.WindowIndex;
const system = @import("system.zig");
const to_disk = @import("drop.zig").to_disk;
const now_ns = @import("clock.zig").now_ns;
const assert = stdx.assert;

pub const notices_max = 16;
/// Of what one dialog answers.
pub const paths_size_max = 16 << 10;
const paths_max = 256;

const portal = "org.freedesktop.portal.Desktop";
const portal_path = "/org/freedesktop/portal/desktop";
const settings = "org.freedesktop.portal.Settings";
const request = "org.freedesktop.portal.Request";
const portal_session = "org.freedesktop.portal.Session";
const appearance = "org.freedesktop.appearance";
/// Not of the portal, which only passes them on. A desktop without them does not answer.
const texts_of_gnome = "org.gnome.desktop.interface";
const windows_of_gnome = "org.gnome.desktop.wm.preferences";
const text_scale_key = "text-scaling-factor";
const buttons_key = "button-layout";
const notifier = "org.freedesktop.Notifications";
const bus_name = "org.freedesktop.DBus";
/// A program that ends without a word, or that another one takes the place of.
const owner_changed = "type='signal',sender='" ++ bus_name ++ "',interface='" ++ bus_name ++
    "',member='NameOwnerChanged',arg0='";

/// One thing that the app hears. Its bytes stay until the same window asks for files again.
pub const DesktopNews = union(enum(u8)) {
    color_scheme: stdx.ColorScheme,
    files: struct { window: WindowIndex, answer: stdx.FilesAnswer, paths: []const u8 = "" },
    notice: stdx.NoticeNews,
    /// Whether the person wants things that move to be still.
    reduces_motion: bool,
    /// How much larger the person wants the texts of every app.
    text_scale: f32,
    title_buttons: stdx.TitleButtons,
    /// The computer goes to sleep, or woke up.
    sleeps: bool,
    /// The person, or a battery that is almost empty, wants less energy spent.
    saves_power: bool,
    heat: stdx.Heat,
    /// Whether what the app shows as a notice is shown.
    notice_access: stdx.NoticeAccess,
    /// `told` is what `stdx.Secret.parse` reads, and only when something was found.
    secret: struct { answer: stdx.SecretAnswer, told: []const u8 = "" },
    /// These two come from `Surroundings`, which keeps what they say until the next one. A name
    /// such as "English (US)".
    keyboard_layout: []const u8,
    /// A screen that is there, as `stdx.Display.parse` reads it. Empty when it is not there any
    /// more.
    display: struct { number: stdx.DisplayIndex, told: []const u8 = "" },
    /// What became of a screen that the app wanted to see, or its next picture, which is in
    /// `screen_frame`.
    screen: stdx.ScreenNews,
    /// The person chose an item in a menu of the app that the system shows.
    menu: stdx.Action,
    /// Links and files that the system gives the app to open. Each one ends with a zero.
    links: []const u8,
    /// Whether the icon of the app is in the tray, or what the person did there.
    tray: stdx.TrayNews,
    /// What became of a shortcut that the app wants to hear in any app, or that somebody pressed
    /// it. The keys are as the desktop writes them, and only when it is ready.
    global_shortcut: struct { news: stdx.GlobalShortcutNews, keys: []const u8 = "" },
};

/// Nobody reads letters of other sizes than these, and a desktop that says one is wrong.
const text_scale_min = 0.5;
const text_scale_max = 4;

/// How long the person waits for a process of the app that does not answer, before this one opens
/// a window of its own.
const first_wait_ns = 2 * std.time.ns_per_s;

/// How long an app that ends waits for the desktop to take what it was asked last. It answers at
/// once, unless it has to start first, and a desktop that never does keeps nobody from ending.
const last_wait_ns = std.time.ns_per_s;

/// What the desktop says of something that the person chose.
fn Setting(comptime Value: type) type {
    return struct {
        value: Value,
        /// The question. Null when it has its answer.
        asked: ?Serial = null,
        /// The app did not hear of it yet.
        is_news: bool = false,

        const Self = @This();

        pub fn hear(setting: *Self, value: Value) void {
            if (std.meta.eql(setting.value, value)) return;
            setting.value = value;
            setting.is_news = true;
        }

        /// Whether an answer is the one to its question, which no other one is then.
        fn takes(setting: *Self, head: *const Head) bool {
            if (!head.answers(setting.asked)) return false;
            setting.asked = null;
            return true;
        }

        /// The app is about to hear this. A script says it in place of the desktop.
        fn told(setting: *Self, value: Value, is_scripted: bool) void {
            if (is_scripted) setting.value = value;
            // It may have changed again since.
            if (std.meta.eql(setting.value, value)) setting.is_news = false;
        }
    };
}

pub const Desktop = struct {
    bus: Bus,
    /// What the desktop calls the app, and the name of its `.desktop` file.
    name: []const u8,
    id: []const u8,
    is_scripted: bool,
    scheme: Setting(stdx.ColorScheme) = .{ .value = .unknown },
    /// How it was asked for the last time.
    scheme_asked_with: SchemeCall = .ReadOne,
    reduces_motion: Setting(bool) = .{ .value = false },
    text_scale: Setting(f32) = .{ .value = 1 },
    title_buttons: Setting(stdx.TitleButtons) = .{ .value = .{} },
    /// Null when the app does not want to hear of it. On a Mac `MacDesktop` hears it.
    power: ?Power = null,
    power_news: PowerNews = .{},
    heat: stdx.Heat = .usual,
    heat_is_news: bool = false,
    hears_notice_access: bool,
    notice_access: Setting(stdx.NoticeAccess) = .{ .value = .unknown },
    secrets: Secrets = .{},
    /// Whether another process of the app was here before, and what others give this one to open.
    instance: Instance,
    /// One for each video that may show one.
    screens: [stdx.videos_max]ScreenCast = @splat(.{}),
    portal_owner: Owner = .{},
    notifier_owner: Owner = .{},
    capabilities_asked: ?Serial = null,
    has_sound: bool = false,
    dialogs: [windows_max]Dialog,
    /// Whether any of them was, so that nobody looks at them before. See `start_dialog`.
    dialogs_were_asked: bool = false,
    /// The calls of those that nobody wants any more, whose handles did not come yet. There is room
    /// for the ones that are asked for now too.
    dialogs_unwanted: [2 * windows_max]?Serial = @splat(null),
    notices: [notices_max]Shown = @splat(.{}),
    ticket_last: u32 = 0,
    badge_count: u32 = 0,
    /// The links and files that were given to be opened and have no answer yet, the last ones.
    openings: [openings_max]?Serial = @splat(null),
    /// The app ends, so it takes nothing more from others.
    is_leaving: bool = false,
    /// What the compositor wants to hear to raise a window for the notice that was pressed last.
    token_bytes: [256]u8 = undefined,
    token_size: u16 = 0,
    /// Null when the app said at the start that it has none.
    tray: ?TrayBooks = null,
    tray_item: TrayItem = .{},
    /// A call waits in here for room for its answer.
    has_unheard: bool = false,
    shortcuts: ShortcutBooks,
    shortcut_portal: ShortcutPortal = .{},

    const openings_max = 4;

    pub const Options = struct {
        /// For people.
        name: []const u8,
        /// The one of the `.desktop` file of the app, without its end. Empty when it has none.
        id: []const u8 = "",
        is_scripted: bool = false,
        /// How many windows the app may have.
        windows: u8 = 1,
        /// Null for the bus of the session.
        address: ?[]const u8 = null,
        /// Whether the app hears when the computer sleeps, and whether it saves energy.
        hears_power: bool = false,
        /// Whether the app hears if somebody shows its notices.
        hears_notice_access: bool = false,
        /// Null for the bus of the system.
        system_address: ?[]const u8 = null,
        /// Null for an app without an icon in the tray.
        tray: ?stdx.TrayOptions = null,
        global_shortcuts: u8 = 0,
    };

    /// The two ways to ask the portal for a setting. Those before 1.17.1 only have `Read`, which
    /// puts the value inside of one more variant.
    const SchemeCall = enum { ReadOne, Read };

    const Dialog = struct {
        paths: []u8 = &.{},
        size: u32 = 0,
        state: enum { idle, asked, open, answered } = .idle,
        answer: stdx.FilesAnswer = .cancelled,
        /// Of the call, until the portal says how it calls the dialog.
        serial: ?Serial = null,
        handle: [256]u8 = undefined,
        handle_size: u16 = 0,
    };

    const Shown = struct {
        /// Zero when nobody uses this one. The oldest one gives its place, and these go first.
        ticket: u32 = 0,
        state: State = .closed,
        /// The app hears it before it hears that the notice closed, so it outlives what is shown.
        pressed: ?struct { is_button: bool, button: u8 = 0 } = null,

        const State = union(enum) {
            /// The call, until the desktop says how it calls the notice.
            asked: Serial,
            /// The same, and the app does not want it any more.
            unwanted: Serial,
            shown: Id,
            /// A script shows it, or a Mac, which knows it by its ticket.
            elsewhere,
            /// It has no name any more: another program that shows notices may give it to its own.
            closed,
        };

        /// What the desktop calls it. The app has a ticket, which is another number.
        const Id = enum(u32) { _ };

        pub fn close(shown: *Shown) void {
            shown.state = .closed;
        }
    };

    pub fn init(allocator: std.mem.Allocator, options: Options) error{OutOfMemory}!Desktop {
        assert(options.windows >= 1 and options.windows <= windows_max);
        // With a script nobody sends nor chooses anything.
        const is_real = !options.is_scripted;
        const unused: Bus.Options = .{ .in_size = 1 << 10, .out_size = 1 << 10 };
        const answer_size = if (options.tray) |room| tray_item.answer_size(room) else 0;
        // Twice, because a call is only heard while half of it is free.
        const used: Bus.Options = .{ .out_size = @max(64 << 10, 2 * answer_size) };
        var bus: Bus = try .init(allocator, if (is_real) used else unused);
        errdefer bus.deinit(allocator);
        var dialogs: [windows_max]Dialog = @splat(.{});
        errdefer for (dialogs) |dialog| stdx.release(allocator, dialog.paths);
        for (dialogs[0..options.windows]) |*dialog| {
            dialog.paths = try stdx.reserve(allocator, u8, if (is_real) paths_size_max else 16);
        }
        var instance: Instance = try .init(allocator, is_real);
        errdefer instance.deinit(allocator);
        var power: ?Power = if (is_real and options.hears_power)
            try .init(allocator, options.system_address)
        else
            null;
        errdefer if (power) |*some| some.deinit(allocator);
        var tray: ?TrayBooks = if (options.tray) |room| try .init(allocator, room) else null;
        errdefer if (tray) |*some| some.deinit(allocator);
        var desktop: Desktop = .{
            .bus = bus,
            .name = options.name,
            .id = options.id,
            .is_scripted = options.is_scripted,
            .hears_notice_access = options.hears_notice_access,
            .dialogs = dialogs,
            .instance = instance,
            .power = power,
            .tray = tray,
            .shortcuts = try .init(allocator, options.global_shortcuts),
        };
        if (!options.is_scripted) desktop.connect(options.address);
        return desktop;
    }

    pub fn deinit(desktop: *Desktop, allocator: std.mem.Allocator) void {
        for (desktop.dialogs) |dialog| stdx.release(allocator, dialog.paths);
        for (&desktop.screens) |*screen| screen.deinit();
        if (desktop.power) |*power| power.deinit(allocator);
        desktop.instance.deinit(allocator);
        if (desktop.tray) |*tray| tray.deinit(allocator);
        desktop.shortcuts.deinit(allocator);
        desktop.bus.deinit(allocator);
        desktop.* = undefined;
    }

    fn connect(desktop: *Desktop, address: ?[]const u8) void {
        var room: [256]u8 = undefined;
        if (address orelse session_address(&room)) |found| {
            if (desktop.bus.connect(found)) return desktop.greet();
        }
        desktop.hear_access(.blocked);
    }

    /// The first questions, once there is somebody to ask.
    pub fn greet(desktop: *Desktop) void {
        const bus = &desktop.bus;
        const has_shortcuts = desktop.shortcuts.all.len > 0;
        if (has_shortcuts and desktop.id.len > 0) shortcut_portal.introduce(bus, desktop.id);
        if (has_shortcuts) bus.listen(shortcut_portal.rule) catch unreachable;
        for ([_][]const u8{
            "type='signal',sender='" ++ portal ++ "',interface='" ++ settings ++
                "',member='SettingChanged',arg0='" ++ appearance ++ "'",
            "type='signal',sender='" ++ secret_service ++
                "',interface='org.freedesktop.Secret.Prompt',member='Completed'",
            "type='signal',sender='" ++ bus_name ++ "',member='NameOwnerChanged',arg0='" ++
                secret_service ++ "'",
            setting_changed ++ texts_of_gnome ++ "',arg1='" ++ text_scale_key ++ "'",
            setting_changed ++ windows_of_gnome ++ "',arg1='" ++ buttons_key ++ "'",
            "type='signal',sender='" ++ portal ++ "',interface='" ++ request ++
                "',member='Response'",
            "type='signal',sender='" ++ portal ++ "',interface='" ++ portal_session ++
                "',member='Closed'",
            "type='signal',sender='" ++ notifier ++ "',interface='" ++ notifier ++ "'",
            owner_changed ++ portal ++ "'",
            owner_changed ++ notifier ++ "'",
            // All of it has room: nothing was sent before.
        }) |rule| bus.listen(rule) catch unreachable;
        if (desktop.tray != null) for (tray_item.rules) |rule| {
            bus.listen(rule) catch unreachable;
        };
        desktop.ask_scheme(.ReadOne) catch unreachable;
        // The portals that know of these have `ReadOne`.
        desktop.reduces_motion.asked = desktop.ask_setting(appearance, "reduced-motion");
        desktop.text_scale.asked = desktop.ask_setting(texts_of_gnome, text_scale_key);
        desktop.title_buttons.asked = desktop.ask_setting(windows_of_gnome, buttons_key);
        desktop.ask_capabilities();
    }

    const setting_changed = "type='signal',sender='" ++ portal ++ "',interface='" ++ settings ++
        "',member='SettingChanged',arg0='";

    /// Only at the start, when there is room for all.
    fn ask_setting(desktop: *Desktop, space: []const u8, key: []const u8) Serial {
        var draft = desktop.call_portal(settings, "ReadOne", "ss");
        draft.values.string(space);
        draft.values.string(key);
        return draft.send() catch unreachable;
    }

    fn ask_scheme(desktop: *Desktop, with: SchemeCall) error{NotSent}!void {
        var draft = desktop.call_portal(settings, @tagName(with), "ss");
        draft.values.string(appearance);
        draft.values.string("color-scheme");
        desktop.scheme.asked = try draft.send();
        desktop.scheme_asked_with = with;
    }

    fn call_portal(
        desktop: *Desktop,
        interface: []const u8,
        member: []const u8,
        signature: []const u8,
    ) Bus.Draft {
        return desktop.bus.start(.{
            .kind = .call,
            .destination = portal,
            .path = portal_path,
            .interface = interface,
            .member = member,
            .signature = signature,
        });
    }

    /// Gives `arguments` to the process of the app that started first, and waits until it has them.
    /// False when this one is the first, or the only one that answers: then it hears them itself.
    /// Once, before the app opens a window.
    pub fn give_to_first(
        desktop: *Desktop,
        arguments: []const [:0]const u8,
    ) error{LinksRefused}!bool {
        // A script says what the app is given, and knows no other process.
        if (desktop.is_scripted) return false;
        const instance = &desktop.instance;
        if (!instance.open(arguments)) return error.LinksRefused;
        instance.ask(&desktop.bus, desktop.id);
        const end_ns = now_ns() + first_wait_ns;
        while (instance.is_waiting()) {
            const now = now_ns();
            if (now >= end_ns) {
                instance.give_up();
                break;
            }
            var list: PollList = .{};
            desktop.prepare_wait(&list);
            list.wait(@intCast((end_ns - now) / std.time.ns_per_ms + 1));
            desktop.after_wait(&list);
        }
        if (instance.state == .given) return true;
        instance.start();
        return false;
    }

    /// Before the app ends: what it asked for last leaves, and gets its answer. Without the wait
    /// it would be lost, because the portal asks the bus who wants a link open, and a service that
    /// has to start first gets nothing from who is gone.
    pub fn leave(desktop: *Desktop) void {
        if (desktop.is_scripted) return;
        assert(!desktop.is_leaving);
        desktop.is_leaving = true;
        defer desktop.is_leaving = false;
        const end_ns = now_ns() + last_wait_ns;
        while (true) {
            var list: PollList = .{};
            desktop.prepare_wait(&list);
            const now = now_ns();
            if (!desktop.is_owed() or now >= end_ns) return;
            list.wait(@intCast((end_ns - now) / std.time.ns_per_ms + 1));
            desktop.after_wait(&list);
        }
    }

    /// Whether something that the app asked for did not leave yet, or nobody said that it arrived.
    /// What the app itself waits for, as a dialog or a password, is not of these.
    fn is_owed(desktop: *const Desktop) bool {
        const bus = &desktop.bus;
        if (bus.state == .closed) return false;
        if (bus.has_more_to_say()) return true;
        for (desktop.openings) |opening| if (opening != null) return true;
        for (&desktop.notices) |*shown| switch (shown.state) {
            .asked, .unwanted => return true,
            .shown, .elsewhere, .closed => {},
        };
        return false;
    }

    // What the app asks for.

    /// False when this window has a dialog already. Otherwise there will be an answer, also when
    /// there is nobody to show it. `parent` is how the desktop calls the window, or empty.
    pub fn choose_files(
        desktop: *Desktop,
        window: WindowIndex,
        parent: []const u8,
        asked: stdx.FilesAsked,
    ) bool {
        const dialog = desktop.start_dialog(window) orelse return false;
        if (desktop.is_scripted) return true;
        // A portal that does not answer gets no more questions.
        if (desktop.unwanted_count() >= windows_max) {
            dialog.state = .answered;
            dialog.answer = .failed;
            return true;
        }
        const member = if (asked.kind == .save) "SaveFile" else "OpenFile";
        var draft = desktop.call_portal("org.freedesktop.portal.FileChooser", member, "ssa{sv}");
        write_question(&draft.values, parent, asked);
        dialog.serial = draft.send() catch {
            dialog.state = .answered;
            dialog.answer = .failed;
            return true;
        };
        return true;
    }

    /// The window is gone, and another one may take its place. Its dialog closes too, and whoever
    /// asked hears that nothing was chosen.
    pub fn forget(desktop: *Desktop, window: WindowIndex) void {
        const dialog = &desktop.dialogs[window.index()];
        switch (dialog.state) {
            .idle, .answered => {},
            .asked => if (!desktop.is_scripted) {
                const place = for (&desktop.dialogs_unwanted) |*unwanted| {
                    if (unwanted.* == null) break unwanted;
                } else unreachable;
                place.* = dialog.serial;
            },
            .open => desktop.close_dialog(dialog.handle[0..dialog.handle_size]),
        }
        if (dialog.state == .idle or dialog.state == .answered) return;
        dialog.state = .answered;
        dialog.answer = .cancelled;
    }

    /// The only way to have one, so that its end is looked for. Null while the window has another.
    pub fn start_dialog(desktop: *Desktop, window: WindowIndex) ?*Dialog {
        const dialog = &desktop.dialogs[window.index()];
        assert(dialog.paths.len > 0);
        if (dialog.state != .idle) return null;
        dialog.size = 0;
        dialog.state = .asked;
        desktop.dialogs_were_asked = true;
        return dialog;
    }

    fn unwanted_count(desktop: *const Desktop) usize {
        var result: usize = 0;
        for (desktop.dialogs_unwanted) |unwanted| result += @intFromBool(unwanted != null);
        return result;
    }

    fn close_dialog(desktop: *Desktop, handle: []const u8) void {
        if (desktop.is_scripted) return;
        var draft = desktop.bus.start(.{
            .kind = .call,
            .wants_no_reply = true,
            .destination = portal,
            .path = handle,
            .interface = request,
            .member = "Close",
        });
        // It stays on the screen, and what it answers is of nobody.
        _ = draft.send() catch return;
    }

    fn write_question(values: *Writer, parent: []const u8, asked: stdx.FilesAsked) void {
        var room: [text_max]u8 = undefined;
        values.string(clean(&room, parent, .as_it_is));
        values.string(clean(&room, asked.title, .as_it_is));
        const options = values.open_array("{sv}");
        values.option("modal", .{ .boolean = true });
        switch (asked.kind) {
            .open => {},
            .open_many => values.option("multiple", .{ .boolean = true }),
            .folder => values.option("directory", .{ .boolean = true }),
            .save => if (asked.name.len > 0) {
                values.option("current_name", .{ .string = clean(&room, asked.name, .as_it_is) });
            },
        }
        if (asked.folder.len > 0) {
            values.structure();
            values.string("current_folder");
            values.variant("ay");
            const bytes = values.open_array("y");
            for (asked.folder) |byte| values.number(u8, byte);
            values.number(u8, 0);
            values.close_array(bytes);
        }
        if (asked.filters.len > 0) {
            values.structure();
            values.string("filters");
            values.variant("a(sa(us))");
            const filters = values.open_array("(sa(us))");
            for (asked.filters) |filter| {
                values.structure();
                values.string(clean(&room, filter.name, .as_it_is));
                const patterns = values.open_array("(us)");
                for (filter.patterns) |pattern| {
                    values.structure();
                    // A name with stars, and not a kind of file.
                    values.number(u32, 0);
                    values.string(clean(&room, pattern, .as_it_is));
                }
                values.close_array(patterns);
            }
            values.close_array(filters);
        }
        values.close_array(options);
    }

    /// In whatever the person opens links with. Nobody says whether it worked.
    pub fn open_link(desktop: *Desktop, parent: []const u8, link: []const u8) void {
        if (desktop.is_scripted) return;
        // Half a link is another link.
        if (!std.unicode.utf8ValidateSlice(link)) return;
        if (std.mem.findScalar(u8, link, 0) != null) return;
        var draft = desktop.call_portal("org.freedesktop.portal.OpenURI", "OpenURI", "ssa{sv}");
        draft.values.string(parent);
        draft.values.string(link);
        draft.values.close_array(draft.values.open_array("{sv}"));
        desktop.keep_opening(draft.send() catch return);
    }

    /// The oldest one gives its place, and then only the others are waited for.
    fn keep_opening(desktop: *Desktop, serial: Serial) void {
        const last = openings_max - 1;
        @memmove(desktop.openings[0..last], desktop.openings[1..]);
        desktop.openings[last] = serial;
    }

    /// In the program that the person opens such files with. Nobody says whether it worked.
    pub fn open_file(desktop: *Desktop, parent: []const u8, path: []const u8) void {
        desktop.send_file("OpenFile", parent, path);
    }

    /// The desktops of Linux have nothing for any of them.
    pub fn tell_file(_: *Desktop, _: []const u8, _: stdx.FileWish, _: []const u8) void {}

    /// In whatever shows the folders of the person, with the file chosen there.
    pub fn show_in_folder(desktop: *Desktop, parent: []const u8, path: []const u8) void {
        desktop.send_file("OpenDirectory", parent, path);
    }

    fn send_file(
        desktop: *Desktop,
        member: []const u8,
        parent: []const u8,
        path: []const u8,
    ) void {
        if (desktop.is_scripted) return;
        // The desktop takes the file itself and not its name, so that it is the one that the app
        // sees. One that is not there is opened by nobody.
        const file = system.sockets.open_to_read(path) orelse return;
        const interface = "org.freedesktop.portal.OpenURI";
        var draft = desktop.bus.start(.{
            .kind = .call,
            .destination = portal,
            .path = portal_path,
            .interface = interface,
            .member = member,
            .signature = "sha{sv}",
            .files = 1,
        });
        draft.file = file;
        draft.values.string(parent);
        draft.values.file();
        draft.values.close_array(draft.values.open_array("{sv}"));
        desktop.keep_opening(draft.send() catch return);
    }

    /// The docks that know Unity listen for this signal. There may be none.
    pub fn set_badge(desktop: *Desktop, count: u32) void {
        if (desktop.badge_count == count or desktop.is_scripted) return;
        const id = desktop.id;
        if (id.len == 0 or id.len > 255) return;
        for (id) |letter| switch (letter) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '-', '.' => {},
            else => return,
        };
        var room: ["application://".len + 255 + ".desktop".len]u8 = undefined;
        const address = std.fmt.bufPrint(&room, "application://{s}.desktop", .{id}) catch
            unreachable;
        var draft = desktop.bus.start(.{
            .kind = .signal,
            .path = "/com/canonical/Unity/LauncherEntry",
            .interface = "com.canonical.Unity.LauncherEntry",
            .member = "Update",
            .signature = "sa{sv}",
        });
        const values = &draft.values;
        values.string(address);
        const properties = values.open_array("{sv}");
        values.structure();
        values.string("count");
        values.variant("x");
        values.number(i64, count);
        values.option("count-visible", .{ .boolean = count != 0 });
        values.close_array(properties);
        // With no room, a later call with the same count can still send it.
        _ = draft.send() catch return;
        desktop.badge_count = count;
    }

    /// What the desktop says of the notices of the app, for one that wants to know.
    pub fn hear_access(desktop: *Desktop, access: stdx.NoticeAccess) void {
        if (desktop.hears_notice_access) desktop.notice_access.hear(access);
    }

    /// A notice does not wait for this answer. Until then it asks for no sound.
    fn ask_capabilities(desktop: *Desktop) void {
        var draft = desktop.bus.start(.{
            .kind = .call,
            .destination = notifier,
            .path = "/org/freedesktop/Notifications",
            .interface = notifier,
            .member = "GetCapabilities",
        });
        desktop.capabilities_asked = draft.send() catch null;
    }

    /// Returns how to call it from here on. With too many of them the oldest one is not heard
    /// any more, and stays on the screen as long as the desktop likes.
    pub fn show_notice(desktop: *Desktop, notice: stdx.Notice) u32 {
        assert(notice.buttons.len <= stdx.Notice.buttons_max);
        desktop.ticket_last +%= 1;
        if (desktop.ticket_last == 0) desktop.ticket_last = 1;
        const ticket = desktop.ticket_last;
        var shown = &desktop.notices[0];
        for (&desktop.notices) |*one| if (one.ticket < shown.ticket) {
            shown = one;
        };
        shown.* = .{ .ticket = ticket };
        if (desktop.is_scripted) {
            shown.state = .elsewhere;
            return ticket;
        }
        var draft = desktop.bus.start(.{
            .kind = .call,
            .destination = notifier,
            .path = "/org/freedesktop/Notifications",
            .interface = notifier,
            .member = "Notify",
            .signature = "susssasa{sv}i",
        });
        desktop.write_notice(&draft.values, notice);
        const serial = draft.send() catch return ticket;
        shown.state = .{ .asked = serial };
        return ticket;
    }

    fn write_notice(desktop: *const Desktop, values: *Writer, notice: stdx.Notice) void {
        const id = desktop.id;
        var room: [text_max]u8 = undefined;
        values.string(clean(&room, desktop.name, .as_it_is));
        values.number(u32, 0);
        values.string(id);
        values.string(clean(&room, notice.title, .as_it_is));
        // The desktop reads a few marks of HTML here, and only here.
        values.string(clean(&room, notice.body, .without_marks));
        const actions = values.open_array("s");
        // What a press on the notice itself says.
        values.string("default");
        values.string("");
        for (notice.buttons, 0..) |button, index| {
            values.string(&.{'0' + @as(u8, @intCast(index))});
            values.string(clean(&room, button, .as_it_is));
        }
        values.close_array(actions);
        const hints = values.open_array("{sv}");
        if (id.len > 0) values.option("desktop-entry", .{ .string = id });
        values.structure();
        values.string("urgency");
        values.variant("y");
        values.number(u8, @backingInt(notice.urgency));
        switch (notice.sound) {
            .automatic => {},
            .system => if (desktop.has_sound) {
                values.option("sound-name", .{ .string = "message-new-instant" });
            },
            .silent => values.option("suppress-sound", .{ .boolean = true }),
        }
        values.close_array(hints);
        // The desktop knows how long.
        values.number(i32, -1);
    }

    /// Takes it away. It is still told that it closed.
    pub fn close_notice(desktop: *Desktop, ticket: u32) void {
        const shown = desktop.find_notice(ticket) orelse return;
        if (shown.state == .asked) {
            const serial = shown.state.asked;
            shown.state = .{ .unwanted = serial };
        }
        if (shown.state != .shown) return;
        const id = shown.state.shown;
        var draft = desktop.bus.start(.{
            .kind = .call,
            .wants_no_reply = true,
            .destination = notifier,
            .path = "/org/freedesktop/Notifications",
            .interface = notifier,
            .member = "CloseNotification",
            .signature = "u",
        });
        draft.values.number(u32, @backingInt(id));
        _ = draft.send() catch return;
    }

    fn find_notice(desktop: *Desktop, ticket: u32) ?*Shown {
        assert(ticket != 0);
        for (&desktop.notices) |*shown| if (shown.ticket == ticket) return shown;
        return null;
    }

    // What the desktop says.

    /// A message of a type that nobody expected is let go.
    fn hear(desktop: *Desktop, message: *const Message) Reader.Error!void {
        const head = &message.head;
        var body = message.body;
        if (head.kind == .call) {
            // Another process of the app opens its links itself when it is told so.
            return if (desktop.is_leaving)
                desktop.bus.decline(message)
            else
                desktop.hear_call(message);
        }
        if (try desktop.instance.hear_answer(&desktop.bus, message)) return;
        if (desktop.secrets.hear(&desktop.bus, message)) return;
        if (desktop.tray) |*tray| {
            if (desktop.tray_item.hear_answer(&desktop.bus, tray, message)) return;
        }
        if (head.reply_to != 0) return desktop.hear_answer(message);
        if (message.is_signal(settings, "SettingChanged")) {
            const space = try body.string();
            const key = try body.string();
            if (!desktop.portal_owner.said(head)) return;
            try desktop.hear_setting(space, key, &body);
        } else if (message.is_signal(portal_session, "Closed")) {
            if (!desktop.portal_owner.said(head)) return;
            for (&desktop.screens) |*screen| screen.hear_signal(&desktop.bus, message);
            try desktop.hear_shortcuts(message);
        } else if (message.is_signal(request, "Response")) {
            if (desktop.portal_owner.said(head)) {
                for (&desktop.screens) |*screen| screen.hear_signal(&desktop.bus, message);
                try desktop.hear_shortcuts(message);
            }
            for (&desktop.dialogs) |*dialog| {
                if (dialog.state != .open) continue;
                if (!std.mem.eql(u8, dialog.handle[0..dialog.handle_size], head.path)) continue;
                if (!desktop.portal_owner.said(head)) continue;
                dialog.state = .answered;
                dialog.answer = if (message.is_cut) .failed else read_paths(dialog, &body) catch
                    .failed;
            }
        } else if (message.is_signal(bus_name, "NameOwnerChanged")) {
            if (std.mem.eql(u8, head.sender, bus_name)) try desktop.hear_owner(&body);
        } else if (std.mem.eql(u8, head.interface, shortcut_portal.interface)) {
            if (desktop.portal_owner.said(head)) try desktop.hear_shortcuts(message);
        } else if (std.mem.eql(u8, head.interface, tray_item.watcher)) {
            desktop.tray_item.hear_signal(&desktop.bus, message);
        } else if (std.mem.eql(u8, head.interface, notifier)) {
            if (desktop.notifier_owner.said(head)) try desktop.hear_notifier(message);
        }
    }

    fn hear_call(desktop: *Desktop, message: *const Message) void {
        // One that cannot be read is refused as any other.
        const called = desktop.instance.hear_call(&desktop.bus, message) catch null;
        if (called) |some| return desktop.keep_token(some.word);
        if (desktop.tray) |*tray| {
            const id = if (desktop.id.len > 0) desktop.id else desktop.name;
            const item = &desktop.tray_item;
            const heard = item.hear_call(&desktop.bus, tray, id, message) catch null;
            if (heard) |some| return if (some.word) |word| desktop.keep_token(word);
        }
        desktop.bus.decline(message);
    }

    /// Another program has a name of the bus, or nobody has it now.
    fn hear_owner(desktop: *Desktop, body: *Reader) Reader.Error!void {
        const name = try body.string();
        // When nobody had it, the bus started this one for what it was asked.
        const had_owner = (try body.string()).len > 0;
        const owner = try body.string();
        const bus = &desktop.bus;
        // Somebody else may have it now, who knows nothing of what the last one was asked.
        if (std.mem.eql(u8, name, portal)) {
            const shortcuts = &desktop.shortcut_portal;
            if (had_owner) {
                desktop.give_up_dialogs();
                for (&desktop.screens) |*screen| screen.give_up();
                shortcuts.give_up(&desktop.shortcuts);
            }
            desktop.portal_owner.keep(owner);
            if (owner.len > 0) shortcuts.hear_owner(bus, &desktop.shortcuts);
        }
        if (std.mem.eql(u8, name, secret_service) and had_owner) desktop.secrets.give_up();
        if (std.mem.eql(u8, name, tray_item.watcher)) if (desktop.tray) |*tray| {
            desktop.tray_item.hear_owner(bus, tray, owner);
        };
        if (std.mem.eql(u8, name, notifier)) {
            if (had_owner) desktop.give_up_notices();
            desktop.notifier_owner.keep(owner);
            // The next one says it in its answer.
            if (owner.len == 0) desktop.hear_access(.blocked);
            // The first owner may have started because of the question itself.
            if (owner.len > 0 and desktop.capabilities_asked == null) desktop.ask_capabilities();
        }
    }

    fn hear_shortcuts(desktop: *Desktop, message: *const Message) Reader.Error!void {
        const shortcuts = &desktop.shortcut_portal;
        const word = try shortcuts.hear_signal(&desktop.bus, &desktop.shortcuts, message);
        if (word) |some| desktop.keep_token(some);
    }

    fn hear_setting(
        desktop: *Desktop,
        space: []const u8,
        key: []const u8,
        body: *Reader,
    ) Reader.Error!void {
        const is = struct {
            fn is(one: []const u8, other: []const u8) bool {
                return std.mem.eql(u8, one, other);
            }
        }.is;
        if (is(space, appearance)) {
            if (is(key, "color-scheme")) try desktop.hear_scheme(body);
            if (is(key, "reduced-motion")) try desktop.hear_motion(body);
        } else if (is(space, texts_of_gnome) and is(key, text_scale_key)) {
            try desktop.hear_text_scale(body);
        } else if (is(space, windows_of_gnome) and is(key, buttons_key)) {
            try desktop.hear_buttons(body);
        }
    }

    fn hear_notifier(desktop: *Desktop, message: *const Message) Reader.Error!void {
        var body = message.body;
        if (message.is_signal(notifier, "ActionInvoked")) {
            const shown = desktop.find_shown(@fromBackingInt(try body.number(u32))) orelse return;
            const key = try body.string();
            if (std.mem.eql(u8, key, "default")) {
                shown.pressed = .{ .is_button = false };
            } else if (key.len == 1 and key[0] -% '0' < stdx.Notice.buttons_max) {
                shown.pressed = .{ .is_button = true, .button = key[0] - '0' };
            }
        } else if (message.is_signal(notifier, "ActivationToken")) {
            if (desktop.find_shown(@fromBackingInt(try body.number(u32))) == null) return;
            desktop.keep_token(try body.string());
        } else if (message.is_signal(notifier, "NotificationClosed")) {
            const shown = desktop.find_shown(@fromBackingInt(try body.number(u32))) orelse return;
            shown.close();
        }
    }

    fn keep_token(desktop: *Desktop, token: []const u8) void {
        if (token.len >= desktop.token_bytes.len) return;
        @memcpy(desktop.token_bytes[0..token.len], token);
        desktop.token_size = @intCast(token.len);
    }

    /// One that is on the screen. After its end nothing more is heard of it.
    fn find_shown(desktop: *Desktop, id: Shown.Id) ?*Shown {
        for (&desktop.notices) |*shown| {
            if (shown.state == .shown and shown.state.shown == id) return shown;
        }
        return null;
    }

    /// For the command that raises a window, once. Null when the desktop gave none.
    pub fn take_token(desktop: *Desktop) ?[:0]const u8 {
        const size = desktop.token_size;
        if (size == 0) return null;
        desktop.token_size = 0;
        desktop.token_bytes[size] = 0;
        return desktop.token_bytes[0..size :0];
    }

    /// The same after somebody opened the app again, once. Without a word it is empty, and the
    /// window comes back all the same. Null when nobody did.
    pub fn take_call(desktop: *Desktop) ?[:0]const u8 {
        defer desktop.instance.is_called = false;
        return desktop.take_token() orelse if (desktop.instance.is_called) "" else null;
    }

    fn hear_answer(desktop: *Desktop, message: *const Message) Reader.Error!void {
        const is_good = message.head.kind == .reply;
        var body = message.body;
        if (message.head.answers(desktop.capabilities_asked)) {
            desktop.capabilities_asked = null;
            const owner = &desktop.notifier_owner;
            if (is_good and owner.size > 0 and !owner.said(&message.head)) return;
            // One that is there and does not know the question shows notices too.
            const is_there = is_good or !is_absent(message.head.failure);
            desktop.hear_access(if (is_there) .allowed else .blocked);
            if (!is_good or !std.mem.eql(u8, message.head.signature, "as")) return;
            var names = try body.open(.array);
            while (names.has_more()) {
                if (std.mem.eql(u8, try names.string(), "sound")) desktop.has_sound = true;
            }
            return;
        }
        if (desktop.scheme.takes(&message.head)) {
            desktop.portal_owner.keep(message.head.sender);
            switch (desktop.scheme_asked_with) {
                .ReadOne => if (is_good) try desktop.hear_scheme(&body) else {
                    // Without room it stays unknown until the person changes it.
                    desktop.ask_scheme(.Read) catch return;
                },
                .Read => if (is_good) {
                    var held = try body.open(.variant);
                    try desktop.hear_scheme(&held);
                },
            }
            return;
        }
        if (desktop.reduces_motion.takes(&message.head)) {
            if (!is_good) return;
            desktop.portal_owner.keep(message.head.sender);
            return desktop.hear_motion(&body);
        }
        if (desktop.text_scale.takes(&message.head)) {
            if (!is_good) return;
            desktop.portal_owner.keep(message.head.sender);
            return desktop.hear_text_scale(&body);
        }
        if (desktop.title_buttons.takes(&message.head)) {
            if (!is_good) return;
            desktop.portal_owner.keep(message.head.sender);
            return desktop.hear_buttons(&body);
        }
        const bus = &desktop.bus;
        if (desktop.shortcut_portal.hear_answer(bus, &desktop.shortcuts, message)) {
            if (is_good) desktop.portal_owner.keep(message.head.sender);
            return;
        }
        for (&desktop.screens) |*screen| {
            if (!screen.hear_answer(&desktop.bus, message)) continue;
            if (is_good) desktop.portal_owner.keep(message.head.sender);
            return;
        }
        return desktop.hear_shown(message);
    }

    /// What became of a dialog, a notice, or something that was opened.
    fn hear_shown(desktop: *Desktop, message: *const Message) Reader.Error!void {
        for (&desktop.openings) |*opening| {
            if (!message.head.answers(opening.*)) continue;
            opening.* = null;
            return;
        }
        const is_good = message.head.kind == .reply;
        var body = message.body;
        for (&desktop.dialogs_unwanted) |*unwanted| {
            if (!message.head.answers(unwanted.*)) continue;
            unwanted.* = null;
            if (!is_good) return;
            const handle = try body.string();
            if (is_path(handle)) desktop.close_dialog(handle);
            return;
        }
        for (&desktop.dialogs) |*dialog| {
            if (dialog.state != .asked or !message.head.answers(dialog.serial)) continue;
            dialog.state = .answered;
            dialog.answer = .failed;
            if (!is_good) return;
            const handle = try body.string();
            if (handle.len > dialog.handle.len or !is_path(handle)) return;
            desktop.portal_owner.keep(message.head.sender);
            @memcpy(dialog.handle[0..handle.len], handle);
            dialog.handle_size = @intCast(handle.len);
            dialog.state = .open;
            return;
        }
        for (&desktop.notices) |*shown| {
            // One that was given up already is closed, and waits for no answer.
            const asked, const is_unwanted = switch (shown.state) {
                .asked => |asked| .{ asked, false },
                .unwanted => |asked| .{ asked, true },
                .shown, .elsewhere, .closed => continue,
            };
            if (!message.head.answers(asked)) continue;
            // Unless it is a good answer, it was never there.
            shown.close();
            if (!is_good) return;
            const id: Shown.Id = @fromBackingInt(try body.number(u32));
            shown.state = .{ .shown = id };
            desktop.notifier_owner.keep(message.head.sender);
            if (is_unwanted) desktop.close_notice(shown.ticket);
            return;
        }
    }

    fn hear_scheme(desktop: *Desktop, body: *Reader) Reader.Error!void {
        var held = try body.open(.variant);
        desktop.scheme.hear(switch (try held.number(u32)) {
            1 => .dark,
            2 => .light,
            else => .unknown,
        });
    }

    fn hear_motion(desktop: *Desktop, body: *Reader) Reader.Error!void {
        var held = try body.open(.variant);
        desktop.reduces_motion.hear(try held.number(u32) == 1);
    }

    fn hear_text_scale(desktop: *Desktop, body: *Reader) Reader.Error!void {
        var held = try body.open(.variant);
        const said = try held.number(f64);
        if (!std.math.isFinite(said)) return;
        desktop.text_scale.hear(@floatCast(std.math.clamp(said, text_scale_min, text_scale_max)));
    }

    fn hear_buttons(desktop: *Desktop, body: *Reader) Reader.Error!void {
        var held = try body.open(.variant);
        desktop.title_buttons.hear(.parse(try held.string()));
    }

    fn read_paths(dialog: *Dialog, body: *Reader) !stdx.FilesAnswer {
        switch (try body.number(u32)) {
            0 => {},
            1 => return .cancelled,
            else => return .failed,
        }
        var results = try body.open(.array);
        while (results.has_more()) {
            var pair = try results.open(.entry);
            if (!std.mem.eql(u8, try pair.string(), "uris")) continue;
            var held = try pair.open(.variant);
            var uris = try held.open(.array);
            var count: u32 = 0;
            while (uris.has_more()) : (count += 1) {
                if (count == paths_max) return error.TooMany;
                const room = dialog.paths[dialog.size..];
                const size = path_of(try uris.string(), room) orelse return error.NotAPath;
                dialog.size += size;
            }
            if (count > 0) return .chosen;
        }
        return .failed;
    }

    /// The bus is gone, and whoever waits has to know.
    fn give_up(desktop: *Desktop) void {
        if (desktop.is_scripted) return;
        desktop.give_up_dialogs();
        desktop.give_up_notices();
        desktop.hear_access(.blocked);
        desktop.secrets.give_up();
        desktop.instance.give_up();
        if (desktop.tray) |*tray| desktop.tray_item.give_up(tray);
        desktop.shortcut_portal.give_up(&desktop.shortcuts);
        for (&desktop.screens) |*screen| screen.give_up();
    }

    /// Asks the person for a screen or a window to see. False when the last one that this video
    /// showed is still there, and then nothing happens.
    pub fn show_screen(desktop: *Desktop, parent: []const u8, asked: stdx.ScreenAsked) bool {
        const screen = &desktop.screens[asked.video];
        if (!screen.is_idle()) return false;
        if (desktop.is_scripted) screen.pretend() else screen.ask(&desktop.bus, parent, asked);
        return true;
    }

    /// Nothing else is heard of it.
    pub fn stop_screen(desktop: *Desktop, video: stdx.VideoIndex) void {
        desktop.screens[video].stop(&desktop.bus);
    }

    /// The newest picture of it, until the next wait. A script has none.
    pub fn screen_frame(desktop: *const Desktop, video: stdx.VideoIndex) ?stdx.VideoFrame {
        return desktop.screens[video].frame();
    }

    /// Asks for a password that the desktop keeps, or to keep one. False when another question
    /// waits for its answer, and then nothing happens.
    pub fn ask_secret(desktop: *Desktop, asked: stdx.SecretAsked) bool {
        if (!desktop.is_scripted) return desktop.secrets.ask(&desktop.bus, asked);
        if (desktop.secrets.state != .idle) return false;
        desktop.secrets.state = .elsewhere;
        return true;
    }

    /// The app has what it was told, so nothing of it stays here.
    pub fn close_secret(desktop: *Desktop) void {
        desktop.secrets.close();
    }

    /// Whether the app said at the start that it may have an icon there.
    pub fn has_tray(desktop: *const Desktop) bool {
        return desktop.tray != null;
    }

    /// What the app shows there now.
    pub fn shown_tray(desktop: *const Desktop) ?stdx.Tray {
        const books = &(desktop.tray orelse return null);
        return books.shown;
    }

    /// The icon of the app in the tray as it is from now on, or null for none. What does not fit
    /// changes nothing. The app hears whether there is a tray, which a script says.
    pub fn show_tray(desktop: *Desktop, tray: ?stdx.Tray) error{TrayFull}!void {
        const books = &desktop.tray.?;
        try books.fill(tray);
        if (desktop.is_scripted) return;
        const bus = &desktop.bus;
        if (tray != null) desktop.tray_item.show(bus, books) else desktop.tray_item.hide(bus);
    }

    pub fn asked_shortcuts(desktop: *const Desktop) []const stdx.GlobalShortcut {
        return desktop.shortcuts.asked();
    }

    /// The shortcuts that the app wants to hear in any app, instead of the ones of before. It hears
    /// what became of each one, which a script says.
    pub fn ask_global_shortcuts(
        desktop: *Desktop,
        asked: []const stdx.GlobalShortcut,
    ) error{ShortcutsFull}!void {
        try desktop.shortcuts.fill(asked);
        if (desktop.is_scripted) return;
        desktop.shortcut_portal.ask(&desktop.bus, &desktop.shortcuts);
    }

    fn give_up_dialogs(desktop: *Desktop) void {
        desktop.dialogs_unwanted = @splat(null);
        for (&desktop.dialogs) |*dialog| {
            if (dialog.state != .asked and dialog.state != .open) continue;
            dialog.state = .answered;
            dialog.answer = .failed;
        }
    }

    fn give_up_notices(desktop: *Desktop) void {
        desktop.capabilities_asked = null;
        desktop.has_sound = false;
        for (&desktop.notices) |*shown| {
            if (shown.ticket != 0) shown.close();
        }
    }

    // The loop of the app.

    /// Whether there is something to tell without waiting.
    pub fn is_behind(desktop: *const Desktop) bool {
        return desktop.has_unheard or desktop.next_news() != null;
    }

    pub fn prepare_wait(desktop: *Desktop, list: *PollList) void {
        const was_crowded = desktop.bus.is_crowded();
        desktop.bus.prepare_wait(list);
        // What waited for this room is here already, so nothing else would wake the app for it.
        if (was_crowded and !desktop.bus.is_crowded()) desktop.has_unheard = true;
        if (desktop.power) |*power| power.prepare_wait(list);
        for (&desktop.screens) |*screen| screen.prepare_wait(list);
        if (desktop.bus.state == .closed) desktop.give_up();
    }

    pub fn after_wait(desktop: *Desktop, list: *const PollList) void {
        if (desktop.power) |*power| power.after_wait(list, &desktop.power_news);
        for (&desktop.screens) |*screen| screen.after_wait(&desktop.bus, list);
        const bus = &desktop.bus;
        const was_crowded = bus.is_crowded();
        const has_more = bus.after_wait(list) or desktop.has_unheard;
        if (!has_more and !(was_crowded and !bus.is_crowded())) return;
        desktop.has_unheard = false;
        // An answer needs room, so while the other side does not take what was said, nothing else
        // is heard.
        while (!bus.is_crowded()) {
            const message = bus.next() orelse break;
            desktop.hear(&message) catch continue;
        }
        if (desktop.bus.state == .closed) desktop.give_up();
    }

    /// What a turn of the loop does, without waiting for anything.
    pub fn pump(desktop: *Desktop, time_ns: u64, queue: *EventQueue) void {
        var list: PollList = .{};
        desktop.prepare_wait(&list);
        list.wait(0);
        desktop.after_wait(&list);
        desktop.deliver(time_ns, queue);
    }

    /// One at a time: the next one waits here until the app heard it.
    pub fn deliver(desktop: *const Desktop, time_ns: u64, queue: *EventQueue) void {
        if (queue.has_desktop()) return;
        queue.push(time_ns, .{ .desktop = desktop.next_news() orelse return });
    }

    pub fn next_news(desktop: *const Desktop) ?DesktopNews {
        if (desktop.scheme.is_news) return .{ .color_scheme = desktop.scheme.value };
        if (desktop.reduces_motion.is_news) {
            return .{ .reduces_motion = desktop.reduces_motion.value };
        }
        if (desktop.text_scale.is_news) return .{ .text_scale = desktop.text_scale.value };
        if (desktop.title_buttons.is_news) {
            return .{ .title_buttons = desktop.title_buttons.value };
        }
        const power = &desktop.power_news;
        if (power.fell_asleep) return .{ .sleeps = true };
        if (power.woke) return .{ .sleeps = false };
        if (power.saving_is_news) return .{ .saves_power = power.is_saving };
        if (desktop.heat_is_news) return .{ .heat = desktop.heat };
        if (desktop.notice_access.is_news) {
            return .{ .notice_access = desktop.notice_access.value };
        }
        const secrets = &desktop.secrets;
        if (secrets.state == .answered) return .{ .secret = .{
            .answer = secrets.answer,
            .told = if (secrets.kind == .find and secrets.answer == .done)
                secrets.room.told()
            else
                "",
        } };
        if (desktop.dialogs_were_asked) for (&desktop.dialogs, 0..) |*dialog, window| {
            if (dialog.state != .answered) continue;
            return .{ .files = .{
                .window = .of(window),
                .answer = dialog.answer,
                .paths = if (dialog.answer == .chosen) dialog.paths[0..dialog.size] else "",
            } };
        };
        if (desktop.ticket_last > 0) for (&desktop.notices) |*shown| {
            if (shown.ticket == 0) continue;
            if (shown.pressed) |pressed| return .{ .notice = .{
                .ticket = shown.ticket,
                .what = if (pressed.is_button) .pressed else .opened,
                .button = pressed.button,
            } };
            if (shown.state == .closed) return .{
                .notice = .{ .ticket = shown.ticket, .what = .closed },
            };
        };
        if (desktop.instance.news()) |links| return .{ .links = links };
        if (desktop.tray) |*tray| if (tray.next()) |news| return .{ .tray = news };
        if (desktop.shortcuts.next()) |said| return .{ .global_shortcut = .{
            .news = said.news,
            .keys = said.keys,
        } };
        // The last ones, because they never end.
        for (&desktop.screens, 0..) |*screen, index| {
            const video: stdx.VideoIndex = @intCast(index);
            if (screen.news) |what| return .{ .screen = .{ .what = what, .video = video } };
            if (!screen.has_frame) continue;
            const frame = screen.frame() orelse continue;
            return .{ .screen = .{
                .what = .shown,
                .video = video,
                .width = @intCast(frame.width),
                .height = @intCast(frame.height),
            } };
        }
        return null;
    }

    /// The app is about to hear this. False when it makes no sense to it, which only happens with
    /// a script: it answers what nobody asked.
    pub fn hears(desktop: *Desktop, news: DesktopNews) bool {
        switch (news) {
            .color_scheme => |scheme| desktop.scheme.told(scheme, desktop.is_scripted),
            .reduces_motion => |reduces| {
                desktop.reduces_motion.told(reduces, desktop.is_scripted);
            },
            .text_scale => |scale| desktop.text_scale.told(scale, desktop.is_scripted),
            .title_buttons => |buttons| {
                desktop.title_buttons.told(buttons, desktop.is_scripted);
            },
            .sleeps => |sleeps| {
                const power = &desktop.power_news;
                if (sleeps) power.fell_asleep = false else power.woke = false;
            },
            .saves_power => |saves| {
                const power = &desktop.power_news;
                if (desktop.is_scripted) power.is_saving = saves;
                if (power.is_saving == saves) power.saving_is_news = false;
            },
            .heat => |heat| {
                if (desktop.is_scripted) desktop.heat = heat;
                if (desktop.heat == heat) desktop.heat_is_news = false;
            },
            .notice_access => |access| desktop.notice_access.told(access, desktop.is_scripted),
            // Nothing of them is kept here.
            .keyboard_layout, .menu => {},
            // On a Mac they come from the window, and then there are none here.
            .links => |links| desktop.instance.hears(links),
            .tray => |tray| {
                const books = if (desktop.tray) |*some| some else return false;
                return books.hears(tray, desktop.is_scripted);
            },
            .global_shortcut => |said| return desktop.shortcuts.hears(.{
                .news = said.news,
                .keys = said.keys,
            }, desktop.is_scripted),
            .display => |display| return display.number < stdx.displays_max,
            .screen => |screen_news| return desktop.hears_screen(screen_news),
            // It is over with `close_secret`.
            .secret => return desktop.secrets.state != .idle,
            .files => |files| {
                if (files.window.index() >= windows_max) return false;
                const dialog = &desktop.dialogs[files.window.index()];
                if (dialog.state == .idle) return false;
                dialog.state = .idle;
            },
            .notice => |notice| {
                if (notice.ticket == 0) return false;
                const shown = desktop.find_notice(notice.ticket) orelse return false;
                if (notice.what == .closed) shown.* = .{} else shown.pressed = null;
            },
        }
        return true;
    }

    fn hears_screen(desktop: *Desktop, news: stdx.ScreenNews) bool {
        const screen = &desktop.screens[news.video];
        // The app may have left that screen since this was said, and asked for another one. Nothing
        // that waits here is of a screen that was left.
        const is_there = if (news.what == .shown) screen.has_frame else screen.news == news.what;
        if (!is_there and !desktop.is_scripted) return false;
        const is_known = screen.step == .elsewhere or !desktop.is_scripted;
        screen.has_frame = false;
        if (news.what == .shown) return is_known;
        screen.news = null;
        if (desktop.is_scripted) screen.step = .idle;
        return is_known;
    }

    /// Whether this window waits for files.
    pub fn is_choosing(desktop: *const Desktop, window: WindowIndex) bool {
        return desktop.dialogs[window.index()].state != .idle;
    }
};

/// Whether a failure says that nobody has the name that was called, and that nobody can start it.
fn is_absent(failure: []const u8) bool {
    const errors = "org.freedesktop.DBus.Error.";
    if (!std.mem.startsWith(u8, failure, errors)) return false;
    const why = failure[errors.len..];
    return std.mem.startsWith(u8, why, "Spawn.") or for ([_][]const u8{
        "ServiceUnknown", "NameHasNoOwner", "Disconnected", "AccessDenied",
    }) |name| {
        if (std.mem.eql(u8, why, name)) break true;
    } else false;
}

const text_max = 1 << 10;

/// Text of the app as the bus takes it. What is no text would close the connection, so it becomes
/// the sign for that, and what does not fit is cut between two letters.
pub fn clean(
    room: *[text_max]u8,
    bytes: []const u8,
    how: enum { as_it_is, without_marks },
) []const u8 {
    var size: u32 = 0;
    var letters: stdx.Letters = .{ .bytes = bytes };
    while (letters.next()) |letter| {
        const written = if (how == .as_it_is) letter.bytes else switch (letter.bytes[0]) {
            '<' => "&lt;",
            '>' => "&gt;",
            '&' => "&amp;",
            else => letter.bytes,
        };
        if (room.len - size < written.len) break;
        @memcpy(room[size..][0..written.len], written);
        size += @intCast(written.len);
    }
    return room[0..size];
}

test "desktop: one that has no tray nor shortcuts says so, once for each thing" {
    const allocator = std.testing.allocator;
    var desktop: Desktop = try .init(allocator, .{
        // Never the one of the person.
        .address = "unix:path=/nowhere",
        .name = "test",
        .tray = .{},
        .global_shortcuts = 2,
    });
    defer desktop.deinit(allocator);
    try desktop.show_tray(.{
        .title = "Notes",
        .picture = .{ .side = 1, .bytes = &.{ 0, 0, 0, 255 } },
    });
    const Global = enum { show, pause };
    try desktop.ask_global_shortcuts(&.{
        .of("Show", Global.show, "ctrl+alt+n"),
        .of("Pause", Global.pause, "ctrl+alt+p"),
    });
    var tray_count: u32 = 0;
    var shortcut_count: u32 = 0;
    while (desktop.next_news()) |news| {
        try std.testing.expect(desktop.hears(news));
        switch (news) {
            .tray => |tray| {
                try std.testing.expectEqual(.missing, tray.what);
                tray_count += 1;
            },
            .global_shortcut => |said| {
                try std.testing.expectEqual(.missing, said.news.what);
                shortcut_count += 1;
            },
            else => {},
        }
    }
    try std.testing.expectEqual(1, tray_count);
    try std.testing.expectEqual(2, shortcut_count);
}

test "desktop: a notice that nobody can show closes at once" {
    const allocator = std.testing.allocator;
    var desktop: Desktop = try .init(allocator, .{ .name = "a", .address = "" });
    defer desktop.deinit(allocator);
    const ticket = desktop.show_notice(.{ .title = "a" });
    desktop.close_notice(ticket);
    const news = desktop.next_news().?.notice;
    try std.testing.expectEqual(ticket, news.ticket);
    try std.testing.expectEqual(.closed, news.what);
}

test "desktop: a text that is none, and one that is too long" {
    var room: [text_max]u8 = undefined;
    const expect_text = std.testing.expectEqualStrings;
    try expect_text("a\u{FFFD}\u{FFFD}b", clean(&room, "a\xff\x00b", .as_it_is));
    try expect_text("a <b> & ñ", clean(&room, "a <b> & ñ", .as_it_is));
    try expect_text("a &lt;b&gt; &amp; ñ", clean(&room, "a <b> & ñ", .without_marks));
    try expect_text("\u{FFFD}", clean(&room, "\xc3", .as_it_is));
    const long: [400][3]u8 = @splat("あ".*);
    try std.testing.expectEqual(1_023, clean(&room, @ptrCast(&long), .as_it_is).len);
}

/// Writes the path of `file:///a%20b` and a zero, and returns how long both are. Null for what is
/// not a file of this computer, and when it does not fit.
pub fn path_of(uri: []const u8, room: []u8) ?u32 {
    const scheme = "file://";
    if (!std.ascii.startsWithIgnoreCase(uri, scheme)) return null;
    var rest = uri[scheme.len..];
    // Some write who has the file, and only we do.
    const own = "localhost/";
    if (std.ascii.startsWithIgnoreCase(rest, own)) rest = rest[own.len - 1 ..];
    if (rest.len == 0 or rest[0] != '/') return null;
    if (room.len == 0) return null;
    const whole = stdx.unescape(rest, room[0 .. room.len - 1]) orelse return null;
    const size: u32 = @intCast(to_disk(room[0..whole]).len);
    room[size] = 0;
    return size + 1;
}

test "desktop: the path of a file, and what is none" {
    var room: [12]u8 = undefined;
    for ([_][2][]const u8{
        .{ "file:///a%20b", "/a b" },
        .{ "FILE://localhost/ni%C3%B1o", "/niño" },
        .{ "file:///12345678901", "" },
        .{ "file:///1234567890", "/1234567890" },
        .{ "file://server/a", "" },
        .{ "file:///a%2", "" },
        .{ "file:///a%00", "" },
        .{ "file:///a%+1", "" },
        .{ "https://a/b", "" },
        .{ "file://", "" },
    }) |pair| {
        const size = path_of(pair[0], &room);
        try std.testing.expectEqual(pair[1].len == 0, size == null);
        if (size) |some| {
            try std.testing.expectEqualStrings(pair[1], room[0 .. some - 1]);
            try std.testing.expectEqual(0, room[some - 1]);
        }
    }
}
