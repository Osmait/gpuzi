//! Hears that a file was written or put in its place, and says it as a line in a channel of the
//! app. It waits in a thread of its own, so the app sleeps as always.
//!
//! The system tells of a folder when a name in it changes, and of a file when it is written, but
//! not that whoever writes has finished. So the file has to rest for a moment first.

const std = @import("std");
const ChannelEnd = @import("../channel_end.zig").ChannelEnd;

pub const FileWatch = struct {
    thread: std.Thread,
    queue: std.c.fd_t,

    pub const Error = error{FileNotWatched};

    /// `end` is the one that `Channels.open_pair` gave, and it is closed here. When the channel
    /// closes, the thread ends. `path` is copied.
    pub fn start(path: []const u8, end: ChannelEnd) Error!FileWatch {
        return start_with(path, end, .{});
    }

    const Pace = struct {
        /// How long a file does not change once it is whole.
        rest_ms: u31 = 40,
        /// Called once the folder is open and before asking to hear of it, for a test.
        opened: ?*const fn () void = null,
    };

    fn start_with(path: []const u8, end: ChannelEnd, pace: Pace) Error!FileWatch {
        errdefer end.close();
        const queue = std.c.kqueue();
        if (queue < 0) return error.FileNotWatched;
        errdefer _ = std.c.close(queue);
        var wanted = Wanted.of(path) orelse return error.FileNotWatched;
        const folder = open(wanted.folder()) orelse return error.FileNotWatched;
        _ = std.c.close(folder);
        // Whoever closes the channel ends the wait.
        const of_end = change(end.socket, std.c.EVFILT.READ, 0);
        if (std.c.kevent(queue, &.{of_end}, 1, &.{}, 0, null) < 0) return error.FileNotWatched;
        wanted.told = Look.at(wanted.file());
        const thread = std.Thread.spawn(.{}, wait, .{ queue, end, wanted, pace }) catch
            return error.FileNotWatched;
        return .{ .thread = thread, .queue = queue };
    }

    /// After closing the channel.
    pub fn deinit(watch: *FileWatch) void {
        watch.thread.join();
        _ = std.c.close(watch.queue);
        watch.* = undefined;
    }

    const Wanted = struct {
        /// The path, a zero, the folder and another zero.
        bytes: [2 * std.fs.max_path_bytes]u8 = undefined,
        file_size: u32,
        folder_size: u32,
        /// As it was when the app heard of it last, or when this started.
        told: ?Look = null,

        fn of(path: []const u8) ?Wanted {
            const said = std.fs.path.dirname(path) orelse ".";
            if (path.len >= std.fs.max_path_bytes) return null;
            var wanted: Wanted = .{
                .file_size = @intCast(path.len),
                .folder_size = @intCast(said.len),
            };
            @memcpy(wanted.bytes[0..path.len], path);
            wanted.bytes[path.len] = 0;
            @memcpy(wanted.bytes[path.len + 1 ..][0..said.len], said);
            wanted.bytes[path.len + 1 + said.len] = 0;
            return wanted;
        }

        fn file(wanted: *const Wanted) [:0]const u8 {
            return wanted.bytes[0..wanted.file_size :0];
        }

        fn folder(wanted: *const Wanted) [:0]const u8 {
            return wanted.bytes[wanted.file_size + 1 ..][0..wanted.folder_size :0];
        }
    };

    /// What tells one writing of a file from the next.
    const Look = struct {
        inode: u64,
        size: i64,
        seconds: i64,
        nanoseconds: i64,

        /// Null when nothing is there.
        fn at(path: [:0]const u8) ?Look {
            var found: std.c.Stat = undefined;
            if (std.c.fstatat(std.c.AT.FDCWD, path, &found, 0) != 0) return null;
            const time = found.mtime();
            return .{
                .inode = found.ino,
                .size = found.size,
                .seconds = time.sec,
                .nanoseconds = time.nsec,
            };
        }
    };

    /// While the folder is not there, how often to look for it.
    const missing_ms = 250;

    fn wait(queue: std.c.fd_t, end: ChannelEnd, asked: Wanted, pace: Pace) void {
        defer end.close();
        var wanted = asked;
        while (true) {
            // Again each time: another folder, or another file, may have the name now.
            const folder = open(wanted.folder());
            defer if (folder) |some| {
                _ = std.c.close(some);
            };
            const file = open(wanted.file());
            defer if (file) |some| {
                _ = std.c.close(some);
            };
            if (pace.opened) |tell| tell();
            for ([_]?std.c.fd_t{ folder, file }) |each| {
                const events = std.c.NOTE.WRITE | std.c.NOTE.EXTEND | std.c.NOTE.DELETE |
                    std.c.NOTE.RENAME;
                const added = change(each orelse continue, std.c.EVFILT.VNODE, events);
                _ = std.c.kevent(queue, &.{added}, 1, &.{}, 0, null);
            }
            // It went away before anybody asked to hear of it, and that is never told.
            if (folder) |some| if (!is_at(some, wanted.folder())) continue;
            // After asking to hear of them, so nothing is lost in between.
            const now = Look.at(wanted.file());
            const is_news = now != null and !std.meta.eql(now, wanted.told);
            if (is_news) {
                if (!pause(end, pace.rest_ms)) return;
                // It is still being written.
                if (!std.meta.eql(now, Look.at(wanted.file()))) continue;
                wanted.told = now;
                if (!end.send("changed\n")) return;
                continue;
            }
            const limit: std.c.timespec = .{ .sec = 0, .nsec = missing_ms * std.time.ns_per_ms };
            var heard: [1]std.c.Kevent = undefined;
            const count = std.c.kevent(queue, &.{}, 0, &heard, 1, if (folder == null)
                &limit
            else
                null);
            // Nobody listens any more.
            if (count > 0 and heard[0].filter == std.c.EVFILT.READ) return;
        }
    }

    /// False when nobody listens any more.
    fn pause(end: ChannelEnd, limit_ms: u31) bool {
        var list = [_]std.c.pollfd{
            .{ .fd = end.socket, .events = std.c.POLL.IN, .revents = 0 },
        };
        return std.c.poll(&list, list.len, limit_ms) <= 0;
    }

    /// Only to hear of it, so its disk can still be taken out.
    fn open(path: [:0]const u8) ?std.c.fd_t {
        const file = std.c.open(path, .{ .EVTONLY = true, .CLOEXEC = true });
        return if (file < 0) null else file;
    }

    /// Whether what is open is still what has this name.
    fn is_at(file: std.c.fd_t, path: [:0]const u8) bool {
        var opened: std.c.Stat = undefined;
        var named: std.c.Stat = undefined;
        if (std.c.fstat(file, &opened) != 0) return false;
        if (std.c.fstatat(std.c.AT.FDCWD, path, &named, 0) != 0) return false;
        return opened.ino == named.ino and opened.dev == named.dev;
    }

    /// Closing the file also ends it.
    fn change(file: std.c.fd_t, filter: i16, events: u32) std.c.Kevent {
        return .{
            .ident = @intCast(file),
            .filter = filter,
            .flags = std.c.EV.ADD | std.c.EV.CLEAR,
            .fflags = events,
            .data = 0,
            .udata = 0,
        };
    }
};

