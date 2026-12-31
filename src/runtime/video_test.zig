//! What an app shows that changes many times each second, as the app sees it (ADR 0130).

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const pixels: [16]u8 = @splat(200);
const small: stdx.VideoFrame = .{
    .width = 2,
    .height = 2,
    .what = .{ .rgba = .{ .bytes = &pixels, .row_bytes = 8 } },
};

/// Shows the first video, and each click brings a frame of one of them.
const Player = struct {
    state: struct { next: stdx.VideoIndex = 0 } = .{},

    pub fn play(player: *Player, context: *core.Context(Player)) void {
        context.show_video(player.state.next, small) catch unreachable;
    }

    pub fn stop(_: *Player, context: *core.Context(Player)) void {
        context.show_video(0, null) catch unreachable;
    }

    pub fn describe(
        _: *const Player,
        context: *const core.Context(Player),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .direction = .row } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 50 } },
            .image = .video(0),
            .radius = 10,
            .paint = &.{ .fit = .contain },
            .on_click = context.on(.play),
        });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 50 } },
            .on_click = context.on(.stop),
        });
        builder.close();
    }
};

fn start(allocator: std.mem.Allocator) !Ui {
    const room: stdx.VideoRoom = .{ .width_max = 4, .height_max = 4, .kind = .pixels };
    return .init(allocator, .{
        .entities = &.{.of(Player, 1)},
        .fonts = null,
        .videos = .{ room, room, null, null },
    });
}

fn click(app: *HeadlessApp, ui: *Ui, x: f32) !void {
    try app.run(ui.view(), &.{
        .{ .time_ns = 100_000_000, .event = .{ .input = .{
            .pointer_entered = .{ .x = x, .y = 25 },
        } } },
        .{ .time_ns = 200_000_000, .event = .{ .input = .{ .button_pressed = .left } } },
        .{ .time_ns = 300_000_000, .event = .{ .input = .{ .button_released = .left } } },
        .{ .time_ns = 400_000_000 },
    });
}

fn video_in(app: *const HeadlessApp) ?scene.Primitive {
    for (app.content.items()) |primitive| if (primitive.kind == .video) return primitive;
    return null;
}

test "video: a frame is seen without describing anything again, and nothing after the last one" {
    const allocator = std.testing.allocator;
    var ui = try start(allocator);
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Player, .{}));
    // Twice as many pixels, which its corners follow.
    var app: HeadlessApp = try .init(allocator, .{ .scale_120 = 240 });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = 50_000_000 }});
    try expect(video_in(&app) == null);
    const before = app.frame_count;
    try click(&app, &ui, 25);
    try expect(app.frame_count > before);
    const shown = video_in(&app).?;
    // In the middle of its box, with its own shape.
    try expect_equal([4]f32{ 50, 0, 100, 100 }, shown.bounds);
    try expect_equal(20, shown.parameters[0]);
    try click(&app, &ui, 150);
    try expect(video_in(&app) == null);
}

test "video: a window that does not show the one that changed draws nothing" {
    const allocator = std.testing.allocator;
    var counts: [2]u32 = undefined;
    for (&counts, 0..) |*count, index| {
        var ui = try start(allocator);
        defer ui.deinit(allocator);
        const state: @FieldType(Player, "state") = .{ .next = @intCast(index) };
        ui.show(try ui.store.create(Player, .{ .state = state }));
        var app: HeadlessApp = try .init(allocator, .{});
        defer app.deinit(allocator);
        try click(&app, &ui, 25);
        count.* = app.frame_count;
    }
    try expect_equal(counts[1] + 1, counts[0]);
}

/// A list that is lower than what is in it, with the place of a view of the system.
const Holder = struct {
    state: struct {} = .{},

    pub fn show(_: *Holder, context: *core.Context(Holder)) void {
        // Nobody looks inside, and on a Mac this test is not for an object that is not one.
        context.show_native_view(3, some_view());
    }

    pub fn describe(
        _: *const Holder,
        context: *const core.Context(Holder),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .padding = .all(10) }, .on_click = context.on(.show) });
        try builder.open(.{
            .style = .{ .width = .{ .points = 200 }, .height = .{ .points = 30 } },
            .clips = true,
        });
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = 100 },
                .height = .{ .points = 50 },
                .shrink = 0,
            },
            .image = .native_view(3),
        });
        builder.close();
        builder.close();
    }
};

