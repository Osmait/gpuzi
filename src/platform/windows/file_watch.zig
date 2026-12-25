//! Hears that a file was written or put in its place, and says it as a line in a channel of the
//! app. It waits in a thread of its own, so the app sleeps as always.
//!
//! Windows tells of a folder when something in it changes, so the thread looks at the file then. It
//! has to rest for a moment first, because whoever writes may not have finished.

const std = @import("std");
const win32 = @import("win32.zig");
const memory = @import("memory.zig");
const ChannelEnd = @import("../channel_end.zig").ChannelEnd;

extern "kernel32" fn FindFirstChangeNotificationW(
    win32.Text,
    i32,
    u32,
) callconv(.winapi) win32.Handle;
extern "kernel32" fn FindNextChangeNotification(win32.Handle) callconv(.winapi) i32;
extern "kernel32" fn FindCloseChangeNotification(win32.Handle) callconv(.winapi) i32;
extern "kernel32" fn WaitForMultipleObjects(
    u32,
    [*]const win32.Handle,
    i32,
    u32,
) callconv(.winapi) u32;
extern "kernel32" fn SetEvent(win32.Handle) callconv(.winapi) i32;

const path_max = 1_024;
/// How long a file does not change once it is whole.
const rest_ms = 40;
/// Names, sizes and times of writing.
const wanted_news = 0x01 | 0x08 | 0x10;

pub const FileWatch = struct {
    thread: std.Thread,
    /// Ends the thread.
    bell: win32.Handle,

    pub const Error = error{FileNotWatched};

    const Job = struct {
        path: [path_max]u8 = undefined,
        size: u32,
        folder: win32.Handle,
        bell: win32.Handle,
        end: ChannelEnd,
        told: ?i128,

        fn changed(job: *const Job) ?i128 {
            return memory.changed_ns(job.path[0..job.size]);
        }
    };

    /// `end` is the one that `Channels.open_pair` gave, and it is closed here. `path` is copied.
    pub fn start(path: []const u8, end: ChannelEnd) Error!FileWatch {
        errdefer end.close();
        if (path.len > path_max) return error.FileNotWatched;
        const folder_path = std.fs.path.dirname(path) orelse ".";
        var room: [path_max]u16 = undefined;
        const found = FindFirstChangeNotificationW(win32.wide(folder_path, &room), 0, wanted_news);
        if (!win32.is_file(found)) return error.FileNotWatched;
        errdefer _ = FindCloseChangeNotification(found);
        const bell = win32.CreateEventW(null, 1, 0, null) orelse return error.FileNotWatched;
        errdefer _ = win32.CloseHandle(bell);
        var job: Job = .{
            .size = @intCast(path.len),
            .folder = found,
            .bell = bell,
            .end = end,
            .told = null,
        };
        @memcpy(job.path[0..path.len], path);
        job.told = job.changed();
        const thread = std.Thread.spawn(.{}, wait, .{job}) catch return error.FileNotWatched;
        return .{ .thread = thread, .bell = bell };
    }

    /// After closing the channel.
    pub fn deinit(watch: *FileWatch) void {
        _ = SetEvent(watch.bell);
        watch.thread.join();
        _ = win32.CloseHandle(watch.bell);
        watch.* = undefined;
    }

    fn wait(given: Job) void {
        var job = given;
        defer job.end.close();
        defer _ = FindCloseChangeNotification(job.folder);
        const both = [_]win32.Handle{ job.bell, job.folder };
        const forever = std.math.maxInt(u32);
        while (WaitForMultipleObjects(both.len, &both, 0, forever) == 1) {
            _ = FindNextChangeNotification(job.folder);
            var seen = job.changed();
            while (true) {
                if (WaitForMultipleObjects(1, &both, 0, rest_ms) == 0) return;
                const now = job.changed();
                if (now == seen) break;
                seen = now;
            }
            // Between the one that goes and the one that takes its place there is none.
            if (seen == null or seen == job.told) continue;
            job.told = seen;
            if (!job.end.send("changed\n")) return;
        }
    }
};

test "file watch: Windows says once that a file was written, and of others nothing" {
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    const io = std.testing.io;
    try folder.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "one" });
    var room: [path_max]u8 = undefined;
    const size = try folder.dir.realPathFile(io, "a.txt", &room);
    const ends = ChannelEnd.pair() orelse return error.NoPair;
    var watch: FileWatch = try .start(room[0..size], ends[1]);
    // The clock of the files may be slow.
    win32.Sleep(50);
    try folder.dir.writeFile(io, .{ .sub_path = "b.txt", .data = "other" });
    try folder.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "two" });
    var said: [64]u8 = undefined;
    try std.testing.expectEqualStrings("changed\n", ends[0].receive(&said).?);
    ends[0].close();
    watch.deinit();
    const nowhere = ChannelEnd.pair() orelse return error.NoPair;
    defer nowhere[0].close();
    const wrong = FileWatch.start("C:\\nowhere\\at\\all", nowhere[1]);
    try std.testing.expectError(error.FileNotWatched, wrong);
}
