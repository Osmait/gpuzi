//! guide DIRECTORY DOCUMENT... Every piece of Zig in the documents of that directory, and in the
//! ones that are named, is in the file that the line before it names, so what somebody copies was
//! compiled. A name with a `_` between backquotes is in the API, in `build.zig` or in a piece of
//! code of the same document, so nobody looks for a function that is not there.

const std = @import("std");

const file_size_max = 1 << 20;
const fence = "```";
const named_start = "<!-- from ";
const named_end = " -->";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len < 2) return error.WrongArguments;
    const cwd = std.Io.Dir.cwd();
    var directory = try cwd.openDir(init.io, arguments[1], .{ .iterate = true });
    defer directory.close(init.io);
    const limit: std.Io.Limit = .limited(file_size_max);
    var found: Found = .{ .names = .{
        try cwd.readFileAlloc(init.io, "docs/api.txt", arena, limit),
        try cwd.readFileAlloc(init.io, "build.zig", arena, limit),
    } };
    var entries = directory.iterate();
    while (try entries.next(init.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".md")) continue;
        const document = try directory.readFileAlloc(init.io, entry.name, arena, limit);
        try found.look(arena, init.io, entry.name, document);
    }
    if (found.block_count == 0) return error.NothingToCheck;
    for (arguments[2..]) |name| {
        const before = found.block_count;
        try found.look(arena, init.io, name, try cwd.readFileAlloc(init.io, name, arena, limit));
        if (found.block_count == before) return error.NothingToCheck;
    }
    if (found.wrong_count > 0) return error.CodeDiffers;
}

/// Of Zig itself, and a field of the program that stands for the desktop in a test.
const others = [_][]const u8{ "std_options", "log_scope_levels", "hidden_windows" };

const Found = struct {
    /// Where the names of gpuzi are.
    names: [2][]const u8,
    block_count: u32 = 0,
    wrong_count: u32 = 0,

    fn look(
        found: *Found,
        arena: std.mem.Allocator,
        io: std.Io,
        name: []const u8,
        document: []const u8,
    ) !void {
        const limit: std.Io.Limit = .limited(file_size_max);
        var blocks: Blocks = .{ .lines = std.mem.splitScalar(u8, document, '\n') };
        while (blocks.next()) |block| {
            found.block_count += 1;
            const source = if (block.path) |path|
                std.Io.Dir.cwd().readFileAlloc(io, path, arena, limit) catch null
            else
                null;
            if (source) |text| if (has(text, block.code)) continue;
            found.wrong_count += 1;
            const path = block.path orelse "a file that it does not name";
            const format = "{s}:{d}: this code is not in {s}\n";
            std.debug.print(format, .{ name, block.line, path });
        }
        var words: Words = .{ .lines = std.mem.splitScalar(u8, document, '\n') };
        while (words.next()) |word| {
            if (has_word(found.names[0], word) or has_word(found.names[1], word)) continue;
            const is_other = for (others) |other| {
                if (std.mem.eql(u8, other, word)) break true;
            } else false;
            if (is_other) continue;
            // What a sample defines or uses was compiled.
            if (is_in_code(document, word)) continue;
            found.wrong_count += 1;
            std.debug.print("{s}:{d}: nothing is called `{s}`\n", .{ name, words.line, word });
        }
    }
};

/// The names with a `_` that are between backquotes, outside of the pieces of code.
const Words = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    line: u32 = 0,
    is_code: bool = false,
    rest: []const u8 = "",
    is_quoted: bool = false,

    fn next(words: *Words) ?[]const u8 {
        while (true) {
            while (words.rest.len > 0) {
                const end = for (words.rest, 0..) |byte, index| {
                    if (!is_of_word(byte)) break index;
                } else words.rest.len;
                const word = words.rest[0..end];
                if (end == 0 and words.rest[0] == '`') words.is_quoted = !words.is_quoted;
                words.rest = words.rest[@max(end, 1)..];
                if (words.is_quoted and is_name(word, words.rest)) return word;
            }
            const line = words.lines.next() orelse return null;
            words.line += 1;
            words.is_quoted = false;
            const is_fence = std.mem.startsWith(u8, line, fence);
            if (is_fence) words.is_code = !words.is_code;
            if (!is_fence and !words.is_code) words.rest = line;
        }
    }
};

/// Not of a file, such as `a_b.zig` and `app_1.2.0.deb`, nor of the system, in capital letters.
fn is_name(word: []const u8, rest: []const u8) bool {
    if (word.len == 0 or std.ascii.isDigit(word[0])) return false;
    if (std.mem.indexOfScalar(u8, std.mem.trim(u8, word, "_"), '_') == null) return false;
    if (std.mem.startsWith(u8, rest, ".zig")) return false;
    if (rest.len > 1 and rest[0] == '.' and std.ascii.isDigit(rest[1])) return false;
    return for (word) |byte| {
        if (std.ascii.isLower(byte)) break true;
    } else false;
}

fn is_of_word(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

fn has_word(text: []const u8, word: []const u8) bool {
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, text, start, word)) |at| {
        start = at + word.len;
        const is_start = at == 0 or !is_of_word(text[at - 1]);
        if (is_start and (start == text.len or !is_of_word(text[start]))) return true;
    }
    return false;
}

