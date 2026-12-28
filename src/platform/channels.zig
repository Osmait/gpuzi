//! Conversations with other programs, through Unix sockets. Nothing here waits, and nothing here
//! fails for the app: a socket that cannot be opened, or that breaks, is a channel that closes,
//! and that arrives through the event queue. So what the app does depends only on its events.

const std = @import("std");
const ChannelEnd = @import("channel_end.zig").ChannelEnd;
const stdx = @import("stdx");
const EventQueue = @import("event.zig").EventQueue;
const Framing = @import("message.zig").Framing;
const LineBuffer = @import("message.zig").LineBuffer;
const Message = @import("message.zig").Message;
const PollList = @import("poll_list.zig").PollList;
const channels_max = @import("message.zig").channels_max;
const now_ns = @import("clock.zig").now_ns;
const system = @import("system.zig");
const sockets = system.sockets;
const ChannelIndex = @import("message.zig").ChannelIndex;
const assert = stdx.assert;

/// What always fits in the socket of a channel whose other side read all that came before, as the
/// guide says. Each system has some more.
const sent_at_once = 128 << 10;

pub const Channels = struct {
    links: [channels_max]Link = undefined,
    count: u8,
    /// In a test. Nothing is opened, the script speaks for the others, and `sent` tells what the
    /// app said.
    is_scripted: bool,

    const Link = struct {
        buffer: LineBuffer,
        socket: ?sockets.Socket = null,
        /// Of `socket` in the list of the wait that goes on. Null when there is no room to read
        /// into, and once that socket is closed.
        place: ?PollList.Place = null,
        /// From `open` until the app hears that it is closed.
        is_open: bool = false,
        sent_size: u32 = 0,
    };

    pub const Options = struct {
        /// The room of each channel, which is also its longest line.
        sizes: []const u32 = &.{},
        is_scripted: bool = false,
    };

    pub fn init(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Channels {
        assert(options.sizes.len <= channels_max);
        var channels: Channels = .{ .count = 0, .is_scripted = options.is_scripted };
        errdefer channels.deinit(allocator);
        for (options.sizes) |size| {
            assert(size >= LineBuffer.size_min);
            const bytes = try stdx.reserve(allocator, u8, size);
            channels.links[channels.count] = .{ .buffer = .{ .bytes = bytes } };
            channels.count += 1;
        }
        return channels;
    }

    pub fn deinit(channels: *Channels, allocator: std.mem.Allocator) void {
        for (channels.links[0..channels.count]) |*link| {
            disconnect(link);
            stdx.release(allocator, link.buffer.bytes);
        }
        channels.* = undefined;
    }

    pub fn is_open(channels: *const Channels, channel: ChannelIndex) bool {
        assert(channel.index() < channels.count);
        return channels.links[channel.index()].is_open;
    }

    /// A channel that the app still has open, or whose end it has not heard, cannot be opened.
    pub fn open(
        channels: *Channels,
        channel: ChannelIndex,
        path: []const u8,
        framing: Framing,
    ) void {
        assert(channel.index() < channels.count);
        const link = &channels.links[channel.index()];
        assert(!link.is_open);
        // A script may have closed it before the buffer knew.
        link.buffer.stage = .over;
        link.buffer.restart(framing);
        link.is_open = true;
        link.sent_size = 0;
        if (channels.is_scripted) return;
        link.socket = sockets.connect(path) orelse return link.buffer.end(.broken);
    }

    /// A channel whose other end is returned, for a thread of the app that tells how its work
    /// goes: what it writes there arrives as lines, through the queue, and closing it ends the
    /// channel. Whoever gets the end closes it. Null when there is none, and then the app hears
    /// that the channel closed. With a script there is never one: the script speaks for it.
    pub fn open_pair(channels: *Channels, channel: ChannelIndex, framing: Framing) ?ChannelEnd {
        assert(channel.index() < channels.count);
        const link = &channels.links[channel.index()];
        assert(!link.is_open);
        link.buffer.stage = .over;
        link.buffer.restart(framing);
        link.is_open = true;
        link.sent_size = 0;
        if (channels.is_scripted) return null;
        const ends = ChannelEnd.pair() orelse {
            link.buffer.end(.broken);
            return null;
        };
        // Only this end never waits; the thread may.
        sockets.never_wait(ends[0].socket);
        link.socket = ends[0].socket;
        return ends[1];
    }

    /// All or nothing. If it does not fit in the socket, nobody is reading there, and the channel
    /// closes. Up to 128 KiB fit once the other side has read what was sent before. Nothing happens
    /// when it has ended already, because the app is about to hear it.
    pub fn send(channels: *Channels, channel: ChannelIndex, bytes: []const u8) void {
        assert(channel.index() < channels.count);
        const link = &channels.links[channel.index()];
        assert(link.is_open);
        if (channels.is_scripted) return note_sent(link, bytes);
        const socket = link.socket orelse return;
        if (sockets.send(socket, bytes, .give_up) == bytes.len) return;
        disconnect(link);
        link.buffer.end(.broken);
    }

    /// The app hears the end as if the other side had closed, after the lines that are on their
    /// way.
    pub fn close(channels: *Channels, channel: ChannelIndex) void {
        assert(channel.index() < channels.count);
        const link = &channels.links[channel.index()];
        if (!link.is_open) return;
        disconnect(link);
        if (link.buffer.stage == .open) link.buffer.end(.broken);
    }

    /// What the app said since it opened the channel. Only with a script.
    pub fn sent(channels: *const Channels, channel: ChannelIndex) []const u8 {
        assert(channels.is_scripted);
        assert(channel.index() < channels.count);
        const link = &channels.links[channel.index()];
        return link.buffer.bytes[0..link.sent_size];
    }

    fn note_sent(link: *Link, bytes: []const u8) void {
        const room = link.buffer.bytes[link.sent_size..];
        const size = @min(room.len, bytes.len);
        @memcpy(room[0..size], bytes[0..size]);
        link.sent_size += @intCast(size);
    }

    /// For a window that starts with an empty queue. An end that waited in the queue of the last
    /// one would never arrive, and the app could not open that channel again.
    pub fn start_again(channels: *Channels) void {
        for (channels.links[0..channels.count]) |*link| {
            if (link.is_open) link.buffer.end_again();
        }
    }

    /// False for a message that comes after the end, which is for nobody.
    pub fn hear(channels: *Channels, message: Message) bool {
        if (message.channel.index() >= channels.count) return false;
        const link = &channels.links[message.channel.index()];
        if (!link.is_open) return false;
        if (message.what == .closed) link.is_open = false;
        return true;
    }

    /// Whether `tell` has something to tell without waiting for anybody.
    pub fn is_behind(channels: *const Channels) bool {
        for (channels.links[0..channels.count]) |link| if (link.buffer.is_behind) return true;
        return false;
    }

    /// Only those with room. The bytes of the rest wait in the other program.
    pub fn prepare_wait(channels: *Channels, list: *PollList, queue: *const EventQueue) void {
        for (channels.links[0..channels.count], 0..) |*link, channel| {
            link.place = null;
            const socket = link.socket orelse continue;
            if (link.buffer.room(queue.lines_waiting[channel]).len == 0) continue;
            link.place = list.add(socket, .read);
        }
    }

    /// Reads once from each channel, so that none of them keeps the others waiting.
    pub fn after_wait(channels: *Channels, list: *const PollList, queue: *EventQueue) void {
        for (channels.links[0..channels.count]) |*link| {
            const place = link.place orelse continue;
            link.place = null;
            if (list.is_ready(place)) receive(link, link.socket.?);
        }
        channels.tell(now_ns(), queue);
    }

    /// What was read already. A script has its own clock.
    pub fn tell(channels: *Channels, time_ns: u64, queue: *EventQueue) void {
        for (channels.links[0..channels.count], 0..) |*link, channel| {
            link.buffer.deliver(.of(channel), time_ns, queue);
        }
    }

    fn receive(link: *Link, socket: sockets.Socket) void {
        // The list has only those with room, and nobody used it meanwhile.
        const room = link.buffer.bytes[link.buffer.last..];
        assert(room.len > 0);
        const received = sockets.receive(socket, room, .give_up);
        switch (received) {
            .size => |size| return link.buffer.fill(@intCast(size)),
            .nothing => return,
            .finished, .broken => {},
        }
        disconnect(link);
        link.buffer.end(if (received == .finished) .finished else .broken);
    }

    fn disconnect(link: *Link) void {
        const socket = link.socket orelse return;
        sockets.close(socket);
        link.socket = null;
        // A Mac may run a turn of the app inside of its wait, whose list still has this one.
        link.place = null;
    }
};

/// Another program, in this one.
const Program = struct {
    listener: sockets.Socket,
    path_bytes: [64]u8,
    path_size: u32,

    fn listen() !Program {
        var program: Program = .{ .listener = undefined, .path_bytes = undefined, .path_size = 0 };
        // Here and not in a folder of its own, because the name of a socket has to be short.
        const name = sockets.folder ++ "gpuzi-test-{d}";
        const written = std.fmt.bufPrint(&program.path_bytes, name, .{system.process_id()}) catch
            unreachable;
        program.path_size = @intCast(written.len);
        program.listener = sockets.listen_at(program.path()) orelse return error.NobodyListens;
        return program;
    }

    fn path(program: *const Program) []const u8 {
        return program.path_bytes[0..program.path_size];
    }

    fn accept(program: *const Program) !sockets.Socket {
        return sockets.accept_at(program.listener) orelse error.NobodyCalled;
    }

    fn close(program: *const Program) void {
        sockets.close(program.listener);
        sockets.forget(program.path());
    }
};

const Desk = struct {
    queue: EventQueue,
    channels: Channels,

    fn init() !Desk {
        const allocator = std.testing.allocator;
        var queue: EventQueue = try .init(allocator, 24);
        errdefer queue.deinit(allocator);
        queue.want(.{ .channels = 1 });
        return .{ .queue = queue, .channels = try .init(allocator, .{ .sizes = &.{64} }) };
    }

    fn deinit(desk: *Desk) void {
        desk.channels.deinit(std.testing.allocator);
        desk.queue.deinit(std.testing.allocator);
    }

    /// As a window does it, without waiting.
    fn next(desk: *Desk) ?Message {
        var list: PollList = .{};
        desk.channels.prepare_wait(&list, &desk.queue);
        list.wait(0);
        desk.channels.after_wait(&list, &desk.queue);
        const entry = desk.queue.pop() orelse return null;
        stdx.assert(desk.channels.hear(entry.event.message));
        return entry.event.message;
    }
};

test "channels: a conversation, and the end that always comes" {
    // Without them there is nothing that could be reached.
    if (!sockets.has_names()) return;
    var program: Program = try .listen();
    defer program.close();
    var desk: Desk = try .init();
    defer desk.deinit();
    for (0..2) |_| {
        desk.channels.open(.of(0), program.path(), .lines);
        try std.testing.expectEqual(null, desk.next());
        const other = try program.accept();
        desk.channels.send(.of(0), "hello");
        var heard: [8]u8 = undefined;
        try std.testing.expectEqual(5, sockets.receive(other, &heard, .wait).size);
        try std.testing.expectEqualStrings("hello", heard[0..5]);
        try std.testing.expectEqual(7, sockets.send(other, "one\ntwo", .wait));
        try std.testing.expectEqualStrings("one", desk.next().?.bytes);
        try std.testing.expectEqual(null, desk.next());
        sockets.close(other);
        try std.testing.expectEqual(.closed, desk.next().?.what);
        try std.testing.expect(!desk.channels.is_open(.of(0)));
        try std.testing.expectEqual(null, desk.next());
    }
}

test "channels: nobody there, a path too long and a closed door all end the same" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const long: [200]u8 = @splat('x');
    for ([_][]const u8{ "", "/nowhere/at/all", &long }) |path| {
        desk.channels.open(.of(0), path, .whole);
        desk.channels.send(.of(0), "lost");
        try std.testing.expect(desk.channels.is_behind());
        try std.testing.expectEqual(.closed, desk.next().?.what);
        try std.testing.expect(!desk.channels.is_behind());
        try std.testing.expectEqual(null, desk.next());
    }
}

