//! The app on Windows: how it waits, its screens and its windows (ADR 0141). It has the same
//! functions as the others. What happened is only noted in the queue.
//!
//! Windows has one thread for the windows, and it is the one that calls everything here.

const std = @import("std");
const stdx = @import("stdx");
const keys = @import("keys.zig");
const sockets = @import("sockets.zig");
const win32 = @import("win32.zig");
const Clipboard = @import("../clipboard.zig").Clipboard;
const EventQueue = @import("../event.zig").EventQueue;
const Geometry = @import("../event.zig").Geometry;
const Patience = @import("../sources.zig").Patience;
const PollList = @import("../poll_list.zig").PollList;
const PopupBox = @import("../popups.zig").Box;
const PopupShown = @import("../popups.zig").Shown;
const PopupState = @import("../popups.zig").State(*anyopaque);
const PowerNews = @import("../power.zig").PowerNews;
const Size = stdx.Size;
const Surface = @import("surface.zig").Surface;
const Surroundings = @import("../surroundings.zig").Surroundings;
const WinClipboard = @import("clipboard.zig").WinClipboard;
const WindowIndex = stdx.WindowIndex;
const Writing = @import("../writing.zig").Writing;
const letter_of = @import("surface.zig").letter_of;
const now_ns = @import("../clock.zig").now_ns;
const require_size = @import("../event.zig").require_size;
const scale_of = @import("surface.zig").scale_of;
const windows_max = @import("../event.zig").windows_max;
const window_options = @import("../window_options.zig");
const assert = stdx.assert;

/// More than arrive between two frames. What is left comes in the next wait.
const messages_per_wait_max = 256;
/// Of a screen that does not say how often it is drawn.
const rate_unknown = 60;
/// `GUID_POWER_SAVING_STATUS`: whether the computer saves energy.
pub const saves_energy: win32.Guid = .{
    .first = 0xe00958c0,
    .second = 0xc213,
    .third = 0x4ace,
    .rest = .{ 0xac, 0x77, 0xfe, 0xcc, 0xed, 0x2e, 0xee, 0xa5 },
};
/// How the system names each screen of the computer.
const per_monitor_aware = -4;

/// What runs a turn of the app when the system does not return, because somebody pulls from an
/// edge of a window or holds a menu open.
const Busy = struct {
    context: *anyopaque,
    turn: *const fn (*anyopaque) anyerror!void,
};

const Closing = struct { context: *anyopaque, hears: *const fn (*anyopaque) bool };

const Screen = struct { handle: win32.Handle, area: win32.Rect };

