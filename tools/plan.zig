//! plan verify --ledger FILE...   Fails when the plan, its registry and what ran disagree. With
//!                                `--elsewhere FILE`, other computers run the checks of that file,
//!                                and it says how many they are.
//! plan release --ledger FILE...  Also says what 1.0 still needs, and fails while there is any.
//! plan digest                    Identifies the current source, for files in `evidence/`.
//!
//! Runs from the root of the repository.

const std = @import("std");
const plan_rules = @import("plan_rules.zig");
const registry = @import("registry.zig");

const file_size_max = 1 << 24;
const requirements_path = "plan/requirements.zon";
const ledger_away = @import("ledger.zig").away;
const bugs_path = "tests/bugs.zon";

const Repository = struct {
    arena: std.mem.Allocator,
    io: std.Io,

    fn read(repository: Repository, path: []const u8) ![:0]const u8 {
        const limit: std.Io.Limit = .limited(file_size_max);
        const cwd = std.Io.Dir.cwd();
        return cwd.readFileAllocOptions(repository.io, path, repository.arena, limit, .of(u8), 0);
    }

    fn read_zon(repository: Repository, comptime T: type, path: []const u8) !T {
        var diagnostics: std.zon.parse.Diagnostics = undefined;
        return std.zon.parse.fromSlice(T, .{
            .gpa = repository.arena,
            .arena = repository.arena,
            .source = try repository.read(path),
            .diagnostics = &diagnostics,
        }) catch |failure| {
            if (failure == error.ParseZon) diagnostics.log(path);
            return failure;
        };
    }

    /// Sorted names of what a directory holds. A directory that does not exist yet holds nothing.
    fn list(
        repository: Repository,
        path: []const u8,
        kind: std.Io.File.Kind,
    ) ![]const []const u8 {
        const options: std.Io.Dir.OpenOptions = .{ .iterate = true };
        var directory = std.Io.Dir.cwd().openDir(repository.io, path, options) catch |failure| {
            if (failure == error.FileNotFound) return &.{};
            return failure;
        };
        defer directory.close(repository.io);
        var names: std.ArrayList([]const u8) = .empty;
        var iterator = directory.iterate();
        while (try iterator.next(repository.io)) |entry| {
            if (entry.kind != kind) continue;
            try names.append(repository.arena, try repository.arena.dupe(u8, entry.name));
        }
        std.mem.sort([]const u8, names.items, {}, less_than);
        return names.items;
    }
};

pub fn main(init: std.process.Init) !void {
    const repository: Repository = .{ .arena = init.arena.allocator(), .io = init.io };
    const arguments = try init.minimal.args.toSlice(repository.arena);
    if (arguments.len < 2) return error.MissingCommand;
    const Command = enum { verify, release, digest };
    const command = std.meta.stringToEnum(Command, arguments[1]) orelse return error.UnknownCommand;
    if (command == .digest) {
        std.debug.print("{s}\n", .{try source_digest(repository)});
        return;
    }
    const input = try read_input(repository, arguments[2..]);
    const result = try plan_rules.judge_plan(repository.arena, input);
    report(input, result, command == .release);
    if (result.problems.items.len > 0) std.process.exit(1);
    const missing = result.outstanding.items.len + result.older.items.len;
    if (command == .release and missing > 0) std.process.exit(1);
}

fn report(input: plan_rules.Input, result: plan_rules.Result, is_release: bool) void {
    for (result.problems.items) |text| std.debug.print("plan: {s}\n", .{text});
    if (is_release) {
        for (result.outstanding.items) |text| std.debug.print("before 1.0: {s}\n", .{text});
        for (result.older.items) |text| std.debug.print("before 1.0: {s}; repeat it\n", .{text});
    }
    if (input.messages == null) {
        std.debug.print("plan: without the history of git, nobody looked at which issues the " ++
            "commits fix\n", .{});
    }
    std.debug.print("plan: {d} proven, {d} still needed by 1.0, {d} left to review; " ++
        "{d} errors that something would notice\n", .{
        result.states.get(.satisfied),
        result.states.get(.waiting),
        result.states.get(.review),
        input.bugs.len,
    });
    if (result.bugs_away > 0) std.debug.print("plan: {d} of those errors only have tests of " ++
        "Windows or of a Mac, which did not run here\n", .{result.bugs_away});
}

