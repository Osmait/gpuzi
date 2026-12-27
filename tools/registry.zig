//! The shapes of the files in `plan/` and `evidence/`.

/// One module under `src/`.
pub const Layer = struct {
    name: []const u8,
    /// Whether `src/<name>/<name>.zig` exists.
    implemented: bool,
    deterministic: bool,
    imports: []const []const u8,
};

/// How a requirement of PLAN.md is verified.
pub const Verification = union(enum) {
    /// Every named check ran and passed in this very build.
    automatic: []const []const u8,
    /// Raw samples in `evidence/`, judged here against the limit.
    measured: struct {
        percentile: u32,
        limit_ns: u64,
        /// The plan accepts missing the limit if the gap is published and explained.
        gap_allowed: bool = false,
    },
    /// A person says so in `evidence/`. The tool checks that they did, not that it is true.
    attested,
    /// Settled by a decision record that lists this requirement under `Closes:`.
    recorded: []const u8,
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

pub const Registry = struct { requirements: []const Requirement };

/// `tests/bugs.zon`: the errors that got out, or almost did, and what would notice each one now.
pub const Bugs = struct {
    /// The commits after this one that say that they fix an issue need an entry with its number.
    since: []const u8,
    /// How many of them were there before each one had to say its `general`.
    before_general: u32 = 0,
    fixed: []const Bug,
    /// Issues that a commit closed and turned out to be no error.
    no_errors: []const NoError = &.{},

    pub const NoError = struct { issue: u32, why: []const u8 };
};

pub const Bug = struct {
    /// Null when nobody opened an issue for it.
    issue: ?u32 = null,
    /// What the person who used it saw.
    what: []const u8,
    class: Class,
    /// The ones that fail without the fix. As in `Verification.automatic`, and also the tests that
    /// run only in another system, as `windows_test.NAME` and `mac_test.NAME`.
    checks: []const []const u8,
    /// Where else the same mistake was looked for, and what was found.
    elsewhere: []const u8,
    /// What looks for others like it that nobody thought of.
    general: ?General = null,

    pub const General = union(enum) {
        /// A simulation, an app that is used at random, a rule about the code: whatever tries more
        /// than the example of a unit test. It is one of the ledger.
        check: []const u8,
        /// Why there can be none.
        none: []const u8,
    };

    /// Where it came from. The class that grows is where a check of its own is worth writing.
    pub const Class = enum {
        /// Two parts that were right alone.
        combination,
        /// Something that an app said or did.
        misuse,
        /// One system does it otherwise.
        platform,
        /// Too much, too large or too many.
        limit,
        speed,
        /// A plain mistake in one place.
        logic,
        /// It was never there.
        missing,
    };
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
