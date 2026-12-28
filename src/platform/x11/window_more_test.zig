//! More of the window of X11 with a pretended server: what each desktop does in its own way, and
//! what comes while the server answers something else.

const std = @import("std");
const c = @import("libraries");
const stdx = @import("stdx");
const pretended = @import("pretended.zig");
const Connection = @import("library.zig").Connection;
const EventQueue = @import("../event.zig").EventQueue;
const Fixture = @import("window_test.zig").Fixture;
const Geometry = @import("../event.zig").Geometry;
const KeyboardLibrary = @import("library.zig").KeyboardLibrary;
const Surroundings = @import("../surroundings.zig").Surroundings;
const X11Keyboard = @import("keyboard.zig").X11Keyboard;
const X11Window = @import("window.zig").X11Window;
const known = @import("server.zig").known;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// What is asked of the server.
const create_window = 1;
const configure_window = 12;
const send_event = 25;
const change_property = 18;
const show_window = 8;
const translate = 40;
const set_focus = 42;
const shapes_major = pretended.first_major + 4;
const sleep_major = pretended.first_major + 5;

/// What the server says.
const key_down = 2;
const focus_in = 9;
const focus_out = 10;
const property_changed = 28;
const message = 33;

const pressed = 4;
const moved = 6;
const entered = 7;

const second: stdx.WindowIndex = .of(3);

const Second = struct { is_dialog: bool = false, takes: bool = true };

fn open_second(fixture: *Fixture, options: Second) !u32 {
    try fixture.window.open(second, .{
        .title = "another",
        .app_id = "gpuzi.test",
        .size = .{ .width = 90, .height = 30 },
        .dialog = options.is_dialog,
        .takes_input = options.takes,
    });
    return fixture.window.surfaces[second.index()].?.id;
}

/// The last thing that was written on a window with that name.
fn written(id: u32, name: u32) ?*const pretended.Request {
    var found: ?*const pretended.Request = null;
    for (pretended.heard_since(0)) |*request| {
        if (request.major() != change_property or request.read(u32, 4) != id) continue;
        if (request.read(u32, 8) == name) found = request;
    }
    return found;
}

fn count_since(start: usize, major: u8, id: u32) usize {
    var count: usize = 0;
    for (pretended.heard_since(start)) |request| {
        count += @intFromBool(request.major() == major and request.read(u32, 4) == id);
    }
    return count;
}

test "x11: a shortcut of the desktop does not take the focus away" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const by_grab = 1;
    pretended.say_numbers(focus_in, &.{.{ 4, fixture.id() }});
    try fixture.hear();
    fixture.forget();
    pretended.say_numbers(focus_out, &.{ .{ 4, fixture.id() }, .{ 8, by_grab } });
    try fixture.hear();
    try expect_equal(0, fixture.count(.input));
}

test "x11: with another scale each window keeps the size that it has for the app" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const dialog = try open_second(&fixture, .{ .is_dialog = true });
    fixture.forget();
    pretended.properties[0] = .{
        .window = pretended.root,
        .name = known.resource_manager,
        .bits = 8,
        .bytes = "Xft.dpi:\t192\n",
    };
    pretended.say_numbers(property_changed, &.{
        .{ 4, pretended.root }, .{ 8, known.resource_manager },
    });
    const start = pretended.heard_count();
    try fixture.hear();
    try expect_equal(1, fixture.count(.geometry));
    for (&fixture.window.surfaces) |*slot| if (slot.*) |*surface| {
        try expect_equal(240, surface.told.?.scale_120);
    };
    for ([_]u32{ fixture.id(), dialog }, [_][2]u32{ .{ 800, 600 }, .{ 180, 60 } }) |id, size| {
        const asked = for (pretended.heard_since(start)) |*request| {
            if (request.major() != configure_window or request.read(u32, 4) != id) continue;
            break request;
        } else return error.NotAsked;
        try expect_equal(size, asked.read([2]u32, 12));
    }
    // The least and the most of a dialog are what it measures.
    const hints = written(dialog, known.wm_normal_hints).?;
    try expect_equal([4]u32{ 180, 60, 180, 60 }, hints.read([4]u32, 24 + 5 * 4));
}

