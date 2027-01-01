//! What an app hears besides its window: the time of day and other programs.

const std = @import("std");
const Channels = @import("channels.zig").Channels;
const Desktop = system.Desktop;
const EventQueue = @import("event.zig").EventQueue;
const PollList = @import("poll_list.zig").PollList;
const stdx = @import("stdx");
const Wanted = @import("event.zig").Wanted;
const Voice = @import("voice.zig").Voice;
const WallClock = system.WallClock;
const system = @import("system.zig");
const now_ns = @import("clock.zig").now_ns;

pub const Sources = struct {
    /// Null when the app did not ask for it, and also with a script, which tells the time itself.
    clock: ?WallClock = null,
    tells_time: bool,
    channels: Channels,
    /// Null when the app asks the desktop for nothing.
    desktop: ?Desktop = null,
    /// Null for an app that no screen reader may read.
    voice: ?Voice = null,
    is_told_power: bool = false,

    pub const Options = struct {
        /// When the minute changes, and once at the start.
        time_of_day: bool = false,
        /// How many channels there are, up to 4, and the longest line of each one, 16 bytes or
        /// more.
        channels: []const u32 = &.{},
        /// To hear whether the person prefers light or dark, and for dialogs of files, links and
        /// notices. Null for an app without them, which then connects to nothing.
        desktop: ?DesktopOptions = null,
        /// For who does not see the windows (ADR 0054). It is connected when one is on the desktop.
        voice: ?VoiceOptions = .{},
        /// What only Linux has.
        linux: LinuxOptions = .{},
        /// For tests: nothing from outside is opened, and a script says what would have come.
        is_scripted: bool = false,
        /// How many the app may have. `Ui` says it.
        windows: u8 = 1,
    };

    pub const DesktopOptions = struct {
        /// Of the app, for people.
        name: []const u8,
        /// The one of the `.desktop` file of the app, without its end. Empty when it has none.
        id: []const u8 = "",
        /// To hear when the computer sleeps and wakes up, how hot it is, and whether it saves
        /// energy. On Linux that is one more connection.
        hears_power: bool = false,
        /// To hear whether the desktop shows the notices of the app. On a Mac the system is asked
        /// again each time that the person comes back to the app.
        hears_notice_access: bool = false,
        /// The room for `Context.show_tray`. Null for an app without an icon in the tray.
        tray: ?stdx.TrayOptions = null,
        /// How many `Context.ask_global_shortcuts` may ask for, up to 64.
        global_shortcuts: u8 = 0,
    };

    pub const VoiceOptions = struct {
        /// Of the app, for people. Empty for the one of `desktop`, or the title of the window.
        name: []const u8 = "",
    };

    /// Where the desktop is, for a test that brings its own. An app leaves it as it is.
    pub const LinuxOptions = struct {
        /// The address of the bus of the session. Null for the one that there is.
        session_bus: ?[]const u8 = null,
        /// The one of the system. Null for the one that there is.
        system_bus: ?[]const u8 = null,
        /// The one of the screen readers. Null for what the desktop says.
        readers_bus: ?[]const u8 = null,
    };

    pub const Error = std.mem.Allocator.Error || error{ClockUnavailable};

    pub fn init(allocator: std.mem.Allocator, options: Options) Error!Sources {
        var channels: Channels = try .init(allocator, .{
            .sizes = options.channels,
            .is_scripted = options.is_scripted,
        });
        errdefer channels.deinit(allocator);
        var desktop: ?Desktop = if (options.desktop) |wanted_desktop| try .init(allocator, .{
            .name = wanted_desktop.name,
            .id = wanted_desktop.id,
            .is_scripted = options.is_scripted,
            .windows = options.windows,
            .address = options.linux.session_bus,
            .hears_power = wanted_desktop.hears_power,
            .hears_notice_access = wanted_desktop.hears_notice_access,
            .system_address = options.linux.system_bus,
            .tray = wanted_desktop.tray,
            .global_shortcuts = wanted_desktop.global_shortcuts,
        }) else null;
        errdefer if (desktop) |*some| some.deinit(allocator);
        var voice: ?Voice = null;
        if (options.voice) |wanted_voice| if (!options.is_scripted) {
            const known = if (options.desktop) |some| some.name else "";
            voice = try .init(allocator, .{
                .address = options.linux.session_bus,
                .readers = options.linux.readers_bus,
                .name = if (wanted_voice.name.len > 0) wanted_voice.name else known,
            });
        };
        errdefer if (voice) |*some| some.deinit(allocator);
        const opens_clock = options.time_of_day and !options.is_scripted;
        return .{
            .clock = if (opens_clock) try .init() else null,
            .tells_time = options.time_of_day,
            .channels = channels,
            .desktop = desktop,
            .voice = voice,
            .is_told_power = if (options.desktop) |some| some.hears_power else false,
        };
    }

    /// Whether the app is told how hot the computer is, and whether it saves energy.
    pub fn hears_power(sources: *const Sources) bool {
        return sources.is_told_power;
    }

    pub fn deinit(sources: *Sources, allocator: std.mem.Allocator) void {
        if (sources.clock) |*clock| clock.deinit();
        if (sources.desktop) |*desktop| desktop.deinit(allocator);
        if (sources.voice) |*voice| voice.deinit(allocator);
        sources.channels.deinit(allocator);
        sources.* = undefined;
    }

    pub fn wanted(sources: *const Sources) Wanted {
        return .{
            .time_of_day = sources.tells_time,
            .desktop = sources.desktop != null,
            .channels = sources.channels.count,
        };
    }

    /// Whether there is something to tell without waiting.
    pub fn is_behind(sources: *const Sources) bool {
        if (sources.clock) |clock| if (clock.is_behind) return true;
        if (sources.desktop) |*desktop| if (desktop.is_behind()) return true;
        if (sources.voice) |*voice| if (voice.has_calls and voice.is_heard()) return true;
        return sources.channels.is_behind();
    }

    /// The app ends, and what it asked for last has to arrive.
    pub fn leave(sources: *Sources) void {
        if (sources.desktop) |*desktop| desktop.leave();
    }

    fn prepare_wait(sources: *Sources, list: *PollList, queue: *const EventQueue) void {
        if (sources.clock) |*clock| clock.prepare_wait(list);
        if (sources.desktop) |*desktop| desktop.prepare_wait(list);
        if (sources.voice) |*voice| voice.prepare_wait(list);
        sources.channels.prepare_wait(list, queue);
    }

    fn after_wait(
        sources: *Sources,
        list: *const PollList,
        queue: *EventQueue,
    ) error{ClockUnavailable}!void {
        if (sources.clock) |*clock| try clock.after_wait(list, queue);
        if (sources.desktop) |*desktop| {
            desktop.after_wait(list);
            desktop.deliver(now_ns(), queue);
        }
        if (sources.voice) |*voice| voice.after_wait(list);
        sources.channels.after_wait(list, queue);
    }
};

