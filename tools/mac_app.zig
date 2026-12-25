//! mac_app PROGRAM SOURCE VERSION FOLDER. Makes a bundle of an example for this Mac in that folder,
//! as `bundle.zig` does for any app, with an icon that is drawn here. `SOURCE` is the file with the
//! `main` of the program, and it says its identifier and its name, so nobody writes them twice.

const std = @import("std");
const bundle = @import("bundle.zig");
const icon = @import("mac_icon.zig");

const source_size_max = 1 << 20;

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
    const about: bundle.About = .{ .id = said.id, .name = said.title, .version = words[3] };
    try about.check();
    try bundle.make_mac(io, arena, words[1], words[4], &about, try icon.create(arena));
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

test {
    _ = icon;
}