test "x11: a menu is drawn in its window when nobody mixes the windows" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    pretended.owner = 0;
    fixture.window.server.screen.clear_visual = 44;
    const start = pretended.heard_count();
    try fixture.window.show_popups(.main, &.{.{ .x = 5, .y = 30, .width = 40, .height = 60 }});
    for (pretended.heard_since(start)) |request| try expect(request.major() != create_window);
    try expect(fixture.window.popup_state(.main, 0) == .none);
}

test "x11: a window that is made large while it is hidden comes back large" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.window.hide_window(.main);
    fixture.window.control(.main, .{ .maximize = true });
    fixture.window.raise(.main, "");
    const states = written(fixture.id(), fixture.atom(._NET_WM_STATE)).?;
    try expect_equal(fixture.atom(._NET_WM_STATE_MAXIMIZED_VERT), states.read(u32, 24));
}

test "x11: a window that takes no input says it when it opens" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const id = try open_second(&fixture, .{ .takes = false });
    const cut = for (pretended.heard_since(0)) |request| {
        const rectangles = 1;
        if (request.major() != shapes_major or request.bytes[1] != rectangles) continue;
        if (std.mem.findScalar(u32, &request.read([4]u32, 0), id) != null) break true;
    } else false;
    try expect(cut);
}

test "x11: a window that closes lets the screen go dark" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    _ = try open_second(&fixture, .{});
    fixture.window.control(second, .{ .stay_awake = true });
    try expect_equal(1, pretended.last(sleep_major).?.read(u32, 4));
    fixture.window.close_window(second);
    try expect_equal(0, pretended.last(sleep_major).?.read(u32, 4));
}

test "x11: each window ends only what it asked for, because the server counts" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    _ = try open_second(&fixture, .{});
    const before = pretended.count_of(sleep_major);
    for ([_]bool{ true, true, false, false }) |is_on| {
        fixture.window.control(second, .{ .stay_awake = is_on });
    }
    try expect_equal(2, pretended.count_of(sleep_major) - before);
    // One that never asked for it ends nothing of the others.
    fixture.window.control(.main, .{ .stay_awake = true });
    fixture.window.close_window(second);
    try expect_equal(3, pretended.count_of(sleep_major) - before);
    try expect_equal(1, pretended.last(sleep_major).?.read(u32, 4));
}

test "x11: the desktop knows of which app a window is" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const both = "gpuzi.test\x00gpuzi.test\x00";
    const class = written(fixture.id(), known.wm_class).?;
    try std.testing.expectEqualStrings(both, class.bytes[24..][0..both.len]);
}

test "x11: a title bar that is away while the window fills the screen is not missed" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const surface = &fixture.window.surfaces[0].?;
    fixture.window.desktop.tells_frame = true;
    surface.state.has_title_bar = true;
    const nothing: [16]u8 = @splat(0);
    const name = fixture.atom(._NET_FRAME_EXTENTS);
    pretended.properties[0] = .{
        .window = surface.id,
        .name = name,
        .bits = 32,
        .bytes = &nothing,
    };
    for ([_]bool{ true, false }) |fills| {
        surface.state.is_full_screen = fills;
        pretended.say_numbers(property_changed, &.{ .{ 4, surface.id }, .{ 8, name } });
        try fixture.hear();
        try expect_equal(fills, surface.state.has_title_bar);
    }
}

test "x11: a size that the app asks for does nothing to a window that is maximized" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const surface = &fixture.window.surfaces[0].?;
    for ([_]bool{ true, false }, [_]usize{ 0, 1 }) |is_maximized, count| {
        surface.state.is_maximized = is_maximized;
        const start = pretended.heard_count();
        fixture.window.control(.main, .{ .size = .{ .width = 200, .height = 100 } });
        try expect_equal(count, count_since(start, configure_window, surface.id));
    }
}

/// The desktop says how the window is now.
fn say_states(fixture: *Fixture, states: []const u32) !void {
    const name = fixture.atom(._NET_WM_STATE);
    pretended.properties[0] = .{
        .window = fixture.id(),
        .name = name,
        .bits = 32,
        .bytes = std.mem.sliceAsBytes(states),
    };
    pretended.say_numbers(property_changed, &.{ .{ 4, fixture.id() }, .{ 8, name } });
    try fixture.hear();
}

