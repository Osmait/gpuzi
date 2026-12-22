//! One text or picture on its way between two programs, through a pipe. Neither side is trusted:
//! the other one may be slow, dead, or send for ever. Nothing here waits, and all of it has an
//! end.
//!
//! It knows nothing about Wayland, so the tests can be the other program.

const std = @import("std");
const stdx = @import("stdx");
const Kind = @import("clipboard.zig").Kind;
const Result = @import("clipboard.zig").ClipboardAnswer.Result;
const assert = stdx.assert;

/// How long the other program has for a whole text. One that answers needs a few milliseconds.
pub const duration_ns_max = 10 * std.time.ns_per_s;
/// What is read in one turn, so that a long text does not hold back a frame.
const piece_size_max = 64 << 10;

/// The state of the descriptor after one attempt.
const Attempt = union(enum) { bytes: u32, again, broken };

/// A text that arrives.
pub const Reading = struct {
    descriptor: std.c.fd_t,
    kind: Kind = .text,
    /// One more byte than it may have.
    room: []u8,
    size: u32 = 0,
    due_ns: u64,

    /// Takes the descriptor. Null when it cannot be used, and then it is closed.
    pub fn start(descriptor: std.c.fd_t, room: []u8, now_ns: u64) ?Reading {
        assert(room.len > 0);
        if (!never_block(descriptor)) return null;
        return .{ .descriptor = descriptor, .room = room, .due_ns = now_ns +| duration_ns_max };
    }

    pub fn close(reading: *Reading) void {
        _ = std.c.close(reading.descriptor);
        reading.* = undefined;
    }

    /// Takes what is there. Null while there is more to come.
    pub fn advance(reading: *Reading, is_ready: bool, now_ns: u64) ?Result {
        if (is_ready) switch (reading.take_piece()) {
            .bytes => |count| {
                if (count == 0) return reading.finish();
                reading.size += count;
                if (reading.size == reading.room.len) return .too_long;
            },
            .again => {},
            .broken => return .failed,
        };
        // Also for one that always has something more to say, a letter at a time.
        return if (now_ns >= reading.due_ns) .too_slow else null;
    }

    fn take_piece(reading: *Reading) Attempt {
        const rest = reading.room[reading.size..];
        assert(rest.len > 0);
        const size = std.c.read(reading.descriptor, rest.ptr, @min(rest.len, piece_size_max));
        return attempt_of(size);
    }

    fn finish(reading: *const Reading) Result {
        const text = reading.room[0..reading.size];
        if (text.len == 0) return .nothing;
        // Whoever draws it finds out whether it is one.
        if (reading.kind == .picture) return .{ .picture = text };
        return if (std.unicode.utf8ValidateSlice(text)) .{ .text = text } else .not_text;
    }
};

/// A text that leaves.
pub const Sending = struct {
    descriptor: std.c.fd_t,
    /// What is still to be sent.
    rest: []const u8,
    due_ns: u64,

    /// Takes the descriptor. Null when it cannot be used, and then it is closed.
    pub fn start(descriptor: std.c.fd_t, text: []const u8, now_ns: u64) ?Sending {
        if (!never_block(descriptor)) return null;
        // With room for all of it, the text leaves at once, whatever the other program does. If
        // the system refuses, or it is not a pipe, it leaves in pieces.
        const size: c_int = @intCast(text.len);
        _ = std.c.fcntl(descriptor, std.c.F.SETPIPE_SZ, size);
        return .{ .descriptor = descriptor, .rest = text, .due_ns = now_ns +| duration_ns_max };
    }

    pub fn close(sending: *Sending) void {
        _ = std.c.close(sending.descriptor);
        sending.* = undefined;
    }

    /// Sends what fits. True when there is nothing more to do.
    pub fn advance(sending: *Sending, is_ready: bool, now_ns: u64) bool {
        if (is_ready) switch (write_quietly(sending.descriptor, sending.rest)) {
            .bytes => |count| sending.rest = sending.rest[count..],
            .again => {},
            // The other program does not want it any more, and that is its business.
            .broken => return true,
        };
        return sending.rest.len == 0 or now_ns >= sending.due_ns;
    }
};

