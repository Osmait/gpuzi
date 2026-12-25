//! The values that PipeWire is spoken to with: a size, a type and the bytes, one inside of the
//! other. Only the few kinds that a picture of a screen needs.

const std = @import("std");
const assert = @import("stdx").assert;

pub const Type = enum(u32) {
    id = 3,
    int = 4,
    rectangle = 10,
    fraction = 11,
    object = 15,
    choice = 19,
    _,
};
pub const Object = enum(u32) { format = 0x40003, buffers = 0x40004, meta = 0x40005 };
/// What an object is about.
pub const Param = enum(u32) { formats = 3, format = 4, buffers = 5, meta = 6, _ };
pub const Choice = enum(u32) { none = 0, range = 1, one_of = 3, flags = 4 };

pub const Key = struct {
    pub const media = 1;
    pub const submedia = 2;
    pub const pixels = 0x20001;
    pub const size = 0x20003;
    pub const rate = 0x20004;
    pub const buffers_count = 1;
    pub const buffers_memory = 6;
    pub const meta_kind = 1;
    pub const meta_size = 2;
};

const head_size = 8;

pub const Writer = struct {
    bytes: [512]u8 align(8) = undefined,
    size: u32 = 0,

    /// One object for each writer.
    pub fn start(writer: *Writer, object: Object, about: Param) void {
        assert(writer.size == 0);
        writer.put(&.{ 0, @backingInt(Type.object), @backingInt(object), @backingInt(about) });
    }

    pub fn finish(writer: *Writer) *const anyopaque {
        writer.bytes[0..4].* = @bitCast(writer.size - head_size);
        return &writer.bytes;
    }

    /// Every kind here is made of numbers of 32 bits.
    pub fn value(writer: *Writer, key: u32, kind: Type, numbers: []const u32) void {
        writer.put(&.{ key, 0, bytes_of(numbers), @backingInt(kind) });
        writer.put(numbers);
        writer.fill();
    }

    /// The first of the values is the one that is liked most. `each` is how many numbers one has.
    pub fn choice(
        writer: *Writer,
        key: u32,
        how: Choice,
        kind: Type,
        each: u32,
        numbers: []const u32,
    ) void {
        assert(numbers.len % each == 0);
        writer.put(&.{ key, 0, 16 + bytes_of(numbers), @backingInt(Type.choice) });
        writer.put(&.{ @backingInt(how), 0, each * 4, @backingInt(kind) });
        writer.put(numbers);
        writer.fill();
    }

    fn put(writer: *Writer, numbers: []const u32) void {
        const bytes = std.mem.sliceAsBytes(numbers);
        @memcpy(writer.bytes[writer.size..][0..bytes.len], bytes);
        writer.size += @intCast(bytes.len);
    }

    fn fill(writer: *Writer) void {
        if (writer.size % 8 != 0) writer.put(&.{0});
    }

    fn bytes_of(numbers: []const u32) u32 {
        return @intCast(numbers.len * 4);
    }
};

/// Of an object, where any size may be wrong.
pub const Reader = struct {
    rest: []const u8,

    pub fn init(bytes: []const u8, object: Object) ?Reader {
        if (bytes.len < 16) return null;
        if (number_at(bytes, 4) != @backingInt(Type.object)) return null;
        if (number_at(bytes, 8) != @backingInt(object)) return null;
        const size = number_at(bytes, 0);
        if (size < 8 or size > bytes.len - head_size) return null;
        return .{ .rest = bytes[16 .. head_size + size] };
    }

    pub const Property = struct {
        key: u32,
        /// The first two numbers of the value, or of the first one of a choice.
        numbers: [2]u32,
    };

    pub fn next(reader: *Reader) ?Property {
        const rest = reader.rest;
        if (rest.len < 16) return null;
        const size = number_at(rest, 8);
        if (size > rest.len - 16) return null;
        const is_choice = number_at(rest, 12) == @backingInt(Type.choice);
        const value = rest[16..][0..size];
        const held = if (!is_choice) value else if (value.len >= 16) value[16..] else return null;
        const whole = std.mem.alignForward(usize, 16 + @as(usize, size), 8);
        reader.rest = rest[@min(whole, rest.len)..];
        return .{ .key = number_at(rest, 0), .numbers = .{
            if (held.len >= 4) number_at(held, 0) else 0,
            if (held.len >= 8) number_at(held, 4) else 0,
        } };
    }
};

fn number_at(bytes: []const u8, at: usize) u32 {
    return @bitCast(bytes[at..][0..4].*);
}

test "pod: what is written is read again, and a wrong size ends it" {
    const expect_equal = std.testing.expectEqual;
    var writer: Writer = .{};
    writer.start(.format, .format);
    writer.value(Key.media, .id, &.{2});
    writer.choice(Key.pixels, .one_of, .id, 1, &.{ 8, 8, 12, 7 });
    writer.value(Key.size, .rectangle, &.{ 640, 480 });
    _ = writer.finish();
    try expect_equal(0, writer.size % 8);
    var reader = Reader.init(writer.bytes[0..writer.size], .format).?;
    try expect_equal(Reader.Property{ .key = Key.media, .numbers = .{ 2, 0 } }, reader.next().?);
    try expect_equal(8, reader.next().?.numbers[0]);
    try expect_equal(Reader.Property{ .key = Key.size, .numbers = .{ 640, 480 } }, reader.next().?);
    try expect_equal(null, reader.next());
    try expect_equal(null, Reader.init(writer.bytes[0..writer.size], .meta));
    // Every byte may be wrong, and nothing outside is read.
    var prng: std.Random.DefaultPrng = .init(3);
    for (0..20_000) |_| {
        var broken: [512]u8 align(8) = writer.bytes;
        broken[prng.random().uintLessThan(u32, writer.size)] = prng.random().int(u8);
        const size = prng.random().uintAtMost(u32, writer.size);
        var damaged = Reader.init(broken[0..size], .format) orelse continue;
        for (0..64) |_| if (damaged.next() == null) break;
    }
}
