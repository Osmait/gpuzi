//! Every way in which the plan, its registry and reality can disagree.

const std = @import("std");
const builtin = @import("builtin");
const plan_rules = @import("plan_rules.zig");
const registry = @import("registry.zig");
const Input = plan_rules.Input;
const Verification = registry.Verification;

const commit = "0123456789012345678901234567890123456789";
const record = "# T\nStatus: proposed\nCloses: D1\n";

const attestation: registry.Evidence = .{
    .commit = commit,
    .source_digest = "now",
    .date = "2026-12-18",
    .claim = .{ .attested = .{ .by = "Ana", .statement = "The bar ran for a whole week." } },
};

/// A plan of one line and its only requirement.
fn one(comptime id: []const u8, verification: Verification) Input {
    const plan = "A rule [" ++ id ++ "].";
    const requirements = struct {
        var list: [1]registry.Requirement = undefined;
        const lock = plan_rules.lock_of(plan);
    };
    requirements.list[0] = .{ .id = id, .verification = verification };
    if (id[0] == 'G') requirements.list[0].lock = &requirements.lock;
    return .{
        .plan = plan,
        .registry = .{ .phase_current = 0, .requirements = &requirements.list },
        .ledger = &.{},
        .decisions = &.{},
        .evidence = &.{},
        .layers = &.{},
        .layers_present = &.{},
        .budgets = &.{},
        .explained = &.{ 0, 1 },
        .source_digest = "now",
    };
}

const Expected = struct { problem: ?[]const u8 = null, outstanding: u32 = 0 };

fn expect(input: Input, expected: Expected) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const result = try plan_rules.judge_plan(arena.allocator(), input);
    errdefer for (result.problems.items) |text| std.debug.print("found: {s}\n", .{text});
    if (expected.problem) |text| {
        try std.testing.expectEqual(1, result.problems.items.len);
        try std.testing.expect(std.mem.indexOf(u8, result.problems.items[0], text) != null);
    } else {
        try std.testing.expectEqual(0, result.problems.items.len);
    }
    try std.testing.expectEqual(expected.outstanding, result.outstanding.items.len);
}

test "plan: a requirement and its registration must match" {
    var input = one("T1", .{ .review = "the reviewer reads the names" });
    try expect(input, .{});
    input.plan = "A rule [T1]. Another [T2].";
    try expect(input, .{ .problem = "T2: in PLAN.md but nobody says how to verify it" });
    input.plan = "A rule [T1]. Again [T1].";
    try expect(input, .{ .problem = "T1: defined 2 times" });
    input.plan = "Nothing, only a [link](T1) and [text].";
    try expect(input, .{ .problem = "T1: defined 0 times" });
}

test "plan: a check that did not run proves nothing" {
    var input = one("T1", .{ .automatic = &.{"tidy.line_length"} });
    try expect(input, .{ .problem = "`tidy.line_length` did not run" });
    input.ledger = &.{"tidy.line_length"};
    try expect(input, .{});
}

test "plan: a unit test must pass in both modes" {
    var input = one("T1", .{ .automatic = &.{"test.stdx.a"} });
    input.ledger = &.{"test.stdx.a@debug"};
    try expect(input, .{ .problem = "did not run" });
    input.ledger = &.{ "test.stdx.a@debug", "test.stdx.a@safe" };
    try expect(input, .{});
}

test "plan: pending work blocks its own phase, and fails the build after it" {
    var input = one("T1", .{ .pending = .{ .phase = 1, .checks = &.{"gpu.clean"} } });
    try expect(input, .{});
    input.budgets = &.{ 1, 2 };
    input.registry.phase_current = 1;
    try expect(input, .{ .outstanding = 1 });
    input.registry.phase_current = 2;
    try expect(input, .{ .problem = "was due in phase 1" });
}

test "plan: a pending check that already runs must be promoted" {
    var input = one("T1", .{ .pending = .{ .phase = 1, .checks = &.{"gpu.clean"} } });
    input.ledger = &.{"gpu.clean"};
    try expect(input, .{ .problem = "`gpu.clean` runs now" });
}

test "plan: an acceptance criterion cannot change quietly" {
    var input = one("G1", .{ .attested = .{ .phase = 1 } });
    try expect(input, .{});
    input.plan = "A **rule** ◐ [G1].";
    try expect(input, .{});
    input.plan = "A weaker rule [G1].";
    try expect(input, .{ .problem = "its criterion changed" });
}

