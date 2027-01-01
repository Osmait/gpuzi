//! The desktop of the check: a bus with one app, whose messages it reads and answers.

const std = @import("std");
const gpuzi = @import("gpuzi");
const platform = @import("platform");
const Listener = @import("far_end").Listener;

/// Whether the bus would take it as one. What is none goes as a text, which it does not look at.
fn is_path(name: []const u8) bool {
    if (name.len == 0 or name[0] != '/') return false;
    if (std.mem.find(u8, name, "//") != null) return false;
    return name.len == 1 or name[name.len - 1] != '/';
}

fn kind_of(name: []const u8) []const u8 {
    return if (is_path(name)) "o" else "s";
}

pub const Desk = struct {
    listener: Listener,
    /// Our end of the connection, once the greeting is over.
    bus: platform.Bus,
    scheme_asked: u32 = 0,
    motion_asked: u32 = 0,
    text_scale_asked: u32 = 0,
    buttons_asked: u32 = 0,
    /// Of the bus of the system: who puts the computer to sleep, and the two names of who saves
    /// energy.
    sleeper_asked: u32 = 0,
    profile_asked: [2]u32 = @splat(0),
    /// The last call to who keeps the passwords.
    secret_serial: u32 = 0,
    /// The same, in the words of the portals before 1.17.1, which know no others.
    scheme_asked_before: u32 = 0,
    dialog_serial: u32 = 0,
    dialog_count: u32 = 0,
    capabilities_serial: u32 = 0,
    notice_serial: u32 = 0,
    /// The last call about a screen.
    screen_serial: u32 = 0,
    /// The name that the app gave to its last question about one.
    token: [64]u8 = undefined,
    token_size: u32 = 0,
    /// The dialog that the app closed last.
    closed_dialog: [64]u8 = undefined,
    closed_dialog_size: u32 = 0,
    /// The last one that the app took away.
    closed_id: u32 = 0,
    /// Who the next signals come from. Any program may send one straight to the app.
    sender: []const u8 = portal_sender,
    /// What the app answered to the last call that it got.
    answered: struct { serial: u32 = 0, failure: [64]u8 = undefined, failure_size: u8 = 0 } = .{},
    /// What it says when the app asks for its name. Null for a bus that never answers.
    name_answer: ?u32 = 1,
    /// Whether the first process of the app answers the one that started later.
    first_answers: bool = true,
    /// The first process ends before it hears the other one, and then its name is free.
    first_ends: bool = false,
    /// It answers what is opened and what is shown as soon as it hears of it.
    answers_at_once: bool = false,
    /// The links and the files that the app gave it to open.
    opened_count: u32 = 0,
    line: [512]u8 = undefined,
    line_size: u32 = 0,

    const app_name = ":1.7";
    pub const portal_sender = ":1.2";
    /// How the notices are called that are answered at once.
    pub const notice_at_once = 77;
    const portal = "org.freedesktop.portal.";
    const notifier = "org.freedesktop.Notifications";
    const appearance = "org.freedesktop.appearance";
    const secret_item = "/org/freedesktop/secrets/item/";
    const sleeper = "org.freedesktop.login1.Manager";
    pub const profiles = [_][]const u8{
        "org.freedesktop.UPower.PowerProfiles",
        "net.hadess.PowerProfiles",
    };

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
        try desk.greet_bus(&app.bus);
    }

    pub fn greet_bus(desk: *Desk, app: *platform.Bus) !void {
        app.flush();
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
        } else if (message.is_call("org.freedesktop.DBus", "RequestName")) {
            try desk.note_name(head.serial, &body);
        } else if (std.mem.eql(u8, head.interface, "org.freedesktop.Application")) {
            try desk.note_application(head, &body);
        } else if (message.is_call(portal ++ "Settings", "ReadOne")) {
            try desk.note_setting(head.serial, &body);
        } else if (message.is_call("org.freedesktop.DBus.Properties", "Get") and
            !std.mem.startsWith(u8, head.path, secret_item))
        {
            try desk.note_property(head.serial, &body);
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
            try desk.note_opened(head.serial);
        } else if (std.mem.eql(u8, head.interface, portal ++ "OpenURI")) {
            desk.line_size = 0;
            const parent = try body.string();
            // Which one it is only its number, and the files come apart from the bytes.
            try std.testing.expectEqualStrings("h", body.next_type().?);
            try desk.note("{s} |{s}| {d} |", .{ head.member, parent, head.files });
            try desk.note_opened(head.serial);
        } else if (std.mem.eql(u8, head.interface, portal ++ "ScreenCast")) {
            desk.screen_serial = head.serial;
            try desk.note_screen(head.member, &body);
        } else if (message.is_call(portal ++ "Session", "Close")) {
            desk.line_size = 0;
            try desk.note("Close {s}", .{head.path});
        } else if (message.is_call(portal ++ "Request", "Close")) {
            desk.closed_dialog_size = @intCast(head.path.len);
            @memcpy(desk.closed_dialog[0..head.path.len], head.path);
        } else if (std.mem.startsWith(u8, head.interface, "org.freedesktop.Secret.") or
            (message.is_call("org.freedesktop.DBus.Properties", "Get") and
                std.mem.startsWith(u8, head.path, secret_item)))
        {
            desk.secret_serial = head.serial;
            try desk.note_secret(head.member, head.path, &body);
        } else if (std.mem.eql(u8, head.interface, notifier)) {
            try desk.hear_notifier(message);
        } else return error.UnknownCall;
    }

    fn hear_notifier(desk: *Desk, message: *const platform.BusMessage) !void {
        const head = &message.head;
        try std.testing.expectEqualStrings("/org/freedesktop/Notifications", head.path);
        try std.testing.expectEqualStrings(notifier, head.destination);
        var body = message.body;
        if (message.is_call(notifier, "GetCapabilities")) {
            try std.testing.expectEqualStrings("", head.signature);
            desk.capabilities_serial = head.serial;
        } else if (message.is_call(notifier, "Notify")) {
            try std.testing.expectEqualStrings("susssasa{sv}i", head.signature);
            desk.notice_serial = head.serial;
            try desk.note_notice(&body);
            if (desk.answers_at_once) desk.show_notice(notice_at_once);
        } else if (message.is_call(notifier, "CloseNotification")) {
            desk.closed_id = try body.number(u32);
        } else return error.UnknownCall;
    }

    fn note_opened(desk: *Desk, serial: u32) !void {
        desk.opened_count += 1;
        if (!desk.answers_at_once) return;
        var draft = desk.answer(serial, "o");
        draft.values.path("/request/opened");
        _ = try draft.send();
    }

    /// Remembers who asked for it, to answer later.
    fn note_setting(desk: *Desk, serial: u32, body: *platform.BusReader) !void {
        const space = try body.string();
        const key = try body.string();
        for ([_]struct { []const u8, []const u8, *u32 }{
            .{ appearance, "color-scheme", &desk.scheme_asked },
            .{ appearance, "reduced-motion", &desk.motion_asked },
            .{ "org.gnome.desktop.interface", "text-scaling-factor", &desk.text_scale_asked },
            .{ "org.gnome.desktop.wm.preferences", "button-layout", &desk.buttons_asked },
        }) |known| {
            if (!std.mem.eql(u8, space, known[0]) or !std.mem.eql(u8, key, known[1])) continue;
            known[2].* = serial;
            return;
        }
        return error.AskedForAnother;
    }

    fn note_property(desk: *Desk, serial: u32, body: *platform.BusReader) !void {
        const interface = try body.string();
        const name = try body.string();
        for ([_]struct { []const u8, []const u8, *u32 }{
            .{ sleeper, "PreparingForSleep", &desk.sleeper_asked },
            .{ profiles[0], "ActiveProfile", &desk.profile_asked[0] },
            .{ profiles[1], "ActiveProfile", &desk.profile_asked[1] },
            .{ portal ++ "ScreenCast", "AvailableSourceTypes", &desk.screen_serial },
        }) |known| {
            if (!std.mem.eql(u8, interface, known[0])) continue;
            if (!std.mem.eql(u8, name, known[1])) continue;
            known[2].* = serial;
            return;
        }
        return error.AskedForAnother;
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

    /// The call, its session, its window, and the options that are numbers.
    fn note_screen(desk: *Desk, member: []const u8, body: *platform.BusReader) !void {
        desk.line_size = 0;
        try desk.note("{s}", .{member});
        while (!std.mem.eql(u8, body.next_type().?, "a{sv}")) {
            try desk.note(" {s}", .{try body.string()});
        }
        var options = try body.open(.array);
        var is_named = std.mem.eql(u8, member, "OpenPipeWireRemote");
        while (options.has_more()) {
            var pair = try options.open(.entry);
            const name = try pair.string();
            var held = try pair.open(.variant);
            if (std.mem.endsWith(u8, name, "handle_token")) {
                // A portal may refuse the same name twice.
                const token = try held.string();
                if (std.mem.eql(u8, name, "session_handle_token")) continue;
                const last = desk.token[0..desk.token_size];
                if (std.mem.eql(u8, token, last)) return error.SameName;
                desk.token_size = @intCast(token.len);
                @memcpy(desk.token[0..token.len], token);
                is_named = true;
                continue;
            }
            try desk.note(" {s}={d}", .{ name, try held.number(u32) });
        }
        if (!is_named) return error.WithoutName;
    }

    /// The call, the last part of its path, and what it says.
    fn note_secret(
        desk: *Desk,
        member: []const u8,
        path: []const u8,
        body: *platform.BusReader,
    ) !void {
        desk.line_size = 0;
        const start = std.mem.findScalarLast(u8, path, '/').? + 1;
        try desk.note("{s} {s}", .{ member, path[start..] });
        if (std.mem.eql(u8, member, "SearchItems")) return desk.note_pairs(body);
        if (std.mem.eql(u8, member, "CreateCollection")) {
            try body.skip();
            return desk.note(" {s}", .{try body.string()});
        }
        if (!std.mem.eql(u8, member, "CreateItem")) return;
        var fields = try body.open(.array);
        while (fields.has_more()) {
            var pair = try fields.open(.entry);
            const name = try pair.string();
            var held = try pair.open(.variant);
            if (std.mem.endsWith(u8, name, ".Attributes")) try desk.note_pairs(&held);
        }
        var secret = try body.open(.structure);
        try desk.note(" | {s} ", .{try secret.string()});
        try secret.skip();
        var bytes = try secret.open(.array);
        while (bytes.has_more()) try desk.note("{c}", .{try bytes.number(u8)});
        if (!try body.boolean()) return error.KeepsTheOther;
    }

    fn note_pairs(desk: *Desk, body: *platform.BusReader) !void {
        var pairs = try body.open(.array);
        while (pairs.has_more()) {
            var pair = try pairs.open(.entry);
            const key = try pair.string();
            try desk.note(" {s}={s}", .{ key, try pair.string() });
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
            } else if (std.mem.eql(u8, hint, "suppress-sound")) {
                try desk.note(" {s}={}", .{ hint, try held.boolean() });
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
        return @backingInt(draft.send() catch unreachable);
    }

    fn note_name(desk: *Desk, serial: u32, body: *platform.BusReader) !void {
        desk.line_size = 0;
        try desk.note("RequestName {s}", .{try body.string()});
        const said = desk.name_answer orelse return;
        var draft = desk.answer(serial, "u");
        draft.values.number(u32, said);
        _ = try draft.send();
    }

    /// What one process of the app gives to another.
    fn note_application(
        desk: *Desk,
        head: *const platform.BusHead,
        body: *platform.BusReader,
    ) !void {
        desk.line_size = 0;
        try desk.note("{s} {s} {s} |", .{ head.destination, head.path, head.member });
        if (std.mem.eql(u8, head.member, "Open")) {
            var links = try body.open(.array);
            while (links.has_more()) try desk.note("{s}|", .{try links.string()});
        }
        var said = try body.open(.array);
        while (said.has_more()) {
            var pair = try said.open(.entry);
            const key = try pair.string();
            var held = try pair.open(.variant);
            try desk.note(" {s}={s}", .{ key, try held.string() });
        }
        if (desk.first_ends) {
            desk.name_answer = 1;
            return desk.refuse_with(head.serial, "org.freedesktop.DBus.Error.NoReply");
        }
        if (!desk.first_answers) return;
        var draft = desk.answer(head.serial, "");
        _ = try draft.send();
    }

    pub const no_word = "none";

    /// Another process of the app started. Without links it only wants to be seen.
    pub fn start_again(
        desk: *Desk,
        path: []const u8,
        links: []const []const u8,
        token: []const u8,
    ) u32 {
        var draft = desk.bus.start(.{
            .kind = .call,
            .path = path,
            .interface = "org.freedesktop.Application",
            .member = if (links.len > 0) "Open" else "Activate",
            .sender = ":1.9",
            .signature = if (links.len > 0) "asa{sv}" else "a{sv}",
        });
        if (links.len > 0) {
            const list = draft.values.open_array("s");
            for (links) |link| draft.values.string(link);
            draft.values.close_array(list);
        }
        const said = draft.values.open_array("{sv}");
        // A terminal or a script gives no word at all.
        const has_word = !std.mem.eql(u8, token, no_word);
        const new = if (has_word) token else "";
        if (has_word) draft.values.option("desktop-startup-id", .{ .string = "old" });
        if (new.len > 0) draft.values.option("activation-token", .{ .string = new });
        draft.values.close_array(said);
        return @backingInt(draft.send() catch unreachable);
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
        desk.refuse_with(serial, "org.freedesktop.DBus.Error.ServiceUnknown");
    }

    fn refuse_with(desk: *Desk, serial: u32, failure: []const u8) void {
        var draft = desk.bus.start(.{
            .kind = .failure,
            .reply_to = @max(1, serial),
            .sender = portal_sender,
            .failure = failure,
        });
        _ = draft.send() catch unreachable;
    }

    pub fn say_kinds(desk: *Desk, kinds: u32) void {
        desk.answer_setting(desk.screen_serial, kinds);
    }

    pub fn refuse_screen(desk: *Desk) void {
        desk.refuse(desk.screen_serial);
    }

    /// How it calls what was asked last.
    pub fn name_question(desk: *Desk, handle: []const u8) void {
        var draft = desk.answer(desk.screen_serial, kind_of(handle));
        draft.values.string(handle);
        _ = draft.send() catch unreachable;
    }

    pub const Told = union(enum) { nothing, session: []const u8, node: u32 };

    pub fn answer_question(desk: *Desk, handle: []const u8, code: u32, told: Told) void {
        var draft = desk.signal(handle, portal ++ "Request", "Response", "ua{sv}");
        const values = &draft.values;
        values.number(u32, code);
        const results = values.open_array("{sv}");
        switch (told) {
            .nothing => {},
            .session => |session| values.option("session_handle", .{ .string = session }),
            .node => |node| {
                values.structure();
                values.string("streams");
                values.variant("a(ua{sv})");
                const streams = values.open_array("(ua{sv})");
                values.structure();
                values.number(u32, node);
                values.close_array(values.open_array("{sv}"));
                values.close_array(streams);
            },
        }
        values.close_array(results);
        _ = draft.send() catch unreachable;
    }

    /// `file` is of the bus from here on.
    pub fn give_pipewire(desk: *Desk, file: std.c.fd_t) void {
        var draft = desk.bus.start(.{
            .kind = .reply,
            .reply_to = desk.screen_serial,
            .sender = portal_sender,
            .signature = "h",
            .files = 1,
        });
        draft.file = file;
        draft.values.file();
        _ = draft.send() catch unreachable;
    }

    pub fn end_session(desk: *Desk, session: []const u8) void {
        var draft = desk.signal(session, portal ++ "Session", "Closed", "a{sv}");
        draft.values.close_array(draft.values.open_array("{sv}"));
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

    pub fn answer_text_scale(desk: *Desk, scale: f64) void {
        var draft = desk.answer(desk.text_scale_asked, "v");
        draft.values.variant("d");
        draft.values.number(f64, scale);
        _ = draft.send() catch unreachable;
    }

    pub fn answer_buttons(desk: *Desk, layout: []const u8) void {
        var draft = desk.answer(desk.buttons_asked, "v");
        draft.values.variant("s");
        draft.values.string(layout);
        _ = draft.send() catch unreachable;
    }

    pub fn answer_sleeper(desk: *Desk) void {
        var draft = desk.answer(desk.sleeper_asked, "v");
        draft.values.variant("b");
        draft.values.boolean(false);
        _ = draft.send() catch unreachable;
    }

    pub fn answer_profile(desk: *Desk, which: u8, profile: []const u8) void {
        var draft = desk.answer(desk.profile_asked[which], "v");
        draft.values.variant("s");
        draft.values.string(profile);
        _ = draft.send() catch unreachable;
    }

    pub fn refuse_profile(desk: *Desk, which: u8) void {
        desk.refuse(desk.profile_asked[which]);
    }

    pub fn sleep(desk: *Desk, falls: bool) void {
        var draft = desk.signal("/org/freedesktop/login1", sleeper, "PrepareForSleep", "b");
        draft.values.boolean(falls);
        _ = draft.send() catch unreachable;
    }

    pub fn change_profile(desk: *Desk, which: u8, profile: []const u8) void {
        const interface = "org.freedesktop.DBus.Properties";
        var draft = desk.signal("/p", interface, "PropertiesChanged", "sa{sv}as");
        draft.values.string(profiles[which]);
        const changed = draft.values.open_array("{sv}");
        draft.values.option("Other", .{ .boolean = true });
        draft.values.option("ActiveProfile", .{ .string = profile });
        draft.values.close_array(changed);
        draft.values.close_array(draft.values.open_array("s"));
        _ = draft.send() catch unreachable;
    }

    pub fn change_text(desk: *Desk, space: []const u8, key: []const u8, value: []const u8) void {
        const member = "SettingChanged";
        var draft = desk.signal("/a", portal ++ "Settings", member, "ssv");
        draft.values.string(space);
        draft.values.string(key);
        draft.values.variant("s");
        draft.values.string(value);
        _ = draft.send() catch unreachable;
    }

    pub fn change_number(desk: *Desk, space: []const u8, key: []const u8, value: f64) void {
        var draft = desk.signal("/a", portal ++ "Settings", "SettingChanged", "ssv");
        draft.values.string(space);
        draft.values.string(key);
        draft.values.variant("d");
        draft.values.number(f64, value);
        _ = draft.send() catch unreachable;
    }

    pub fn open_session(desk: *Desk) void {
        var draft = desk.answer(desk.secret_serial, "vo");
        draft.values.variant("s");
        draft.values.string("");
        draft.values.path("/org/freedesktop/secrets/session/1");
        _ = draft.send() catch unreachable;
    }

    /// The items of a place, by the last part of their paths. Empty for none.
    pub fn find_items(desk: *Desk, open: []const u8, locked: []const u8) void {
        var draft = desk.answer(desk.secret_serial, "aoao");
        for ([_][]const u8{ open, locked }) |name| {
            const list = draft.values.open_array("o");
            if (name.len > 0) write_item(&draft, name);
            draft.values.close_array(list);
        }
        _ = draft.send() catch unreachable;
    }

    fn write_item(draft: *platform.Bus.Draft, name: []const u8) void {
        var room: [64]u8 = undefined;
        const path = std.fmt.bufPrint(&room, secret_item ++ "{s}", .{name}) catch unreachable;
        draft.values.path(path);
    }

    /// Nothing is locked any more, or the person is asked in `prompt`.
    pub fn unlock(desk: *Desk, prompt: []const u8) void {
        const is_named = is_path(prompt) or prompt.len == 0;
        var draft = desk.answer(desk.secret_serial, if (is_named) "aoo" else "aos");
        draft.values.close_array(draft.values.open_array("o"));
        draft.values.string(if (prompt.len == 0) "/" else prompt);
        _ = draft.send() catch unreachable;
    }

    /// The answer of a call that says nothing.
    pub fn agree(desk: *Desk) void {
        var draft = desk.answer(desk.secret_serial, "");
        _ = draft.send() catch unreachable;
    }

    /// Nobody has to be asked before an item goes.
    pub fn agree_to_delete(desk: *Desk) void {
        var draft = desk.answer(desk.secret_serial, "o");
        draft.values.path("/");
        _ = draft.send() catch unreachable;
    }

    pub fn end_prompt(desk: *Desk, prompt: []const u8, is_dismissed: bool) void {
        const member = "Completed";
        var draft = desk.signal(prompt, "org.freedesktop.Secret.Prompt", member, "bv");
        draft.values.boolean(is_dismissed);
        draft.values.variant("s");
        draft.values.string("");
        _ = draft.send() catch unreachable;
    }

    pub fn tell_account(desk: *Desk, account: []const u8) void {
        var draft = desk.answer(desk.secret_serial, "v");
        draft.values.variant("a{ss}");
        const pairs = draft.values.open_array("{ss}");
        for ([_][2][]const u8{ .{ "other", "x" }, .{ "username", account } }) |pair| {
            draft.values.structure();
            draft.values.string(pair[0]);
            draft.values.string(pair[1]);
        }
        draft.values.close_array(pairs);
        _ = draft.send() catch unreachable;
    }

    pub fn tell_secret(desk: *Desk, secret: []const u8) void {
        var draft = desk.answer(desk.secret_serial, "(oayays)");
        draft.values.structure();
        draft.values.path("/org/freedesktop/secrets/session/1");
        draft.values.close_array(draft.values.open_array("y"));
        const bytes = draft.values.open_array("y");
        for (secret) |byte| draft.values.number(u8, byte);
        draft.values.close_array(bytes);
        draft.values.string("text/plain");
        _ = draft.send() catch unreachable;
    }

    pub fn tell_kept(desk: *Desk, name: []const u8) void {
        var draft = desk.answer(desk.secret_serial, "oo");
        write_item(&draft, name);
        draft.values.path("/");
        _ = draft.send() catch unreachable;
    }

    pub fn refuse_secret(desk: *Desk) void {
        desk.refuse(desk.secret_serial);
    }

    /// The keyring of somebody who never kept anything has no collection for what is new.
    pub fn miss_collection(desk: *Desk, failure: []const u8) void {
        desk.refuse_with(desk.secret_serial, failure);
    }

    /// There is a collection now, or the person has to choose a password for it in `prompt`.
    pub fn tell_collection(desk: *Desk, prompt: []const u8) void {
        const is_named = is_path(prompt) or prompt.len == 0;
        var draft = desk.answer(desk.secret_serial, if (is_named) "oo" else "os");
        const is_asked = prompt.len > 0;
        draft.values.path(if (is_asked) "/" else "/org/freedesktop/secrets/collection/new");
        draft.values.string(if (is_asked) prompt else "/");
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
        var draft = desk.answer(desk.dialog_serial, kind_of(handle));
        draft.values.string(handle);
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

    pub fn capabilities(desk: *Desk, names: []const []const u8) !void {
        try std.testing.expect(desk.capabilities_serial != 0);
        var draft = desk.answer(desk.capabilities_serial, "as");
        const list = draft.values.open_array("s");
        for (names) |name| draft.values.string(name);
        draft.values.close_array(list);
        _ = try draft.send();
        desk.capabilities_serial = 0;
    }

    pub fn refuse_capabilities(desk: *Desk, failure: []const u8) void {
        desk.refuse_with(desk.capabilities_serial, failure);
        desk.capabilities_serial = 0;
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