test "x11: a size asked for while a window is as large as the screen is for when it goes back" {
    for ([_]bool{ true, false }) |is_full| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        const large = [_]u32{
            fixture.atom(._NET_WM_STATE_MAXIMIZED_VERT),
            fixture.atom(._NET_WM_STATE_MAXIMIZED_HORZ),
        };
        const full = [_]u32{fixture.atom(._NET_WM_STATE_FULLSCREEN)};
        try say_states(&fixture, if (is_full) &full else &large);
        const start = pretended.heard_count();
        for ([_]u32{ 90, 200 }) |width| {
            fixture.window.control(.main, .{ .size = .{ .width = width, .height = 100 } });
        }
        // Another change of its state is not the way back.
        try say_states(&fixture, if (is_full) &large else &full);
        try expect_equal(0, count_since(start, configure_window, fixture.id()));
        for (0..2) |_| try say_states(&fixture, &.{});
        try expect_equal(1, count_since(start, configure_window, fixture.id()));
        const asked = pretended.last(configure_window).?;
        try expect_equal([2]u32{ 200, 100 }, asked.read([2]u32, 12));
    }
}

test "x11: a size asked for before the desktop makes the window large is for when it goes back" {
    for ([_]bool{ true, false }) |is_full| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        const window = &fixture.window;
        window.control(.main, if (is_full) .{ .full_screen = true } else .{ .maximize = true });
        window.control(.main, .{ .size = .{ .width = 200, .height = 100 } });
        const states = if (is_full) [_]u32{
            fixture.atom(._NET_WM_STATE_FULLSCREEN), 0,
        } else [_]u32{
            fixture.atom(._NET_WM_STATE_MAXIMIZED_VERT),
            fixture.atom(._NET_WM_STATE_MAXIMIZED_HORZ),
        };
        try say_states(&fixture, &states);
        const start = pretended.heard_count();
        try say_states(&fixture, &.{});
        try expect_equal(1, count_since(start, configure_window, fixture.id()));
        const asked = pretended.last(configure_window).?;
        try expect_equal([2]u32{ 200, 100 }, asked.read([2]u32, 12));
    }
}

test "x11: a size asked for while a window is large and hidden is for when it is not large" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    window.hide_window(.main);
    window.control(.main, .{ .maximize = true });
    const start = pretended.heard_count();
    window.control(.main, .{ .size = .{ .width = 200, .height = 100 } });
    try expect_equal(0, count_since(start, configure_window, fixture.id()));
    window.control(.main, .{ .maximize = false });
    try expect_equal(1, count_since(start, configure_window, fixture.id()));
}

test "x11: a dialog that the app makes larger may be so large" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const id = try open_second(&fixture, .{ .is_dialog = true });
    fixture.window.control(second, .{ .size = .{ .width = 200, .height = 100 } });
    const hints = written(id, known.wm_normal_hints).?;
    try expect_equal([4]u32{ 200, 100, 200, 100 }, hints.read([4]u32, 24 + 5 * 4));
}

test "x11: what comes while the server says where a window is does not wait for more" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var closes: [32]u8 align(4) = @splat(0);
    closes[0] = message;
    closes[4..8].* = @bitCast(fixture.id());
    closes[8..12].* = @bitCast(fixture.atom(.WM_PROTOCOLS));
    closes[12..16].* = @bitCast(fixture.atom(.WM_DELETE_WINDOW));
    pretended.meanwhile = .{ .major = translate, .event = closes };
    fixture.window.surfaces[0].?.origin_is_old = true;
    // Once, because a real one would sleep after it.
    try fixture.window.hear();
    try expect_equal(1, fixture.count(.close_requested));
}

