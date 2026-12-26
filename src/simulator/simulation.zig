//! Seeds in, a verdict out. Knows nothing about what is being simulated.
//!
//! A system provides `name`, `checks`, `Event`, `Options`, `Situation`, `random_options`, `init`,
//! `random_event`, `simpler` and `apply`. `apply` must accept any event in any state: shrinking
//! removes events that others relied on. It may have `milestones` too.

const std = @import("std");
const stdx = @import("stdx");
const isolation = @import("isolation.zig");
const Shrinker = @import("shrink.zig").Shrinker;
const assert = stdx.assert;

pub const events_max = 4_096;

pub const processes_max = 64;

pub const Batch = struct {
    seed_first: u64,
    seed_count: u64,
    events_per_seed: u32,
    /// How many share the seeds. The result does not depend on it, but the digest does.
    processes: u32 = 1,
};

/// A check that passes only in a run that applied at least that many events.
pub const Milestone = struct { check: []const u8, events: u64 };

/// One run that can be repeated. Also the format of the files in `tests/regressions`.
pub fn Trace(comptime System: type) type {
    return struct {
        system: []const u8,
        failure: []const u8,
        options: System.Options,
        events: []const System.Event,
    };
}

pub fn Simulation(comptime System: type) type {
    return struct {
        const Self = @This();
        const Situations = std.EnumArray(System.Situation, u64);

        /// Written by the child, read by the parent once the child has ended.
        const Shared = struct {
            signature: isolation.Signature,
            seed: u64,
            options: System.Options,
            event_count: u32,
            events: [events_max]System.Event,
            situations: Situations,
            digest: u64,
            /// Counted one by one after applying each, never worked out from what was asked for.
            applied_count: u64,
        };

        pub const Outcome = union(enum) {
            passed: struct { digest: u64, applied_count: u64 },
            unreached: System.Situation,
            failed: struct { seed: u64, trace: Trace(System) },
        };

        const Job = struct { shared: *Shared, batch: Batch };
        const Candidate = struct {
            shared: *Shared,
            options: System.Options,
            events: []const System.Event,
        };

        /// `arena` owns the returned trace.
        pub fn run(arena: std.mem.Allocator, batch: Batch) !Outcome {
            assert(batch.seed_count > 0);
            assert(batch.events_per_seed > 0);
            assert(batch.events_per_seed <= events_max);
            assert(batch.processes > 0);
            assert(batch.processes <= processes_max);
            var jobs: [processes_max]Job = undefined;
            var pids: [processes_max]isolation.pid_t = undefined;
            const job_count: u32 = @intCast(@min(batch.processes, batch.seed_count));
            var made_count: u32 = 0;
            defer for (jobs[0..made_count]) |job| isolation.release_shared(job.shared);
            var started_count: u32 = 0;
            var finished_count: u32 = 0;
            // The error that is returned is the first one, and these only have to end.
            errdefer for (
                jobs[finished_count..started_count],
                pids[finished_count..started_count],
            ) |job, pid| {
                // One that cannot be waited for ends alone.
                _ = isolation.finish(&job.shared.signature, pid) catch {};
            };
            for (jobs[0..job_count], pids[0..job_count], 0..) |*job, *pid, index| {
                const shared = try isolation.create_shared(Shared);
                job.shared = shared;
                made_count += 1;
                shared.situations = .initFill(0);
                shared.digest = 0;
                shared.applied_count = 0;
                // Neighbours share a border, so every seed has exactly one process.
                const first = batch.seed_count * index / job_count;
                const end = batch.seed_count * (index + 1) / job_count;
                job.* = .{ .shared = shared, .batch = .{
                    .seed_first = batch.seed_first + first,
                    .seed_count = end - first,
                    .events_per_seed = batch.events_per_seed,
                } };
                pid.* = try isolation.start(&shared.signature, job.*, run_batch);
                started_count += 1;
            }

            var failed: ?*Shared = null;
            var situations: Situations = .initFill(0);
            var digest: u64 = 0;
            var applied_count: u64 = 0;
            for (jobs[0..job_count], pids[0..job_count]) |job, pid| {
                const shared = job.shared;
                finished_count += 1;
                const succeeded = try isolation.finish(&shared.signature, pid);
                // The lowest seed that fails is always the one reported.
                if (!succeeded and failed == null) failed = shared;
                for (std.enums.values(System.Situation)) |situation| {
                    situations.getPtr(situation).* += shared.situations.get(situation);
                }
                digest = if (job_count == 1) shared.digest else mix(digest, shared.digest);
                applied_count += shared.applied_count;
            }
            if (failed) |shared| return .{ .failed = .{
                .seed = shared.seed,
                .trace = try shrink_failure(arena, shared),
            } };
            for (std.enums.values(System.Situation)) |situation| {
                if (situations.get(situation) == 0) return .{ .unreached = situation };
            }
            return .{ .passed = .{ .digest = digest, .applied_count = applied_count } };
        }

        fn mix(digest: u64, observed: u64) u64 {
            const words = [2]u64{ digest, observed };
            return std.hash.Wyhash.hash(0, std.mem.asBytes(&words));
        }

        fn run_batch(job: Job) !void {
            const shared = job.shared;
            for (0..job.batch.seed_count) |offset| {
                var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
                defer arena.deinit();
                shared.seed = job.batch.seed_first + offset;
                shared.event_count = 0;
                var prng = stdx.Prng.init(shared.seed);
                shared.options = System.random_options(&prng);
                var system = try System.init(arena.allocator(), shared.options, &shared.situations);
                defer if (@hasDecl(System, "deinit")) system.deinit();
                for (0..job.batch.events_per_seed) |_| {
                    const event = system.random_event(&prng);
                    shared.events[shared.event_count] = event;
                    shared.event_count += 1;
                    const observed = try system.apply(arena.allocator(), event);
                    shared.digest = mix(shared.digest, observed);
                    shared.applied_count += 1;
                }
            }
        }

        fn shrink_failure(arena: std.mem.Allocator, shared: *Shared) !Trace(System) {
            const failure = try arena.dupe(u8, shared.signature.slice());
            const events = try arena.dupe(System.Event, shared.events[0..shared.event_count]);
            const scratch = try arena.alloc(System.Event, events.len);
            const context: ShrinkContext = .{
                .shared = shared,
                .options = shared.options,
                .failure = failure,
            };
            if (!try context.still_fails(events)) {
                std.debug.print("{s}: seed {d} failed with `{s}` after {d} events, once\n", .{
                    System.name, shared.seed, failure, events.len,
                });
                return error.FailureDoesNotRepeat;
            }
            // The system does not even start, so there is nothing to leave out.
            if (events.len == 0) return .{
                .system = System.name,
                .failure = failure,
                .options = shared.options,
                .events = events,
            };
            const Subject = Shrinker(
                System.Event,
                ShrinkContext,
                System.simpler,
                ShrinkContext.still_fails,
            );
            const shortest = try Subject.shrink(context, events, scratch);
            return .{
                .system = System.name,
                .failure = failure,
                .options = shared.options,
                .events = shortest,
            };
        }

        const ShrinkContext = struct {
            shared: *Shared,
            options: System.Options,
            failure: []const u8,

            fn still_fails(context: ShrinkContext, events: []const System.Event) anyerror!bool {
                const candidate: Candidate = .{
                    .shared = context.shared,
                    .options = context.options,
                    .events = events,
                };
                const signature = &context.shared.signature;
                if (try isolation.succeeds(signature, candidate, run_events)) return false;
                return std.mem.eql(u8, signature.slice(), context.failure);
            }
        };

        fn run_events(candidate: Candidate) !void {
            var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
            defer arena.deinit();
            const situations = &candidate.shared.situations;
            var system = try System.init(arena.allocator(), candidate.options, situations);
            defer if (@hasDecl(System, "deinit")) system.deinit();
            for (candidate.events) |event| _ = try system.apply(arena.allocator(), event);
        }

        /// Null when the trace passes, otherwise how it failed.
        pub fn replay(arena: std.mem.Allocator, trace: Trace(System)) !?[]const u8 {
            const shared = try isolation.create_shared(Shared);
            defer isolation.release_shared(shared);
            const candidate: Candidate = .{
                .shared = shared,
                .options = trace.options,
                .events = trace.events,
            };
            if (try isolation.succeeds(&shared.signature, candidate, run_events)) return null;
            return try arena.dupe(u8, shared.signature.slice());
        }
    };
}

