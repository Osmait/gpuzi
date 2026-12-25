//! How long the retained core takes with the load of docs/budgets/phase-2.md: a list of 3,000 rows,
//! each with a box, an icon and a label. Nothing is drawn, so no window is needed.
//!
//! It only prints. What it says about one computer goes to the budget by hand.

const std = @import("std");
const many_rows = @import("many_rows.zig");
const platform = @import("platform");
const Change = many_rows.Change;
const ManyRows = many_rows.ManyRows;

const rows_many = 3_000;
const rows_few = 100;
const samples_count = 2_000;
/// Each of these describes every row, so it takes a thousand times longer.
const samples_count_all = 300;

fn measure(bench: *ManyRows, change: Change, samples: []u64) !void {
    for (samples, 0..) |*sample, index| {
        const begin_ns = platform.now_ns();
        bench.apply(change, @intCast(index));
        try bench.show();
        sample.* = platform.now_ns() - begin_ns;
    }
    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
}

pub fn main(init: std.process.Init) !void {
    var storage: [samples_count]u64 = undefined;
    for ([_]u32{ rows_few, rows_many }) |rows_count| {
        var bench: ManyRows = try .init(init.gpa, rows_count);
        defer bench.deinit(init.gpa);
        for (std.enums.values(Change)) |change| {
            const count: u32 = if (change == .everything) samples_count_all else samples_count;
            const samples = storage[0..count];
            try measure(&bench, change, samples);
            std.debug.print("{d} rows, {t}: p50 {d} p99 {d} max {d} ns\n", .{
                rows_count,
                change,
                samples[count / 2],
                samples[count * 99 / 100],
                samples[count - 1],
            });
        }
    }
}
