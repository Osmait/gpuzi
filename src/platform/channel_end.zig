//! The end of a channel that a thread of the app writes in. What it is inside depends on the
//! system, so an app only uses its functions.

const std = @import("std");
const stdx = @import("stdx");
const system = @import("system.zig");
const assert = stdx.assert;

pub const ChannelEnd = struct {
    /// What the system calls it. Not for apps.
    socket: std.c.fd_t,

    /// Two that are joined, for a test of what a thread says: what one sends, the other receives.
    pub fn pair() ?[2]ChannelEnd {
        var ends: [2]std.c.fd_t = undefined;
        if (!system.open_socket_pair(&ends, .wait)) return null;
        return .{ .{ .socket = ends[0] }, .{ .socket = ends[1] } };
    }

    /// Sends all of it, and waits while the app is behind. False when nobody listens any more.
    pub fn send(end: ChannelEnd, bytes: []const u8) bool {
        var rest = bytes;
        while (rest.len > 0) {
            const size = std.c.send(end.socket, rest.ptr, rest.len, std.c.MSG.NOSIGNAL);
            if (size < 0) {
                if (!system.can_try_again(std.c.errno(size), end.socket, .write)) return false;
                continue;
            }
            rest = rest[@intCast(size)..];
        }
        return true;
    }

    /// The same without waiting: when the app is behind, it is dropped. For who says often that
    /// something is new. What is longer than a line may be cut.
    pub fn send_or_drop(end: ChannelEnd, bytes: []const u8) void {
        const flags = std.c.MSG.NOSIGNAL | std.c.MSG.DONTWAIT;
        _ = std.c.send(end.socket, bytes.ptr, bytes.len, flags);
    }

    /// Waits for what the app says with `Channels.send`. Null when the channel closed.
    pub fn receive(end: ChannelEnd, room: []u8) ?[]u8 {
        assert(room.len > 0);
        while (true) {
            const size = std.c.recv(end.socket, room.ptr, room.len, 0);
            if (size > 0) return room[0..@intCast(size)];
            if (size == 0) return null;
            if (!system.can_try_again(std.c.errno(size), end.socket, .read)) return null;
        }
    }

    /// Once, by whoever got it. The app then hears that the channel closed.
    pub fn close(end: ChannelEnd) void {
        _ = std.c.close(end.socket);
    }
};

test "channel end: what one sends the other receives, until it closes" {
    const ends = ChannelEnd.pair() orelse return error.NoPair;
    var room: [16]u8 = undefined;
    try std.testing.expect(ends[0].send("first\n"));
    try std.testing.expectEqualStrings("first\n", ends[1].receive(&room).?);
    ends[0].send_or_drop("second\n");
    ends[0].close();
    try std.testing.expectEqualStrings("second\n", ends[1].receive(&room).?);
    try std.testing.expectEqual(null, ends[1].receive(&room));
    try std.testing.expect(!ends[1].send("nobody\n"));
    ends[1].close();
}

test "channel end: a full one drops what does not wait" {
    const ends = ChannelEnd.pair() orelse return error.NoPair;
    defer for (ends) |end| end.close();
    const line: [1_024]u8 = @splat('x');
    // Far more than any socket holds. Without a reader, waiting would never end.
    for (0..4_096) |_| ends[0].send_or_drop(&line);
    var room: [1_024]u8 = undefined;
    try std.testing.expectEqual(room.len, ends[1].receive(&room).?.len);
}