const Case = struct {
    folder: std.testing.TmpDir,
    room: [std.fs.max_path_bytes]u8 = undefined,
    ends: [2]ChannelEnd,
    watch: FileWatch,

    fn init(case: *Case, comptime name: []const u8, pace: FileWatch.Pace) !void {
        const io = std.testing.io;
        case.folder = std.testing.tmpDir(.{});
        errdefer case.folder.cleanup();
        if (std.fs.path.dirname(name)) |inside| try case.folder.dir.createDirPath(io, inside);
        const size = try case.folder.dir.realPath(io, &case.room);
        const path = try std.fmt.bufPrint(case.room[size..], "/{s}", .{name});
        case.ends = ChannelEnd.pair() orelse return error.NoPair;
        case.watch = try .start_with(case.room[0 .. size + path.len], case.ends[1], pace);
    }

    fn deinit(case: *Case) void {
        case.ends[0].close();
        case.watch.deinit();
        case.folder.cleanup();
    }

    fn write(case: *Case, comptime name: []const u8, data: []const u8) !void {
        try case.folder.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = data });
    }

    /// Whether it says something in a while.
    fn hears(case: *Case, limit_ms: u31) bool {
        var list = [_]std.c.pollfd{
            .{ .fd = case.ends[0].socket, .events = std.c.POLL.IN, .revents = 0 },
        };
        if (std.c.poll(&list, list.len, limit_ms) <= 0) return false;
        var line: [64]u8 = undefined;
        const heard = case.ends[0].receive(&line) orelse return false;
        return std.mem.startsWith(u8, heard, "changed\n");
    }
};