test "plan: a tick in the plan needs the work behind it" {
    var input = one("D1", .{ .recorded = .{ .phase = 1 } });
    input.plan = "Done ✔ [D1].";
    try expect(input, .{ .problem = "marked ✔" });
}

test "plan: a decision record and the registry must agree" {
    var input = one("D1", .{ .recorded = .{ .phase = 0, .adr = "0001" } });
    try expect(input, .{ .problem = "ADR 0001 does not close it" });
    input.decisions = &.{.{ .number = "0001", .text = record }};
    try expect(input, .{});
    input = one("D1", .{ .recorded = .{ .phase = 0 } });
    try expect(input, .{ .outstanding = 1 });
    input.decisions = &.{.{ .number = "0001", .text = record }};
    try expect(input, .{ .problem = "the registry does not", .outstanding = 1 });
}

test "plan: a layer cannot start before its phase, nor a phase without its budget" {
    var input = one("F2", .{ .review = "a reason that is long enough" });
    input.layers = &.{
        .{
            .name = "text",
            .phase = 1,
            .implemented = true,
            .deterministic = true,
            .imports = &.{},
        },
    };
    input.layers_present = &.{"text"};
    try expect(input, .{ .problem = "src/text: belongs to phase 1" });
    input.registry.phase_current = 1;
    try expect(input, .{ .problem = "docs/budgets/phase-1.md is missing" });
    input.budgets = &.{1};
    try expect(input, .{});
}

test "plan: a closed phase has a page that explains it" {
    var input = one("T1", .{ .review = "the reviewer reads the names" });
    input.registry.phase_current = 1;
    input.budgets = &.{1};
    input.explained = &.{};
    try expect(input, .{ .problem = "docs/phases/phase-0.html is missing" });
    input.explained = &.{0};
    try expect(input, .{});
}

test "plan: an attestation must be about the current code" {
    var input = one("G1", .{ .attested = .{ .phase = 0 } });
    try expect(input, .{ .outstanding = 1 });
    input.evidence = &.{.{ .id = "G1", .value = attestation, .runs = &.{} }};
    try expect(input, .{});
    input.source_digest = "later";
    try expect(input, .{ .outstanding = 1 });
    input.registry.phase_current = 1;
    input.budgets = &.{1};
    try expect(input, .{});
}

test "plan: evidence nobody asked for is a mistake" {
    var input = one("T1", .{ .review = "the reviewer reads the names" });
    input.evidence = &.{.{ .id = "G9", .value = attestation, .runs = &.{} }};
    try expect(input, .{ .problem = "evidence/G9" });
}

/// 1,000 samples of which the last `slow` take 900 ns and the others 100 ns.
fn run_with(comptime slow: u32) [1_000]u64 {
    var samples: [1_000]u64 = @splat(100);
    @memset(samples[samples.len - slow ..], 900);
    return samples;
}

test "plan: a measurement is judged from its samples, by its worst run" {
    const good = run_with(10);
    const bad = run_with(11);
    var claim: registry.Measurement = .{
        .hardware = "CPU",
        .driver = "driver",
        .compositor = "compositor",
        .zig_version = builtin.zig_version_string,
        .optimize = "fast",
        .warmup_seconds = 5,
        .capture_seconds = 30,
        .runs = &.{ "1", "2", "3", "4", "5" },
    };
    var evidence: plan_rules.Evidence = .{
        .id = "G1",
        .value = attestation,
        .runs = &.{ &good, &good, &good, &good, &good },
    };
    const limits: Verification = .{
        .measured = .{ .phase = 0, .percentile = 99, .limit_ns = 500, .gap_allowed = true },
    };
    var input = one("G1", limits);

    evidence.value.claim = .{ .measured = claim };
    input.evidence = &.{evidence};
    try expect(input, .{});

    evidence.runs = &.{ &good, &good, &good, &good, &bad };
    input.evidence = &.{evidence};
    try expect(input, .{ .problem = "p99 is 900 ns, over the limit of 500 ns" });

    claim.gap_explained = "docs/BENCHMARKS.md";
    evidence.value.claim = .{ .measured = claim };
    input.evidence = &.{evidence};
    try expect(input, .{});

    claim.capture_seconds = 10;
    evidence.value.claim = .{ .measured = claim };
    input.evidence = &.{evidence};
    try expect(input, .{ .problem = "capture at least 30 s" });

    claim.capture_seconds = 30;
    claim.runs = &.{ "1", "2" };
    evidence.value.claim = .{ .measured = claim };
    evidence.runs = &.{ &good, &good };
    input.evidence = &.{evidence};
    try expect(input, .{ .problem = "needs at least 5 runs" });
}
