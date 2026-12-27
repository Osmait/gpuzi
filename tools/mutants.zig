//! mutants MODULE... [--since REF] [--seconds N] [--seed N] [--jobs N]
//!
//! Puts one small mistake at a time in a copy of the code, and says which ones the tests of that
//! module do not notice. It is for whoever writes a change, and nothing depends on it: some
//! mistakes change nothing that anybody could see.
//!
//! With `--since` only the lines that changed from there on have mistakes.

const std = @import("std");

const file_size_max = 4 << 20;
const listed_max = 16 << 20;
/// Of git, and not inside of what it copies.
const copy_path = ".zig-cache/mutants";

/// What is there, and what is put instead. The first two characters of each side are spaces where
/// the operator has them, so that no part of another one is found.
const Swap = struct { find: []const u8, put: []const u8 };
const swaps = [_]Swap{
    .{ .find = " < ", .put = " <= " },
    .{ .find = " <= ", .put = " < " },
    .{ .find = " > ", .put = " >= " },
    .{ .find = " >= ", .put = " > " },
    .{ .find = " == ", .put = " != " },
    .{ .find = " and ", .put = " or " },
    .{ .find = " or ", .put = " and " },
    .{ .find = " + ", .put = " - " },
    .{ .find = " - ", .put = " + " },
    .{ .find = "@max(", .put = "@min(" },
    .{ .find = "@min(", .put = "@max(" },
    .{ .find = " true", .put = " false" },
    .{ .find = " false", .put = " true" },
};

const Asked = struct {
    modules: []const []const u8,
    since: ?[]const u8 = null,
    seconds: u32 = 300,
    seed: u64 = 1,
    jobs: []const u8 = "2",
};

/// Where a mistake goes. Without `put` the line goes away.
const Place = struct { module: []const u8, path: []const u8, line: u32, start: u32, swap: ?Swap };

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const asked = try parse(arena, try init.minimal.args.toSlice(arena));
    var copy = try copy_tree(arena, io);
    defer copy.close(io);
    var places: std.ArrayList(Place) = .empty;
    for (asked.modules) |module| try find_places(arena, io, &asked, module, &places);
    if (places.items.len == 0) {
        return std.debug.print("mutants: there is nothing to change\n", .{});
    }
    var prng: std.Random.DefaultPrng = .init(asked.seed);
    prng.random().shuffle(Place, places.items);
    const start = std.Io.Clock.awake.now(io);
    var tried: u32 = 0;
    var lived: u32 = 0;
    for (places.items) |place| {
        const now = std.Io.Clock.awake.now(io);
        if (start.durationTo(now).toSeconds() >= asked.seconds) break;
        const text = try copy.readFileAlloc(io, place.path, arena, .limited(file_size_max));
        const changed = try change(arena, text, place);
        try copy.writeFile(io, .{ .sub_path = place.path, .data = changed.text });
        const result = try run_tests(arena, io, asked.jobs, place.module);
        try copy.writeFile(io, .{ .sub_path = place.path, .data = text });
        if (result == .does_not_compile) continue;
        tried += 1;
        if (result == .noticed) continue;
        lived += 1;
        std.debug.print("{s}:{d}: nobody notices\n  - {s}\n  + {s}\n", .{
            place.path, place.line + 1, changed.before, changed.after,
        });
    }
    std.debug.print("mutants: {d} of {d} mistakes were not noticed, of {d} places\n", .{
        lived, tried, places.items.len,
    });
}

fn parse(arena: std.mem.Allocator, words: []const [:0]const u8) !Asked {
    var modules: std.ArrayList([]const u8) = .empty;
    var asked: Asked = .{ .modules = &.{} };
    var index: usize = 1;
    while (index < words.len) : (index += 1) {
        const word = words[index];
        if (!std.mem.startsWith(u8, word, "--")) {
            try modules.append(arena, word);
            continue;
        }
        index += 1;
        if (index == words.len) return error.WrongArguments;
        const value = words[index];
        if (std.mem.eql(u8, word, "--since")) {
            asked.since = value;
        } else if (std.mem.eql(u8, word, "--seconds")) {
            asked.seconds = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, word, "--seed")) {
            asked.seed = try std.fmt.parseInt(u64, value, 10);
        } else if (std.mem.eql(u8, word, "--jobs")) {
            asked.jobs = value;
        } else return error.WrongArguments;
    }
    if (modules.items.len == 0) return error.NoModule;
    asked.modules = modules.items;
    return asked;
}

