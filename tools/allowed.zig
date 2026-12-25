//! How far a number may be from the one that is written down.

const std = @import("std");

pub const Allowed = struct {
    limit: u64,
    /// Out of a hundred, to both sides.
    margin: u64,

    /// Null when it is within the margin. Otherwise how much more it is, out of a hundred, or less.
    pub fn outside(allowed: Allowed, value: u64) ?f64 {
        const room: u64 = @intCast(@as(u128, allowed.limit) * allowed.margin / 100);
        if (value >= allowed.limit - room and value <= allowed.limit +| room) return null;
        const limit: f64 = @floatFromInt(@max(allowed.limit, 1));
        return (@as(f64, @floatFromInt(value)) / limit - 1) * 100;
    }
};

test "allowed: both ends are inside, and one more is not" {
    const allowed: Allowed = .{ .limit = 1_000, .margin = 10 };
    for ([_]u64{ 900, 1_000, 1_100 }) |value| {
        try std.testing.expectEqual(null, allowed.outside(value));
    }
    try std.testing.expectApproxEqAbs(10.1, allowed.outside(1_101).?, 0.001);
    try std.testing.expectApproxEqAbs(-10.1, allowed.outside(899).?, 0.001);
}

test "allowed: what has no number yet, and the largest one, are numbers too" {
    const nothing: Allowed = .{ .limit = 0, .margin = 10 };
    try std.testing.expectEqual(null, nothing.outside(0));
    try std.testing.expect(nothing.outside(5).? > 0);
    const most: Allowed = .{ .limit = std.math.maxInt(u64), .margin = 100 };
    try std.testing.expectEqual(null, most.outside(std.math.maxInt(u64)));
    try std.testing.expectEqual(null, most.outside(0));
}
