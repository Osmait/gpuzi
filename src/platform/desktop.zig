//! What the desktop does for an app over D-Bus (ADR 0053): it says whether the person prefers
//! light or dark, lets them choose files, opens links and shows notices. Whatever is not there is
//! answered as such, and the app goes on.

const std = @import("std");
const stdx = @import("stdx");
const Bus = @import("bus/bus.zig").Bus;
const EventQueue = @import("event.zig").EventQueue;
const Head = @import("bus/envelope.zig").Head;
const Message = @import("bus/envelope.zig").Message;
const PollList = @import("poll_list.zig").PollList;
const Reader = @import("bus/reader.zig").Reader;
const Writer = @import("bus/writer.zig").Writer;
const session_address = @import("bus/address.zig").session_address;
const windows_max = @import("event.zig").windows_max;
const WindowIndex = stdx.WindowIndex;
const system = @import("system.zig");
const assert = stdx.assert;

pub const notices_max = 16;
/// Of what one dialog answers.
pub const paths_size_max = 16 << 10;
const paths_max = 256;

const portal = "org.freedesktop.portal.Desktop";
const portal_path = "/org/freedesktop/portal/desktop";
const settings = "org.freedesktop.portal.Settings";
const request = "org.freedesktop.portal.Request";
const appearance = "org.freedesktop.appearance";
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
};

