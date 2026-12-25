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

const Fixture = struct {
    queue: EventQueue,
    memory: ClipboardMemory,
    window: X11Window,

    fn init(fixture: *Fixture) !void {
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
        fixture.forget();
    }

    fn deinit(fixture: *Fixture) void {
        fixture.window.deinit();
        fixture.memory.deinit(std.testing.allocator);
        fixture.queue.deinit(std.testing.allocator);
    }

    fn forget(fixture: *Fixture) void {
        while (fixture.queue.pop()) |_| {}
    }

    fn hear(fixture: *Fixture) !void {
        try fixture.window.wait(.{ .timeout_ms = 0 });
    }

    /// How many of these came.
    fn count(fixture: *Fixture, kind: std.meta.Tag(Event)) usize {
        var found: usize = 0;
        while (fixture.queue.pop()) |entry| found += @intFromBool(entry.event == kind);
        return found;
    }

    fn id(fixture: *const Fixture) u32 {
        return fixture.window.surfaces[0].?.id;
    }

    fn atom(fixture: *const Fixture, name: @import("server.zig").Atom) u32 {
        return fixture.window.server.atom(name);
    }
};

/// Kinds of what the server says.
const configured = 22;
const selection_asked = 30;
const property_changed = 28;
const message = 33;
const long = 35;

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
