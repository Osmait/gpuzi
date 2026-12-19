//! plan verify --ledger FILE...   Fails when the plan, its registry and what ran disagree.
//! plan gate --ledger FILE...     Also fails while anything is missing to close this phase.
//! plan digest                    Identifies the current source, for files in `evidence/`.
//!
//! Runs from the root of the repository.

const std = @import("std");
const plan_rules = @import("plan_rules.zig");
const registry = @import("registry.zig");

const file_size_max = 1 << 24;
const requirements_path = "plan/requirements.zon";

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
    const Command = enum { verify, gate, digest };
    const command = std.meta.stringToEnum(Command, arguments[1]) orelse return error.UnknownCommand;
    if (command == .digest) {
        std.debug.print("{s}\n", .{try source_digest(repository)});
        return;
    }
    const input = try read_input(repository, arguments[2..]);
    const result = try plan_rules.judge_plan(repository.arena, input);
    report(input, result, command == .gate);
    if (result.problems.items.len > 0) std.process.exit(1);
    if (command == .gate and result.outstanding.items.len > 0) std.process.exit(1);
}

fn report(input: plan_rules.Input, result: plan_rules.Result, gate: bool) void {
    const phase = input.registry.phase_current;
    for (result.problems.items) |text| std.debug.print("plan: {s}\n", .{text});
    if (gate) {
        for (result.outstanding.items) |text| std.debug.print("phase {d}: {s}\n", .{ phase, text });
    }
    std.debug.print("plan: phase {d}; {d} proven, {d} waiting ({d} for this phase), " ++
        "{d} left to review\n", .{
        phase,
        result.states.get(.satisfied),
        result.states.get(.waiting),
        result.outstanding.items.len,
        result.states.get(.review),
    });
}

fn read_input(repository: Repository, arguments: []const [:0]const u8) !plan_rules.Input {
    if (arguments.len % 2 != 0) return error.MissingValue;
    var ledger: std.ArrayList([]const u8) = .empty;
    for (0..arguments.len / 2) |pair| {
        if (!std.mem.eql(u8, arguments[pair * 2], "--ledger")) return error.UnknownFlag;
        const text = try repository.read(arguments[pair * 2 + 1]);
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| try ledger.append(repository.arena, line);
    }
    return .{
        .plan = try repository.read("PLAN.md"),
        .registry = try repository.read_zon(registry.Registry, requirements_path),
        .ledger = ledger.items,
        .decisions = try read_decisions(repository),
        .evidence = try read_evidence(repository),
        .layers = try repository.read_zon([]const registry.Layer, "plan/layers.zon"),
        .layers_present = try repository.list("src", .directory),
        .budgets = try read_phases(repository, "docs/budgets", ".md"),
        .explained = try read_phases(repository, "docs/phases", ".html"),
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

/// The numbers of the files called `phase-N`.
fn read_phases(
    repository: Repository,
    directory: []const u8,
    suffix: []const u8,
) ![]const u32 {
    var phases: std.ArrayList(u32) = .empty;
    for (try repository.list(directory, .file)) |name| {
        const prefix = "phase-";
        if (!std.mem.startsWith(u8, name, prefix)) return error.UnknownPhaseFile;
        if (!std.mem.endsWith(u8, name, suffix)) return error.UnknownPhaseFile;
        const digits = name[prefix.len .. name.len - suffix.len];
        try phases.append(repository.arena, try std.fmt.parseInt(u32, digits, 10));
    }
    return phases.items;
}

/// Covers what changes the behavior of the program: the source, the shaders and the build.
fn source_digest(repository: Repository) ![]const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.appendSlice(repository.arena, &.{ "build.zig", "build.zig.zon", "plan/layers.zon" });
    for ([_][]const u8{ "src", "shaders" }) |root| try append_files(repository, root, &paths);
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