pub const WinWindow = struct {
    queue: *EventQueue,
    /// Rings when a channel of the app has something.
    bell: win32.Handle,
    /// Ends the wait on time. The clock of the wait itself counts in steps of 15 ms.
    alarm: win32.Handle,
    /// One for each window that is open. The first one is the app.
    surfaces: [windows_max]?Surface = @splat(null),
    clipboard: ?WinClipboard = null,
    screens: [stdx.displays_max]?Screen = @splat(null),
    around: Surroundings = .{},
    shape: stdx.PointerShape = .default,
    busy: ?Busy = null,
    closing: ?Closing = null,
    is_waiting: bool = false,
    is_turning: bool = false,
    /// The session waits for what the person says to the app.
    is_end_asked: bool = false,
    /// What of ctrl, shift, alt and super the app knows.
    told_held: stdx.Modifiers = .{},
    told_caps_lock: bool = false,
    /// Without them the shortcuts go by the names of the keys.
    layout_has_latin: bool = true,
    /// Whoever wrote last, for the input method.
    writing: ?Writing = null,
    /// Of the sleep and the energy, for the desktop. Null while no app wants to hear it.
    power: ?PowerNews = null,
    power_notice: win32.Handle = null,
    /// Of a turn inside of a callback, which cannot return an error. A turn draws and hears, so
    /// what may go wrong in it is of `gpu` and `runtime`, which are not known here. `wait` only
    /// passes it on.
    failure: ?anyerror = null,

    pub const Options = window_options.Options;
    pub const WindowOptions = window_options.WindowOptions;
    pub const Handles = window_options.Handles;

    /// In place, because the system keeps pointers to it. `queue` must outlive it.
    pub fn init(window: *WinWindow, queue: *EventQueue, options: Options) !void {
        if (options.layer != null) return error.LayerShellMissing;
        // Without it the system draws the app small and makes it larger afterwards.
        _ = win32.SetProcessDpiAwarenessContext(per_monitor_aware);
        const bell = win32.CreateEventW(null, 0, 0, null) orelse return error.WindowOpen;
        errdefer _ = win32.CloseHandle(bell);
        const alarm = make_alarm() orelse return error.WindowOpen;
        errdefer _ = win32.CloseHandle(alarm);
        window.* = .{ .queue = queue, .bell = bell, .alarm = alarm };
        window.learn_screens();
        window.learn_layout();
        try window.open(.main, stdx.hand_on(WindowOptions, options, .{
            .dialog = false,
        }, &.{ "clipboard", "mac" }));
        if (options.clipboard) |memory| window.clipboard = .{
            .queue = queue,
            .memory = memory,
            .window = window.surfaces[0].?.handle,
        };
    }

    fn make_alarm() win32.Handle {
        const is_precise = 0x02;
        const all = 0x1f0003;
        // Before Windows 10 of 2018 there is only the one that is not.
        return win32.CreateWaitableTimerExW(null, null, is_precise, all) orelse
            win32.CreateWaitableTimerExW(null, null, 0, all);
    }

    pub fn open(window: *WinWindow, which: WindowIndex, options: WindowOptions) !void {
        assert(window.surfaces[which.index()] == null);
        if (options.layer != null) return error.LayerShellMissing;
        require_size(options.size, null);
        const slot = &window.surfaces[which.index()];
        slot.* = @as(Surface, undefined);
        errdefer slot.* = null;
        const parent = if (options.dialog and which != .main) window.surfaces[0].?.handle else null;
        try slot.*.?.init(window, which, &.{
            .title = options.title,
            .size = options.size,
            .size_min = options.size_min,
            .title_bar = options.title_bar,
            .takes_input = options.takes_input,
            .display = options.display,
            .parent = parent,
        });
    }

    /// Its frames on the GPU ended before.
    pub fn close_window(window: *WinWindow, which: WindowIndex) void {
        assert(which != .main);
        if (window.surfaces[which.index()]) |*surface| surface.deinit();
        window.surfaces[which.index()] = null;
    }

    pub fn deinit(window: *WinWindow) void {
        if (window.power_notice) |notice| _ = win32.UnregisterPowerSettingNotification(notice);
        // The dialogs of the first one would go away with it.
        var index: usize = windows_max;
        while (index > 0) {
            index -= 1;
            if (window.surfaces[index]) |*surface| surface.deinit();
            window.surfaces[index] = null;
        }
        _ = win32.CloseHandle(window.alarm);
        _ = win32.CloseHandle(window.bell);
        window.* = undefined;
    }

    /// To copy and paste. The window must not move afterwards.
    pub fn clipboard_access(window: *WinWindow) Clipboard {
        return if (window.clipboard) |*clipboard| clipboard.access() else .none(window.queue);
    }

    pub fn handles(window: *const WinWindow) Handles {
        return window.handles_of(.main);
    }

    pub fn handles_of(window: *const WinWindow, which: WindowIndex) Handles {
        return .{
            .display = win32.GetModuleHandleW(null).?,
            .surface = @ptrCast(window.surfaces[which.index()].?.handle),
        };
    }

    pub fn geometry(window: *const WinWindow) Geometry {
        return window.geometry_of(.main);
    }

    pub fn geometry_of(window: *const WinWindow, which: WindowIndex) Geometry {
        const surface = &window.surfaces[which.index()].?;
        return surface.told orelse surface.geometry();
    }

    /// An image is as large as its window.
    pub fn crops(_: *const WinWindow, _: WindowIndex) bool {
        return false;
    }

    pub fn while_busy(
        window: *WinWindow,
        context: *anyopaque,
        turn: *const fn (*anyopaque) anyerror!void,
    ) void {
        window.busy = .{ .context = context, .turn = turn };
    }

    /// Whether the app hears that it closes, which the end of the session has to know at once.
    pub fn ask_before_end(
        window: *WinWindow,
        context: *anyopaque,
        hears: *const fn (*anyopaque) bool,
    ) void {
        window.closing = .{ .context = context, .hears = hears };
    }

    /// The person ends the session, and each window is asked. An app that hears its closing says
    /// no, and Windows shows it to the person with the reason. The app is told once.
    pub fn lets_end(window: *WinWindow) bool {
        const closing = window.closing orelse return true;
        if (!closing.hears(closing.context)) return true;
        if (window.is_end_asked) return false;
        window.is_end_asked = true;
        var room: [64]u16 = undefined;
        const reason = win32.wide("The app has something to ask first.", &room);
        _ = win32.ShutdownBlockReasonCreate(window.surfaces[0].?.handle, reason);
        window.queue.push(now_ns(), .quit_requested);
        return false;
    }

    /// What came of it. The system does not wait after this returns, so the app ends here.
    pub fn end_session(window: *WinWindow, ends: bool) void {
        window.forget_end();
        if (!ends) return;
        window.queue.push(now_ns(), .quit_requested);
        window.turn_now();
    }

    /// The app heard that somebody wants it closed, and stays. The next one asks again.
    pub fn keep_window(window: *WinWindow, which: WindowIndex) void {
        if (which == .main) window.forget_end();
    }

    fn forget_end(window: *WinWindow) void {
        if (!window.is_end_asked) return;
        window.is_end_asked = false;
        const surface = &(window.surfaces[0] orelse return);
        _ = win32.ShutdownBlockReasonDestroy(surface.handle);
    }

    /// Returns once something arrives from anywhere, or when the patience ends.
    pub fn wait(window: *WinWindow, patience: Patience) !void {
        assert(!window.is_waiting);
        if (window.surfaces[0]) |*surface| surface.show_new();
        window.around.deliver(now_ns(), window.queue);
        var list: PollList = .{};
        for (window.surfaces) |slot| if (slot) |surface| {
            if (surface.frames.due_ns) |due_ns| list.wake_by(due_ns);
        };
        window.tell_power(patience);
        const asked = patience.prepare_wait(&list, window.queue);
        window.is_waiting = true;
        window.sleep(&list, if (window.queue.count > 0) 0 else asked);
        window.take_messages();
        window.is_waiting = false;
        if (window.failure) |failure| {
            window.failure = null;
            return failure;
        }
        window.end_frames();
        window.around.deliver(now_ns(), window.queue);
        // Only to ask who is ready.
        list.wait(0);
        try patience.after_wait(&list, window.queue);
    }

    /// The system says it to the windows, and the app hears it of the desktop.
    fn tell_power(window: *WinWindow, patience: Patience) void {
        const sources = patience.sources orelse return;
        if (!sources.hears_power()) return;
        const desktop = if (sources.desktop) |*some| some else return;
        if (window.power == null) {
            var now: win32.PowerStatus = .{};
            _ = win32.GetSystemPowerStatus(&now);
            window.power = .{ .is_saving = now.saves != 0 };
            const handle = window.surfaces[0].?.handle;
            const notice = win32.RegisterPowerSettingNotification(handle, &saves_energy, 0);
            window.power_notice = notice;
        }
        desktop.hear_power(&window.power.?);
    }

    pub fn hear_power(window: *WinWindow, what: usize, long: isize) void {
        const news = if (window.power) |*some| some else return;
        const falls_asleep = 0x04;
        // Each time that it wakes up. There is another one when it was the person who did it.
        const woke = 0x12;
        const setting_changed = 0x8013;
        switch (what) {
            falls_asleep => news.sleep(true),
            woke => news.sleep(false),
            setting_changed => {
                const said: *const win32.PowerSaid = @ptrFromInt(@as(usize, @bitCast(long)));
                if (std.meta.eql(said.what, saves_energy)) news.is_saving = said.value != 0;
            },
            else => {},
        }
    }

    /// Until a message of the system, a channel or the moment that is closest.
    fn sleep(window: *WinWindow, list: *const PollList, timeout_ms: ?u31) void {
        if (timeout_ms == 0) return;
        for (list.descriptors[0..list.count]) |entry| {
            sockets.ring(entry.fd, window.bell, entry.events);
        }
        const now = now_ns();
        const by_timeout = if (timeout_ms) |ms| now + @as(u64, ms) * std.time.ns_per_ms else null;
        const due_ns = if (list.due_ns) |due| @min(due, by_timeout orelse due) else by_timeout;
        if (due_ns) |due| {
            if (due <= now) return;
            // Less than zero is from now on, in steps of 100 ns.
            const steps: i64 = -@as(i64, @intCast(@min((due - now) / 100 + 1, 1 << 60)));
            _ = win32.SetWaitableTimer(window.alarm, &steps, 0, null, null, 0);
        }
        defer if (due_ns != null) {
            _ = win32.CancelWaitableTimer(window.alarm);
        };
        const any_message = 0x04ff;
        const also_old_ones = 0x04;
        const forever = std.math.maxInt(u32);
        const others = [_]win32.Handle{ window.bell, window.alarm };
        _ = win32.MsgWaitForMultipleObjectsEx(
            others.len,
            &others,
            forever,
            any_message,
            also_old_ones,
        );
    }

    fn take_messages(window: *WinWindow) void {
        var said: win32.Message = undefined;
        const take = 1;
        for (0..messages_per_wait_max) |_| {
            if (win32.PeekMessageW(&said, null, 0, 0, take) == 0) return;
            // What a key writes comes behind it, where the window takes it.
            _ = win32.TranslateMessage(&said);
            _ = win32.DispatchMessageW(&said);
            if (window.failure != null) return;
        }
    }

    /// When the system does not return from a message, the turn of the app happens here instead of
    /// after the wait.
    pub fn turn_now(window: *WinWindow) void {
        if (!window.is_waiting) return;
        if (window.is_turning or window.failure != null) return;
        const busy = window.busy orelse return;
        window.end_frames();
        window.is_turning = true;
        defer window.is_turning = false;
        busy.turn(busy.context) catch |failure| {
            window.failure = failure;
        };
    }

    /// Not while it is minimized or hidden: nobody sees it, and the graphics card has no images for
    /// a window without a size.
    pub fn takes_frames(window: *const WinWindow, which: WindowIndex) bool {
        const surface = &(window.surfaces[which.index()] orelse return false);
        return surface.is_seen();
    }

    /// The system does not say when the screen takes a frame, so it is counted.
    pub fn prepare_commit(window: *WinWindow, which: WindowIndex, _: Size) !void {
        const surface = &window.surfaces[which.index()].?;
        const rate = window.rate_of(surface.handle);
        surface.frames.commit(now_ns(), std.time.ns_per_s / @as(u64, rate));
    }

    fn end_frames(window: *WinWindow) void {
        const now = now_ns();
        for (&window.surfaces) |*slot| {
            const surface = &(slot.* orelse continue);
            if (!surface.frames.end(now)) continue;
            window.queue.push_in(now, surface.index, .frame_taken);
            surface.repeat_first();
        }
    }

    /// What was asked for does not wait for a frame.
    pub fn commit(_: *WinWindow, _: WindowIndex) void {}

    /// Not in windows of their own yet, so they are drawn inside of it (ADR 0141).
    pub fn show_popups(_: *WinWindow, _: WindowIndex, _: []const PopupBox) !void {}

    pub fn popup_state(_: *const WinWindow, _: WindowIndex, _: u32) PopupState {
        return .none;
    }

    pub fn prepare_popup(_: *WinWindow, _: WindowIndex, _: u32, _: PopupShown) void {}

    /// The input method writes in the window with the focus, and only while somebody can.
    pub fn tell_writing(window: *WinWindow, writing: ?Writing) void {
        const before = window.writing;
        window.writing = writing;
        const which = window.queue.state.focus_window;
        const surface = &(window.surfaces[which.index()] orelse return);
        const can_write = if (writing) |some| !some.is_private else false;
        // Each window has its own, whatever the last one said.
        surface.let_write(can_write);
        if (!can_write or std.meta.eql(before, writing)) return;
        const context = win32.ImmGetContext(surface.handle) orelse return;
        defer _ = win32.ImmReleaseContext(surface.handle, context);
        const place = writing.?.place;
        const scale: i32 = @intCast(window.geometry_of(which).scale_120);
        const at_point = 0x02;
        _ = win32.ImmSetCompositionWindow(context, &.{
            .style = at_point,
            .at = .{ .x = pixels_of(place.x, scale), .y = pixels_of(place.y, scale) },
        });
    }

    fn pixels_of(units: i32, scale: i32) i32 {
        return @intCast(@divTrunc(@as(i64, units) * scale, 120));
    }

    /// The word is of Wayland. Windows asks for none.
    pub fn raise(window: *WinWindow, which: WindowIndex, _: [:0]const u8) void {
        if (window.surfaces[which.index()]) |*surface| surface.come_back();
    }

    /// Off the screen until `raise`.
    pub fn hide_window(window: *WinWindow, which: WindowIndex) void {
        if (window.surfaces[which.index()]) |*surface| surface.hide();
    }

    pub fn control(window: *WinWindow, which: WindowIndex, command: stdx.WindowCommand) void {
        if (window.surfaces[which.index()]) |*surface| surface.control(command);
    }

    /// For the dialogs of `WinDesktop`, which open over it.
    pub fn name_of(window: *const WinWindow, which: WindowIndex) []const u8 {
        const surface = if (window.surfaces[which.index()]) |*some| some else return "";
        return surface.name_of();
    }

    pub fn tell_pointer(window: *WinWindow, shape: stdx.PointerShape) void {
        if (window.shape == shape) return;
        window.shape = shape;
        window.show_pointer();
    }

    pub fn show_pointer(window: *const WinWindow) void {
        const number = number_of(window.shape) orelse {
            _ = win32.SetCursor(null);
            return;
        };
        _ = win32.SetCursor(win32.LoadCursorW(null, number));
    }

    // What is held.

    pub fn held(_: *const WinWindow) stdx.Modifiers {
        const virtual = win32.virtual;
        return .{
            .ctrl = is_down(virtual.ctrl),
            .shift = is_down(virtual.shift),
            .alt = is_down(virtual.alt),
            .super = is_down(virtual.super_left) or is_down(virtual.super_right),
        };
    }

    fn is_down(key: i32) bool {
        return win32.GetKeyState(key) < 0;
    }

    /// Before the key that is pressed with them. The app forgets it all with the focus.
    pub fn tell_held(window: *WinWindow, is_new: bool) void {
        const now = window.held();
        const time_ns = now_ns();
        if (is_new or now != window.told_held) {
            window.queue.push(time_ns, .{ .input = .{ .modifiers_changed = now } });
        }
        window.told_held = now;
        const stays_on = win32.GetKeyState(win32.virtual.caps_lock) & 1 != 0;
        if (is_new or stays_on != window.told_caps_lock) {
            window.queue.push(time_ns, .{ .input = .{ .caps_lock_changed = stays_on } });
        }
        window.told_caps_lock = stays_on;
    }

    // What is around.

    pub fn learn_layout(window: *WinWindow) void {
        var units: [layout_size_max]u16 = undefined;
        var letters: [keys.letter_count]?u21 = undefined;
        for (&letters, keys.letter_first..) |*code, virtual| {
            code.* = letter_of(virtual, 0, false);
        }
        window.layout_has_latin = keys.has_latin(&letters);
        const layout = @intFromPtr(win32.GetKeyboardLayout(0));
        const count = LCIDToLocaleName(@truncate(layout & 0xffff), &units, units.len, 0);
        if (count <= 1) return;
        var room: [layout_size_max * 3]u8 = undefined;
        const text = units[0..@intCast(count - 1)];
        const size = std.unicode.utf16LeToUtf8(&room, text) catch return;
        window.around.set_layout(room[0..size]);
    }

    /// Each one keeps its number while the others come and go.
    pub fn learn_screens(window: *WinWindow) void {
        const Found = struct { screens: [stdx.displays_max]Screen = undefined, count: u32 = 0 };
        var found: Found = .{};
        const each = struct {
            fn add(
                monitor: win32.Handle,
                _: win32.Handle,
                area: *win32.Rect,
                context: isize,
            ) callconv(.winapi) i32 {
                const all: *Found = @ptrFromInt(@as(usize, @bitCast(context)));
                if (all.count == all.screens.len) return 0;
                all.screens[all.count] = .{ .handle = monitor, .area = area.* };
                all.count += 1;
                return 1;
            }
        };
        const context: isize = @bitCast(@intFromPtr(&found));
        _ = win32.EnumDisplayMonitors(null, null, &each.add, context);
        const screens = found.screens[0..found.count];
        for (&window.screens) |*slot| if (slot.*) |known| {
            const is_there = for (screens) |screen| {
                if (screen.handle == known.handle) break true;
            } else false;
            if (!is_there) slot.* = null;
        };
        for (screens) |screen| window.keep(screen);
        for (window.screens, 0..) |slot, index| {
            window.around.set_display(index, if (slot) |screen| describe(screen) else null);
        }
    }

    fn keep(window: *WinWindow, screen: Screen) void {
        for (&window.screens) |*slot| if (slot.*) |known| {
            if (known.handle != screen.handle) continue;
            slot.* = screen;
            return;
        };
        for (&window.screens) |*slot| if (slot.* == null) {
            slot.* = screen;
            return;
        };
    }

    pub fn screen_of(window: *const WinWindow, display: stdx.DisplayIndex) ?win32.Monitor {
        if (display >= window.screens.len) return null;
        const screen = window.screens[display] orelse return null;
        var about: win32.Monitor = .{};
        return if (win32.GetMonitorInfoW(screen.handle, &about) != 0) about else null;
    }

    /// The one that most of the window is in.
    pub fn display_of(window: *const WinWindow, handle: win32.Window) ?stdx.DisplayIndex {
        const nearest = 2;
        const monitor = win32.MonitorFromWindow(handle, nearest);
        for (window.screens, 0..) |slot, index| {
            const screen = slot orelse continue;
            if (screen.handle == monitor) return @intCast(index);
        }
        return null;
    }

    fn rate_of(window: *const WinWindow, handle: win32.Window) u32 {
        const display = window.display_of(handle) orelse return rate_unknown;
        const about = window.around.displays[display] orelse return rate_unknown;
        return if (about.rate_millihertz == 0) rate_unknown else about.rate_millihertz / 1_000;
    }
};