test "channels: an end that is lost with its window is told to the next one" {
    var desk: Desk = try .init();
    defer desk.deinit();
    desk.channels.open(.of(0), "/nowhere/at/all", .lines);
    desk.channels.tell(0, &desk.queue);
    while (desk.queue.pop() != null) {}
    try std.testing.expect(desk.channels.is_open(.of(0)));
    desk.channels.start_again();
    try std.testing.expect(desk.channels.is_behind());
    try std.testing.expectEqual(.closed, desk.next().?.what);
    // And only once.
    desk.channels.start_again();
    try std.testing.expectEqual(null, desk.next());
}

test "channels: closing lets the lines that are on their way arrive first" {
    // Without them there is nothing that could be reached.
    if (!sockets.has_names()) return;
    var program: Program = try .listen();
    defer program.close();
    var desk: Desk = try .init();
    defer desk.deinit();
    desk.channels.open(.of(0), program.path(), .lines);
    const other = try program.accept();
    defer sockets.close(other);
    try std.testing.expectEqual(4, sockets.send(other, "a\nb\n", .wait));
    try std.testing.expectEqualStrings("a", desk.next().?.bytes);
    desk.channels.close(.of(0));
    desk.channels.close(.of(0));
    try std.testing.expect(desk.channels.is_open(.of(0)));
    try std.testing.expectEqualStrings("b", desk.next().?.bytes);
    try std.testing.expectEqual(.closed, desk.next().?.what);
    desk.channels.close(.of(0));
    try std.testing.expectEqual(null, desk.next());
}

