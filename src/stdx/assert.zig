/// Active in every build mode. The standard one becomes undefined behavior in ReleaseFast, and a
/// library cannot choose how it is built.
pub inline fn assert(ok: bool) void {
    if (!ok) assert_failed();
}

fn assert_failed() noreturn {
    @branchHint(.cold);
    @panic("assertion failed");
}

test "assert: a true condition does nothing" {
    assert(true);
}