/// How long a window may wait for something to happen.
pub const Patience = struct {
    /// Null for as long as it takes.
    timeout_ms: ?u31 = null,
    /// By then the queue gets a `time_passed`. Null when no timer waits.
    deadline_ns: ?u64 = null,
    sources: ?*Sources = null,

    /// Returns the timeout for the wait of this list.
    pub fn prepare_wait(patience: Patience, list: *PollList, queue: *const EventQueue) ?u31 {
        if (patience.deadline_ns) |deadline_ns| list.wake_by(deadline_ns);
        const sources = patience.sources orelse return patience.timeout_ms;
        sources.prepare_wait(list, queue);
        return if (sources.is_behind()) 0 else patience.timeout_ms;
    }

    pub fn after_wait(
        patience: Patience,
        list: *const PollList,
        queue: *EventQueue,
    ) error{ClockUnavailable}!void {
        if (patience.sources) |sources| try sources.after_wait(list, queue);
        const deadline_ns = patience.deadline_ns orelse return;
        const time_ns = now_ns();
        if (time_ns >= deadline_ns) queue.push(time_ns, .time_passed);
    }
};

test "sources: nobody sleeps past a timer, nor with something to tell" {
    const allocator = std.testing.allocator;
    var queue: EventQueue = try .init(allocator, 16);
    defer queue.deinit(allocator);
    var sources: Sources = try .init(allocator, .{ .time_of_day = true, .channels = &.{16} });
    defer sources.deinit(allocator);
    const patient: Patience = .{ .sources = &sources };
    const hasty: Patience = .{ .sources = &sources, .timeout_ms = 2, .deadline_ns = 8 };
    var list: PollList = .{};
    // The clock has something to tell from the start.
    try std.testing.expectEqual(0, patient.prepare_wait(&list, &queue));
    sources.clock.?.is_behind = false;
    list = .{};
    try std.testing.expectEqual(null, patient.prepare_wait(&list, &queue));
    if (system.clock_has_alarm) try std.testing.expectEqual(null, list.due_ns);
    list = .{};
    try std.testing.expectEqual(2, hasty.prepare_wait(&list, &queue));
    try std.testing.expectEqual(8, list.due_ns);
    sources.channels.open(.of(0), "/nowhere/at/all", .lines);
    list = .{};
    try std.testing.expectEqual(0, hasty.prepare_wait(&list, &queue));
}
