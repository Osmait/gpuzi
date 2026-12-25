//! A connection to a bus of D-Bus, where the programs of a desktop talk to each other (ADR 0052).
//!
//! Nothing here waits. What is sent stays in a buffer until the socket takes it, and what arrives
//! is given one message at a time. Both buffers are of a fixed size, so the other side can neither
//! make the app grow nor stop it.

const std = @import("std");
const stdx = @import("stdx");
const Head = @import("envelope.zig").Head;
const Message = @import("envelope.zig").Message;
const Serial = @import("envelope.zig").Serial;
const PollList = @import("../poll_list.zig").PollList;
const Writer = @import("writer.zig").Writer;
const address_zig = @import("address.zig");
const envelope = @import("envelope.zig");
const system = @import("../system.zig");
const assert = stdx.assert;

/// Longer than any answer to who we are.
const greeting_max = 512;
const name_max = 255;
/// That wait at once for the socket to take them. Each one is something that a person pressed.
const files_max = 4;

pub const Bus = struct {
    descriptor: std.c.fd_t = -1,
    state: State = .closed,
    /// What has arrived and nobody has read.
    in: []u8,
    in_start: u32 = 0,
    in_end: u32 = 0,
    /// Of a message that was too long: how much of it is still to come.
    skipping: u32 = 0,
    /// What has not left yet.
    out: []u8,
    out_start: u32 = 0,
    out_end: u32 = 0,
    serial_last: u32 = 0,
    is_writing: bool = false,
    /// The bus said that it takes open files too.
    takes_files: bool = false,
    /// The ones that wait, in the order of the messages that they go with.
    files: [files_max]File = undefined,
    files_count: u32 = 0,
    /// The ones that arrived, of messages that nobody read yet.
    came: system.FilesCame = .{},
    /// Of the message that `next` gave last.
    file: ?std.c.fd_t = null,
    name_bytes: [name_max]u8 = undefined,
    name_size: u8 = 0,
    read_place: ?PollList.Place = null,
    write_place: ?PollList.Place = null,

    /// `at` is where its message starts in `out`.
    const File = struct { at: u32, descriptor: std.c.fd_t };

    pub const State = enum {
        /// What is sent leaves already, behind the greeting.
        greeting,
        /// It knows who we are. What it says of open files is still to come.
        greeted,
        open,
        closed,
    };

    /// The longest message in each direction.
    pub const Options = struct { in_size: u32 = 64 << 10, out_size: u32 = 64 << 10 };

    const service = "org.freedesktop.DBus";

    pub fn init(allocator: std.mem.Allocator, options: Options) error{OutOfMemory}!Bus {
        assert(options.in_size > greeting_max);
        assert(options.out_size > greeting_max);
        const in = try allocator.alloc(u8, options.in_size);
        errdefer allocator.free(in);
        return .{ .in = in, .out = try allocator.alloc(u8, options.out_size) };
    }

    pub fn deinit(bus: *Bus, allocator: std.mem.Allocator) void {
        bus.close();
        allocator.free(bus.in);
        allocator.free(bus.out);
        bus.* = undefined;
    }

    /// To the first place of the address that answers. False when there is none, as on a computer
    /// without a desktop. That is no mistake: the app goes on without what the bus would give.
    pub fn connect(bus: *Bus, address: []const u8) bool {
        var places = address_zig.places(address);
        while (places.next()) |place| {
            const descriptor = open_socket(&place) orelse continue;
            bus.adopt(descriptor);
            return true;
        }
        return false;
    }

    /// Takes a socket that is connected and never blocks, and greets who is there.
    pub fn adopt(bus: *Bus, descriptor: std.c.fd_t) void {
        assert(bus.state == .closed);
        assert(descriptor >= 0);
        bus.* = .{ .in = bus.in, .out = bus.out, .descriptor = descriptor, .state = .greeting };
        // The bus knows who we are from the socket itself. It only wants to hear it.
        var digits: [16]u8 = undefined;
        const user = std.fmt.bufPrint(&digits, "{d}", .{std.c.getuid()}) catch unreachable;
        const greeting = std.fmt.bufPrint(bus.out, greeting_text, .{user}) catch unreachable;
        bus.out_end = @intCast(greeting.len);
        var hello = bus.start(.{
            .kind = .call,
            .destination = service,
            .path = "/org/freedesktop/DBus",
            .interface = service,
            .member = "Hello",
        });
        const serial = hello.send() catch unreachable;
        assert(@backingInt(serial) == hello_serial);
    }

    const greeting_text = "\x00AUTH EXTERNAL {x}\r\nNEGOTIATE_UNIX_FD\r\nBEGIN\r\n";
    const hello_serial = 1;

    pub fn close(bus: *Bus) void {
        for (bus.files[0..bus.files_count]) |file| _ = std.c.close(file.descriptor);
        if (bus.descriptor >= 0) _ = std.c.close(bus.descriptor);
        bus.came.clear();
        bus.drop_file();
        bus.* = .{ .in = bus.in, .out = bus.out };
    }

    /// How the others call us, such as `:1.42`. Empty until the bus answered.
    pub fn name(bus: *const Bus) []const u8 {
        return bus.name_bytes[0..bus.name_size];
    }

    // What leaves.

    /// A message whose values are being written. Only one at a time, and nothing is lost by
    /// leaving it without `send`.
    pub const Draft = struct {
        bus: *Bus,
        values: Writer,
        body_at: u32,
        serial: u32,
        signature: []const u8,
        /// Goes with it, and is closed here once it left, or if it never does.
        file: ?std.c.fd_t = null,

        /// Its serial, which the answer will name. An error when there was no room or nobody to
        /// send it to, and then nothing of it leaves.
        pub fn send(draft: *Draft) error{NotSent}!Serial {
            const bus = draft.bus;
            assert(bus.is_writing);
            bus.is_writing = false;
            errdefer if (draft.file) |file| {
                _ = std.c.close(file);
            };
            const has_room = bus.takes_files and bus.files_count < files_max;
            if (draft.file != null and !has_room) return error.NotSent;
            const written = envelope.finish(&draft.values, draft.body_at, draft.signature) orelse
                return error.NotSent;
            if (draft.file) |file| {
                bus.files[bus.files_count] = .{ .at = bus.out_end, .descriptor = file };
                bus.files_count += 1;
            }
            bus.out_end += @intCast(written.len);
            bus.serial_last = draft.serial;
            return @fromBackingInt(draft.serial);
        }

        pub fn leave(draft: *Draft) void {
            assert(draft.bus.is_writing);
            assert(draft.file == null);
            draft.bus.is_writing = false;
        }
    };

    /// The serial is written here. What `head` points to has to stay until it is sent.
    pub fn start(bus: *Bus, head: Head) Draft {
        assert(!bus.is_writing);
        bus.is_writing = true;
        const rest = bus.out[bus.out_start..bus.out_end];
        if (bus.out_start > 0) {
            @memmove(bus.out[0..rest.len], rest);
            for (bus.files[0..bus.files_count]) |*file| file.at -= bus.out_start;
            bus.out_start = 0;
            bus.out_end = @intCast(rest.len);
        }
        var said = head;
        // Zero is no serial.
        said.serial = @max(1, bus.serial_last +% 1);
        const room = if (bus.state == .closed) bus.out[0..0] else bus.out[bus.out_end..];
        var values: Writer = .{ .room = room };
        envelope.write_head(&values, &said);
        // From here the alignment counts from the body, which starts at a multiple of 8.
        return .{
            .bus = bus,
            .body_at = values.size,
            .values = values,
            .serial = said.serial,
            .signature = head.signature,
        };
    }

    /// The answer to a call.
    pub fn reply(bus: *Bus, call: *const Head, signature: []const u8) Draft {
        assert(call.kind == .call);
        return bus.start(.{
            .kind = .reply,
            .reply_to = call.serial,
            .destination = call.sender,
            .signature = signature,
        });
    }

    /// Says that a call could not be answered, if somebody waits for it.
    pub fn refuse(bus: *Bus, call: *const Head, failure: []const u8) void {
        assert(call.kind == .call);
        if (call.wants_no_reply) return;
        var draft = bus.start(.{
            .kind = .failure,
            .reply_to = call.serial,
            .destination = call.sender,
            .failure = failure,
        });
        // Then it finds out by itself, because nothing comes.
        _ = draft.send() catch return;
    }

    /// For a connection where the app offers nothing. Whoever calls hears so at once, instead of
    /// waiting for an answer until its own limit, and hears that the app is there if it asks.
    pub fn decline(bus: *Bus, message: *const Message) void {
        // What the app itself has to say keeps its room, whoever calls and how often.
        if (bus.is_crowded()) return;
        const is_ping = message.is_call(service ++ ".Peer", "Ping");
        if (!is_ping) return bus.refuse(&message.head, unknown_method);
        if (message.head.wants_no_reply) return;
        var draft = bus.reply(&message.head, "");
        _ = draft.send() catch return;
    }

    const unknown_method = service ++ ".Error.UnknownMethod";

    /// Asks the bus for the signals that match a rule. Of a rule that is wrong nothing is heard.
    pub fn listen(bus: *Bus, rule: []const u8) error{NotSent}!void {
        var draft = bus.start(.{
            .kind = .call,
            .wants_no_reply = true,
            .destination = service,
            .path = "/org/freedesktop/DBus",
            .interface = service,
            .member = "AddMatch",
            .signature = "s",
        });
        draft.values.string(rule);
        _ = try draft.send();
    }

    /// The other side is slow to take what was said. Who answers it waits, so that every answer
    /// has at least half of the buffer.
    pub fn is_crowded(bus: *const Bus) bool {
        return bus.out_end - bus.out_start > bus.out.len / 2;
    }

    /// Gives the socket what it takes now.
    pub fn flush(bus: *Bus) void {
        assert(!bus.is_writing);
        while (bus.state != .closed and bus.out_start < bus.out_end) {
            const files = bus.files[0..bus.files_count];
            const has_file = files.len > 0 and files[0].at == bus.out_start;
            // A file goes with the first byte of its message, so what is before it leaves alone.
            const later = files[@intFromBool(has_file)..];
            const end = if (later.len > 0) later[0].at else bus.out_end;
            const rest = bus.out[bus.out_start..end];
            const file = if (has_file) files[0].descriptor else null;
            const sent = system.send_with(bus.descriptor, rest, file);
            if (sent >= 0) {
                bus.out_start += @intCast(sent);
                if (has_file and sent > 0) bus.forget_file();
                continue;
            }
            switch (std.c.errno(sent)) {
                .INTR => {},
                .AGAIN => return,
                else => return bus.close(),
            }
        }
        bus.out_start = 0;
        bus.out_end = 0;
    }

    /// The other side has its own now.
    fn forget_file(bus: *Bus) void {
        _ = std.c.close(bus.files[0].descriptor);
        bus.files_count -= 1;
        const left = bus.files_count;
        @memmove(bus.files[0..left], bus.files[1..][0..left]);
    }

    // What arrives.

    /// Takes what is there. What `next` gave before is not valid any more.
    pub fn receive(bus: *Bus) void {
        while (bus.state != .closed) {
            const room = bus.room_for_more();
            if (room.len == 0) return;
            const size = system.receive_with(bus.descriptor, room, &bus.came);
            if (size == 0) return bus.close();
            if (size < 0) switch (std.c.errno(size)) {
                .INTR => continue,
                .AGAIN => return,
                else => return bus.close(),
            };
            bus.arrived(@intCast(size));
        }
    }

    /// Where the next bytes go. `arrived` says how many they were.
    pub fn room_for_more(bus: *Bus) []u8 {
        if (bus.in_start > 0) {
            const rest = bus.in[bus.in_start..bus.in_end];
            @memmove(bus.in[0..rest.len], rest);
            bus.in_start = 0;
            bus.in_end = @intCast(rest.len);
        }
        return bus.in[bus.in_end..];
    }

    pub fn arrived(bus: *Bus, count: u32) void {
        assert(bus.in_start == 0);
        const room = bus.in[bus.in_end..];
        const skipped = @min(bus.skipping, count);
        // Only the end of the last message is skipped, so nothing else waits then.
        if (skipped > 0) assert(bus.in_end == 0);
        @memmove(room[0 .. count - skipped], room[skipped..count]);
        bus.skipping -= skipped;
        bus.in_end += count - skipped;
    }

    /// The open file that came with the message that `next` gave last, or null. Whoever takes it
    /// closes it.
    pub fn take_file(bus: *Bus) ?std.c.fd_t {
        defer bus.file = null;
        return bus.file;
    }

    /// Nobody wanted it.
    fn drop_file(bus: *Bus) void {
        if (bus.take_file()) |file| _ = std.c.close(file);
    }

    /// The next message that is for the app, or null until more arrives. Its bytes are valid
    /// until `receive`.
    pub fn next(bus: *Bus) ?Message {
        bus.drop_file();
        while (bus.state == .greeting or bus.state == .greeted) {
            const line = bus.take_line() orelse return null;
            bus.hear_greeting(line);
        }
        while (bus.state == .open) {
            const message = switch (bus.take() orelse return null) {
                .message => |message| message,
                .unknown => {
                    // Nobody knows how many were of that one.
                    bus.came.clear();
                    continue;
                },
                .broken => {
                    bus.close();
                    return null;
                },
            };
            if (message.head.files > 0) {
                bus.drop_file();
                bus.file = bus.came.take(message.head.files);
            }
            // Only the first answer to the greeting is one.
            if (message.head.reply_to != hello_serial or bus.name_size > 0) return message;
            bus.take_name(message) catch bus.close();
        }
        return null;
    }

    fn take_line(bus: *Bus) ?[]const u8 {
        const heard = bus.in[bus.in_start..bus.in_end];
        const end = std.mem.find(u8, heard, "\r\n") orelse {
            if (heard.len > greeting_max) bus.close();
            return null;
        };
        bus.in_start += @intCast(end + 2);
        return heard[0..end];
    }

    fn hear_greeting(bus: *Bus, line: []const u8) void {
        if (bus.state == .greeting) {
            if (!std.mem.startsWith(u8, line, "OK ")) return bus.close();
            bus.state = .greeted;
            return;
        }
        bus.takes_files = std.mem.eql(u8, line, "AGREE_UNIX_FD");
        // Without them everything else goes on.
        if (!bus.takes_files and !std.mem.startsWith(u8, line, "ERROR")) return bus.close();
        bus.state = .open;
    }

    fn take(bus: *Bus) ?envelope.Parsed {
        const heard = bus.in[bus.in_start..bus.in_end];
        if (heard.len < envelope.start_size) return null;
        const sizes = envelope.Sizes.of(heard[0..envelope.start_size]) orelse
            return .broken;
        const is_cut = sizes.whole > bus.in.len;
        // Even who sent it does not fit.
        const is_lost = sizes.head > bus.in.len;
        const kept = if (is_lost) 0 else if (is_cut) sizes.head else sizes.whole;
        if (heard.len < kept) return null;
        const gone: u32 = @min(heard.len, sizes.whole);
        bus.in_start += gone;
        bus.skipping = sizes.whole - gone;
        return if (is_lost) .unknown else envelope.parse(heard[0..kept], sizes);
    }

    fn take_name(bus: *Bus, message: Message) !void {
        if (message.head.kind != .reply) return error.Refused;
        var body = message.body;
        const given = try body.string();
        if (given.len > name_max) return error.TooLong;
        @memcpy(bus.name_bytes[0..given.len], given);
        bus.name_size = @intCast(given.len);
    }

    // The loop of the app.

    pub fn prepare_wait(bus: *Bus, list: *PollList) void {
        bus.flush();
        bus.read_place = null;
        bus.write_place = null;
        if (bus.state == .closed) return;
        // With no room to read, being woken for it would never end. It goes on once somebody took a
        // message, and until then the end of the connection arrives where it waits to write.
        const has_room = bus.in_end - bus.in_start < bus.in.len;
        if (has_room) bus.read_place = list.add(bus.descriptor, .read);
        if (bus.out_end > 0) bus.write_place = list.add(bus.descriptor, .write);
    }

    /// True when `next` may have something.
    pub fn after_wait(bus: *Bus, list: *const PollList) bool {
        if (bus.write_place) |place| if (list.is_ready(place)) bus.flush();
        const place = bus.read_place orelse return false;
        if (!list.is_ready(place)) return false;
        bus.receive();
        return true;
    }
};

fn open_socket(place: *const address_zig.Place) ?std.c.fd_t {
    const descriptor = system.open_socket() orelse return null;
    // A socket of this kind connects at once or not at all.
    if (std.c.connect(descriptor, @ptrCast(&place.socket), place.size) == 0) return descriptor;
    _ = std.c.close(descriptor);
    return null;
}
