//! A window that is painted into a picture while it is open (ADR 0142).

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const loop_zig = @import("loop.zig");
const WindowIndex = stdx.WindowIndex;
const expect_equal = std.testing.expectEqual;

const What = enum {
    /// The first window.
    one,
    /// Twice before a frame.
    two,
    /// A window that opens in the same turn.
    new,
    /// The same, and who hears it closes that window before reading.
    new_and_close,
    /// One that never opened.
    missing,
    /// One that closes before its next frame.
    gone,
    /// Another one each time that it hears there is none.
    again,
};

const Page = struct {
    state: struct {
        heard: [2]u32 = @splat(0),
        picture: stdx.WindowPicture = .{},
        /// How many were in `context.told()`.
        bytes: u32 = 0,
        ink: u32 = 0,
    } = .{},
    data: struct { what: What },

    const Context = core.Context(Page);
    const other: WindowIndex = .of(1);

    /// What it was told to do is a number, and there is nothing to free.
    pub fn deinit(_: *Page) void {}

    pub fn ask(page: *Page, context: *Context, falls: bool) void {
        if (!falls) return;
        switch (page.data.what) {
            .one, .again => context.paint_window(.main, context.on(.painted)),
            .two => {
                context.paint_window(.main, context.on(.painted_first));
                context.paint_window(.main, context.on(.painted));
            },
            .missing => context.paint_window(other, context.on(.painted)),
            .new, .new_and_close, .gone => {
                context.open_window(other, context.entity, .{
                    .title = "Other",
                    .size = .{ .width = 30, .height = 20 },
                });
                context.paint_window(other, context.on(.painted));
                if (page.data.what == .gone) context.close_window(other);
            },
        }
    }

    pub fn painted_first(page: *Page, _: *Context, _: stdx.WindowPicture) void {
        page.state.heard[1] += 1;
    }

    pub fn painted(page: *Page, context: *Context, picture: stdx.WindowPicture) void {
        page.state.heard[0] += 1;
        page.state.picture = picture;
        if (page.data.what == .new_and_close) context.close_window(other);
        const pixels = context.told();
        page.state.bytes = @intCast(pixels.len);
        for (pixels) |byte| page.state.ink += byte;
        const is_asking = page.data.what == .again and page.state.heard[0] < 3;
        if (is_asking) context.paint_window(.main, context.on(.painted));
    }

    pub fn describe(_: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{});
    }
};

const Result = struct { page: Page, asked: [2]u32 };

/// Each one is late enough for another frame.
const moments = moments: {
    var result: [12]platform.Moment = undefined;
    for (&result, 1..) |*moment, index| moment.* = .{ .time_ns = index * 20_000_000 };
    result[1].event = .{ .desktop = .{ .sleeps = true } };
    break :moments result;
};

/// The computer sleeps, which is when the page asks, and time goes on after it.
fn run(what: What, is_refused: bool) !Result {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .windows = 2,
        .sources = .{ .desktop = .{ .name = "Page" }, .is_scripted = true },
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{ .data = .{ .what = what } });
    ui.hear_sleep(page.on(.ask));
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{
        .size = .{ .width = 40, .height = 10 },
        .windows = 2,
        .open_at_start = 0,
    });
    defer app.deinit(allocator);
    app.target.refuses_pictures = is_refused;
    app.others[0].?.target.refuses_pictures = is_refused;
    try app.run(ui.view(), &moments);
    for ([_]*const gpu.Recorder{ &app.target, &app.others[0].?.target }) |target| {
        try expect_equal(0, target.pictures_alive);
    }
    return .{
        .page = ui.store.read(page).?.*,
        .asked = .{ app.target.picture_count, app.others[0].?.target.picture_count },
    };
}

test "painting: a window that is open is painted once, with all of its pixels" {
    const result = try run(.one, false);
    const state = &result.page.state;
    try expect_equal(1, state.heard[0]);
    try expect_equal([2]u32{ 1, 0 }, result.asked);
    try expect_equal(stdx.WindowPicture{ .width = 40, .height = 10 }, state.picture);
    try expect_equal(40 * 10 * 4, state.bytes);
    try expect_equal(0, state.ink);
}

test "painting: who asks again before the frame is heard instead" {
    const result = try run(.two, false);
    try expect_equal([2]u32{ 1, 0 }, result.page.state.heard);
    try expect_equal([2]u32{ 1, 0 }, result.asked);
}

test "painting: a window that has just opened waits for its first frame" {
    for ([_]What{ .new, .new_and_close }) |what| {
        const result = try run(what, false);
        const state = &result.page.state;
        try expect_equal(1, state.heard[0]);
        try expect_equal([2]u32{ 0, 1 }, result.asked);
        try expect_equal(stdx.WindowPicture{ .width = 30, .height = 20 }, state.picture);
        try expect_equal(30 * 20 * 4, state.bytes);
    }
}

test "painting: without a picture who asked hears so, once" {
    const cases = [_]struct { What, bool }{
        .{ .one, true }, .{ .missing, false }, .{ .gone, false },
    };
    for (cases) |case| {
        const result = try run(case[0], case[1]);
        const state = &result.page.state;
        try expect_equal(1, state.heard[0]);
        try std.testing.expect(!state.picture.is_painted());
        try expect_equal(0, state.bytes);
    }
    // It may ask for another one from there.
    const result = try run(.again, true);
    try expect_equal(3, result.page.state.heard[0]);
    try expect_equal([2]u32{ 3, 0 }, result.asked);
}

/// Its first frames do not have everything.
const Late = struct {
    is_asked: bool = false,
    draw_count: u32 = 0,
    painted_after: ?u32 = null,

    fn draw(
        context: *anyopaque,
        _: loop_zig.Frame,
        _: *scene.Scene,
    ) error{SceneFull}!loop_zig.Wish {
        const late: *Late = @ptrCast(@alignCast(context));
        late.draw_count += 1;
        return if (late.draw_count < 4) .incomplete else .animate;
    }

    fn take_opener(context: *anyopaque, opener: loop_zig.Opener) void {
        const late: *Late = @ptrCast(@alignCast(context));
        late.is_asked = opener.paint.?(opener.context, .main);
    }

    fn painted(
        context: *anyopaque,
        _: WindowIndex,
        picture: ?loop_zig.PaintedWindow,
    ) loop_zig.Reaction {
        const late: *Late = @ptrCast(@alignCast(context));
        if (late.painted_after == null and picture != null) late.painted_after = late.draw_count;
        return .same;
    }
};

test "painting: a frame that waits for a part of a photo is not the one that is painted" {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var late: Late = .{};
    try app.run(.{
        .context = &late,
        .draw = &Late.draw,
        .painted = &Late.painted,
        .windows = &Late.take_opener,
    }, moments[2..]);
    try std.testing.expect(late.is_asked);
    try expect_equal(4, late.painted_after);
    // And the ones that come after it are not painted again.
    try std.testing.expect(late.draw_count > 5);
    try expect_equal(1, app.target.picture_count);
}
