//! Hears that a file was written or put in its place, and says it as a line in a channel of the
//! app. It waits in a thread of its own, so the app sleeps as always.

const std = @import("std");
const stdx = @import("stdx");
const assert = stdx.assert;

pub const FileWatch = struct {
    thread: std.Thread,
    watched: std.c.fd_t,

    pub const Error = error{FileNotWatched};

    /// `end` is the one that `Channels.open_pair` gave, and it is closed here. When the channel
    /// closes, the thread ends. `path` is copied.
    pub fn start(path: []const u8, end: std.c.fd_t) Error!FileWatch {
        errdefer _ = std.c.close(end);
        const linux = std.os.linux;
        const created = linux.inotify_init1(linux.IN.CLOEXEC);
        if (linux.errno(created) != .SUCCESS) return error.FileNotWatched;
        const watched: std.c.fd_t = @intCast(created);
        errdefer _ = std.c.close(watched);
        var folder: [std.fs.max_path_bytes:0]u8 = undefined;
        const said = std.fs.path.dirname(path) orelse ".";
        const name = std.fs.path.basename(path);
        if (said.len >= folder.len or name.len > name_max) return error.FileNotWatched;
        @memcpy(folder[0..said.len], said);
        folder[said.len] = 0;
        // The folder and not the file, which is another one each time that a compiler writes it.
        const events = linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO;
        const added = linux.inotify_add_watch(watched, folder[0..said.len :0], events);
        if (linux.errno(added) != .SUCCESS) return error.FileNotWatched;
        var wanted: Name = .{ .size = @intCast(name.len) };
        @memcpy(wanted.bytes[0..name.len], name);
        const thread = std.Thread.spawn(.{}, wait, .{ watched, end, wanted }) catch
            return error.FileNotWatched;
        return .{ .thread = thread, .watched = watched };
    }

    /// After closing the channel.
    pub fn deinit(watch: *FileWatch) void {
        watch.thread.join();
        _ = std.c.close(watch.watched);
        watch.* = undefined;
    }

    const name_max = 255;
    const Name = struct { bytes: [name_max]u8 = undefined, size: u8 };

    fn wait(watched: std.c.fd_t, end: std.c.fd_t, wanted: Name) void {
        defer _ = std.c.close(end);
        while (true) {
            var list = [_]std.c.pollfd{
                .{ .fd = watched, .events = std.c.POLL.IN, .revents = 0 },
                .{ .fd = end, .events = 0, .revents = 0 },
            };
            if (std.c.poll(&list, list.len, -1) < 0) continue;
            // Nobody listens any more.
            if (list[1].revents != 0) return;
            if (list[0].revents == 0) continue;
            var room: [4_096]u8 align(8) = undefined;
            const size = std.c.read(watched, &room, room.len);
            if (size <= 0) return;
            if (!has_name(room[0..@intCast(size)], wanted.bytes[0..wanted.size])) continue;
            const line = "changed\n";
            const flags = std.c.MSG.NOSIGNAL;
            if (std.c.send(end, line, line.len, flags) != line.len) return;
        }
    }

    fn has_name(events: []const u8, wanted: []const u8) bool {
        const Event = std.os.linux.inotify_event;
        var at: usize = 0;
        while (at + @sizeOf(Event) <= events.len) {
            const event = std.mem.bytesToValue(Event, events[at..][0..@sizeOf(Event)]);
            const start_of_name = at + @sizeOf(Event);
            const bytes = events[start_of_name..][0..event.len];
            const name = std.mem.sliceTo(bytes, 0);
            if (std.mem.eql(u8, name, wanted)) return true;
            at = start_of_name + event.len;
        }
        return false;
    }
};

test "file watch: a file that is put in its place is heard, and another one is not" {
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    const io = std.testing.io;
    var room: [std.fs.max_path_bytes]u8 = undefined;
    const size = try folder.dir.realPath(io, &room);
    const path = try std.fmt.bufPrint(room[size..], "/wanted.so", .{});
    var ends: [2]std.c.fd_t = undefined;
    const kind = std.c.SOCK.STREAM | std.c.SOCK.CLOEXEC;
    const made = std.c.socketpair(std.c.AF.UNIX, kind, 0, &ends);
    try std.testing.expectEqual(0, made);
    var watch: FileWatch = try .start(room[0 .. size + path.len], ends[1]);
    try folder.dir.writeFile(io, .{ .sub_path = "other.so", .data = "a" });
    try folder.dir.writeFile(io, .{ .sub_path = "half", .data = "b" });
    // As a compiler does it: whole, and then with its name.
    try folder.dir.rename("half", folder.dir, "wanted.so", io);
    var line: [64]u8 = undefined;
    const got = std.c.recv(ends[0], &line, line.len, 0);
    try std.testing.expectEqualStrings("changed\n", line[0..@intCast(got)]);
    _ = std.c.close(ends[0]);
    watch.deinit();
}
