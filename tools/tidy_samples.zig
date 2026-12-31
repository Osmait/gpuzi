//! For every rule, code that breaks it and the closest code that does not. The broken one must trip
//! that rule and no other; the good one must trip none.

const std = @import("std");
const registry = @import("registry.zig");
const source_rules = @import("tidy_source.zig");
const tidy = @import("tidy.zig");
const tree_rules = @import("tidy_tree.zig");
const upkeep_rules = @import("tidy_upkeep.zig");
const File = tidy.File;
const Rule = tidy.Rule;

const Sample = struct { bad: []const File, good: []const File };

const layers = [_]registry.Layer{
    .{ .name = "core", .implemented = true, .deterministic = true, .imports = &.{} },
    .{ .name = "text", .implemented = false, .deterministic = true, .imports = &.{} },
};

/// One file in the place where most rules apply: the root of a deterministic layer.
fn source(comptime text: [:0]const u8) []const File {
    return &.{.{ .path = "src/core/core.zig", .text = text, .deterministic = true }};
}

fn file(comptime path: []const u8, comptime text: [:0]const u8) []const File {
    return &.{.{ .path = path, .text = text }};
}

fn repeat(comptime text: []const u8, comptime count: u32) [:0]const u8 {
    @setEvalBranchQuota(20_000);
    comptime var result: [:0]const u8 = "";
    inline for (0..count) |_| result = result ++ text;
    return result;
}