test "channels: with a script nothing is opened, and what was said is kept" {
    const allocator = std.testing.allocator;
    var channels: Channels = try .init(allocator, .{ .sizes = &.{16}, .is_scripted = true });
    defer channels.deinit(allocator);
    channels.open(.of(0), "/nowhere/at/all", .lines);
    channels.send(.of(0), "twelve bytes");
    channels.send(.of(0), " and more");
    try std.testing.expectEqualStrings("twelve bytes and", channels.sent(.of(0)));
    try std.testing.expect(channels.hear(.{ .channel = .of(0), .what = .closed }));
    try std.testing.expect(!channels.hear(.{ .channel = .of(0), .what = .line }));
    try std.testing.expect(!channels.hear(.{ .channel = .of(1), .what = .line }));
}

test "channels: a pair gives the app the other end, for a thread of its own to tell how it goes" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const other = desk.channels.open_pair(.of(0), .lines) orelse return error.NoPair;
    const Worker = struct {
        fn work(end: ChannelEnd) void {
            for ([_][]const u8{ "10%\n", "50%\n", "done\n" }) |line| assert(end.send(line));
            end.close();
        }
    };
    const thread = try std.Thread.spawn(.{}, Worker.work, .{other});
    thread.join();
    for ([_][]const u8{ "10%", "50%", "done" }) |expected| {
        try std.testing.expectEqualStrings(expected, desk.next().?.bytes);
    }
    try std.testing.expectEqual(.closed, desk.next().?.what);
    try std.testing.expect(!desk.channels.is_open(.of(0)));
}