fn is_in_code(document: []const u8, word: []const u8) bool {
    var pieces = std.mem.splitSequence(u8, document, fence);
    _ = pieces.first();
    while (pieces.next()) |code| {
        if (has_word(code, word)) return true;
        _ = pieces.next();
    }
    return false;
}

const Block = struct { path: ?[]const u8, line: u32, code: []const u8 };

/// The blocks of Zig of a document. Those of other languages are only for reading.
const Blocks = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    line: u32 = 0,

    fn next(blocks: *Blocks) ?Block {
        var path: ?[]const u8 = null;
        while (blocks.take()) |line| {
            if (std.mem.startsWith(u8, line, fence)) {
                const is_zig = std.mem.eql(u8, line, fence ++ "zig");
                const start = blocks.lines.index orelse blocks.lines.buffer.len;
                const number = blocks.line;
                var end = start;
                while (blocks.take()) |inside| {
                    if (std.mem.eql(u8, inside, fence)) break;
                    end = blocks.lines.index orelse blocks.lines.buffer.len;
                }
                const code = blocks.lines.buffer[start..end];
                if (is_zig) return .{ .path = path, .line = number, .code = code };
            }
            path = name_in(line);
        }
        return null;
    }

    fn take(blocks: *Blocks) ?[]const u8 {
        const line = blocks.lines.next() orelse return null;
        blocks.line += 1;
        return line;
    }
};

fn name_in(line: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, named_start)) return null;
    if (!std.mem.endsWith(u8, line, named_end)) return null;
    return line[named_start.len .. line.len - named_end.len];
}

/// Whether the lines of `code` are in `source`, one after the other. All of them may be further to
/// the right there, by as much.
fn has(source: []const u8, code: []const u8) bool {
    if (std.mem.trim(u8, code, " \n").len == 0) return false;
    var start: usize = 0;
    while (true) {
        if (starts_with(source[start..], code)) return true;
        const line_end = std.mem.indexOfScalarPos(u8, source, start, '\n') orelse return false;
        start = line_end + 1;
    }
}

fn starts_with(source: []const u8, code: []const u8) bool {
    var there = std.mem.splitScalar(u8, source, '\n');
    var here = std.mem.splitScalar(u8, std.mem.trimEnd(u8, code, "\n"), '\n');
    var indent: ?usize = null;
    while (here.next()) |wanted| {
        const found = there.next() orelse return false;
        if (wanted.len == 0) {
            if (found.len > 0) return false;
            continue;
        }
        if (!std.mem.endsWith(u8, found, wanted)) return false;
        const before = found[0 .. found.len - wanted.len];
        if (std.mem.trimStart(u8, before, " ").len > 0) return false;
        if (before.len != indent orelse before.len) return false;
        indent = before.len;
    }
    return true;
}

test "guide: code is found with any indent, and only whole and in order" {
    const source = "const a = 1;\nfn b() void {\n    if (a) {\n\n        c();\n    }\n}\n";
    try std.testing.expect(has(source, "if (a) {\n\n    c();\n}\n"));
    try std.testing.expect(has(source, "const a = 1;\n"));
    try std.testing.expect(!has(source, "if (a) {\n    c();\n}\n"));
    try std.testing.expect(!has(source, "if (a) {\n\nc();\n}\n"));
    try std.testing.expect(!has(source, "a = 1;\n"));
    try std.testing.expect(!has(source, "\n"));
}

test "guide: a name that nobody has is found, in its line" {
    const document = "`a_b` c_d\n```zig\nconst e_f = 1;\n```\n`x.g_h(1)` and `_i` `j`\n" ++
        "`e_f` `a_b.zig` `a_1.2` `A_B`";
    var words: Words = .{ .lines = std.mem.splitScalar(u8, document, '\n') };
    for ([_][]const u8{ "a_b", "g_h", "e_f" }, [_]u32{ 1, 5, 6 }) |expected, line| {
        try std.testing.expectEqualStrings(expected, words.next().?);
        try std.testing.expectEqual(line, words.line);
    }
    try std.testing.expectEqual(null, words.next());
    try std.testing.expect(is_in_code(document, "e_f"));
    try std.testing.expect(!is_in_code(document, "a_b"));
    try std.testing.expect(has_word("fn load_pixels(", "load_pixels"));
    try std.testing.expect(!has_word("fn load_pixels_now(", "load_pixels"));
}

test "guide: a block knows its file and its line" {
    const document = "# A\n<!-- from x.zig -->\n```zig\na\n```\n\n```sh\nb\n```\n```zig\nc\n```\n";
    var blocks: Blocks = .{ .lines = std.mem.splitScalar(u8, document, '\n') };
    const first = blocks.next().?;
    try std.testing.expectEqualStrings("x.zig", first.path.?);
    try std.testing.expectEqualStrings("a\n", first.code);
    try std.testing.expectEqual(3, first.line);
    try std.testing.expectEqual(null, blocks.next().?.path);
    try std.testing.expectEqual(null, blocks.next());
}
