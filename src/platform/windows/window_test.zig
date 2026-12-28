//! A window of Windows that is opened for real, and gets the messages that the system would send.

const std = @import("std");
const stdx = @import("stdx");
const DesktopNews = @import("../desktop.zig").DesktopNews;
const Event = @import("../event.zig").Event;
const EventQueue = @import("../event.zig").EventQueue;
const Sources = @import("../sources.zig").Sources;
const WinWindow = @import("window.zig").WinWindow;
const saves_energy = @import("window.zig").saves_energy;
const win32 = @import("win32.zig");
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const message = win32.message;

pub const Fixture = struct {
    queue: EventQueue,
    window: WinWindow,
    turns: u32 = 0,
    hears_close: bool = false,

    pub fn init(fixture: *Fixture) !void {
        fixture.* = .{ .queue = try .init(std.testing.allocator, 64), .window = undefined };
        errdefer fixture.queue.deinit(std.testing.allocator);
        try fixture.window.init(&fixture.queue, .{
            .title = "a test",
            .app_id = "gpuzi.test",
            .size = .{ .width = 400, .height = 300 },
        });
        fixture.window.while_busy(fixture, &turn);
        fixture.window.ask_before_end(fixture, &hears);
        try fixture.hear();
        fixture.forget();
    }

    pub fn deinit(fixture: *Fixture) void {
        fixture.window.deinit();
        fixture.queue.deinit(std.testing.allocator);
    }

    fn turn(context: *anyopaque) anyerror!void {
        const fixture: *Fixture = @ptrCast(@alignCast(context));
        fixture.turns += 1;
    }

    fn hears(context: *anyopaque) bool {
        const fixture: *const Fixture = @ptrCast(@alignCast(context));
        return fixture.hears_close;
    }

    pub fn hear(fixture: *Fixture) !void {
        try fixture.window.wait(.{ .timeout_ms = 0 });
    }

    fn forget(fixture: *Fixture) void {
        while (fixture.queue.pop()) |_| {}
    }

    fn count(fixture: *Fixture, kind: std.meta.Tag(Event)) usize {
        var found: usize = 0;
        while (fixture.queue.pop()) |entry| found += @intFromBool(entry.event == kind);
        return found;
    }

    fn handle(fixture: *const Fixture) win32.Window {
        return fixture.window.surfaces[0].?.handle;
    }

    fn say(fixture: *const Fixture, kind: u32, wide: usize, long: isize) win32.Result {
        return win32.SendMessageW(fixture.handle(), kind, wide, long);
    }
};

test "windows window: a letter that a program gives in two keys is written once" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    _ = fixture.say(message.set_focus, 0, 0);
    fixture.forget();
    const packet = 0xe7;
    var text: [16]u8 = undefined;
    var size: usize = 0;
    // A half alone writes nothing, and what comes after it is whole.
    for ([_]u16{ 0xd83d, 0xde00, 0xd83d, 'a' }) |unit| {
        _ = win32.PostMessageW(fixture.handle(), message.character, unit, 1);
        _ = fixture.say(message.key_down, packet, 1);
        while (fixture.queue.pop()) |entry| {
            if (entry.event != .input) continue;
            const said: []const u8 = switch (entry.event.input) {
                .text_written => |*piece| piece.slice(),
                .key_pressed, .key_repeated => |*press| press.text.slice(),
                else => continue,
            };
            @memcpy(text[size..][0..said.len], said);
            size += said.len;
        }
    }
    try std.testing.expectEqualStrings("😀a", text[0..size]);
}

test "windows window: Alt and space are left for the menu of the window, and a letter is not" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    _ = fixture.say(message.set_focus, 0, 0);
    for ([_]u8{ ' ', 'F' }, [_]i32{ 1, 0 }) |letter, left| {
        const with_alt = 1 << 29;
        _ = win32.PostMessageW(fixture.handle(), message.system_character, letter, with_alt);
        const once: u32 = 1;
        _ = fixture.window.surfaces[0].?.press(message.system_key_down, letter, @bitCast(once));
        var said: win32.Message = undefined;
        const first = message.system_character;
        try expect_equal(left, win32.PeekMessageW(&said, fixture.handle(), first, first, 1));
    }
}