/// Everything that git knows of, as it is now, and nothing of what is built. What was compiled
/// there before is used again.
fn copy_tree(arena: std.mem.Allocator, io: std.Io) !std.Io.Dir {
    const cwd = std.Io.Dir.cwd();
    var copy = try cwd.createDirPathOpen(io, copy_path, .{});
    errdefer copy.close(io);
    const listed = try git(arena, io, &.{
        "ls-files", "--cached", "--others", "--exclude-standard",
    });
    var paths = std.mem.tokenizeScalar(u8, listed, '\n');
    while (paths.next()) |path| {
        if (std.fs.path.dirname(path)) |folder| try copy.createDirPath(io, folder);
        cwd.copyFile(path, copy, path, io, .{}) catch |failure| switch (failure) {
            // Taken away, and git was not told yet.
            error.FileNotFound => {},
            else => return failure,
        };
    }
    return copy;
}

fn git(arena: std.mem.Allocator, io: std.Io, words: []const []const u8) ![]const u8 {
    const all = try std.mem.concat(arena, []const u8, &.{ &.{"git"}, words });
    const result = try std.process.run(arena, io, .{
        .argv = all,
        .stdout_limit = .limited(listed_max),
    });
    if (result.term != .exited or result.term.exited != 0) return error.GitFailed;
    return result.stdout;
}

fn find_places(
    arena: std.mem.Allocator,
    io: std.Io,
    asked: *const Asked,
    module: []const u8,
    places: *std.ArrayList(Place),
) !void {
    const folder = try std.fmt.allocPrint(arena, "src/{s}", .{module});
    const listed = try git(arena, io, &.{ "ls-files", "--", folder });
    var paths = std.mem.tokenizeScalar(u8, listed, '\n');
    while (paths.next()) |path| {
        if (!std.mem.endsWith(u8, path, ".zig")) continue;
        if (std.mem.endsWith(u8, path, "_test.zig") or is_of_another_system(path)) continue;
        const cwd = std.Io.Dir.cwd();
        const text = try cwd.readFileAlloc(io, path, arena, .limited(file_size_max));
        const changed: ?[]const u8 = if (asked.since) |since|
            try git(arena, io, &.{ "diff", "--unified=0", since, "--", path })
        else
            null;
        try find_in(arena, module, path, text, changed, places);
    }
}

/// The tests of another system do not run here, so nobody could notice anything there.
fn is_of_another_system(path: []const u8) bool {
    const system = @import("builtin").os.tag;
    const is_mac = has_folder(path, "/macos/") or has_folder(path, "/metal/");
    return (is_mac and system != .macos) or (has_folder(path, "/windows/") and system != .windows);
}

fn has_folder(path: []const u8, folder: []const u8) bool {
    return std.mem.indexOf(u8, path, folder) != null;
}

/// The lines of code outside of the tests, and what each one may have wrong.
fn find_in(
    arena: std.mem.Allocator,
    module: []const u8,
    path: []const u8,
    text: []const u8,
    changed: ?[]const u8,
    places: *std.ArrayList(Place),
) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: u32 = 0;
    var is_test = false;
    while (lines.next()) |line| : (number += 1) {
        if (std.mem.startsWith(u8, line, "test ")) is_test = true;
        if (is_test) {
            if (std.mem.eql(u8, line, "}")) is_test = false;
            continue;
        }
        if (!may_change(line)) continue;
        if (changed) |diff| if (!is_in(diff, number + 1)) continue;
        const place: Place = .{
            .module = module,
            .path = path,
            .line = number,
            .start = 0,
            .swap = null,
        };
        if (is_whole(line)) try places.append(arena, place);
        for (swaps) |swap| {
            var from: usize = 0;
            while (std.mem.indexOfPos(u8, line, from, swap.find)) |start| {
                from = start + swap.find.len;
                var each = place;
                each.start = @intCast(start);
                each.swap = swap;
                try places.append(arena, each);
            }
        }
    }
}

/// An assertion that is wrong is noticed at once, and a comment never.
fn may_change(line: []const u8) bool {
    const code = std.mem.trimStart(u8, line, " ");
    if (code.len == 0 or code.len == line.len) return false;
    for ([_][]const u8{ "//", "\\\\", "assert(" }) |start| {
        if (std.mem.startsWith(u8, code, start)) return false;
    }
    for ([_][]const u8{ "comptime", "@import", "std.debug.print(", "log.warn(" }) |word| {
        if (std.mem.indexOf(u8, code, word) != null) return false;
    }
    return true;
}

/// One that gives something a value, and may go away as it is.
fn is_whole(line: []const u8) bool {
    const code = std.mem.trimStart(u8, line, " ");
    if (!std.mem.endsWith(u8, code, ";")) return false;
    const end = std.mem.indexOf(u8, code, " = ") orelse return false;
    for (code[0..end]) |byte| switch (byte) {
        'a'...'z', '0'...'9', '_', '.' => {},
        else => return false,
    };
    return end > 1;
}

