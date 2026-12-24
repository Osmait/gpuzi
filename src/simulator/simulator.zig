//! simulator run [--system NAME] [--seed N] [--seeds N] [--events N] [--processes N]
//!               [--ledger FILE] [--digest FILE]
//! simulator replay DIRECTORY [--ledger FILE]
//! simulator expect-failure --system NAME --failure TEXT [--check NAME] [--ledger FILE]
//!
//! A failure prints its seed and commit, and leaves the shortest trace that still fails in
//! `zig-out/failures`. Move that file to `tests/regressions` together with the fix.

const std = @import("std");
const isolation = @import("isolation.zig");
const ledger = @import("ledger");
const options = @import("options");
const simulation = @import("simulation.zig");
const BusSystem = @import("bus_system.zig").BusSystem;
const ComposerSystem = @import("composer_system.zig").ComposerSystem;
const EntitySystem = @import("entity_system.zig").EntitySystem;
const FocusSystem = @import("focus_system.zig").FocusSystem;
const FrameSystem = @import("frame_system.zig").FrameSystem;
const GpuSystem = @import("gpu_system.zig").GpuSystem;
const InkSystem = @import("ink_system.zig").InkSystem;
const LayoutSystem = @import("layout_system.zig").LayoutSystem;
const NestedSystem = @import("nested_system.zig").NestedSystem;
const OutsideSystem = @import("outside_system.zig").OutsideSystem;
const PoolSystem = @import("pool_system.zig").PoolSystem;
const PopupSystem = @import("popup_system.zig").PopupSystem;
const QueueSystem = @import("queue_system.zig").QueueSystem;
const RowsSystem = @import("rows_system.zig").RowsSystem;
const ScrollSystem = @import("scroll_system.zig").ScrollSystem;
const SectionsSystem = @import("sections_system.zig").SectionsSystem;
const ShortcutsSystem = @import("shortcuts_system.zig").ShortcutsSystem;
const SpringsSystem = @import("springs_system.zig").SpringsSystem;
const StripsSystem = @import("strips_system.zig").StripsSystem;
const HoverSystem = @import("hover_system.zig").HoverSystem;
const TextSystem = @import("text_system.zig").TextSystem;
const Simulation = simulation.Simulation;

pub const panic = std.debug.FullPanic(isolation.on_panic);

const systems_all = .{
    BusSystem,
    PoolSystem,
    GpuSystem,
    LayoutSystem,
    EntitySystem,
    QueueSystem,
    FrameSystem,
    TextSystem,
    ComposerSystem,
    FocusSystem,
    ScrollSystem,
    RowsSystem,
    SectionsSystem,
    StripsSystem,
    OutsideSystem,
    HoverSystem,
    PopupSystem,
    InkSystem,
    NestedSystem,
    ShortcutsSystem,
    SpringsSystem,
};
/// A build with a fault has only the system that must notice it. There are a hundred of them, and
/// most of what each one takes is compiling.
const systems = if (options.system.len == 0) systems_all else .{SystemCalled(options.system)};

fn SystemCalled(comptime name: []const u8) type {
    inline for (systems_all) |System| if (std.mem.eql(u8, System.name, name)) return System;
    @compileError("there is no system called " ++ name);
}

const trace_size_max = 1 << 20;

const Arguments = struct {
    command: enum { run, replay, @"expect-failure" },
    directory: []const u8 = "",
    batch: simulation.Batch = .{ .seed_first = 1, .seed_count = 1_000, .events_per_seed = 1_000 },
    system: []const u8 = "",
    failure: []const u8 = "",
    check: ?[]const u8 = null,
    ledger: ?[]const u8 = null,
    digest: ?[]const u8 = null,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try parse(try init.minimal.args.toSlice(arena));
    switch (arguments.command) {
        .run => try run(arena, init.io, arguments),
        .replay => try replay(arena, init.io, arguments),
        .@"expect-failure" => try expect_failure(arena, init.io, arguments),
    }
}