test "x11: a button that goes up while its window is hidden is not held for ever" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    fixture.window.hide_window(.main);
    fixture.window.raise(.main, "");
    try fixture.point(entered, 0, 10, 10);
    try expect_equal(null, fixture.window.pointer.held);
    fixture.forget();
    try fixture.point(pressed, 1, 10, 10);
    try expect_equal(1, fixture.presses());
    // With it still down, coming back is only that.
    var event: [80]u8 align(4) = @splat(0);
    event[0] = 35;
    event[1] = pretended.first_major;
    event[4..8].* = @bitCast(@as(u32, (event.len - 32) / 4));
    event[8..10].* = @bitCast(@as(u16, entered));
    event[24..28].* = @bitCast(fixture.id());
    event[50..52].* = @bitCast(@as(u16, 1));
    event[72] = 1 << 1;
    pretended.say(&event);
    try fixture.hear();
    try expect_equal(1, fixture.window.pointer.held);
}

test "x11: without a desktop a window takes the keyboard, and with one it is asked" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try expect_equal(1, count_since(0, set_focus, fixture.id()));
    try fixture.point(pressed, 1, 10, 10);
    try expect_equal(2, count_since(0, set_focus, fixture.id()));
    const some = [4]u8{ 1, 0, 0, 0 };
    const name = fixture.atom(._NET_SUPPORTING_WM_CHECK);
    pretended.properties[0] = .{
        .window = pretended.root,
        .name = name,
        .bits = 32,
        .bytes = &some,
    };
    pretended.say_numbers(property_changed, &.{ .{ 4, pretended.root }, .{ 8, name } });
    try fixture.hear();
    try fixture.point(pressed, 1, 10, 10);
    const id = try open_second(&fixture, .{});
    try expect_equal(2, count_since(0, set_focus, fixture.id()));
    try expect_equal(0, count_since(0, set_focus, id));
}

test "x11: the wheel of another device goes on from where it was" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const valuator = [_]u16{ 2, 11, 4, 3 } ++ @as([18]u16, @splat(0));
    // Up and down, 120 for each notch.
    const scroll = [_]u16{ 3, 6, 4, 3, 1, 0, 0, 0, 120, 0, 0, 0 };
    const classes = std.mem.asBytes(&valuator) ++ std.mem.asBytes(&scroll);
    var device: [32 + classes.len]u8 align(4) = @splat(0);
    device[0] = 35;
    device[1] = pretended.first_major;
    device[4..8].* = @bitCast(@as(u32, classes.len / 4));
    device[8..10].* = @bitCast(@as(u16, 1));
    device[16..18].* = @bitCast(@as(u16, 2));
    device[32..].* = classes.*;
    pretended.say(&device);
    // Read before the first one was looked at, as when both come together.
    var motion: [92]u8 align(4) = @splat(0);
    motion[0] = 35;
    motion[1] = pretended.first_major;
    motion[4..8].* = @bitCast(@as(u32, (motion.len - 32) / 4));
    motion[8..10].* = @bitCast(@as(u16, moved));
    motion[24..28].* = @bitCast(fixture.id());
    motion[50..52].* = @bitCast(@as(u16, 1));
    motion[80] = 1 << 3;
    motion[84..88].* = @bitCast(@as(i32, 120));
    pretended.say(&motion);
    try fixture.hear();
    var length: f32 = 0;
    while (fixture.queue.pop()) |entry| switch (entry.event) {
        .input => |input| if (input == .scrolled) {
            length += input.scrolled.y;
        },
        else => {},
    };
    try expect_equal(45, length);
}

/// The keyboard of a server that has one layout, and counts how many times it is read.
pub const Layout = struct {
    var reads: u32 = 0;

    pub const library: KeyboardLibrary = .{
        .xkb_x11_setup_xkb_extension = &set_up,
        .xkb_x11_get_core_keyboard_device_id = &device,
        .xkb_x11_keymap_new_from_device = &read,
    };

    fn set_up(
        _: *Connection,
        _: u16,
        _: u16,
        _: c_int,
        _: ?*u16,
        _: ?*u16,
        _: ?*u8,
        _: ?*u8,
    ) callconv(.c) c_int {
        return 1;
    }

    fn device(_: *Connection) callconv(.c) i32 {
        return 3;
    }

    fn read(context: *anyopaque, _: *Connection, _: i32, _: c_int) callconv(.c) ?*anyopaque {
        reads += 1;
        const names: c.xkb_rule_names = .{
            .rules = "evdev",
            .model = "pc105",
            .layout = "us",
            .variant = "",
            .options = "",
        };
        const flags = c.XKB_KEYMAP_COMPILE_NO_FLAGS;
        return @ptrCast(c.xkb_keymap_new_from_names(@ptrCast(context), &names, flags));
    }
};

