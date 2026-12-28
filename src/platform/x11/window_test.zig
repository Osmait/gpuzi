//! The window of X11 with a pretended server: what it hears, what it answers and what it sends.

const std = @import("std");
const stdx = @import("stdx");
const pretended = @import("pretended.zig");
const ClipboardMemory = @import("../clipboard.zig").ClipboardMemory;
const Event = @import("../event.zig").Event;
const EventQueue = @import("../event.zig").EventQueue;
const PopupBox = @import("../popups.zig").Box;
const X11Window = @import("window.zig").X11Window;

/// Three pieces and a bit, as the server of the test takes them.
const text_max = 256 << 10;

pub const Fixture = struct {
    queue: EventQueue,
    memory: ClipboardMemory,
    window: X11Window,

    pub fn init(fixture: *Fixture) !void {
        const gpa = std.testing.allocator;
        fixture.queue = try .init(gpa, 64);
        errdefer fixture.queue.deinit(gpa);
        fixture.memory = try .init(gpa, .{ .text_bytes_max = text_max, .drop_bytes_max = 4096 });
        errdefer fixture.memory.deinit(gpa);
        try fixture.window.init_with(&fixture.queue, .{
            .title = "a test",
            .app_id = "gpuzi.test",
            .size = .{ .width = 400, .height = 300 },
            .clipboard = &fixture.memory,
        }, .{ .server = pretended.start() });
        try fixture.hear();
        fixture.forget();
    }

    pub fn deinit(fixture: *Fixture) void {
        fixture.window.deinit();
        fixture.memory.deinit(std.testing.allocator);
        fixture.queue.deinit(std.testing.allocator);
    }

    pub fn forget(fixture: *Fixture) void {
        while (fixture.queue.pop()) |_| {}
    }

    pub fn hear(fixture: *Fixture) !void {
        try fixture.window.wait(.{ .timeout_ms = 0 });
    }

    /// How many of these came.
    pub fn count(fixture: *Fixture, kind: std.meta.Tag(Event)) usize {
        var found: usize = 0;
        while (fixture.queue.pop()) |entry| found += @intFromBool(entry.event == kind);
        return found;
    }

    /// How many times the app heard that a finger came down.
    pub fn fingers(fixture: *Fixture) usize {
        var found: usize = 0;
        while (fixture.queue.pop()) |entry| switch (entry.event) {
            .input => |input| found += @intFromBool(input == .finger_pressed),
            else => {},
        };
        return found;
    }

    /// How many times the app heard that a button went down.
    pub fn presses(fixture: *Fixture) usize {
        var found: usize = 0;
        while (fixture.queue.pop()) |entry| switch (entry.event) {
            .input => |input| found += @intFromBool(input == .button_pressed),
            else => {},
        };
        return found;
    }

    /// The mouse did something over the window, at this pixel of it and of the screen.
    pub fn point(fixture: *Fixture, kind: u16, button: u32, x: u32, y: u32) !void {
        try fixture.point_in(fixture.id(), kind, button, x, y);
    }

    /// The same over any window.
    pub fn point_in(
        fixture: *Fixture,
        window: u32,
        kind: u16,
        button: u32,
        x: u32,
        y: u32,
    ) !void {
        var event: [80]u8 align(4) = @splat(0);
        event[0] = long;
        event[1] = pretended.first_major;
        event[4..8].* = @bitCast(@as(u32, (event.len - 32) / 4));
        event[8..10].* = @bitCast(kind);
        for ([_]struct { u8, u32 }{
            .{ 12, 100 },     .{ 16, button },  .{ 24, window },  .{ 32, x << 16 },
            .{ 36, y << 16 }, .{ 40, x << 16 }, .{ 44, y << 16 },
        }) |each| event[each[0]..][0..4].* = @bitCast(each[1]);
        pretended.say(&event);
        try fixture.hear();
    }

    /// What another program that takes what is dragged says to this one.
    pub fn answer_drag(fixture: *Fixture, name: @import("server.zig").Atom) !void {
        pretended.say_numbers(message, &.{
            .{ 4, fixture.id() }, .{ 8, fixture.atom(name) }, .{ 12, pretended.under }, .{ 16, 1 },
        });
        try fixture.hear();
    }

    pub fn id(fixture: *const Fixture) u32 {
        return fixture.window.surfaces[0].?.id;
    }

    pub fn atom(fixture: *const Fixture, name: @import("server.zig").Atom) u32 {
        return fixture.window.server.atom(name);
    }
};

