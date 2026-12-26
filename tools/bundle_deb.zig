//! A package of Debian and of what comes from it, such as Ubuntu: `apt install ./FILE.deb`. It is
//! an archive with two others inside, one with what the package says of itself and one with its
//! files. It has nothing of who made it or when, but for the person that it names.

const std = @import("std");
const bundle = @import("bundle.zig");
const About = bundle.About;
const Piece = bundle.Piece;
const refuse = bundle.refuse;

/// The packages of the libraries that a program of gpuzi needs. The names are the same in every
/// Debian and Ubuntu that has a new enough Wayland.
const libraries = [_][]const u8{
    "libfontconfig1", "libfreetype6",       "libharfbuzz0b",
    "libvulkan1",     "libwayland-client0", "libxkbcommon0",
};

const Member = struct { name: []const u8, bytes: []const u8 };

pub fn check(about: *const About) !void {
    const maker = about.maintainer;
    const opens = std.mem.indexOfScalar(u8, maker, '<') orelse 0;
    const at = std.mem.indexOfScalar(u8, maker, '@') orelse 0;
    if (!bundle.is_line(maker) or opens < 2 or at < opens or maker[maker.len - 1] != '>')
        return refuse("a .deb says who keeps it, as NAME <MAIL>, and not \"{s}\"", .{maker});
    if (!std.ascii.isDigit(about.version[0]))
        return refuse("the version of a .deb starts with a digit, and not as \"{s}\"", .{
            about.version,
        });
    if (architecture_of(about.processor) == null)
        return refuse("there is no .deb for the processor \"{s}\"", .{about.processor});
    if (about.libc.len > 0 and !bundle.is_made_of(about.libc, "."))
        return refuse("\"{s}\" is not a version of the C library", .{about.libc});
    for (about.depends.items) |name| {
        // With the versions that it takes, such as `libpipewire-0.3-0 (>= 1.0)`.
        for (name) |letter| {
            const is_known = std.ascii.isAlphanumeric(letter) or
                std.mem.indexOfScalar(u8, "+-.:~ ()<>=|", letter) != null;
            if (!is_known) return refuse("\"{s}\" cannot be needed by a .deb", .{name});
        }
        if (name.len < 2) return refuse("\"{s}\" cannot be needed by a .deb", .{name});
    }
}

/// How Debian calls a processor that Zig calls so.
fn architecture_of(processor: []const u8) ?[]const u8 {
    const known = [_][2][]const u8{
        .{ "x86_64", "amd64" }, .{ "aarch64", "arm64" }, .{ "riscv64", "riscv64" },
    };
    for (known) |pair| if (std.mem.eql(u8, pair[0], processor)) return pair[1];
    return null;
}

/// `about` is checked already.
pub fn write(
    arena: std.mem.Allocator,
    about: *const About,
    program: []const u8,
    pieces: []const Piece,
) ![]const u8 {
    const inside = try arena.alloc(Piece, pieces.len);
    for (inside, pieces) |*to, from| {
        to.* = from;
        to.path = try std.fmt.allocPrint(arena, "usr/{s}", .{from.path});
    }
    const said = [_]Piece{
        .{ .path = "control", .bytes = try control(arena, about, program, pieces) },
    };
    return archive_of(arena, &.{
        .{ .name = "debian-binary", .bytes = "2.0\n" },
        .{ .name = "control.tar.gz", .bytes = try bundle.archive_of(arena, ".", &said) },
        .{ .name = "data.tar.gz", .bytes = try bundle.archive_of(arena, ".", inside) },
    });
}