test "x11: another layout is read once, before the next key" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    Layout.reads = 0;
    window.keyboard = try .init(&window.server, Layout.library, &fixture.queue, &window.around);
    try expect_equal(1, Layout.reads);
    pretended.say_numbers(focus_in, &.{.{ 4, fixture.id() }});
    const news = window.server.keyboard.event_first;
    for (0..2) |_| {
        for ([_]u8{ 0, 1, 1, 1 }) |what| {
            var event: [32]u8 = @splat(0);
            event[0..2].* = .{ news, what };
            pretended.say(&event);
        }
        var key: [32]u8 = @splat(0);
        key[0..2].* = .{ key_down, 38 };
        pretended.say(&key);
    }
    try fixture.hear();
    try expect_equal(3, Layout.reads);
}

test "x11: another keyboard does not take the wheel of the mouse away" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const pointer = &fixture.window.pointer;
    try fixture.point(entered, 0, 10, 10);
    // The pointer of the server is its device 2, and its keyboard the 3.
    pointer.device = 2;
    pointer.wheels[0] = .{ .number = 3, .axis = .y, .step = 120 };
    // One class, of the keys, which has nothing of a wheel.
    const keys = [_]u16{ 0, 2, 5, 0 };
    var event: [32 + 8]u8 align(4) = @splat(0);
    event[0] = 35;
    event[1] = pretended.first_major;
    event[4..8].* = @bitCast(@as(u32, 2));
    event[8..10].* = @bitCast(@as(u16, 1));
    event[10..12].* = @bitCast(@as(u16, 3));
    event[16..18].* = @bitCast(@as(u16, 1));
    event[32..].* = std.mem.asBytes(&keys).*;
    pretended.say(&event);
    try fixture.hear();
    try expect(pointer.wheels[0] != null);
}

test "x11: without a desktop the first window has the keyboard again after a dialog" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    _ = try open_second(&fixture, .{ .is_dialog = true });
    const before = pretended.heard_count();
    fixture.window.close_window(second);
    try expect_equal(1, count_since(before, set_focus, fixture.id()));
    // A finger is as good as the mouse.
    const touched = 18;
    const start = pretended.heard_count();
    try fixture.point(touched, 1, 10, 10);
    try expect_equal(1, count_since(start, set_focus, fixture.id()));
}

test "x11: a window that goes on moving does not keep the app from its turn" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const configured = 22;
    var step: [32]u8 align(4) = @splat(0);
    step[0] = configured;
    step[4..8].* = @bitCast(fixture.id());
    step[8..12].* = @bitCast(fixture.id());
    step[20..24].* = @bitCast([2]u16{ 400, 300 });
    pretended.say(&step);
    // Another step comes before each answer.
    pretended.meanwhile = .{ .major = translate, .event = step, .times = 20 };
    const before = pretended.count_of(translate);
    try fixture.window.hear();
    try expect(pretended.count_of(translate) - before <= 2);
}

test "x11: when the window that something is dragged from closes, the mouse is of the others" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    _ = try open_second(&fixture, .{});
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(second, .{ .text = "a card" });
    fixture.window.close_window(second);
    try expect_equal(null, fixture.window.clipboard.?.drag.going);
    fixture.forget();
    // The button went up over another program, and nobody said it.
    try fixture.point(entered, 0, 20, 20);
    try fixture.point(pressed, 1, 20, 20);
    try expect_equal(1, fixture.presses());
}

test "x11: a finger in a window that closes does not end all the fingers" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const touch_begin = 18;
    const id = try open_second(&fixture, .{});
    try fixture.point_in(id, touch_begin, 1, 10, 10);
    // As the runtime does.
    fixture.queue.forget_window(second);
    fixture.window.close_window(second);
    fixture.forget();
    // The server gives another number to each finger.
    try fixture.point(touch_begin, 2, 20, 20);
    try expect_equal(1, fixture.fingers());
}

