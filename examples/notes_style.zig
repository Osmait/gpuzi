//! How a note looks: a few marks of Markdown, which stay where they were written and change what is
//! between them. It is worked out from the text alone each time that the note changes.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Part = gpuzi.Text.Part;

/// The families of the app, by their position.
pub const families: []const gpuzi.FontFamily = &.{
    .{ .name = "sans" },
    .{ .name = "sans", .weight = 700 },
    .{ .name = "sans", .is_italic = true },
    .{ .name = "monospace" },
};
const bold = 1;
const italic = 2;
const mono = 3;

const quiet: gpuzi.Color = .{ .red = 108, .green = 112, .blue = 134 };
const title: gpuzi.Color = .{ .red = 137, .green = 180, .blue = 250 };
const link: gpuzi.Color = .{ .red = 116, .green = 199, .blue = 236 };
const code: gpuzi.Color = .{ .red = 166, .green = 227, .blue = 161 };
const strong: gpuzi.Color = .{ .red = 250, .green = 179, .blue = 135 };
const slanted: gpuzi.Color = .{ .red = 245, .green = 194, .blue = 231 };
const behind_code: gpuzi.Color = .{ .red = 49, .green = 50, .blue = 68 };

const Mark = struct { bytes: []const u8, look: Part };

/// What is around some words, with how they look.
const marks = [_]Mark{
    .{ .bytes = "**", .look = look(.{ .family = bold, .color = strong }) },
    .{ .bytes = "~~", .look = look(.{ .color = quiet, .is_struck = true }) },
    .{ .bytes = "_", .look = look(.{ .family = italic, .color = slanted }) },
    .{ .bytes = "`", .look = look(.{ .family = mono, .color = code, .fill = behind_code }) },
};

const Look = struct {
    family: ?u8 = null,
    scale: f32 = 1,
    color: gpuzi.Color,
    fill: gpuzi.Color = .transparent,
    is_struck: bool = false,
    is_underlined: bool = false,
};

fn look(from: Look) Part {
    return .{
        .start = 0,
        .end = 0,
        .family = from.family,
        .scale = from.scale,
        .color = from.color,
        .fill = from.fill,
        .is_struck = from.is_struck,
        .is_underlined = from.is_underlined,
    };
}

/// For `TextArea.Options.parts_of`. What has no room left looks like the rest.
pub fn parts_of(bytes: []const u8, room: []Part) []const Part {
    var writer: Writer = .{ .bytes = bytes, .room = room };
    var start: u32 = 0;
    while (start < bytes.len) {
        const break_at = std.mem.indexOfScalarPos(u8, bytes, start, '\n');
        const end: u32 = @intCast(break_at orelse bytes.len);
        writer.line(start, end);
        start = end + 1;
    }
    return room[0..writer.count];
}

const Writer = struct {
    bytes: []const u8,
    room: []Part,
    count: u32 = 0,

    fn put(writer: *Writer, start: u32, end: u32, looks: Part) void {
        if (start == end or writer.count == writer.room.len) return;
        const part = &writer.room[writer.count];
        part.* = looks;
        part.start = start;
        part.end = end;
        writer.count += 1;
    }

    fn line(writer: *Writer, start: u32, end: u32) void {
        const level = heading_level(writer.bytes[start..end]);
        if (level > 0) {
            const scale: f32 = switch (level) {
                1 => 1.6,
                2 => 1.3,
                else => 1.1,
            };
            const words = start + level + 1;
            writer.put(start, words, look(.{ .family = bold, .scale = scale, .color = quiet }));
            writer.put(words, end, look(.{ .family = bold, .scale = scale, .color = title }));
            return;
        }
        var at = start;
        if (std.mem.startsWith(u8, writer.bytes[start..end], "- ")) {
            writer.put(start, start + 1, look(.{ .family = bold, .color = title }));
            at += 2;
        }
        while (at < end) at = writer.piece(at, end);
    }

    /// What starts here, if something does. Returns where to go on.
    fn piece(writer: *Writer, at: u32, end: u32) u32 {
        const rest = writer.bytes[at..end];
        for (&marks) |*mark| {
            if (!std.mem.startsWith(u8, rest, mark.bytes)) continue;
            const width: u32 = @intCast(mark.bytes.len);
            const found = std.mem.indexOfPos(u8, rest, width + 1, mark.bytes) orelse break;
            const close = at + @as(u32, @intCast(found));
            writer.put(at, at + width, look(.{ .color = quiet }));
            writer.put(at + width, close, mark.look);
            writer.put(close, close + width, look(.{ .color = quiet }));
            return close + width;
        }
        if (std.mem.startsWith(u8, rest, "https://")) {
            const size = std.mem.indexOfAny(u8, rest, " )>") orelse rest.len;
            const after = at + @as(u32, @intCast(size));
            writer.put(at, after, look(.{ .color = link, .is_underlined = true }));
            return after;
        }
        return at + 1;
    }
};

/// Zero for a line that is not a heading.
fn heading_level(line: []const u8) u32 {
    var level: u32 = 0;
    while (level < line.len and line[level] == '#') level += 1;
    if (level == 0 or level > 3) return 0;
    return if (level < line.len and line[level] == ' ') level else 0;
}

const nothing: []const u8 = "Empty note";

/// The first line with something in it, without the marks at its start.
pub fn title_of(bytes: []const u8) []const u8 {
    var lines = std.mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const words = std.mem.trim(u8, line, " #-");
        if (words.len > 0) return words;
    }
    return nothing;
}

/// The line with something in it after the title.
pub fn rest_of(bytes: []const u8, said: []const u8) []const u8 {
    const start = std.mem.indexOf(u8, bytes, said) orelse return "Nothing yet";
    const rest = title_of(bytes[start + said.len ..]);
    return if (rest.ptr == nothing.ptr) "Nothing else" else rest;
}