/// Kinds of what the server says.
const configured = 22;
const selection_asked = 30;
const property_changed = 28;
const message = 33;
const long = 35;

/// Kinds of what the mouse does.
const pressed = 4;
const released = 5;
const moved = 6;
const entered = 7;

test "x11: a window says what it is before it is shown" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const id = fixture.id();
    var is_shown = false;
    var names: usize = 0;
    for (pretended.heard_since(0)) |request| {
        const change_property = 18;
        const map_window = 8;
        if (request.major() == map_window) is_shown = true;
        if (request.major() != change_property or request.read(u32, 4) != id) continue;
        try std.testing.expect(!is_shown);
        const property = request.read(u32, 8);
        if (property == fixture.atom(.WM_PROTOCOLS)) names += 1;
        if (property == fixture.atom(._NET_WM_NAME)) names += 1;
        if (property == fixture.atom(.XdndAware)) names += 1;
    }
    try std.testing.expect(is_shown);
    try std.testing.expectEqual(3, names);
    try std.testing.expectEqualStrings("x11:", fixture.window.name_of(.main)[0..4]);
    try std.testing.expectEqual(400, fixture.window.geometry_of(.main).size.width);
}

test "x11: a window that is hidden leaves the desktop, and comes back as it was" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    const id = fixture.id();
    const start = pretended.heard_count();
    for (0..2) |_| window.hide_window(.main);
    try std.testing.expect(!window.takes_frames(.main));
    try std.testing.expectEqual(1, fixture.count(.frame_taken));
    const unmap_window = 10;
    const send_event = 25;
    var hidden: usize = 0;
    var said: usize = 0;
    for (pretended.heard_since(start)) |request| {
        if (request.major() == unmap_window and request.read(u32, 4) == id) hidden += 1;
        // From here on the bytes are the ones of the event: which one it is, and of what window.
        if (request.major() != send_event or request.bytes[12] != 18) continue;
        try std.testing.expectEqual(window.server.screen.root, request.read(u32, 4));
        try std.testing.expectEqual(id, request.read(u32, 20));
        said += 1;
    }
    try std.testing.expectEqual(.{ 1, 1 }, .{ hidden, said });
    window.control(.main, .{ .full_screen = true });
    // The desktop takes away what it said of the window. That is not about the one that comes back.
    pretended.say_numbers(28, &.{ .{ 4, id }, .{ 8, fixture.atom(._NET_WM_STATE) } });
    try fixture.hear();
    const before = pretended.heard_count();
    window.raise(.main, "");
    try std.testing.expect(window.takes_frames(.main));
    try std.testing.expect(fixture.count(.geometry) > 0);
    // How it wants to be goes before it is shown, and the focus after.
    var order: [3]u8 = undefined;
    var count: usize = 0;
    for (pretended.heard_since(before)) |request| {
        const change_property = 18;
        const map_window = 8;
        const is_of_it = switch (request.major()) {
            change_property => request.read(u32, 8) == fixture.atom(._NET_WM_STATE) and
                request.read(u32, 24) == fixture.atom(._NET_WM_STATE_FULLSCREEN),
            map_window => request.read(u32, 4) == id,
            send_event => request.read(u32, 20) == fixture.atom(._NET_ACTIVE_WINDOW),
            else => false,
        };
        if (!is_of_it) continue;
        order[count] = request.major();
        count += 1;
    }
    try std.testing.expectEqualSlices(u8, &.{ 18, 8, 25 }, order[0..count]);
}

