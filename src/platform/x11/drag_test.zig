//! What is dragged out of a window of X11, over programs that answer at once. Whatever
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
            other.* = .{ .id = other.id, .is_entered = true };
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
        try desktop.answer_all();
    }

    fn answer_all(desktop: *Desktop) !void {
        try desktop.hear();
        for (&desktop.others) |*other| try desktop.answer(other);
    }

    fn answer(desktop: *Desktop, other: *Other) !void {
        if (!other.is_asked) return;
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
    try fixture.point(entered, 0, 10, 10);
    try fixture.point(pressed, 1, 10, 10);
    try fixture.window.clipboard_access().drag(.main, .{ .text = "a card" });
    try desktop.answer_all();
    for (0..30) |_| {
        if (prng.chance(60)) try desktop.move() else try desktop.press_another();
        try expect(fixture.window.clipboard.?.drag.has_pointer());
        for (desktop.others) |other| try expect_equal(0, other.drops);
    }
    const last = pretended.under;
    try fixture.point(released, 1, desktop.at >> 16, 500);
    try desktop.answer_all();
    for (desktop.others) |other| {
        const is_taken = other.id == last and other.takes;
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
