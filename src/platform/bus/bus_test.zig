//! The test is the bus, at the other end of a pair of sockets.

const std = @import("std");
const stdx = @import("stdx");
const sockets = @import("../system.zig").sockets;
const Bus = @import("bus.zig").Bus;
const PollList = @import("../poll_list.zig").PollList;
const Reader = @import("reader.zig").Reader;
const Writer = @import("writer.zig").Writer;
const envelope = @import("envelope.zig");
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const Case = struct {
    bus: Bus,
    other: sockets.Socket,

    fn init(options: Bus.Options) !Case {
        var pair: [2]sockets.Socket = undefined;
        try std.testing.expect(sockets.open_pair(&pair, .give_up));
        var bus: Bus = try .init(std.testing.allocator, options);
        bus.adopt(pair[0]);
        return .{ .bus = bus, .other = pair[1] };
    }

    /// As one that was greeted, and is called `:1.7`.
    fn init_open(options: Bus.Options) !Case {
        var case: Case = try .init(options);
        errdefer case.deinit();
        var room: [1024]u8 = undefined;
        _ = try case.heard(&room);
        try case.say("OK 0123456789abcdef0123456789abcdef\r\nAGREE_UNIX_FD\r\n");
        var values: [256]u8 = undefined;
        try case.say(write(&values, .{
            .kind = .reply,
            .serial = 1,
            .reply_to = 1,
            .signature = "s",
        }, ":1.7"));
        case.bus.receive();
        try expect_equal(null, case.bus.next());
        try expect_text(":1.7", case.bus.name());
        return case;
    }

    fn deinit(case: *Case) void {
        case.bus.deinit(std.testing.allocator);
        sockets.close(case.other);
    }

    fn say(case: *Case, bytes: []const u8) !void {
        try expect_equal(bytes.len, sockets.send(case.other, bytes, .give_up));
    }

    fn heard(case: *Case, room: []u8) ![]const u8 {
        case.bus.flush();
        return switch (sockets.receive(case.other, room, .give_up)) {
            .size => |size| room[0..size],
            else => error.NothingWasSaid,
        };
    }
};

/// A message with one string, or with nothing when its signature is empty.
fn write(room: []u8, head: envelope.Head, value: []const u8) []const u8 {
    var writer: Writer = .{ .room = room };
    envelope.write_head(&writer, &head);
    const body_at = writer.size;
    if (head.signature.len > 0) writer.string(value);
    return envelope.finish(&writer, body_at, head.signature).?;
}

const signal: envelope.Head = .{
    .kind = .signal,
    .serial = 9,
    .path = "/a",
    .interface = "org.b",
    .member = "C",
    .signature = "s",
};

test "bus: the greeting, and a call byte for byte" {
    var case: Case = try .init(.{});
    defer case.deinit();
    var room: [1024]u8 = undefined;
    const greeting = try case.heard(&room);
    try expect_equal(0, greeting[0]);
    try expect(std.mem.startsWith(u8, greeting[1..], "AUTH EXTERNAL 3"));
    const end = std.mem.find(u8, greeting, "\r\nNEGOTIATE_UNIX_FD\r\nBEGIN\r\n").?;
    // As the specification writes it, not as our own reader would like it.
    const hello = "l\x01\x00\x01" ++ "\x00\x00\x00\x00" ++ "\x01\x00\x00\x00" ++
        "\x6d\x00\x00\x00" ++
        "\x01\x01o\x00\x15\x00\x00\x00/org/freedesktop/DBus\x00\x00\x00" ++
        "\x02\x01s\x00\x14\x00\x00\x00org.freedesktop.DBus\x00\x00\x00\x00" ++
        "\x03\x01s\x00\x05\x00\x00\x00Hello\x00\x00\x00" ++
        "\x06\x01s\x00\x14\x00\x00\x00org.freedesktop.DBus\x00\x00\x00\x00";
    try std.testing.expectEqualSlices(u8, hello, greeting[end + 28 ..]);
}

test "bus: one that does not want us is left" {
    var case: Case = try .init(.{});
    defer case.deinit();
    try case.say("REJECTED EXTERNAL\r\n");
    case.bus.receive();
    try expect_equal(null, case.bus.next());
    try expect_equal(.closed, case.bus.state);
    // The app does not have to know.
    try std.testing.expectError(error.NotSent, case.bus.listen("type='signal'"));
}

const call_with_file: envelope.Head = .{
    .kind = .call,
    .path = "/a",
    .member = "Open",
    .signature = "h",
    .files = 1,
};

/// A file with one byte in it, and sends it.
fn send_file(bus: *Bus, byte: u8) error{ NotSent, NoFile }!void {
    var ends: [2]sockets.Socket = undefined;
    if (!sockets.open_pair(&ends, .give_up)) return error.NoFile;
    defer sockets.close(ends[1]);
    if (sockets.send(ends[1], &.{byte}, .give_up) != 1) return error.NoFile;
    var draft = bus.start(call_with_file);
    draft.file = ends[0];
    draft.values.file();
    _ = try draft.send();
}