test "windows window: the app goes on while a menu of the window is open" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.window.is_waiting = true;
    defer fixture.window.is_waiting = false;
    _ = fixture.say(message.enter_menu, 0, 0);
    // It is the timer that gives the turns, and it ends with the menu.
    const timer = 1;
    try expect(win32.KillTimer(fixture.handle(), timer) != 0);
    _ = fixture.say(message.enter_menu, 0, 0);
    _ = fixture.say(message.timer, timer, 0);
    try expect_equal(1, fixture.turns);
    _ = fixture.say(message.exit_menu, 0, 0);
    try expect_equal(0, win32.KillTimer(fixture.handle(), timer));
    // The one that the app asks for does not open before its turn ends.
    fixture.window.control(.main, .{ .show_menu = .{ 10, 20 } });
    var said: win32.Message = undefined;
    const take = 1;
    const asked = message.of_app;
    try expect(win32.PeekMessageW(&said, fixture.handle(), asked, asked, take) != 0);
    try expect_equal(20 << 16 | 10, said.long);
}

test "windows window: without anybody who writes, the letters are not of the input method" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    const second: stdx.WindowIndex = .of(1);
    try window.open(second, .{
        .title = "another",
        .app_id = "gpuzi.test",
        .size = .{ .width = 90, .height = 30 },
    });
    const both = [_]*bool{
        &window.surfaces[0].?.can_write,
        &window.surfaces[1].?.can_write,
    };
    try expect_equal(.{ false, false }, .{ both[0].*, both[1].* });
    try expect_equal(null, win32.ImmGetContext(fixture.handle()));
    const place: @import("../writing.zig").Writing = .{
        .session = 1,
        .place = .{ .x = 1, .y = 2, .width = 3, .height = 4 },
    };
    window.queue.state.focus_window = .main;
    window.tell_writing(place);
    window.queue.state.focus_window = second;
    window.tell_writing(place);
    try expect_equal(.{ true, true }, .{ both[0].*, both[1].* });
    window.tell_writing(null);
    window.queue.state.focus_window = .main;
    window.tell_writing(null);
    try expect_equal(.{ false, false }, .{ both[0].*, both[1].* });
}

test "windows window: one that takes no input is as solid as the others" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const second: stdx.WindowIndex = .of(1);
    try fixture.window.open(second, .{
        .title = "a sign",
        .app_id = "gpuzi.test",
        .size = .{ .width = 90, .height = 30 },
        .takes_input = false,
    });
    fixture.window.control(.main, .{ .takes_input = false });
    for (fixture.window.surfaces[0..2]) |slot| {
        var alpha: u8 = 0;
        var by: u32 = 0;
        // It fails for a window that nobody said it of.
        try expect(GetLayeredWindowAttributes(slot.?.handle, null, &alpha, &by) != 0);
        try expect_equal(255, alpha);
    }
}

extern "user32" fn GetLayeredWindowAttributes(
    win32.Window,
    ?*u32,
    *u8,
    *u32,
) callconv(.winapi) i32;

test "windows window: the session waits for an app that asks, and ends the others only at its end" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    // Nobody asks anything: it agrees, and goes on until it is said that the session ends.
    try expect_equal(1, fixture.say(message.query_end, 0, 0));
    try expect_equal(0, fixture.count(.quit_requested));
    _ = fixture.say(message.end_session, 0, 0);
    try expect_equal(0, fixture.count(.quit_requested));
    window.is_waiting = true;
    _ = fixture.say(message.end_session, 1, 0);
    window.is_waiting = false;
    try expect_equal(1, fixture.turns);
    try expect_equal(1, fixture.count(.quit_requested));
    // Each window is asked, and the app hears it once until it answers.
    fixture.hears_close = true;
    for (0..2) |_| {
        try expect_equal(0, fixture.say(message.query_end, 0, 0));
        try expect_equal(1, fixture.count(.quit_requested));
        try expect_equal(0, fixture.say(message.query_end, 0, 0));
        try expect_equal(0, fixture.count(.quit_requested));
        window.keep_window(.main);
    }
}

