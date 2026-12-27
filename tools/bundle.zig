//! bundle SYSTEM PROGRAM FOLDER [KEY=VALUE]... Makes of a program what a person can install. For
//! Linux it is a folder with the program, its `.desktop` file and its icon, each one where they go
//! under `~/.local` or `/usr`, and the same in a `.tar.gz`. If it is asked for, also a `.deb` and
//! an AppImage. For a Mac it is a bundle, signed only for this Mac, or for every Mac with a
//! certificate that is in the keychain of whoever builds: this program sees neither it nor a
//! password.
//!
//! `add_bundle` of `build.zig` runs it. The same files give the same bytes.

const std = @import("std");
const builtin = @import("builtin");
const bundle_deb = @import("bundle_deb.zig");
const bundle_image = @import("bundle_image.zig");

const program_size_max = 1 << 30;
const icon_size_max = 16 << 20;
const several_max = 32;
/// What the display link of `src/platform/macos` needs.
const system_min: [2]u16 = .{ 14, 0 };

/// The license of something that is inside of the program.
const Notice = struct { of: []const u8, path: []const u8 };

/// A kind of file that the app opens.
const File = struct {
    extension: []const u8,
    mime: []const u8,
    name: []const u8,
    /// No desktop knows the kind, because it is of the app.
    is_own: bool = false,
};

pub const About = struct {
    /// Also the name of the `.desktop` file, which has to be the `app_id` of the window.
    id: []const u8 = "",
    name: []const u8 = "",
    version: []const u8 = "",
    /// One line that says what it is for.
    comment: []const u8 = "",
    /// Of the menu of the desktop, such as `Utility`.
    category: []const u8 = "",
    /// The path of a PNG.
    icon: []const u8 = "",
    /// Where the `.tar.gz` goes.
    archive: []const u8 = "",
    /// Where the `.deb` goes. Without a path there is none. The five after it are only for it.
    deb: []const u8 = "",
    maintainer: []const u8 = "",
    /// As Zig calls it.
    processor: []const u8 = "",
    /// The oldest version of the C library that the program runs with.
    libc: []const u8 = "",
    /// Other packages that it needs.
    depends: std.ArrayList([]const u8) = .empty,
    /// Where the AppImage goes. Without a path there is none.
    app_image: []const u8 = "",
    /// The path of what an AppImage starts with.
    runtime: []const u8 = "",
    /// The oldest macOS that the program was compiled for.
    system: []const u8 = "",
    /// What the certificate is called in the keychain, or how its name starts. Without one, what
    /// comes out is only for this Mac.
    identity: []const u8 = "",
    /// The path of a file with what the app may do, for `codesign`.
    entitlements: []const u8 = "",
    /// How the keychain calls what `notarytool` needs to ask Apple.
    profile: []const u8 = "",
    /// Where the archive of a Mac goes, for whoever gives the app to others.
    zip: []const u8 = "",
    links: std.ArrayList([]const u8) = .empty,
    files: std.ArrayList(File) = .empty,
    /// Who gives the program to others gives these with it.
    notices: std.ArrayList(Notice) = .empty,

    fn of(arena: std.mem.Allocator, words: []const []const u8) !About {
        var about: About = .{};
        for (words) |word| {
            const key, const value = std.mem.cutScalar(u8, word, '=') orelse
                return refuse("\"{s}\" is not a KEY=VALUE", .{word});
            const known = inline for (.{
                "id",        "name",     "version",      "comment", "category", "icon",
                "archive",   "deb",      "maintainer",   "libc",    "runtime",  "app_image",
                "processor", "identity", "entitlements", "profile", "zip",      "system",
            }) |name| {
                if (std.mem.eql(u8, key, name)) {
                    @field(about, name) = value;
                    break true;
                }
            } else false;
            if (known) continue;
            if (std.mem.eql(u8, key, "link")) {
                try about.links.append(arena, value);
            } else if (std.mem.eql(u8, key, "depend")) {
                try about.depends.append(arena, value);
            } else if (std.mem.eql(u8, key, "notice")) {
                const what, const path = std.mem.cutScalar(u8, value, ':') orelse
                    return refuse("\"{s}\" does not say whose license it is", .{value});
                try about.notices.append(arena, .{ .of = what, .path = path });
            } else if (std.mem.eql(u8, key, "file") or std.mem.eql(u8, key, "own_file")) {
                var parts = std.mem.splitScalar(u8, value, ':');
                try about.files.append(arena, .{
                    .extension = parts.first(),
                    .mime = parts.next() orelse "",
                    .name = parts.rest(),
                    .is_own = std.mem.eql(u8, key, "own_file"),
                });
            } else return refuse("nothing is called \"{s}\"", .{key});
        }
        return about;
    }

    /// These go in the names of files, and in files that the system reads.
    pub fn check(about: *const About) !void {
        if (!is_made_of(about.id, "-."))
            return refuse("\"{s}\" cannot name an app: letters, digits, - and .", .{about.id});
        if (!is_made_of(about.version, "-.+"))
            return refuse("\"{s}\" cannot be a version", .{about.version});
        if (about.name.len == 0) return refuse("the app has no name", .{});
        for ([_][]const u8{ about.name, about.comment, about.category }) |text| {
            if (!is_line(text)) return refuse("\"{s}\" is not one line of text", .{text});
        }
        if (std.mem.indexOfScalar(u8, about.category, ';') != null)
            return refuse("\"{s}\" is more than one category", .{about.category});
        if (about.links.items.len > several_max or about.files.items.len > several_max)
            return refuse("more than {d} links or kinds of files", .{several_max});
        if (about.depends.items.len > several_max)
            return refuse("a .deb that needs more than {d} others", .{several_max});
        if (about.deb.len > 0) try bundle_deb.check(about);
        if (about.profile.len > 0 and about.identity.len == 0)
            return refuse("Apple only looks at what is signed with a certificate", .{});
        for ([_][]const u8{ about.identity, about.profile }) |name| {
            // It would be another option of the tool.
            if (!is_line(name) or std.mem.startsWith(u8, name, "-"))
                return refuse("what is in the keychain has another kind of name", .{});
        }
        for (about.links.items) |link| {
            const starts_well = link.len > 0 and std.ascii.isAlphabetic(link[0]);
            if (!starts_well or !is_made_of(link, "-.+"))
                return refuse("\"{s}\" cannot start a link: only what goes before the :", .{link});
        }
        for (about.files.items) |file| {
            const slash = std.mem.indexOfScalar(u8, file.mime, '/');
            if (!is_made_of(file.extension, "-_+") or !is_made_of(file.mime, "-.+/") or
                slash == null or file.name.len == 0 or !is_line(file.name))
                return refuse("a kind of file is wrong: \"{s}\"", .{file.extension});
        }
    }
};

