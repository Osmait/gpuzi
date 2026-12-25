//! A whole message of D-Bus: what it is about, who sent it, and its values.

const std = @import("std");
const stdx = @import("stdx");
const Reader = @import("reader.zig").Reader;
const Writer = @import("writer.zig").Writer;
const signature_zig = @import("signature.zig");
const assert = stdx.assert;

/// Nobody may send more than this.
pub const size_max = 128 << 20;
/// With these it is known how long the message is.
pub const start_size = 16;

pub const Kind = enum(u8) { call = 1, reply = 2, failure = 3, signal = 4 };

/// Of a call that waits for its answer. Other numbers of a desktop, such as the one of a notice,
/// do not compile in its place. In a `Head` it is a plain number, as it comes and goes.
pub const Serial = enum(u32) { _ };

/// Empty is that it does not say it.
pub const Head = struct {
    kind: Kind,
    /// Of a call that nobody waits for.
    wants_no_reply: bool = false,
    serial: u32 = 0,
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
    /// The name of what went wrong.
    failure: []const u8 = "",
    /// The serial of the call that it answers.
    reply_to: u32 = 0,
    destination: []const u8 = "",
    sender: []const u8 = "",
    signature: []const u8 = "",
    /// How many open files go with it.
    files: u32 = 0,

    /// Whether it is the answer to a call. Null for one that waits for none.
    pub fn answers(head: *const Head, call: ?Serial) bool {
        const serial = call orelse return false;
        return head.reply_to == @backingInt(serial);
    }

    fn is_whole(head: *const Head) bool {
        if (head.serial == 0) return false;
        return switch (head.kind) {
            .call => head.path.len > 0 and head.member.len > 0,
            .signal => head.path.len > 0 and head.member.len > 0 and head.interface.len > 0,
            .reply => head.reply_to != 0,
            .failure => head.reply_to != 0 and head.failure.len > 0,
        };
    }
};

pub const Message = struct {
    head: Head,
    body: Reader,
    /// It was too long to be kept, so there is nothing in `body`.
    is_cut: bool = false,

    pub fn is_call(message: *const Message, interface: []const u8, member: []const u8) bool {
        return message.is_about(.call, interface, member);
    }

    pub fn is_signal(message: *const Message, interface: []const u8, member: []const u8) bool {
        return message.is_about(.signal, interface, member);
    }

    fn is_about(
        message: *const Message,
        kind: Kind,
        interface: []const u8,
        member: []const u8,
    ) bool {
        const head = &message.head;
        return head.kind == kind and std.mem.eql(u8, head.member, member) and
            std.mem.eql(u8, head.interface, interface);
    }
};

const Field = enum(u8) {
    path = 1,
    interface = 2,
    member = 3,
    failure = 4,
    reply_to = 5,
    destination = 6,
    sender = 7,
    signature = 8,
    files = 9,
    _,

    fn code(comptime field: Field) []const u8 {
        return switch (field) {
            .path => "o",
            .reply_to, .files => "u",
            .signature => "g",
            else => "s",
        };
    }
};

/// How long the parts of a message are, from its first bytes.
pub const Sizes = struct {
    /// With what is left empty before the body.
    head: u32,
    whole: u32,
    endian: std.builtin.Endian,

    /// Null when it is no message, and then nothing that follows can be understood.
    pub fn of(start: *const [start_size]u8) ?Sizes {
        const endian: std.builtin.Endian = switch (start[0]) {
            'l' => .little,
            'B' => .big,
            else => return null,
        };
        if (start[1] == 0 or start[3] != 1) return null;
        const body = std.mem.readInt(u32, start[4..8], endian);
        const fields = std.mem.readInt(u32, start[12..16], endian);
        if (body > size_max or fields > size_max) return null;
        const head = std.mem.alignForward(u32, start_size + fields, 8);
        if (head + body > size_max) return null;
        return .{ .head = head, .whole = head + body, .endian = endian };
    }
};

