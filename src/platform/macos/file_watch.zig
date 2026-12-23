//! Hearing that a file was written is not done on a Mac yet. The app is told so, and goes on.

const std = @import("std");
const ChannelEnd = @import("../channel_end.zig").ChannelEnd;

pub const FileWatch = struct {
    pub const Error = error{FileNotWatched};

    pub fn start(_: []const u8, end: ChannelEnd) Error!FileWatch {
        end.close();
        return error.FileNotWatched;
    }

    pub fn deinit(watch: *FileWatch) void {
        watch.* = undefined;
    }
};

test "file watch: on a Mac nobody watches, and the channel closes" {
    const ends = ChannelEnd.pair() orelse return error.NoPair;
    defer ends[1].close();
    try std.testing.expectError(error.FileNotWatched, FileWatch.start("/tmp/code", ends[0]));
    var room: [8]u8 = undefined;
    try std.testing.expectEqual(null, ends[1].receive(&room));
}
