//! How many instructions of this thread ran, as the processor counts them. The same work gives
//! nearly the same number each time, whatever else the computer does, which no clock can say.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

pub const Instructions = struct {
    file: i32,

    /// Null where nobody counts them: outside of Linux, in most virtual machines, or where the
    /// system lets no program ask.
    pub fn init() ?Instructions {
        if (builtin.os.tag != .linux) return null;
        var asked: linux.perf_event_attr = .{
            .type = .HARDWARE,
            .config = @backingInt(linux.PERF.COUNT.HW.INSTRUCTIONS),
            .flags = .{ .exclude_kernel = true, .exclude_hv = true },
        };
        const this_thread = 0;
        const any_processor = -1;
        const result = linux.perf_event_open(&asked, this_thread, any_processor, -1, 0);
        if (linux.errno(result) != .SUCCESS) return null;
        const counter: Instructions = .{ .file = @intCast(result) };
        // Some virtual machines open it and never count.
        if (counter.read() == null or counter.read().? == 0) {
            counter.deinit();
            return null;
        }
        return counter;
    }

    pub fn deinit(counter: Instructions) void {
        _ = linux.close(counter.file);
    }

    pub fn read(counter: Instructions) ?u64 {
        var count: u64 = 0;
        const size = linux.read(counter.file, std.mem.asBytes(&count), @sizeOf(u64));
        return if (size == @sizeOf(u64)) count else null;
    }
};

test "instructions: ten times the work is close to ten times the instructions" {
    // Where nobody counts them there is nothing to compare, and `limits` says so.
    const counter = Instructions.init() orelse return;
    defer counter.deinit();
    var counts: [2]u64 = undefined;
    for (&counts, [_]u32{ 10_000, 100_000 }) |*count, times| {
        const before = counter.read().?;
        var sum: u32 = 1;
        for (0..times) |index| {
            sum = sum *% 31 +% @as(u32, @intCast(index));
            std.mem.doNotOptimizeAway(sum);
        }
        count.* = counter.read().? - before;
    }
    try std.testing.expect(counts[0] >= 10_000);
    try std.testing.expect(counts[1] > counts[0] * 9 and counts[1] < counts[0] * 11);
}