/// What the app asked of the system before, which only tells it when it is asked for something.
fn execution_state() u32 {
    const goes_on: u32 = 0x80000000;
    const before = win32.SetThreadExecutionState(goes_on);
    _ = win32.SetThreadExecutionState(before | goes_on);
    return before & ~goes_on;
}

test "windows window: the screen stays on while any window wants it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    const second: stdx.WindowIndex = .of(1);
    const options: WinWindow.WindowOptions = .{
        .title = "another one",
        .app_id = "gpuzi.test",
        .size = .{ .width = 200, .height = 100 },
    };
    const screen_on: u32 = 0x02;
    try window.open(second, options);
    window.control(.main, .{ .stay_awake = true });
    window.control(second, .{ .stay_awake = true });
    window.control(second, .{ .stay_awake = false });
    try expect_equal(screen_on, execution_state());
    // Nor does one that closes speak for the others, whether it had asked or not.
    window.close_window(second);
    try expect_equal(screen_on, execution_state());
    try window.open(second, options);
    window.control(second, .{ .stay_awake = true });
    window.control(.main, .{ .stay_awake = false });
    try expect_equal(screen_on, execution_state());
    window.close_window(second);
    try expect_equal(0, execution_state());
}

const IconInfo = extern struct {
    is_icon: i32,
    x: u32,
    y: u32,
    mask: win32.Handle,
    color: win32.Handle,
};
extern "user32" fn GetIconInfo(win32.Handle, *IconInfo) callconv(.winapi) i32;
extern "gdi32" fn GetBitmapBits(win32.Handle, i32, [*]u8) callconv(.winapi) i32;

test "windows window: an icon of any size is shown, and a wrong one changes nothing" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const allocator = std.testing.allocator;
    const side_max = stdx.WindowIcon.side_max;
    const bytes = try allocator.alloc(u8, side_max * side_max * 4);
    defer allocator.free(bytes);
    for (0..bytes.len / 4) |index| bytes[4 * index ..][0..4].* = .{ 1, 2, 3, 200 };
    const found = try allocator.alloc(u8, bytes.len);
    defer allocator.free(found);
    const get_icon = 0x007f;
    for ([_]u32{ 1, 17, 128, 256, side_max }) |side| {
        const size = side * side * 4;
        fixture.window.control(.main, .{ .icon = .{
            .pixels = .{ .side = side, .bytes = bytes[0..size] },
        } });
        const shown = fixture.say(get_icon, 1, 0);
        try expect(shown != 0);
        var info: IconInfo = undefined;
        try expect(GetIconInfo(@ptrFromInt(@as(usize, @bitCast(shown))), &info) != 0);
        defer _ = win32.DeleteObject(info.mask);
        defer _ = win32.DeleteObject(info.color);
        const got = GetBitmapBits(info.color, @intCast(size), found.ptr);
        try expect_equal(@as(i32, @intCast(size)), got);
        for (0..size / 4) |index| {
            try expect_equal([4]u8{ 3, 2, 1, 200 }, found[4 * index ..][0..4].*);
        }
        const mask_size = (side + 15) / 16 * 2 * side;
        try expect_equal(
            @as(i32, @intCast(mask_size)),
            GetBitmapBits(info.mask, @intCast(mask_size), found.ptr),
        );
        try expect(std.mem.allEqual(u8, found[0..mask_size], 0));
        // It says nothing right, so the one of before stays.
        fixture.window.control(.main, .{ .icon = .{
            .pixels = .{ .side = side, .bytes = bytes[0 .. size - 1] },
        } });
        try expect_equal(shown, fixture.say(get_icon, 1, 0));
    }
}

/// Where a message says that the pointer is.
fn spot(x: i16, y: i16) isize {
    const low: u16 = @bitCast(x);
    const high: u16 = @bitCast(y);
    return @as(i32, @bitCast(@as(u32, high) << 16 | low));
}

