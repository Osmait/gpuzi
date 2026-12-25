//! A screen reader of our own, with the two buses that one needs: the session, where it says that
//! somebody reads, and the one of the readers, where the app answers (ADR 0054).

const std = @import("std");
const platform = @import("platform");
const Listener = @import("far_end").Listener;

/// What the app told without being asked. The texts are kept in the reader.
pub const News = struct {
    path: []const u8,
    member: []const u8,
    detail: []const u8,
    first: i32,
    second: i32,
    /// When it is about a text.
    text: []const u8,
};

pub const Reader = struct {
    arena: std.heap.ArenaAllocator,
    session_listener: Listener,
    readers_listener: Listener,
    session: platform.Bus,
    readers: platform.Bus,
    /// Null for a desktop where nobody knows.
    is_enabled: ?bool = true,
    /// What the registry answers to an app that says that it is there.
    welcome: enum { right, no_path, no_text } = .right,
    /// How many times the app said that it is there.
    embed_count: u32 = 0,
    /// How many messages came over the session, the greeting included.
    session_count: u32 = 0,
    /// Of the last call to the app over the session that it answered.
    session_answered: u32 = 0,
    news: std.ArrayList(News) = .empty,
    reply_serial: u32 = 0,
    /// Answers to anything, also those that nobody waits for.
    answer_count: u32 = 0,

    pub const app_name = ":1.42";
    const own_name = ":1.9";
    const properties = "org.freedesktop.DBus.Properties";

    pub fn init(reader: *Reader, gpa: std.mem.Allocator) !void {
        const session_listener: Listener = try .init();
        errdefer session_listener.deinit();
        const readers_listener: Listener = try .init();
        errdefer readers_listener.deinit();
        var session: platform.Bus = try .init(gpa, .{});
        errdefer session.deinit(gpa);
        reader.* = .{
            .arena = .init(gpa),
            .session_listener = session_listener,
            .readers_listener = readers_listener,
            .session = session,
            .readers = try .init(gpa, .{ .in_size = 256 << 10, .out_size = 256 << 10 }),
        };
    }

    pub fn deinit(reader: *Reader, gpa: std.mem.Allocator) void {
        reader.session.deinit(gpa);
        reader.readers.deinit(gpa);
        reader.session_listener.deinit();
        reader.readers_listener.deinit();
        reader.arena.deinit();
    }

    /// Does what both buses would do with what the app said since the last time.
    pub fn serve(reader: *Reader) !void {
        try reader.serve_session();
        if (reader.readers.state == .closed) {
            reader.readers_listener.accept(&reader.readers) catch |failure| switch (failure) {
                error.NobodyConnected => return,
                else => return failure,
            };
        }
        reader.readers.receive();
        while (reader.readers.next()) |message| try reader.hear(&message);
        reader.readers.flush();
    }

    fn serve_session(reader: *Reader) !void {
        const bus = &reader.session;
        if (bus.state == .closed) try reader.session_listener.accept(bus);
        bus.receive();
        while (bus.next()) |message| {
            const head = &message.head;
            if (head.kind == .reply or head.kind == .failure) {
                reader.session_answered = head.reply_to;
                continue;
            }
            reader.session_count += 1;
            if (message.is_call("org.freedesktop.DBus", "Hello")) {
                var draft = bus.reply(head, "s");
                draft.values.string(":1.7");
                _ = try draft.send();
            } else if (message.is_call("org.freedesktop.DBus", "AddMatch")) {
                continue;
            } else if (message.is_call(properties, "Get")) {
                const is_enabled = reader.is_enabled orelse {
                    bus.refuse(head, "org.freedesktop.DBus.Error.ServiceUnknown");
                    continue;
                };
                var draft = bus.reply(head, "v");
                draft.values.variant("b");
                draft.values.boolean(is_enabled);
                _ = try draft.send();
            } else if (message.is_call("org.a11y.Bus", "GetAddress")) {
                var draft = bus.reply(head, "s");
                draft.values.string(reader.readers_listener.address());
                _ = try draft.send();
            } else return error.UnknownCall;
        }
        bus.flush();
    }

    /// Another program asks the app over the session whether it is there. Returns the serial.
    pub fn ping_session(reader: *Reader) !u32 {
        var draft = reader.session.start(.{
            .kind = .call,
            .path = "/",
            .interface = "org.freedesktop.DBus.Peer",
            .member = "Ping",
            .sender = ":1.5",
        });
        const serial = try draft.send();
        reader.session.flush();
        return @backingInt(serial);
    }

    /// Somebody starts a reader, or ends the last one.
    pub fn enable(reader: *Reader, is_enabled: bool) !void {
        reader.is_enabled = is_enabled;
        var draft = reader.session.start(.{
            .kind = .signal,
            .path = "/org/a11y/bus",
            .interface = properties,
            .member = "PropertiesChanged",
            .sender = ":1.2",
            .signature = "sa{sv}as",
        });
        const values = &draft.values;
        values.string("org.a11y.Status");
        const changed = values.open_array("{sv}");
        for ([_][]const u8{ "ScreenReaderEnabled", "IsEnabled" }) |name| {
            values.structure();
            values.string(name);
            values.variant("b");
            values.boolean(is_enabled);
        }
        values.close_array(changed);
        values.close_array(values.open_array("s"));
        _ = try draft.send();
        reader.session.flush();
    }

    fn hear(reader: *Reader, message: *const platform.BusMessage) !void {
        const head = &message.head;
        switch (head.kind) {
            .call => if (message.is_call("org.freedesktop.DBus", "Hello")) {
                var draft = reader.readers.reply(head, "s");
                draft.values.string(app_name);
                _ = try draft.send();
            } else if (message.is_call("org.a11y.atspi.Socket", "Embed")) {
                var body = message.body;
                var app = try body.open(.structure);
                if (!std.mem.eql(u8, try app.string(), app_name)) return error.WrongName;
                reader.embed_count += 1;
                const signature = switch (reader.welcome) {
                    .right => "(so)",
                    .no_path => "(ss)",
                    .no_text => "u",
                };
                var draft = reader.readers.reply(head, signature);
                switch (reader.welcome) {
                    .right => {
                        draft.values.structure();
                        draft.values.string(":1.0");
                        draft.values.path("/org/a11y/atspi/accessible/root");
                    },
                    .no_path => {
                        draft.values.structure();
                        draft.values.string("x");
                        draft.values.string("not a path");
                    },
                    .no_text => draft.values.number(u32, 7),
                }
                _ = try draft.send();
            } else return error.UnknownCall,
            .signal => try reader.hear_news(message),
            .reply, .failure => reader.answer_count += 1,
        }
    }

    fn hear_news(reader: *Reader, message: *const platform.BusMessage) !void {
        const head = &message.head;
        if (!std.mem.eql(u8, head.signature, "siiva{sv}")) return error.WrongSignature;
        if (!std.mem.startsWith(u8, head.interface, "org.a11y.atspi.Event.")) {
            return error.WrongInterface;
        }
        const arena = reader.arena.allocator();
        var body = message.body;
        const detail = try arena.dupe(u8, try body.string());
        const first = try body.number(i32);
        const second = try body.number(i32);
        var held = try body.open(.variant);
        const is_text = std.mem.eql(u8, held.next_type() orelse "", "s");
        try reader.news.append(arena, .{
            .path = try arena.dupe(u8, head.path),
            .member = try arena.dupe(u8, head.member),
            .detail = detail,
            .first = first,
            .second = second,
            .text = if (is_text) try arena.dupe(u8, try held.string()) else "",
        });
    }

    pub fn forget_news(reader: *Reader) void {
        reader.news.clearRetainingCapacity();
    }

    /// The start of a question to the app. `send` puts it on its way.
    pub fn ask(
        reader: *Reader,
        path: []const u8,
        interface: []const u8,
        member: []const u8,
        signature: []const u8,
    ) platform.Bus.Draft {
        return reader.readers.start(.{
            .kind = .call,
            .path = path,
            .interface = interface,
            .member = member,
            .sender = own_name,
            .signature = signature,
        });
    }

    pub fn send(reader: *Reader, draft: *platform.Bus.Draft) !void {
        reader.reply_serial = @backingInt(try draft.send());
        reader.readers.flush();
    }

    /// The answer to the last question, valid until the next one. What else came is heard.
    pub fn answer(reader: *Reader) !platform.BusMessage {
        reader.readers.receive();
        while (reader.readers.next()) |message| {
            if (message.head.reply_to == reader.reply_serial) {
                reader.answer_count += 1;
                return message;
            }
            try reader.hear(&message);
        }
        return error.NoAnswer;
    }
};
