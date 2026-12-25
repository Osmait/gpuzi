//! What a screen reader would find in a window, written as text: for a test that compares it with
//! a file, for a script, and for who looks at an app without a screen.

const std = @import("std");
const core = @import("core");
const stdx = @import("stdx");
const Access = core.Access;
const Reading = core.Reading;
const Thing = core.Thing;

pub const TreeOptions = struct {
    /// Where each thing is and what it measures, in whole units of the app. Texts are not as wide
    /// in every computer, unless the app brings its fonts.
    has_places: bool = false,
};

/// Longer names are cut.
const name_bytes_max = 1024;

/// A line for each thing, with two spaces for each one that it is in. The order and the words are
/// the same in every run. What is written in a private field is not told.
pub fn write_tree(reading: *const Reading, writer: *std.Io.Writer, options: TreeOptions) !void {
    var things = reading.things();
    while (things.next()) |thing| {
        var around = reading.parent(thing);
        while (around) |outer| : (around = reading.parent(outer)) try writer.writeAll("  ");
        try write_thing(reading, thing, writer, options);
        try writer.writeByte('\n');
    }
}

fn write_thing(
    reading: *const Reading,
    thing: Thing,
    writer: *std.Io.Writer,
    options: TreeOptions,
) !void {
    const access = reading.access(thing);
    try writer.writeAll(@tagName(access.role));
    var room: [name_bytes_max]u8 = undefined;
    const name = reading.name(thing, &room);
    if (name.len > 0) try write_quoted(writer, " ", name);
    if (options.has_places) {
        const box = reading.bounds(thing);
        try writer.print(" at {d:.0},{d:.0}", .{ box.x, box.y });
        try writer.print(" {d:.0}x{d:.0}", .{ box.width, box.height });
    }
    if (access.role.is_written_in()) {
        if (reading.written(thing)) |written| {
            try write_quoted(writer, " holds ", written.bytes);
        } else if (reading.is_private(thing)) try writer.writeAll(" private");
    }
    if (access.value) |value| if (value.text.len > 0)
        try write_quoted(writer, " value ", value.text)
    else
        try writer.print(" value {d} of {d} to {d}", .{ value.now, value.min, value.max });
    try write_place(writer, access);
    try write_states(writer, access.states);
}

/// An app may say any number, and the last one of its type has none after it.
fn write_place(writer: *std.Io.Writer, access: Access) !void {
    if (access.row) |row| {
        try writer.print(" row {d} of {d}", .{ @as(u64, row.index) + 1, row.count });
    }
    if (access.cell) |cell| {
        try writer.print(" cell {d},{d}", .{ @as(u64, cell.row) + 1, @as(u64, cell.column) + 1 });
    }
    if (access.level > 0) try writer.print(" level {d}", .{access.level});
}

fn write_states(writer: *std.Io.Writer, states: @FieldType(Access, "states")) !void {
    const told = [_]struct { bool, []const u8 }{
        .{ states.has_focus, " focused" },
        .{ states.is_disabled, " disabled" },
        .{ states.is_checked, " checked" },
        .{ states.is_mixed, " mixed" },
        .{ states.is_chosen, " chosen" },
        .{ states.is_open, " open" },
        .{ states.can_open and !states.is_open, " closed" },
        .{ states.is_busy, " busy" },
        .{ states.is_required, " required" },
        .{ states.is_wrong, " wrong" },
        .{ states.is_read_only, " read-only" },
        .{ states.is_multiple, " multiple" },
        .{ !states.is_seen, " unseen" },
    };
    for (told) |each| if (each[0]) try writer.writeAll(each[1]);
}

/// A name may have anything in it, and a line is one thing.
/// What comes out is always text, also when what an app says is not.
fn write_quoted(writer: *std.Io.Writer, before: []const u8, bytes: []const u8) !void {
    try writer.writeAll(before);
    try writer.writeByte('"');
    var letters: stdx.Letters = .{ .bytes = bytes };
    while (letters.next()) |letter| {
        const byte = bytes[letter.offset];
        const is_alone = letters.at - letter.offset == 1;
        if (!is_alone) {
            try writer.writeAll(letter.bytes);
        } else switch (byte) {
            '"', '\\' => try writer.print("\\{c}", .{byte}),
            '\n' => try writer.writeAll("\\n"),
            // Also the ones that are part of no letter.
            0...9, 11...31, 127...255 => try writer.print("\\x{x:0>2}", .{byte}),
            else => try writer.writeByte(byte),
        }
    }
    try writer.writeByte('"');
}

test "reading_text: bytes that are not text are written as what they are" {
    var room: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&room);
    try write_quoted(&writer, "", "é\xff\xe6\xbc\"\n\x00\u{FFFD}z");
    const expected = "\"é\\xff\\xe6\\xbc\\\"\\n\\x00\u{FFFD}z\"";
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "reading_text: the last number that a row or a cell may have is written too" {
    const last = std.math.maxInt(u32);
    var room: [96]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&room);
    try write_place(&writer, .{
        .role = .list_item,
        .row = .{ .index = last, .count = last },
        .cell = .{ .row = last, .column = 0 },
    });
    const expected = " row 4294967296 of 4294967295 cell 4294967296,1";
    try std.testing.expectEqualStrings(expected, writer.buffered());
}