fn parse(words: []const [:0]const u8) !Arguments {
    if (words.len < 2) return error.MissingCommand;
    const Command = @FieldType(Arguments, "command");
    const command = std.meta.stringToEnum(Command, words[1]) orelse return error.UnknownCommand;
    var arguments: Arguments = .{ .command = command };
    var index: u32 = 2;
    if (command == .replay) {
        if (words.len < 3) return error.MissingDirectory;
        arguments.directory = words[2];
        index = 3;
    }
    while (index < words.len) : (index += 2) {
        if (index + 1 == words.len) return error.MissingValue;
        const value = words[index + 1];
        const Flag = enum {
            @"--seed",
            @"--seeds",
            @"--events",
            @"--processes",
            @"--ledger",
            @"--digest",
            @"--system",
            @"--failure",
            @"--check",
        };
        const flag = std.meta.stringToEnum(Flag, words[index]) orelse return error.UnknownFlag;
        switch (flag) {
            .@"--seed" => arguments.batch.seed_first = try std.fmt.parseInt(u64, value, 10),
            .@"--seeds" => arguments.batch.seed_count = try std.fmt.parseInt(u64, value, 10),
            .@"--events" => arguments.batch.events_per_seed = try std.fmt.parseInt(u32, value, 10),
            .@"--processes" => arguments.batch.processes = try std.fmt.parseInt(u32, value, 10),
            .@"--ledger" => arguments.ledger = value,
            .@"--digest" => arguments.digest = value,
            .@"--system" => arguments.system = value,
            .@"--failure" => arguments.failure = value,
            .@"--check" => arguments.check = value,
        }
    }
    if (arguments.batch.seed_count == 0) return error.NoSeeds;
    if (arguments.batch.events_per_seed == 0) return error.NoEvents;
    if (arguments.batch.events_per_seed > simulation.events_max) return error.TooManyEvents;
    if (arguments.batch.processes == 0) return error.NoProcesses;
    if (arguments.batch.processes > simulation.processes_max) return error.TooManyProcesses;
    return arguments;
}

/// An event of some systems takes as long as many events of the others.
fn batch_for(comptime System: type, batch: simulation.Batch) simulation.Batch {
    var result = batch;
    if (@hasDecl(System, "events_divisor")) {
        result.events_per_seed = @max(1, batch.events_per_seed / System.events_divisor);
    }
    return result;
}

fn run(arena: std.mem.Allocator, io: std.Io, arguments: Arguments) !void {
    var checks: std.ArrayList([]const u8) = .empty;
    var digests: std.ArrayList([]const u8) = .empty;
    var is_known = false;
    inline for (systems) |System| {
        if (arguments.system.len == 0 or std.mem.eql(u8, System.name, arguments.system)) {
            is_known = true;
            try run_system(System, arena, io, arguments.batch, &checks, &digests);
        }
    }
    if (!is_known) return error.UnknownSystem;
    if (arguments.ledger) |path| try ledger.write(io, path, checks.items);
    if (arguments.digest) |path| try ledger.write(io, path, digests.items);
}

fn run_system(
    comptime System: type,
    arena: std.mem.Allocator,
    io: std.Io,
    batch: simulation.Batch,
    checks: *std.ArrayList([]const u8),
    digests: *std.ArrayList([]const u8),
) !void {
    switch (try Simulation(System).run(arena, batch_for(System, batch))) {
        .passed => |passed| {
            try checks.append(arena, "simulation." ++ System.name);
            inline for (System.checks) |check| {
                try checks.append(arena, "simulation." ++ System.name ++ "." ++ check);
            }
            if (@hasDecl(System, "milestones")) {
                inline for (System.milestones) |milestone| {
                    const check = "simulation." ++ System.name ++ "." ++ milestone.check;
                    if (passed.applied_count >= milestone.events) {
                        try checks.append(arena, check);
                    }
                }
            }
            const format = System.name ++ " {x:0>16}";
            try digests.append(arena, try std.fmt.allocPrint(arena, format, .{passed.digest}));
        },
        .unreached => |situation| {
            std.debug.print("{s}: never reached `{t}`; use more seeds or events\n", .{
                System.name,
                situation,
            });
            return error.SituationNotReached;
        },
        .failed => |failed| {
            try report(arena, io, System, failed.seed, failed.trace);
            return error.SimulationFailed;
        },
    }
}