test "channels: closing one ends the thread that waits for the app, to say more or to hear" {
    const Worker = struct {
        fn say(end: ChannelEnd) void {
            defer end.close();
            while (end.send("a file that was found\n")) {}
        }

        fn hear(end: ChannelEnd) void {
            defer end.close();
            var room: [16]u8 = undefined;
            while (end.receive(&room) != null) {}
        }
    };
    inline for (.{ Worker.say, Worker.hear }) |work| {
        var desk: Desk = try .init();
        defer desk.deinit();
        const end = desk.channels.open_pair(.of(0), .lines) orelse return error.NoPair;
        const thread = try std.Thread.spawn(.{}, work, .{end});
        // Until it has said more than there is room for.
        var list: PollList = .{};
        list.wait(20);
        desk.channels.close(.of(0));
        thread.join();
    }
}

test "channels: one that closes while the wait goes on, as on a Mac, is not read after it" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const first = desk.channels.open_pair(.of(0), .lines) orelse return error.NoPair;
    try std.testing.expect(first.send("old\n"));
    var list: PollList = .{};
    desk.channels.prepare_wait(&list, &desk.queue);
    // What a turn of the app inside of the wait may do.
    desk.channels.close(.of(0));
    list.wait(0);
    desk.channels.after_wait(&list, &desk.queue);
    try std.testing.expectEqual(.closed, desk.next().?.what);
    first.close();
}

test "channels: one that is opened again while the wait goes on starts with the next one" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const first = desk.channels.open_pair(.of(0), .lines) orelse return error.NoPair;
    defer first.close();
    var list: PollList = .{};
    desk.channels.prepare_wait(&list, &desk.queue);
    desk.channels.close(.of(0));
    desk.channels.tell(0, &desk.queue);
    const ended = desk.queue.pop().?.event.message;
    try std.testing.expectEqual(.closed, ended.what);
    try std.testing.expect(desk.channels.hear(ended));
    const second = desk.channels.open_pair(.of(0), .lines) orelse return error.NoPair;
    defer second.close();
    try std.testing.expect(second.send("new\n"));
    // The list asks about the first one, whose number the system may have given to the second.
    list.wait(0);
    desk.channels.after_wait(&list, &desk.queue);
    try std.testing.expectEqual(null, desk.queue.pop());
    try std.testing.expectEqualStrings("new", desk.next().?.bytes);
}

test "channels: a long text goes at once, to a thread and to another program" {
    // Without them there is nothing that could be reached.
    if (!sockets.has_names()) return;
    const allocator = std.testing.allocator;
    var program: Program = try .listen();
    defer program.close();
    const text = try allocator.alloc(u8, sent_at_once);
    defer allocator.free(text);
    const heard = try allocator.alloc(u8, sent_at_once);
    defer allocator.free(heard);
    for (text, 0..) |*byte, index| byte.* = @truncate(index *% 31);
    for ([_]bool{ false, true }) |is_program| {
        var desk: Desk = try .init();
        defer desk.deinit();
        const other: ChannelEnd = if (is_program) called: {
            desk.channels.open(.of(0), program.path(), .lines);
            break :called .{ .socket = try program.accept() };
        } else desk.channels.open_pair(.of(0), .lines) orelse return error.NoPair;
        defer other.close();
        // Nobody reads yet. Twice, because what was read leaves its room again.
        for (0..2) |_| {
            desk.channels.send(.of(0), text);
            try std.testing.expectEqual(null, desk.next());
            try std.testing.expect(desk.channels.is_open(.of(0)));
            var size: usize = 0;
            while (size < heard.len) size += other.receive(heard[size..]).?.len;
            try std.testing.expectEqualSlices(u8, text, heard);
        }
    }
}
