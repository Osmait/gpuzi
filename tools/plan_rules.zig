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

/// Less than this says nothing.
const words_min = 20;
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
    bugs: []const registry.Bug,
    /// How many of them, the first ones, need no `general`.
    bugs_before_general: u32 = 0,
    /// The tests that only Windows or a Mac can run, as `windows_test.NAME` and `mac_test.NAME`.
    away: []const []const u8 = &.{},
    /// The issues that turned out to be no error.
    no_errors: []const registry.Bugs.NoError = &.{},
    /// Of the commits since the one that `bugs.zon` names, or null when nobody knows.
    messages: ?[]const []const u8,
    source_digest: []const u8,
};

pub const State = enum {
    /// Proven by this build, by evidence or by a decision record.
    satisfied,
    /// Still to be done before 1.0.
    waiting,
    /// Left to a person in every review.
    review,
};

pub const Result = struct {
    /// Contradictions. Any of them fails the build.
    problems: std.ArrayList([]const u8) = .empty,
    /// What 1.0 still needs.
    outstanding: std.ArrayList([]const u8) = .empty,
    /// What was seen or measured with other code, and has to be repeated before 1.0.
    older: std.ArrayList([]const u8) = .empty,
    states: std.EnumArray(State, u32) = .initFill(0),
    /// How many errors only the tests of another system would notice. Those did not run here.
    bugs_away: u32 = 0,
};

const Judge = struct {
    arena: std.mem.Allocator,
    input: Input,
    result: Result = .{},

    fn problem(judge: *Judge, comptime format: []const u8, arguments: anytype) !void {
        const text = try std.fmt.allocPrint(judge.arena, format, arguments);
        try judge.result.problems.append(judge.arena, text);
    }

    fn settle(judge: *Judge, state: State) void {
        judge.result.states.getPtr(state).* += 1;
    }

    fn wait(judge: *Judge, id: []const u8, missing: []const u8) !void {
        judge.settle(.waiting);
        const text = try std.fmt.allocPrint(judge.arena, "{s}: {s}", .{ id, missing });
        try judge.result.outstanding.append(judge.arena, text);
    }
};

pub fn judge_plan(arena: std.mem.Allocator, input: Input) !Result {
    var judge: Judge = .{ .arena = arena, .input = input };
    try check_identifiers(&judge);
    try check_bugs(&judge);
    try check_commits(&judge);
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

/// An error that nobody would notice again is only fixed for today.
fn check_bugs(judge: *Judge) !void {
    for (judge.input.bugs, 0..) |bug, index| {
        const id = if (bug.issue) |issue|
            try std.fmt.allocPrint(judge.arena, "#{d}", .{issue})
        else
            try std.fmt.allocPrint(judge.arena, "bug {d}", .{index + 1});
        if (bug.what.len < words_min) try judge.problem("{s}: say what was seen", .{id});
        if (bug.elsewhere.len < words_min) {
            try judge.problem("{s}: say where else it was looked for", .{id});
        }
        if (bug.checks.len == 0) try judge.problem("{s}: names no check for it", .{id});
        var ran_count: u32 = 0;
        for (bug.checks) |name| {
            if (ran(judge.input.ledger, name)) {
                ran_count += 1;
            } else if (!is_away(judge.input.away, name)) {
                // One of another system has to be there, and runs by hand before `main`.
                try judge.problem("{s}: `{s}` did not run", .{ id, name });
            }
        }
        if (ran_count == 0) judge.result.bugs_away += 1;
        if (index >= judge.input.bugs_before_general) try check_general(judge, id, bug.general);
        for (judge.input.bugs[0..index]) |earlier| {
            if (bug.issue == null or earlier.issue != bug.issue) continue;
            try judge.problem("{s}: is twice in tests/bugs.zon", .{id});
        }
    }
}

/// A test of one example does not notice the next error of its kind.
fn check_general(judge: *Judge, id: []const u8, general: ?registry.Bug.General) !void {
    const said = general orelse {
        return judge.problem("{s}: say which general check looks for others like it, or why " ++
            "there can be none", .{id});
    };
    switch (said) {
        .none => |why| if (why.len < words_min) {
            try judge.problem("{s}: say why no general check can look for others like it", .{id});
        },
        .check => |name| {
            if (std.mem.startsWith(u8, name, "test.") and !is_random_test(name)) {
                try judge.problem("{s}: `{s}` is a unit test, which tries its examples", .{
                    id, name,
                });
            } else if (!ran(judge.input.ledger, name) and !is_away(judge.input.away, name)) {
                try judge.problem("{s}: `{s}` did not run", .{ id, name });
            }
        },
    }
}

/// These go at random too, and are tests because they need what the platform has inside.
fn is_random_test(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ": the script of every system");
}