fn some_view() *anyopaque {
    if (builtin.os.tag == .macos) {
        const view = stdx.objc.new("NSObject");
        // Who shows it keeps it.
        _ = stdx.objc.send(stdx.objc.Id, view, "autorelease", .{});
        return @ptrCast(view.?);
    }
    const Nothing = struct {
        var byte: u8 = 0;
    };
    return &Nothing.byte;
}

test "video: a view of the system gets the place of its element once the app gives it" {
    const allocator = std.testing.allocator;
    const pool = if (builtin.os.tag == .macos) stdx.objc.Pool.start() else {};
    defer if (builtin.os.tag == .macos) pool.end();
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Holder, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Holder, .{}));
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = 50_000_000 }});
    try expect(app.native_views[3] == null);
    try click(&app, &ui, 25);
    const shown = app.native_views[3].?;
    try expect_equal([4]f32{ 10, 10, 100, 50 }, shown.place.bounds);
    try expect_equal([4]f32{ 10, 10, 100, 30 }, shown.place.seen().?);
    ui.show_native_view(3, null);
    try app.run(ui.view(), &.{.{ .time_ns = 500_000_000 }});
    try expect(app.native_views[3] == null);
}

test "video: the names of the videos are of no image" {
    for (0..stdx.videos_max) |index| {
        const which: stdx.VideoIndex = @intCast(index);
        try expect_equal(which, core.Image.video(which).video_index().?);
    }
    try expect_equal(null, core.Image.none.video_index());
    const number = @backingInt(core.Image.video(stdx.videos_max - 1)) - 1;
    const next: core.Image = @fromBackingInt(number);
    try expect_equal(null, next.video_index());
}

/// A view of the system between two elements that have as much room as it, and that start where the
/// app says.
const Thirds = struct {
    state: struct { shift: f32 = 0 } = .{},

    pub fn show(_: *Thirds, context: *core.Context(Thirds)) void {
        context.show_native_view(3, some_view());
    }

    pub fn describe(
        thirds: *const Thirds,
        context: *const core.Context(Thirds),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{
            .style = .{
                .width = .{ .points = 200 },
                .height = .{ .points = 100 },
                .padding = .{ .top = thirds.state.shift },
            },
            .on_click = context.on(.show),
        });
        try builder.leaf(.{ .style = .{ .grow = 1 } });
        try builder.leaf(.{ .style = .{ .grow = 1 }, .image = .native_view(3) });
        try builder.leaf(.{ .style = .{ .grow = 1 } });
        builder.close();
    }
};

test "video: a view of the system is at whole pixels, as an image is" {
    const allocator = std.testing.allocator;
    const pool = if (builtin.os.tag == .macos) stdx.objc.Pool.start() else {};
    defer if (builtin.os.tag == .macos) pool.end();
    for ([_]u32{ 120, 180, 240 }) |scale_120| {
        const scale = @as(f32, @floatFromInt(scale_120)) / 120;
        var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Thirds, 1)}, .fonts = null });
        defer ui.deinit(allocator);
        ui.show(try ui.store.create(Thirds, .{ .state = .{ .shift = 10.3 } }));
        var app: HeadlessApp = try .init(allocator, .{ .scale_120 = scale_120 });
        defer app.deinit(allocator);
        try app.run(ui.view(), &.{.{ .time_ns = 50_000_000 }});
        try click(&app, &ui, 25);
        const place = app.native_views[3].?.place;
        const seen = place.seen().?;
        try expect(seen[3] > 20);
        for (place.bounds ++ seen) |side| {
            try std.testing.expectApproxEqAbs(@round(side * scale), side * scale, 0.001);
        }
    }
}
