//! A ledger is a file with one line per check that ran and passed. `tools/plan.zig` believes only
//! ledgers, so nothing counts as done unless it was executed.

const std = @import("std");

/// Before the name of a check that this computer cannot do. Another one has to.
pub const away = "away ";

/// What a ledger says of a check. One that this computer cannot do is said too: if it was left out,
/// the verifier would take it for one that nobody ran.
pub fn line_of(comptime check: []const u8, can_do: bool) []const u8 {
    return if (can_do) check else away ++ check;
}

pub fn write(io: std.Io, path: []const u8, checks: []const []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    for (checks) |check| try writer.interface.print("{s}\n", .{check});
    try writer.interface.flush();
}

test "ledger: a check that this computer cannot do is said, and not left out" {
    try std.testing.expectEqualStrings("limits.memory", line_of("limits.memory", true));
    try std.testing.expectEqualStrings("away limits.memory", line_of("limits.memory", false));
}
