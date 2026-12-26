//! Between the windows and whoever reads them aloud, over AT-SPI (ADR 0054). It is asked once in
//! each turn of the loop, and while nobody reads it does nothing at all.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const Answers = @import("atspi/answers.zig").Answers;
const News = @import("atspi/news.zig").News;
const Opener = @import("loop.zig").Opener;
const Seen = @import("atspi/answers.zig").Seen;
const assert = stdx.assert;
/// A Mac has no bus for it: it asks objects of the windows.
const VoiceOver = if (builtin.os.tag.isDarwin())
    @import("voice_over.zig").VoiceOver
else
    struct {};
const windows_max = platform.windows_max;

/// A turn of the loop answers no more than these, so that who asks without end does not stop the
/// app. The rest wait for the next one.
pub const answers_per_turn_max = 64;

/// What the windows of the app may have. Each thing has an object on a Mac.
pub const Room = struct { windows: u32, nodes: u32 };

pub const ScreenReader = struct {
    news: News,
    /// How the desktop counts the app.
    id: i32 = 0,
    /// Something can be seen, or has the focus, that was not told.
    is_late: bool = true,
    over: VoiceOver,

    pub fn init(allocator: std.mem.Allocator, room: Room) error{OutOfMemory}!ScreenReader {
        var news: News = try .init(allocator);
        errdefer news.deinit(allocator);
        const over: VoiceOver = if (comptime builtin.os.tag.isDarwin())
            try .init(allocator, room)
        else
            .{};
        return .{ .news = news, .over = over };
    }

    pub fn deinit(reader: *ScreenReader, allocator: std.mem.Allocator) void {
        if (comptime builtin.os.tag.isDarwin()) reader.over.deinit(allocator);
        reader.news.deinit(allocator);
        reader.* = undefined;
    }

    pub const App = struct {
        /// For people.
        name: []const u8,
        /// The window with the focus.
        active: ?stdx.WindowIndex,
        context: *anyopaque,
        /// Null for a window that is not open.
        see: *const fn (*anyopaque, stdx.WindowIndex) ?Seen,
    };

    /// For an app on a desktop, before its first frame. `reader` stays where it is from here on.
    pub fn start(reader: *ScreenReader, app: App, opener: *const Opener) void {
        if (comptime !builtin.os.tag.isDarwin()) return;
        const set = opener.hear orelse return;
        reader.over.start(.{
            .context = app.context,
            .see = app.see,
            .desktop = opener.context,
            .ask = opener.ask.?,
        });
        set(opener.context, reader.over.hearing());
    }

    /// Before it closes. On a bus nobody holds anything of it.
    pub fn forget_window(reader: *ScreenReader, window: stdx.WindowIndex) void {
        if (comptime builtin.os.tag.isDarwin()) reader.over.forget_window(window);
    }

    /// Tells what changed, and answers what was asked. The windows are only read when there is
    /// something to say.
    pub fn speak(
        reader: *ScreenReader,
        voice: *platform.Voice,
        app: App,
        queue: *platform.EventQueue,
    ) void {
        if (comptime builtin.os.tag.isDarwin()) {
            if (reader.is_late) reader.over.tell(app.active);
            reader.is_late = false;
            return;
        }
        if (!voice.is_heard()) {
            reader.news.forget();
            reader.is_late = true;
            return;
        }
        if (!reader.is_late and !voice.has_calls) return;
        // Until it is done, the window is not what the next question is about.
        if (queue.has_asked()) return;
        var windows: [windows_max]?Seen = undefined;
        for (&windows, 0..) |*seen, window| seen.* = app.see(app.context, .of(window));
        const active = if (app.active) |window|
            if (windows[window.index()] != null) window else null
        else
            null;
        var answers: Answers = .{
            .bus = &voice.bus,
            .parent = voice.parent(),
            .name = app.name,
            .windows = &windows,
            .active = active,
            .id = &reader.id,
        };
        if (reader.is_late) reader.news.tell(&answers);
        reader.is_late = false;
        for (0..answers_per_turn_max) |_| {
            const message = voice.next() orelse return;
            answers.answer(&message);
            const asked = answers.asked orelse continue;
            queue.push(0, .{ .asked = asked });
            return;
        }
    }
};