/// Whether the line of now, counted from 1, is new in what `git diff --unified=0` says.
fn is_in(diff: []const u8, number: u32) bool {
    var lines = std.mem.splitScalar(u8, diff, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "@@ ")) continue;
        const plus = std.mem.indexOf(u8, line, " +") orelse continue;
        const rest = line[plus + 2 ..];
        const range = rest[0 .. std.mem.indexOfScalar(u8, rest, ' ') orelse continue];
        var numbers = std.mem.splitScalar(u8, range, ',');
        const first = std.fmt.parseInt(u32, numbers.first(), 10) catch continue;
        const count = std.fmt.parseInt(u32, numbers.next() orelse "1", 10) catch continue;
        if (number >= first and number - first < count) return true;
    }
    return false;
}

const Changed = struct { text: []const u8, before: []const u8, after: []const u8 };

fn change(arena: std.mem.Allocator, text: []const u8, place: Place) !Changed {
    var start: usize = 0;
    for (0..place.line) |_| {
        const end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse return error.NoSuchLine;
        start = end + 1;
    }
    const last = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
    const line = text[start..last];
    const after = if (place.swap) |swap| after: {
        if (!std.mem.startsWith(u8, line[place.start..], swap.find)) return error.NotTheSameLine;
        const parts = .{ line[0..place.start], swap.put, line[place.start + swap.find.len ..] };
        break :after try std.mem.concat(arena, u8, &parts);
    } else "";
    return .{
        .text = try std.mem.concat(arena, u8, &.{ text[0..start], after, text[last..] }),
        .before = std.mem.trimStart(u8, line, " "),
        .after = std.mem.trimStart(u8, after, " "),
    };
}

const Result = enum { noticed, not_noticed, does_not_compile };

fn run_tests(
    arena: std.mem.Allocator,
    io: std.Io,
    jobs: []const u8,
    module: []const u8,
) !Result {
    const only = try std.fmt.allocPrint(arena, "-Dmodule={s}", .{module});
    const at_once = try std.fmt.allocPrint(arena, "-j{s}", .{jobs});
    const result = try std.process.run(arena, io, .{
        .argv = &.{ "zig", "build", "test", only, at_once },
        .cwd = .{ .path = copy_path },
        .stderr_limit = .limited(listed_max),
        .stdout_limit = .limited(listed_max),
    });
    if (result.term == .exited and result.term.exited == 0) return .not_noticed;
    const does_not = std.mem.indexOf(u8, result.stderr, "compilation errors") != null;
    return if (does_not) .does_not_compile else .noticed;
}

test "mutants: what only another system runs is left alone" {
    try std.testing.expect(!is_of_another_system("src/platform/bus/bus.zig"));
    const system = @import("builtin").os.tag;
    const is_mac = is_of_another_system("src/gpu/metal/window.zig");
    try std.testing.expectEqual(system != .macos, is_mac);
    try std.testing.expectEqual(is_mac, is_of_another_system("src/platform/macos/surface.zig"));
    const is_windows = is_of_another_system("src/platform/windows/surface.zig");
    try std.testing.expectEqual(system != .windows, is_windows);
}

test "mutants: a mistake goes in one line, and only in code" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\const std = @import("std");
        \\fn of(a: u32) bool {
        \\    // a < 3
        \\    assert(a < 9);
        \\    other.count = 0;
        \\    return a < 3 and a > 1;
        \\}
        \\test "of" {
        \\    try expect(1 < 2);
        \\}
        \\
    ;
    var places: std.ArrayList(Place) = .empty;
    try find_in(arena, "core", "a.zig", text, null, &places);
    try std.testing.expectEqual(4, places.items.len);
    const without = try change(arena, text, places.items[0]);
    try std.testing.expectEqualStrings("other.count = 0;", without.before);
    try std.testing.expectEqualStrings("", without.after);
    const other = try change(arena, text, places.items[1]);
    try std.testing.expectEqualStrings("return a <= 3 and a > 1;", other.after);
    try std.testing.expectEqual(text.len + 1, other.text.len);
    // Only the lines that are new.
    places.clearRetainingCapacity();
    try find_in(arena, "core", "a.zig", text, "@@ -4,0 +5 @@ x\n+    other.count = 0;\n", &places);
    try std.testing.expectEqual(1, places.items.len);
    try std.testing.expect(!is_in("@@ -4,2 +3,0 @@\n", 3));
}
