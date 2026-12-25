//! For every rule, code that breaks it and the closest code that does not. The broken one must trip
//! that rule and no other; the good one must trip none.

const std = @import("std");
const registry = @import("registry.zig");
const source_rules = @import("tidy_source.zig");
const tidy = @import("tidy.zig");
const tree_rules = @import("tidy_tree.zig");
const File = tidy.File;
const Rule = tidy.Rule;

const Sample = struct { bad: []const File, good: []const File };

const layers = [_]registry.Layer{
    .{ .name = "core", .phase = 2, .implemented = true, .deterministic = true, .imports = &.{} },
    .{ .name = "text", .phase = 3, .implemented = false, .deterministic = true, .imports = &.{} },
};

/// One file in the place where most rules apply: the root of a deterministic layer.
fn source(comptime text: [:0]const u8) []const File {
    return &.{.{ .path = "src/core/core.zig", .text = text, .deterministic = true }};
}

fn file(comptime path: []const u8, comptime text: [:0]const u8) []const File {
    return &.{.{ .path = path, .text = text }};
}

fn repeat(comptime text: []const u8, comptime count: u32) []const u8 {
    comptime var result: []const u8 = "";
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
        .bad = file("tools/run.sh", ""),
        .good = file("docs/run.md", ""),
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
});

const nightly = tree_rules.nightly;
const schedule = "on:\n  schedule:\n    - cron: \"17 4 * * *\"\n";
const simulate = "run: zig build simulate -- run --seed ";
const too_many_seeds = "\"${GITHUB_RUN_ID}000000\" --seeds 200000\n";
const new_seeds = "\"${GITHUB_RUN_ID}000000\" --seeds 9 --processes 4\n";

const decision = "# Title\nStatus: proposed\nCloses: S3\n## Decision\n## Why\n";
const permissions = "on: push\npermissions:\n  contents: read\n";

fn violations(arena: std.mem.Allocator, files: []const File) !std.EnumArray(Rule, u32) {
    var report: tidy.Report = .{ .quiet = true };
    for (files) |item| {
        if (!std.mem.endsWith(u8, item.path, ".zig")) continue;
        try source_rules.check(arena, item, &report);
    }
    try tree_rules.check(arena, files, &layers, &report);
    return report.counts;
}

test "tidy: every rule rejects its bad sample and accepts its good one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (std.enums.values(Rule)) |rule| {
        errdefer std.debug.print("rule {t}\n", .{rule});
        const sample = samples.get(rule);
        const bad = try violations(arena.allocator(), sample.bad);
        const good = try violations(arena.allocator(), sample.good);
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
        const found = try violations(arena.allocator(), case.files);
        try std.testing.expect(found.get(case.rule) > 0);
    }
}
