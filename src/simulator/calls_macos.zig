//! The few calls to the system that `isolation.zig` makes, with the names and the results that they
//! have in `std.os.linux`. A Mac offers them only through its C library.

const std = @import("std");

pub const PROT = std.c.PROT;
pub const MAP = std.c.MAP;
pub const pid_t = std.c.pid_t;

const c_fork = @extern(*const fn () callconv(.c) c_int, .{ .name = "fork" });

/// Both the answer and the error in one number, as a call to Linux gives them.
fn result_of(answer: i64) usize {
    if (answer != -1) return @bitCast(@as(isize, @intCast(answer)));
    const code: isize = std.c._errno().*;
    return @bitCast(-code);
}

pub fn errno(result: usize) std.c.E {
    const answer: isize = @bitCast(result);
    if (answer >= 0 or answer < -4_096) return .SUCCESS;
    return @fromBackingInt(@intCast(-answer));
}

/// Without what the program wanted to do at its end, which is of the parent.
pub fn exit_group(status: i32) noreturn {
    std.c._exit(status);
}

pub fn fork() usize {
    return result_of(c_fork());
}

pub fn waitpid(pid: pid_t, status: *i32, options: u32) usize {
    return result_of(std.c.waitpid(pid, status, @intCast(options)));
}

pub fn munmap(address: [*]const u8, size: usize) usize {
    return result_of(std.c.munmap(@ptrCast(@alignCast(address)), size));
}

pub fn mmap(
    address: ?[*]align(std.heap.page_size_min) u8,
    size: usize,
    protection: PROT,
    flags: MAP,
    descriptor: i32,
    offset: i64,
) usize {
    const found = std.c.mmap(address, size, protection, flags, descriptor, offset);
    if (found == std.c.MAP_FAILED) return result_of(-1);
    return @intFromPtr(found);
}
