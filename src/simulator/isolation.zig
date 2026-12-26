//! Runs a piece of work in a child process, so a panic is one more result instead of the end of the
//! run. The child reports through shared memory. A Mac has the same calls under other names.

const std = @import("std");
const builtin = @import("builtin");
const stdx = @import("stdx");
const linux = if (builtin.os.tag == .macos) @import("calls_macos.zig") else std.os.linux;
const assert = stdx.assert;

pub const pid_t = linux.pid_t;

const signature_size_max = 200;

/// What went wrong, as text. Two runs fail "in the same way" when their signatures are equal.
pub const Signature = struct {
    bytes: [signature_size_max]u8 = undefined,
    size: u32 = 0,

    pub fn set(signature: *Signature, kind: []const u8, text: []const u8) void {
        signature.size = 0;
        for ([_][]const u8{ kind, text }) |part| {
            const room = signature_size_max - signature.size;
            const size = @min(part.len, room);
            @memcpy(signature.bytes[signature.size..][0..size], part[0..size]);
            signature.size += @intCast(size);
        }
        assert(signature.size > 0);
    }

    pub fn slice(signature: *const Signature) []const u8 {
        assert(signature.size <= signature_size_max);
        return signature.bytes[0..signature.size];
    }
};

/// Where the panic handler writes. Only set inside a child.
var panic_signature: ?*Signature = null;

pub fn on_panic(message: []const u8, return_address: ?usize) noreturn {
    if (panic_signature) |signature| {
        signature.set("panic: ", message);
        linux.exit_group(1);
    }
    std.debug.defaultPanic(message, return_address);
}

/// How many pieces of shared memory this process holds.
pub var shared_count: u32 = 0;

/// Memory that a child and its parent both see, until `release_shared`.
pub fn create_shared(comptime T: type) !*T {
    const size = @sizeOf(T);
    const protection: linux.PROT = .{ .READ = true, .WRITE = true };
    const flags: linux.MAP = .{ .TYPE = .SHARED, .ANONYMOUS = true };
    const address = linux.mmap(null, size, protection, flags, -1, 0);
    if (linux.errno(address) != .SUCCESS) return error.SharedMemoryUnavailable;
    shared_count += 1;
    return @ptrFromInt(address);
}

/// Nobody sees it any more from here. A child that runs keeps its own view.
pub fn release_shared(shared: anytype) void {
    const size = @sizeOf(@typeInfo(@TypeOf(shared)).pointer.child);
    const result = linux.munmap(@ptrCast(shared), size);
    assert(linux.errno(result) == .SUCCESS);
    shared_count -= 1;
}

/// False when `work` returned an error, panicked or crashed; then `signature` says how.
pub fn succeeds(signature: *Signature, context: anytype, comptime work: anytype) !bool {
    return finish(signature, try start(signature, context, work));
}

/// Goes on at the same time as the caller, until `finish`.
pub fn start(signature: *Signature, context: anytype, comptime work: anytype) !linux.pid_t {
    signature.* = .{};
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return error.ForkFailed;
    if (pid == 0) {
        panic_signature = signature;
        if (work(context)) |_| linux.exit_group(0) else |failure| {
            signature.set("error: ", @errorName(failure));
            linux.exit_group(1);
        }
    }
    return @intCast(pid);
}

pub fn finish(signature: *Signature, pid: linux.pid_t) !bool {
    var status: i32 = 0;
    while (true) {
        const result = linux.waitpid(pid, &status, 0);
        switch (linux.errno(result)) {
            .SUCCESS => break,
            .INTR => continue,
            else => return error.WaitFailed,
        }
    }
    if (status == 0) return true;
    if (signature.size == 0) signature.set("crash: ", "killed by a signal");
    return false;
}

test "isolation: an error and a success" {
    const signature = try create_shared(Signature);
    defer release_shared(signature);
    const work = struct {
        fn run(fail: bool) !void {
            if (fail) return error.Broken;
        }
    };
    try std.testing.expect(try succeeds(signature, false, work.run));
    try std.testing.expect(!try succeeds(signature, true, work.run));
    try std.testing.expectEqualStrings("error: Broken", signature.slice());
}