test "windows window: one that is dragged out of it leaves once, when the button goes up" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const surface = &fixture.window.surfaces[0].?;
    const Counts = struct { entered: u32 = 0, moved: u32 = 0, left: u32 = 0 };
    const heard = struct {
        fn heard(asked: *Fixture) Counts {
            var counts: Counts = .{};
            while (asked.queue.pop()) |entry| {
                if (entry.event != .input) continue;
                switch (entry.event.input) {
                    .pointer_entered => counts.entered += 1,
                    .pointer_moved => counts.moved += 1,
                    .pointer_left => counts.left += 1,
                    else => {},
                }
            }
            return counts;
        }
    }.heard;
    _ = fixture.say(message.mouse_move, 0, spot(20, 20));
    _ = fixture.say(message.left_down, 1, spot(20, 20));
    try expect_equal(1, heard(&fixture).entered);
    // As the system does while a button is held out of the window.
    for (0..3) |step| {
        _ = fixture.say(message.mouse_leave, 0, 0);
        _ = fixture.say(message.mouse_move, 1, spot(-50, @intCast(step)));
        try expect(!surface.is_tracked);
    }
    // The queue keeps the last one of the moves.
    try expect_equal(Counts{ .moved = 1 }, heard(&fixture));
    _ = fixture.say(message.left_up, 0, spot(-50, 3));
    _ = fixture.say(message.mouse_leave, 0, 0);
    _ = fixture.say(message.mouse_leave, 0, 0);
    const after = heard(&fixture);
    try expect_equal(0, after.entered);
    try expect_equal(1, after.left);
}

test "windows window: nobody pulls from the edges of one with a fixed size, or that fills all" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const size: @import("../event.zig").Size = .{ .width = 300, .height = 200 };
    try fixture.window.open(.of(1), .{
        .title = "a dialog",
        .app_id = "gpuzi.test",
        .size = size,
        .title_bar = .app,
        .dialog = true,
    });
    try fixture.window.open(.of(2), .{
        .title = "another",
        .app_id = "gpuzi.test",
        .size = size,
        .title_bar = .app,
    });
    const dialog = &fixture.window.surfaces[1].?;
    const other = &fixture.window.surfaces[2].?;
    const edges_and_maximize = 0x00050000;
    try expect_equal(0, win32.GetWindowLongPtrW(dialog.handle, -16) & edges_and_maximize);
    try expect(win32.GetWindowLongPtrW(other.handle, -16) & edges_and_maximize != 0);
    try expect(!dialog.geometry().state.has_own_edges);
    try expect(other.geometry().state.has_own_edges);
    dialog.control(.{ .maximize = true });
    other.control(.{ .maximize = true });
    try expect(!dialog.geometry().state.is_maximized);
    try expect(other.geometry().state.is_maximized);
    try expect(!other.geometry().state.has_own_edges);
    other.control(.{ .maximize = false });
    try expect(other.geometry().state.has_own_edges);
}

test "windows window: one with a title bar of the app has no frame of the system from the start" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    for ([_]bool{ false, true }, 1..) |is_dialog, index| {
        const which: stdx.WindowIndex = .of(index);
        try fixture.window.open(which, .{
            .title = "its own bar",
            .app_id = "gpuzi.test",
            .size = .{ .width = 300, .height = 200 },
            .title_bar = .app,
            .dialog = is_dialog,
        });
        const handle = fixture.window.surfaces[index].?.handle;
        var whole: win32.Rect = .{};
        var inside: win32.Rect = .{};
        try expect(win32.GetWindowRect(handle, &whole) != 0);
        try expect(win32.GetClientRect(handle, &inside) != 0);
        try expect_equal(whole.right - whole.left, inside.right);
        try expect_equal(whole.bottom - whole.top, inside.bottom);
    }
}

