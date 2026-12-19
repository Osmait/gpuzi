//! Decides whether PLAN.md, its registry and what actually ran agree. Reads no files: everything
//! arrives in `Input`, so every way to disagree has a test.

const std = @import("std");
const builtin = @import("builtin");
const registry = @import("registry.zig");
const Requirement = registry.Requirement;

/// The protocol of PLAN.md, section 5.
const runs_min = 5;
const warmup_seconds_min = 5;
const capture_seconds_min = 30;
/// Below this a p99 rests on a single sample.
const samples_min = 1_000;

const lock_size = 8;
const commit_size = 40;

pub const Evidence = struct {
    id: []const u8,
    value: registry.Evidence,
    /// Nanoseconds, one slice per run. Empty for an attestation.
    runs: []const []const u64,
};

pub const Decision = struct { number: []const u8, text: []const u8 };

pub const Input = struct {
    plan: []const u8,
    registry: registry.Registry,
    /// Names of the checks that ran and passed.
    ledger: []const []const u8,
    decisions: []const Decision,
    evidence: []const Evidence,
    layers: []const registry.Layer,
    /// Directories that exist under `src`.
    layers_present: []const []const u8,
    /// Phases with a file in `docs/budgets`.
    budgets: []const u32,
    /// Phases with a page in `docs/phases`.
    explained: []const u32,
    source_digest: []const u8,
};

pub const State = enum {
    /// Proven by this build, by evidence or by a decision record.
    satisfied,
    /// Still to be done, in a phase that has not ended.
    waiting,
    /// Left to a person in every review.
    review,
};

pub const Result = struct {
    /// Contradictions. Any of them fails the build.
    problems: std.ArrayList([]const u8) = .empty,
    /// What stands between now and closing the current phase.
    outstanding: std.ArrayList([]const u8) = .empty,
    states: std.EnumArray(State, u32) = .initFill(0),
};

const Judge = struct {
    arena: std.mem.Allocator,
    input: Input,
    result: Result = .{},

    fn problem(judge: *Judge, comptime format: []const u8, arguments: anytype) !void {
        const text = try std.fmt.allocPrint(judge.arena, format, arguments);
        try judge.result.problems.append(judge.arena, text);
    }

    fn settle(judge: *Judge, id: []const u8, state: State, phase: u32, missing: []const u8) !void {
        judge.result.states.getPtr(state).* += 1;
        if (state != .waiting) return;
        const current = judge.input.registry.phase_current;
        if (phase < current) try judge.problem("{s}: was due in phase {d}: {s}", .{
            id,
            phase,
            missing,
        });
        if (phase != current) return;
        const text = try std.fmt.allocPrint(judge.arena, "{s}: {s}", .{ id, missing });
        try judge.result.outstanding.append(judge.arena, text);
    }
};

pub fn judge_plan(arena: std.mem.Allocator, input: Input) !Result {
    var judge: Judge = .{ .arena = arena, .input = input };
    try check_identifiers(&judge);
    try check_layers(&judge);
    try check_budgets(&judge);
    try check_explained(&judge);
    try check_decisions(&judge);
    try check_stray_evidence(&judge);
    for (input.registry.requirements) |requirement| try check_requirement(&judge, requirement);
    return judge.result;
}

/// The plan and the registry must name exactly the same requirements, once each.
fn check_identifiers(judge: *Judge) !void {
    const requirements = judge.input.registry.requirements;
    if (requirements.len == 0) return error.EmptyRegistry;
    for (requirements, 0..) |requirement, index| {
        for (requirements[0..index]) |earlier| {
            if (!std.mem.eql(u8, earlier.id, requirement.id)) continue;
            try judge.problem("{s}: registered twice", .{requirement.id});
        }
        const lines = count_definitions(judge.input.plan, requirement.id);
        if (lines != 1) try judge.problem("{s}: defined {d} times in PLAN.md, not once", .{
            requirement.id,
            lines,
        });
    }
    var rest = judge.input.plan;
    while (next_identifier(&rest)) |id| {
        const known = for (requirements) |requirement| {
            if (std.mem.eql(u8, requirement.id, id)) break true;
        } else false;
        if (!known) try judge.problem("{s}: in PLAN.md but nobody says how to verify it", .{id});
    }
}