/// What came with some bytes. Null when no file did.
fn heard_file(case: *Case, room: []u8) !struct { []const u8, ?u8 } {
    var control: [64]u8 align(@alignOf(usize)) = undefined;
    var part: [1]std.posix.iovec = .{.{ .base = room.ptr, .len = room.len }};
    var message = std.mem.zeroes(std.c.msghdr);
    message.iov = &part;
    message.iovlen = 1;
    message.control = &control;
    message.controllen = control.len;
    const size = std.c.recvmsg(case.other, &message, 0);
    try expect(size > 0);
    const heard = room[0..@intCast(size)];
    if (message.controllen == 0) return .{ heard, null };
    const at = if (@import("builtin").os.tag == .linux) 16 else 12;
    const file = std.mem.readInt(c_int, control[at..][0..4], .native);
    defer sockets.close(file);
    var byte: [1]u8 = undefined;
    try expect_equal(1, sockets.receive(file, &byte, .give_up).size);
    return .{ heard, byte[0] };
}

test "bus: a file goes with the first byte of its own message" {
    // Which receive gets a file is up to each system, and only Linux has this bus. A test that is
    // skipped is a failure here, so in the others there is nothing to look at.
    if (comptime @import("builtin").os.tag != .linux) return;
    var case: Case = try .init_open(.{});
    defer case.deinit();
    try case.bus.listen("type='signal'");
    try send_file(&case.bus, 'a');
    // As if the socket had only taken the first one. The rest moves to the start of the buffer.
    const taken = envelope.Sizes.of(case.bus.out[0..16]).?.whole;
    try expect_equal(taken, case.bus.files[0].at);
    case.bus.out_start = taken;
    try case.bus.listen("type='signal'");
    try send_file(&case.bus, 'b');
    case.bus.flush();
    try expect_equal(0, case.bus.files_count);
    var room: [2_048]u8 = undefined;
    var files: [2]u8 = undefined;
    var count: u32 = 0;
    while (count < files.len) {
        const heard, const file = try heard_file(&case, &room);
        // One receive never gives two files. Messages without one may come with it.
        files[count] = file orelse continue;
        count += 1;
        var rest = heard;
        var said_count: u32 = 0;
        while (rest.len > 0) {
            const sizes = envelope.Sizes.of(rest[0..16]).?;
            const head = envelope.parse(rest[0..sizes.whole], sizes).message.head;
            rest = rest[sizes.whole..];
            try expect_equal(@intFromBool(std.mem.eql(u8, head.member, "Open")), head.files);
            said_count += head.files;
        }
        try expect_equal(1, said_count);
    }
    try expect_text("ab", &files);
}

test "bus: exactly as many files as may wait, and one too many" {
    if (comptime !sockets.gives_files) return;
    var case: Case = try .init_open(.{});
    defer case.deinit();
    for (0..case.bus.files.len) |_| try send_file(&case.bus, 'a');
    try std.testing.expectError(error.NotSent, send_file(&case.bus, 'b'));
    try expect_equal(case.bus.files.len, case.bus.files_count);
    case.bus.flush();
    try send_file(&case.bus, 'c');
}

/// Says a signal that has a file, with it or without. Gives the end that stays here.
fn say_file(case: *Case, member: []const u8, is_there: bool) !sockets.Socket {
    var ends: [2]sockets.Socket = undefined;
    if (!sockets.open_pair(&ends, .give_up)) return error.NoFile;
    // The other side has one of its own.
    defer sockets.close(ends[0]);
    var head = signal;
    head.member = member;
    head.files = 1;
    var room: [256]u8 = undefined;
    const bytes = write(&room, head, "text");
    const sent = sockets.send_with(case.other, bytes, if (is_there) ends[0] else null);
    try expect_equal(bytes.len, sent.size);
    return ends[1];
}

/// Whether nobody has the other end any more.
fn is_left(end: sockets.Socket) bool {
    var byte: [1]u8 = undefined;
    return sockets.receive(end, &byte, .give_up) == .finished;
}

