//! When the screen may take another frame, for a system that does not say when it took one.

const std = @import("std");

pub const FrameClock = struct {
    /// Null when nobody waits for that.
    due_ns: ?u64 = null,
    /// When the last one was taken.
    last_ns: u64 = 0,

    /// A frame was drawn. It is taken at the next step of the screen and not a whole step after
    /// now, or each frame would last a step and what it takes to draw it.
    pub fn commit(clock: *FrameClock, now_ns: u64, every_ns: u64) void {
        // Another one in its place is taken when that one would have been.
        if (clock.due_ns != null) return;
        const late = (now_ns -| clock.last_ns) / every_ns;
        // After a rest there are no steps to go on with.
        const start = if (late <= 1) clock.last_ns + late * every_ns else now_ns;
        clock.due_ns = start + every_ns;
    }

    /// True once for each frame, when its time came.
    pub fn end(clock: *FrameClock, now_ns: u64) bool {
        const due_ns = clock.due_ns orelse return false;
        if (now_ns < due_ns) return false;
        clock.* = .{ .last_ns = due_ns };
        return true;
    }
};

test "frame clock: what a frame takes to draw does not make the next one later" {
    const every = 1_000;
    var clock: FrameClock = .{};
    var now: u64 = 50_000;
    clock.commit(now, every);
    try std.testing.expect(!clock.end(now + every - 1));
    const start = now + every;
    now = start;
    // Each one is noticed a little late, and takes most of the time that there is.
    for (0..100) |step| {
        try std.testing.expectEqual(start + step * every, clock.due_ns.?);
        try std.testing.expect(clock.end(now));
        try std.testing.expect(!clock.end(now));
        clock.commit(now + 900, every);
        now = clock.due_ns.? + 50;
    }
}

test "frame clock: a slow frame loses one step, and after a rest a new step begins" {
    const every = 1_000;
    var clock: FrameClock = .{ .due_ns = 5_000 };
    try std.testing.expect(clock.end(5_010));
    clock.commit(6_300, every);
    try std.testing.expectEqual(7_000, clock.due_ns.?);
    // Another frame instead of that one does not move it.
    clock.commit(6_900, every);
    try std.testing.expectEqual(7_000, clock.due_ns.?);
    try std.testing.expect(clock.end(7_000));
    clock.commit(90_400, every);
    try std.testing.expectEqual(91_400, clock.due_ns.?);
}