/// What the package says of itself.
fn control(
    arena: std.mem.Allocator,
    about: *const About,
    program: []const u8,
    pieces: []const Piece,
) ![]const u8 {
    var file: std.Io.Writer.Allocating = .init(arena);
    const writer = &file.writer;
    // What comes after a `-`, as in `1.0.0-rc.1`, is before `1.0.0` for whoever writes it. For
    // Debian it is after it, and what is before has this mark.
    const version = try arena.dupe(u8, about.version);
    std.mem.replaceScalar(u8, version, '-', '~');
    try writer.print("Package: {s}\nVersion: {s}\nArchitecture: {s}\nMaintainer: {s}\n", .{
        try package_name(arena, program),
        version,
        architecture_of(about.processor).?,
        about.maintainer,
    });
    var size: u64 = 0;
    for (pieces) |piece| size += piece.bytes.len;
    try writer.print("Installed-Size: {d}\nDepends: ", .{std.math.divCeil(u64, size, 1024) catch
        unreachable});
    try writer.writeAll(if (about.libc.len > 0) "libc6 (>= " else "libc6");
    if (about.libc.len > 0) try writer.print("{s})", .{about.libc});
    for (libraries) |name| try writer.print(", {s}", .{name});
    for (about.depends.items) |name| try writer.print(", {s}", .{name});
    // The driver is of each graphics card, and this has the ones that are free.
    // The last three are only for X11, and are opened when there is no Wayland.
    try writer.writeAll("\nRecommends: mesa-vulkan-drivers, libxcb1, libxkbcommon-x11-0, " ++
        "libxcb-cursor0\nSection: misc\nPriority: optional\n");
    const line = if (about.comment.len > 0) about.comment else about.name;
    try writer.print("Description: {s}\n", .{line});
    return file.written();
}

/// Only small letters, digits and three marks, and two of them at least.
pub fn package_name(arena: std.mem.Allocator, program: []const u8) ![]const u8 {
    const name = try std.ascii.allocLowerString(arena, program);
    std.mem.replaceScalar(u8, name, '_', '-');
    if (name.len < 2) return refuse("\"{s}\" is too short to name a .deb", .{program});
    if (!std.ascii.isAlphanumeric(name[0]))
        return refuse("a .deb cannot be called as \"{s}\": a letter or a digit first", .{program});
    return name;
}

/// The kind of archive that `ar` makes, where every number is written in letters.
fn archive_of(arena: std.mem.Allocator, members: []const Member) ![]const u8 {
    var file: std.Io.Writer.Allocating = .init(arena);
    const writer = &file.writer;
    try writer.writeAll("!<arch>\n");
    for (members) |member| {
        // The time, and the numbers of who it is of.
        try writer.print("{s: <16}{d: <12}{d: <6}{d: <6}{s: <8}{d: <10}`\n", .{
            member.name, 0, 0, 0, "100644", member.bytes.len,
        });
        try writer.writeAll(member.bytes);
        if (member.bytes.len % 2 == 1) try writer.writeByte('\n');
    }
    return file.written();
}

const expect_text = std.testing.expectEqualStrings;
const refused = std.testing.expectError;

const notes: About = .{
    .id = "org.example.notes",
    .name = "Notes",
    .version = "1.2.0",
    .deb = "notes.deb",
    .maintainer = "Ana <ana@example.org>",
    .processor = "aarch64",
    .libc = "2.39",
};

test "deb: what it says of itself" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var about = notes;
    about.comment = "Write things down";
    about.version = "1.2.0-rc.1";
    try about.depends.append(arena.allocator(), "libpipewire-0.3-0 (>= 1.0)");
    try about.check();
    const letters: [1025]u8 = @splat('a');
    try expect_text(
        \\Package: my-notes
        \\Version: 1.2.0~rc.1
        \\Architecture: arm64
        \\Maintainer: Ana <ana@example.org>
        \\Installed-Size: 2
        \\Depends: libc6 (>= 2.39), libfontconfig1, libfreetype6, libharfbuzz0b, libvulkan1,
    ++ " libwayland-client0, libxkbcommon0, libpipewire-0.3-0 (>= 1.0)\n" ++
        \\Recommends: mesa-vulkan-drivers, libxcb1, libxkbcommon-x11-0, libxcb-cursor0
        \\Section: misc
        \\Priority: optional
        \\Description: Write things down
        \\
    , try control(arena.allocator(), &about, "My_Notes", &.{
        .{ .path = "bin/notes", .bytes = &letters },
    }));
}

