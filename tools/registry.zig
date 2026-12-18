//! The shapes of the files in `plan/` and `evidence/`.

/// One module under `src/`.
pub const Layer = struct {
    name: []const u8,
    phase: u32,
    /// Whether `src/<name>/<name>.zig` exists.
    implemented: bool,
    deterministic: bool,
    imports: []const []const u8,
};

/// How a requirement of PLAN.md is verified.
pub const Verification = union(enum) {
    /// Every named check ran and passed in this very build.
    automatic: []const []const u8,
    /// The named checks do not exist yet. They must before `phase` can close.
    pending: struct { phase: u32, checks: []const []const u8 },
    /// Raw samples in `evidence/`, judged here against the limit.
    measured: struct {
        phase: u32,
        percentile: u32,
        limit_ns: u64,
        /// The plan accepts missing the limit if the gap is published and explained.
        gap_allowed: bool = false,
    },
    /// A person says so in `evidence/`. The tool checks that they did, not that it is true.
    attested: struct { phase: u32 },
    /// Settled by a decision record that lists this requirement under `Closes:`.
    recorded: struct { phase: u32, adr: ?[]const u8 = null },
    /// No tool can judge it. The reason says what the reviewer looks for.
    review: []const u8,
};

pub const Requirement = struct {
    id: []const u8,
    /// First eight digits of the hash of its line in PLAN.md. Acceptance criteria carry one, so
    /// they cannot be changed quietly after measuring.
    lock: ?[]const u8 = null,
    verification: Verification,
};

pub const Registry = struct {
    /// The phase being worked on. Everything due in an earlier phase must be satisfied.
    phase_current: u32,
    requirements: []const Requirement,
};

pub const Evidence = struct {
    commit: []const u8,
    /// From `zig build source-digest`: the code this evidence is about.
    source_digest: []const u8,
    date: []const u8,
    claim: union(enum) {
        attested: struct { by: []const u8, statement: []const u8 },
        measured: Measurement,
    },
};

/// Follows the measurement protocol of PLAN.md, section 5.
pub const Measurement = struct {
    hardware: []const u8,
    driver: []const u8,
    compositor: []const u8,
    zig_version: []const u8,
    optimize: []const u8,
    warmup_seconds: u32,
    capture_seconds: u32,
    /// One file per run, next to this one, with one integer of nanoseconds per line.
    runs: []const []const u8,
    gap_explained: ?[]const u8 = null,
};

/// One entry of `tests/faults.zon`.
pub const Fault = struct {
    name: []const u8,
    layer: []const u8,
    file: []const u8,
    /// Must appear exactly once in the file.
    find: []const u8,
    replace: []const u8,
    /// The simulated system that must notice, and how it must fail.
    system: []const u8,
    failure: []const u8,
};
