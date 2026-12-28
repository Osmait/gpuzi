//! Whoever hears something begin hears it end, also when its element went away meanwhile: a drag,
//! two fingers, a press of the trackpad and a key.

const std = @import("std");
const core = @import("core");
const files = @import("test_fonts");
const platform = @import("platform");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;

/// A list of 100 rows of 20 points, each with a handle, as to put the rows in another order.
const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        begun: u32 = 0,
        ended: u32 = 0,
        cancelled: u32 = 0,
        /// Where the last one was told, from the left.
        last_x: f32 = 0,
        given: u32 = 0,
        /// Its rows keep their place and hear nothing any more.
        is_deaf: bool = false,
        /// They stop hearing anything as soon as this one begins.
        last_heard: ?enum { drag, key } = null,
        /// They hear a drag with a number of the app, and not with where the pointer is.
        is_numbered: bool = false,
    } = .{},

    fn begin(page: *Page, context: *Context) void {
        page.state.begun += 1;
        context.notify();
    }

    pub fn drag(page: *Page, context: *Context, dragged: core.Dragged) void {
        page.state.last_x = dragged.fraction_x();
        switch (dragged.what) {
            .press => {
                page.begin(context);
                page.state.is_deaf = page.state.last_heard == .drag;
            },
            .drag => {},
            .release => page.state.ended += 1,
            .cancel => page.state.cancelled += 1,
        }
    }

    pub fn count(page: *Page, _: *Context, number: u32) void {
        page.state.given += number;
    }

    pub fn pinch(page: *Page, context: *Context, pinched: core.Pinched) void {
        page.state.last_x = pinched.fraction_x();
        switch (pinched.what) {
            .begin => page.begin(context),
            .change => {},
            .end => page.state.ended += 1,
            .cancel => page.state.cancelled += 1,
        }
    }

    pub fn push(page: *Page, context: *Context, pushed: core.Pushed) void {
        page.state.last_x = pushed.fraction_x();
        if (pushed.depth == .none) page.state.ended += 1 else page.begin(context);
    }

    pub fn strike(page: *Page, context: *Context, struck: core.Struck) void {
        switch (struck.what) {
            .press => {
                page.begin(context);
                page.state.is_deaf = page.state.last_heard == .key;
            },
            .repeat => {},
            .release => page.state.ended += 1,
        }
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        const hears: core.Keys = if (page.state.is_deaf) .{ .takes_focus = true } else .{
            .on_drag = if (page.state.is_numbered)
                context.on_with(.count, 7).ignoring(core.Dragged)
            else
                context.on(.drag),
            .on_pinch = context.on(.pinch),
            .on_push = context.on(.push),
            .on_key = context.on(.strike),
            .takes_focus = true,
        };
        const rows = try builder.open_rows(.{
            .key = 1,
            .style = .{ .height = .{ .percent = 100 } },
            .scroll = &.{},
        }, .{ .count = 100, .row_height = 20 });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = @intCast(10 + row),
            .style = .{ .height = .{ .points = 20 } },
            .fill = .{ .red = 0, .green = 0, .blue = 255 },
            .keys = &hears,
        });
        builder.close();
    }
};

const State = @FieldType(Page, "state");

fn after(start: State, inputs: []const platform.Input) !State {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{ .state = start });
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 120 } });
    defer app.deinit(allocator);
    var script: [16]platform.Moment = undefined;
    var time_ns: u64 = 1;
    script[0] = .{ .time_ns = time_ns };
    for (inputs, script[1..][0..inputs.len]) |input, *moment| {
        time_ns += 100 * std.time.ns_per_ms;
        moment.* = .{ .time_ns = time_ns, .event = .{ .input = input } };
    }
    script[inputs.len + 1] = .{ .time_ns = time_ns + std.time.ns_per_s };
    try app.run(ui.view(), script[0 .. inputs.len + 2]);
    return ui.store.read(page).?.state;
}

fn expect_ends(begun: u32, ended: u32, cancelled: u32, state: State) !void {
    try std.testing.expectEqual([_]u32{ begun, ended, cancelled }, .{
        state.begun, state.ended, state.cancelled,
    });
}

