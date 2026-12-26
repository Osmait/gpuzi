/// Active in every build mode. The standard one becomes undefined behavior in ReleaseFast, and a
/// library cannot choose how it is built.
pub inline fn assert(ok: bool) void {
    if (!ok) assert_failed();
}

fn assert_failed() noreturn {
    @branchHint(.cold);
    @panic("assertion failed");
}

/// Whether they share some byte. Only to assert that they do not: where things are in memory
/// changes from one run to the next, so nothing else may depend on it.
pub fn overlap(one: []const u8, other: []const u8) bool {
    return @intFromPtr(one.ptr) < @intFromPtr(other.ptr) + other.len and
        @intFromPtr(other.ptr) < @intFromPtr(one.ptr) + one.len;
}

test "assert: two pieces share a byte or they do not" {
    const bytes: [8]u8 = @splat(0);
    const Case = struct { [2]usize, [2]usize, bool };
    for ([_]Case{
        .{ .{ 0, 4 }, .{ 4, 8 }, false },
        .{ .{ 0, 5 }, .{ 4, 8 }, true },
        .{ .{ 2, 3 }, .{ 0, 8 }, true },
        .{ .{ 3, 3 }, .{ 3, 3 }, false },
    }) |case| {
        const one, const other, const wanted = case;
        const first = bytes[one[0]..one[1]];
        const second = bytes[other[0]..other[1]];
        for ([_]bool{ overlap(first, second), overlap(second, first) }) |found| {
            if (found != wanted) return error.WrongAnswer;
        }
    }
}

test "assert: a true condition does nothing" {
    assert(true);
}
