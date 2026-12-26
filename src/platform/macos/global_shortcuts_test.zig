//! Asks for shortcuts of a keyboard that is made here, so no key of this Mac is taken. A press
//! comes as the system tells it, from this program to itself.

const std = @import("std");
const stdx = @import("stdx");
const cf = @import("core_foundation.zig");
const Calls = @import("global_shortcuts.zig").Calls;
const DesktopNews = @import("../desktop.zig").DesktopNews;
const EventQueue = @import("../event.zig").EventQueue;
const Id = objc.Id;
const MacDesktop = @import("desktop.zig").MacDesktop;
const MacWindow = @import("window.zig").MacWindow;
const Place = @import("global_shortcuts.zig").Place;
const Taken = @import("global_shortcuts.zig").Taken;
const objc = stdx.objc;
const send = objc.send;
const is_in = @import("global_shortcuts.zig").is_in;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

/// Who has which key. One test runs at a time.
const Keyboard = struct {
    const Key = struct { code: u16, number: u32, is_held: bool = true };
    var keys: [32]Key = undefined;
    var count: u32 = 0;
    /// The one that another app has.
    var elsewhere: ?u16 = null;
    /// Each letter is this many keys farther, as with another layout.
    var moved: u16 = 0;

    /// Hearing a press is the one of the system: it takes nothing.
    const calls: Calls = .{ .find = &find, .take = &take, .let_go = &let_go };

    fn start() void {
        count = 0;
        elsewhere = null;
        moved = 0;
    }

    fn find(stroke: stdx.Stroke) ?Place {
        const number = @backingInt(stroke.symbol);
        if (number > 'z') return null;
        return .{ .code = @intCast(number + moved), .held = stroke.modifiers };
    }

    fn take(place: Place, number: u32, _: ?cf.Ref) ?Taken {
        if (elsewhere == place.code) return null;
        for (keys[0..count]) |key| stdx.assert(!key.is_held or key.code != place.code);
        keys[count] = .{ .code = place.code, .number = number };
        count += 1;
        return @ptrFromInt(count);
    }

    fn let_go(taken: Taken) void {
        const key = &keys[@intFromPtr(taken) - 1];
        stdx.assert(key.is_held);
        key.is_held = false;
    }

    fn held_count() u32 {
        var held: u32 = 0;
        for (keys[0..count]) |key| held += @intFromBool(key.is_held);
        return held;
    }
};

extern fn CreateEvent(?*anyopaque, u32, u32, f64, u32, *?*anyopaque) callconv(.c) i32;
extern fn SetEventParameter(*anyopaque, u32, u32, usize, *const anyopaque) callconv(.c) i32;
extern fn SendEventToEventTarget(*anyopaque, *anyopaque) callconv(.c) i32;
extern fn ReleaseEvent(*anyopaque) callconv(.c) void;
extern fn GetEventDispatcherTarget() callconv(.c) *anyopaque;
extern fn GetMainEventQueue() callconv(.c) *anyopaque;
extern fn PostEventToQueue(*anyopaque, *anyopaque, i16) callconv(.c) i32;

fn code_of(comptime name: *const [4]u8) u32 {
    return std.mem.readInt(u32, name, .big);
}

/// As the system does when the keys of this number go down. Whether somebody heard it.
fn press(number: u32) !bool {
    const event = try make_press(number);
    defer ReleaseEvent(event);
    return SendEventToEventTarget(event, GetEventDispatcherTarget()) == 0;
}

fn make_press(number: u32) !*anyopaque {
    var made: ?*anyopaque = null;
    try expect_equal(0, CreateEvent(null, code_of("keyb"), 5, 0, 0, &made));
    const event = made.?;
    errdefer ReleaseEvent(event);
    const id = extern struct { signature: u32, number: u32 }{
        .signature = code_of("gpzi"),
        .number = number,
    };
    const size = @sizeOf(@TypeOf(id));
    try expect_equal(0, SetEventParameter(event, code_of("----"), code_of("hkid"), size, &id));
    return event;
}

const Case = struct {
    pool: objc.Pool,
    queue: EventQueue,
    desktop: MacDesktop,

    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.pool = .start();
        errdefer case.pool.end();
        case.queue = try .init(allocator, EventQueue.events_min + 1);
        errdefer case.queue.deinit(allocator);
        case.queue.want(.{ .desktop = true });
        case.desktop = try .init(allocator, .{ .name = "test", .global_shortcuts = 3 });
        Keyboard.start();
        case.desktop.shortcuts.calls = Keyboard.calls;
        // What the person prefers comes first, and these tests are not about it.
        while (case.next() != null) {}
    }

    fn deinit(case: *Case) void {
        case.desktop.deinit(std.testing.allocator);
        stdx.assert(Keyboard.held_count() == 0);
        case.queue.deinit(std.testing.allocator);
        case.pool.end();
    }

    fn next(case: *Case) ?DesktopNews {
        case.desktop.pump(1, &case.queue);
        const entry = case.queue.pop() orelse return null;
        stdx.assert(case.desktop.hears(entry.event.desktop));
        return entry.event.desktop;
    }

    fn expect_news(
        case: *Case,
        what: stdx.GlobalShortcutNews.What,
        which: Global,
        keys: []const u8,
    ) !void {
        const said = case.next().?.global_shortcut;
        try expect_equal(stdx.GlobalShortcutNews.of(what, .of(which)), said.news);
        try expect_text(keys, said.keys);
    }
};

const Global = enum { show, pause, next };

const sample = [_]stdx.GlobalShortcut{
    .of("Show the notes", Global.show, "ctrl+alt+n"),
    .of("Pause", Global.pause, "super+shift+p"),
    .of("Next", Global.next, "alt+m"),
};

