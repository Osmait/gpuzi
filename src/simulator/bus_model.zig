//! Messages of D-Bus as the specification describes them, written by code that shares nothing with
//! `platform.Bus` but the letters of the types.

const std = @import("std");
const platform = @import("platform");
const stdx = @import("stdx");
const assert = stdx.assert;

/// Of whole bodies.
pub const bodies = [_][]const u8{
    "",              "s",      "u",       "as",            "a{sv}",
    "(so)",          "a(so)",  "v",       "ybnqiuxtdsogv", "aay",
    "a{oa{sa{sv}}}", "a(iiu)", "ssa{sv}", "yax",           "sv(qd)a{ys}",
};
/// Of what a variant holds.
const singles = [_][]const u8{ "s", "u", "b", "as", "(ii)", "v", "a{sv}", "d", "at" };

const texts = [_][]const u8{ "", "a", "niño", "مرحبا", "color-scheme", "seven b", "👍🏽" };
const paths = [_][]const u8{ "/", "/a", "/org/a11y/atspi/accessible/root", "/a/b_1" };

/// What is written, in the same order for whoever writes it.
const Work = union(enum) { types: []const u8, close: platform.BusWriter.Array };

/// Writes random values of these types with `sink`: our writer or `Encoder`. Returns what they
/// are, to compare with what is read.
pub fn write_values(sink: anytype, signature: []const u8, prng: *stdx.Prng) u64 {
    var hash: std.hash.Wyhash = .init(0);
    var work: [256]Work = undefined;
    work[0] = .{ .types = signature };
    var count: u32 = 1;
    while (count > 0) {
        count -= 1;
        const types = switch (work[count]) {
            .close => |array| {
                sink.close_array(array);
                continue;
            },
            .types => |types| types,
        };
        if (types.len == 0) continue;
        const size = type_size(types);
        work[count] = .{ .types = types[size..] };
        count += 1;
        switch (types[0]) {
            'a' => {
                work[count] = .{ .close = sink.open_array(types[1..size]) };
                count += 1;
                for (0..prng.below(4)) |_| {
                    work[count] = .{ .types = types[1..size] };
                    count += 1;
                }
            },
            '(', '{' => {
                sink.structure();
                work[count] = .{ .types = types[1 .. size - 1] };
                count += 1;
            },
            'v' => {
                // Not one inside another for ever.
                const choice = if (count > 100) 0 else prng.below(singles.len);
                sink.variant(singles[choice]);
                work[count] = .{ .types = singles[choice] };
                count += 1;
            },
            else => |code| write_basic(sink, code, prng, &hash),
        }
    }
    return hash.final();
}

fn write_basic(sink: anytype, code: u8, prng: *stdx.Prng, hash: *std.hash.Wyhash) void {
    const bits = prng.next();
    switch (code) {
        'b' => {
            sink.boolean(bits & 1 == 1);
            add_number(hash, bits & 1);
        },
        's' => {
            const text = texts[bits % texts.len];
            sink.string(text);
            hash.update(text);
        },
        'o' => {
            const path = paths[bits % paths.len];
            sink.path(path);
            hash.update(path);
        },
        'g' => {
            const signature = bodies[bits % bodies.len];
            sink.signature(signature);
            hash.update(signature);
        },
        inline 'y', 'n', 'q', 'i', 'u', 'x', 't', 'd' => |known| {
            const T = NumberOf(known);
            const Bits = @Int(.unsigned, @bitSizeOf(T));
            const cut: Bits = @truncate(bits);
            sink.number(T, @bitCast(cut));
            add_number(hash, cut);
        },
        else => unreachable,
    }
}

fn add_number(hash: *std.hash.Wyhash, bits: u64) void {
    hash.update(std.mem.asBytes(&bits));
}

fn NumberOf(comptime code: u8) type {
    return switch (code) {
        'y' => u8,
        'n' => i16,
        'q' => u16,
        'i' => i32,
        'u' => u32,
        'x' => i64,
        't' => u64,
        'd' => f64,
        else => unreachable,
    };
}

/// The letters of the first type. They are always good ones, so counting brackets is enough.
fn type_size(types: []const u8) u32 {
    var size: u32 = 0;
    while (types[size] == 'a') size += 1;
    var depth: u32 = 0;
    while (true) {
        switch (types[size]) {
            '(', '{' => depth += 1,
            ')', '}' => depth -= 1,
            else => {},
        }
        size += 1;
        if (depth == 0) return size;
    }
}

/// Every value of a message, as `write_values` tells them.
pub fn read_values(body: platform.BusReader) !u64 {
    var hash: std.hash.Wyhash = .init(0);
    var inside: [80]platform.BusReader = undefined;
    inside[0] = body;
    var depth: u32 = 1;
    while (depth > 0) {
        const reader = &inside[depth - 1];
        const next = reader.next_type() orelse {
            depth -= 1;
            continue;
        };
        const opened = switch (next[0]) {
            'a' => try reader.open(.array),
            '(' => try reader.open(.structure),
            '{' => try reader.open(.entry),
            'v' => try reader.open(.variant),
            else => |code| {
                try read_basic(reader, code, &hash);
                continue;
            },
        };
        if (depth == inside.len) return error.TooDeep;
        inside[depth] = opened;
        depth += 1;
    }
    return hash.final();
}