test "x11: the popups of another window are of it, and go with it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    // Somebody mixes the windows, and there is a kind of them that is seen through.
    pretended.owner = 5;
    window.server.screen.clear_visual = 44;
    const which: stdx.WindowIndex = .of(3);
    try window.open(which, .{
        .title = "a menu",
        .app_id = "gpuzi.test",
        .size = .{ .width = 90, .height = 30 },
    });
    const start = pretended.heard_count();
    const box: PopupBox = .{ .x = 5, .y = 30, .width = 40, .height = 60 };
    try window.show_popups(which, &.{box});
    try std.testing.expect(window.popup_state(.main, 0) == .none);
    const id: u32 = @intCast(@intFromPtr(window.popup_state(which, 0).ready));
    const known = @import("server.zig").known;
    var parent: ?u32 = null;
    for (pretended.heard_since(start)) |request| {
        const change_property = 18;
        if (request.major() != change_property or request.read(u32, 4) != id) continue;
        if (request.read(u32, 8) == known.wm_transient_for) parent = request.read(u32, 24);
    }
    try std.testing.expectEqual(window.surfaces[3].?.id, parent);
    const before = pretended.heard_count();
    window.close_window(which);
    const destroy_window = 4;
    const is_gone = for (pretended.heard_since(before)) |request| {
        if (request.major() == destroy_window and request.read(u32, 4) == id) break true;
    } else false;
    try std.testing.expect(is_gone);
}

test "x11: a popup that would pass the end of its screen is moved into it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    pretended.owner = 5;
    window.server.screen.clear_visual = 44;
    const surface = &window.surfaces[0].?;
    window.screens.places[0] = .{ 0, 0, 1000, 700 };
    window.screens.places[1] = .{ 1000, 100, 800, 600 };
    const Try = struct { [2]i32, ?u8, PopupBox, [2]i32 };
    for ([_]Try{
        // Where it fits it stays where it was asked for.
        .{ .{ 200, 440 }, 0, .{ .x = 20, .y = 30, .width = 180, .height = 198 }, .{ 220, 470 } },
        .{ .{ 200, 440 }, 0, .{ .x = 20, .y = 293, .width = 180, .height = 198 }, .{ 220, 502 } },
        .{ .{ 900, 440 }, 0, .{ .x = 20, .y = 0, .width = 180, .height = 198 }, .{ 820, 440 } },
        .{ .{ 5, 5 }, 0, .{ .x = -20, .y = -30, .width = 180, .height = 198 }, .{ 0, 0 } },
        // The end of a second screen is not where the first one ends.
        .{ .{ 1600, 400 }, 1, .{ .x = 90, .y = 200, .width = 180, .height = 198 }, .{ 1620, 502 } },
        // Of one that is too large the start is seen.
        .{ .{ 1600, 400 }, 1, .{ .x = 0, .y = 0, .width = 100, .height = 900 }, .{ 1600, 100 } },
        // Out of all the screens there is nowhere to move it.
        .{ .{ 5000, 400 }, null, .{ .x = 5, .y = 6, .width = 100, .height = 90 }, .{ 5005, 406 } },
    }) |each| {
        surface.origin = each[0];
        surface.state.display = each[1];
        const before = pretended.heard_count();
        try window.show_popups(.main, &.{each[2]});
        const configure_window = 12;
        const placed = for (pretended.heard_since(before)) |*request| {
            const position_and_size = 15;
            if (request.major() != configure_window) continue;
            if (request.read(u16, 8) == position_and_size) break request;
        } else return error.NotPlaced;
        try std.testing.expectEqual(each[3], placed.read([2]i32, 12));
        // Moved and never cut.
        const size = [2]u32{ @intFromFloat(each[2].width), @intFromFloat(each[2].height) };
        try std.testing.expectEqual(size, placed.read([2]u32, 20));
        try window.show_popups(.main, &.{});
    }
}

test "x11: what a window took before it closed is not taken by the next one" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    const which: stdx.WindowIndex = .of(1);
    const options: X11Window.WindowOptions = .{
        .title = "files",
        .app_id = "gpuzi.test",
        .size = .{ .width = 90, .height = 30 },
    };
    const drag = &window.clipboard.?.drag;
    for ([_]bool{ true, false }) |is_first| {
        try window.open(which, options);
        // It left and came back before the app heard of it, or it is of another window.
        if (is_first) drag.accept(which, .files);
        for (0..2) |_| {
            const list = fixture.atom(.@"text/uri-list");
            pretended.say_numbers(message, &.{
                .{ 4, window.surfaces[1].?.id }, .{ 8, fixture.atom(.XdndEnter) },
                .{ 12, 9000 },                   .{ 16, 5 << 24 },
                .{ 20, list },
            });
            try fixture.hear();
            const wanted: ?stdx.DropKind = if (is_first) .files else null;
            try std.testing.expectEqual(wanted, drag.coming.?.accepted);
        }
        window.close_window(which);
    }
}