test "mac global shortcuts: each one is taken or refused, and then heard" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    Keyboard.elsewhere = 'p';
    try case.desktop.ask_global_shortcuts(&sample);
    try expect_equal(0, Keyboard.count);
    try case.expect_news(.ready, .show, "⌃⌥N");
    try case.expect_news(.refused, .pause, "");
    try case.expect_news(.ready, .next, "⌥M");
    try expect_equal(null, case.next());
    try expect_equal(2, Keyboard.held_count());
    try expect(try press(Keyboard.keys[1].number));
    try case.expect_news(.pressed, .next, "");
    try expect(try press(Keyboard.keys[0].number));
    try case.expect_news(.pressed, .show, "");
    // Of the one that was refused, and of another program that does the same.
    try expect(!try press(Keyboard.keys[0].number + 1));
    try expect_equal(null, case.next());
}

test "mac global shortcuts: a press that waits for the program is heard in the wait of its window" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.desktop.ask_global_shortcuts(sample[0..1]);
    try case.expect_news(.ready, .show, "⌃⌥N");
    var window: MacWindow = .{
        .application = send(Id, objc.class("NSApplication"), "sharedApplication", .{}),
        .queue = &case.queue,
        .input_method = .{ .queue = &case.queue },
        .options = .{},
    };
    const event = try make_press(Keyboard.keys[0].number);
    defer ReleaseEvent(event);
    const usual: i16 = 1;
    try expect_equal(0, PostEventToQueue(GetMainEventQueue(), event, usual));
    try window.wait(.{ .timeout_ms = 2_000 });
    try case.expect_news(.pressed, .show, "");
}

test "mac global shortcuts: others take the place of the ones of before" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const all = sample;
    try case.desktop.ask_global_shortcuts(&all);
    while (case.next() != null) {}
    const old = Keyboard.keys[0].number;
    try case.desktop.ask_global_shortcuts(all[1..2]);
    try case.expect_news(.ready, .pause, "⇧⌘P");
    try expect_equal(1, Keyboard.held_count());
    // It was on its way when the app asked for the others, and is not a press of the new one.
    try expect(!try press(old));
    try expect_equal(null, case.next());
    try case.desktop.ask_global_shortcuts(&.{});
    try expect_equal(null, case.next());
    try expect_equal(0, Keyboard.held_count());
}

test "mac global shortcuts: with another layout they are where the letters are now" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    const all = sample;
    try case.desktop.ask_global_shortcuts(all[0..1]);
    try case.expect_news(.ready, .show, "⌃⌥N");
    Keyboard.moved = 3;
    send(void, case.desktop.shortcuts.hearer, "layoutChanged:", .{@as(Id, null)});
    // The keys are the same for the person, so there is no news.
    try expect_equal(null, case.next());
    try expect_equal(1, Keyboard.held_count());
    try expect_equal('n' + 3, Keyboard.keys[1].code);
    try expect(try press(Keyboard.keys[1].number));
    try case.expect_news(.pressed, .show, "");
    // Somebody else has that place, and later not any more.
    Keyboard.moved = 4;
    Keyboard.elsewhere = 'n' + 4;
    send(void, case.desktop.shortcuts.hearer, "layoutChanged:", .{@as(Id, null)});
    try case.expect_news(.refused, .show, "");
    Keyboard.elsewhere = null;
    send(void, case.desktop.shortcuts.hearer, "layoutChanged:", .{@as(Id, null)});
    try case.expect_news(.ready, .show, "⌃⌥N");
}

test "global shortcuts: one of the system is known by its keys, with the key fn or without it" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const fn_bit = 0x20000;
    const ctrl = 1 << 12;
    const super = 1 << 8;
    const up = 126;
    const f5 = 96;
    const list = send(Id, objc.class("NSMutableArray"), "array", .{});
    const Said = struct { code: c_uint, held: c_uint, is_on: bool = true };
    for ([_]Said{
        .{ .code = up, .held = ctrl | fn_bit },
        .{ .code = f5, .held = super },
        // A letter with the key `fn` is another shortcut than the letter alone.
        .{ .code = 0, .held = super | fn_bit },
        .{ .code = 1, .held = super, .is_on = false },
        .{ .code = 2, .held = super },
    }) |said| {
        const number = objc.class("NSNumber");
        const one = send(Id, objc.class("NSMutableDictionary"), "dictionary", .{});
        const is_on = objc.bool_of(said.is_on);
        inline for (.{
            .{ "kHISymbolicHotKeyEnabled", send(Id, number, "numberWithBool:", .{is_on}) },
            .{ "kHISymbolicHotKeyCode", send(Id, number, "numberWithUnsignedInt:", .{said.code}) },
            .{
                "kHISymbolicHotKeyModifiers",
                send(Id, number, "numberWithUnsignedInt:", .{said.held}),
            },
        }) |pair| send(void, one, "setObject:forKey:", .{ pair[1], objc.string(pair[0]) });
        send(void, list, "addObject:", .{one});
    }
    const all: cf.Ref = @ptrCast(list.?);
    try expect(is_in(all, .{ .code = up, .held = .{ .ctrl = true } }));
    try expect(!is_in(all, .{ .code = up, .held = .{ .super = true } }));
    try expect(is_in(all, .{ .code = f5, .held = .{ .super = true } }));
    try expect(!is_in(all, .{ .code = 0, .held = .{ .super = true } }));
    try expect(!is_in(all, .{ .code = 1, .held = .{ .super = true } }));
    try expect(is_in(all, .{ .code = 2, .held = .{ .super = true } }));
}
