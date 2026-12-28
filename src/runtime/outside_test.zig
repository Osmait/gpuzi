//! Timers, other programs and the time of day, as an app hears them: driven by a script and
//! without waiting for anything.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_strings = std.testing.expectEqualStrings;

/// Writes down what it is told, in order, with a letter for each kind of thing.
const Diary = struct {
    const Context = core.Context(Diary);

    state: struct { notes: [64]u8 = @splat(0), size: u32 = 0 } = .{},
    data: struct { channels: *platform.Channels },

    pub fn deinit(_: *Diary) void {}

    fn note(diary: *Diary, context: *Context, bytes: []const u8) void {
        @memcpy(diary.state.notes[diary.state.size..][0..bytes.len], bytes);
        diary.state.size += @intCast(bytes.len);
        context.notify();
    }

    pub fn tick(diary: *Diary, context: *Context) void {
        diary.note(context, "t");
    }

    pub fn once(diary: *Diary, context: *Context) void {
        diary.note(context, "o");
        _ = context.timers().after(context.on(.last), 5) catch unreachable;
    }

    pub fn last(diary: *Diary, context: *Context) void {
        diary.note(context, "l");
    }

    pub fn click(diary: *Diary, context: *Context) void {
        diary.note(context, "c");
    }

    pub fn hear(diary: *Diary, context: *Context, what: platform.ChannelNews) void {
        switch (what) {
            .line => diary.note(context, context.told()),
            .lost => diary.note(context, "?"),
            .closed => {
                diary.note(context, ".");
                diary.data.channels.open(.of(0), "again", .lines);
            },
        }
    }

    pub fn tell_time(diary: *Diary, context: *Context, seconds: u64) void {
        diary.note(context, if (seconds == 60) "m" else "M");
    }

    pub fn tell_colors(diary: *Diary, context: *Context, scheme: core.ColorScheme) void {
        // It is already what the views read.
        stdx.assert(scheme == context.color_scheme());
        diary.note(context, if (scheme == .dark) "D" else "L");
    }

    pub fn describe(_: *const Diary, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .fill = .{ .red = 1, .green = 2, .blue = 3 },
            .on_click = context.on(.click),
        });
    }
};

pub const Desk = struct {
    pub const State = @FieldType(Diary, "state");

    ui: Ui,
    app: HeadlessApp,
    diary: core.Entity(Diary) = undefined,

    /// In place, because the diary keeps a pointer to the channels.
    pub fn init(desk: *Desk) !void {
        const allocator = std.testing.allocator;
        desk.ui = try .init(allocator, .{
            .entities = &.{.of(Diary, 1)},
            .limits = .{ .nodes = 4, .descriptions = 4 },
            .fonts = null,
            .sources = .{
                .time_of_day = true,
                .channels = &.{ 16, 16 },
                .desktop = .{ .name = "Diary" },
                .is_scripted = true,
            },
        });
        errdefer desk.ui.deinit(allocator);
        desk.app = try .init(allocator, .{
            .size = .{ .width = 10, .height = 10 },
            .primitives_max = 16,
        });
        errdefer desk.app.deinit(allocator);
        const data: @FieldType(Diary, "data") = .{ .channels = &desk.ui.sources.channels };
        desk.diary = try desk.ui.store.create(Diary, .{ .data = data });
        desk.ui.show(desk.diary);
        desk.ui.listen(.of(0), desk.diary.on(.hear));
        desk.ui.hear_time(desk.diary.on(.tell_time));
    }

    pub fn deinit(desk: *Desk) void {
        desk.app.deinit(std.testing.allocator);
        desk.ui.deinit(std.testing.allocator);
    }

    pub fn state(desk: *const Desk) State {
        return desk.ui.store.read(desk.diary).?.state;
    }

    fn expect_notes(desk: *const Desk, expected: []const u8) !void {
        const heard = desk.state();
        try expect_strings(expected, heard.notes[0..heard.size]);
    }
};

fn at(time_ns: u64, event: ?platform.Event) platform.Moment {
    return .{ .time_ns = time_ns, .event = event };
}

fn message(what: platform.ChannelNews, bytes: []const u8) platform.Event {
    return .{ .message = .{ .channel = .of(0), .what = what, .bytes = bytes } };
}

test "outside: timers run at their own time, in order with the clicks" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const timers = &desk.ui.store.timers;
    _ = try timers.every(desk.diary.on(.tick), 10);
    _ = try timers.after(desk.diary.on(.once), 12);
    const over: platform.Point = .{ .x = 5, .y = 5 };
    var press: [2]platform.Moment = .{
        at(125, .{ .input = .{ .button_pressed = .left } }),
        at(125, .{ .input = .{ .button_released = .left } }),
    };
    press[0].and_next = true;
    // The first moment only tells that time starts at zero.
    try desk.app.run(desk.ui.view(), &(.{
        at(0, null),
        at(100, .{ .input = .{ .pointer_entered = over } }),
        at(101, null),
        at(102, null),
    } ++ press ++ .{at(131, null)}));
    try expect(timers.has_time);
    // At 10 and so on until 120, with the two that run once, the click, and 130.
    try desk.expect_notes("to" ++ "l" ++ "ttttttttttt" ++ "c" ++ "t");
}