pub fn refuse(comptime format: []const u8, values: anytype) error{Refused} {
    if (!builtin.is_test) std.debug.print("bundle: " ++ format ++ "\n", values);
    return error.Refused;
}

pub fn is_made_of(text: []const u8, marks: []const u8) bool {
    for (text) |letter| {
        if (std.ascii.isAlphanumeric(letter)) continue;
        if (std.mem.indexOfScalar(u8, marks, letter) == null) return false;
    }
    return text.len > 0 and text[0] != '.' and text[0] != '-';
}

pub fn is_line(text: []const u8) bool {
    for (text) |letter| if (std.ascii.isControl(letter)) return false;
    return std.unicode.utf8ValidateSlice(text);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    if (words.len < 4) return error.WrongArguments;
    const about: About = try .of(arena, words[4..]);
    try about.check();
    const io = init.io;
    const program_name = std.fs.path.basename(words[2]);
    if (!is_made_of(program_name, "-._"))
        return refuse("\"{s}\" cannot name a program", .{program_name});
    const cwd = std.Io.Dir.cwd();
    const icon = cwd.readFileAlloc(io, about.icon, arena, .limited(icon_size_max)) catch
        return refuse("the icon \"{s}\" cannot be read", .{about.icon});
    const side = icon_side(icon) orelse
        return refuse("the icon has to be a PNG of 128, 256 or 512 pixels on each side", .{});
    if (std.mem.eql(u8, words[1], "macos")) {
        return make_mac(io, arena, words[2], words[3], &about, try icns_of(arena, icon, side));
    }
    if (!std.mem.eql(u8, words[1], "linux")) return error.WrongArguments;
    const program = try cwd.readFileAlloc(io, words[2], arena, .limited(program_size_max));
    var list: std.ArrayList(Piece) = .empty;
    try list.appendSlice(arena, &.{
        .{
            .path = try std.fmt.allocPrint(arena, "bin/{s}", .{program_name}),
            .bytes = program,
            .runs = true,
        },
        .{
            .path = try std.fmt.allocPrint(arena, "share/applications/{s}.desktop", .{about.id}),
            .bytes = try desktop_entry(arena, &about, program_name),
        },
        .{
            .path = try std.fmt.allocPrint(
                arena,
                "share/icons/hicolor/{d}x{d}/apps/{s}.png",
                .{ side, side, about.id },
            ),
            .bytes = icon,
        },
    });
    if (about.files.items.len > 0) try list.append(arena, .{
        .path = try std.fmt.allocPrint(arena, "share/mime/packages/{s}.xml", .{about.id}),
        .bytes = try kinds_of_files(arena, &about),
    });
    if (about.notices.items.len > 0) try list.append(arena, .{
        .path = try std.fmt.allocPrint(arena, "share/doc/{s}/copyright", .{program_name}),
        .bytes = try notices_of(io, arena, &about),
    });
    const pieces = list.items;
    try write_folder(io, words[3], pieces);
    const root = try std.fmt.allocPrint(arena, "{s}-{s}", .{ program_name, about.version });
    const packed_bytes = try archive_of(arena, root, pieces);
    try cwd.writeFile(io, .{ .sub_path = about.archive, .data = packed_bytes });
    if (about.deb.len > 0) {
        const bytes = try bundle_deb.write(arena, &about, program_name, pieces);
        try cwd.writeFile(io, .{ .sub_path = about.deb, .data = bytes });
    }
    if (about.app_image.len > 0) {
        const runtime = cwd.readFileAlloc(io, about.runtime, arena, .limited(icon_size_max)) catch
            return refuse("the runtime \"{s}\" cannot be read", .{about.runtime});
        try bundle_image.check(runtime, program);
        const bytes = try bundle_image.write(arena, &about, runtime, program_name, pieces);
        try cwd.writeFile(io, .{
            .sub_path = about.app_image,
            .data = bytes,
            .flags = .{ .permissions = .executable_file },
        });
    }
}