test "windows window: one that is hidden stays so until it is raised, whatever is asked of it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    const asked = [_]stdx.WindowCommand{
        .{ .maximize = true }, .{ .maximize = false }, .minimize,
    };
    for (asked) |command| {
        window.hide_window(.main);
        window.control(.main, command);
        try expect_equal(0, win32.IsWindowVisible(fixture.handle()));
        window.raise(.main, "");
        try expect(window.takes_frames(.main));
    }
    window.control(.main, .{ .full_screen = true });
    window.hide_window(.main);
    window.control(.main, .{ .full_screen = false });
    try expect_equal(0, win32.IsWindowVisible(fixture.handle()));
    window.hide_window(.main);
    window.control(.main, .{ .maximize = true });
    window.raise(.main, "");
    try expect(window.geometry().state.is_maximized);
}

test "windows window: a dialog takes no frames while its app is minimized" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const dialog: stdx.WindowIndex = .of(1);
    try fixture.window.open(dialog, .{
        .title = "a dialog",
        .app_id = "gpuzi.test",
        .size = .{ .width = 200, .height = 100 },
        .dialog = true,
    });
    const of_system = 0x0112;
    const minimize = 0xf020;
    const restore = 0xf120;
    _ = fixture.say(of_system, minimize, 0);
    try expect(!fixture.window.takes_frames(.main));
    try expect(!fixture.window.takes_frames(dialog));
    try expect(fixture.window.geometry_of(dialog).state.is_hidden);
    _ = fixture.say(of_system, restore, 0);
    try expect(fixture.window.takes_frames(dialog));
    try expect(!fixture.window.geometry_of(dialog).state.is_hidden);
}

test "windows window: the first one waits for what the app wants, which may be to start hidden" {
    for ([_]bool{ false, true }) |is_hidden| {
        var queue: EventQueue = try .init(std.testing.allocator, 64);
        defer queue.deinit(std.testing.allocator);
        var window: WinWindow = undefined;
        try window.init(&queue, .{
            .title = "of the tray",
            .app_id = "gpuzi.test",
            .size = .{ .width = 400, .height = 300 },
        });
        defer window.deinit();
        const handle = window.surfaces[0].?.handle;
        try expect_equal(0, win32.IsWindowVisible(handle));
        try expect(!window.geometry().state.is_hidden);
        if (is_hidden) window.hide_window(.main);
        try window.wait(.{ .timeout_ms = 0 });
        try expect_equal(is_hidden, win32.IsWindowVisible(handle) == 0);
        window.raise(.main, "");
        try expect(win32.IsWindowVisible(handle) != 0);
    }
}

/// An app that closes its second window in the turn that a message gives it.
const Closes = struct {
    fixture: Fixture,

    const which: stdx.WindowIndex = .of(1);

    fn init(closes: *Closes) !void {
        try closes.fixture.init();
        errdefer closes.fixture.deinit();
        const window = &closes.fixture.window;
        try window.open(which, .{
            .title = "another",
            .app_id = "gpuzi.test",
            .size = .{ .width = 200, .height = 100 },
        });
        window.while_busy(window, &turn);
        window.is_waiting = true;
    }

    fn deinit(closes: *Closes) void {
        closes.fixture.window.is_waiting = false;
        closes.fixture.deinit();
    }

    fn turn(context: *anyopaque) anyerror!void {
        const window: *WinWindow = @ptrCast(@alignCast(context));
        if (window.surfaces[which.index()] != null) window.close_window(which);
    }

    fn handle(closes: *const Closes) win32.Window {
        return closes.fixture.window.surfaces[which.index()].?.handle;
    }
};

test "windows window: closed by the app while it goes to a screen with another scale" {
    var closes: Closes = undefined;
    try closes.init();
    defer closes.deinit();
    // What the system proposes for the new scale.
    const box: win32.Rect = .{ .right = 300, .bottom = 250 };
    const scale = 120 << 16 | 120;
    const long: isize = @bitCast(@intFromPtr(&box));
    _ = win32.SendMessageW(closes.handle(), message.dpi_changed, scale, long);
    try expect_equal(null, closes.fixture.window.surfaces[1]);
}