test "x11: after something is dragged and let go in its window, the mouse goes on" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(.main, .{ .text = "a card" });
    fixture.forget();
    try fixture.point(moved, 0, 90, 90);
    try fixture.point(released, 1, 90, 90);
    try std.testing.expectEqual(null, fixture.window.clipboard.?.drag.going);
    fixture.forget();
    // Nobody says that it entered, because for the server it was always there.
    try fixture.point(pressed, 1, 90, 90);
    try std.testing.expectEqual(1, fixture.presses());
}

test "x11: what is dragged is let go by the button that began it, and by no wheel" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    pretended.under = 9000;
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(.main, .{ .text = "a card" });
    try fixture.answer_drag(.XdndStatus);
    // The four wheels, and the button to the right.
    for ([_]u32{ 4, 5, 6, 7, 3 }) |button| {
        try fixture.point(pressed, button, 500, 500);
        try fixture.point(released, button, 500, 500);
        try std.testing.expect(fixture.window.clipboard.?.drag.has_pointer());
    }
    try fixture.point(released, 1, 500, 500);
    try std.testing.expect(!fixture.window.clipboard.?.drag.has_pointer());
}

test "x11: what is dragged over a program that hangs still goes to the next one" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    pretended.under = 9000;
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(.main, .{ .text = "a card" });
    // That one never answers, and the pointer goes on to another window.
    const start = pretended.heard_count();
    pretended.under = 9500;
    for (0..20) |step| try fixture.point(moved, 0, 500 + @as(u32, @intCast(step)), 500);
    const send_event = 25;
    var told: [2]u32 = @splat(0);
    for (pretended.heard_since(start)) |request| {
        if (request.major() != send_event) continue;
        const kind = request.read(u32, 20);
        told[0] += @intFromBool(kind == fixture.atom(.XdndEnter));
        told[1] += @intFromBool(kind == fixture.atom(.XdndPosition));
    }
    // It enters, and hears of one place until it answers.
    try std.testing.expectEqual([2]u32{ 1, 1 }, told);
}

test "x11: what is let go over a slow program is given once, and the app hears the mouse" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    pretended.under = 9000;
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(.main, .{ .text = "a card" });
    try fixture.answer_drag(.XdndStatus);
    const before = pretended.heard_count();
    try fixture.point(released, 1, 500, 500);
    fixture.forget();
    // It asks the person something, and the person comes back to the app meanwhile.
    for (0..3) |_| {
        try fixture.point(pressed, 1, 20, 20);
        try fixture.point(released, 1, 20, 20);
    }
    try std.testing.expectEqual(3, fixture.presses());
    const send_event = 25;
    var drops: u32 = 0;
    for (pretended.heard_since(before)) |request| {
        if (request.major() != send_event) continue;
        drops += @intFromBool(request.read(u32, 20) == fixture.atom(.XdndDrop));
    }
    try std.testing.expectEqual(1, drops);
    try fixture.answer_drag(.XdndFinished);
    try std.testing.expectEqual(null, fixture.window.clipboard.?.drag.going);
}

test "x11: a new size is told once, however many steps it had" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const id = fixture.id();
    for ([_]u32{ 410, 450, 500 }) |width| {
        const size = width | 320 << 16;
        pretended.say_numbers(configured, &.{ .{ 4, id }, .{ 8, id }, .{ 20, size } });
    }
    try fixture.hear();
    const news = fixture.queue.pop().?.event.geometry;
    try std.testing.expectEqual(stdx.Size{ .width = 500, .height = 320 }, news.size);
    try std.testing.expectEqual(0, fixture.count(.geometry));
    try fixture.hear();
    try std.testing.expectEqual(0, fixture.count(.geometry));
}