/// Finds the next `[X1]` or `[X1.2]` and moves `rest` past it.
fn next_identifier(rest: *[]const u8) ?[]const u8 {
    while (std.mem.indexOfScalar(u8, rest.*, '[')) |at| {
        rest.* = rest.*[at + 1 ..];
        const end = std.mem.indexOfScalar(u8, rest.*, ']') orelse return null;
        const text = rest.*[0..end];
        if (is_identifier(text)) return text;
    }
    return null;
}

fn is_identifier(text: []const u8) bool {
    if (text.len < 2 or text.len > 8) return false;
    if (!std.ascii.isUpper(text[0])) return false;
    if (!std.ascii.isDigit(text[1])) return false;
    if (!std.ascii.isDigit(text[text.len - 1])) return false;
    for (text[1..]) |byte| if (!std.ascii.isDigit(byte) and byte != '.') return false;
    return true;
}

fn count_definitions(plan: []const u8, id: []const u8) u32 {
    var rest = plan;
    var count: u32 = 0;
    while (next_identifier(&rest)) |found| {
        if (std.mem.eql(u8, found, id)) count += 1;
    }
    return count;
}

fn line_of(plan: []const u8, id: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, plan, '\n');
    while (lines.next()) |line| if (count_definitions(line, id) > 0) return line;
    return null;
}

/// Ignores spaces, emphasis and progress marks: ticking a criterion does not change it.
pub fn lock_of(line: []const u8) [lock_size]u8 {
    var hasher: std.hash.Wyhash = .init(0);
    var rest = line;
    while (rest.len > 0) {
        const ignored = for ([_][]const u8{ " ", "*", "✔", "◐" }) |mark| {
            if (std.mem.startsWith(u8, rest, mark)) break mark.len;
        } else 0;
        if (ignored == 0) hasher.update(rest[0..1]);
        rest = rest[@max(1, ignored)..];
    }
    var buffer: [lock_size]u8 = undefined;
    const hash: u32 = @truncate(hasher.final());
    _ = std.fmt.bufPrint(&buffer, "{x:0>8}", .{hash}) catch unreachable;
    return buffer;
}

fn check_layers(judge: *Judge) !void {
    const current = judge.input.registry.phase_current;
    for (judge.input.layers) |layer| {
        if (layer.phase <= current) continue;
        if (!contains(judge.input.layers_present, layer.name)) continue;
        try judge.problem("src/{s}: belongs to phase {d}, and this is phase {d}", .{
            layer.name,
            layer.phase,
            current,
        });
    }
}

/// Each phase starts by writing down what it expects to cost.
fn check_budgets(judge: *Judge) !void {
    for (1..judge.input.registry.phase_current + 1) |phase| {
        const found = std.mem.indexOfScalar(u32, judge.input.budgets, @intCast(phase));
        if (found == null) try judge.problem("docs/budgets/phase-{d}.md is missing", .{phase});
    }
}

/// Each phase ends by explaining what it built.
fn check_explained(judge: *Judge) !void {
    for (0..judge.input.registry.phase_current) |phase| {
        const found = std.mem.indexOfScalar(u32, judge.input.explained, @intCast(phase));
        if (found == null) try judge.problem("docs/phases/phase-{d}.html is missing", .{phase});
    }
}

/// A record that claims to close something must be the one the registry names.
fn check_decisions(judge: *Judge) !void {
    for (judge.input.decisions) |decision| {
        const closes = header(decision.text, "\nCloses: ") orelse {
            try judge.problem("ADR {s}: has no `Closes:` line", .{decision.number});
            continue;
        };
        var ids = std.mem.tokenizeAny(u8, closes, ", .");
        while (ids.next()) |id| {
            if (std.mem.eql(u8, id, "nothing")) continue;
            const named = for (judge.input.registry.requirements) |requirement| {
                if (!std.mem.eql(u8, requirement.id, id)) continue;
                if (requirement.verification != .recorded) break false;
                const number = requirement.verification.recorded.adr orelse break false;
                break std.mem.eql(u8, number, decision.number);
            } else false;
            if (!named) try judge.problem("ADR {s}: says it closes {s}, the registry does not", .{
                decision.number,
                id,
            });
        }
    }
}