test "windows window: another program that changes its size while a key is heard gives no turn" {
    var closes: Closes = undefined;
    try closes.init();
    defer closes.deinit();
    const handle = closes.handle();
    const other = struct {
        /// It waits until the window hears it, which is when the key asks for its letters.
        fn resize(of: win32.Window) void {
            _ = win32.SendMessageW(of, message.size, 0, 0);
        }
    };
    const thread = try std.Thread.spawn(.{}, other.resize, .{handle});
    const from_others = 0x40;
    while (GetQueueStatus(from_others) >> 16 == 0) {
        // Then it only asks again sooner.
        std.Thread.yield() catch {};
    }
    _ = win32.SendMessageW(handle, message.key_down, 'A', 0x001e0001);
    // The turn is the one after the wait, as for any other key.
    try expect(closes.fixture.window.surfaces[1] != null);
    thread.join();
}

extern "user32" fn GetQueueStatus(u32) callconv(.winapi) u32;

/// How much the app has to draw in, in pixels.
fn size_of(fixture: *const Fixture) [2]i32 {
    var rect: win32.Rect = .{};
    _ = win32.GetClientRect(fixture.handle(), &rect);
    return .{ rect.right, rect.bottom };
}

fn place_of(fixture: *const Fixture) win32.Rect {
    var rect: win32.Rect = .{};
    _ = win32.GetWindowRect(fixture.handle(), &rect);
    return rect;
}

/// As the person does it, from the bar of tasks.
fn show_as(fixture: *const Fixture, how: enum(i32) { minimized = 6, restored = 9 }) void {
    _ = win32.ShowWindow(fixture.handle(), @backingInt(how));
}

const large: stdx.WindowCommand = .{ .size = .{ .width = 600, .height = 500 } };

test "windows window: a film that ends while its window is minimized leaves it there" {
    for ([_]bool{ false, true }) |is_maximized| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        const window = &fixture.window;
        window.control(.main, .{ .maximize = is_maximized });
        const before = place_of(&fixture);
        window.control(.main, .{ .full_screen = true });
        show_as(&fixture, .minimized);
        window.control(.main, .{ .full_screen = false });
        try expect(win32.IsIconic(fixture.handle()) != 0);
        try expect(!window.geometry().state.is_full_screen);
        show_as(&fixture, .restored);
        try expect_equal(before, place_of(&fixture));
        try expect_equal(is_maximized, window.geometry().state.is_maximized);
    }
}

test "windows window: one that is minimized fills the screen when it comes back" {
    for ([_]bool{ false, true }) |is_maximized| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        const window = &fixture.window;
        window.control(.main, .{ .maximize = is_maximized });
        const before = place_of(&fixture);
        window.control(.main, .minimize);
        window.control(.main, .{ .full_screen = true });
        try expect(win32.IsIconic(fixture.handle()) != 0);
        show_as(&fixture, .restored);
        try expect(window.geometry().state.is_full_screen);
        const area = window.screens[0].?.area;
        try expect_equal(area, place_of(&fixture));
        try expect_equal([2]i32{ area.right, area.bottom }, size_of(&fixture));
        window.control(.main, .{ .full_screen = false });
        try expect_equal(0, win32.IsIconic(fixture.handle()));
        // Wine leaves one that is maximized with its edges in the screen.
        if (!is_maximized) try expect_equal(before, place_of(&fixture));
        try expect_equal(is_maximized, window.geometry().state.is_maximized);
    }
}

test "windows window: one that is minimized comes back with the size and the screen of the app" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    window.control(.main, large);
    window.control(.main, .{ .display = 0 });
    const expected = place_of(&fixture);
    window.control(.main, .{ .size = .{ .width = 400, .height = 300 } });
    const keeps_size = 1;
    _ = win32.SetWindowPos(fixture.handle(), null, 5, 6, 0, 0, keeps_size);
    window.control(.main, .minimize);
    window.control(.main, large);
    window.control(.main, .{ .display = 0 });
    try expect(win32.IsIconic(fixture.handle()) != 0);
    show_as(&fixture, .restored);
    try expect_equal([2]i32{ 600, 500 }, size_of(&fixture));
    try expect_equal(expected, place_of(&fixture));
}