fn read_input(repository: Repository, arguments: []const [:0]const u8) !plan_rules.Input {
    if (arguments.len % 2 != 0) return error.MissingValue;
    var ledger: std.ArrayList([]const u8) = .empty;
    var away: std.ArrayList([]const u8) = .empty;
    try append_away(repository, &away);
    for (0..arguments.len / 2) |pair| {
        const is_elsewhere = std.mem.eql(u8, arguments[pair * 2], "--elsewhere");
        const is_ledger = std.mem.eql(u8, arguments[pair * 2], "--ledger");
        if (!is_ledger and !is_elsewhere) return error.UnknownFlag;
        const text = try repository.read(arguments[pair * 2 + 1]);
        const before = ledger.items.len;
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            // What this computer cannot do, such as to count instructions.
            if (std.mem.cutPrefix(u8, line, ledger_away)) |name| {
                try away.append(repository.arena, name);
            } else try ledger.append(repository.arena, line);
        }
        if (is_elsewhere) std.debug.print("plan: {d} checks did not run here: another computer " ++
            "has to run them\n", .{ledger.items.len - before});
    }
    const bugs = try repository.read_zon(registry.Bugs, bugs_path);
    return .{
        .plan = try repository.read("PLAN.md"),
        .registry = try repository.read_zon(registry.Registry, requirements_path),
        .ledger = ledger.items,
        .decisions = try read_decisions(repository),
        .evidence = try read_evidence(repository),
        .bugs = bugs.fixed,
        .bugs_before_general = bugs.before_general,
        .away = away.items,
        .no_errors = bugs.no_errors,
        .messages = try read_messages(repository, bugs.since),
        .source_digest = try source_digest(repository),
    };
}

fn read_decisions(repository: Repository) ![]const plan_rules.Decision {
    var decisions: std.ArrayList(plan_rules.Decision) = .empty;
    for (try repository.list("docs/adr", .file)) |name| {
        if (name.len < 4) return error.DecisionWithoutNumber;
        const path = try std.fmt.allocPrint(repository.arena, "docs/adr/{s}", .{name});
        const text = try repository.read(path);
        try decisions.append(repository.arena, .{ .number = name[0..4], .text = text });
    }
    return decisions.items;
}

fn append_away(repository: Repository, names: *std.ArrayList([]const u8)) !void {
    const systems = [_][2][]const u8{
        .{ "src/platform/windows", "windows_test" },
        .{ "src/platform/macos", "mac_test" },
        .{ "src/gpu/metal", "mac_test" },
        .{ "src/runtime/mac_fonts_test.zig", "mac_test" },
        .{ "src/runtime/voice_over_test.zig", "mac_test" },
    };
    for (systems) |system| {
        var paths: std.ArrayList([]const u8) = .empty;
        if (std.mem.endsWith(u8, system[0], ".zig")) {
            try paths.append(repository.arena, system[0]);
        } else try append_files(repository, system[0], &paths);
        for (paths.items) |path| {
            if (!std.mem.endsWith(u8, path, ".zig")) continue;
            var lines = std.mem.tokenizeScalar(u8, try repository.read(path), '\n');
            while (lines.next()) |line| {
                const rest = std.mem.cutPrefix(u8, line, "test \"") orelse continue;
                const name, _ = std.mem.cutScalarLast(u8, rest, '"') orelse continue;
                try names.append(repository.arena, try std.fmt.allocPrint(
                    repository.arena,
                    "{s}.{s}",
                    .{ system[1], name },
                ));
            }
        }
    }
}

