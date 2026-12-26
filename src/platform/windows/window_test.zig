//! A window of Windows that is opened for real, and gets the messages that the system would send.

const std = @import("std");
const stdx = @import("stdx");
const Event = @import("../event.zig").Event;
const EventQueue = @import("../event.zig").EventQueue;
const WinWindow = @import("window.zig").WinWindow;
const win32 = @import("win32.zig");
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const message = win32.message;

const Fixture = struct {
    queue: EventQueue,
    window: WinWindow,
    turns: u32 = 0,
    hears_close: bool = false,

    fn init(fixture: *Fixture) !void {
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

    fn deinit(fixture: *Fixture) void {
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

    fn hear(fixture: *Fixture) !void {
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