pub const Piece = struct { path: []const u8, bytes: []const u8, runs: bool = false };

fn write_folder(io: std.Io, path: []const u8, pieces: []const Piece) !void {
    var folder = try std.Io.Dir.cwd().createDirPathOpen(io, path, .{});
    defer folder.close(io);
    for (pieces) |piece| {
        try folder.createDirPath(io, std.fs.path.dirname(piece.path).?);
        try folder.writeFile(io, .{
            .sub_path = piece.path,
            .data = piece.bytes,
            .flags = .{ .permissions = if (piece.runs) .executable_file else .default_file },
        });
    }
}

/// Without the time or the person that made it, so that the same app is the same file.
pub fn archive_of(arena: std.mem.Allocator, root: []const u8, pieces: []const Piece) ![]const u8 {
    var file: std.Io.Writer.Allocating = try .initCapacity(arena, 1 << 16);
    const room = try arena.alloc(u8, std.compress.flate.max_window_len);
    var compress: std.compress.flate.Compress = try .init(&file.writer, room, .gzip, .default);
    var tar: std.tar.Writer = .{ .underlying_writer = &compress.writer };
    try tar.writeDir(root, .{ .mode = 0o755 });
    tar.prefix = root;
    for (pieces, 0..) |piece, index| {
        for (piece.path, 0..) |letter, end| {
            if (letter != '/') continue;
            const folder = piece.path[0 .. end + 1];
            const is_there = for (pieces[0..index]) |before| {
                if (std.mem.startsWith(u8, before.path, folder)) break true;
            } else false;
            if (!is_there) try tar.writeDir(folder[0..end], .{ .mode = 0o755 });
        }
        try tar.writeFileBytes(piece.path, piece.bytes, .{
            .mode = if (piece.runs) 0o755 else 0o644,
            .mtime = 0,
        });
    }
    try tar.finishPedantically();
    try compress.finish();
    return file.written();
}

/// What a desktop of Linux reads. The program is found by its name, so it works wherever the
/// folder was unpacked, as long as its `bin` is in `PATH`.
fn desktop_entry(arena: std.mem.Allocator, about: *const About, program: []const u8) ![]const u8 {
    var file: std.Io.Writer.Allocating = .init(arena);
    const writer = &file.writer;
    try writer.writeAll("[Desktop Entry]\nType=Application\nName=");
    try write_escaped(writer, about.name);
    if (about.comment.len > 0) {
        try writer.writeAll("\nComment=");
        try write_escaped(writer, about.comment);
    }
    const opens = about.links.items.len + about.files.items.len > 0;
    // `StartupNotify` asks for the word that brings a window to the front. Without it the desktop
    // gives none, also when the app runs already.
    try writer.print("\nExec={s}{s}\nIcon={s}\nTerminal=false\nStartupNotify=true\n" ++
        "StartupWMClass={s}\n", .{
        program,
        if (opens) " %U" else "",
        about.id,
        about.id,
    });
    if (about.category.len > 0) {
        try writer.writeAll("Categories=");
        try write_escaped(writer, about.category);
        try writer.writeAll(";\n");
    }
    if (opens) {
        try writer.writeAll("MimeType=");
        for (about.links.items) |link| {
            // A desktop looks for the start of a link in small letters.
            const small = try std.ascii.allocLowerString(arena, link);
            try writer.print("x-scheme-handler/{s};", .{small});
        }
        for (about.files.items) |kind| try writer.print("{s};", .{kind.mime});
        try writer.writeByte('\n');
    }
    return file.written();
}

