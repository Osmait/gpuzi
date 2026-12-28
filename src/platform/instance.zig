//! Only one process of an app, over D-Bus. The first one has the name of the app on the bus of the
//! session, as `org.freedesktop.Application` says. One that starts later gives it what it was asked
//! to open, with the word that lets a window come to the front, and ends.

const std = @import("std");
const stdx = @import("stdx");
const system = @import("system.zig");
const Bus = @import("bus/bus.zig").Bus;
const Head = @import("bus/envelope.zig").Head;
const Message = @import("bus/envelope.zig").Message;
const Serial = @import("bus/envelope.zig").Serial;
const Reader = @import("bus/reader.zig").Reader;
const Writer = @import("bus/writer.zig").Writer;
const is_whole = @import("drop.zig").is_whole;
const pack = @import("drop.zig").pack;
const assert = stdx.assert;

const service = "org.freedesktop.DBus";
const application = "org.freedesktop.Application";
/// What the bus answers to who asks for a name.
const name_is_ours = 1;
const name_was_ours = 4;
/// Do not wait for the name.
const no_queue = 4;
/// The bus gives no longer name.
const name_size_max = 255;
/// Links that wait until the app hears them.
pub const links_size_max = 16 << 10;

pub const Instance = struct {
    /// Room for what other processes give, and for what this one was asked to open. Each link ends
    /// with a zero.
    links: []u8,
    size: u32 = 0,
    /// What the app has heard, or is hearing. Its bytes stay until the next ones arrive.
    told: u32 = 0,
    /// Another process started, or this one was asked to open something.
    is_news: bool = false,
    /// Somebody opened the app again, and its window has not come to the front yet.
    is_called: bool = false,
    /// Who had the name did not take the links, and it was asked for once more.
    has_asked_again: bool = false,
    state: State = .idle,
    /// Of the question that waits for an answer.
    serial: ?Serial = null,
    name: [name_size_max]u8 = undefined,
    name_size: u8 = 0,

    pub const State = enum {
        /// Nobody asked for the name.
        idle,
        /// Whether the name is ours.
        asked,
        /// It is, so the others come to this one.
        first,
        /// Somebody else has it, and gets what this one was asked to open.
        giving,
        /// They have it, and this process has nothing else to do.
        given,
        /// Nobody can say who else there is, or who has the name does not answer.
        alone,
    };

    pub fn init(allocator: std.mem.Allocator, is_real: bool) error{OutOfMemory}!Instance {
        return .{ .links = try stdx.reserve(allocator, u8, if (is_real) links_size_max else 0) };
    }

    pub fn deinit(instance: *Instance, allocator: std.mem.Allocator) void {
        stdx.release(allocator, instance.links);
        instance.* = undefined;
    }

    /// Links and paths, as the arguments of a program. A path that starts nowhere is in the folder
    /// where the program was started. False when they do not fit, or one is no text.
    pub fn open(instance: *Instance, arguments: []const [:0]const u8) bool {
        assert(instance.state == .idle);
        const before = instance.size;
        for (arguments) |argument| if (!instance.add(argument)) {
            instance.size = before;
            return false;
        };
        return true;
    }

    fn add(instance: *Instance, argument: []const u8) bool {
        const room = instance.links[instance.size..];
        if (is_link(argument)) return instance.keep(argument);
        var path: [std.fs.max_path_bytes]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&path);
        if (!is_whole(argument)) {
            writer.end = (system.own_folder(&path) orelse return false).len;
            writer.writeByte('/') catch return false;
        }
        writer.writeAll(argument) catch return false;
        // It ends its link as a list of links does, and here a zero does.
        const link = pack(.{ .files = &.{writer.buffered()} }, room) catch return false;
        const size: u32 = @intCast(std.mem.trimEnd(u8, link, "\r\n").len);
        if (size == room.len) return false;
        room[size] = 0;
        instance.size += size + 1;
        return true;
    }

    fn keep(instance: *Instance, link: []const u8) bool {
        const room = instance.links[instance.size..];
        if (link.len >= room.len or !std.unicode.utf8ValidateSlice(link)) return false;
        @memcpy(room[0..link.len], link);
        room[link.len] = 0;
        instance.size += @intCast(link.len + 1);
        return true;
    }

    /// Asks the bus for the name.
    pub fn ask(instance: *Instance, bus: *Bus, name: []const u8) void {
        assert(instance.state == .idle);
        instance.state = .alone;
        if (!is_name(name)) return stdx.log.warn(
            "another process of the app is not looked for: `{s}` is not a name as org.example.App",
            .{name},
        );
        @memcpy(instance.name[0..name.len], name);
        instance.name_size = @intCast(name.len);
        instance.ask_name(bus);
    }

    fn ask_name(instance: *Instance, bus: *Bus) void {
        assert(instance.state == .alone);
        var draft = bus.start(.{
            .kind = .call,
            .destination = service,
            .path = "/org/freedesktop/DBus",
            .interface = service,
            .member = "RequestName",
            .signature = "su",
        });
        draft.values.string(instance.name[0..instance.name_size]);
        draft.values.number(u32, no_queue);
        instance.serial = draft.send() catch return;
        instance.state = .asked;
    }

    /// Whether an answer is still to come.
    pub fn is_waiting(instance: *const Instance) bool {
        return instance.state == .asked or instance.state == .giving;
    }

    /// Nobody answered in time, or the bus is gone. The person sees a window anyway.
    pub fn give_up(instance: *Instance) void {
        if (instance.is_waiting()) instance.state = .alone;
    }

    /// Once it is known that this process goes on, what it was asked to open is its own.
    pub fn start(instance: *Instance) void {
        assert(instance.state == .first or instance.state == .alone);
        instance.is_news = instance.size > 0;
    }

    /// True when it was the answer to a question of here.
    pub fn hear_answer(
        instance: *Instance,
        bus: *Bus,
        message: *const Message,
    ) Reader.Error!bool {
        if (!instance.is_waiting() or !message.head.answers(instance.serial)) return false;
        const was = instance.state;
        instance.state = .alone;
        if (message.head.kind != .reply) {
            // Who had the name may have ended before it answered, and then the name is free.
            if (was == .giving and !instance.has_asked_again) {
                instance.has_asked_again = true;
                instance.ask_name(bus);
            }
            return true;
        }
        if (was == .giving) {
            instance.state = .given;
            return true;
        }
        var body = message.body;
        switch (try body.number(u32)) {
            name_is_ours, name_was_ours => instance.state = .first,
            else => instance.give(bus, start_token()),
        }
        return true;
    }

    fn give(instance: *Instance, bus: *Bus, token: ?[]const u8) void {
        var room: [name_size_max + 1]u8 = undefined;
        const has_links = instance.size > 0;
        var draft = bus.start(.{
            .kind = .call,
            .destination = instance.name[0..instance.name_size],
            .path = path_of(instance.name[0..instance.name_size], &room),
            .interface = application,
            .member = if (has_links) "Open" else "Activate",
            .signature = if (has_links) "asa{sv}" else "a{sv}",
        });
        if (has_links) {
            const list = draft.values.open_array("s");
            var links = std.mem.tokenizeScalar(u8, instance.links[0..instance.size], 0);
            while (links.next()) |link| draft.values.string(link);
            draft.values.close_array(list);
        }
        const said = draft.values.open_array("{sv}");
        if (token) |word| {
            draft.values.option("desktop-startup-id", .{ .string = word });
            draft.values.option("activation-token", .{ .string = word });
        }
        draft.values.close_array(said);
        instance.serial = draft.send() catch return;
        instance.state = .giving;
    }

    /// The word for a window to come to the front, which is empty when nobody gave one.
    pub const Called = struct { word: []const u8 = "" };

    /// Another process, or the desktop, calls this one. Null when it was about something else, and
    /// when what it gave does not fit: then it opens it itself.
    pub fn hear_call(
        instance: *Instance,
        bus: *Bus,
        message: *const Message,
    ) Reader.Error!?Called {
        const head = &message.head;
        if (instance.state != .first or bus.is_crowded()) return null;
        if (!std.mem.eql(u8, head.interface, application)) return null;
        var room: [name_size_max + 1]u8 = undefined;
        const own = path_of(instance.name[0..instance.name_size], &room);
        if (!std.mem.eql(u8, head.path, own) or message.is_cut) return null;
        var body = message.body;
        const opens = std.mem.eql(u8, head.member, "Open");
        if (opens and instance.told == instance.size) {
            instance.size = 0;
            instance.told = 0;
        }
        const before = instance.size;
        // Also when only what comes after the links is wrong.
        errdefer instance.size = before;
        if (opens) {
            var links = try body.open(.array);
            while (links.has_more()) {
                const link = try links.string();
                if (std.mem.findScalar(u8, link, 0) != null or !instance.keep(link)) {
                    instance.size = before;
                    return null;
                }
            }
        } else if (!std.mem.eql(u8, head.member, "Activate")) return null;
        const called: Called = .{ .word = try word_in(&body) };
        instance.is_news = true;
        instance.is_called = true;
        if (!head.wants_no_reply) {
            var draft = bus.reply(head, "");
            // Then the other one opens it too, which is better than nobody.
            _ = draft.send() catch {};
        }
        return called;
    }

    fn word_in(body: *Reader) Reader.Error![]const u8 {
        var word: []const u8 = "";
        var said = try body.open(.array);
        while (said.has_more()) {
            var pair = try said.open(.entry);
            const key = try pair.string();
            const is_token = std.mem.eql(u8, key, "activation-token");
            if (!is_token and !std.mem.eql(u8, key, "desktop-startup-id")) continue;
            var held = try pair.open(.variant);
            const found = try held.string();
            if (is_token or word.len == 0) word = found;
        }
        return word;
    }

    /// What the app has to hear now. Empty when somebody only wants to see it.
    pub fn news(instance: *const Instance) ?[]const u8 {
        if (!instance.is_news) return null;
        return instance.links[instance.told..instance.size];
    }

    /// The app is about to hear all of this, and what came after it is still news.
    pub fn hears(instance: *Instance, links: []const u8) void {
        instance.told = @min(instance.told + @as(u32, @intCast(links.len)), instance.size);
        instance.is_news = instance.told < instance.size;
    }
};

