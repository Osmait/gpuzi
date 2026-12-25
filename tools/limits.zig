//! What two apps may cost. In the one of gui-bench, the instructions of each thing that a person
//! does and the memory that it asks for. In a list where each row is a view, those of changing one.
//! `tests/limits.zon` has how much, and a change that needs more fails here, on any computer,
//! however busy it is.
//!
//! limits [--write FILE] [--ledger FILE]
//!
//! One that needs far less fails too, until the file says so: a limit that is not close to the
//! truth would let the next change waste all of it.

const std = @import("std");
const builtin = @import("builtin");
const dashboard = @import("dashboard");
const files = @import("test_fonts");
const ledger = @import("ledger");
const many_rows = @import("many_rows.zig");
const steps = @import("dashboard_steps.zig");
const Allowed = @import("allowed.zig").Allowed;
const Change = many_rows.Change;
const CountedAllocator = @import("counted_allocator.zig").Counted;
const Desk = @import("desk.zig").Desk;
const FontFamily = @import("runtime").FontFamily;
const Instructions = @import("instructions.zig").Instructions;

/// Bytes, of the whole interface.
const Memory = struct { at_start: u64, at_most: u64 };
const Cost = struct { step: []const u8, count: u64 };
const Limits = struct { memory: Memory, instructions: []const Cost };

const limits: Limits = @import("limits");

/// Out of a hundred. The memory is always the same. The instructions change a little with the
/// version of the libraries for text.
const memory_margin = 2;
const instructions_margin = 10;

/// One for each weight of the app.
const families: [3]FontFamily = @splat(.{ .name = "sans", .bytes = files.latin });

const rows_count = 3_000;
/// Even, because each step undoes the one before. Many, so that the first one weighs little.
const times = 40;

const steps_count = std.enums.values(steps.Step).len;
const Row = struct { change: Change, name: []const u8 };
const rows = [_]Row{
    .{ .change = .icon, .name = "one_icon_of_all_rows" },
    .{ .change = .label, .name = "one_label_of_all_rows" },
};

/// What the file has was counted here.
const has_known_instructions = builtin.cpu.arch == .x86_64;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    const counter = if (has_known_instructions) Instructions.init() else null;
    defer if (counter) |some| some.deinit();
    const costs = try arena.alloc(Cost, steps_count + rows.len);
    const memory = try count_dashboard(arena, init.gpa, counter, costs[0..steps_count]);
    try count_rows(init.gpa, counter, costs[steps_count..]);
    const counted: Limits = .{ .memory = memory, .instructions = costs };
    if (words.len == 3 and std.mem.eql(u8, words[1], "--write")) {
        if (counter == null) return error.NobodyCountsInstructions;
        return write(init.io, words[2], counted);
    }
    const is_known = words.len == 3 and std.mem.eql(u8, words[1], "--ledger");
    if (words.len != 1 and !is_known) return error.WrongArguments;
    if (!is_within(counted, counter != null)) {
        std.debug.print("limits: if it is worth it, `zig build limits -- --write " ++
            "tests/limits.zon` and say why in the commit\n", .{});
        return error.OutOfLimits;
    }
    if (words.len == 1) return std.debug.print("limits: nothing costs more than before\n", .{});
    const checks: []const []const u8 = &.{ "limits.memory", "limits.instructions" };
    try ledger.write(init.io, words[2], checks[0..if (counter == null) 1 else 2]);
}

fn is_within(counted: Limits, has_instructions: bool) bool {
    var is_right = compare("memory at the start", counted.memory.at_start, .{
        .limit = limits.memory.at_start,
        .margin = memory_margin,
    });
    is_right = compare("memory at most", counted.memory.at_most, .{
        .limit = limits.memory.at_most,
        .margin = memory_margin,
    }) and is_right;
    if (!has_instructions) {
        std.debug.print("limits: nobody counts instructions here, so only the memory was " ++
            "compared\n", .{});
        return is_right;
    }
    for (counted.instructions) |cost| {
        is_right = compare(cost.step, cost.count, .{
            // One without a limit is out of it.
            .limit = known_count(cost.step) orelse 1,
            .margin = instructions_margin,
        }) and is_right;
    }
    return is_right;
}

fn count_dashboard(
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    counter: ?Instructions,
    costs: []Cost,
) !Memory {
    var memory: CountedAllocator = .{ .inner = gpa };
    const ui = try dashboard.create_ui_with(arena, memory.allocator(), .{
        .rows = rows_count,
    }, .{ .families = &families });
    defer ui.deinit(memory.allocator());
    var desk: Desk = try .init(gpa, ui, .{ .width = 1_280, .height = 800 });
    defer desk.app.deinit(gpa);
    const at_start = memory.now;
    try steps.enter(&desk);
    for (costs, std.enums.values(steps.Step)) |*cost, step| {
        try steps.prepare(&desk, step);
        const before = now(counter);
        for (0..times) |index| _ = try steps.take(&desk, step, index);
        cost.* = .{ .step = @tagName(step), .count = (now(counter) - before) / times };
        try steps.leave(&desk, step);
    }
    return .{ .at_start = at_start, .at_most = memory.most };
}

fn count_rows(gpa: std.mem.Allocator, counter: ?Instructions, costs: []Cost) !void {
    var list: many_rows.ManyRows = try .init(gpa, rows_count);
    defer list.deinit(gpa);
    for (costs, rows) |*cost, row| {
        const before = now(counter);
        for (0..times) |index| {
            list.apply(row.change, @intCast(index));
            try list.show();
        }
        cost.* = .{ .step = row.name, .count = (now(counter) - before) / times };
    }
}

fn now(counter: ?Instructions) u64 {
    return if (counter) |some| some.read().? else 0;
}

fn known_count(step: []const u8) ?u64 {
    for (limits.instructions) |known| if (std.mem.eql(u8, known.step, step)) return known.count;
    return null;
}

fn compare(name: []const u8, value: u64, allowed: Allowed) bool {
    const change = allowed.outside(value) orelse return true;
    std.debug.print("limits: {s} is {d}, and the file says {d}: {d:.1}% {s}\n", .{
        name, value, allowed.limit, @abs(change), if (change > 0) "more" else "less",
    });
    return false;
}

fn write(io: std.Io, path: []const u8, counted: Limits) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    const to = &writer.interface;
    try to.writeAll(
        \\// What two apps may cost (`tools/limits.zig`). Written by
        \\// `zig build limits -- --write tests/limits.zon`: a commit that changes it says why.
        \\.{
        \\
    );
    try to.print("    .memory = .{{ .at_start = {d}, .at_most = {d} }},\n", .{
        counted.memory.at_start, counted.memory.at_most,
    });
    try to.writeAll("    .instructions = .{\n");
    for (counted.instructions) |cost| {
        try to.print("        .{{ .step = \"{s}\", .count = {d} }},\n", .{ cost.step, cost.count });
    }
    try to.writeAll("    },\n}\n");
    try to.flush();
}