test "x11: a finger that goes up while something is dragged with the mouse has ended" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const touch_begin = 18;
    const touch_end = 20;
    try fixture.point(touch_begin, 1, 10, 10);
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(.main, .{ .text = "a card" });
    try fixture.point(touch_end, 1, 10, 10);
    fixture.forget();
    try fixture.point(touch_begin, 2, 20, 20);
    try expect_equal(1, fixture.fingers());
}

test "x11: a copy is not lost for one of another program that was before it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const lost = 29;
    fixture.window.pointer.time = 5;
    const access = fixture.window.clipboard_access();
    try access.write(.clipboard, "first");
    // Another program copied something at 6, and this one something else at 7, before it heard it.
    fixture.window.pointer.time = 7;
    try access.write(.clipboard, "second");
    for ([_]u32{ 6, 8 }) |time| {
        pretended.say_numbers(lost, &.{
            .{ 4, time }, .{ 8, fixture.id() }, .{ 12, fixture.atom(.CLIPBOARD) },
        });
        try fixture.hear();
        const has_it = fixture.window.clipboard.?.own.get(.clipboard) != null;
        try expect_equal(time < 7, has_it);
    }
}

/// This program and another one copy at random moments, and this one hears late of the other.
fn copy_in_turns(prng: *stdx.Prng) !void {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const lost = 29;
    const another = 7777;
    const steps = 40;
    const access = fixture.window.clipboard_access();
    // The time of the server starts again after 49 days.
    var time: u32 = std.math.maxInt(u32) - prng.below(60);
    pretended.owner = another;
    var is_ours = false;
    // When the other one copied, as this one has not heard yet.
    var late: [steps]u32 = undefined;
    var late_count: usize = 0;
    for (0..steps) |_| {
        time +%= 1 + prng.below(3);
        switch (prng.below(3)) {
            0 => {
                pretended.owner = null;
                fixture.window.pointer.time = time;
                try access.write(.clipboard, "ours");
                is_ours = true;
            },
            1 => {
                pretended.owner = another;
                // Only who had it is told.
                late[late_count] = time;
                late_count += @intFromBool(is_ours);
                is_ours = false;
            },
            else => {
                for (late[0..late_count]) |when| pretended.say_numbers(lost, &.{
                    .{ 4, when }, .{ 8, fixture.id() }, .{ 12, fixture.atom(.CLIPBOARD) },
                });
                late_count = 0;
                try fixture.hear();
            },
        }
        if (late_count > 0) continue;
        const has_it = fixture.window.clipboard.?.own.get(.clipboard) != null;
        try expect_equal(is_ours, has_it);
        pretended.forget();
    }
}

test "x11: this program has what was copied when the server says so, whoever copies meanwhile" {
    for (0..200) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        try copy_in_turns(&prng);
    }
}

test "x11: the keyboard goes back to who had it, also from a window that is hidden" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const id = try open_second(&fixture, .{});
    const third: stdx.WindowIndex = .of(4);
    try fixture.window.open(third, .{
        .title = "one more",
        .app_id = "gpuzi.test",
        .size = .{ .width = 90, .height = 30 },
    });
    var start = pretended.heard_count();
    fixture.window.hide_window(third);
    try expect_equal(1, count_since(start, set_focus, id));
    try expect_equal(0, count_since(start, set_focus, fixture.id()));
    // It is not the one that has it now, so nothing moves.
    fixture.window.raise(third, "");
    try fixture.hear();
    start = pretended.heard_count();
    fixture.window.close_window(second);
    try expect_equal(0, count_since(start, set_focus, fixture.id()));
}

test "x11: the first window waits for what the app wants, which may be to start hidden" {
    for ([_]bool{ false, true }) |is_hidden| {
        var queue: EventQueue = try .init(std.testing.allocator, 64);
        defer queue.deinit(std.testing.allocator);
        var window: X11Window = undefined;
        try window.init_with(&queue, .{
            .title = "of the tray",
            .app_id = "gpuzi.test",
            .size = .{ .width = 400, .height = 300 },
        }, .{ .server = pretended.start() });
        defer window.deinit();
        try expect_equal(0, pretended.count_of(show_window));
        if (is_hidden) window.hide_window(.main);
        for (0..3) |_| try window.wait(.{ .timeout_ms = 0 });
        try expect_equal(is_hidden, pretended.count_of(show_window) == 0);
        window.raise(.main, "");
        try window.wait(.{ .timeout_ms = 0 });
        try expect_equal(1, pretended.count_of(show_window));
    }
}

