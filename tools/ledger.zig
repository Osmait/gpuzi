//! A ledger is a file with one line per check that ran and passed. `tools/plan.zig` believes only
//! ledgers, so nothing counts as done unless it was executed.

const std = @import("std");

/// Before the name of a check that this computer cannot do. Another one has to.
pub const away = "away ";

pub fn write(io: std.Io, path: []const u8, checks: []const []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    for (checks) |check| try writer.interface.print("{s}\n", .{check});
    try writer.interface.flush();
}
