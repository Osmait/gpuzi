//! Reads the values of a message of D-Bus. The other side is not trusted: `walk` looks at every
//! byte of a message before anybody reads it, and after that only a type may be another one.

const std = @import("std");
const stdx = @import("stdx");
const signature_zig = @import("signature.zig");
const assert = stdx.assert;

/// Arrays, structs and variants, one inside another.
const depth_max = 64;
const array_size_max = 64 << 20;

pub const Reader = struct {
    /// From where the alignment counts: the start of the message, or of its body.
    bytes: []const u8,
    at: u32 = 0,
    end: u32,
    /// The types of what is left. In an array, of what is left of this element.
    rest: []const u8,
    /// Only of an array: the type of each one.
    element: []const u8 = "",
    endian: std.builtin.Endian,

    pub const Error = error{
        /// It is a good message, and not what was expected in it.
        UnexpectedType,
    };

    /// Null when the bytes are not values of these types.
    pub fn init(bytes: []const u8, signature: []const u8, endian: std.builtin.Endian) ?Reader {
        assert(signature_zig.is_valid(signature));
        const reader: Reader = .{
            .bytes = bytes,
            .end = @intCast(bytes.len),
            .rest = signature,
            .endian = endian,
        };
        const end = walk(reader, signature) orelse return null;
        return if (end == bytes.len) reader else null;
    }

    /// Whether there is one more value, or one more element of the array.
    pub fn has_more(reader: *const Reader) bool {
        if (reader.rest.len > 0) return reader.element.len == 0 or reader.at < reader.end;
        return reader.element.len > 0 and reader.at < reader.end;
    }

    /// The letters of the next value.
    pub fn next_type(reader: *const Reader) ?[]const u8 {
        if (!reader.has_more()) return null;
        const from = if (reader.rest.len > 0) reader.rest else reader.element;
        return signature_zig.next(from).?;
    }

    /// Goes behind the next value, and says where it started and what it is.
    fn pass(reader: *Reader) Error!struct { at: u32, type: []const u8 } {
        const code = reader.next_type() orelse return error.UnexpectedType;
        const from = if (reader.rest.len > 0) reader.rest else reader.element;
        const start = std.mem.alignForward(u32, reader.at, signature_zig.alignment(code[0]));
        reader.at = walk(reader.*, code).?;
        reader.rest = from[code.len..];
        return .{ .at = start, .type = code };
    }

    pub fn skip(reader: *Reader) Error!void {
        _ = try reader.pass();
    }

    pub fn number(reader: *Reader, comptime T: type) Error!T {
        const code = comptime code_of(T);
        const next = reader.next_type() orelse return error.UnexpectedType;
        if (next[0] != code) return error.UnexpectedType;
        const found = try reader.pass();
        return read(T, reader.bytes, found.at, reader.endian);
    }

    pub fn boolean(reader: *Reader) Error!bool {
        const next = reader.next_type() orelse return error.UnexpectedType;
        if (next[0] != 'b') return error.UnexpectedType;
        const found = try reader.pass();
        return read(u32, reader.bytes, found.at, reader.endian) == 1;
    }

    /// Also the path of an object, or a signature. The bytes are the ones of the message.
    pub fn string(reader: *Reader) Error![]const u8 {
        const next = reader.next_type() orelse return error.UnexpectedType;
        if (std.mem.findScalar(u8, "sog", next[0]) == null) return error.UnexpectedType;
        const found = try reader.pass();
        if (found.type[0] == 'g') {
            return reader.bytes[found.at + 1 ..][0..reader.bytes[found.at]];
        }
        const size = read(u32, reader.bytes, found.at, reader.endian);
        return reader.bytes[found.at + 4 ..][0..size];
    }

    /// What is inside the next value, which has to be an array, a struct, an entry of a
    /// dictionary or a variant.
    pub fn open(reader: *Reader, kind: enum(u8) {
        array = 'a',
        structure = '(',
        entry = '{',
        variant = 'v',
    }) Error!Reader {
        const next = reader.next_type() orelse return error.UnexpectedType;
        if (next[0] != @backingInt(kind)) return error.UnexpectedType;
        const found = try reader.pass();
        var inside = reader.*;
        inside.element = "";
        inside.at = found.at;
        inside.end = reader.at;
        switch (kind) {
            .array => {
                inside.element = found.type[1..];
                inside.rest = "";
                const first_at = signature_zig.alignment(inside.element[0]);
                inside.at = std.mem.alignForward(u32, found.at + 4, first_at);
            },
            .structure, .entry => inside.rest = found.type[1 .. found.type.len - 1],
            .variant => {
                const size = reader.bytes[found.at];
                inside.rest = reader.bytes[found.at + 1 ..][0..size];
                inside.at = found.at + 2 + size;
            },
        }
        return inside;
    }
};