const enter: platform.Input = .{ .pointer_entered = .{ .x = 25, .y = 30 } };
const down: platform.Input = .{ .button_pressed = .left };
const move: platform.Input = .{ .pointer_moved = .{ .x = 75, .y = 50 } };
const up: platform.Input = .{ .button_released = .left };
const lost: platform.Input = .{ .reset = .{ .lost_count = 1 } };
/// Further than what is kept around what is seen.
const wheel: platform.Input = .{ .scrolled = .{ .x = 0, .y = 400 } };
const back: platform.Input = .{ .scrolled = .{ .x = 0, .y = -400 } };

test "gone: a drag ends for its row, also when the wheel took the row away" {
    try expect_ends(1, 1, 0, try after(.{}, &.{ enter, down, move, up }));
    const rolled = try after(.{}, &.{ enter, down, move, wheel, up });
    try expect_ends(1, 0, 1, rolled);
    // Where it was told last.
    try std.testing.expectApproxEqAbs(0.75, rolled.last_x, 0.01);
    // The button is still down, so the row goes on when it is there again.
    try expect_ends(1, 1, 0, try after(.{}, &.{ enter, down, wheel, move, back, up }));
    try expect_ends(1, 0, 1, try after(.{}, &.{ enter, down, wheel, .pointer_left }));
    try expect_ends(1, 0, 1, try after(.{}, &.{ enter, down, wheel, lost }));
    // It is told once.
    try expect_ends(1, 0, 1, try after(.{}, &.{ enter, down, wheel, up, lost }));
    // The next press begins again.
    try expect_ends(2, 1, 1, try after(.{}, &.{ enter, down, wheel, up, down, up }));
}

test "gone: a drag ends for an element that does not hear it any more" {
    try expect_ends(1, 0, 1, try after(.{ .last_heard = .drag }, &.{ enter, down, move, up }));
}

test "gone: what the app gave its handler is not changed by the end of a drag" {
    const state = try after(.{ .is_numbered = true }, &.{ enter, down, wheel, up });
    try std.testing.expectEqual(14, state.given);
}

test "gone: a pinch ends for its row, also when the wheel took the row away" {
    const begin: platform.Input = .{ .pinched = .{ .what = .begin, .scale = 1 } };
    const change: platform.Input = .{ .pinched = .{ .what = .change, .scale = 2 } };
    const end: platform.Input = .{ .pinched = .{ .what = .end, .scale = 1 } };
    try expect_ends(1, 1, 0, try after(.{}, &.{ enter, begin, change, end }));
    const rolled = try after(.{}, &.{ enter, begin, wheel, change, end });
    try expect_ends(1, 0, 1, rolled);
    try std.testing.expectApproxEqAbs(0.25, rolled.last_x, 0.01);
    try expect_ends(1, 0, 1, try after(.{}, &.{ enter, begin, wheel, .pointer_left }));
}

test "gone: a press of the trackpad ends for its row, also when the wheel took the row away" {
    const press: platform.Input = .{ .pushed = .{ .depth = .click, .amount = 0.5 } };
    const none: platform.Input = .{ .pushed = .{ .depth = .none } };
    try expect_ends(1, 1, 0, try after(.{}, &.{ enter, press, none }));
    const rolled = try after(.{}, &.{ enter, press, wheel, none });
    try expect_ends(1, 1, 0, rolled);
    try std.testing.expectApproxEqAbs(0.25, rolled.last_x, 0.01);
    try expect_ends(1, 1, 0, try after(.{}, &.{ enter, press, wheel, lost }));
}

test "gone: a key goes up for its element, also when it does not hear it any more" {
    const w: platform.Key = @fromBackingInt(17);
    const press: platform.Input = .{ .key_pressed = .{ .key = w } };
    const focus = [_]platform.Input{ .focus_gained, enter, down, up };
    const release: platform.Input = .{ .key_released = w };
    // The press that gives the focus is a drag that begins and ends too.
    try expect_ends(2, 2, 0, try after(.{}, &(focus ++ .{ press, release })));
    const deaf = try after(.{ .last_heard = .key }, &(focus ++ .{ press, release }));
    try expect_ends(2, 2, 0, deaf);
    try expect_ends(2, 2, 0, try after(.{}, &(focus ++ .{ press, wheel, release })));
}