test "windows window: one that is minimized stays so when the app wants it maximized or not" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    for ([_]bool{ true, false }) |is_maximized| {
        fixture.window.control(.main, .minimize);
        fixture.window.control(.main, .{ .maximize = is_maximized });
        try expect(win32.IsIconic(fixture.handle()) != 0);
        show_as(&fixture, .restored);
        try fixture.hear();
        try expect_equal(is_maximized, fixture.window.geometry().state.is_maximized);
    }
}

test "windows window: a size asked for while it is as large as the screen is for later" {
    const Command = stdx.WindowCommand;
    const ways = [_][]const Command{
        &.{.{ .maximize = true }},
        &.{.{ .full_screen = true }},
        &.{ .{ .maximize = true }, .{ .full_screen = true } },
    };
    for ([_]bool{ false, true }) |is_hidden| for (ways) |way| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        const window = &fixture.window;
        for (way) |command| window.control(.main, command);
        const before = place_of(&fixture);
        if (is_hidden) window.hide_window(.main);
        window.control(.main, large);
        try expect_equal(is_hidden, win32.IsWindowVisible(fixture.handle()) == 0);
        try expect_equal(before, place_of(&fixture));
        if (is_hidden) window.raise(.main, "");
        try expect_equal(before, place_of(&fixture));
        window.control(.main, .{ .full_screen = false });
        window.control(.main, .{ .maximize = false });
        try expect_equal([2]i32{ 600, 500 }, size_of(&fixture));
    };
}

/// All that the desktop says until there is nothing left, in order. An app takes one in each turn.
fn hear_desktop(fixture: *Fixture, sources: *Sources, room: []DesktopNews) ![]const DesktopNews {
    var count: usize = 0;
    for (0..8) |_| {
        try fixture.window.wait(.{ .timeout_ms = 0, .sources = sources });
        while (fixture.queue.pop()) |entry| {
            if (entry.event != .desktop) continue;
            if (!sources.desktop.?.hears(entry.event.desktop)) continue;
            // What the person of this computer prefers is something else.
            switch (entry.event.desktop) {
                .sleeps, .saves_power => {},
                else => continue,
            }
            room[count] = entry.event.desktop;
            count += 1;
        }
    }
    return room[0..count];
}

test "windows window: an app hears that the computer sleeps, wakes and saves energy" {
    for ([_]bool{ true, false }) |hears_power| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        const allocator = std.testing.allocator;
        var sources: Sources = try .init(allocator, .{
            .desktop = .{ .name = "test", .hears_power = hears_power },
        });
        defer sources.deinit(allocator);
        fixture.queue.want(sources.wanted());
        var room: [8]DesktopNews = undefined;
        try expect_equal(0, (try hear_desktop(&fixture, &sources, &room)).len);
        const sleeps = 0x04;
        const woke = 0x12;
        const woke_by_person = 0x07;
        const changed = 0x8013;
        for ([_]usize{ sleeps, woke, woke_by_person }) |what| {
            try expect_equal(1, fixture.say(message.power, what, 0));
        }
        const other: win32.PowerSaid = .{ .what = std.mem.zeroes(win32.Guid), .value = 1 };
        _ = fixture.say(message.power, changed, @bitCast(@intFromPtr(&other)));
        const slept = try hear_desktop(&fixture, &sources, &room);
        if (!hears_power) {
            try expect_equal(0, slept.len);
            continue;
        }
        try std.testing.expectEqualDeep(&[_]DesktopNews{
            .{ .sleeps = true }, .{ .sleeps = false },
        }, slept);
        for ([_]u32{ 1, 1, 0 }, [_]usize{ 1, 0, 1 }) |value, count| {
            const said: win32.PowerSaid = .{ .what = saves_energy, .value = value };
            _ = fixture.say(message.power, changed, @bitCast(@intFromPtr(&said)));
            const heard = try hear_desktop(&fixture, &sources, &room);
            try expect_equal(count, heard.len);
            if (count > 0) try expect_equal(value != 0, heard[0].saves_power);
        }
    }
}