/// Only this end of the pipe. The other program may be a simple one, which expects to wait on its
/// own end and would lose the rest of the text.
fn never_block(descriptor: std.c.fd_t) bool {
    assert(descriptor >= 0);
    const flags = std.c.fcntl(descriptor, std.c.F.GETFL);
    const nonblocking: u32 = @bitCast(std.c.O{ .NONBLOCK = true });
    const changed = @as(u32, @bitCast(flags)) | nonblocking;
    if (flags >= 0 and std.c.fcntl(descriptor, std.c.F.SETFL, changed) >= 0) return true;
    _ = std.c.close(descriptor);
    return false;
}

extern "c" fn sigtimedwait(
    set: *const std.c.sigset_t,
    information: ?*anyopaque,
    timeout: *const std.c.timespec,
) c_int;

/// Writing to a program that is gone sends a signal that kills the process. What the process does
/// with its signals is not ours to change, so this thread does not hear that one for a moment.
fn write_quietly(descriptor: std.c.fd_t, bytes: []const u8) Attempt {
    var signals = std.posix.sigemptyset();
    std.posix.sigaddset(&signals, .PIPE);
    var before: std.c.sigset_t = undefined;
    const is_blocked = std.c.pthread_sigmask(std.c.SIG.BLOCK, &signals, &before);
    assert(is_blocked == 0);
    const attempt = attempt_of(std.c.write(descriptor, bytes.ptr, bytes.len));
    // The app may already hold it back by itself, and then it expects to find it.
    if (attempt == .broken and !std.posix.sigismember(&before, .PIPE)) {
        _ = sigtimedwait(&signals, null, &.{ .sec = 0, .nsec = 0 });
    }
    const is_restored = std.c.pthread_sigmask(std.c.SIG.SETMASK, &before, &signals);
    assert(is_restored == 0);
    return attempt;
}

fn attempt_of(result: isize) Attempt {
    if (result >= 0) return .{ .bytes = @intCast(result) };
    return switch (std.c.errno(result)) {
        .AGAIN, .INTR => .again,
        else => .broken,
    };
}

const Pipe = struct {
    reader: std.c.fd_t,
    writer: std.c.fd_t,

    fn open() !Pipe {
        var ends: [2]std.c.fd_t = undefined;
        const result = std.c.pipe2(&ends, .{ .CLOEXEC = true });
        if (result != 0) return error.NoPipe;
        return .{ .reader = ends[0], .writer = ends[1] };
    }
};

fn say(descriptor: std.c.fd_t, text: []const u8) !void {
    const size = std.c.write(descriptor, text.ptr, text.len);
    try std.testing.expectEqual(@as(isize, @intCast(text.len)), size);
}

test "text transfer: empty, exactly full and one too many" {
    const Case = struct { text: []const u8, result: std.meta.Tag(Result) };
    for ([_]Case{
        .{ .text = "", .result = .nothing },
        .{ .text = "four", .result = .text },
        .{ .text = "fives", .result = .too_long },
        .{ .text = "sixsix", .result = .too_long },
        .{ .text = "\xc3", .result = .not_text },
    }) |case| {
        const pipe = try Pipe.open();
        var room: [5]u8 = undefined;
        var reading = Reading.start(pipe.reader, &room, 0).?;
        defer reading.close();
        try std.testing.expectEqual(null, reading.advance(true, 0));
        if (case.text.len > 0) try say(pipe.writer, case.text);
        _ = std.c.close(pipe.writer);
        var result = reading.advance(true, 0);
        if (result == null) result = reading.advance(true, 0);
        try std.testing.expectEqual(case.result, std.meta.activeTag(result.?));
        if (result.? == .text) try std.testing.expectEqualStrings(case.text, result.?.text);
    }
}