/// What `parse` finds in bytes that are as long as they say.
pub const Parsed = union(enum) {
    message: Message,
    /// Of a kind that we do not know. It has to be let go.
    unknown,
    /// Who sends this is not to be listened to any more.
    broken,
};

/// `bytes` are the whole message, or only its head when the rest was too long to be kept.
pub fn parse(bytes: []const u8, sizes: Sizes) Parsed {
    assert(bytes.len == sizes.whole or bytes.len == sizes.head);
    // The last bytes are only there so that the body starts in its place.
    const fields = std.mem.readInt(u32, bytes[12..16], sizes.endian);
    for (bytes[start_size + fields .. sizes.head]) |byte| if (byte != 0) return .broken;
    const written = bytes[0 .. start_size + fields];
    var reader = Reader.init(written, "yyyyuua(yv)", sizes.endian) orelse return .broken;
    // Their types were just looked at, so only the fields can be of another one.
    const head = parse_head(&reader) catch return .broken;
    const found = head orelse return .unknown;
    if (!found.is_whole()) return .broken;
    const is_cut = bytes.len < sizes.whole;
    const body = bytes[sizes.head..];
    const values = Reader.init(body, if (is_cut) "" else found.signature, sizes.endian) orelse
        return .broken;
    return .{ .message = .{ .head = found, .body = values, .is_cut = is_cut } };
}

fn parse_head(reader: *Reader) Reader.Error!?Head {
    _ = try reader.number(u8);
    const kind = std.enums.fromInt(Kind, try reader.number(u8)) orelse return null;
    const flags = try reader.number(u8);
    _ = try reader.number(u8);
    _ = try reader.number(u32);
    var head: Head = .{
        .kind = kind,
        .wants_no_reply = flags & 1 != 0,
        .serial = try reader.number(u32),
    };
    var fields = try reader.open(.array);
    while (fields.has_more()) {
        var pair = try fields.open(.structure);
        const field: Field = @fromBackingInt(try pair.number(u8));
        var value = try pair.open(.variant);
        switch (field) {
            .reply_to => head.reply_to = try value.number(u32),
            .files => head.files = try value.number(u32),
            inline .path,
            .interface,
            .member,
            .failure,
            .destination,
            .sender,
            .signature,
            => |known| {
                const code = value.next_type() orelse return error.UnexpectedType;
                if (!std.mem.eql(u8, code, comptime known.code())) return error.UnexpectedType;
                @field(head, @tagName(known)) = try value.string();
            },
            // Something from after we were written.
            _ => {},
        }
    }
    return head;
}

/// Everything until the body. Its size is not known yet: `finish` writes it.
pub fn write_head(writer: *Writer, head: *const Head) void {
    assert(writer.size == 0);
    assert(head.is_whole());
    writer.number(u8, 'l');
    writer.number(u8, @backingInt(head.kind));
    writer.number(u8, @intFromBool(head.wants_no_reply));
    writer.number(u8, 1);
    writer.number(u32, 0);
    writer.number(u32, head.serial);
    const fields = writer.open_array("(yv)");
    inline for (comptime std.enums.values(Field)) |field| {
        const value = @field(head, @tagName(field));
        const is_number = field == .reply_to or field == .files;
        const is_said = if (is_number) value != 0 else value.len > 0;
        if (is_said) {
            writer.structure();
            writer.number(u8, @backingInt(field));
            writer.variant(comptime field.code());
            switch (field) {
                .reply_to, .files => writer.number(u32, value),
                .path => writer.path(value),
                .signature => writer.signature(value),
                else => writer.string(value),
            }
        }
    }
    writer.close_array(fields);
    writer.align_to(8);
}

/// The message with its size in it, or null when it did not fit.
pub fn finish(writer: *Writer, body_at: u32, signature: []const u8) ?[]const u8 {
    if (writer.is_full) return null;
    const body = writer.room[body_at..writer.size];
    // What we write is held to the same rules as what we read.
    assert(Reader.init(body, signature, .little) != null);
    std.mem.writeInt(u32, writer.room[4..8], @intCast(body.len), .little);
    return writer.room[0..writer.size];
}