/// Fails on the third `add` after a `reset`, and by panicking, to prove both are handled.
const CounterSystem = struct {
    pub const name = "counter";
    pub const checks = [_][]const u8{};
    pub const Event = union(enum) { add: u32, reset, noise: u32 };
    pub const Options = struct { limit: u32 };
    pub const Situation = enum { reset };

    count: u32 = 0,
    limit: u32,
    situations: *std.EnumArray(Situation, u64),

    /// So that a test can choose one that does not start.
    var limit_next: u32 = 3;

    pub fn random_options(_: *stdx.Prng) Options {
        return .{ .limit = limit_next };
    }

    pub fn init(
        _: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !CounterSystem {
        if (options.limit == 0) return error.SetupFailed;
        return .{ .limit = options.limit, .situations = situations };
    }

    pub fn random_event(_: *const CounterSystem, prng: *stdx.Prng) Event {
        return switch (prng.below(4)) {
            0 => .{ .add = prng.below(100) },
            1 => .reset,
            else => .{ .noise = prng.below(100) },
        };
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .add => |value| if (value == 0) null else .{ .add = value / 2 },
            .noise, .reset => null,
        };
    }

    pub fn apply(system: *CounterSystem, _: std.mem.Allocator, event: Event) !u64 {
        switch (event) {
            .add => system.count += 1,
            .reset => {
                system.count = 0;
                system.situations.getPtr(.reset).* += 1;
            },
            .noise => {},
        }
        if (system.count == system.limit) return error.LimitReached;
        return system.count;
    }
};