test "text transfer: a program that never ends is not waited for" {
    const pipe = try Pipe.open();
    defer _ = std.c.close(pipe.writer);
    var room: [64]u8 = undefined;
    var reading = Reading.start(pipe.reader, &room, 5).?;
    defer reading.close();
    const end_ns = 5 + duration_ns_max;
    try std.testing.expectEqual(null, reading.advance(false, end_ns - 1));
    try std.testing.expect(reading.advance(false, end_ns).? == .too_slow);
    // Nor one that says something from time to time.
    try say(pipe.writer, "a");
    try std.testing.expectEqual(null, reading.advance(true, end_ns - 1));
    try say(pipe.writer, "a");
    try std.testing.expect(reading.advance(true, end_ns).? == .too_slow);
}

test "text transfer: one that sends for ever is refused when it does not fit" {
    const allocator = std.testing.allocator;
    const room = try allocator.alloc(u8, (1 << 20) + 1);
    defer allocator.free(room);
    const zeros = std.c.open("/dev/zero", .{});
    var reading = Reading.start(zeros, room, 0).?;
    defer reading.close();
    // In pieces, so each one is a turn of the app.
    for (0..16) |_| try std.testing.expectEqual(null, reading.advance(true, 0));
    try std.testing.expect(reading.advance(true, 0).? == .too_long);
}

test "text transfer: a long text leaves at once, and arrives whole" {
    const allocator = std.testing.allocator;
    const text = try allocator.alloc(u8, 1 << 20);
    defer allocator.free(text);
    for (text, 0..) |*byte, index| byte.* = 'a' + @as(u8, @intCast(index % 26));
    const pipe = try Pipe.open();
    var sending = Sending.start(pipe.writer, text, 0).?;
    try std.testing.expect(sending.advance(true, 0));
    sending.close();
    const room = try allocator.alloc(u8, (1 << 20) + 1);
    defer allocator.free(room);
    var reading = Reading.start(pipe.reader, room, 0).?;
    defer reading.close();
    const result = for (0..1_000) |_| {
        if (reading.advance(true, 0)) |result| break result;
    } else return error.NeverEnds;
    try std.testing.expect(std.mem.eql(u8, text, result.text));
}

test "text transfer: a reader that does not read is left, and one that is gone kills nobody" {
    const allocator = std.testing.allocator;
    const text = try allocator.alloc(u8, 1 << 20);
    defer allocator.free(text);
    @memset(text, 'a');
    // Not a pipe, so it cannot be made larger.
    var ends: [2]std.c.fd_t = undefined;
    const kind = std.c.SOCK.STREAM;
    try std.testing.expectEqual(0, std.c.socketpair(std.c.AF.UNIX, kind, 0, &ends));
    var sending = Sending.start(ends[1], text, 0).?;
    defer sending.close();
    try std.testing.expect(!sending.advance(true, 0));
    try std.testing.expect(sending.rest.len > 0);
    try std.testing.expect(!sending.advance(true, duration_ns_max - 1));
    try std.testing.expect(sending.advance(false, duration_ns_max));
    // Zig ignores the signal while a test runs. An app may not.
    var before: std.posix.Sigaction = undefined;
    const usual: std.posix.Sigaction = .{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(.PIPE, &usual, &before);
    defer std.posix.sigaction(.PIPE, &before, null);
    _ = std.c.close(ends[0]);
    try std.testing.expect(sending.advance(true, 0));
}

test "text transfer: what cannot be written to is left" {
    const pipe = try Pipe.open();
    defer _ = std.c.close(pipe.writer);
    var sending = Sending.start(pipe.reader, "text", 0).?;
    defer sending.close();
    try std.testing.expect(sending.advance(true, 0));
    try std.testing.expectEqual(null, Sending.start(std.math.maxInt(i32), "text", 0));
}