fn header(text: []const u8, key: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, text, key) orelse return null;
    const value = text[at + key.len ..];
    return value[0 .. std.mem.indexOfScalar(u8, value, '\n') orelse value.len];
}

fn check_stray_evidence(judge: *Judge) !void {
    for (judge.input.evidence) |evidence| {
        const wanted = for (judge.input.registry.requirements) |requirement| {
            if (!std.mem.eql(u8, requirement.id, evidence.id)) continue;
            break switch (requirement.verification) {
                .measured, .attested => true,
                .automatic, .pending, .recorded, .review => false,
            };
        } else false;
        if (!wanted) try judge.problem("evidence/{s}: no requirement asks for it", .{evidence.id});
    }
}

fn check_requirement(judge: *Judge, requirement: Requirement) !void {
    const id = requirement.id;
    const line = line_of(judge.input.plan, id) orelse return;
    try check_lock(judge, requirement, line);
    const waiting_before = judge.result.states.get(.waiting);
    switch (requirement.verification) {
        .automatic => |checks| {
            if (checks.len == 0) try judge.problem("{s}: automatic, but names no check", .{id});
            for (checks) |name| {
                if (ran(judge.input.ledger, name)) continue;
                try judge.problem("{s}: `{s}` did not run", .{ id, name });
            }
            try judge.settle(id, .satisfied, 0, "");
        },
        .pending => |pending| {
            if (pending.checks.len == 0) try judge.problem("{s}: names no check to write", .{id});
            for (pending.checks) |name| {
                if (!ran(judge.input.ledger, name)) continue;
                try judge.problem("{s}: `{s}` runs now; split it off or make it automatic", .{
                    id,
                    name,
                });
            }
            const missing = try std.mem.join(judge.arena, ", ", pending.checks);
            const text = try std.fmt.allocPrint(judge.arena, "needs {s}", .{missing});
            try judge.settle(id, .waiting, pending.phase, text);
        },
        .recorded => |recorded| try check_recorded(judge, id, recorded.phase, recorded.adr),
        .attested, .measured => try check_evidence(judge, requirement),
        .review => |reason| {
            if (reason.len < 20) try judge.problem("{s}: say what the reviewer looks for", .{id});
            try judge.settle(id, .review, 0, "");
        },
    }
    const waits = judge.result.states.get(.waiting) > waiting_before;
    const marked = std.mem.indexOf(u8, line, "✔") != null;
    if (marked and waits) try judge.problem("{s}: marked ✔ in PLAN.md, but it is not done", .{id});
}

fn check_lock(judge: *Judge, requirement: Requirement, line: []const u8) !void {
    const criterion = requirement.id[0] == 'S' or requirement.id[0] == 'G';
    const lock = requirement.lock orelse {
        if (!criterion) return;
        return judge.problem("{s}: an acceptance criterion needs `.lock = \"{s}\"`", .{
            requirement.id,
            lock_of(line),
        });
    };
    if (std.mem.eql(u8, lock, &lock_of(line))) return;
    try judge.problem("{s}: its criterion changed; if that is intended, set `.lock = \"{s}\"`", .{
        requirement.id,
        lock_of(line),
    });
}

fn check_recorded(judge: *Judge, id: []const u8, phase: u32, adr: ?[]const u8) !void {
    const number = adr orelse {
        return judge.settle(id, .waiting, phase, "needs a decision record that closes it");
    };
    for (judge.input.decisions) |decision| {
        if (!std.mem.eql(u8, decision.number, number)) continue;
        const closes = header(decision.text, "\nCloses: ") orelse "";
        var ids = std.mem.tokenizeAny(u8, closes, ", .");
        while (ids.next()) |closed| {
            if (std.mem.eql(u8, closed, id)) return judge.settle(id, .satisfied, phase, "");
        }
    }
    try judge.problem("{s}: ADR {s} does not close it", .{ id, number });
}