pub const Desktop = struct {
    bus: Bus,
    /// What the desktop calls the app, and the name of its `.desktop` file.
    name: []const u8,
    id: []const u8,
    is_scripted: bool,
    scheme_asked: u32 = 0,
    /// How it was asked for the last time.
    scheme_asked_with: SchemeCall = .ReadOne,
    scheme: stdx.ColorScheme = .unknown,
    scheme_is_news: bool = false,
    motion_asked: u32 = 0,
    reduces_motion: bool = false,
    motion_is_news: bool = false,
    portal_owner: Owner = .{},
    notifier_owner: Owner = .{},
    dialogs: [windows_max]Dialog,
    notices: [notices_max]Shown = @splat(.{}),
    ticket_last: u32 = 0,
    /// What the compositor wants to hear to raise a window for the notice that was pressed last.
    token_bytes: [256]u8 = undefined,
    token_size: u16 = 0,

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
        serial: u32 = 0,
        handle: [256]u8 = undefined,
        handle_size: u16 = 0,
        /// The call of one that nobody wants any more, whose handle did not come yet.
        serial_unwanted: u32 = 0,
    };

    /// The program that has one of the names, as the bus calls it. Any other one could send its
    /// signals straight to the app, and the rules of `greet` do not stop those.
    const Owner = struct {
        /// The bus gives no longer name.
        name: [255]u8 = undefined,
        size: u8 = 0,

        fn keep(owner: *Owner, name: []const u8) void {
            owner.size = 0;
            // Not a program: the bus itself says that nobody has the name.
            if (name.len > owner.name.len or !std.mem.startsWith(u8, name, ":")) return;
            @memcpy(owner.name[0..name.len], name);
            owner.size = @intCast(name.len);
        }

        fn said(owner: *const Owner, head: *const Head) bool {
            return std.mem.eql(u8, owner.name[0..owner.size], head.sender);
        }
    };

    const Shown = struct {
        /// Zero when nobody uses this one.
        ticket: u32 = 0,
        serial: u32 = 0,
        /// What the desktop calls it, once it said so.
        id: ?u32 = null,
        /// The app does not want it any more, and the desktop did not say yet how it calls it.
        is_unwanted: bool = false,
        pressed: ?struct { is_button: bool, button: u8 = 0 } = null,
        is_closed: bool = false,
    };

    pub fn init(allocator: std.mem.Allocator, options: Options) error{OutOfMemory}!Desktop {
        assert(options.windows >= 1 and options.windows <= windows_max);
        // With a script nobody sends nor chooses anything.
        const is_real = !options.is_scripted;
        const unused: Bus.Options = .{ .in_size = 1 << 10, .out_size = 1 << 10 };
        var bus: Bus = try .init(allocator, if (is_real) .{} else unused);
        errdefer bus.deinit(allocator);
        var dialogs: [windows_max]Dialog = @splat(.{});
        errdefer for (dialogs) |dialog| allocator.free(dialog.paths);
        for (dialogs[0..options.windows]) |*dialog| {
            dialog.paths = try allocator.alloc(u8, if (is_real) paths_size_max else 16);
        }
        var desktop: Desktop = .{
            .bus = bus,
            .name = options.name,
            .id = options.id,
            .is_scripted = options.is_scripted,
            .dialogs = dialogs,
        };
        if (!options.is_scripted) desktop.connect(options.address);
        return desktop;
    }

    pub fn deinit(desktop: *Desktop, allocator: std.mem.Allocator) void {
        for (desktop.dialogs) |dialog| allocator.free(dialog.paths);
        desktop.bus.deinit(allocator);
        desktop.* = undefined;
    }

    fn connect(desktop: *Desktop, address: ?[]const u8) void {
        var room: [256]u8 = undefined;
        const found = address orelse session_address(&room) orelse return;
        if (desktop.bus.connect(found)) desktop.greet();
    }

    /// The first questions, once there is somebody to ask.
    pub fn greet(desktop: *Desktop) void {
        const bus = &desktop.bus;
        for ([_][]const u8{
            "type='signal',sender='" ++ portal ++ "',interface='" ++ settings ++
                "',member='SettingChanged',arg0='" ++ appearance ++ "'",
            "type='signal',sender='" ++ portal ++ "',interface='" ++ request ++
                "',member='Response'",
            "type='signal',sender='" ++ notifier ++ "',interface='" ++ notifier ++ "'",
            owner_changed ++ portal ++ "'",
            owner_changed ++ notifier ++ "'",
            // All of it has room: nothing was sent before.
        }) |rule| bus.listen(rule) catch unreachable;
        desktop.ask_scheme(.ReadOne) catch unreachable;
        // The portals that know of it have `ReadOne`.
        var draft = desktop.call_portal(settings, "ReadOne", "ss");
        draft.values.string(appearance);
        draft.values.string("reduced-motion");
        desktop.motion_asked = draft.send() catch unreachable;
    }

    fn ask_scheme(desktop: *Desktop, with: SchemeCall) error{NotSent}!void {
        var draft = desktop.call_portal(settings, @tagName(with), "ss");
        draft.values.string(appearance);
        draft.values.string("color-scheme");
        desktop.scheme_asked = try draft.send();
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

    // What the app asks for.

    /// False when this window has a dialog already. Otherwise there will be an answer, also when
    /// there is nobody to show it. `parent` is how the desktop calls the window, or empty.
    pub fn choose_files(
        desktop: *Desktop,
        window: WindowIndex,
        parent: []const u8,
        asked: stdx.FilesAsked,
    ) bool {
        const dialog = &desktop.dialogs[window.index()];
        assert(dialog.paths.len > 0);
        if (dialog.state != .idle) return false;
        dialog.size = 0;
        dialog.state = .asked;
        if (desktop.is_scripted) return true;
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
            .asked => dialog.serial_unwanted = dialog.serial,
            .open => desktop.close_dialog(dialog.handle[0..dialog.handle_size]),
        }
        if (dialog.state == .idle or dialog.state == .answered) return;
        dialog.state = .answered;
        dialog.answer = .cancelled;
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
        _ = draft.send() catch return;
    }

    /// In the program that the person opens such files with. Nobody says whether it worked.
    pub fn open_file(desktop: *Desktop, parent: []const u8, path: []const u8) void {
        desktop.send_file("OpenFile", parent, path);
    }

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
        const file = system.open_to_read(path) orelse return;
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
        _ = draft.send() catch return;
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
        if (desktop.is_scripted) return ticket;
        var draft = desktop.bus.start(.{
            .kind = .call,
            .destination = notifier,
            .path = "/org/freedesktop/Notifications",
            .interface = notifier,
            .member = "Notify",
            .signature = "susssasa{sv}i",
        });
        write_notice(&draft.values, desktop.name, desktop.id, notice);
        shown.serial = draft.send() catch {
            shown.is_closed = true;
            return ticket;
        };
        return ticket;
    }

    fn write_notice(values: *Writer, name: []const u8, id: []const u8, notice: stdx.Notice) void {
        var room: [text_max]u8 = undefined;
        values.string(clean(&room, name, .as_it_is));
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
        values.close_array(hints);
        // The desktop knows how long.
        values.number(i32, -1);
    }

    /// Takes it away. It is still told that it closed.
    pub fn close_notice(desktop: *Desktop, ticket: u32) void {
        const shown = desktop.find_notice(ticket) orelse return;
        const id = shown.id orelse {
            shown.is_unwanted = true;
            return;
        };
        var draft = desktop.bus.start(.{
            .kind = .call,
            .wants_no_reply = true,
            .destination = notifier,
            .path = "/org/freedesktop/Notifications",
            .interface = notifier,
            .member = "CloseNotification",
            .signature = "u",
        });
        draft.values.number(u32, id);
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
        if (head.kind == .call) return desktop.bus.decline(message);
        if (head.reply_to != 0) return desktop.hear_answer(message);
        if (message.is_signal(settings, "SettingChanged")) {
            if (!std.mem.eql(u8, try body.string(), appearance)) return;
            const key = try body.string();
            if (!desktop.portal_owner.said(head)) return;
            if (std.mem.eql(u8, key, "color-scheme")) try desktop.hear_scheme(&body);
            if (std.mem.eql(u8, key, "reduced-motion")) try desktop.hear_motion(&body);
        } else if (message.is_signal(request, "Response")) {
            for (&desktop.dialogs) |*dialog| {
                if (dialog.state != .open) continue;
                if (!std.mem.eql(u8, dialog.handle[0..dialog.handle_size], head.path)) continue;
                if (!desktop.portal_owner.said(head)) continue;
                dialog.state = .answered;
                dialog.answer = if (message.is_cut) .failed else read_paths(dialog, &body) catch
                    .failed;
            }
        } else if (message.is_signal(bus_name, "NameOwnerChanged")) {
            if (!std.mem.eql(u8, head.sender, bus_name)) return;
            const name = try body.string();
            // When nobody had it, the bus started this one for what it was asked.
            const had_owner = (try body.string()).len > 0;
            const owner = try body.string();
            // Somebody else may have it now, who knows nothing of what the last one was asked.
            if (std.mem.eql(u8, name, portal)) {
                if (had_owner) desktop.give_up_dialogs();
                desktop.portal_owner.keep(owner);
            }
            if (std.mem.eql(u8, name, notifier)) {
                if (had_owner) desktop.give_up_notices();
                desktop.notifier_owner.keep(owner);
            }
        } else if (std.mem.eql(u8, head.interface, notifier)) {
            if (desktop.notifier_owner.said(head)) try desktop.hear_notifier(message);
        }
    }

    fn hear_notifier(desktop: *Desktop, message: *const Message) Reader.Error!void {
        var body = message.body;
        if (message.is_signal(notifier, "ActionInvoked")) {
            const shown = desktop.find_shown(try body.number(u32)) orelse return;
            const key = try body.string();
            if (std.mem.eql(u8, key, "default")) {
                shown.pressed = .{ .is_button = false };
            } else if (key.len == 1 and key[0] -% '0' < stdx.Notice.buttons_max) {
                shown.pressed = .{ .is_button = true, .button = key[0] - '0' };
            }
        } else if (message.is_signal(notifier, "ActivationToken")) {
            if (desktop.find_shown(try body.number(u32)) == null) return;
            const token = try body.string();
            if (token.len >= desktop.token_bytes.len) return;
            @memcpy(desktop.token_bytes[0..token.len], token);
            desktop.token_size = @intCast(token.len);
        } else if (message.is_signal(notifier, "NotificationClosed")) {
            const shown = desktop.find_shown(try body.number(u32)) orelse return;
            shown.is_closed = true;
        }
    }

    /// One that is on the screen. After its end nothing more is heard of it.
    fn find_shown(desktop: *Desktop, id: u32) ?*Shown {
        for (&desktop.notices) |*shown| {
            if (shown.ticket != 0 and shown.id == id and !shown.is_closed) return shown;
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

    fn hear_answer(desktop: *Desktop, message: *const Message) Reader.Error!void {
        const serial = message.head.reply_to;
        const is_good = message.head.kind == .reply;
        var body = message.body;
        if (serial == desktop.scheme_asked) {
            desktop.portal_owner.keep(message.head.sender);
            desktop.scheme_asked = 0;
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
        if (serial == desktop.motion_asked) {
            desktop.motion_asked = 0;
            if (!is_good) return;
            desktop.portal_owner.keep(message.head.sender);
            return desktop.hear_motion(&body);
        }
        for (&desktop.dialogs) |*dialog| {
            if (serial != 0 and dialog.serial_unwanted == serial) {
                dialog.serial_unwanted = 0;
                if (is_good) desktop.close_dialog(try body.string());
                return;
            }
            if (dialog.state != .asked or dialog.serial != serial) continue;
            dialog.state = .answered;
            dialog.answer = .failed;
            if (!is_good) return;
            const handle = try body.string();
            if (handle.len > dialog.handle.len) return;
            desktop.portal_owner.keep(message.head.sender);
            @memcpy(dialog.handle[0..handle.len], handle);
            dialog.handle_size = @intCast(handle.len);
            dialog.state = .open;
            return;
        }
        for (&desktop.notices) |*shown| {
            if (shown.ticket == 0 or shown.id != null or shown.serial != serial) continue;
            // Given up already, and whoever showed it is about to hear so.
            if (shown.is_closed) return;
            // Unless it is a good answer, it was never there.
            shown.is_closed = true;
            if (!is_good) return;
            shown.id = try body.number(u32);
            desktop.notifier_owner.keep(message.head.sender);
            shown.is_closed = false;
            if (shown.is_unwanted) desktop.close_notice(shown.ticket);
            return;
        }
    }

    fn hear_scheme(desktop: *Desktop, body: *Reader) Reader.Error!void {
        var held = try body.open(.variant);
        const scheme: stdx.ColorScheme = switch (try held.number(u32)) {
            1 => .dark,
            2 => .light,
            else => .unknown,
        };
        if (scheme == desktop.scheme) return;
        desktop.scheme = scheme;
        desktop.scheme_is_news = true;
    }

    fn hear_motion(desktop: *Desktop, body: *Reader) Reader.Error!void {
        var held = try body.open(.variant);
        const reduces = try held.number(u32) == 1;
        if (reduces == desktop.reduces_motion) return;
        desktop.reduces_motion = reduces;
        desktop.motion_is_news = true;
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
    }

    fn give_up_dialogs(desktop: *Desktop) void {
        for (&desktop.dialogs) |*dialog| {
            dialog.serial_unwanted = 0;
            if (dialog.state != .asked and dialog.state != .open) continue;
            dialog.state = .answered;
            dialog.answer = .failed;
        }
    }

    fn give_up_notices(desktop: *Desktop) void {
        for (&desktop.notices) |*shown| {
            if (shown.ticket != 0) shown.is_closed = true;
        }
    }

    // The loop of the app.

    /// Whether there is something to tell without waiting.
    pub fn is_behind(desktop: *const Desktop) bool {
        return desktop.next_news() != null;
    }

    pub fn prepare_wait(desktop: *Desktop, list: *PollList) void {
        desktop.bus.prepare_wait(list);
        if (desktop.bus.state == .closed) desktop.give_up();
    }

    pub fn after_wait(desktop: *Desktop, list: *const PollList) void {
        if (!desktop.bus.after_wait(list)) return;
        while (desktop.bus.next()) |message| desktop.hear(&message) catch continue;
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

    fn next_news(desktop: *const Desktop) ?DesktopNews {
        if (desktop.scheme_is_news) return .{ .color_scheme = desktop.scheme };
        if (desktop.motion_is_news) return .{ .reduces_motion = desktop.reduces_motion };
        for (&desktop.dialogs, 0..) |*dialog, window| {
            if (dialog.state != .answered) continue;
            return .{ .files = .{
                .window = .of(window),
                .answer = dialog.answer,
                .paths = if (dialog.answer == .chosen) dialog.paths[0..dialog.size] else "",
            } };
        }
        for (&desktop.notices) |*shown| {
            if (shown.ticket == 0) continue;
            if (shown.pressed) |pressed| return .{ .notice = .{
                .ticket = shown.ticket,
                .what = if (pressed.is_button) .pressed else .opened,
                .button = pressed.button,
            } };
            if (shown.is_closed) return .{
                .notice = .{ .ticket = shown.ticket, .what = .closed },
            };
        }
        return null;
    }

    /// The app is about to hear this. False when it makes no sense to it, which only happens with
    /// a script: it answers what nobody asked.
    pub fn hears(desktop: *Desktop, news: DesktopNews) bool {
        switch (news) {
            .color_scheme => |scheme| {
                if (desktop.is_scripted) desktop.scheme = scheme;
                // It may have changed again since.
                if (desktop.scheme == scheme) desktop.scheme_is_news = false;
            },
            .reduces_motion => |reduces| {
                if (desktop.is_scripted) desktop.reduces_motion = reduces;
                if (desktop.reduces_motion == reduces) desktop.motion_is_news = false;
            },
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

    /// Whether this window waits for files.
    pub fn is_choosing(desktop: *const Desktop, window: WindowIndex) bool {
        return desktop.dialogs[window.index()].state != .idle;
    }
};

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
    const size = stdx.unescape(rest, room[0 .. room.len - 1]) orelse return null;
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
