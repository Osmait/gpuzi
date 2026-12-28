//! Whoever runs is in the window that it is about, whatever the person did last and wherever. What
//! is of no window, such as a timer, is in the one where the person writes.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const WindowIndex = stdx.WindowIndex;
const expect_equal = std.testing.expectEqual;

/// The ways in which something runs that is not about the window of the last input.
const How = enum { timer, line, minute, paste, drop, hover, closed };

/// What it asks of its window when it hears something says in which one it runs.
const Page = struct {
    const Context = core.Context(Page);

    state: struct { how: ?How = null, hears_mouse: bool = false } = .{},

    pub fn hear(_: *Page, context: *Context) void {
        context.ask_window(.{ .maximize = true });
    }

    pub fn click(page: *Page, context: *Context) void {
        switch (page.state.how orelse return) {
            .timer => _ = context.timers().after(
                context.on(.hear),
                50 * std.time.ns_per_ms,
            ) catch unreachable,
            .paste => context.ask_paste(context.on(.paste)),
            // It is under a mouse that does not move, and it is told with the next frame.
            .hover => {
                page.state.hears_mouse = true;
                context.notify();
            },
            else => {},
        }
    }

    pub fn paste(page: *Page, context: *Context, _: core.PasteAnswer) void {
        page.hear(context);
    }

    pub fn hear_line(page: *Page, context: *Context, _: platform.ChannelNews) void {
        page.hear(context);
    }

    pub fn hear_minute(page: *Page, context: *Context, _: u64) void {
        page.hear(context);
    }

    /// The mouse is here, or what was dragged is not here any more.
    pub fn over(page: *Page, context: *Context, hovered: core.Hovered) void {
        if (hovered.is_over == page.state.hears_mouse) page.hear(context);
    }

    pub fn drop(_: *Page, _: *Context) void {}

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        const how = page.state.how;
        try builder.leaf(.{
            .key = 1,
            .style = .{ .grow = 1 },
            .on_click = context.on(.click),
            .keys = &.{
                .on_hover = if (page.state.hears_mouse) context.on_hover(.over, 0) else null,
                .on_drop = context.on(.drop),
                .on_drop_over = if (how == .drop) context.on_hover(.over, 0) else null,
            },
        });
    }
};

/// Something of the second window, which has the focus, and then something comes in the third one.
fn play(how: How) !WindowIndex {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 3)},
        .limits = .{ .nodes = 8, .keys = 4 },
        .fonts = null,
        .windows = 3,
        .sources = .{ .time_of_day = true, .channels = &.{16}, .is_scripted = true },
    });
    defer ui.deinit(allocator);
    var app: HeadlessApp = try .init(allocator, .{ .windows = 3 });
    defer app.deinit(allocator);
    ui.show(try ui.store.create(Page, .{}));
    const page = try ui.store.create(Page, .{ .state = .{ .how = how } });
    ui.show_in(.of(1), page);
    ui.show_in(.of(2), try ui.store.create(Page, .{}));
    ui.sources.channels.open(.of(0), "lines", .lines);
    ui.listen(.of(0), page.on(.hear_line));
    ui.hear_time(page.on(.hear_minute));
    ui.hear_closed(.of(1), page.on(.hear));

    const at: platform.Point = .{ .x = 5, .y = 5 };
    const enters: ?platform.Event = .{ .input = .{ .pointer_entered = at } };
    const files: platform.DropNews = .{ .over = .{ .at = at, .kinds = .{ .files = true } } };
    const over: ?platform.Event = if (how == .drop) .{ .drop = files } else null;
    const line: platform.Message = .{ .channel = .of(0), .what = .line, .bytes = "a" };
    const steps = [_]struct { WindowIndex, ?platform.Event }{
        .{ .main, null },
        .{ .of(1), .{ .input = .focus_gained } },
        .{ .of(1), enters },
        .{ .of(1), over },
        .{ .of(1), .{ .input = .{ .button_pressed = .left } } },
        .{ .of(1), .{ .input = .{ .button_released = .left } } },
        // In the same turn, so what is pasted comes after it.
        .{ .of(2), if (how == .hover) .{ .drop = .left } else enters },
        .{ .of(2), over },
        switch (how) {
            .line => .{ .main, .{ .message = line } },
            .minute => .{ .main, .{ .time_of_day = 60 } },
            .closed => .{ .of(1), .close_requested },
            .timer, .paste, .drop, .hover => .{ .main, null },
        },
        .{ .main, null },
        .{ .main, null },
    };
    var script: [steps.len]platform.Moment = undefined;
    for (&script, steps, 1..) |*moment, step, count| moment.* = .{
        .time_ns = count * 20 * std.time.ns_per_ms,
        .window = step[0],
        .event = step[1],
    };
    script[5].and_next = true;
    try app.run(ui.view(), &script);
    var result: ?WindowIndex = null;
    for (app.commands[0..app.command_count]) |command| if (command.what == .maximize) {
        try expect_equal(null, result);
        result = command.window;
    };
    return result orelse error.NobodyHeardIt;
}

test "answering: whoever runs is in the window that it is about, wherever the mouse went" {
    for (std.enums.values(How)) |how| {
        errdefer std.debug.print("{t}\n", .{how});
        // One that closed is of nobody, and the first one takes its place.
        const expected: WindowIndex = if (how == .closed) .main else .of(1);
        try expect_equal(expected, try play(how));
    }
}

/// A long work in pieces, which says in the title how far it is.
const Work = struct {
    const Context = core.Context(Work);

    state: struct { done: u32 = 0, asks: bool },

    pub fn step(work: *Work, context: *Context) void {
        work.state.done += 1;
        if (work.state.done == 100) return;
        if (work.state.asks) context.ask_window(.{ .title = "working" });
        _ = context.timers().after(context.on(.step), 0) catch unreachable;
        context.notify();
    }

    pub fn describe(work: *const Work, context: *const Context, builder: *core.Builder) !void {
        // How far it is, because a frame that shows the same is not a frame of the screen.
        const done: u8 = @intCast(work.state.done);
        try builder.leaf(.{
            .key = 1,
            .style = .{ .grow = 1 },
            .fill = .{ .red = done, .green = 0, .blue = 0 },
            .on_click = context.on(.step),
        });
    }
};

test "answering: a work in pieces lets the app go on between them, also when it asks for a title" {
    const allocator = std.testing.allocator;
    for ([_]bool{ false, true }) |asks| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Work, 1)},
            .limits = .{ .nodes = 8, .keys = 4 },
            .fonts = null,
        });
        defer ui.deinit(allocator);
        const work = try ui.store.create(Work, .{ .state = .{ .asks = asks } });
        ui.show(work);
        var app: HeadlessApp = try .init(allocator, .{});
        defer app.deinit(allocator);
        var script: [8]platform.Moment = undefined;
        for (&script, 1..) |*moment, number| moment.* = .{ .time_ns = number * 1_000 };
        script[1].event = .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } };
        script[2].event = .{ .input = .{ .button_pressed = .left } };
        script[3].event = .{ .input = .{ .button_released = .left } };
        try app.run(ui.view(), &script);
        try expect_equal(100, ui.store.read(work).?.state.done);
        // The window is drawn meanwhile.
        try std.testing.expect(app.frame_count >= 50);
    }
}