const layout_size_max = 85;
extern "kernel32" fn LCIDToLocaleName(u32, [*]u16, i32, u32) callconv(.winapi) i32;
extern "shcore" fn GetDpiForMonitor(win32.Handle, i32, *u32, *u32) callconv(.winapi) i32;

fn describe(screen: Screen) stdx.Display {
    const area = screen.area;
    var across: u32 = 96;
    var down: u32 = 96;
    _ = GetDpiForMonitor(screen.handle, 0, &across, &down);
    const scale = @as(f32, @floatFromInt(scale_of(across))) / 120;
    var display: stdx.Display = .{
        .place = .{ units_of(area.left, scale), units_of(area.top, scale) },
        .size = .{
            .width = @intCast(@max(0, units_of(area.right - area.left, scale))),
            .height = @intCast(@max(0, units_of(area.bottom - area.top, scale))),
        },
        .scale = scale,
    };
    var about: win32.Monitor = .{};
    // Its structure has the name behind, which only comes when the size says it.
    if (win32.GetMonitorInfoW(screen.handle, &about) == 0) return display;
    const name = std.mem.sliceTo(&about.device, 0);
    var room: [about.device.len * 3]u8 = undefined;
    const size = std.unicode.utf16LeToUtf8(&room, name) catch 0;
    display.name = .of(room[0..size]);
    var mode: win32.Mode = .{};
    const current = std.math.maxInt(u32);
    const is_known = win32.EnumDisplaySettingsW(@ptrCast(&about.device), current, &mode) != 0;
    // 0 and 1 are "as the screen wants".
    if (is_known and mode.frequency > 1) display.rate_millihertz = mode.frequency * 1_000;
    return display;
}

fn units_of(pixels: i32, scale: f32) i32 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(pixels)) / scale));
}

/// The ones that the system draws, by their number. Null for none.
fn number_of(shape: stdx.PointerShape) ?usize {
    return switch (shape) {
        .default => 32_512,
        .pointer, .grab => 32_649,
        .text => 32_513,
        .wait => 32_514,
        .progress => 32_650,
        .help => 32_651,
        .crosshair, .zoom_in, .zoom_out => 32_515,
        .move, .grabbing => 32_646,
        .not_allowed => 32_648,
        .ew_resize, .col_resize => 32_644,
        .ns_resize, .row_resize => 32_645,
        .nesw_resize => 32_643,
        .nwse_resize => 32_642,
        .none => null,
    };
}

test "windows window: units of a screen" {
    try std.testing.expectEqual(1_280, units_of(1_920, 1.5));
    try std.testing.expectEqual(-1_280, units_of(-1_920, 1.5));
    try std.testing.expectEqual(null, number_of(.none));
}
