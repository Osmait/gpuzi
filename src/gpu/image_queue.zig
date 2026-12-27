//! Notices that the frames wait for each other on their way to the screen, and says when one
//! refresh without a frame would end that.
//!
//! A screen that takes images from a queue shows one in each refresh, and the app gives one in each
//! refresh too. When one of them is late once, the queue keeps one more from then on: every image
//! waits there for a whole refresh, and the app waits for an image that is free. Nobody loses a
//! frame, but all that the person does is seen one refresh later until the app rests.

const std = @import("std");

pub const ImageQueue = struct {
    /// Frames in a row that waited long for their image.
    long_count: u32 = 0,
    /// Frames since the last refresh that was left out.
    since_skip: u32 = std.math.maxInt(u32),
    /// So many frames have to pass until the next one is left out.
    pause: u32 = pause_min,

    /// Less than any screen takes for a refresh, and more than a free image takes to arrive.
    pub const long_ns = 2 * std.time.ns_per_ms;
    /// One frame that waits is nothing, because it may be the late one itself.
    const long_count_max = 4;
    const pause_min = 60;
    const pause_max = 7_200;

    /// How long a frame waited for its image. True when the next refresh should pass without one.
    pub fn waited(queue: *ImageQueue, wait_ns: u64) bool {
        queue.since_skip +|= 1;
        queue.long_count = if (wait_ns >= long_ns) queue.long_count +| 1 else 0;
        if (queue.long_count < long_count_max or queue.since_skip < queue.pause) return false;
        // A screen may make them wait always. Then each time helps for a short while or not at all,
        // and it is tried less and less.
        const has_helped = queue.since_skip >= 4 *| queue.pause;
        queue.pause = if (has_helped) pause_min else @min(2 * queue.pause, pause_max);
        queue.since_skip = 0;
        queue.long_count = 0;
        return true;
    }
};

/// It takes one image in each refresh, and the app gives one too.
const TestScreen = struct {
    queue: ImageQueue = .{},
    /// Images that were given and are not on the screen yet.
    waiting: u32 = 0,
    /// It always keeps one more than it needs.
    is_slow: bool = false,
    skips_count: u32 = 0,
    long_count: u32 = 0,

    fn frame(screen: *TestScreen) void {
        const is_long = screen.is_slow or screen.waiting > 0;
        screen.long_count += @intFromBool(is_long);
        const wait: u64 = if (is_long) 8 * std.time.ns_per_ms else 50 * std.time.ns_per_us;
        if (!screen.queue.waited(wait)) return;
        screen.skips_count += 1;
        screen.waiting -|= 1;
    }
};

test "image queue: after a late frame one refresh passes, and nobody waits any more" {
    var screen: TestScreen = .{};
    for (0..100) |_| screen.frame();
    try std.testing.expectEqual(0, screen.skips_count);
    for (0..5) |_| {
        screen.waiting += 1;
        for (0..1_000) |_| screen.frame();
        try std.testing.expectEqual(0, screen.waiting);
    }
    try std.testing.expectEqual(5, screen.skips_count);
    try std.testing.expectEqual(5 * ImageQueue.long_count_max, screen.long_count);
}

test "image queue: one frame that waits alone is left alone" {
    var queue: ImageQueue = .{};
    for (0..200) |index| {
        const wait: u64 = if (index % 4 == 0) 0 else ImageQueue.long_ns;
        try std.testing.expect(!queue.waited(wait));
    }
}

test "image queue: a screen that always makes them wait loses almost no refresh" {
    var screen: TestScreen = .{ .is_slow = true };
    for (0..100_000) |_| screen.frame();
    try std.testing.expect(screen.skips_count < 25);
}
