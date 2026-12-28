//! Pasting and dropping in X11 from programs that hang for a while and then answer all that they
//! were asked, in order. What arrives is what was asked for last, whole, or nothing.

const std = @import("std");
const stdx = @import("stdx");
const pretended = @import("pretended.zig");
const Fixture = @import("window_test.zig").Fixture;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

/// Kinds of what the server says.
const property_changed = 28;
const selection_notify = 31;
const message = 33;

const asks_max = 64;
const senders_max = 16;

const Ask = struct { selection: u32, target: u32, property: u32, time: u32, limits: u32 };

/// A text that goes in pieces. Each one waits for the last to be taken.
const Sender = struct { property: u32, sent: u32 = 0, limits: u32 };

const Program = struct {
    pieces: []const []const u8,
    text: []const u8,
    asks: [asks_max]Ask = undefined,
    ask_count: u32 = 0,
    senders: [senders_max]Sender = undefined,
    sender_count: u32 = 0,

    /// One turn of its loop. Taken pieces are heard of before the next thing that it was asked.
    fn act(program: *Program, fixture: *const Fixture, limits: u32) void {
        var kept: u32 = 0;
        for (program.senders[0..program.sender_count]) |old| {
            var sender = old;
            // It does not wait for ever either.
            if (limits > sender.limits + 1) continue;
            if (slot_of(sender.property).* == null) {
                const is_last = sender.sent == program.pieces.len;
                const piece = if (is_last) "" else program.pieces[sender.sent];
                write(fixture, sender.property, 1, piece);
                if (is_last) continue;
                sender.sent += 1;
            }
            program.senders[kept] = sender;
            kept += 1;
        }
        program.sender_count = kept;
        if (program.ask_count == 0) return;
        const ask = program.asks[0];
        program.ask_count -= 1;
        const rest = program.asks[0..program.ask_count];
        std.mem.copyForwards(Ask, rest, program.asks[1..][0..program.ask_count]);
        program.answer(fixture, ask);
    }

    fn answer(program: *Program, fixture: *const Fixture, ask: Ask) void {
        if (ask.target == fixture.atom(.TARGETS)) {
            offered[0] = fixture.atom(.UTF8_STRING);
            write(fixture, ask.property, 4, std.mem.asBytes(&offered));
        } else if (program.pieces.len == 0) {
            write(fixture, ask.property, 1, program.text);
        } else {
            write(fixture, ask.property, fixture.atom(.INCR), &.{ 9, 0, 0, 0 });
            program.senders[program.sender_count] = .{
                .property = ask.property,
                .limits = ask.limits,
            };
            program.sender_count += 1;
        }
        pretended.say_numbers(selection_notify, &.{
            .{ 4, ask.time },    .{ 8, own_window(fixture) }, .{ 12, ask.selection },
            .{ 16, ask.target }, .{ 20, ask.property },
        });
    }
};

var offered: [1]u32 = undefined;

fn own_window(fixture: *const Fixture) u32 {
    return fixture.window.clipboard.?.window;
}

/// Where that one is, or the first that is free.
fn slot_of(name: u32) *?pretended.Property {
    for (&pretended.properties) |*slot| if (slot.*) |property| {
        if (property.name == name) return slot;
    };
    return for (&pretended.properties) |*slot| {
        if (slot.* == null) break slot;
    } else unreachable;
}

fn write(fixture: *const Fixture, name: u32, kind: u32, bytes: []const u8) void {
    const own = own_window(fixture);
    slot_of(name).* = .{
        .window = own,
        .name = name,
        .kind = kind,
        .bits = if (kind == 1) 8 else 32,
        .bytes = bytes,
    };
    pretended.say_numbers(property_changed, &.{ .{ 4, own }, .{ 8, name } });
}

