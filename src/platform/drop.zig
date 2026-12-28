//! What is dragged over a window from another program, or out of it (ADR 0057). Without a word
//! about Wayland, so the tests can be the other program.

const std = @import("std");
const stdx = @import("stdx");
const system = @import("system.zig");
const Point = @import("input.zig").Point;
const bounded = @import("input.zig").bounded;
const path_of = @import("desktop.zig").path_of;
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

/// The name of a list of links to files.
pub const files_name = "text/uri-list";

/// Of the window that the event is for. Only the last one waits in the queue, except that one that
/// was let go is never lost.
pub const DropNews = union(enum) {
    /// It is over this point. Nothing says when it comes, because this does.
    over: struct { at: Point, kinds: stdx.DropKinds },
    /// It went away, or it was let go and nothing came of it.
    left,
    dropped: Dropped,

    pub const Dropped = struct {
        at: Point,
        kind: stdx.DropKind,
        /// The paths of `stdx.Paths`, or UTF-8. Never empty. It stays until the app has heard it.
        bytes: []const u8,
    };

    /// Null at no point at all.
    pub fn sane(news: DropNews) ?DropNews {
        var result = news;
        switch (result) {
            .over => |*over| over.at = bounded(over.at) orelse return null,
            .left => {},
            .dropped => |*dropped| dropped.at = bounded(dropped.at) orelse return null,
        }
        return result;
    }
};

/// What the app said last of what is dragged over it, and of which window. It says it again only
/// when it changes, so it counts too for what left and came back in one turn.
pub const Said = struct {
    window: WindowIndex = .main,
    kind: ?stdx.DropKind = null,

    pub fn of(said: Said, window: WindowIndex) ?stdx.DropKind {
        return if (said.window == window) said.kind else null;
    }

    /// It closed, and the next one with its number is another one.
    pub fn forget(said: *Said, window: WindowIndex) void {
        if (said.window == window) said.* = .{};
    }
};

/// Turns a list of links into the paths of `stdx.Paths`, in the same bytes. What is not a file of
/// this computer is left out.
pub fn paths_of_list(list: []u8) []const u8 {
    var size: usize = 0;
    var at: usize = 0;
    while (at < list.len) {
        const end = std.mem.findScalarPos(u8, list, at, '\n') orelse list.len;
        const line = std.mem.trimEnd(u8, list[at..end], "\r");
        at = end + 1;
        // It would end the path before its end.
        if (std.mem.findScalar(u8, line, 0) != null) continue;
        // A path is always shorter than its link, so what is written is behind what is read.
        if (path_of(line, list[size..end])) |written| size += written;
    }
    return list[0..size];
}

/// What another program is given: a list of links, or the text as it is.
pub fn pack(what: stdx.Dragging, room: []u8) error{ TooLong, NotText }![]const u8 {
    var writer: std.Io.Writer = .fixed(room);
    switch (what) {
        .files => |paths| for (paths) |path| {
            if (!is_whole(path)) return error.NotText;
            if (std.mem.findScalar(u8, path, 0) != null) return error.NotText;
            write_link(&writer, path) catch return error.TooLong;
        },
        .text => |text| {
            if (!std.unicode.utf8ValidateSlice(text)) return error.NotText;
            writer.writeAll(text) catch return error.TooLong;
        },
    }
    return writer.buffered();
}

/// Whether it says where it is without a folder to start from.
pub fn is_whole(path: []const u8) bool {
    if (path.len > 0 and path[0] == '/') return true;
    return system.has_disks and starts_in_disk(path);
}

/// As `C:\` and `C:/`.
fn starts_in_disk(path: []const u8) bool {
    if (path.len < 3 or !std.ascii.isAlphabetic(path[0]) or path[1] != ':') return false;
    return path[2] == '\\' or path[2] == '/';
}

/// The path of `/C:/a` is `C:\a`, in the same bytes.
pub fn to_disk(path: []u8) []u8 {
    if (!system.has_disks or path.len < 4 or !starts_in_disk(path[1..])) return path;
    @memmove(path[0 .. path.len - 1], path[1..]);
    const rest = path[0 .. path.len - 1];
    for (rest) |*byte| if (byte.* == '/') {
        byte.* = '\\';
    };
    return rest;
}