test "bus: a file that comes is of who takes it, and is closed when nobody does" {
    if (comptime !sockets.gives_files) return;
    var case: Case = try .init_open(.{});
    defer case.deinit();
    var ends: [4]sockets.Socket = undefined;
    for (&ends, [_][]const u8{ "Taken", "Left", "Missing", "Waiting" }) |*end, member| {
        end.* = try say_file(&case, member, !std.mem.eql(u8, member, "Missing"));
        case.bus.receive();
    }
    defer for (ends) |end| {
        sockets.close(end);
    };
    try expect_text("Taken", case.bus.next().?.head.member);
    const file = case.bus.take_file().?;
    try expect_equal(null, case.bus.take_file());
    try expect_text("Left", case.bus.next().?.head.member);
    try expect(!is_left(ends[1]));
    // It says that it has one, and gets the one of nobody else.
    try expect_text("Missing", case.bus.next().?.head.member);
    try expect(is_left(ends[1]));
    try expect(!is_left(ends[0]));
    sockets.close(file);
    try expect(is_left(ends[0]));
    try expect(!is_left(ends[3]));
    case.bus.close();
    try expect(is_left(ends[3]));
}

test "bus: one that takes no files gets everything else" {
    var case: Case = try .init(.{});
    defer case.deinit();
    try case.say("OK 0123456789abcdef0123456789abcdef\r\nERROR \"no\"\r\n");
    case.bus.receive();
    try expect_equal(null, case.bus.next());
    try expect_equal(.open, case.bus.state);
    try std.testing.expectError(error.NotSent, send_file(&case.bus, 'a'));
    try case.bus.listen("type='signal'");
}

test "bus: who answers the greeting twice changes nothing" {
    var case: Case = try .init_open(.{});
    defer case.deinit();
    var values: [256]u8 = undefined;
    const again: envelope.Head = .{
        .kind = .failure,
        .serial = 8,
        .reply_to = 1,
        .failure = "a.b",
    };
    try case.say(write(&values, again, ""));
    case.bus.receive();
    try expect_equal(1, case.bus.next().?.head.reply_to);
    try expect_equal(.open, case.bus.state);
    try expect_text(":1.7", case.bus.name());
}

test "bus: messages in pieces of one byte, and two at once" {
    var case: Case = try .init_open(.{});
    defer case.deinit();
    var values: [256]u8 = undefined;
    const written = write(&values, signal, "niño");
    for (written, 1..) |*byte, count| {
        try case.say(byte[0..1]);
        case.bus.receive();
        if (count < written.len) try expect_equal(null, case.bus.next());
    }
    var body = case.bus.next().?.body;
    try expect_text("niño", try body.string());
    try case.say(written);
    try case.say(written);
    case.bus.receive();
    try expect(case.bus.next().?.is_signal("org.b", "C"));
    try expect(case.bus.next().?.is_signal("org.b", "C"));
    try expect_equal(null, case.bus.next());
}

test "bus: of what is too long the head is heard, and the next one whole" {
    var case: Case = try .init_open(.{ .in_size = 600 });
    defer case.deinit();
    const long: [2_000]u8 = @splat('x');
    var values: [4_096]u8 = undefined;
    try case.say(write(&values, signal, &long));
    try case.say(write(&values, signal, "after"));
    var count: u32 = 0;
    for (0..20) |_| {
        case.bus.receive();
        while (case.bus.next()) |message| : (count += 1) {
            try expect_equal(count == 0, message.is_cut);
            try expect_equal(9, message.head.serial);
            var body = message.body;
            if (count == 1) try expect_text("after", try body.string());
        }
    }
    try expect_equal(2, count);
}

test "bus: a text without room for its size writes nothing, however little is left" {
    for (0..5) |size| for ([_][]const u8{ "", "a" }) |text| {
        var room: [8]u8 = @splat('x');
        var writer: Writer = .{ .room = room[2..][0..size] };
        writer.text(text);
        try std.testing.expect(writer.is_full);
        // Of what is around it, nothing.
        try expect_text("xx", room[0..2]);
        for (room[2 + size ..]) |letter| try expect_equal('x', letter);
    };
}

test "bus: bytes that are no message end the connection" {
    var case: Case = try .init_open(.{});
    defer case.deinit();
    try case.say("this is not a message of anybody");
    case.bus.receive();
    try expect_equal(null, case.bus.next());
    try expect_equal(.closed, case.bus.state);
}

test "bus: what does not fit is not sent, and the next one is" {
    var case: Case = try .init_open(.{ .out_size = 600 });
    defer case.deinit();
    const long: [600]u8 = @splat('x');
    try std.testing.expectError(error.NotSent, case.bus.listen(&long));
    try case.bus.listen("type='signal'");
    var room: [1024]u8 = undefined;
    const heard = try case.heard(&room);
    const sizes = envelope.Sizes.of(heard[0..16]).?;
    try expect_equal(heard.len, sizes.whole);
    const message = envelope.parse(heard, sizes).message;
    try expect_text("AddMatch", message.head.member);
    try expect_equal(2, message.head.serial);
}