/// `init` demands a value for every rule.
const samples = std.EnumArray(Rule, Sample).init(.{
    .line_length = .{
        .bad = source("//" ++ repeat("x", 99) ++ "\n"),
        .good = source("//" ++ repeat("é", 98) ++ "\n"),
    },
    .function_length = .{
        .bad = source("fn long() void {\n" ++ repeat("    work();\n", 69) ++ "}\n"),
        .good = source("fn long() void {\n" ++ repeat("    work();\n", 68) ++ "}\n"),
    },
    .function_name = .{
        .bad = source("fn doWork() void {}\nfn pool(T: type) type {\n    return T;\n}\n"),
        .good = source("fn do_work() void {}\nfn Pool(T: type) type {\n    return T;\n}\n"),
    },
    .recursion = .{
        .bad = source("fn walk(node: *Node) void {\n    node.walk();\n}\n"),
        .good = source("fn walk(node: *Node) void {\n    node.child.walk();\n}\n"),
    },
    .silent_catch = .{
        .bad = source("fn run() void {\n    work() catch {};\n}\n"),
        .good = source("fn run() void {\n    // It is only a hint.\n    work() catch {};\n}\n"),
    },
    .usize_field = .{
        .bad = source("const Node = struct { count: usize };\n"),
        .good = source("const Node = struct { count: u32, bytes: []const u8 };\n"),
    },
    .todo_issue = .{
        .bad = source("// TO" ++ "DO: later\n"),
        .good = source("// TO" ++ "DO(#12): later\n"),
    },
    .debug_assert = .{
        .bad = source("const assert = std.debug.assert;\n"),
        .good = source("const assert = stdx.assert; // Not std.debug.assert.\n"),
    },
    .marked_reserve = .{
        .bad = source("fn init(allocator: A) !T {\n    return allocator.alloc(u8, 9);\n}\n"),
        .good = source("fn init(allocator: A) !T {\n" ++
            "    return stdx.reserve(allocator, u8, 9);\n}\n" ++
            "test \"it\" {\n    allocator.free(try allocator.alloc(u8, 9));\n}\n"),
    },
    .log_scope = .{
        .bad = source("fn run() void {\n    std.log.warn(\"late\", .{});\n}\n"),
        .good = source("fn run() void {\n    stdx.log.warn(\"late\", .{});\n}\n"),
    },
    .float_mode = .{
        .bad = source("fn run() void {\n    @setFloatMode(.optimized);\n}\n"),
        .good = source("fn run() void {\n    @setFloatMode(.strict);\n}\n"),
    },
    .run_folder = .{
        .bad = source("fn add() void {\n    const run = b.addRunArtifact(a);\n}\n"),
        .good = source("fn add() void {\n    const run = b.addRunArtifact(a);\n" ++
            "    run.setCwd(b.path(\".\"));\n}\n"),
    },
    .ambient_nondeterminism = .{
        .bad = source("const Thread = std.Thread;\n"),
        .good = source("const eql = std.mem.eql;\n"),
    },
    .file_name = .{
        .bad = file("build/Tool.zig", "") ++ file("build.zig", "// Tool.zig"),
        .good = file("build/tool.zig", "") ++ file("build.zig", "// tool.zig"),
    },
    .dead_file = .{
        .bad = source("") ++ file("src/core/node.zig", ""),
        .good = source("const n = @import(\"node.zig\");\n") ++ file("src/core/node.zig", ""),
    },
    .unknown_layer = .{
        .bad = file("src/util/util.zig", ""),
        .good = file("src/core/core.zig", ""),
    },
    .script_language = .{
        .bad = file("tools/site/run.ts", ""),
        .good = file("docs/run.md", "") ++ file("site/src/run.ts", ""),
    },
    .dependency_allowlist = .{
        .bad = file("build.zig.zon", ".{ .dependencies = .{ .glfw = .{ .hash = \"a\" } } }"),
        .good = file("build.zig.zon", ".{ .dependencies = .{ .vulkan = .{ .hash = \"a\" } } }"),
    },
    .decision_record = .{
        .bad = file("docs/adr/0002-x.md", decision),
        .good = file("docs/adr/0001-x.md", decision),
    },
    .workflow_pinned = .{
        .bad = file(".github/workflows/ci.yml", permissions ++ "uses: actions/checkout@v7\n"),
        .good = file(
            ".github/workflows/ci.yml",
            permissions ++ "uses: actions/checkout@" ++ repeat("a", 40) ++ " # v7\n",
        ),
    },
    .nightly_seeds = .{
        .bad = file(nightly, schedule ++ permissions ++ simulate ++ "\"7\" --seeds 9\n"),
        .good = file(nightly, schedule ++ permissions ++ simulate ++ new_seeds),
    },
    .broken_link = .{
        .bad = file("docs/a.md", "See [it](../b.md)."),
        .good = file("docs/a.md", "See [it](a.md#b), [that](../docs) and [more](https://a.b/c)."),
    },
    .unused_function = .{
        .bad = source("// alone\nfn alone() void {}\n"),
        .good = source("fn helped() void {}\ntest {\n    helped();\n}\n"),
    },
    .repeated_code = .{
        .bad = twice(upkeep_rules.repeated_tokens / 4 - 1),
        .good = twice(upkeep_rules.repeated_tokens / 4 - 2),
    },
    .file_length = .{
        .bad = source(repeat("\n", 2_001)),
        .good = source(repeat("\n", 2_000)),
    },
    .stale_fault = .{
        .bad = source("// one two\n") ++ file(upkeep_rules.faults_path, fault_of("three")),
        .good = source("// one two\n") ++ file(upkeep_rules.faults_path, fault_of("two")),
    },
});

fn fault_of(comptime find: []const u8) [:0]const u8 {
    return ".{.{ .name = \"a\", .layer = \"core\", .file = \"core.zig\", .find = \"" ++ find ++
        "\", .replace = \"\", .system = \"b\", .failure = \"C\" }}";
}

/// The same calls, of four tokens each, in two files. Four more around them are also equal.
fn twice(comptime calls: u32) []const File {
    @setEvalBranchQuota(20_000);
    comptime var one: [:0]const u8 = "const a = @import(\"node.zig\");\ncomptime {\n";
    comptime var other: [:0]const u8 = "var b = 1;\ncomptime {\n";
    inline for (0..calls) |index| {
        const call = std.fmt.comptimePrint("work{d}();\n", .{index});
        one = one ++ call;
        other = other ++ call;
    }
    const last = other ++ "}\n";
    return source(one ++ "}\n") ++ file("src/core/node.zig", last);
}

