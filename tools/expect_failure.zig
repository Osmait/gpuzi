//! Runs a program that has a mistake inside, and demands that it fails and says why.
//!
//! expect_failure --failure TEXT --check NAME --ledger FILE -- PROGRAM ARGUMENTS...

const std = @import("std");
const ledger = @import("ledger.zig");

const said_max = 1 << 20;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    if (words.len < 9 or !std.mem.eql(u8, words[7], "--")) return error.WrongArguments;
    for ([_][]const u8{ "--failure", "--check", "--ledger" }, 0..) |name, index| {
        if (!std.mem.eql(u8, words[1 + 2 * index], name)) return error.WrongArguments;
    }
    const failure = words[2];
    const result = try std.process.run(arena, init.io, .{
        .argv = words[8..],
        .stderr_limit = .limited(said_max),
    });
    if (result.term == .exited and result.term.exited == 0) return error.FaultNotDetected;
    if (std.mem.indexOf(u8, result.stderr, failure) == null) {
        std.debug.print("expected `{s}`, and it said:\n{s}\n", .{ failure, result.stderr });
        return error.DetectedDifferently;
    }
    try ledger.write(init.io, words[6], &.{words[4]});
}