/// Which files are of each kind, by how their names end. Without it a desktop knows only the kinds
/// that it had, and none that is of the app itself.
fn kinds_of_files(arena: std.mem.Allocator, about: *const About) ![]const u8 {
    var file: std.Io.Writer.Allocating = .init(arena);
    const writer = &file.writer;
    try writer.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" ++
        "<mime-info xmlns=\"http://www.freedesktop.org/standards/shared-mime-info\">\n");
    for (about.files.items) |kind| {
        try writer.print("  <mime-type type=\"{s}\">\n", .{kind.mime});
        // The others have a name already, which is not of the app to change.
        if (kind.is_own) {
            try writer.writeAll("    <comment>");
            try write_plain(writer, kind.name);
            try writer.writeAll("</comment>\n");
        }
        try writer.print("    <glob pattern=\"*.{s}\"/>\n  </mime-type>\n", .{kind.extension});
    }
    try writer.writeAll("</mime-info>\n");
    return file.written();
}

/// One text with the licenses of all that is inside of the program.
fn notices_of(io: std.Io, arena: std.mem.Allocator, about: *const About) ![]const u8 {
    var file: std.Io.Writer.Allocating = .init(arena);
    const writer = &file.writer;
    try writer.print("{s} is made with what follows, and carries the license of each one.\n", .{
        about.name,
    });
    for (about.notices.items) |notice| {
        const cwd = std.Io.Dir.cwd();
        const text = cwd.readFileAlloc(io, notice.path, arena, .limited(icon_size_max)) catch
            return refuse("the license of {s} cannot be read", .{notice.of});
        try writer.print("\n---- {s}\n\n", .{notice.of});
        // Its license asks for these words.
        if (std.mem.eql(u8, notice.of, "FreeType")) try writer.writeAll(
            "Portions of this software are copyright © The FreeType Project " ++
                "(https://freetype.org). All rights reserved.\n\n",
        );
        try writer.writeAll(std.mem.trimEnd(u8, text, "\n"));
        try writer.writeByte('\n');
    }
    return file.written();
}

/// A text that is not a list. There a `;` means nothing, and one with a mark before it breaks the
/// whole line.
fn write_escaped(writer: *std.Io.Writer, text: []const u8) !void {
    for (text) |letter| switch (letter) {
        '\\' => try writer.writeAll("\\\\"),
        else => try writer.writeByte(letter),
    };
}

/// Null when it is not a PNG, or not of a size that both systems look for.
fn icon_side(bytes: []const u8) ?u32 {
    const mark = "\x89PNG\r\n\x1a\n";
    if (bytes.len < 24 or !std.mem.startsWith(u8, bytes, mark)) return null;
    if (!std.mem.eql(u8, bytes[12..16], "IHDR")) return null;
    const width = std.mem.readInt(u32, bytes[16..20], .big);
    if (width != std.mem.readInt(u32, bytes[20..24], .big)) return null;
    return switch (width) {
        128, 256, 512 => width,
        else => null,
    };
}

/// The picture as it is, under the name that a Mac has for its size.
fn icns_of(arena: std.mem.Allocator, icon: []const u8, side: u32) ![]const u8 {
    const name = switch (side) {
        128 => "ic07",
        256 => "ic08",
        512 => "ic09",
        else => unreachable,
    };
    var file: std.Io.Writer.Allocating = .init(arena);
    try file.writer.writeAll("icns");
    try file.writer.writeInt(u32, @intCast(icon.len + 16), .big);
    try file.writer.writeAll(name);
    try file.writer.writeInt(u32, @intCast(icon.len + 8), .big);
    try file.writer.writeAll(icon);
    return file.written();
}

/// `about` is checked already. Only a Mac can sign what comes out.
pub fn make_mac(
    io: std.Io,
    arena: std.mem.Allocator,
    program_path: []const u8,
    folder_path: []const u8,
    about: *const About,
    icon: []const u8,
) !void {
    if (about.identity.len > 0) try check_libraries(io, arena, program_path);
    const program = std.fs.path.basename(program_path);
    const cwd = std.Io.Dir.cwd();
    var folder = try cwd.createDirPathOpen(io, folder_path, .{});
    defer folder.close(io);
    try folder.createDirPath(io, "Contents/MacOS");
    try folder.createDirPath(io, "Contents/Resources");
    const inside = try std.fmt.allocPrint(arena, "Contents/MacOS/{s}", .{program});
    try cwd.copyFile(program_path, folder, inside, io, .{});
    const list = try property_list(arena, about, program);
    try folder.writeFile(io, .{ .sub_path = "Contents/Info.plist", .data = list });
    try folder.writeFile(io, .{ .sub_path = "Contents/Resources/icon.icns", .data = icon });
    // Before it is signed, because nothing can be added afterwards.
    if (about.notices.items.len > 0) try folder.writeFile(io, .{
        .sub_path = "Contents/Resources/Licenses.txt",
        .data = try notices_of(io, arena, about),
    });
    const written = try std.fmt.allocPrint(arena, "{s}/Contents/Info.plist", .{folder_path});
    try run(io, &.{ "/usr/bin/plutil", "-lint", "-s", written });
    try run(io, try signing_words(arena, folder_path, about));
    try run(io, &.{ "/usr/bin/codesign", "--verify", "--strict", folder_path });
    if (about.profile.len > 0) try notarize(io, arena, folder_path, about);
    // The one of the system, because it keeps what the signature says of each file.
    if (about.zip.len > 0) try run(io, &.{
        "/usr/bin/ditto", "-c", "-k", "--keepParent", folder_path, about.zip,
    });
}

