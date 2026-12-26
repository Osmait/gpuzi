//! Hears that a file was written or put in its place, and says it as a line in a channel of the
//! app. It waits in a thread of its own, so the app sleeps as always.

const std = @import("std");
const ChannelEnd = @import("channel_end.zig").ChannelEnd;
const stdx = @import("stdx");
const assert = stdx.assert;

pub const FileWatch = struct {
    thread: std.Thread,
    watched: std.c.fd_t,

    pub const Error = error{FileNotWatched};

    /// `end` is the one that `Channels.open_pair` gave, and it is closed here. When the channel
    /// closes, the thread ends. `path` is copied.
    pub fn start(path: []const u8, end: ChannelEnd) Error!FileWatch {
        errdefer end.close();
        const linux = std.os.linux;
        const created = linux.inotify_init1(linux.IN.CLOEXEC);
        if (linux.errno(created) != .SUCCESS) return error.FileNotWatched;
        const watched: std.c.fd_t = @intCast(created);
        errdefer _ = std.c.close(watched);
        const wanted = Wanted.of(path) orelse return error.FileNotWatched;
        if (!wanted.add_to(watched)) return error.FileNotWatched;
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

    const Wanted = struct {
        /// The folder, a zero and the name, which ends in another zero.
        bytes: [std.fs.max_path_bytes]u8 = undefined,
        folder_size: u32,
        size: u32,

        fn of(path: []const u8) ?Wanted {
            const said = std.fs.path.dirname(path) orelse ".";
            const file = std.fs.path.basename(path);
            var wanted: Wanted = .{
                .folder_size = @intCast(said.len),
                .size = @intCast(said.len + 1 + file.len),
            };
            if (wanted.size >= wanted.bytes.len) return null;
            @memcpy(wanted.bytes[0..said.len], said);
            wanted.bytes[said.len] = 0;
            @memcpy(wanted.bytes[said.len + 1 ..][0..file.len], file);
            wanted.bytes[wanted.size] = 0;
            return wanted;
        }

        fn folder(wanted: *const Wanted) [:0]const u8 {
            return wanted.bytes[0..wanted.folder_size :0];
        }

        fn name(wanted: *const Wanted) []const u8 {
            return wanted.bytes[wanted.folder_size + 1 .. wanted.size];
        }

        /// The folder and not the file, which is another one each time that a compiler writes it.
        fn add_to(wanted: *const Wanted, watched: std.c.fd_t) bool {
            const linux = std.os.linux;
            const events = linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.MOVE_SELF;
            return linux.errno(linux.inotify_add_watch(watched, wanted.folder(), events)) ==
                .SUCCESS;
        }
    };

    const News = struct {
        has_changed: bool = false,
        /// The folder was deleted, or it has another name. Another one may take its place.
        is_gone: bool = false,
        /// What names the folder that has another name.
        moved: ?i32 = null,
    };

    /// While the folder is not there, how often to look for it.
    const missing_ms = 250;

    fn wait(watched: std.c.fd_t, end: ChannelEnd, wanted: Wanted) void {
        defer end.close();
        var is_missing = false;
        while (true) {
            if (is_missing and wanted.add_to(watched)) {
                is_missing = false;
                // The file may have come before this looked at the folder.
                if (!end.send("changed\n")) return;
            }
            var list = [_]std.c.pollfd{
                .{ .fd = watched, .events = std.c.POLL.IN, .revents = 0 },
                .{ .fd = end.socket, .events = 0, .revents = 0 },
            };
            if (std.c.poll(&list, list.len, if (is_missing) missing_ms else -1) < 0) continue;
            // Nobody listens any more.
            if (list[1].revents != 0) return;
            if (list[0].revents == 0) continue;
            var room: [4_096]u8 align(8) = undefined;
            const size = std.c.read(watched, &room, room.len);
            if (size < 0 and std.c.errno(size) == .INTR) continue;
            if (size <= 0) return;
            const news = read_news(room[0..@intCast(size)], wanted.name());
            if (news.moved) |which| _ = std.os.linux.inotify_rm_watch(watched, which);
            if (news.is_gone) is_missing = true;
            if (news.has_changed and !end.send("changed\n")) return;
        }
    }

    fn read_news(events: []const u8, wanted: []const u8) News {
        const Event = std.os.linux.inotify_event;
        const IN = std.os.linux.IN;
        var news: News = .{};
        var at: usize = 0;
        while (at + @sizeOf(Event) <= events.len) {
            const event = std.mem.bytesToValue(Event, events[at..][0..@sizeOf(Event)]);
            const start_of_name = at + @sizeOf(Event);
            const bytes = events[start_of_name..][0..event.len];
            const name = std.mem.sliceTo(bytes, 0);
            if (std.mem.eql(u8, name, wanted)) news.has_changed = true;
            // Some were lost, and this may be one of them.
            if (event.mask & IN.Q_OVERFLOW != 0) news.has_changed = true;
            if (event.mask & IN.MOVE_SELF != 0) news.moved = event.wd;
            if (event.mask & IN.IGNORED != 0) news.is_gone = true;
            at = start_of_name + event.len;
        }
        return news;
    }
};

test "file watch: a file that is put in its place is heard, and another one is not" {
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    const io = std.testing.io;
    var room: [std.fs.max_path_bytes]u8 = undefined;
    const size = try folder.dir.realPath(io, &room);
    const path = try std.fmt.bufPrint(room[size..], "/wanted.so", .{});
    const ends = ChannelEnd.pair() orelse return error.NoPair;
    var watch: FileWatch = try .start(room[0 .. size + path.len], ends[1]);
    try folder.dir.writeFile(io, .{ .sub_path = "other.so", .data = "a" });
    try folder.dir.writeFile(io, .{ .sub_path = "half", .data = "b" });
    // As a compiler does it: whole, and then with its name.
    try folder.dir.rename("half", folder.dir, "wanted.so", io);
    var line: [64]u8 = undefined;
    try std.testing.expectEqualStrings("changed\n", ends[0].receive(&line).?);
    ends[0].close();
    watch.deinit();
}

test "file watch: a folder that was deleted, or got another name, is heard when it is there again" {
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    const io = std.testing.io;
    var room: [std.fs.max_path_bytes]u8 = undefined;
    const size = try folder.dir.realPath(io, &room);
    const path = try std.fmt.bufPrint(room[size..], "/out/wanted.so", .{});
    try folder.dir.createDirPath(io, "out");
    const ends = ChannelEnd.pair() orelse return error.NoPair;
    var watch: FileWatch = try .start(room[0 .. size + path.len], ends[1]);
    const expected = "changed\n";
    var line: [64]u8 = undefined;
    for (0..2) |round| {
        if (round == 0) {
            try folder.dir.deleteTree(io, "out");
        } else {
            try folder.dir.rename("out", folder.dir, "old", io);
        }
        try folder.dir.createDirPath(io, "out");
        try folder.dir.writeFile(io, .{ .sub_path = "out/wanted.so", .data = "a" });
        var heard = ends[0].receive(&line).?;
        // Once for the folder. It may hear of the file too, together or later.
        try std.testing.expect(std.mem.startsWith(u8, heard, expected));
        try folder.dir.writeFile(io, .{ .sub_path = "out/wanted.so", .data = "b" });
        heard = ends[0].receive(&line).?;
        try std.testing.expect(std.mem.startsWith(u8, heard, expected));
    }
    ends[0].close();
    watch.deinit();
}