const Desktop = struct {
    fixture: Fixture,
    programs: [3]Program = .{
        .{ .text = "a word", .pieces = &.{} },
        .{ .text = "one two three", .pieces = &.{ "one ", "two ", "three" } },
        .{ .text = "123456", .pieces = &.{ "12", "34", "56" } },
    },
    /// The one that has what is pasted or dragged now.
    asked: u32 = 0,
    /// How many times the wait for somebody was too long.
    limits: u32 = 0,
    time: u32 = 100,

    /// What this program asked goes to the one that has it.
    fn hear(desktop: *Desktop) !void {
        try desktop.fixture.hear();
        const convert = 24;
        const program = &desktop.programs[desktop.asked];
        for (pretended.heard_since(0)) |*request| if (request.major() == convert) {
            program.asks[program.ask_count] = .{
                .selection = request.read(u32, 8),
                .target = request.read(u32, 12),
                .property = request.read(u32, 16),
                .time = request.read(u32, 20),
                .limits = desktop.limits,
            };
            program.ask_count += 1;
        };
        pretended.forget();
    }

    fn act(desktop: *Desktop, index: u32) !void {
        desktop.programs[index].act(&desktop.fixture, desktop.limits);
        try desktop.hear();
    }

    fn is_waiting(desktop: *const Desktop) bool {
        const clipboard = &desktop.fixture.window.clipboard.?;
        return clipboard.reading != null or clipboard.drag.reading != null;
    }

    fn paste(desktop: *Desktop, index: u32, from: @import("../clipboard.zig").Selection) !void {
        desktop.asked = index;
        desktop.fixture.window.pointer.time = desktop.time;
        try expect(desktop.fixture.window.clipboard_access().read(from));
        try desktop.hear();
    }

    fn drop(desktop: *Desktop, index: u32) !void {
        desktop.asked = index;
        const fixture = &desktop.fixture;
        const source: u32 = 9000;
        const id = fixture.id();
        fixture.window.clipboard.?.drag.accept(.main, .text);
        pretended.say_numbers(message, &.{
            .{ 4, id },       .{ 8, fixture.atom(.XdndEnter) },    .{ 12, source },
            .{ 16, 5 << 24 }, .{ 20, fixture.atom(.UTF8_STRING) },
        });
        pretended.say_numbers(message, &.{
            .{ 4, id }, .{ 8, fixture.atom(.XdndDrop) }, .{ 12, source }, .{ 20, desktop.time },
        });
        try desktop.hear();
    }

    fn take(desktop: *Desktop, way: Way, index: u32) !void {
        switch (way) {
            .clipboard => try desktop.paste(index, .clipboard),
            .primary => try desktop.paste(index, .primary),
            .drop => try desktop.drop(index),
        }
    }

    /// The program that was asked hangs for longer than anybody waits.
    fn wait_too_long(desktop: *Desktop) !void {
        const clipboard = &desktop.fixture.window.clipboard.?;
        if (clipboard.reading) |*reading| reading.part.due_ns = 0;
        if (clipboard.drag.reading) |*reading| reading.part.due_ns = 0;
        desktop.limits += 1;
        // Who hung for that long twice is closed by the person.
        for (&desktop.programs) |*program| {
            var kept: u32 = 0;
            for (program.asks[0..program.ask_count]) |ask| if (ask.limits + 1 >= desktop.limits) {
                program.asks[kept] = ask;
                kept += 1;
            };
            program.ask_count = kept;
        }
        try desktop.hear();
        try expect(!desktop.is_waiting());
        try expect_equal(null, desktop.arrived());
    }

    /// The text that the app was given.
    fn arrived(desktop: *Desktop) ?[]const u8 {
        var found: ?[]const u8 = null;
        while (desktop.fixture.queue.pop()) |entry| switch (entry.event) {
            .clipboard => |answer| if (answer.result == .text) {
                found = answer.result.text;
            },
            .drop => |news| if (news == .dropped) {
                found = news.dropped.bytes;
            },
            else => {},
        };
        return found;
    }

    fn expect_all(desktop: *Desktop) !void {
        // Two answers, the pieces, and the end, after what it had to say before.
        for (0..200) |_| {
            if (!desktop.is_waiting()) break;
            try desktop.act(desktop.asked);
        }
        const text = desktop.arrived() orelse return error.NothingArrived;
        try std.testing.expectEqualStrings(desktop.programs[desktop.asked].text, text);
    }
};

const Way = enum { clipboard, primary, drop };

/// The program answers so many times before the wait is over. Then the person does the same again.
fn paste_twice(way: Way, index: u32, acts: usize, is_later: bool) !void {
    var desktop: Desktop = .{ .fixture = undefined };
    try desktop.fixture.init();
    defer desktop.fixture.deinit();
    for (0..2) |round| {
        try desktop.take(way, index);
        if (round > 0) break;
        for (0..acts) |_| if (desktop.is_waiting()) try desktop.act(index);
        if (!desktop.is_waiting()) break;
        try desktop.wait_too_long();
        if (is_later) desktop.time += 1;
    }
    try desktop.expect_all();
}

test "x11: the late answer to a paste that ended is not the one of the next paste" {
    for (std.enums.values(Way)) |way| for ([_]u32{ 0, 1, 2 }) |index| for (0..6) |acts| {
        errdefer std.debug.print("{t} of {d} after {d}\n", .{ way, index, acts });
        for ([_]bool{ false, true }) |is_later| try paste_twice(way, index, acts, is_later);
    };
}

/// A person who pastes and drops from three programs that hang when they like.
fn paste_in_turns(prng: *stdx.Prng) !void {
    var desktop: Desktop = .{ .fixture = undefined };
    try desktop.fixture.init();
    defer desktop.fixture.deinit();
    for (0..60) |_| {
        if (!desktop.is_waiting()) {
            _ = desktop.arrived();
            desktop.time += prng.below(2);
            const ways = std.enums.values(Way);
            try desktop.take(ways[prng.below(ways.len)], prng.below(3));
        }
        for (0..prng.below(6)) |_| if (desktop.is_waiting()) try desktop.act(prng.below(3));
        if (desktop.is_waiting() and prng.below(4) == 0) {
            try desktop.wait_too_long();
        } else try desktop.expect_all();
    }
}

test "x11: what is pasted or dropped is whole and is what was asked for, whoever hangs" {
    for (0..100) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        try paste_in_turns(&prng);
    }
}