fn signing_words(
    arena: std.mem.Allocator,
    folder: []const u8,
    about: *const About,
) ![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    try words.appendSlice(arena, &.{ "/usr/bin/codesign", "--force", "--sign" });
    if (about.identity.len == 0) {
        // The dash is a signature of nobody.
        try words.append(arena, "-");
    } else {
        // Apple only takes one whose program cannot be changed while it runs, with the time that
        // its own clock gives.
        try words.appendSlice(arena, &.{ about.identity, "--options", "runtime", "--timestamp" });
        if (about.entitlements.len > 0) {
            try words.appendSlice(arena, &.{ "--entitlements", about.entitlements });
        }
    }
    try words.append(arena, folder);
    return words.items;
}

/// Apple looks at a copy of the app, which may take some minutes, and its answer is put in the app.
/// So a Mac that is not on the network knows it too.
fn notarize(io: std.Io, arena: std.mem.Allocator, folder: []const u8, about: *const About) !void {
    const copy = try std.fmt.allocPrint(arena, "{s}.zip", .{folder});
    // It is beside the app in the cache of the build, where one that stays does no harm.
    defer std.Io.Dir.cwd().deleteFile(io, copy) catch {};
    try run(io, &.{ "/usr/bin/ditto", "-c", "-k", "--keepParent", folder, copy });
    try run(io, &.{
        "/usr/bin/xcrun",     "notarytool",  "submit", copy,
        "--keychain-profile", about.profile, "--wait",
    });
    // It fails when Apple said no.
    try run(io, &.{ "/usr/bin/xcrun", "stapler", "staple", folder });
    try run(io, &.{ "/usr/sbin/spctl", "--assess", "--type", "execute", folder });
}

fn run(io: std.Io, words: []const []const u8) !void {
    var child = try std.process.spawn(io, .{ .argv = words });
    const end = try child.wait(io);
    if (end != .exited or end.exited != 0) return error.NotAccepted;
}

/// What a Mac reads about the program.
fn property_list(arena: std.mem.Allocator, about: *const About, program: []const u8) ![]const u8 {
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
    for ([_][2][]const u8{
        .{ "CFBundleIdentifier", about.id },
        .{ "CFBundleName", about.name },
        .{ "CFBundleDisplayName", about.name },
        .{ "CFBundleExecutable", program },
        .{ "CFBundleIconFile", "icon" },
        .{ "CFBundlePackageType", "APPL" },
        .{ "CFBundleInfoDictionaryVersion", "6.0" },
        .{ "CFBundleShortVersionString", about.version },
        .{ "CFBundleVersion", about.version },
        .{ "LSMinimumSystemVersion", try oldest_system(arena, about.system) },
        .{ "NSPrincipalClass", "NSApplication" },
    }) |pair| try write_pair(writer, pair[0], pair[1]);
    if (about.links.items.len > 0) {
        try writer.writeAll("\t<key>CFBundleURLTypes</key>\n\t<array><dict>\n");
        try write_pair(writer, "CFBundleURLName", about.id);
        try writer.writeAll("\t<key>CFBundleURLSchemes</key>\n\t<array>\n");
        for (about.links.items) |link| try write_text(writer, link);
        try writer.writeAll("\t</array>\n\t</dict></array>\n");
    }
    if (about.files.items.len > 0) {
        try writer.writeAll("\t<key>CFBundleDocumentTypes</key>\n\t<array>\n");
        for (about.files.items) |kind| {
            try writer.writeAll("\t<dict>\n");
            try write_pair(writer, "CFBundleTypeName", kind.name);
            try write_pair(writer, "CFBundleTypeRole", "Editor");
            try writer.writeAll("\t<key>CFBundleTypeExtensions</key>\n\t<array>\n");
            try write_text(writer, kind.extension);
            try writer.writeAll("\t</array>\n\t</dict>\n");
        }
        try writer.writeAll("\t</array>\n");
    }
    try writer.writeAll("\t<key>NSHighResolutionCapable</key>\n\t<true/>\n</dict>\n</plist>\n");
    return file.written();
}