fn check_evidence(judge: *Judge, requirement: Requirement) !void {
    const id = requirement.id;
    const phase = switch (requirement.verification) {
        .attested => |attested| attested.phase,
        .measured => |measured| measured.phase,
        .automatic, .pending, .recorded, .review => unreachable,
    };
    const evidence = for (judge.input.evidence) |evidence| {
        if (std.mem.eql(u8, evidence.id, id)) break evidence;
    } else return judge.settle(id, .waiting, phase, "needs a file in evidence/");

    if (evidence.value.commit.len != commit_size) {
        return judge.problem("{s}: its evidence needs a full commit", .{id});
    }
    // Evidence from a closed phase stays as history. For the open one it must be about this code.
    const stale = !std.mem.eql(u8, evidence.value.source_digest, judge.input.source_digest);
    if (stale and phase >= judge.input.registry.phase_current) {
        return judge.settle(id, .waiting, phase, "its evidence is about older code; repeat it");
    }
    switch (requirement.verification) {
        .attested => {
            if (evidence.value.claim != .attested) {
                return judge.problem("{s}: expected an attestation", .{id});
            }
            const claim = evidence.value.claim.attested;
            if (claim.by.len == 0 or claim.statement.len < 20) {
                return judge.problem("{s}: say who saw what", .{id});
            }
        },
        .measured => |limits| {
            if (evidence.value.claim != .measured) {
                return judge.problem("{s}: expected a measurement", .{id});
            }
            const claim = evidence.value.claim.measured;
            if (protocol_broken(claim, evidence.runs)) |reason| {
                return judge.problem("{s}: {s}", .{ id, reason });
            }
            const worst = try worst_percentile(judge.arena, evidence.runs, limits.percentile);
            const explained = limits.gap_allowed and claim.gap_explained != null;
            if (worst > limits.limit_ns and !explained) {
                return judge.problem("{s}: p{d} is {d} ns, over the limit of {d} ns", .{
                    id,
                    limits.percentile,
                    worst,
                    limits.limit_ns,
                });
            }
        },
        .automatic, .pending, .recorded, .review => unreachable,
    }
    try judge.settle(id, .satisfied, phase, "");
}

fn protocol_broken(claim: registry.Measurement, runs: []const []const u64) ?[]const u8 {
    if (claim.warmup_seconds < warmup_seconds_min) return "warm up for at least 5 s";
    if (claim.capture_seconds < capture_seconds_min) return "capture at least 30 s";
    if (!std.mem.eql(u8, claim.optimize, "fast")) return "measure with `-Doptimize=fast`";
    if (!std.mem.eql(u8, claim.zig_version, builtin.zig_version_string)) return "other Zig version";
    for ([_][]const u8{ claim.hardware, claim.driver, claim.compositor }) |text| {
        if (text.len == 0) return "name the hardware, the driver and the compositor";
    }
    if (runs.len != claim.runs.len) return "a run has no samples";
    if (runs.len < runs_min) return "needs at least 5 runs";
    for (runs) |samples| if (samples.len < samples_min) return "a run needs 1,000 samples";
    return null;
}

/// The worst run decides: an average of percentiles would hide a bad one.
fn worst_percentile(
    arena: std.mem.Allocator,
    runs: []const []const u64,
    percentile: u32,
) !u64 {
    if (percentile == 0 or percentile >= 100) return error.WrongPercentile;
    var worst: u64 = 0;
    for (runs) |samples| {
        const sorted = try arena.dupe(u64, samples);
        std.mem.sort(u64, sorted, {}, std.sort.asc(u64));
        const rank = std.math.divCeil(u64, sorted.len * percentile, 100) catch unreachable;
        worst = @max(worst, sorted[rank - 1]);
    }
    return worst;
}

/// Unit tests count only when they passed in both modes.
fn ran(ledger: []const []const u8, name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, "test.")) return contains(ledger, name);
    for ([_][]const u8{ "@debug", "@safe" }) |mode| {
        const found = for (ledger) |line| {
            if (!std.mem.endsWith(u8, line, mode)) continue;
            if (std.mem.eql(u8, line[0 .. line.len - mode.len], name)) break true;
        } else false;
        if (!found) return false;
    }
    return true;
}

fn contains(list: []const []const u8, text: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, text)) return true;
    return false;
}

test {
    _ = @import("plan_tests.zig");
}
