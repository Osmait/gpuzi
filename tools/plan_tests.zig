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
        .registry = .{ .requirements = &requirements.list },
        .ledger = &.{},
        .decisions = &.{},
        .evidence = &.{},
        .bugs = &.{},
        .messages = &.{},
        .source_digest = "now",
    };
}

const Expected = struct { problem: ?[]const u8 = null, outstanding: u32 = 0, older: u32 = 0 };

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
    try std.testing.expectEqual(expected.older, result.older.items.len);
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

test "plan: an acceptance criterion cannot change quietly" {
    var input = one("G1", .attested);
    try expect(input, .{ .outstanding = 1 });
    input.plan = "A **rule** ◐ [G1].";
    try expect(input, .{ .outstanding = 1 });
    input.plan = "A weaker rule [G1].";
    try expect(input, .{ .problem = "its criterion changed", .outstanding = 1 });
}

test "plan: a tick in the plan needs the work behind it" {
    var input = one("K1", .attested);
    input.plan = "Done ✔ [K1].";
    try expect(input, .{ .problem = "marked ✔", .outstanding = 1 });
}

test "plan: a decision record and the registry must agree" {
    var input = one("D1", .{ .recorded = "0001" });
    try expect(input, .{ .problem = "ADR 0001 does not close it" });
    input.decisions = &.{.{ .number = "0001", .text = record }};
    try expect(input, .{});
    input = one("D1", .{ .review = "the reviewer reads the names" });
    input.decisions = &.{.{ .number = "0001", .text = record }};
    try expect(input, .{ .problem = "the registry does not" });
}

test "plan: evidence of older code stays, and is to be repeated before 1.0" {
    var input = one("G1", .attested);
    try expect(input, .{ .outstanding = 1 });
    input.evidence = &.{.{ .id = "G1", .value = attestation, .runs = &.{} }};
    try expect(input, .{});
    input.source_digest = "later";
    try expect(input, .{ .older = 1 });
}

const slider_bug: registry.Bug = .{
    .issue = 7,
    .what = "a slider without an end closed the app",
    .class = .misuse,
    .checks = &.{"misuse.goes_on"},
    .elsewhere = "in every other control, and none had it",
    .general = .{ .none = "only a slider has two ends" },
};

test "plan: an error that was fixed names what would notice it" {
    var input = one("T1", .{ .review = "the reviewer reads the names" });
    input.bugs = &.{slider_bug};
    try expect(input, .{ .problem = "#7: `misuse.goes_on` did not run" });
    input.ledger = &.{"misuse.goes_on"};
    try expect(input, .{});
    // Only another system runs it.
    input.ledger = &.{};
    input.away = &.{"misuse.goes_on"};
    try expect(input, .{});
    input.away = &.{"misuse.goes"};
    try expect(input, .{ .problem = "#7: `misuse.goes_on` did not run" });
    input.ledger = &.{"misuse.goes_on"};
    input.bugs = &.{ slider_bug, slider_bug };
    try expect(input, .{ .problem = "#7: is twice" });
    var bug = slider_bug;
    // It is not enough with the examples of a unit test.
    bug.general = null;
    input.bugs = &.{bug};
    try expect(input, .{ .problem = "#7: say which general check" });
    input.bugs_before_general = 1;
    try expect(input, .{});
    input.bugs_before_general = 0;
    bug.general = .{ .check = "test.stdx.a" };
    input.bugs = &.{bug};
    try expect(input, .{ .problem = "#7: `test.stdx.a` is a unit test" });
    // This one is a test too, and goes at random.
    bug.general = .{ .check = "test.platform.x11: the script of every system" };
    input.bugs = &.{bug};
    try expect(input, .{
        .problem = "#7: `test.platform.x11: the script of every system` did not run",
    });
    bug.general = .{ .check = "misuse.all" };
    input.bugs = &.{bug};
    try expect(input, .{ .problem = "#7: `misuse.all` did not run" });
    bug.general = .{ .check = "misuse.goes_on" };
    input.bugs = &.{bug};
    try expect(input, .{});
    bug.general = .{ .none = "no" };
    input.bugs = &.{bug};
    try expect(input, .{ .problem = "#7: say why no general check" });
    bug.general = .{ .none = "nothing else reads that file" };
    input.bugs = &.{bug};
    try expect(input, .{});
    bug = slider_bug;
    bug.checks = &.{};
    input.bugs = &.{bug};
    try expect(input, .{ .problem = "#7: names no check" });
    bug = slider_bug;
    bug.elsewhere = "no";
    bug.issue = null;
    input.bugs = &.{bug};
    try expect(input, .{ .problem = "bug 1: say where else" });
    bug.elsewhere = slider_bug.elsewhere;
    bug.what = "";
    input.bugs = &.{bug};
    try expect(input, .{ .problem = "bug 1: say what was seen" });
    // Several without an issue are several errors.
    bug.what = slider_bug.what;
    input.bugs = &.{ bug, bug };
    try expect(input, .{});
}

test "plan: a commit that fixes an issue has its entry" {
    var input = one("T1", .{ .review = "the reviewer reads the names" });
    input.ledger = &.{"misuse.goes_on"};
    input.bugs = &.{slider_bug};
    // The number of a pull request, a color, and an issue that is only spoken of.
    input.messages = &.{
        "The wheel goes on (#412)",                     "Merge pull request #413 from ana/wheel",
        "The color #fff and the sign # alone",          "Words",
        "A slider rests\n\nIt fixes the slider of #9.",
    };
    try expect(input, .{});
    input.messages = &.{"A slider rests\n\nFixes: #7"};
    try expect(input, .{});
    for ([_][]const u8{
        "Two at once\n\nMore words.\nFixes: #7, #12\n", "Fix #12", "It rests (closes #12)",
        "Two\n\nresolves #7 and #12.",
    }) |message| {
        input.messages = &.{ "Words", message };
        try expect(input, .{ .problem = "#12: \"" });
    }
    input.no_errors = &.{.{ .issue = 12, .why = "The rules of Unicode ask for what it does" }};
    try expect(input, .{});
    input.no_errors = &.{.{ .issue = 12, .why = "no" }};
    try expect(input, .{ .problem = "#12: say why it was no error" });
    // Without the history nobody can tell.
    input.no_errors = &.{};
    input.messages = null;
    try expect(input, .{});
}

test "plan: how many errors only the tests of another system would notice is said" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var input = one("T1", .{ .review = "the reviewer reads the names" });
    input.bugs = &.{slider_bug};
    input.ledger = &.{"misuse.goes_on"};
    try std.testing.expectEqual(0, (try plan_rules.judge_plan(arena.allocator(), input)).bugs_away);
    input.ledger = &.{};
    input.away = &.{"misuse.goes_on"};
    try std.testing.expectEqual(1, (try plan_rules.judge_plan(arena.allocator(), input)).bugs_away);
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
        .measured = .{ .percentile = 99, .limit_ns = 500, .gap_allowed = true },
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