fn write_link(writer: *std.Io.Writer, path: []const u8) std.Io.Writer.Error!void {
    try writer.writeAll("file://");
    const has_disk = system.has_disks and starts_in_disk(path);
    if (has_disk) try writer.writeByte('/');
    for (path, 0..) |byte, index| switch (byte) {
        ':' => try writer.writeAll(if (has_disk and index == 1) ":" else "%3A"),
        '\\' => try writer.writeAll(if (has_disk) "/" else "%5C"),
        'a'...'z', 'A'...'Z', '0'...'9', '/', '-', '_', '.', '~' => try writer.writeByte(byte),
        else => try writer.print("%{X:0>2}", .{byte}),
    };
    try writer.writeAll("\r\n");
}

test "drop: the links of other programs, and what is not a file of this computer" {
    const all = "# a comment\r\nfile:///a%20b\r\nhttps://a/b\r\nfile:///c%2\nfile:///d\x00e\n" ++
        "\r\n\nfile://localhost/%C3%B1\r\nfile://other/x\r\nfile:///last";
    var room: [all.len]u8 = all.*;
    try std.testing.expectEqualStrings("/a b\x00/ñ\x00/last\x00", paths_of_list(&room));
    var nothing: [0]u8 = .{};
    try std.testing.expectEqualStrings("", paths_of_list(&nothing));
}

test "drop: what is packed is read again, and nothing by halves" {
    const paths = [_][]const u8{ "/a b/ñ%20", "/", "/x\ny\xff#?" };
    var room: [100]u8 = undefined;
    const list = try pack(.{ .files = &paths }, &room);
    try std.testing.expect(std.mem.startsWith(u8, list, "file:///a%20b/%C3%B1%2520\r\n"));
    var short: [100]u8 = undefined;
    const size = list.len;
    const refused = pack(.{ .files = &paths }, short[0 .. size - 1]);
    try std.testing.expectError(error.TooLong, refused);
    var read: stdx.Paths = .{ .rest = paths_of_list(room[0..size]) };
    for (paths) |path| try std.testing.expectEqualStrings(path, read.next().?);
    try std.testing.expectEqual(null, read.next());
    try std.testing.expectError(error.NotText, pack(.{ .files = &.{"relative"} }, &room));
    try std.testing.expectError(error.NotText, pack(.{ .files = &.{"/a\x00b"} }, &room));
    try std.testing.expectError(error.NotText, pack(.{ .text = "\xff" }, &room));
    try std.testing.expectEqualStrings("ñ", try pack(.{ .text = "ñ" }, &room));
}

test "drop: a path with a disk is only one where there are disks" {
    var room: [64]u8 = undefined;
    const paths = [_][]const u8{ "C:\\a b\\ñ:x", "d:/e" };
    if (!system.has_disks) {
        try std.testing.expectError(error.NotText, pack(.{ .files = &paths }, &room));
        const list = try pack(.{ .files = &.{"/a\\b:c"} }, &room);
        return std.testing.expectEqualStrings("file:///a%5Cb%3Ac\r\n", list);
    }
    const list = try pack(.{ .files = &paths }, &room);
    const links = "file:///C:/a%20b/%C3%B1%3Ax\r\nfile:///d:/e\r\n";
    try std.testing.expectEqualStrings(links, list);
    const read = paths_of_list(room[0..list.len]);
    try std.testing.expectEqualStrings("C:\\a b\\ñ:x\x00d:\\e\x00", read);
}

test "drop: any bytes are a list of links, and give whole paths" {
    var prng: std.Random.DefaultPrng = .init(3);
    const random = prng.random();
    const parts = [_][]const u8{
        "file://", "/", "%41", "%", "%00", "\r\n", "\n", "a", "localhost", "\x00",
    };
    for (0..2_000) |_| {
        var room: [64]u8 = undefined;
        var size: usize = 0;
        while (true) {
            const part = parts[random.uintLessThan(usize, parts.len)];
            if (size + part.len > room.len) break;
            @memcpy(room[size..][0..part.len], part);
            size += part.len;
        }
        const read = paths_of_list(room[0..size]);
        try std.testing.expect(read.len == 0 or read[read.len - 1] == 0);
        var paths: stdx.Paths = .{ .rest = read };
        while (paths.next()) |path| try std.testing.expect(path.len > 0 and path[0] == '/');
        assert(paths.rest.len == 0);
    }
}