test "outside: who keeps colors is told that the person prefers others" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    try desk.app.run(desk.ui.view(), &.{
        at(1, .{ .desktop = .{ .color_scheme = .light } }), at(2, null),
    });
    try desk.expect_notes("");
    desk.ui.hear_color_scheme(desk.diary.on(.tell_colors));
    try desk.app.run(desk.ui.view(), &.{
        at(3, .{ .desktop = .{ .color_scheme = .dark } }),
        at(4, .{ .desktop = .{ .color_scheme = .light } }),
        at(5, null),
    });
    try desk.expect_notes("DL");
}

test "outside: a script can skip a day, and each timer still runs" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const hour = std.time.ns_per_hour;
    _ = try desk.ui.store.timers.every(desk.diary.on(.tick), hour);
    try desk.app.run(desk.ui.view(), &.{ at(1, null), at(24 * hour, null), at(24 * hour, null) });
    const all: [24]u8 = @splat('t');
    try desk.expect_notes(&all);
    // Nothing that is seen changes, so the screen gets none of them.
    try expect(desk.app.same_count >= 24);
}

test "outside: lines arrive in order with the rest, and nothing after the end" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const channels = &desk.ui.sources.channels;
    channels.open(.of(0), "first", .lines);
    channels.send(.of(0), "hello");
    try expect_strings("hello", channels.sent(.of(0)));
    try desk.app.run(desk.ui.view(), &.{
        at(1, message(.line, "ab")), at(1, .{ .time_of_day = 60 }),
        at(2, message(.line, "")),   at(2, message(.lost, "")),
        at(3, message(.line, "cd")), at(3, message(.closed, "")),
        at(4, message(.line, "ef")), at(4, .{ .time_of_day = 120 }),
    });
    try desk.expect_notes("abm?cd.efM");
    try expect(channels.is_open(.of(0)));
    try expect_strings("", channels.sent(.of(0)));
    // Nobody opened the second one.
    try desk.app.run(desk.ui.view(), &.{
        at(5, .{ .message = .{ .channel = .of(1), .what = .line, .bytes = "no" } }),
        at(5, .{ .message = .{ .channel = .of(2), .what = .line, .bytes = "no" } }),
    });
    try desk.expect_notes("abm?cd.efM");
}

test "outside: closing a channel tells its end, also in a script" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const channels = &desk.ui.sources.channels;
    channels.open(.of(0), "first", .lines);
    channels.close(.of(0));
    const quiet: [3]platform.Moment = @splat(at(1, null));
    try desk.app.run(desk.ui.view(), &quiet);
    try desk.expect_notes(".");
}

test "outside: the same script gives the same, also when the app starts again" {
    var notes: [2]@FieldType(Diary, "state") = undefined;
    for (&notes) |*each| {
        var desk: Desk = undefined;
        try desk.init();
        defer desk.deinit();
        _ = try desk.ui.store.timers.every(desk.diary.on(.tick), 7);
        desk.ui.sources.channels.open(.of(0), "first", .lines);
        for (0..2) |run| {
            const base: u64 = 30 * run;
            try desk.app.run(desk.ui.view(), &.{
                at(base + 10, message(.line, "a")), at(base + 30, message(.line, "b")),
            });
        }
        each.* = desk.ui.store.read(desk.diary).?.state;
    }
    try expect_equal(notes[0], notes[1]);
    try expect(notes[0].size > 8);
}

/// Asks something of its window each time.
const Clock = struct {
    state: struct { count: u32 = 0 } = .{},

    pub fn tick(clock: *Clock, context: *core.Context(Clock)) void {
        clock.state.count += 1;
        context.ask_window(.{ .title = "x" });
    }

    pub fn describe(_: *const Clock, _: *const core.Context(Clock), builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

test "outside: every timer may ask something of a window at the same time" {
    const allocator = std.testing.allocator;
    const count = 60;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Clock, count)}, .fonts = null });
    defer ui.deinit(allocator);
    var clocks: [count]core.Entity(Clock) = undefined;
    for (&clocks) |*clock| {
        clock.* = try ui.store.create(Clock, .{});
        _ = try ui.store.timers.after(clock.on(.tick), 5);
    }
    ui.show(clocks[0]);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{ at(1, null), at(10, null), at(20, null) });
    for (clocks) |clock| try expect_equal(1, ui.store.read(clock).?.state.count);
}