/// The largest of what the program was compiled for and what gpuzi needs.
fn oldest_system(arena: std.mem.Allocator, compiled_for: []const u8) ![]const u8 {
    var parts = std.mem.splitScalar(u8, compiled_for, '.');
    const major = std.fmt.parseInt(u16, parts.first(), 10) catch 0;
    const minor = std.fmt.parseInt(u16, parts.rest(), 10) catch 0;
    const own, const small = if (major < system_min[0]) system_min else .{ major, minor };
    return std.fmt.allocPrint(arena, "{d}.{d}", .{ own, small });
}

/// What `otool -L` says: the program, and below it each library with its version between brackets.
/// Returns the first one that another Mac may not have.
fn foreign_library(said: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, said, '\n');
    _ = lines.first();
    while (lines.next()) |line| {
        const path, _ = std.mem.cut(u8, std.mem.trim(u8, line, " \t"), " (") orelse continue;
        const is_of_system = std.mem.startsWith(u8, path, "/usr/lib/") or
            std.mem.startsWith(u8, path, "/System/Library/");
        if (!is_of_system) return path;
    }
    return null;
}

/// A signed app cannot load a library that somebody else signed, and another Mac may not have it.
fn check_libraries(io: std.Io, arena: std.mem.Allocator, program: []const u8) !void {
    const said = try std.process.run(arena, io, .{ .argv = &.{ "/usr/bin/otool", "-L", program } });
    if (said.term != .exited or said.term.exited != 0) return error.NotAccepted;
    const path = foreign_library(said.stdout) orelse return;
    return refuse(
        "other Macs do not have {s}. For the ones of gpuzi, its dependency takes " ++
            ".own_libraries = true",
        .{path},
    );
}

fn write_pair(writer: *std.Io.Writer, key: []const u8, value: []const u8) !void {
    try writer.print("\t<key>{s}</key>\n", .{key});
    try write_text(writer, value);
}

fn write_text(writer: *std.Io.Writer, text: []const u8) !void {
    try writer.writeAll("\t<string>");
    try write_plain(writer, text);
    try writer.writeAll("</string>\n");
}

fn write_plain(writer: *std.Io.Writer, text: []const u8) !void {
    for (text) |letter| switch (letter) {
        '&' => try writer.writeAll("&amp;"),
        '<' => try writer.writeAll("&lt;"),
        '>' => try writer.writeAll("&gt;"),
        else => try writer.writeByte(letter),
    };
}

const expect = std.testing.expect;
const expect_text = std.testing.expectEqualStrings;

const notes = [_][]const u8{
    "id=org.example.notes", "name=Notes & <more>",              "version=1.2.0",
    "comment=Write; here",  "category=Utility",                 "link=notes",
    "link=Notes-Dev",       "file=md:text/markdown:Mark: down",
};

test "bundle: what a desktop of Linux reads" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const about: About = try .of(arena.allocator(), &notes);
    try about.check();
    try expect_text(
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Notes & <more>
        \\Comment=Write; here
        \\Exec=notes %U
        \\Icon=org.example.notes
        \\Terminal=false
        \\StartupNotify=true
        \\StartupWMClass=org.example.notes
        \\Categories=Utility;
        \\MimeType=x-scheme-handler/notes;x-scheme-handler/notes-dev;text/markdown;
        \\
    , try desktop_entry(arena.allocator(), &about, "notes"));
    // One that opens nothing says nothing about it.
    const plain: About = .{ .id = "a.b", .name = "A", .version = "1" };
    try expect_text(
        \\[Desktop Entry]
        \\Type=Application
        \\Name=A
        \\Exec=a
        \\Icon=a.b
        \\Terminal=false
        \\StartupNotify=true
        \\StartupWMClass=a.b
        \\
    , try desktop_entry(arena.allocator(), &plain, "a"));
}

test "bundle: a kind of file of the app is known by how its name ends" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const about: About = try .of(arena.allocator(), &.{
        "own_file=count:application/x-count:Count & more",
        "file=md:text/markdown:Mark: down",
        "file=py:text/x-python:Script of Notes",
    });
    try expect_text(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
        \\  <mime-type type="application/x-count">
        \\    <comment>Count &amp; more</comment>
        \\    <glob pattern="*.count"/>
        \\  </mime-type>
        \\  <mime-type type="text/markdown">
        \\    <glob pattern="*.md"/>
        \\  </mime-type>
        \\  <mime-type type="text/x-python">
        \\    <glob pattern="*.py"/>
        \\  </mime-type>
        \\</mime-info>
        \\
    , try kinds_of_files(arena.allocator(), &about));
}

