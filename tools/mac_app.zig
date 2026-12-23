//! mac_app PROGRAM SOURCE VERSION FOLDER. Makes a bundle of a Mac in that folder: the program, what
//! the system reads about it, and its icon, which is drawn here. `SOURCE` is the file with the
//! `main` of the program, and it says its identifier and its name, so nobody writes them twice.
//!
//! It is signed only for this Mac: no account, no certificate and no keychain take part.

const std = @import("std");
const icon = @import("mac_icon.zig");

const source_size_max = 1 << 20;
/// What the display link of `src/platform/macos` needs.
const system_min = "14.0";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    if (words.len != 5) return error.WrongArguments;
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    const source = try cwd.readFileAlloc(io, words[2], arena, .limited(source_size_max));
    const said = Said.of(source) orelse {
        std.debug.print("{s} does not say an .app_id after a .title, as texts\n", .{words[2]});
        return error.NothingSaid;
    };
    if (!is_identifier(said.id)) {
        std.debug.print("\"{s}\" cannot name a bundle: letters, digits, - and .\n", .{said.id});
        return error.WrongIdentifier;
    }
    const program = std.fs.path.basename(words[1]);
    var folder = try cwd.createDirPathOpen(io, words[4], .{});
    defer folder.close(io);
    try folder.createDirPath(io, "Contents/MacOS");
    try folder.createDirPath(io, "Contents/Resources");
    const inside = try std.fmt.allocPrint(arena, "Contents/MacOS/{s}", .{program});
    try cwd.copyFile(words[1], folder, inside, io, .{});
    const list = try property_list(arena, said, program, words[3]);
    try folder.writeFile(io, .{ .sub_path = "Contents/Info.plist", .data = list });
    const drawn = try icon.create(arena);
    try folder.writeFile(io, .{ .sub_path = "Contents/Resources/icon.icns", .data = drawn });
    const written = try std.fmt.allocPrint(arena, "{s}/Contents/Info.plist", .{words[4]});
    try run(io, &.{ "/usr/bin/plutil", "-lint", "-s", written });
    // The dash is a signature of nobody.
    try run(io, &.{ "/usr/bin/codesign", "--force", "--sign", "-", words[4] });
    try run(io, &.{ "/usr/bin/codesign", "--verify", "--strict", words[4] });
}

fn run(io: std.Io, words: []const []const u8) !void {
    var child = try std.process.spawn(io, .{ .argv = words });
    const end = try child.wait(io);
    if (end != .exited or end.exited != 0) return error.NotAccepted;
}

/// What the program says of itself in its `App.Options`.
const Said = struct {
    id: []const u8,
    title: []const u8,

    fn of(source: []const u8) ?Said {
        const id_at = std.mem.indexOf(u8, source, id_mark) orelse return null;
        const title_at = std.mem.lastIndexOf(u8, source[0..id_at], title_mark) orelse return null;
        return .{
            .id = text_at(source, id_at + id_mark.len) orelse return null,
            .title = text_at(source, title_at + title_mark.len) orelse return null,
        };
    }

    const id_mark = ".app_id = \"";
    const title_mark = ".title = \"";

    /// Only a plain one: what the letters after a `\` mean is not known here.
    fn text_at(source: []const u8, start: usize) ?[]const u8 {
        const rest = source[start..];
        const end = std.mem.indexOfAny(u8, rest, "\"\\\n") orelse return null;
        return if (rest[end] == '"' and end > 0) rest[0..end] else null;
    }
};

/// The letters that Apple allows in a `CFBundleIdentifier`.
fn is_identifier(id: []const u8) bool {
    for (id) |letter| switch (letter) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '.' => {},
        else => return false,
    };
    return id.len > 0;
}

fn property_list(
    arena: std.mem.Allocator,
    said: Said,
    program: []const u8,
    version: []const u8,
) ![]const u8 {
    var file: std.Io.Writer.Allocating = .init(arena);
    const writer = &file.writer;
    try writer.writeAll(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
        \\ "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        \\<plist version="1.0">
        \\<dict>
        \\
    );
    const pairs = [_][2][]const u8{
        .{ "CFBundleIdentifier", said.id },
        .{ "CFBundleName", said.title },
        .{ "CFBundleDisplayName", said.title },
        .{ "CFBundleExecutable", program },
        .{ "CFBundleIconFile", "icon" },
        .{ "CFBundlePackageType", "APPL" },
        .{ "CFBundleInfoDictionaryVersion", "6.0" },
        .{ "CFBundleShortVersionString", version },
        .{ "CFBundleVersion", version },
        .{ "LSMinimumSystemVersion", system_min },
        .{ "NSPrincipalClass", "NSApplication" },
    };
    for (pairs) |pair| {
        try writer.print("\t<key>{s}</key>\n\t<string>", .{pair[0]});
        for (pair[1]) |letter| switch (letter) {
            '&' => try writer.writeAll("&amp;"),
            '<' => try writer.writeAll("&lt;"),
            '>' => try writer.writeAll("&gt;"),
            else => try writer.writeByte(letter),
        };
        try writer.writeAll("</string>\n");
    }
    try writer.writeAll("\t<key>NSHighResolutionCapable</key>\n\t<true/>\n</dict>\n</plist>\n");
    return file.written();
}

const expect_text = std.testing.expectEqualStrings;

test "mac app: the program says its identifier and its name" {
    const said = Said.of(
        \\ .title = "It is done" ... .init(.{ .title = "Files", .app_id = "org.example.files" });
    ).?;
    try expect_text("org.example.files", said.id);
    try expect_text("Files", said.title);
    for ([_][]const u8{
        "",
        ".app_id = \"a\"",
        ".title = \"a\", .app_id = name",
        ".title = \"a\\n\", .app_id = \"a\"",
        ".title = \"a\", .app_id = \"a",
        ".title = \"a\", .app_id = \"\"",
    }) |source| try std.testing.expectEqual(null, Said.of(source));
}

test "mac app: the letters of an identifier" {
    try std.testing.expect(is_identifier("dev.gpuzi.a-1"));
    for ([_][]const u8{ "", "a b", "a_b", "../a", "ñ" }) |id| {
        try std.testing.expect(!is_identifier(id));
    }
}

test "mac app: a name with the marks of XML stays a name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const said: Said = .{ .id = "a.b", .title = "<R&D>" };
    const list = try property_list(arena.allocator(), said, "run", "1.2.3");
    for ([_][]const u8{
        "<key>CFBundleIdentifier</key>\n\t<string>a.b</string>",
        "<key>CFBundleName</key>\n\t<string>&lt;R&amp;D&gt;</string>",
        "<key>CFBundleExecutable</key>\n\t<string>run</string>",
        "<key>CFBundleShortVersionString</key>\n\t<string>1.2.3</string>",
    }) |part| try std.testing.expect(std.mem.indexOf(u8, list, part) != null);
}

test {
    _ = icon;
}