/// What the desktop gave this process for its window, which the one of the first can use.
fn start_token() ?[]const u8 {
    for ([_][*:0]const u8{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" }) |name| {
        const token = std.mem.span(std.c.getenv(name) orelse continue);
        if (token.len > 0 and std.unicode.utf8ValidateSlice(token)) return token;
    }
    return null;
}

/// Whether it starts as `https:` or `mailto:`, and not as a path does.
fn is_link(argument: []const u8) bool {
    const end = std.mem.findScalar(u8, argument, ':') orelse return false;
    if (end < 2 or !std.ascii.isAlphabetic(argument[0])) return false;
    for (argument[0..end]) |letter| switch (letter) {
        'a'...'z', 'A'...'Z', '0'...'9', '+', '-', '.' => {},
        else => return false,
    };
    return true;
}

/// As the bus wants the name of a program: two words at least, with dots between them.
fn is_name(name: []const u8) bool {
    if (name.len > name_size_max or std.mem.findScalar(u8, name, '.') == null) return false;
    var words = std.mem.splitScalar(u8, name, '.');
    while (words.next()) |word| {
        if (word.len == 0 or std.ascii.isDigit(word[0])) return false;
        for (word) |letter| switch (letter) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '-' => {},
            else => return false,
        };
    }
    return true;
}