test "bundle: the licenses of what is inside go with the program" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    const io = std.testing.io;
    try folder.dir.writeFile(io, .{ .sub_path = "FTL.TXT", .data = "Do this.\n\n" });
    var room: [std.fs.max_path_bytes]u8 = undefined;
    const size = try folder.dir.realPathFile(io, "FTL.TXT", &room);
    const word = try std.fmt.allocPrint(arena.allocator(), "notice=FreeType:{s}", .{room[0..size]});
    const about: About = try .of(arena.allocator(), &.{ "name=Notes", word });
    const text = try notices_of(io, arena.allocator(), &about);
    try expect(std.mem.startsWith(u8, text, "Notes is made with"));
    const end = "(https://freetype.org). All rights reserved.\n\nDo this.\n";
    try expect(std.mem.endsWith(u8, text, end));
    try std.testing.expectError(error.Refused, About.of(arena.allocator(), &.{"notice=a"}));
}

test "bundle: what a Mac reads, where a name with the marks of XML stays a name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const about: About = try .of(arena.allocator(), &notes);
    const list = try property_list(arena.allocator(), &about, "run");
    for ([_][]const u8{
        "<key>CFBundleIdentifier</key>\n\t<string>org.example.notes</string>",
        "<key>CFBundleName</key>\n\t<string>Notes &amp; &lt;more&gt;</string>",
        "<key>CFBundleExecutable</key>\n\t<string>run</string>",
        "<key>CFBundleShortVersionString</key>\n\t<string>1.2.0</string>",
        "<string>notes</string>\n\t<string>Notes-Dev</string>\n\t</array>",
        "<key>CFBundleTypeName</key>\n\t<string>Mark: down</string>",
        "<key>CFBundleTypeExtensions</key>\n\t<array>\n\t<string>md</string>",
    }) |part| try expect(std.mem.indexOf(u8, list, part) != null);
}

test "bundle: what could break a file that the system reads is refused" {
    const Wrong = std.meta.FieldEnum(About);
    const good: About = .{ .id = "a.b", .name = "A", .version = "1" };
    try good.check();
    inline for ([_]struct { Wrong, []const u8 }{
        .{ .id, "" },
        .{ .id, "../a" },
        .{ .id, "a b" },
        .{ .id, "a_b" },
        .{ .name, "" },
        .{ .name, "A\nExec=evil" },
        .{ .name, "\xff" },
        .{ .version, "1/2" },
        .{ .version, "" },
        .{ .comment, "a\r" },
        .{ .category, "a\n" },
        .{ .category, "Utility;Game" },
    }) |wrong| {
        var about = good;
        @field(about, @tagName(wrong[0])) = wrong[1];
        try std.testing.expectError(error.Refused, about.check());
    }
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{
        "link=",         "link=1a",        "link=a:b",       "link=a;b",
        "file=md",       "file=md:a:A",    "file=:a/b:A",    "file=md:a/b:",
        "file=m;:a/b:A", "file=md:a;/b:A", "file=md:a/b:\n",
    }) |word| {
        var about: About = try .of(arena.allocator(), &.{word});
        about.id = good.id;
        about.name = good.name;
        about.version = good.version;
        try std.testing.expectError(error.Refused, about.check());
    }
    try std.testing.expectError(error.Refused, About.of(arena.allocator(), &.{"colour=red"}));
    try std.testing.expectError(error.Refused, About.of(arena.allocator(), &.{"id"}));
}

test "bundle: a signature for other Macs asks for what Apple wants, and one for this Mac does not" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var about: About = .{ .id = "a.b", .name = "A", .version = "1" };
    const own = try signing_words(arena.allocator(), "a.app", &about);
    try expect_text(
        "/usr/bin/codesign --force --sign - a.app",
        try std.mem.join(arena.allocator(), " ", own),
    );
    about.identity = "Developer ID Application";
    about.entitlements = "a.plist";
    try about.check();
    const others = try signing_words(arena.allocator(), "a.app", &about);
    // The name of the certificate is one word, with its spaces.
    try expect_text(
        "/usr/bin/codesign|--force|--sign|Developer ID Application|--options|runtime|" ++
            "--timestamp|--entitlements|a.plist|a.app",
        try std.mem.join(arena.allocator(), "|", others),
    );
    about.profile = "notary";
    try about.check();
    for ([_][2][]const u8{
        .{ "", "notary" },
        .{ "-", "" },
        .{ "A", "--x" },
        .{ "A\n", "" },
    }) |wrong| {
        about.identity = wrong[0];
        about.profile = wrong[1];
        try std.testing.expectError(error.Refused, about.check());
    }
}