const nightly = tree_rules.nightly;
const schedule = "on:\n  schedule:\n    - cron: \"17 4 * * *\"\n";
const simulate = "run: zig build simulate -- run --seed ";
const too_many_seeds = "\"${GITHUB_RUN_ID}000000\" --seeds 200000\n";
const new_seeds = "\"${GITHUB_RUN_ID}000000\" --seeds 9 --processes 4\n";

const decision = "# Title\nStatus: proposed\nCloses: S3\n## Decision\n## Why\n";
const permissions = "on: push\npermissions:\n  contents: read\n";

/// The samples of the other rules have functions that nobody calls.
fn is_of_upkeep(rule: Rule) bool {
    return switch (rule) {
        .unused_function, .repeated_code, .file_length, .stale_fault => true,
        else => false,
    };
}

fn violations(
    arena: std.mem.Allocator,
    rule: Rule,
    files: []const File,
) !std.EnumArray(Rule, u32) {
    var report: tidy.Report = .{ .quiet = true };
    for (files) |item| {
        if (!std.mem.endsWith(u8, item.path, ".zig")) continue;
        try source_rules.check(arena, item, &report);
    }
    try tree_rules.check(arena, files, &layers, &report);
    if (is_of_upkeep(rule)) try upkeep_rules.check(arena, files, &report);
    return report.counts;
}

test "tidy: every rule rejects its bad sample and accepts its good one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (std.enums.values(Rule)) |rule| {
        errdefer std.debug.print("rule {t}\n", .{rule});
        const sample = samples.get(rule);
        const bad = try violations(arena.allocator(), rule, sample.bad);
        const good = try violations(arena.allocator(), rule, sample.good);
        for (std.enums.values(Rule)) |other| {
            try std.testing.expectEqual(0, good.get(other));
            try std.testing.expectEqual(other == rule, bad.get(other) > 0);
        }
    }
}

test "tidy: other ways to break a rule" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { rule: Rule, files: []const File }{
        .{ .rule = .recursion, .files = source("fn walk() void {\n    walk();\n}\n") },
        .{
            .rule = .silent_catch,
            .files = source("fn run() void {\n    work() catch |_| {};\n}\n"),
        },
        .{ .rule = .todo_issue, .files = source("// TO" ++ "DO(#): later\n") },
        .{ .rule = .ambient_nondeterminism, .files = source("const a = @intFromPtr(b);\n") },
        .{
            .rule = .dependency_allowlist,
            .files = file(
                "build.zig.zon",
                ".{ .dependencies = .{ .vulkan = .{ .url = \"v\" } } }",
            ),
        },
        .{
            .rule = .dependency_allowlist,
            .files = file("build.zig", "const a = b.linkSystemLibrary(\"glfw\");\n"),
        },
        .{
            // The package of Debian 13 does not have it.
            .rule = .dependency_allowlist,
            .files = file(
                "build.zig",
                "const a = \"staging/ext-background-effect/ext-background-effect-v1.xml\";\n",
            ),
        },
        .{
            .rule = .decision_record,
            .files = file("docs/adr/0001-x.md", "# Title\nStatus: proposed\n## Decision\n## Why\n"),
        },
        .{ .rule = .unknown_layer, .files = file("src/text/text.zig", "") },
        .{
            .rule = .stale_fault,
            .files = comptime source("// two two\n") ++
                file(upkeep_rules.faults_path, fault_of("two")),
        },
        .{
            .rule = .stale_fault,
            .files = comptime source("// two\n") ++ file("src/core/other_core.zig", "") ++
                file(upkeep_rules.faults_path, fault_of("two")),
        },
        .{
            .rule = .workflow_pinned,
            .files = file(".github/workflows/ci.yml", "on: push\n"),
        },
        .{
            .rule = .nightly_seeds,
            .files = file(nightly, permissions ++ simulate ++ new_seeds),
        },
        .{
            .rule = .nightly_seeds,
            .files = file(nightly, schedule ++ permissions ++ simulate ++ too_many_seeds),
        },
    };
    for (cases) |case| {
        errdefer std.debug.print("rule {t}: {s}\n", .{ case.rule, case.files[0].text });
        const found = try violations(arena.allocator(), case.rule, case.files);
        try std.testing.expect(found.get(case.rule) > 0);
    }
}