test "simulation: a failure shrinks to the shortest trace, which fails when replayed" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Subject = Simulation(CounterSystem);
    const batch: Batch = .{ .seed_first = 1, .seed_count = 50, .events_per_seed = 200 };
    const first = (try Subject.run(arena.allocator(), batch)).failed;
    try std.testing.expectEqual(3, first.trace.events.len);
    for (first.trace.events) |event| try std.testing.expectEqual(0, event.add);
    const failure = try Subject.replay(arena.allocator(), first.trace);
    try std.testing.expectEqualStrings("error: LimitReached", failure.?);

    const second = (try Subject.run(arena.allocator(), batch)).failed;
    try std.testing.expectEqual(first.seed, second.seed);
    try std.testing.expectEqualDeep(first.trace, second.trace);
}

test "simulation: a system that does not start says why, with its seed" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Subject = Simulation(CounterSystem);
    CounterSystem.limit_next = 0;
    defer CounterSystem.limit_next = 3;
    const batch: Batch = .{ .seed_first = 7, .seed_count = 4, .events_per_seed = 5 };
    const failed = (try Subject.run(arena.allocator(), batch)).failed;
    try std.testing.expectEqual(7, failed.seed);
    try std.testing.expectEqual(0, failed.trace.events.len);
    try std.testing.expectEqualStrings("error: SetupFailed", failed.trace.failure);
    const failure = try Subject.replay(arena.allocator(), failed.trace);
    try std.testing.expectEqualStrings("error: SetupFailed", failure.?);
}

test "simulation: the memory of a run and of a replay is given back" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Subject = Simulation(CounterSystem);
    const before = isolation.shared_count;
    const batch: Batch = .{
        .seed_first = 1,
        .seed_count = 9,
        .events_per_seed = 9,
        .processes = 3,
    };
    _ = try Subject.run(arena.allocator(), batch);
    var failing = batch;
    failing.events_per_seed = 200;
    const failed = (try Subject.run(arena.allocator(), failing)).failed;
    try std.testing.expect(try Subject.replay(arena.allocator(), failed.trace) != null);
    const passes: Trace(CounterSystem) = .{
        .system = "counter",
        .failure = "",
        .options = .{ .limit = 3 },
        .events = &.{.reset},
    };
    try std.testing.expectEqual(null, try Subject.replay(arena.allocator(), passes));
    try std.testing.expectEqual(before, isolation.shared_count);
}

test "simulation: a run that misses a situation does not pass" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const batch: Batch = .{ .seed_first = 6, .seed_count = 1, .events_per_seed = 1 };
    const outcome = try Simulation(CounterSystem).run(arena.allocator(), batch);
    try std.testing.expectEqual(.reset, outcome.unreached);
}

test "simulation: several processes share the seeds, count every event and find the same failure" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Subject = Simulation(CounterSystem);
    const short: Batch = .{
        .seed_first = 1,
        .seed_count = 50,
        .events_per_seed = 2,
        .processes = 7,
    };
    const outcome = try Subject.run(arena.allocator(), short);
    try std.testing.expectEqual(100, outcome.passed.applied_count);

    var long: Batch = .{ .seed_first = 1, .seed_count = 50, .events_per_seed = 200 };
    const alone = (try Subject.run(arena.allocator(), long)).failed;
    long.processes = 4;
    const shared = (try Subject.run(arena.allocator(), long)).failed;
    try std.testing.expectEqual(alone.seed, shared.seed);
    try std.testing.expectEqualDeep(alone.trace, shared.trace);
}