fn report(
    arena: std.mem.Allocator,
    io: std.Io,
    comptime System: type,
    seed: u64,
    trace: simulation.Trace(System),
) !void {
    const path = try std.fmt.allocPrint(arena, "zig-out/failures/{s}-{d}.zon", .{
        System.name,
        seed,
    });
    try std.Io.Dir.cwd().createDirPath(io, "zig-out/failures");
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    try std.zon.stringify.serialize(trace, .{}, &writer.interface);
    try writer.interface.writeAll("\n");
    try writer.interface.flush();
    std.debug.print(
        \\{s}: {s}
        \\  seed    {d}
        \\  commit  {s}
        \\  trace   {s} ({d} events)
        \\
    , .{ System.name, trace.failure, seed, commit(arena, io), path, trace.events.len });
}

/// Best effort: a report without its commit is still worth printing.
fn commit(arena: std.mem.Allocator, io: std.Io) []const u8 {
    const cwd = std.Io.Dir.cwd();
    const head = cwd.readFileAlloc(io, ".git/HEAD", arena, .limited(4096)) catch return "unknown";
    const prefix = "ref: ";
    if (!std.mem.startsWith(u8, head, prefix)) return std.mem.trim(u8, head, "\n");
    const reference = std.mem.trim(u8, head[prefix.len..], "\n");
    const path = std.fmt.allocPrint(arena, ".git/{s}", .{reference}) catch return "unknown";
    const hash = cwd.readFileAlloc(io, path, arena, .limited(4096)) catch return reference;
    return std.mem.trim(u8, hash, "\n");
}

/// Every stored trace was a bug once. All of them must pass now.
fn replay(arena: std.mem.Allocator, io: std.Io, arguments: Arguments) !void {
    var directory = try std.Io.Dir.cwd().openDir(io, arguments.directory, .{ .iterate = true });
    defer directory.close(io);
    var iterator = directory.iterate();
    var count: u32 = 0;
    var failed: u32 = 0;
    while (try iterator.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".zon")) continue;
        count += 1;
        const limit: std.Io.Limit = .limited(trace_size_max);
        const text = try directory.readFileAllocOptions(io, entry.name, arena, limit, .of(u8), 0);
        const failure = try replay_text(arena, text) orelse continue;
        failed += 1;
        std.debug.print("{s}/{s}: {s}\n", .{ arguments.directory, entry.name, failure });
    }
    if (failed > 0) return error.RegressionFailed;
    if (count == 0) return error.NoRegressions;
    if (arguments.ledger) |path| try ledger.write(io, path, &.{"simulation.regressions"});
}

fn replay_text(arena: std.mem.Allocator, text: [:0]const u8) !?[]const u8 {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const header = try std.zon.parse.fromSlice(struct { system: []const u8 }, .{
        .gpa = arena,
        .arena = arena,
        .source = text,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    });
    inline for (systems) |System| {
        if (std.mem.eql(u8, header.system, System.name)) {
            const trace = try std.zon.parse.fromSlice(simulation.Trace(System), .{
                .gpa = arena,
                .arena = arena,
                .source = text,
                .diagnostics = &diagnostics,
            });
            return Simulation(System).replay(arena, trace);
        }
    }
    return error.UnknownSystem;
}

/// For a build with a fault injected on purpose: the fault must be found, and found as expected.
fn expect_failure(arena: std.mem.Allocator, io: std.Io, arguments: Arguments) !void {
    inline for (systems) |System| {
        if (std.mem.eql(u8, arguments.system, System.name)) {
            const outcome = try Simulation(System).run(arena, arguments.batch);
            if (outcome != .failed) return error.FaultNotDetected;
            const found = outcome.failed.trace.failure;
            if (!std.mem.eql(u8, found, arguments.failure)) {
                std.debug.print("expected `{s}`, found `{s}`\n", .{ arguments.failure, found });
                return error.DetectedDifferently;
            }
            const check = arguments.check orelse return;
            if (arguments.ledger) |path| try ledger.write(io, path, &.{check});
            return;
        }
    }
    return error.UnknownSystem;
}

test {
    _ = isolation;
    _ = simulation;
    _ = @import("shrink.zig");
    _ = @import("text_model.zig");
}