pub fn code_of(comptime T: type) u8 {
    return switch (T) {
        u8 => 'y',
        i16 => 'n',
        u16 => 'q',
        i32 => 'i',
        u32 => 'u',
        i64 => 'x',
        u64 => 't',
        f64 => 'd',
        else => @compileError("not a number of D-Bus"),
    };
}

fn read(comptime T: type, bytes: []const u8, at: u32, endian: std.builtin.Endian) T {
    const size = @sizeOf(T);
    if (T == f64) return @bitCast(std.mem.readInt(u64, bytes[at..][0..8], endian));
    return std.mem.readInt(T, bytes[at..][0..size], endian);
}

/// Where the values of these types end, or null when something in them is not as it has to be.
fn walk(reader: Reader, signature: []const u8) ?u32 {
    const Level = struct { rest: []const u8, element: []const u8 = "", end: u32 };
    var levels: [depth_max + 1]Level = undefined;
    levels[0] = .{ .rest = signature, .end = reader.end };
    var depth: u32 = 1;
    var walker: Walker = .{ .bytes = reader.bytes, .at = reader.at, .endian = reader.endian };
    while (depth > 0) {
        const level = &levels[depth - 1];
        if (level.rest.len == 0) {
            if (level.element.len > 0 and walker.at < level.end) {
                level.rest = level.element;
                continue;
            }
            if (level.element.len > 0) assert(walker.at == level.end);
            depth -= 1;
            continue;
        }
        const code = signature_zig.next(level.rest).?;
        level.rest = level.rest[code.len..];
        walker.end = level.end;
        if (!walker.skip_to(signature_zig.alignment(code[0]))) return null;
        const inside: Level = switch (code[0]) {
            'a' => array: {
                const size = walker.take(u32) orelse return null;
                if (size > array_size_max) return null;
                // This does not count in the size.
                if (!walker.skip_to(signature_zig.alignment(code[1]))) return null;
                if (size > walker.end - walker.at) return null;
                break :array .{ .rest = "", .element = code[1..], .end = walker.at + size };
            },
            '(', '{' => .{ .rest = code[1 .. code.len - 1], .end = level.end },
            'v' => variant: {
                const held = walker.signature() orelse return null;
                const only = signature_zig.first(held) orelse return null;
                if (only.len != held.len) return null;
                break :variant .{ .rest = held, .end = level.end };
            },
            else => {
                if (!walker.pass_basic(code[0])) return null;
                continue;
            },
        };
        if (depth == levels.len) return null;
        levels[depth] = inside;
        depth += 1;
    }
    return walker.at;
}

const Walker = struct {
    bytes: []const u8,
    at: u32,
    end: u32 = 0,
    endian: std.builtin.Endian,

    fn skip_to(walker: *Walker, alignment: u32) bool {
        const at = std.mem.alignForward(u32, walker.at, alignment);
        if (at > walker.end) return false;
        for (walker.bytes[walker.at..at]) |byte| if (byte != 0) return false;
        walker.at = at;
        return true;
    }

    fn take(walker: *Walker, comptime T: type) ?T {
        if (walker.end - walker.at < @sizeOf(T)) return null;
        defer walker.at += @sizeOf(T);
        return read(T, walker.bytes, walker.at, walker.endian);
    }

    /// So many bytes, and a zero after them that does not count.
    fn letters(walker: *Walker, size: u32) ?[]const u8 {
        if (size >= walker.end - walker.at) return null;
        const written = walker.bytes[walker.at..][0..size];
        if (walker.bytes[walker.at + size] != 0) return null;
        walker.at += size + 1;
        return written;
    }

    fn signature(walker: *Walker) ?[]const u8 {
        const size = walker.take(u8) orelse return null;
        const written = walker.letters(size) orelse return null;
        return if (signature_zig.is_valid(written)) written else null;
    }

    fn pass_basic(walker: *Walker, code: u8) bool {
        switch (code) {
            'y' => return walker.take(u8) != null,
            'n', 'q' => return walker.take(u16) != null,
            'i', 'u', 'h' => return walker.take(u32) != null,
            'x', 't', 'd' => return walker.take(u64) != null,
            'b' => return (walker.take(u32) orelse return false) <= 1,
            'g' => return walker.signature() != null,
            's', 'o' => {
                const size = walker.take(u32) orelse return false;
                const written = walker.letters(size) orelse return false;
                if (code == 'o') return is_path(written);
                if (std.mem.findScalar(u8, written, 0) != null) return false;
                return std.unicode.utf8ValidateSlice(written);
            },
            else => unreachable,
        }
    }
};

/// Such as `/org/a11y/atspi/accessible/root`.
pub fn is_path(bytes: []const u8) bool {
    if (bytes.len == 0 or bytes[0] != '/') return false;
    if (bytes.len == 1) return true;
    var before: u8 = 0;
    for (bytes) |byte| {
        const is_letter = std.ascii.isAlphanumeric(byte) or byte == '_';
        if (!is_letter and (byte != '/' or before == '/')) return false;
        before = byte;
    }
    return before != '/';
}