fn read_basic(reader: *platform.BusReader, code: u8, hash: *std.hash.Wyhash) !void {
    switch (code) {
        'b' => add_number(hash, @intFromBool(try reader.boolean())),
        's', 'o', 'g' => {
            const text = try reader.string();
            if (!std.unicode.utf8ValidateSlice(text)) return error.AcceptedBadText;
            hash.update(text);
        },
        inline 'y', 'n', 'q', 'i', 'u', 'x', 't', 'd' => |known| {
            const T = NumberOf(known);
            const Bits = @Int(.unsigned, @bitSizeOf(T));
            add_number(hash, @as(Bits, @bitCast(try reader.number(T))));
        },
        // Which file of those that came with the message. We only send them, so nobody reads it.
        'h' => try reader.skip(),
        else => unreachable,
    }
}

/// Writes a message from its first byte, where the alignment counts from.
pub const Encoder = struct {
    room: []u8,
    size: u32 = 0,
    endian: std.builtin.Endian = .little,

    pub fn number(encoder: *Encoder, comptime T: type, value: T) void {
        const size = @sizeOf(T);
        encoder.pad(size);
        const Bits = @Int(.unsigned, 8 * size);
        const bits: Bits = @bitCast(value);
        for (0..size) |index| {
            const place = if (encoder.endian == .little) index else size - 1 - index;
            encoder.room[encoder.size + place] = @truncate(bits >> @intCast(8 * index));
        }
        encoder.size += size;
    }

    fn pad(encoder: *Encoder, size: u32) void {
        while (encoder.size % size != 0) : (encoder.size += 1) encoder.room[encoder.size] = 0;
    }

    pub fn boolean(encoder: *Encoder, value: bool) void {
        encoder.number(u32, if (value) 1 else 0);
    }

    pub fn string(encoder: *Encoder, bytes: []const u8) void {
        encoder.number(u32, @intCast(bytes.len));
        encoder.letters(bytes);
    }

    pub fn path(encoder: *Encoder, bytes: []const u8) void {
        encoder.string(bytes);
    }

    pub fn signature(encoder: *Encoder, bytes: []const u8) void {
        encoder.number(u8, @intCast(bytes.len));
        encoder.letters(bytes);
    }

    fn letters(encoder: *Encoder, bytes: []const u8) void {
        @memcpy(encoder.room[encoder.size..][0..bytes.len], bytes);
        encoder.size += @intCast(bytes.len);
        encoder.number(u8, 0);
    }

    pub fn variant(encoder: *Encoder, held: []const u8) void {
        encoder.signature(held);
    }

    pub fn structure(encoder: *Encoder) void {
        encoder.pad(8);
    }

    pub fn open_array(encoder: *Encoder, element: []const u8) platform.BusWriter.Array {
        encoder.number(u32, 0);
        const size_at = encoder.size - 4;
        switch (element[0]) {
            '(', '{', 'x', 't', 'd' => encoder.pad(8),
            else => {},
        }
        return .{ .size_at = size_at, .start = encoder.size };
    }

    pub fn close_array(encoder: *Encoder, array: platform.BusWriter.Array) void {
        encoder.write_size(array.size_at, encoder.size - array.start);
    }

    pub fn write_size(encoder: *Encoder, at: u32, size: u32) void {
        const end = encoder.size;
        encoder.size = at;
        encoder.number(u32, size);
        encoder.size = end;
    }

    /// The fields in the order of their numbers.
    pub fn head(encoder: *Encoder, said: *const platform.BusHead) void {
        assert(encoder.size == 0);
        encoder.number(u8, if (encoder.endian == .little) 'l' else 'B');
        encoder.number(u8, @backingInt(said.kind));
        encoder.number(u8, if (said.wants_no_reply) 1 else 0);
        encoder.number(u8, 1);
        encoder.number(u32, 0);
        encoder.number(u32, said.serial);
        const fields = encoder.open_array("(yv)");
        const strings = [_][]const u8{
            said.path,        said.interface, said.member, said.failure, "",
            said.destination, said.sender,
        };
        for (strings, 1..) |value, number_of_field| {
            if (number_of_field == 5 and said.reply_to != 0) {
                encoder.structure();
                encoder.number(u8, 5);
                encoder.variant("u");
                encoder.number(u32, said.reply_to);
            }
            if (value.len == 0) continue;
            encoder.structure();
            encoder.number(u8, @intCast(number_of_field));
            encoder.variant(if (number_of_field == 1) "o" else "s");
            encoder.string(value);
        }
        if (said.signature.len > 0) {
            encoder.structure();
            encoder.number(u8, 8);
            encoder.variant("g");
            encoder.signature(said.signature);
        }
        encoder.close_array(fields);
        encoder.pad(8);
    }
};