test "x11: a finger moves a window and pulls its edges, which no desktop does with it" {
    const touch_begin = 18;
    const touch_update = 19;
    const touch_end = 20;
    const Case = struct { command: stdx.WindowCommand, flags: u32, wanted: [4]i32 };
    // The bits say which of the four numbers count, and that they are of the window itself.
    for ([_]Case{
        .{ .command = .move, .flags = 0b0011, .wanted = .{ 30, 40, 400, 300 } },
        .{ .command = .{ .pull = .bottom_right }, .flags = 0b1100, .wanted = .{ 0, 0, 430, 340 } },
        .{ .command = .{ .pull = .left }, .flags = 0b0101, .wanted = .{ 30, 0, 370, 300 } },
        .{ .command = .{ .pull = .top }, .flags = 0b1010, .wanted = .{ 0, 40, 400, 260 } },
    }) |case| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        try fixture.point(touch_begin, 7, 10, 10);
        fixture.forget();
        fixture.window.control(.main, case.command);
        try expect(fixture.queue.pop().?.event.input == .finger_cancelled);
        try fixture.point(touch_update, 7, 40, 50);
        const asked = pretended.last(send_event).?;
        try expect_equal(fixture.atom(._NET_MOVERESIZE_WINDOW), asked.read(u32, 20));
        const static_from_app = 10 | 1 << 12;
        try expect_equal(case.flags << 8 | static_from_app, asked.read(u32, 24));
        try expect_equal(case.wanted, asked.read([4]i32, 28));
        // What the finger does now is not of the app, and the next one is.
        try fixture.point(touch_end, 7, 40, 50);
        try expect_equal(null, fixture.queue.pop());
        const start = pretended.heard_count();
        try fixture.point(touch_begin, 8, 10, 10);
        try fixture.point(touch_update, 8, 60, 60);
        try expect_equal(1, fixture.fingers());
        for (pretended.heard_since(start)) |*request| {
            try expect(request.major() != send_event);
        }
    }
}

test "x11: a finger makes a window no smaller than it may be, and does not move a large one" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    window.control(.main, .{ .size_min = .{ .width = 300, .height = 200 } });
    try fixture.point(18, 7, 10, 10);
    window.control(.main, .{ .pull = .top_left });
    try fixture.point(19, 7, 900, 900);
    const asked = pretended.last(send_event).?;
    try expect_equal([4]i32{ 100, 100, 300, 200 }, asked.read([4]i32, 28));
    try fixture.point(20, 7, 900, 900);
    try say_states(&fixture, &.{fixture.atom(._NET_WM_STATE_FULLSCREEN)});
    const start = pretended.heard_count();
    try fixture.point(18, 8, 10, 10);
    window.control(.main, .move);
    try fixture.point(19, 8, 60, 60);
    for (pretended.heard_since(start)) |*request| try expect(request.major() != send_event);
}

test "x11: a window that the desktop minimized takes no frames until it is back" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    try say_states(&fixture, &.{fixture.atom(._NET_WM_STATE_HIDDEN)});
    try expect(last_geometry(&fixture).?.state.is_hidden);
    try expect(!window.takes_frames(.main));
    // The app may hide it too, and bring it back while it is minimized.
    window.hide_window(.main);
    window.raise(.main, "");
    try expect(window.takes_frames(.main));
    try expect(!last_geometry(&fixture).?.state.is_hidden);
    try say_states(&fixture, &.{fixture.atom(._NET_WM_STATE_HIDDEN)});
    try expect(!window.takes_frames(.main));
    fixture.forget();
    // The news asks the loop for a frame, so it is drawn at once.
    try say_states(&fixture, &.{});
    try expect(window.takes_frames(.main));
    try expect(!last_geometry(&fixture).?.state.is_hidden);
}

fn last_geometry(fixture: *Fixture) ?Geometry {
    var found: ?Geometry = null;
    while (fixture.queue.pop()) |entry| {
        if (entry.event == .geometry) found = entry.event.geometry;
    }
    return found;
}
