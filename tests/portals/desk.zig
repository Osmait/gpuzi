//! The desktop of the check: a bus with one app, whose messages it reads and answers.

const std = @import("std");
const gpuzi = @import("gpuzi");
const platform = @import("platform");
const Listener = @import("far_end").Listener;

pub const Desk = struct {
    listener: Listener,
    /// Our end of the connection, once the greeting is over.
    bus: platform.Bus,
    scheme_asked: u32 = 0,
    motion_asked: u32 = 0,
    /// The same, in the words of the portals before 1.17.1, which know no others.
    scheme_asked_before: u32 = 0,
    dialog_serial: u32 = 0,
    dialog_count: u32 = 0,
    notice_serial: u32 = 0,
    /// The dialog that the app closed last.
    closed_dialog: [64]u8 = undefined,
    closed_dialog_size: u32 = 0,
    /// The last one that the app took away.
    closed_id: u32 = 0,
    /// Who the next signals come from. Any program may send one straight to the app.
    sender: []const u8 = portal_sender,
    /// What the app answered to the last call that it got.
    answered: struct { serial: u32 = 0, failure: [64]u8 = undefined, failure_size: u8 = 0 } = .{},
    line: [512]u8 = undefined,
    line_size: u32 = 0,

    const app_name = ":1.7";
    pub const portal_sender = ":1.2";
    const portal = "org.freedesktop.portal.";
    const notifier = "org.freedesktop.Notifications";

    pub fn init(gpa: std.mem.Allocator) !Desk {
        const listener: Listener = try .init();
        errdefer listener.deinit();
        return .{ .listener = listener, .bus = try .init(gpa, .{}) };
    }

    pub fn deinit(desk: *Desk, gpa: std.mem.Allocator) void {
        desk.bus.deinit(gpa);
        desk.listener.deinit();
    }

    pub fn address(desk: *const Desk) []const u8 {
        return desk.listener.address();
    }

    /// The app has connected. Takes its greeting and gives it a name.
    pub fn greet(desk: *Desk, app: *platform.Desktop) !void {
        app.bus.flush();
        try desk.listener.accept(&desk.bus);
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

    /// The dialog that the app closed last.
    pub fn closed(desk: *const Desk) []const u8 {
        return desk.closed_dialog[0..desk.closed_dialog_size];
    }

    pub fn listen(desk: *Desk) !void {
        if (desk.bus.state == .closed) return;
        desk.bus.receive();
        while (desk.bus.next()) |message| try desk.hear(&message);
        desk.bus.flush();
    }

    fn hear(desk: *Desk, message: *const platform.BusMessage) !void {
        const head = &message.head;
        if (head.kind == .reply or head.kind == .failure) {
            const answered = &desk.answered;
            answered.serial = head.reply_to;
            answered.failure_size = @intCast(head.failure.len);
            return @memcpy(answered.failure[0..head.failure.len], head.failure);
        }
        if (head.kind != .call or message.is_cut) return error.NotACall;
        var body = message.body;
        if (message.is_call("org.freedesktop.DBus", "Hello")) {
            var draft = desk.answer(head.serial, "s");
            draft.values.string(app_name);
            _ = try draft.send();
        } else if (message.is_call("org.freedesktop.DBus", "AddMatch")) {
            return;
        } else if (message.is_call(portal ++ "Settings", "ReadOne")) {
            if (!std.mem.eql(u8, try body.string(), "org.freedesktop.appearance")) {
                return error.AskedForAnother;
            }
            const key = try body.string();
            if (std.mem.eql(u8, key, "color-scheme")) {
                desk.scheme_asked = head.serial;
            } else if (std.mem.eql(u8, key, "reduced-motion")) {
                desk.motion_asked = head.serial;
            } else return error.AskedForAnother;
        } else if (message.is_call(portal ++ "Settings", "Read")) {
            desk.scheme_asked_before = head.serial;
            try expect_scheme_key(&body);
        } else if (std.mem.eql(u8, head.interface, portal ++ "FileChooser")) {
            desk.dialog_serial = head.serial;
            desk.dialog_count += 1;
            try desk.note_dialog(head.member, &body);
        } else if (message.is_call(portal ++ "OpenURI", "OpenURI")) {
            desk.line_size = 0;
            const parent = try body.string();
            try desk.note("OpenURI |{s}| {s} |", .{ parent, try body.string() });
        } else if (std.mem.eql(u8, head.interface, portal ++ "OpenURI")) {
            desk.line_size = 0;
            const parent = try body.string();
            // Which one it is only its number, and the files come apart from the bytes.
            try std.testing.expectEqualStrings("h", body.next_type().?);
            try desk.note("{s} |{s}| {d} |", .{ head.member, parent, head.files });
        } else if (message.is_call(portal ++ "Request", "Close")) {
            desk.closed_dialog_size = @intCast(head.path.len);
            @memcpy(desk.closed_dialog[0..head.path.len], head.path);
        } else if (message.is_call(notifier, "Notify")) {
            desk.notice_serial = head.serial;
            try desk.note_notice(&body);
        } else if (message.is_call(notifier, "CloseNotification")) {
            desk.closed_id = try body.number(u32);
        } else return error.UnknownCall;
    }

    fn expect_scheme_key(body: *platform.BusReader) !void {
        const is_known = std.mem.eql(u8, try body.string(), "org.freedesktop.appearance") and
            std.mem.eql(u8, try body.string(), "color-scheme");
        if (!is_known) return error.AskedForAnother;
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

    /// Another program calls the app, which offers nothing here. Returns the serial of the call.
    pub fn call(desk: *Desk, interface: []const u8, member: []const u8) u32 {
        var draft = desk.bus.start(.{
            .kind = .call,
            .path = "/",
            .interface = interface,
            .member = member,
            .sender = ":1.5",
        });
        return draft.send() catch unreachable;
    }

    /// Null when nothing came, and empty for an answer without a failure.
    pub fn failure_of(desk: *const Desk, serial: u32) ?[]const u8 {
        const answered = &desk.answered;
        return if (answered.serial == serial) answered.failure[0..answered.failure_size] else null;
    }

    /// Nobody asked with a serial of zero, so it answers one that is over already.
    fn answer(desk: *Desk, serial: u32, signature: []const u8) platform.Bus.Draft {
        return desk.bus.start(.{
            .kind = .reply,
            .reply_to = @max(1, serial),
            .sender = portal_sender,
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
            .sender = desk.sender,
            .signature = signature,
        });
    }

    fn refuse(desk: *Desk, serial: u32) void {
        var draft = desk.bus.start(.{
            .kind = .failure,
            .reply_to = @max(1, serial),
            .sender = portal_sender,
            .failure = "org.freedesktop.DBus.Error.ServiceUnknown",
        });
        _ = draft.send() catch unreachable;
    }

    pub fn answer_scheme(desk: *Desk, scheme: u32) void {
        desk.answer_setting(desk.scheme_asked, scheme);
    }

    pub fn answer_motion(desk: *Desk, value: u32) void {
        desk.answer_setting(desk.motion_asked, value);
    }

    fn answer_setting(desk: *Desk, serial: u32, value: u32) void {
        var draft = desk.answer(serial, "v");
        draft.values.variant("u");
        draft.values.number(u32, value);
        _ = draft.send() catch unreachable;
    }

    pub fn refuse_scheme(desk: *Desk) void {
        desk.refuse(desk.scheme_asked);
    }

    /// `Read` puts the value inside of one more variant.
    pub fn answer_scheme_before(desk: *Desk, scheme: u32) void {
        var draft = desk.answer(desk.scheme_asked_before, "v");
        draft.values.variant("v");
        draft.values.variant("u");
        draft.values.number(u32, scheme);
        _ = draft.send() catch unreachable;
    }

    pub fn refuse_scheme_before(desk: *Desk) void {
        desk.refuse(desk.scheme_asked_before);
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

    /// Who has a name of the bus changes. Empty when nobody has it from now on.
    pub fn change_owner(desk: *Desk, name: []const u8, owner: []const u8) void {
        desk.tell_owner(name, portal_sender, owner);
    }

    /// The bus started a program because of a call that waits for it.
    pub fn start_owner(desk: *Desk, name: []const u8, owner: []const u8) void {
        desk.tell_owner(name, "", owner);
    }

    fn tell_owner(desk: *Desk, name: []const u8, before: []const u8, owner: []const u8) void {
        const bus = "org.freedesktop.DBus";
        const sender = desk.sender;
        defer desk.sender = sender;
        // The bus itself says it, unless a stranger does.
        if (std.mem.eql(u8, sender, portal_sender)) desk.sender = bus;
        var draft = desk.signal("/org/freedesktop/DBus", bus, "NameOwnerChanged", "sss");
        draft.values.string(name);
        draft.values.string(before);
        draft.values.string(owner);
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