test "x11: only the frame that was announced last is taken" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const nothing: stdx.Size = .{ .width = 0, .height = 0 };
    try fixture.window.prepare_commit(.main, nothing);
    try fixture.window.prepare_commit(.main, nothing);
    try std.testing.expectEqual(2, pretended.last(pretended.frames_major).?.read(u32, 8));
    for ([_]u32{ 1, 2 }, [_]usize{ 0, 1 }) |serial, taken| {
        var event: [40]u8 align(4) = @splat(0);
        event[0] = long;
        event[1] = pretended.frames_major;
        const complete = 1;
        event[8] = complete;
        const of_message = 1;
        event[10] = of_message;
        event[16..20].* = @bitCast(fixture.id());
        event[20..24].* = @bitCast(serial);
        pretended.say(&event);
        try fixture.hear();
        try std.testing.expectEqual(taken, fixture.count(.frame_taken));
    }
}

test "x11: the desktop asks to close, and whether the app is alive" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const protocols = fixture.atom(.WM_PROTOCOLS);
    const id = fixture.id();
    const send_event = 25;
    pretended.say_numbers(message, &.{
        .{ 4, id },
        .{ 8, protocols },
        .{ 12, fixture.atom(._NET_WM_PING) },
        .{ 16, 77 },
        .{ 20, id },
    });
    try fixture.hear();
    try std.testing.expectEqual(0, fixture.count(.close_requested));
    const answer = pretended.last(send_event).?;
    try std.testing.expectEqual(pretended.root, answer.read(u32, 4));
    try std.testing.expectEqual(77, answer.read(u32, 12 + 16));
    pretended.say_numbers(message, &.{
        .{ 4, id }, .{ 8, protocols }, .{ 12, fixture.atom(.WM_DELETE_WINDOW) },
    });
    try fixture.hear();
    try std.testing.expectEqual(1, fixture.count(.close_requested));
}

test "x11: what is long is given in pieces, each one when the last was taken" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.window.pointer.time = 5;
    const text = try std.testing.allocator.alloc(u8, text_max);
    defer std.testing.allocator.free(text);
    @memset(text, 'g');
    try fixture.window.clipboard_access().write(.clipboard, text);
    const other = 9000;
    const property = 9001;
    pretended.say_numbers(selection_asked, &.{
        .{ 4, 5 },                         .{ 8, fixture.id() },                .{ 12, other },
        .{ 16, fixture.atom(.CLIPBOARD) }, .{ 20, fixture.atom(.UTF8_STRING) }, .{ 24, property },
    });
    try fixture.hear();
    const change_property = 18;
    const begin = pretended.last(change_property).?;
    try std.testing.expectEqual(fixture.atom(.INCR), begin.read(u32, 12));
    var given: usize = 0;
    var pieces: usize = 0;
    while (true) : (pieces += 1) {
        const before = pretended.heard_count();
        const deleted = 1;
        pretended.say_numbers(property_changed, &.{
            .{ 4, other }, .{ 8, property }, .{ 16, deleted },
        });
        try fixture.hear();
        const piece = pretended.heard_since(before)[0];
        try std.testing.expectEqual(change_property, piece.major());
        const size = piece.read(u32, 20);
        if (size == 0) break;
        given += size;
    }
    try std.testing.expectEqual(text.len, given);
    try std.testing.expect(pieces > 1);
}

test "x11: who asks again for what is long begins again, and gets each piece once" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.window.pointer.time = 5;
    const text = try std.testing.allocator.alloc(u8, text_max);
    defer std.testing.allocator.free(text);
    for (text, 0..) |*letter, index| letter.* = 'a' + @as(u8, @intCast(index >> 14));
    try fixture.window.clipboard_access().write(.clipboard, text);
    const other = 9000;
    const property = 9001;
    const deleted = 1;
    // It gives up after a piece, and asks for all of it once more in the same place.
    for (0..2) |_| {
        pretended.say_numbers(selection_asked, &.{
            .{ 4, 5 },                           .{ 8, fixture.id() },
            .{ 12, other },                      .{ 16, fixture.atom(.CLIPBOARD) },
            .{ 20, fixture.atom(.UTF8_STRING) }, .{ 24, property },
        });
        try fixture.hear();
        const before = pretended.heard_count();
        pretended.say_numbers(property_changed, &.{
            .{ 4, other }, .{ 8, property }, .{ 16, deleted },
        });
        try fixture.hear();
        const change_property = 18;
        var pieces: u32 = 0;
        for (pretended.heard_since(before)) |request| {
            if (request.major() != change_property) continue;
            pieces += 1;
            try std.testing.expectEqual('a', request.bytes[24]);
        }
        try std.testing.expectEqual(1, pieces);
    }
}

