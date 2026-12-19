//! Rule 6: what it costs to find a function by its name among 64, against calling a pointer.

const std = @import("std");
const contract = @import("contract");

const Handler = struct { function: u64, entity: u64, argument: u64 };

const size_max = 24;
const resolve_ns_max = 100;
const function_count = 64;
const calls = 20_000_000;

fn add(state: *anyopaque, argument: u64) callconv(.c) void {
    const total: *u64 = @ptrCast(@alignCast(state));
    total.* +%= argument;
}

pub fn measure(io: std.Io) bool {
    var functions: [function_count]contract.Function = undefined;
    for (&functions, 0..) |*function, index| {
        const name = std.hash.Fnv1a_64.hash(std.mem.asBytes(&index));
        function.* = .{ .call = add, .name = name, .signature = name };
    }
    const pointer_ns = run(io, &functions, false);
    const resolve_ns = run(io, &functions, true);
    std.debug.print(
        "rule 6: {d} bytes; {d:.1} ns through a pointer, {d:.1} ns by name among {d}\n",
        .{ @sizeOf(Handler), pointer_ns, resolve_ns, function_count },
    );
    return @sizeOf(Handler) <= size_max and resolve_ns <= resolve_ns_max;
}

/// Only the last quarter of the table, which is the slow part of a search from the start.
fn run(io: std.Io, functions: *[function_count]contract.Function, by_name: bool) f64 {
    var total: u64 = 0;
    const start = std.Io.Clock.awake.now(io);
    for (0..calls) |round| {
        const index = function_count - 1 - (round % (function_count / 4));
        const stored = functions[index];
        std.mem.doNotOptimizeAway(functions);
        const call = if (by_name) find(functions, stored.signature).? else stored.call;
        call(&total, round);
    }
    std.mem.doNotOptimizeAway(total);
    const elapsed = start.durationTo(std.Io.Clock.awake.now(io)).toNanoseconds();
    return @as(f64, @floatFromInt(elapsed)) / calls;
}

fn find(functions: []const contract.Function, signature: u64) ?contract.Call {
    for (functions) |function| if (function.signature == signature) return function.call;
    return null;
}