/// Where an app is found that has this name.
fn path_of(name: []const u8, room: *[name_size_max + 1]u8) []const u8 {
    room[0] = '/';
    for (name, room[1..][0..name.len]) |letter, *place| place.* = switch (letter) {
        '.' => '/',
        '-' => '_',
        else => letter,
    };
    return room[0 .. name.len + 1];
}

const TwoEnds = @import("bus/two_ends.zig").TwoEnds;
const expect_equal = std.testing.expectEqual;
const expect_equal_strings = std.testing.expectEqualStrings;

test "instance: what is a link, and what is a path" {
    var instance: Instance = try .init(std.testing.allocator, true);
    defer instance.deinit(std.testing.allocator);
    try std.testing.expect(instance.open(&.{ "notes://one", "/tmp/a b", "c:d", "-ñ.txt" }));
    var links = std.mem.tokenizeScalar(u8, instance.links[0..instance.size], 0);
    try expect_equal_strings("notes://one", links.next().?);
    try expect_equal_strings("file:///tmp/a%20b", links.next().?);
    // A single letter is no scheme, and these two are in the folder where the program is.
    for ([_][]const u8{ "/c:d", "/-%C3%B1.txt" }) |end| {
        const link = links.next().?;
        try std.testing.expect(std.mem.startsWith(u8, link, "file:///"));
        if (std.mem.eql(u8, end, "/c:d")) {
            try std.testing.expect(std.mem.endsWith(u8, link, ":d") or
                std.mem.endsWith(u8, link, "%3Ad"));
        } else try std.testing.expect(std.mem.endsWith(u8, link, end));
    }
    try expect_equal(null, links.next());
}