fn is_away(away: []const []const u8, name: []const u8) bool {
    for (away) |other| if (std.mem.eql(u8, other, name)) return true;
    return false;
}

/// Only what a commit says that it fixes: on GitHub `(#12)` at the end of a title is the number of
/// the pull request.
fn check_commits(judge: *Judge) !void {
    const messages = judge.input.messages orelse return;
    var told: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    for (messages) |message| {
        var fixed: FixedIssues = .init(message);
        while (fixed.next()) |issue| {
            if ((try told.getOrPut(judge.arena, issue)).found_existing) continue;
            if (is_known(judge.input, issue)) continue;
            const title, _ = std.mem.cutScalar(u8, message, '\n') orelse .{ message, "" };
            try judge.problem("#{d}: \"{s}\" says that it is fixed and tests/bugs.zon does not " ++
                "have it", .{ issue, title });
        }
    }
    for (judge.input.no_errors) |each| if (each.why.len < words_min) {
        try judge.problem("#{d}: say why it was no error", .{each.issue});
    };
}

fn is_known(input: Input, issue: u32) bool {
    for (input.bugs) |bug| if (bug.issue == issue) return true;
    for (input.no_errors) |each| if (each.issue == issue) return true;
    return false;
}

/// The numbers after one of the words that close an issue on GitHub: `Fixes: #12, #13 and #14`.
const FixedIssues = struct {
    words: std.mem.TokenIterator(u8, .any),
    is_fixed: bool = false,

    const verbs = [_][]const u8{
        "fix",    "fixes",   "fixed",    "close",    "closes",
        "closed", "resolve", "resolves", "resolved",
    };

    fn init(message: []const u8) FixedIssues {
        return .{ .words = std.mem.tokenizeAny(u8, message, " \t\r\n,;:.()[]*`") };
    }

    fn next(fixed: *FixedIssues) ?u32 {
        while (fixed.words.next()) |word| {
            if (word[0] == '#') {
                // A color is no number.
                const issue = std.fmt.parseInt(u32, word[1..], 10) catch continue;
                if (fixed.is_fixed) return issue;
            } else if (!std.mem.eql(u8, word, "and")) {
                fixed.is_fixed = for (verbs) |verb| {
                    if (std.ascii.eqlIgnoreCase(verb, word)) break true;
                } else false;
            }
        }
        return null;
    }
};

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
                break std.mem.eql(u8, requirement.verification.recorded, decision.number);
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
                .automatic, .recorded, .review => false,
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
            judge.settle(.satisfied);
        },
        .recorded => |number| try check_recorded(judge, id, number),
        .attested, .measured => try check_evidence(judge, requirement),
        .review => |reason| {
            if (reason.len < words_min) {
                try judge.problem("{s}: say what the reviewer looks for", .{id});
            }
            judge.settle(.review);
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

fn check_recorded(judge: *Judge, id: []const u8, number: []const u8) !void {
    for (judge.input.decisions) |decision| {
        if (!std.mem.eql(u8, decision.number, number)) continue;
        const closes = header(decision.text, "\nCloses: ") orelse "";
        var ids = std.mem.tokenizeAny(u8, closes, ", .");
        while (ids.next()) |closed| {
            if (std.mem.eql(u8, closed, id)) return judge.settle(.satisfied);
        }
    }
    try judge.problem("{s}: ADR {s} does not close it", .{ id, number });
}

fn check_evidence(judge: *Judge, requirement: Requirement) !void {
    const id = requirement.id;
    const evidence = for (judge.input.evidence) |evidence| {
        if (std.mem.eql(u8, evidence.id, id)) break evidence;
    } else return judge.wait(id, "needs a file in evidence/");

    if (evidence.value.commit.len != commit_size) {
        return judge.problem("{s}: its evidence needs a full commit", .{id});
    }
    switch (requirement.verification) {
        .attested => {
            if (evidence.value.claim != .attested) {
                return judge.problem("{s}: expected an attestation", .{id});
            }
            const claim = evidence.value.claim.attested;
            if (claim.by.len == 0 or claim.statement.len < words_min) {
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
        .automatic, .recorded, .review => unreachable,
    }
    judge.settle(.satisfied);
    // It stays as what was seen that day. A version for everybody wants it seen again.
    if (std.mem.eql(u8, evidence.value.source_digest, judge.input.source_digest)) return;
    const format = "{s}: its evidence is about older code";
    const text = try std.fmt.allocPrint(judge.arena, format, .{id});
    try judge.result.older.append(judge.arena, text);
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
