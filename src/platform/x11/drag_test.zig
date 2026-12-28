//! What is dragged out of a window of X11, over programs that answer when they like. Whatever
//! happens on the way, it goes to the one where the button that began it goes up, or to nobody.

const std = @import("std");
const stdx = @import("stdx");
const pretended = @import("pretended.zig");
const Fixture = @import("window_test.zig").Fixture;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// Kinds of what the mouse does.
const pressed = 4;
const released = 5;
const moved = 6;
const entered = 7;

/// Another program that is on the screen, as the protocol lets it be.
const Other = struct {
    id: u32,
    /// It never answers.
    is_hung: bool = false,
    is_entered: bool = false,
    /// It was told of a place and has not answered.
    is_asked: bool = false,
    /// What it answered last.
    takes: bool = false,
    at: u32 = 0,
    drops: u32 = 0,

    fn hear(other: *Other, fixture: *const Fixture, request: *const pretended.Request) !void {
        const kind = request.read(u32, 20);
        if (kind == fixture.atom(.XdndEnter)) {
            try expect(!other.is_entered);
            other.* = .{ .id = other.id, .is_hung = other.is_hung, .is_entered = true };
        } else if (kind == fixture.atom(.XdndPosition)) {
            try expect(other.is_entered);
            // It answers each place before it hears of the next one.
            try expect(!other.is_asked);
            other.is_asked = true;
            other.at = request.read(u32, 32);
        } else if (kind == fixture.atom(.XdndLeave)) {
            try expect(other.is_entered);
            other.is_entered = false;
            other.is_asked = false;
        } else if (kind == fixture.atom(.XdndDrop)) {
            try expect(other.is_entered);
            try expect(!other.is_asked);
            try expect(other.takes);
            other.drops += 1;
        } else return error.UnknownMessage;
    }
};

const Desktop = struct {
    fixture: *Fixture,
    prng: *stdx.Prng,
    others: [2]Other = .{ .{ .id = 9_000 }, .{ .id = 9_500 } },
    /// Where the pointer is, in the way that a place is told.
    at: u32 = 0,

    /// Each one hears what was sent to it, and only one has the pointer.
    fn hear(desktop: *Desktop) !void {
        const send_event = 25;
        for (pretended.heard_since(0)) |*request| {
            if (request.major() != send_event) continue;
            for (&desktop.others) |*other| if (other.id == request.read(u32, 4)) {
                try other.hear(desktop.fixture, request);
            };
            var count: u32 = 0;
            for (desktop.others) |other| count += @intFromBool(other.is_entered);
            try expect(count <= 1);
        }
        pretended.forget();
    }

    fn move(desktop: *Desktop) !void {
        const place = desktop.prng.below(3);
        pretended.under = if (place == 2) 0 else desktop.others[place].id;
        const x = 500 + desktop.prng.below(4);
        desktop.at = x << 16 | 500;
        try desktop.fixture.point(moved, 0, x, 500);
        try desktop.hear();
    }

    fn answer(desktop: *Desktop, other: *Other) !void {
        if (!other.is_asked or other.is_hung) return;
        const fixture = desktop.fixture;
        other.is_asked = false;
        other.takes = desktop.prng.chance(70);
        pretended.say_numbers(33, &.{
            .{ 4, fixture.id() },
            .{ 8, fixture.atom(.XdndStatus) },
            .{ 12, other.id },
            .{ 16, @intFromBool(other.takes) },
        });
        try fixture.hear();
        try desktop.hear();
    }

    /// Any but the one that began it, the wheels too.
    fn press_another(desktop: *Desktop) !void {
        const buttons = [_]u32{ 2, 3, 4, 5, 6, 7, 8, 9 };
        const button = buttons[desktop.prng.below(buttons.len)];
        try desktop.fixture.point(pressed, button, desktop.at >> 16, 500);
        try desktop.fixture.point(released, button, desktop.at >> 16, 500);
        try desktop.hear();
    }
};

fn drag(prng: *stdx.Prng) !void {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    pretended.forget();
    var desktop: Desktop = .{ .fixture = &fixture, .prng = prng };
    for (&desktop.others) |*other| other.is_hung = prng.chance(20);
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(.main, .{ .text = "a card" });
    try desktop.hear();
    for (0..30) |_| {
        switch (prng.below(4)) {
            0, 1 => try desktop.move(),
            2 => try desktop.press_another(),
            else => for (&desktop.others) |*other| try desktop.answer(other),
        }
        try expect(fixture.window.clipboard.?.drag.has_pointer());
        // The one under the pointer hears of it, whatever the ones before do.
        for (desktop.others) |other| {
            try expect_equal(0, other.drops);
            try expect_equal(other.id == pretended.under, other.is_entered);
        }
    }
    const last = pretended.under;
    try fixture.point(released, 1, desktop.at >> 16, 500);
    try desktop.hear();
    for (0..4) |_| for (&desktop.others) |*other| try desktop.answer(other);
    // Who does not answer is not waited for all the time.
    const drag_out = &fixture.window.clipboard.?.drag;
    if (drag_out.going) |going| if (!going.is_dropped) drag_out.after_wait(going.due_ns.?);
    try desktop.hear();
    for (desktop.others) |other| {
        const is_taken = other.id == last and other.takes and !other.is_asked;
        try expect_equal(@intFromBool(is_taken), other.drops);
        try expect_equal(is_taken, other.is_entered);
        if (is_taken) try expect_equal(desktop.at, other.at);
    }
}

test "x11: what is dragged goes to where its button goes up, whatever happens on the way" {
    for (0..400) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        try drag(&prng);
    }
}