fn read_evidence(repository: Repository) ![]const plan_rules.Evidence {
    var list: std.ArrayList(plan_rules.Evidence) = .empty;
    const extension = ".zon";
    for (try repository.list("evidence", .file)) |name| {
        if (!std.mem.endsWith(u8, name, extension)) continue;
        const path = try std.fmt.allocPrint(repository.arena, "evidence/{s}", .{name});
        const value = try repository.read_zon(registry.Evidence, path);
        const runs = switch (value.claim) {
            .attested => &.{},
            .measured => |measured| try read_runs(repository, measured.runs),
        };
        const id = name[0 .. name.len - extension.len];
        try list.append(repository.arena, .{ .id = id, .value = value, .runs = runs });
    }
    return list.items;
}

fn read_runs(repository: Repository, names: []const []const u8) ![]const []const u64 {
    const runs = try repository.arena.alloc([]const u64, names.len);
    for (runs, names) |*run, name| {
        const path = try std.fmt.allocPrint(repository.arena, "evidence/{s}", .{name});
        var samples: std.ArrayList(u64) = .empty;
        var lines = std.mem.tokenizeScalar(u8, try repository.read(path), '\n');
        while (lines.next()) |line| {
            try samples.append(repository.arena, try std.fmt.parseInt(u64, line, 10));
        }
        run.* = samples.items;
    }
    return runs;
}

/// Null without `git`, or when what was cloned does not go so far back.
fn read_messages(repository: Repository, since: []const u8) !?[]const []const u8 {
    const arena = repository.arena;
    const range = try std.fmt.allocPrint(arena, "{s}..HEAD", .{since});
    const result = std.process.run(arena, repository.io, .{
        .argv = &.{ "git", "log", "-z", "--format=%B", range },
        .stdout_limit = .limited(file_size_max),
    }) catch |failure| switch (failure) {
        error.FileNotFound => return null,
        else => return failure,
    };
    if (result.term != .exited or result.term.exited != 0) return null;
    var messages: std.ArrayList([]const u8) = .empty;
    var each = std.mem.tokenizeScalar(u8, result.stdout, 0);
    while (each.next()) |message| try messages.append(arena, message);
    return messages.items;
}

/// Covers what changes the behavior of the program: the source, the shaders and the build.
fn source_digest(repository: Repository) ![]const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.appendSlice(repository.arena, &.{ "build.zig", "build.zig.zon", "plan/layers.zon" });
    const roots = [_][]const u8{ "build", "src", "shaders" };
    for (roots) |root| try append_files(repository, root, &paths);
    std.mem.sort([]const u8, paths.items, {}, less_than);

    var hasher: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (paths.items) |path| {
        const text = try repository.read(path);
        // The sizes keep the end of one file from passing for the start of the next.
        var sizes: [16]u8 = undefined;
        std.mem.writeInt(u64, sizes[0..8], path.len, .little);
        std.mem.writeInt(u64, sizes[8..16], text.len, .little);
        hasher.update(&sizes);
        hasher.update(path);
        hasher.update(text);
    }
    const digest = hasher.finalResult();
    return std.fmt.allocPrint(repository.arena, "{x}", .{digest[0..16]});
}

fn append_files(repository: Repository, root: []const u8, paths: *std.ArrayList([]const u8)) !void {
    const options: std.Io.Dir.OpenOptions = .{ .iterate = true };
    var directory = std.Io.Dir.cwd().openDir(repository.io, root, options) catch |failure| {
        if (failure == error.FileNotFound) return;
        return failure;
    };
    defer directory.close(repository.io);
    var walker = try directory.walk(repository.arena);
    defer walker.deinit();
    while (try walker.next(repository.io)) |entry| {
        if (entry.kind != .file) continue;
        const path = try std.fmt.allocPrint(repository.arena, "{s}/{s}", .{ root, entry.path });
        try paths.append(repository.arena, path);
    }
}

fn less_than(_: void, left: []const u8, right: []const u8) bool {
    return std.mem.order(u8, left, right) == .lt;
}

test {
    _ = plan_rules;
}
