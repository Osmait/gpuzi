//! The desktop of the check: a bus with one app, whose messages it reads and answers.

const std = @import("std");
const gpuzi = @import("gpuzi");
const platform = @import("platform");

pub const Desk = struct {
    listener: std.c.fd_t,
    path: [80]u8,
    path_size: u8,
    /// Our end of the connection, once the greeting is over.
    bus: platform.Bus,
    scheme_asked: u32 = 0,
    dialog_serial: u32 = 0,
    dialog_count: u32 = 0,
    notice_serial: u32 = 0,
    /// The last one that the app took away.
    closed_id: u32 = 0,
    line: [512]u8 = undefined,
    line_size: u32 = 0,

    const app_name = ":1.7";
    const portal = "org.freedesktop.portal.";
    const notifier = "org.freedesktop.Notifications";

    pub fn init(gpa: std.mem.Allocator) !Desk {
        var desk: Desk = .{
            .listener = std.c.socket(std.c.AF.UNIX, std.c.SOCK.STREAM, 0),
            .path = undefined,
            .path_size = 0,
            .bus = try .init(gpa, .{}),
        };
        errdefer desk.bus.deinit(gpa);
        // An abstract one, which leaves no file.
        const place = try std.fmt.bufPrint(&desk.path, "unix:abstract=gpuzi-portals-{d}-{d}", .{
            std.c.getpid(),
            desk.listener,
        });
        desk.path_size = @intCast(place.len);
        const name = place["unix:abstract=".len..];
        var socket: std.c.sockaddr.un = .{ .path = @splat(0) };
        @memcpy(socket.path[1..][0..name.len], name);
        const size: std.c.socklen_t = @intCast(@offsetOf(std.c.sockaddr.un, "path") + 1 + name.len);
        if (std.c.bind(desk.listener, @ptrCast(&socket), size) != 0) return error.NoSocket;
        if (std.c.listen(desk.listener, 1) != 0) return error.NoSocket;
        return desk;
    }

    pub fn deinit(desk: *Desk, gpa: std.mem.Allocator) void {
        desk.bus.deinit(gpa);
        _ = std.c.close(desk.listener);
    }

    pub fn address(desk: *const Desk) []const u8 {
        return desk.path[0..desk.path_size];
    }

    /// The app has connected. Takes its greeting and gives it a name.
    pub fn greet(desk: *Desk, app: *platform.Desktop) !void {
        const socket = std.c.accept(desk.listener, null, null);
        if (socket < 0) return error.NoSocket;
        const no_wait: c_int = @bitCast(std.c.O{ .NONBLOCK = true });
        _ = std.c.fcntl(socket, std.c.F.SETFL, no_wait);
        app.bus.flush();
        const end = "BEGIN\r\n";
        var greeting: [256]u8 = undefined;
        var size: u32 = 0;
        // Ends because the greeting is there already, whole.
        while (!std.mem.endsWith(u8, greeting[0..size], end)) : (size += 1) {
            if (size == greeting.len) return error.NoGreeting;
            if (std.c.recv(socket, greeting[size..].ptr, 1, 0) != 1) return error.NoGreeting;
        }
        const ok = "OK 0123456789abcdef0123456789abcdef\r\n";
        if (std.c.send(socket, ok, ok.len, 0) != ok.len) return error.NoGreeting;
        // From here both ends speak the same.
        desk.bus.descriptor = socket;
        desk.bus.state = .open;
        try desk.listen();
    }

    pub fn leave(desk: *Desk) void {
        desk.bus.close();
    }

    pub fn speak(desk: *Desk) void {
        desk.bus.flush();
    }

    // What the app says.

    /// The last thing that was asked, in one line.
    pub fn asked(desk: *const Desk) []const u8 {
        return desk.line[0..desk.line_size];
    }

    pub fn listen(desk: *Desk) !void {
        if (desk.bus.state == .closed) return;
        desk.bus.receive();
        while (desk.bus.next()) |message| try desk.hear(&message);
        desk.bus.flush();
    }

    fn hear(desk: *Desk, message: *const platform.BusMessage) !void {
        const head = &message.head;
        if (head.kind != .call or message.is_cut) return error.NotACall;
        var body = message.body;
        if (message.is_call("org.freedesktop.DBus", "Hello")) {
            var draft = desk.answer(head.serial, "s");
            draft.values.string(app_name);
            _ = try draft.send();
        } else if (message.is_call("org.freedesktop.DBus", "AddMatch")) {
            return;
        } else if (message.is_call(portal ++ "Settings", "ReadOne")) {
            desk.scheme_asked = head.serial;
        } else if (std.mem.eql(u8, head.interface, portal ++ "FileChooser")) {
            desk.dialog_serial = head.serial;
            desk.dialog_count += 1;
            try desk.note_dialog(head.member, &body);
        } else if (message.is_call(portal ++ "OpenURI", "OpenURI")) {
            desk.line_size = 0;
            const parent = try body.string();
            try desk.note("OpenURI |{s}| {s} |", .{ parent, try body.string() });
        } else if (message.is_call(notifier, "Notify")) {
            desk.notice_serial = head.serial;
            try desk.note_notice(&body);
        } else if (message.is_call(notifier, "CloseNotification")) {
            desk.closed_id = try body.number(u32);
        } else return error.UnknownCall;
    }

    fn note(desk: *Desk, comptime format: []const u8, arguments: anytype) !void {
        const written = try std.fmt.bufPrint(desk.line[desk.line_size..], format, arguments);
        desk.line_size += @intCast(written.len);
    }

    fn note_dialog(desk: *Desk, member: []const u8, body: *platform.BusReader) !void {
        desk.line_size = 0;
        const parent = try body.string();
        try desk.note("{s} |{s}| {s} |", .{ member, parent, try body.string() });
        var options = try body.open(.array);
        while (options.has_more()) {
            var pair = try options.open(.entry);
            const name = try pair.string();
            try desk.note(" {s}", .{name});
            var held = try pair.open(.variant);
            if (std.mem.eql(u8, name, "current_name")) {
                try desk.note("={s}", .{try held.string()});
            } else if (std.mem.eql(u8, name, "current_folder")) {
                var bytes = try held.open(.array);
                try desk.note("=", .{});
                while (bytes.has_more()) {
                    const byte = try bytes.number(u8);
                    if (byte != 0) try desk.note("{c}", .{byte});
                }
            } else if (std.mem.eql(u8, name, "filters")) {
                var filters = try held.open(.array);
                while (filters.has_more()) try desk.note_filter(&filters);
            } else if (!try held.boolean()) return error.OptionOff;
        }
    }

    fn note_filter(desk: *Desk, filters: *platform.BusReader) !void {
        var filter = try filters.open(.structure);
        try desk.note(":{s}(", .{try filter.string()});
        var patterns = try filter.open(.array);
        while (patterns.has_more()) {
            var pattern = try patterns.open(.structure);
            if (try pattern.number(u32) != 0) return error.NotAPattern;
            try desk.note("{s}{s}", .{
                try pattern.string(),
                if (patterns.has_more()) "," else ")",
            });
        }
    }

    fn note_notice(desk: *Desk, body: *platform.BusReader) !void {
        desk.line_size = 0;
        const name = try body.string();
        const replaces = try body.number(u32);
        const icon = try body.string();
        try desk.note("Notify {s} {d} {s} |", .{ name, replaces, icon });
        const title = try body.string();
        try desk.note(" {s} | {s} |", .{ title, try body.string() });
        var actions = try body.open(.array);
        while (actions.has_more()) {
            const key = try actions.string();
            try desk.note(" {s}={s}", .{ key, try actions.string() });
        }
        try desk.note(" |", .{});
        var hints = try body.open(.array);
        while (hints.has_more()) {
            var pair = try hints.open(.entry);
            const hint = try pair.string();
            var held = try pair.open(.variant);
            if (std.mem.eql(u8, hint, "urgency")) {
                try desk.note(" {s}={d}", .{ hint, try held.number(u8) });
            } else try desk.note(" {s}={s}", .{ hint, try held.string() });
        }
        try desk.note(" | {d}", .{try body.number(i32)});
    }

    // What it says to the app.

    /// Nobody asked with a serial of zero, so it answers one that is over already.
    fn answer(desk: *Desk, serial: u32, signature: []const u8) platform.Bus.Draft {
        return desk.bus.start(.{
            .kind = .reply,
            .reply_to = @max(1, serial),
            .sender = ":1.2",
            .signature = signature,
        });
    }

    fn signal(
        desk: *Desk,
        path: []const u8,
        interface: []const u8,
        member: []const u8,
        signature: []const u8,
    ) platform.Bus.Draft {
        return desk.bus.start(.{
            .kind = .signal,
            .path = path,
            .interface = interface,
            .member = member,
            .sender = ":1.2",
            .signature = signature,
        });
    }

    fn refuse(desk: *Desk, serial: u32) void {
        var draft = desk.bus.start(.{
            .kind = .failure,
            .reply_to = @max(1, serial),
            .sender = ":1.2",
            .failure = "org.freedesktop.DBus.Error.ServiceUnknown",
        });
        _ = draft.send() catch unreachable;
    }

    pub fn answer_scheme(desk: *Desk, scheme: u32) void {
        var draft = desk.answer(desk.scheme_asked, "v");
        draft.values.variant("u");
        draft.values.number(u32, scheme);
        _ = draft.send() catch unreachable;
    }

    pub fn change_setting(desk: *Desk, space: []const u8, key: []const u8, value: u32) void {
        var draft = desk.signal(
            "/org/freedesktop/portal/desktop",
            portal ++ "Settings",
            "SettingChanged",
            "ssv",
        );
        draft.values.string(space);
        draft.values.string(key);
        draft.values.variant("u");
        draft.values.number(u32, value);
        _ = draft.send() catch unreachable;
    }

    pub fn show_dialog(desk: *Desk, handle: []const u8) void {
        var draft = desk.answer(desk.dialog_serial, "o");
        draft.values.path(handle);
        _ = draft.send() catch unreachable;
    }

    pub fn refuse_dialog(desk: *Desk) void {
        desk.refuse(desk.dialog_serial);
    }

    pub fn choose(desk: *Desk, handle: []const u8, response: u32, uris: []const []const u8) void {
        var draft = desk.signal(handle, portal ++ "Request", "Response", "ua{sv}");
        const values = &draft.values;
        values.number(u32, response);
        const results = values.open_array("{sv}");
        values.option("other", .{ .boolean = true });
        if (uris.len > 0) {
            values.structure();
            values.string("uris");
            values.variant("as");
            const list = values.open_array("s");
            for (uris) |uri| values.string(uri);
            values.close_array(list);
        }
        values.close_array(results);
        _ = draft.send() catch unreachable;
    }

    pub fn show_notice(desk: *Desk, id: u32) void {
        var draft = desk.answer(desk.notice_serial, "u");
        draft.values.number(u32, id);
        _ = draft.send() catch unreachable;
    }

    pub fn refuse_notice(desk: *Desk) void {
        desk.refuse(desk.notice_serial);
    }

    /// With a word that raises the window, unless it is empty.
    pub fn press_notice(desk: *Desk, id: u32, key: []const u8, word: []const u8) void {
        if (word.len > 0) desk.tell_notice("ActivationToken", id, word);
        desk.tell_notice("ActionInvoked", id, key);
    }

    fn tell_notice(desk: *Desk, member: []const u8, id: u32, word: []const u8) void {
        var draft = desk.signal("/org/freedesktop/Notifications", notifier, member, "us");
        draft.values.number(u32, id);
        draft.values.string(word);
        _ = draft.send() catch unreachable;
    }

    pub fn close_notice(desk: *Desk, id: u32) void {
        const path = "/org/freedesktop/Notifications";
        var draft = desk.signal(path, notifier, "NotificationClosed", "uu");
        draft.values.number(u32, id);
        draft.values.number(u32, 2);
        _ = draft.send() catch unreachable;
    }
};
