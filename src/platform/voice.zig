//! The connection to whoever reads the screen aloud (ADR 0054). Until somebody does, there is only
//! one question to the desktop, and nothing else is connected.
//!
//! Readers have a bus of their own, AT-SPI. Here is how the app gets there and leaves. What it
//! answers is in `runtime`, which knows the windows.

const std = @import("std");
const stdx = @import("stdx");
const Bus = @import("bus/bus.zig").Bus;
const Message = @import("bus/envelope.zig").Message;
const Reader = @import("bus/reader.zig").Reader;
const is_path = @import("bus/reader.zig").is_path;
const PollList = @import("poll_list.zig").PollList;
const readers_address = @import("bus/address.zig").readers_address;
const session_address = @import("bus/address.zig").session_address;
const system = @import("system.zig");
const assert = stdx.assert;

pub const Voice = struct {
    /// Where the desktop says whether somebody reads.
    session: Bus,
    /// The one of the readers.
    bus: Bus,
    /// Null for the bus of the session. A test has its own.
    address: ?[]const u8,
    /// Said from outside, where the one of the readers is no secret: in a sandbox, or on a desktop
    /// that is only for a program. Null to ask for it.
    readers: ?[]const u8,
    /// Of the app, for people. Empty for the title of its window.
    name: []const u8,
    is_started: bool = false,
    state_asked: u32 = 0,
    address_asked: u32 = 0,
    embed_asked: u32 = 0,
    /// Something may have arrived since `next` gave the last one, or there is room again.
    has_calls: bool = false,
    /// What the app is a part of: the desktop, as the readers see it.
    parent_name: [name_max]u8 = undefined,
    parent_name_size: u8 = 0,
    parent_path: [name_max]u8 = undefined,
    parent_path_size: u8 = 0,

    pub const root_path = "/org/a11y/atspi/accessible/root";
    const status = "org.a11y.Status";
    const starter = "org.a11y.Bus";
    const starter_path = "/org/a11y/bus";
    const registry = "org.a11y.atspi.Registry";
    const properties = "org.freedesktop.DBus.Properties";
    const name_max = 255;
    /// Of an answer, in bytes. It may be all that is written in a field, or a name for each of nine
    /// hundred things (ADR 0054).
    pub const answer_size_max = 64 << 10;

    pub const Options = struct {
        address: ?[]const u8 = null,
        readers: ?[]const u8 = null,
        name: []const u8 = "",
    };

    pub fn init(allocator: std.mem.Allocator, options: Options) error{OutOfMemory}!Voice {
        var session: Bus = try .init(allocator, .{ .in_size = 4 << 10, .out_size = 4 << 10 });
        errdefer session.deinit(allocator);
        return .{
            .session = session,
            // Questions are short.
            .bus = try .init(allocator, .{ .in_size = 16 << 10, .out_size = answer_size_max }),
            .address = options.address,
            .readers = options.readers,
            .name = options.name,
        };
    }

    pub fn deinit(voice: *Voice, allocator: std.mem.Allocator) void {
        voice.session.deinit(allocator);
        voice.bus.deinit(allocator);
        voice.* = undefined;
    }

    /// For an app whose windows somebody can see. Doing it again changes nothing.
    pub fn start(voice: *Voice) void {
        if (voice.is_started) return;
        voice.is_started = true;
        var room: [256]u8 = undefined;
        if (voice.address == null) voice.readers = readers_address();
        const address = voice.address orelse session_address(&room) orelse return;
        if (!voice.session.connect(address)) return;
        voice.session.listen("type='signal',sender='" ++ starter ++ "',path='" ++ starter_path ++
            "',interface='" ++ properties ++ "',member='PropertiesChanged',arg0='" ++ status ++
            "'") catch unreachable;
        voice.state_asked = voice.ask_state() catch unreachable;
    }

    fn ask_state(voice: *Voice) error{NotSent}!u32 {
        var draft = voice.session.start(.{
            .kind = .call,
            .destination = starter,
            .path = starter_path,
            .interface = properties,
            .member = "Get",
            .signature = "ss",
        });
        draft.values.string(status);
        draft.values.string("IsEnabled");
        return draft.send();
    }

    /// Somebody reads, and knows that the app is there.
    pub fn is_heard(voice: *const Voice) bool {
        return voice.bus.state == .open and voice.parent_path_size > 0;
    }

    pub const Parent = struct { name: []const u8, path: []const u8 };

    pub fn parent(voice: *const Voice) Parent {
        assert(voice.is_heard());
        return .{
            .name = voice.parent_name[0..voice.parent_name_size],
            .path = voice.parent_path[0..voice.parent_path_size],
        };
    }

    /// The next question, or null when there is none now. It is valid until the next wait. An
    /// answer needs room, so while the reader does not take what was said, nothing else is heard.
    pub fn next(voice: *Voice) ?Message {
        if (voice.bus.is_crowded()) {
            voice.bus.flush();
            if (voice.bus.is_crowded()) {
                voice.has_calls = false;
                return null;
            }
        }
        while (voice.bus.next()) |message| {
            if (message.head.kind == .call) return message;
            voice.hear(&message) catch continue;
        }
        voice.has_calls = false;
        if (voice.bus.state == .closed) voice.hang_up();
        return null;
    }

    /// What the bus of the readers says of the app itself.
    fn hear(voice: *Voice, message: *const Message) !void {
        const head = &message.head;
        if (head.reply_to == 0 or head.reply_to != voice.embed_asked) return;
        voice.embed_asked = 0;
        if (head.kind != .reply) return voice.hang_up();
        // Asking again would bring the same answer.
        voice.take_parent(message.body) catch voice.hang_up();
    }

    /// Whoever answers may be any program of the session, so nothing is kept before it is checked.
    fn take_parent(voice: *Voice, answer: Reader) !void {
        var body = answer;
        var pair = try body.open(.structure);
        const name = try pair.string();
        const path = try pair.string();
        if (name.len > name_max or path.len > name_max) return error.TooLong;
        if (!is_path(path)) return error.NotAPath;
        voice.parent_name_size = @intCast(name.len);
        @memcpy(voice.parent_name[0..name.len], name);
        voice.parent_path_size = @intCast(path.len);
        @memcpy(voice.parent_path[0..path.len], path);
    }

    fn hang_up(voice: *Voice) void {
        voice.bus.close();
        voice.embed_asked = 0;
        voice.parent_path_size = 0;
        voice.has_calls = false;
    }

    fn hear_session(voice: *Voice, message: *const Message) !void {
        const head = &message.head;
        var body = message.body;
        if (head.kind == .call) return voice.session.decline(message);
        if (message.is_signal(properties, "PropertiesChanged")) {
            if (!std.mem.eql(u8, try body.string(), status)) return;
            var changed = try body.open(.array);
            while (changed.has_more()) {
                var entry = try changed.open(.entry);
                if (std.mem.eql(u8, try entry.string(), "IsEnabled")) {
                    var held = try entry.open(.variant);
                    try voice.turn(try held.boolean());
                } else try entry.skip();
            }
            return;
        }
        if (head.reply_to == 0) return;
        if (head.kind == .failure) {
            // It may work the next time that a reader starts.
            if (head.reply_to == voice.address_asked) voice.address_asked = 0;
            // Nobody knows whether somebody reads. A place to be read in says that it may be.
            if (head.reply_to == voice.state_asked and voice.readers != null) try voice.turn(true);
            return;
        }
        if (head.reply_to == voice.state_asked) {
            voice.state_asked = 0;
            var held = try body.open(.variant);
            try voice.turn(try held.boolean());
        } else if (head.reply_to == voice.address_asked) {
            voice.address_asked = 0;
            const address = try body.string();
            if (voice.bus.state == .closed) _ = voice.bus.connect(address);
        }
    }

    fn turn(voice: *Voice, is_on: bool) error{NotSent}!void {
        if (!is_on) {
            // The answer to a question that is on its way is not wanted any more.
            voice.address_asked = 0;
            return voice.hang_up();
        }
        if (voice.bus.state != .closed or voice.address_asked != 0) return;
        if (voice.readers) |address| {
            _ = voice.bus.connect(address);
            return;
        }
        var draft = voice.session.start(.{
            .kind = .call,
            .destination = starter,
            .path = starter_path,
            .interface = starter,
            .member = "GetAddress",
        });
        voice.address_asked = try draft.send();
    }

    /// Once the bus has given the app a name, which the others need to ask it.
    fn introduce(voice: *Voice) void {
        if (voice.embed_asked != 0 or voice.parent_path_size > 0) return;
        const name = voice.bus.name();
        if (voice.bus.state != .open or name.len == 0) return;
        var draft = voice.bus.start(.{
            .kind = .call,
            .destination = registry,
            .path = root_path,
            .interface = "org.a11y.atspi.Socket",
            .member = "Embed",
            .signature = "(so)",
        });
        draft.values.structure();
        draft.values.string(name);
        draft.values.path(root_path);
        voice.embed_asked = draft.send() catch return voice.hang_up();
    }

    pub fn prepare_wait(voice: *Voice, list: *PollList) void {
        if (!voice.is_started) return;
        voice.session.prepare_wait(list);
        const was_crowded = voice.bus.is_crowded();
        voice.bus.prepare_wait(list);
        // What waited for this room is here already, so nothing else would wake the app for it.
        if (was_crowded and !voice.bus.is_crowded()) voice.has_calls = true;
        if (voice.bus.state == .closed) voice.hang_up();
    }

    pub fn after_wait(voice: *Voice, list: *const PollList) void {
        if (!voice.is_started) return;
        if (voice.session.after_wait(list)) {
            while (voice.session.next()) |message| voice.hear_session(&message) catch continue;
        }
        const had_words = voice.bus.is_crowded();
        if (voice.bus.after_wait(list)) voice.has_calls = true;
        if (had_words and !voice.bus.is_crowded()) voice.has_calls = true;
        if (voice.bus.state == .closed) return voice.hang_up();
        while (!voice.is_heard()) {
            const message = voice.bus.next() orelse break;
            // Nobody has to ask before the app is known, but the desktop may.
            if (message.head.kind == .call) {
                voice.bus.refuse(&message.head, unknown_object);
            } else voice.hear(&message) catch continue;
        }
        voice.introduce();
    }

    pub const unknown_object = "org.freedesktop.DBus.Error.UnknownObject";

    /// What a turn of the loop does, without waiting for anything.
    pub fn pump(voice: *Voice) void {
        var list: PollList = .{};
        voice.prepare_wait(&list);
        list.wait(0);
        voice.after_wait(&list);
    }
};

test "voice: the questions that waited for room are heard once there is some" {
    const allocator = std.testing.allocator;
    var pair: [2]std.c.fd_t = undefined;
    try std.testing.expect(system.open_socket_pair(&pair, .fail));
    defer _ = std.c.close(pair[1]);
    var voice: Voice = try .init(allocator, .{});
    defer voice.deinit(allocator);
    voice.is_started = true;
    voice.bus.adopt(pair[0]);
    voice.bus.state = .open;
    voice.parent_path_size = 1;
    // The reader takes nothing, until not even half of what is said has left.
    while (!voice.bus.is_crowded()) {
        while (!voice.bus.is_crowded()) voice.bus.listen("nothing") catch unreachable;
        voice.bus.flush();
    }
    voice.has_calls = true;
    try std.testing.expect(voice.next() == null);
    try std.testing.expect(!voice.has_calls);
    // It takes all of it just before the app sleeps.
    var room: [4_096]u8 = undefined;
    while (std.c.recv(pair[1], &room, room.len, 0) > 0) {}
    var list: PollList = .{};
    voice.prepare_wait(&list);
    try std.testing.expect(!voice.bus.is_crowded());
    try std.testing.expect(voice.has_calls);
}