test "deb: what Debian would not take is refused" {
    try notes.check();
    const Wrong = std.meta.FieldEnum(About);
    inline for ([_]struct { Wrong, []const u8 }{
        .{ .maintainer, "" },
        .{ .maintainer, "Ana" },
        .{ .maintainer, "<ana@example.org>" },
        .{ .maintainer, "Ana ana@example.org" },
        .{ .maintainer, "Ana <ana@example.org> x" },
        .{ .maintainer, "Ana\nDepends: x <ana@example.org>" },
        .{ .version, "v1" },
        .{ .processor, "wasm32" },
        .{ .libc, "2.39)" },
    }) |wrong| {
        var about = notes;
        @field(about, @tagName(wrong[0])) = wrong[1];
        try refused(error.Refused, about.check());
        // Nobody asks these of an app without a `.deb`.
        about.deb = "";
        try about.check();
    }
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", "a", "libx\nPre-Depends: y", "libx, liby" }) |name| {
        var about = notes;
        try about.depends.append(arena.allocator(), name);
        try refused(error.Refused, about.check());
    }
    try refused(error.Refused, package_name(arena.allocator(), "a"));
}

fn expect_last(archive: []const u8, path: []const u8) !void {
    var input: std.Io.Reader = .fixed(archive);
    var room: [std.compress.flate.max_window_len]u8 = undefined;
    var plain: std.compress.flate.Decompress = .init(&input, .gzip, &room);
    var names: [2][256]u8 = undefined;
    var iterator: std.tar.Iterator = .init(&plain.reader, .{
        .file_name_buffer = &names[0],
        .link_name_buffer = &names[1],
    });
    var last: [256]u8 = undefined;
    var size: usize = 0;
    while (try iterator.next()) |file| {
        size = file.name.len;
        @memcpy(last[0..size], file.name);
    }
    try expect_text(path, last[0..size]);
}

test "deb: three files in the order that dpkg reads them, each one at an even place" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const pieces = [_]Piece{.{ .path = "bin/notes", .bytes = "program", .runs = true }};
    const bytes = try write(arena.allocator(), &notes, "notes", &pieces);
    try std.testing.expectEqualSlices(
        u8,
        bytes,
        try write(arena.allocator(), &notes, "notes", &pieces),
    );
    try expect_text("!<arch>\n", bytes[0..8]);
    var at: usize = 8;
    for ([_][]const u8{ "debian-binary", "control.tar.gz", "data.tar.gz" }) |name| {
        try std.testing.expectEqual(0, at % 2);
        const header = bytes[at..][0..60];
        try expect_text(name, std.mem.trimEnd(u8, header[0..16], " "));
        try expect_text("`\n", header[58..]);
        const size = try std.fmt.parseInt(usize, std.mem.trimEnd(u8, header[48..58], " "), 10);
        const inside = bytes[at + 60 ..][0..size];
        if (at == 8) try expect_text("2.0\n", inside);
        if (std.mem.eql(u8, name, "control.tar.gz")) try expect_last(inside, "./control");
        if (std.mem.eql(u8, name, "data.tar.gz")) try expect_last(inside, "./usr/bin/notes");
        at += 60 + size + size % 2;
    }
    try std.testing.expectEqual(bytes.len, at);
}

test "deb: a file of an odd size leaves the next one at an even place" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const bytes = try archive_of(arena.allocator(), &.{
        .{ .name = "a", .bytes = "odd" },
        .{ .name = "b", .bytes = "even" },
    });
    try expect_text("odd\nb ", bytes[8 + 60 ..][0..6]);
    try std.testing.expectEqual(8 + 60 + 4 + 60 + 4, bytes.len);
}