test "bus: who calls an app that offers nothing hears so, once and only if it waits" {
    var case: Case = try .init_open(.{ .out_size = 1_024 });
    defer case.deinit();
    const Question = struct { member: []const u8, waits: bool, kind: ?envelope.Kind };
    var room: [1_024]u8 = undefined;
    for ([_]Question{
        .{ .member = "Ping", .waits = true, .kind = .reply },
        .{ .member = "Ping", .waits = false, .kind = null },
        .{ .member = "Other", .waits = true, .kind = .failure },
        .{ .member = "Other", .waits = false, .kind = null },
    }, 20..) |question, serial| {
        const call: envelope.Head = .{
            .kind = .call,
            .wants_no_reply = !question.waits,
            .serial = @intCast(serial),
            .path = "/",
            .interface = "org.freedesktop.DBus.Peer",
            .member = question.member,
            .sender = ":1.5",
        };
        var values: [256]u8 = undefined;
        try case.say(write(&values, call, ""));
        case.bus.receive();
        case.bus.decline(&case.bus.next().?);
        const kind = question.kind orelse {
            try expect_equal(0, case.bus.out_end);
            continue;
        };
        const heard = try case.heard(&room);
        const answer = envelope.parse(heard, envelope.Sizes.of(heard[0..16]).?).message;
        try expect_equal(kind, answer.head.kind);
        try expect_equal(call.serial, answer.head.reply_to);
        try expect_text(":1.5", answer.head.destination);
        const unknown = "org.freedesktop.DBus.Error.UnknownMethod";
        try expect_text(if (kind == .reply) "" else unknown, answer.head.failure);
        // Nobody takes what is said. However many call, half of the room is left for the app.
        for (0..50) |_| case.bus.decline(&.{ .head = call, .body = answer.body });
        try expect(case.bus.is_crowded());
        try case.bus.listen("type='signal'");
        _ = try case.heard(&room);
    }
}

test "bus: every kind of value goes and comes back" {
    var room: [512]u8 = undefined;
    var writer: Writer = .{ .room = &room };
    writer.number(u8, 7);
    writer.number(i16, -3);
    writer.number(f64, 0.5);
    const list = writer.open_array("{sv}");
    writer.option("multiple", .{ .boolean = true });
    writer.option("title", .{ .string = "Open" });
    writer.close_array(list);
    const empty = writer.open_array("t");
    writer.close_array(empty);
    writer.structure();
    writer.path("/a/b");
    writer.signature("a{sv}");
    const written = room[0..writer.size];
    var reader = Reader.init(written, "ynda{sv}at(og)", .little).?;
    try expect_equal(7, try reader.number(u8));
    // Another type than the one that is there leaves it where it was.
    try std.testing.expectError(error.UnexpectedType, reader.number(u32));
    try expect_equal(-3, try reader.number(i16));
    try expect_equal(0.5, try reader.number(f64));
    var options = try reader.open(.array);
    var multiple = try options.open(.entry);
    try expect_text("multiple", try multiple.string());
    var yes = try multiple.open(.variant);
    try expect(try yes.boolean());
    try expect(!yes.has_more() and !multiple.has_more() and options.has_more());
    try options.skip();
    try expect(!options.has_more());
    var none = try reader.open(.array);
    try expect(!none.has_more());
    var both = try reader.open(.structure);
    try expect_text("/a/b", try both.string());
    try expect_text("a{sv}", try both.string());
    try expect(!reader.has_more());
    // One byte less is not the same values any more.
    try expect(Reader.init(written[0 .. written.len - 1], "ynda{sv}at(og)", .little) == null);
}

test "bus: with no room to read and nobody who listens, the app sleeps" {
    var case: Case = try .init_open(.{ .in_size = 1 << 10, .out_size = 4 << 10 });
    defer case.deinit();
    var room: [256]u8 = undefined;
    const message = write(&room, signal, "hello");
    for (0..2 * case.bus.in.len / message.len) |_| try case.say(message);
    var refused_count: u32 = 0;
    // The other side takes nothing, so at some point its socket is full, and then `out`.
    while (refused_count < 2) {
        var draft = case.bus.start(signal);
        draft.values.string("hello");
        if (draft.send()) |_| {} else |_| {
            case.bus.flush();
            refused_count += 1;
            if (case.bus.out_end == 0) refused_count = 0;
        }
    }
    case.bus.receive();
    try expect_equal(0, case.bus.room_for_more().len);
    for (0..2) |_| {
        var list: PollList = .{};
        case.bus.prepare_wait(&list);
        list.wait(0);
        for (list.descriptors[0..list.count]) |descriptor| try expect_equal(0, descriptor.revents);
        try expect(!case.bus.after_wait(&list));
    }
    // Once there is room, what the other side said wakes the app again.
    while (case.bus.next()) |_| {}
    var list: PollList = .{};
    case.bus.prepare_wait(&list);
    // It is there already, and a system that is busy may take a moment to say it.
    list.wait(1_000);
    try expect(case.bus.after_wait(&list));
    try expect(case.bus.next() != null);
}
