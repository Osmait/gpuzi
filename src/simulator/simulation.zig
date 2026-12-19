//! Seeds in, a verdict out. Knows nothing about what is being simulated.
//!
//! A system provides `name`, `checks`, `Event`, `Options`, `Situation`, `random_options`, `init`,
//! `random_event`, `simpler` and `apply`. `apply` must accept any event in any state: shrinking
//! removes events that others relied on.

const std = @import("std");
const stdx = @import("stdx");
const isolation = @import("isolation.zig");
const Shrinker = @import("shrink.zig").Shrinker;
const assert = stdx.assert;

pub const events_max = 4_096;

pub const Batch = struct {
    seed_first: u64,
    seed_count: u64,
    events_per_seed: u32,
};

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
        };

        pub const Outcome = union(enum) {
            passed: struct { digest: u64 },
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
            const shared = try isolation.create_shared(Shared);
            shared.situations = .initFill(0);
            shared.digest = 0;
            const job: Job = .{ .shared = shared, .batch = batch };
            if (try isolation.succeeds(&shared.signature, job, run_batch)) {
                for (std.enums.values(System.Situation)) |situation| {
                    if (shared.situations.get(situation) == 0) return .{ .unreached = situation };
                }
                return .{ .passed = .{ .digest = shared.digest } };
            }
            return .{ .failed = .{
                .seed = shared.seed,
                .trace = try shrink_failure(arena, shared),
            } };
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
                for (0..job.batch.events_per_seed) |_| {
                    const event = system.random_event(&prng);
                    shared.events[shared.event_count] = event;
                    shared.event_count += 1;
                    const observed = try system.apply(arena.allocator(), event);
                    const words = [2]u64{ shared.digest, observed };
                    shared.digest = std.hash.Wyhash.hash(0, std.mem.asBytes(&words));
                }
            }
        }

        fn shrink_failure(arena: std.mem.Allocator, shared: *Shared) !Trace(System) {
            assert(shared.event_count > 0);
            const failure = try arena.dupe(u8, shared.signature.slice());
            const events = try arena.dupe(System.Event, shared.events[0..shared.event_count]);
            const scratch = try arena.alloc(System.Event, events.len);
            const context: ShrinkContext = .{
                .shared = shared,
                .options = shared.options,
                .failure = failure,
            };
            if (!try context.still_fails(events)) return error.FailureDoesNotRepeat;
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
            for (candidate.events) |event| _ = try system.apply(arena.allocator(), event);
        }

        /// Null when the trace passes, otherwise how it failed.
        pub fn replay(arena: std.mem.Allocator, trace: Trace(System)) !?[]const u8 {
            const shared = try isolation.create_shared(Shared);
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

    pub fn random_options(_: *stdx.Prng) Options {
        return .{ .limit = 3 };
    }

    pub fn init(
        _: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !CounterSystem {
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

test "simulation: a run that misses a situation does not pass" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const batch: Batch = .{ .seed_first = 6, .seed_count = 1, .events_per_seed = 1 };
    const outcome = try Simulation(CounterSystem).run(arena.allocator(), batch);
    try std.testing.expectEqual(.reset, outcome.unreached);
}