test "x11: a piece that somebody else took is not the end of a text" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    const own = window.clipboard.?.window;
    const property = fixture.atom(.GPUZI_TRANSFER);
    pretended.owner = 9000;
    try std.testing.expect(window.clipboard_access().read(.clipboard));
    const reading = &window.clipboard.?.reading.?;
    reading.step = .bytes;
    reading.part.in_pieces = true;
    // The server says that it is there, and it is gone when it is asked for.
    pretended.say_numbers(property_changed, &.{ .{ 4, own }, .{ 8, property } });
    try fixture.hear();
    try std.testing.expect(window.clipboard.?.reading != null);
}

test "x11: what another program copied later stays" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.window.pointer.time = 5;
    pretended.owner = 9000;
    const access = fixture.window.clipboard_access();
    try std.testing.expectError(error.NotAvailable, access.write(.clipboard, "late"));
    try std.testing.expectEqual(null, fixture.window.clipboard.?.own.get(.clipboard));
}

test "x11: a server that ends is an error with a name" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    pretended.end();
    try std.testing.expectError(error.ConnectionLost, fixture.hear());
}

test "x11: how long a text may be says nothing of how many names it has" {
    var queue: EventQueue = try .init(std.testing.allocator, 64);
    defer queue.deinit(std.testing.allocator);
    var memory: ClipboardMemory = try .init(std.testing.allocator, .{ .text_bytes_max = 32 });
    defer memory.deinit(std.testing.allocator);
    var window: X11Window = undefined;
    try window.init_with(&queue, .{
        .title = "a test",
        .app_id = "gpuzi.test",
        .size = .{ .width = 400, .height = 300 },
        .clipboard = &memory,
    }, .{ .server = pretended.start() });
    defer window.deinit();
    while (queue.pop()) |_| {}
    const own = window.clipboard.?.window;
    const transfer = window.server.atom(.GPUZI_TRANSFER);
    const selection_notify = 31;
    pretended.owner = 9000;
    var names: [12]u32 = @splat(77);
    names[11] = window.server.atom(.UTF8_STRING);
    for ([_][]const u8{ std.mem.sliceAsBytes(&names), "short" }, [_]u8{ 32, 8 }) |bytes, bits| {
        if (bits == 32) try std.testing.expect(window.clipboard_access().read(.clipboard));
        pretended.properties[0] = .{
            .window = own,
            .name = transfer,
            .bits = bits,
            .bytes = bytes,
        };
        const target = window.server.atom(if (bits == 32) .TARGETS else .UTF8_STRING);
        pretended.say_numbers(selection_notify, &.{
            .{ 8, own },     .{ 12, window.server.atom(.CLIPBOARD) },
            .{ 16, target }, .{ 20, transfer },
        });
        try window.wait(.{ .timeout_ms = 0 });
    }
    const answer = while (queue.pop()) |entry| {
        if (entry.event == .clipboard) break entry.event.clipboard;
    } else return error.NotAnswered;
    try std.testing.expect(answer.result == .text);
    try std.testing.expectEqualStrings("short", answer.result.text);
}

test "x11: the old name of a text is given and taken" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.window.pointer.time = 5;
    const access = fixture.window.clipboard_access();
    try access.write(.clipboard, "plain");
    const old = fixture.atom(.STRING);
    pretended.say_numbers(selection_asked, &.{
        .{ 4, 5 },                         .{ 8, fixture.id() }, .{ 12, 9000 },
        .{ 16, fixture.atom(.CLIPBOARD) }, .{ 20, old },         .{ 24, 9001 },
    });
    try fixture.hear();
    const send_event = 25;
    // The event starts at 12, and says at 20 where the text is. Zero is for none.
    try std.testing.expectEqual(9001, pretended.last(send_event).?.read(u32, 32));
}