const second: stdx.WindowIndex = .of(3);
/// Another program that drags something over the windows of this one.
const source = 9_000;

/// What the other program says of what it drags, to a window of this one.
fn say(
    fixture: *Fixture,
    window: u32,
    name: @import("server.zig").Atom,
    numbers: [3]u32,
) !void {
    pretended.say_numbers(33, &.{
        .{ 4, window },      .{ 8, fixture.atom(name) }, .{ 12, source },
        .{ 16, numbers[0] }, .{ 20, numbers[1] },        .{ 24, numbers[2] },
    });
    try fixture.hear();
}

/// A text comes over the window, and the app takes it there.
fn come_over(fixture: *Fixture, which: stdx.WindowIndex) !void {
    const id = fixture.window.places.ids[which.index()].?;
    const version = 5 << 24;
    try say(fixture, id, .XdndEnter, .{ version, fixture.atom(.UTF8_STRING), 0 });
    try say(fixture, id, .XdndPosition, .{ 0, 10 << 16 | 10, 100 });
    fixture.window.control(which, .{ .take_drop = .text });
}

fn open_second(fixture: *Fixture) !void {
    fixture.queue.wanted.windows = second.index() + 1;
    try fixture.window.open(second, .{
        .title = "another",
        .app_id = "gpuzi.test",
        .size = .{ .width = 90, .height = 30 },
    });
}

/// As the runtime does.
fn close_second(fixture: *Fixture) void {
    fixture.queue.forget_window(second);
    fixture.window.close_window(second);
}

test "x11: what was let go in a window that closed is not of the next one" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try open_second(&fixture);
    try come_over(&fixture, second);
    try say(&fixture, fixture.window.places.ids[second.index()].?, .XdndDrop, .{ 0, 100, 0 });
    const asked = fixture.window.clipboard.?.drag.reading.?.part.asked;
    close_second(&fixture);
    try open_second(&fixture);
    fixture.forget();
    pretended.properties[0] = .{
        .window = fixture.id(),
        .name = asked.property,
        .kind = asked.target,
        .bits = 8,
        .bytes = "a card",
    };
    pretended.say_numbers(31, &.{
        .{ 4, asked.time },    .{ 8, fixture.id() },    .{ 12, asked.selection },
        .{ 16, asked.target }, .{ 20, asked.property },
    });
    try fixture.hear();
    try expect_equal(null, fixture.window.clipboard.?.drag.reading);
    try expect_equal(0, fixture.count(.drop));
}

test "x11: what is over a window that closes is not over the next one" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try open_second(&fixture);
    try come_over(&fixture, second);
    try expect_equal(1, fixture.count(.drop));
    const id = fixture.window.places.ids[second.index()].?;
    close_second(&fixture);
    try open_second(&fixture);
    fixture.forget();
    // It has not heard yet that the window is gone.
    try say(&fixture, id, .XdndPosition, .{ 0, 20 << 16 | 20, 100 });
    try expect_equal(0, fixture.count(.drop));
}

test "x11: when the program that drags something over a window ends, nothing is over it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try come_over(&fixture, .main);
    fixture.forget();
    pretended.say_numbers(17, &.{ .{ 4, source }, .{ 8, source } });
    try fixture.hear();
    const news = fixture.queue.pop() orelse return error.NothingHeard;
    try expect_equal(.left, news.event.drop);
    // The server says it only to who asked for it.
    const change_window = 2;
    const structure_change = 1 << 17;
    const is_told = for (pretended.heard_since(0)) |*request| {
        if (request.major() != change_window or request.read(u32, 4) != source) continue;
        if (request.read(u32, 12) & structure_change != 0) break true;
    } else false;
    try expect(is_told);
}

const only_escape =
    \\xkb_keymap {
    \\xkb_keycodes { minimum = 8; maximum = 255; <ESC> = 9; };
    \\xkb_types { type "ONE_LEVEL" { modifiers = none; level_name[1] = "Any"; }; };
    \\xkb_compat { };
    \\xkb_symbols { key <ESC> { type = "ONE_LEVEL", [ Escape ] }; };
    \\};
;

test "x11: Escape gives up what is dragged out, and the app does not hear the key" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const window = &fixture.window;
    const Layout = @import("window_more_test.zig").Layout;
    window.keyboard = try .init(&window.server, Layout.library, &fixture.queue, &window.around);
    try window.keyboard.?.keymap.load(only_escape);
    pretended.say_numbers(9, &.{.{ 4, fixture.id() }});
    pretended.under = 9500;
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try window.clipboard_access().drag(.main, .{ .text = "a card" });
    try fixture.answer_drag(.XdndStatus);
    fixture.forget();
    const start = pretended.heard_count();
    for ([_]u8{ 2, 3 }) |kind| {
        const escape = 9;
        var key: [32]u8 = @splat(0);
        key[0..2].* = .{ kind, escape };
        pretended.say(&key);
    }
    try fixture.hear();
    try expect_equal(null, window.clipboard.?.drag.going);
    while (fixture.queue.pop()) |entry| switch (entry.event) {
        .input => |input| try expect(input != .key_pressed and input != .key_released),
        else => {},
    };
    // The other program hears that it left, and nothing is given when the button goes up.
    try fixture.point(released, 1, 500, 500);
    var told: [2]u32 = @splat(0);
    for (pretended.heard_since(start)) |*request| {
        if (request.major() != 25) continue;
        const kind = request.read(u32, 20);
        told[0] += @intFromBool(kind == fixture.atom(.XdndLeave));
        told[1] += @intFromBool(kind == fixture.atom(.XdndDrop));
    }
    try expect_equal([2]u32{ 1, 0 }, told);
}
