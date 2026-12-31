//! Enforces the rules of docs/STYLE.md that `zig fmt` does not.
//!
//! Usage: tidy --layers FILE --ledger FILE, from the root of the repository.
//!
//! Every rule has a sample that breaks it and one that does not, in `tidy_samples.zig`. A rule
//! without samples does not compile.

const std = @import("std");
const builtin = @import("builtin");
const ledger = @import("ledger.zig");
const registry = @import("registry.zig");
const source_rules = @import("tidy_source.zig");
const tree_rules = @import("tidy_tree.zig");
const upkeep_rules = @import("tidy_upkeep.zig");

pub const Rule = enum {
    // One source file at a time, in `tidy_source.zig`.
    line_length,
    function_length,
    function_name,
    recursion,
    silent_catch,
    usize_field,
    todo_issue,
    debug_assert,
    marked_reserve,
    log_scope,
    float_mode,
    run_folder,
    ambient_nondeterminism,
    // The repository as a whole, in `tidy_tree.zig`.
    file_name,
    dead_file,
    unknown_layer,
    script_language,
    dependency_allowlist,
    decision_record,
    workflow_pinned,
    nightly_seeds,
    broken_link,
    // How easy it is to change, in `tidy_upkeep.zig`.
    unused_function,
    repeated_code,
    file_length,
    stale_fault,
};

pub const File = struct {
    path: []const u8,
    text: [:0]const u8,
    /// Whether it belongs to a layer that must behave the same on every run.
    deterministic: bool = false,
};

pub const Report = struct {
    counts: std.EnumArray(Rule, u32) = .initFill(0),
    quiet: bool = false,

    pub fn add(report: *Report, rule: Rule, path: []const u8, line: usize, note: []const u8) void {
        report.counts.getPtr(rule).* += 1;
        if (report.quiet) return;
        std.debug.print("{s}:{d}: {t}: {s}\n", .{ path, line, rule, note });
    }
};

const file_size_max = 1 << 20;
/// `experiments` and `.claude` hold other branches, checked out for convenience. The last four are
/// what building the website leaves (ADR 0162).
const skipped = [_][]const u8{
    ".claude", ".git",         ".zig-cache", "experiments", "zig-out", "zig-pkg",
    ".astro",  "node_modules", "dist",       ".vercel",
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 5) return error.WrongArguments;
    if (!std.mem.eql(u8, arguments[1], "--layers")) return error.WrongArguments;
    if (!std.mem.eql(u8, arguments[3], "--ledger")) return error.WrongArguments;
    const layers = try read_layers(arena, init.io, arguments[2]);
    const files = try read_files(arena, init.io, layers);

    var report: Report = .{};
    for (files) |file| {
        if (!std.mem.endsWith(u8, file.path, ".zig")) continue;
        try source_rules.check(arena, file, &report);
    }
    try tree_rules.check(arena, files, layers, &report);
    try upkeep_rules.check(arena, files, &report);
    // The rule looks inside the file, so without this deleting it would pass.
    const has_nightly = for (files) |file| {
        if (std.mem.eql(u8, file.path, tree_rules.nightly)) break true;
    } else false;
    if (!has_nightly) report.add(.nightly_seeds, tree_rules.nightly, 1, "is missing");

    var checks: std.ArrayList([]const u8) = .empty;
    var violations: u32 = 0;
    for (std.enums.values(Rule)) |rule| {
        violations += report.counts.get(rule);
        if (report.counts.get(rule) > 0) continue;
        try checks.append(arena, try std.fmt.allocPrint(arena, "tidy.{t}", .{rule}));
    }
    if (violations > 0) {
        std.debug.print("{d} violations in {d} files\n", .{ violations, files.len });
        std.process.exit(1);
    }
    try ledger.write(init.io, arguments[4], checks.items);
}

fn read_layers(arena: std.mem.Allocator, io: std.Io, path: []const u8) ![]const registry.Layer {
    const limit: std.Io.Limit = .limited(file_size_max);
    const cwd = std.Io.Dir.cwd();
    const text = try cwd.readFileAllocOptions(io, path, arena, limit, .of(u8), 0);
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice([]const registry.Layer, .{
        .gpa = arena,
        .arena = arena,
        .source = text,
        .diagnostics = &diagnostics,
    });
}

/// Every file that is ours, sorted by path so that reports come in the same order everywhere.
fn read_files(arena: std.mem.Allocator, io: std.Io, layers: []const registry.Layer) ![]File {
    var root = try std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true });
    defer root.close(io);
    var walker = try root.walkSelectively(arena);
    defer walker.deinit();
    var files: std.ArrayList(File) = .empty;
    while (try walker.next(io)) |entry| {
        const skip = for (skipped) |name| {
            if (std.mem.eql(u8, entry.basename, name)) break true;
        } else false;
        if (skip) continue;
        if (entry.kind == .directory) try walker.enter(io, entry);
        if (entry.kind != .file) continue;
        const path = try arena.dupe(u8, entry.path);
        const limit: std.Io.Limit = .limited(file_size_max);
        const text = try root.readFileAllocOptions(io, path, arena, limit, .of(u8), 0);
        const deterministic = is_deterministic(path, layers);
        try files.append(arena, .{ .path = path, .text = text, .deterministic = deterministic });
    }
    if (files.items.len == 0) return error.NothingToCheck;
    std.mem.sort(File, files.items, {}, struct {
        fn less_than(_: void, left: File, right: File) bool {
            return std.mem.order(u8, left.path, right.path) == .lt;
        }
    }.less_than);
    return files.items;
}

fn is_deterministic(path: []const u8, layers: []const registry.Layer) bool {
    const name = tree_rules.layer_of(path) orelse return false;
    for (layers) |layer| {
        if (std.mem.eql(u8, layer.name, name)) return layer.deterministic;
    }
    return false;
}

test {
    _ = source_rules;
    _ = tree_rules;
    _ = @import("tidy_samples.zig");
}