const long_ms = 5_000;
const short_ms = 200;
const expect = std.testing.expect;

test "file watch: a file that is put in its place is heard, and another one is not" {
    var case: Case = undefined;
    try case.init("wanted.dylib", .{ .rest_ms = 10 });
    defer case.deinit();
    try case.write("other.dylib", "a");
    try case.write("half", "b");
    try expect(!case.hears(short_ms));
    // As a compiler does it: whole, and then with its name.
    const dir = case.folder.dir;
    try dir.rename("half", dir, "wanted.dylib", std.testing.io);
    try expect(case.hears(long_ms));
    try expect(!case.hears(short_ms));
}

test "file watch: what is written little by little is heard once it is whole" {
    var case: Case = undefined;
    // Much longer than a slow computer takes between two parts.
    try case.init("wanted.dylib", .{ .rest_ms = 500 });
    defer case.deinit();
    const io = std.testing.io;
    var file = try case.folder.dir.createFile(io, "wanted.dylib", .{});
    for (0..60) |_| {
        try file.writeStreamingAll(io, "part");
        try expect(!case.hears(10));
    }
    file.close(io);
    try expect(case.hears(long_ms));
    // And again over the same file.
    try case.write("wanted.dylib", "other");
    try expect(case.hears(long_ms));
    try expect(!case.hears(short_ms));
}

test "file watch: a folder that was deleted, or got another name, is heard when it is there again" {
    var case: Case = undefined;
    try case.init("out/wanted.dylib", .{ .rest_ms = 10 });
    defer case.deinit();
    const io = std.testing.io;
    const dir = case.folder.dir;
    for (0..2) |round| {
        if (round == 0) {
            try dir.deleteTree(io, "out");
        } else {
            try dir.rename("out", dir, "old", io);
        }
        try dir.createDirPath(io, "out");
        try case.write("out/wanted.dylib", "a");
        try expect(case.hears(long_ms));
        try case.write("out/wanted.dylib", "b");
        try expect(case.hears(long_ms));
    }
}

/// Another folder takes the place of the one that was just opened, once.
const Gap = struct {
    var folder: ?*std.testing.TmpDir = null;
    var is_over: std.atomic.Value(bool) = .init(false);

    fn replace() void {
        const own = folder orelse return;
        if (is_over.load(.acquire)) return;
        const io = std.testing.io;
        own.dir.deleteTree(io, "out") catch @panic("the folder stays");
        own.dir.createDirPath(io, "out") catch @panic("no folder");
        is_over.store(true, .release);
    }
};

test "file watch: a folder that is deleted as it is looked at is looked for again" {
    var case: Case = undefined;
    Gap.is_over.store(false, .release);
    // The first time that it looks is while the case is made.
    Gap.folder = &case.folder;
    defer Gap.folder = null;
    try case.init("out/wanted.dylib", .{ .rest_ms = 10, .opened = &Gap.replace });
    defer case.deinit();
    // It says nothing of an empty folder, and by then it waits.
    try expect(!case.hears(short_ms));
    try expect(Gap.is_over.load(.acquire));
    try case.write("out/wanted.dylib", "a");
    try expect(case.hears(long_ms));
}

test "file watch: without its folder nobody watches, and the channel closes" {
    const ends = ChannelEnd.pair() orelse return error.NoPair;
    defer ends[1].close();
    const path = "/nothing/is/here/code.dylib";
    try std.testing.expectError(error.FileNotWatched, FileWatch.start(path, ends[0]));
    var room: [8]u8 = undefined;
    try std.testing.expectEqual(null, ends[1].receive(&room));
}
