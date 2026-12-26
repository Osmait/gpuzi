//! Writes the values of a message of D-Bus, one after another, in memory that somebody gives.
//! Without room for all of it nothing is sent, and `is_full` says so once, at the end.

const std = @import("std");
const stdx = @import("stdx");
const code_of = @import("reader.zig").code_of;
const is_path = @import("reader.zig").is_path;
const signature_zig = @import("signature.zig");
const assert = stdx.assert;

pub const Writer = struct {
    room: []u8,
    size: u32 = 0,
    is_full: bool = false,

    /// An array that is open. What is written until `close_array` is in it.
    pub const Array = struct { size_at: u32, start: u32 };

    fn add(writer: *Writer, size: u32) ?[]u8 {
        if (writer.is_full or writer.room.len - writer.size < size) {
            writer.is_full = true;
            return null;
        }
        defer writer.size += size;
        return writer.room[writer.size..][0..size];
    }

    pub fn align_to(writer: *Writer, alignment: u32) void {
        const more = std.mem.alignForward(u32, writer.size, alignment) - writer.size;
        @memset(writer.add(more) orelse return, 0);
    }

    pub fn number(writer: *Writer, comptime T: type, value: T) void {
        const size = @sizeOf(T);
        comptime assert(signature_zig.alignment(code_of(T)) == size);
        writer.align_to(size);
        const room = writer.add(size) orelse return;
        const Bits = @Int(.unsigned, 8 * size);
        std.mem.writeInt(Bits, room[0..size], @bitCast(value), .little);
    }

    pub fn boolean(writer: *Writer, value: bool) void {
        writer.number(u32, @intFromBool(value));
    }

    /// Bytes that are not text would close the connection, so they are never sent.
    pub fn string(writer: *Writer, bytes: []const u8) void {
        assert(std.unicode.utf8ValidateSlice(bytes));
        assert(std.mem.findScalar(u8, bytes, 0) == null);
        writer.number(u32, @intCast(bytes.len));
        @memcpy(writer.add(@intCast(bytes.len)) orelse return, bytes);
        writer.number(u8, 0);
    }

    /// Bytes of the app, which may be no text: what is none is written as the sign for that.
    pub fn text(writer: *Writer, bytes: []const u8) void {
        writer.text_with(bytes, "");
    }

    /// The same, for who reads one of these letters as a sign when it is alone.
    pub fn text_with(writer: *Writer, bytes: []const u8, doubled: []const u8) void {
        writer.number(u32, 0);
        // There may be no place for the size, and it is written last.
        if (writer.is_full) return;
        const start = writer.size;
        var letters: stdx.Letters = .{ .bytes = bytes };
        while (letters.next()) |letter| {
            const is_sign = std.mem.find(u8, doubled, letter.bytes) != null;
            for (0..if (is_sign) 2 else 1) |_| {
                @memcpy(writer.add(@intCast(letter.bytes.len)) orelse return, letter.bytes);
            }
        }
        std.mem.writeInt(u32, writer.room[start - 4 ..][0..4], writer.size - start, .little);
        writer.number(u8, 0);
    }

    /// The first of the files that go with the message, which are not in its bytes.
    pub fn file(writer: *Writer) void {
        writer.number(u32, 0);
    }

    pub fn path(writer: *Writer, bytes: []const u8) void {
        assert(is_path(bytes));
        writer.string(bytes);
    }

    pub fn signature(writer: *Writer, bytes: []const u8) void {
        assert(signature_zig.is_valid(bytes));
        writer.number(u8, @intCast(bytes.len));
        @memcpy(writer.add(@intCast(bytes.len)) orelse return, bytes);
        writer.number(u8, 0);
    }

    /// The value comes after it, and has to be of this type.
    pub fn variant(writer: *Writer, held: []const u8) void {
        assert(signature_zig.first(held).?.len == held.len);
        writer.signature(held);
    }

    /// A struct, or an entry of a dictionary. Nothing closes it.
    pub fn structure(writer: *Writer) void {
        writer.align_to(8);
    }

    pub fn open_array(writer: *Writer, element: []const u8) Array {
        assert(signature_zig.next(element).?.len == element.len);
        writer.number(u32, 0);
        const size_at = writer.size -| 4;
        writer.align_to(signature_zig.alignment(element[0]));
        return .{ .size_at = size_at, .start = writer.size };
    }

    pub fn close_array(writer: *Writer, array: Array) void {
        if (writer.is_full) return;
        const size = writer.size - array.start;
        std.mem.writeInt(u32, writer.room[array.size_at..][0..4], size, .little);
    }

    /// An entry of `a{sv}` with a string or a yes or no, which is what most options are.
    pub fn option(writer: *Writer, name: []const u8, value: union(enum) {
        string: []const u8,
        boolean: bool,
        number: u32,
    }) void {
        writer.structure();
        writer.string(name);
        switch (value) {
            .string => |bytes| {
                writer.variant("s");
                writer.string(bytes);
            },
            .boolean => |yes| {
                writer.variant("b");
                writer.boolean(yes);
            },
            .number => |number_given| {
                writer.variant("u");
                writer.number(u32, number_given);
            },
        }
    }
};