test "instance: a start with nothing to open is no news" {
    var instance: Instance = try .init(std.testing.allocator, true);
    defer instance.deinit(std.testing.allocator);
    instance.state = .alone;
    instance.start();
    try expect_equal(null, instance.news());
    try std.testing.expect(instance.keep("a:1"));
    instance.start();
    try expect_equal_strings("a:1\x00", instance.news().?);
}

test "instance: too many links are none at all" {
    var instance: Instance = try .init(std.testing.allocator, true);
    defer instance.deinit(std.testing.allocator);
    const long: [links_size_max / 2:0]u8 = @splat('a');
    try std.testing.expect(!instance.open(&.{ "/a", &long, &long }));
    try expect_equal(0, instance.size);
}

test "instance: the names that the bus takes, and where the app is" {
    for ([_][]const u8{ "org.example.App", "a.b-c_1" }) |name| {
        try std.testing.expect(is_name(name));
    }
    const long: [300]u8 = @splat('a');
    for ([_][]const u8{ "", "app", "org..app", "org.1app", "org.a b", "a." ++ long }) |name| {
        try std.testing.expect(!is_name(name));
    }
    var room: [name_size_max + 1]u8 = undefined;
    try expect_equal_strings("/org/example/My_App", path_of("org.example.My-App", &room));
}

test "instance: what comes while the app hears something is told later" {
    var instance: Instance = try .init(std.testing.allocator, true);
    defer instance.deinit(std.testing.allocator);
    try std.testing.expect(instance.keep("a:1"));
    instance.is_news = true;
    const first = instance.news().?;
    try std.testing.expect(instance.keep("a:2"));
    instance.hears(first);
    try expect_equal_strings("a:1\x00", first);
    try expect_equal_strings("a:2\x00", instance.news().?);
    instance.hears(instance.news().?);
    try expect_equal(null, instance.news());
}

test "instance: a call that ends in the middle opens nothing, now or later" {
    // With nothing before, with a link that the app has not heard, and with one that it has.
    for ([_]enum { none, waits, heard }{ .none, .waits, .heard }) |before| {
        errdefer std.debug.print("before it: {t}\n", .{before});
        var ends: TwoEnds = try .init();
        defer ends.deinit();
        var instance: Instance = try .init(std.testing.allocator, true);
        defer instance.deinit(std.testing.allocator);
        const name = "org.example.Notes";
        @memcpy(instance.name[0..name.len], name);
        instance.name_size = name.len;
        instance.state = .first;
        if (before != .none) {
            try std.testing.expect(instance.keep("a:1"));
            instance.is_news = true;
        }
        if (before == .heard) instance.hears(instance.news().?);
        for ([_][]const u8{ "as", "" }, [_][]const u8{ "Open", "Activate" }) |signature, member| {
            var draft = ends.start(.{
                .kind = .call,
                .path = "/org/example/Notes",
                .interface = application,
                .member = member,
                .sender = ":1.7",
                .signature = signature,
            });
            if (signature.len > 0) {
                const links = draft.values.open_array("s");
                draft.values.string("a:2");
                draft.values.close_array(links);
            }
            _ = try draft.send();
            const message = try ends.said();
            // What the desktop says with it is missing.
            const called = instance.hear_call(&ends.near, &message) catch null;
            try expect_equal(null, called);
            try std.testing.expect(instance.told <= instance.size);
        }
        instance.is_news = true;
        try expect_equal_strings(if (before == .waits) "a:1\x00" else "", instance.news().?);
    }
}