test "bundle: a library that other Macs do not have is found, and the oldest system is said" {
    const own = "a:\n\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n" ++
        "\t/System/Library/Frameworks/AppKit.framework/AppKit (compatibility version 45.0.0)\n";
    try std.testing.expectEqual(null, foreign_library(own));
    const foreign = own ++ "\t/opt/homebrew/lib/libfreetype.6.dylib (version 27.0.0)\n";
    try expect_text("/opt/homebrew/lib/libfreetype.6.dylib", foreign_library(foreign).?);
    try expect_text("@rpath/a.dylib", foreign_library("a:\n\t@rpath/a.dylib (x)\n").?);

    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{
        .{ "", "14.0" },
        .{ "13.5", "14.0" },
        .{ "14.2", "14.2" },
        .{ "27.2", "27.2" },
    }) |pair| try expect_text(pair[1], try oldest_system(arena.allocator(), pair[0]));
}

test "bundle: only a square PNG of a known size is an icon" {
    var bytes = ("\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR" ++ "\x00\x00\x01\x00\x00\x00\x01\x00").*;
    try std.testing.expectEqual(256, icon_side(&bytes));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const icns = try icns_of(arena.allocator(), &bytes, 256);
    try std.testing.expectEqual(icns.len, std.mem.readInt(u32, icns[4..8], .big));
    try expect_text("ic08", icns[8..12]);
    try std.testing.expectEqual(null, icon_side(bytes[0..23]));
    bytes[23] = 1;
    try std.testing.expectEqual(null, icon_side(&bytes));
    bytes[19] = 1;
    try std.testing.expectEqual(null, icon_side(&bytes));
    bytes[0] = 0;
    try std.testing.expectEqual(null, icon_side(&bytes));
}

test "bundle: the archive has every file, and the same app is the same archive" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const letters: [2_000]u8 = @splat('a');
    const pieces = [_]Piece{
        .{ .path = "bin/a", .bytes = &letters, .runs = true },
        .{ .path = "share/applications/a.b.desktop", .bytes = "text" },
    };
    const bytes = try archive_of(arena.allocator(), "a-1", &pieces);
    const again = try archive_of(arena.allocator(), "a-1", &pieces);
    try std.testing.expectEqualSlices(u8, bytes, again);
    var input: std.Io.Reader = .fixed(bytes);
    var room: [std.compress.flate.max_window_len]u8 = undefined;
    var plain: std.compress.flate.Decompress = .init(&input, .gzip, &room);
    var names: [2][256]u8 = undefined;
    var iterator: std.tar.Iterator = .init(&plain.reader, .{
        .file_name_buffer = &names[0],
        .link_name_buffer = &names[1],
    });
    // The folder around them, and then each one after its folders.
    try expect_text("a-1", (try iterator.next()).?.name);
    const folders_all = [_][]const []const u8{ &.{"bin"}, &.{ "share", "share/applications" } };
    for (pieces, folders_all) |piece, folders| {
        for (folders) |folder| {
            const made = (try iterator.next()).?;
            try expect_text(folder, std.mem.trimEnd(u8, made.name[4..], "/"));
            try std.testing.expectEqual(.directory, made.kind);
        }
        const file = (try iterator.next()).?;
        try expect_text("a-1/", file.name[0..4]);
        try expect_text(piece.path, file.name[4..]);
        try std.testing.expectEqual(piece.bytes.len, file.size);
        try std.testing.expectEqual(piece.runs, file.mode & 0o111 != 0);
    }
    try std.testing.expectEqual(null, try iterator.next());
}

test {
    _ = bundle_deb;
    _ = bundle_image;
}

test "bundle: the notice of every protocol goes with the apps" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    const place = "src/platform/protocols";
    var folder = try std.Io.Dir.cwd().openDir(io, place, .{ .iterate = true });
    defer folder.close(io);
    const all = try folder.readFileAlloc(io, "LICENSES.txt", arena, .limited(1 << 20));
    var seen: u32 = 0;
    var files = folder.iterate();
    while (try files.next(io)) |file| {
        if (!std.mem.endsWith(u8, file.name, ".xml")) continue;
        const text = try folder.readFileAlloc(io, file.name, arena, .limited(1 << 20));
        const start = std.mem.indexOf(u8, text, "<copyright>").? + "<copyright>".len;
        const end = std.mem.indexOf(u8, text, "</copyright>").?;
        try expect(end > start);
        var lines = std.mem.tokenizeScalar(u8, text[start..end], '\n');
        while (lines.next()) |line| {
            const words = std.mem.trim(u8, line, " \t\r");
            try expect(std.mem.indexOf(u8, all, words) != null);
        }
        seen += 1;
    }
    try expect(seen >= 4);
}
