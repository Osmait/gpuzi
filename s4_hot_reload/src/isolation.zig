//! Runs something in a child process, where a crash is one more answer.

const std = @import("std");
const linux = std.os.linux;

/// Memory that a child and its parent both see.
pub fn create_shared(comptime T: type) !*align(8) T {
    const protection: linux.PROT = .{ .READ = true, .WRITE = true };
    const flags: linux.MAP = .{ .TYPE = .SHARED, .ANONYMOUS = true };
    const address = linux.mmap(null, @sizeOf(T), protection, flags, -1, 0);
    if (linux.errno(address) != .SUCCESS) return error.SharedMemoryUnavailable;
    return @ptrFromInt(address);
}

pub const End = enum { ended, failed, killed };

pub fn run_apart(context: anytype, comptime work: anytype) !End {
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return error.ForkFailed;
    if (pid == 0) linux.exit_group(if (work(context)) |_| 0 else |_| 1);
    var status: i32 = 0;
    while (true) {
        const result = linux.waitpid(@intCast(pid), &status, 0);
        switch (linux.errno(result)) {
            .SUCCESS => break,
            .INTR => continue,
            else => return error.WaitFailed,
        }
    }
    if (status == 0) return .ended;
    return if (status & 0x7f == 0) .failed else .killed;
}
