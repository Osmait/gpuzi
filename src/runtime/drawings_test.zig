//! What is drawn freely, through the same app as everything else: when its pixels are worked out
//! again, and when they are not.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const gpu = @import("gpu");
const platform = @import("platform");
const files = @import("test_fonts");
const Drawings = @import("drawings.zig").Drawings;
const expect_equal = std.testing.expectEqual;

const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        color: scene.Color = .{ .red = 200, .green = 0, .blue = 0 },
        above: f32 = 0,
        height: f32 = 40,
        points: u32 = 3,
        /// From one point to the next, to the right.
        step: f32 = 20,
        is_shown: bool = true,
        boxes: u32 = 0,
    } = .{},

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        const state = page.state;
        try builder.open(.{});
        try builder.leaf(.{ .style = .{ .height = .{ .points = state.above }, .shrink = 0 } });
        for (0..state.boxes) |_| try builder.leaf(.{
            .style = .{ .height = .{ .points = 1 }, .shrink = 0 },
            .fill = state.color,
        });
        if (state.is_shown) {
            var pen = try builder.open_drawing(.{
                .style = .{ .height = .{ .points = state.height }, .shrink = 0 },
            }, .{});
            for (0..state.points) |index| {
                const x = @as(f32, @floatFromInt(index)) * state.step;
                try pen.line(.{ x, if (index % 2 == 0) 5 else state.height - 5 });
            }
            try pen.paint(.{ .line = .{ .color = state.color, .width = 3 } });
            builder.close();
        }
        builder.close();
    }
};

fn count_strips(items: []const scene.Primitive) u32 {
    var count: u32 = 0;
    for (items) |item| count += @intFromBool(item.kind == .strip);
    return count;
}

test "drawings: its pixels are worked out once, and again only when its shape changes" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    const strips = count_strips(app.shown());
    try std.testing.expect(strips > 0);
    try expect_equal(1, ui.drawings.drawn_count);

    const Case = struct { state: @FieldType(Page, "state"), drawn_count: u64 };
    const cases = [_]Case{
        // Another color and another place are the same pixels.
        .{ .state = .{ .color = .{ .red = 0, .green = 9, .blue = 0 } }, .drawn_count = 1 },
        .{ .state = .{ .above = 13 }, .drawn_count = 1 },
        .{ .state = .{ .points = 4 }, .drawn_count = 2 },
        .{ .state = .{ .height = 50 }, .drawn_count = 3 },
        // It is still kept.
        .{ .state = .{}, .drawn_count = 3 },
        .{ .state = .{ .is_shown = false }, .drawn_count = 3 },
        .{ .state = .{}, .drawn_count = 3 },
    };
    for (cases) |case| {
        change(&ui, page, case.state);
        try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
        try expect_equal(case.drawn_count, ui.drawings.drawn_count);
        try expect_equal(case.state.is_shown, count_strips(app.shown()) > 0);
    }
    try expect_equal(strips, count_strips(app.shown()));
    try expect_equal(0, ui.drawings.refused_count);
}

fn change(ui: *Ui, page: core.Entity(Page), state: @FieldType(Page, "state")) void {
    var lease = ui.store.lease(page).?;
    defer lease.release();
    lease.value.state = state;
    lease.context.notify();
}

var refused_count: u32 = 0;
var refused_capacity: u32 = 0;

fn count_refusal(refusal: core.FrameRefusal) void {
    if (refusal.cause.full.pool != .primitives) return;
    refused_count += 1;
    refused_capacity = refusal.cause.full.capacity;
}

test "drawings: one that does not fit in the scene of this screen is left out, and told once" {
    const allocator = std.testing.allocator;
    refused_count = 0;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .on_refusal = &count_refusal,
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{ .state = .{ .points = 20 } });
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    const strips = count_strips(app.shown());
    try expect_equal(0, refused_count);
    // As many as it needs here, and on a screen with twice the pixels it needs more.
    for ([_]struct { u32, u32 }{ .{ 120, 0 }, .{ 240, 1 } }) |case| {
        var small: HeadlessApp = try .init(allocator, .{
            .scale_120 = case[0],
            .primitives_max = strips,
        });
        defer small.deinit(allocator);
        for (0..3) |step| {
            const color: scene.Color = .{ .red = @intCast(step + 1), .green = 0, .blue = 0 };
            change(&ui, page, .{ .points = 20, .color = color });
            try small.run(ui.view(), &.{.{ .time_ns = small.queue.time_last_ns + 1 }});
        }
        const is_seen = count_strips(small.shown()) > 0;
        try expect_equal(case[1] == 0, is_seen);
        try expect_equal(case[1], refused_count);
    }
}

test "drawings: one is left out with the inspector as without it, and the limit is the app's" {
    const allocator = std.testing.allocator;
    var strips: u32 = 1_024;
    // First with room for all, to know how many are needed, and then with only those.
    for ([_]struct { scale: u32, has_inspector: bool, is_seen: bool }{
        .{ .scale = 120, .has_inspector = false, .is_seen = true },
        .{ .scale = 120, .has_inspector = true, .is_seen = true },
        .{ .scale = 240, .has_inspector = false, .is_seen = false },
        .{ .scale = 240, .has_inspector = true, .is_seen = false },
    }) |case| {
        refused_count = 0;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Page, 1)},
            .fonts = if (case.has_inspector)
                .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} }
            else
                null,
            .inspector = if (case.has_inspector) .{} else null,
            .limits = .{ .primitives = strips },
            .on_refusal = &count_refusal,
        });
        defer ui.deinit(allocator);
        ui.show(try ui.store.create(Page, .{ .state = .{ .points = 20 } }));
        var app: HeadlessApp = try .init(allocator, .{ .scale_120 = case.scale });
        defer app.deinit(allocator);
        try app.run(ui.view(), &.{.{ .time_ns = 1 }});
        const count = count_strips(app.shown());
        try expect_equal(case.is_seen, count > 0);
        try expect_equal(@intFromBool(!case.is_seen), refused_count);
        if (case.is_seen) strips = count else try expect_equal(strips, refused_capacity);
    }
}

test "drawings: with little room the ones that leave come back, and a huge one is left out" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .drawings = .smallest,
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    const strips = count_strips(app.shown());
    for (0..40) |step| {
        change(&ui, page, .{ .points = @intCast(3 + step % 9) });
        try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
        try std.testing.expect(count_strips(app.shown()) > 0);
    }
    change(&ui, page, .{});
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    try expect_equal(strips, count_strips(app.shown()));
    try expect_equal(0, ui.drawings.refused_count);
}

/// Paints without a window, where the test says how much a frame may bring.
pub const Bench = struct {
    drawings: Drawings,
    glyphs: gpu.Glyphs,
    target: scene.Scene,
    staging: []u8,
    words: []u32,
    /// How many windows take turns to be painted.
    windows_count: u32 = 1,
    /// Something of the last frame has to wait for another one.
    waits: bool = false,

    pub fn init(limits: gpu.Glyphs.Limits, kept: Drawings.Limits) !Bench {
        const allocator = std.testing.allocator;
        var drawings: Drawings = try .init(allocator, kept);
        errdefer drawings.deinit(allocator);
        var glyphs: gpu.Glyphs = try .init(allocator, limits);
        errdefer glyphs.deinit(allocator);
        var target: scene.Scene = try .init(allocator, 32_768);
        errdefer target.deinit(allocator);
        const most = @max(limits.upload_bytes, limits.upload_bytes_max);
        const staging = try allocator.alloc(u8, most);
        errdefer allocator.free(staging);
        return .{
            .drawings = drawings,
            .glyphs = glyphs,
            .target = target,
            .staging = staging,
            .words = try allocator.alloc(u32, 32 * 1_024),
        };
    }

    pub fn deinit(bench: *Bench) void {
        const allocator = std.testing.allocator;
        bench.drawings.deinit(allocator);
        bench.glyphs.deinit(allocator);
        bench.target.deinit(allocator);
        allocator.free(bench.staging);
        allocator.free(bench.words);
    }

    /// Slanted lines that start in each of these places. Returns how many strips there are.
    fn frame(bench: *Bench, starts: []const f32, is_full: bool) !u32 {
        bench.drawings.start_image(bench.windows_count);
        bench.target.clear();
        bench.glyphs.start_frame(0, bench.staging[0..bench.glyphs.staging_wanted]);
        defer {
            bench.glyphs.submitted(0);
            bench.glyphs.rendered(0);
        }
        var writer: scene.drawing.Writer = .{ .words = bench.words };
        for (starts) |start| {
            try writer.move(.{ start, 1 });
            // Not only the place is another one, or they would all be the same shape.
            try writer.line(.{ start * 1.25 + 20, 30 });
            try writer.paint(.{ .line = .{ .color = .{ .red = 9, .green = 9, .blue = 9 } } });
        }
        writer.finish();
        const place: Drawings.Place = .{
            .corner = .{ 0, 0 },
            .width = 200,
            .height = 40,
            .clip = .everywhere,
            .opacity = 1,
            .before = .{},
            .scale = 1,
        };
        const shapes: scene.drawing.Shapes = .{ .words = bench.words[0..writer.count] };
        bench.drawings.paint(shapes, place, is_full, &bench.glyphs, &bench.target) catch |failure| {
            try expect_equal(error.UploadsFull, failure);
            bench.waits = true;
            return bench.target.count;
        };
        bench.waits = false;
        return bench.target.count;
    }
};

test "drawings: one that never fits is worked out once, and again only when it changes" {
    var bench: Bench = try .init(.smallest, .smallest);
    defer bench.deinit();
    for (1..4) |times| {
        try expect_equal(0, try bench.frame(&.{5}, false));
        try expect_equal(1, bench.drawings.drawn_count);
        try expect_equal(times, bench.drawings.refused_count);
        try expect_equal(false, bench.waits);
    }
    try expect_equal(0, try bench.frame(&.{6}, false));
    try expect_equal(2, bench.drawings.drawn_count);
}

test "drawings: shapes that are new in each frame are not left out for ever" {
    var bench: Bench = try .init(.{ .upload_bytes = 1_024 }, .{});
    defer bench.deinit();
    var starts: [12]f32 = undefined;
    var whole: u32 = 0;
    for (0..12) |frame| {
        // What waited for this one is not asked for any more.
        for (&starts, 0..) |*start, index| {
            start.* = @as(f32, @floatFromInt(index)) * 12 + @as(f32, @floatFromInt(frame)) * 0.37;
        }
        _ = try bench.frame(&starts, false);
        if (frame == 0) try expect_equal(true, bench.waits);
        whole = if (bench.waits) 0 else whole + 1;
    }
    try std.testing.expect(whole >= 6);
    try expect_equal(false, bench.glyphs.has_too_many_bytes());
    // It is only as large as it has to be.
    try std.testing.expect(bench.glyphs.staging_wanted <= 8 * 1_024);
}

test "drawings: with too much in every frame it is said, and not when it is only once" {
    const limits: gpu.Glyphs.Limits = .{ .upload_bytes = 1_024, .upload_bytes_max = 1 };
    var bench: Bench = try .init(limits, .{});
    defer bench.deinit();
    var starts: [12]f32 = undefined;
    for (0..120) |frame| {
        // The same ones again come little by little.
        const moved = @as(f32, @floatFromInt(if (frame < 60) 0 else frame)) * 0.37;
        for (&starts, 0..) |*start, index| {
            start.* = @as(f32, @floatFromInt(index)) * 12 + moved;
        }
        _ = try bench.frame(&starts, false);
        if (frame == 0) try expect_equal(true, bench.waits);
        if (frame == 59) try expect_equal(false, bench.waits);
        try expect_equal(frame == 119, bench.glyphs.has_too_many_bytes());
    }
    try expect_equal(1_024, bench.glyphs.staging_wanted);
}

test "drawings: when a frame can bring no more pixels, those that are there are painted" {
    var bench: Bench = try .init(.{ .uploads_max = 1 }, .smallest);
    defer bench.deinit();
    const strips = try bench.frame(&.{5}, false);
    try std.testing.expect(strips > 0);
    // The first two are new, and there is only room for one of them.
    const both = try bench.frame(&.{ 40, 80, 5 }, false);
    try expect_equal(true, bench.waits);
    try std.testing.expect(both > strips);
    // Something else used all of the frame before.
    const drawn_before = bench.drawings.drawn_count;
    try expect_equal(strips, try bench.frame(&.{ 120, 5 }, true));
    try expect_equal(true, bench.waits);
    // What cannot be shown is not worked out either.
    try expect_equal(drawn_before, bench.drawings.drawn_count);
    try std.testing.expect(try bench.frame(&.{ 120, 5 }, false) > strips);
    try expect_equal(false, bench.waits);
}

test "drawings: a thousand shapes that do not change are worked out once" {
    var bench: Bench = try .init(.{}, .{});
    defer bench.deinit();
    var starts: [1_000]f32 = undefined;
    for (&starts, 0..) |*start, index| start.* = @as(f32, @floatFromInt(index)) * 0.15;
    // The first frames may not have room for the pixels of all of them.
    for (0..20) |_| {
        _ = try bench.frame(&starts, false);
        if (!bench.waits) break;
    }
    const strips = bench.target.count;
    const drawn_count = bench.drawings.drawn_count;
    try std.testing.expect(drawn_count >= starts.len);
    for (0..5) |_| {
        try expect_equal(strips, try bench.frame(&starts, false));
        try expect_equal(false, bench.waits);
        try expect_equal(drawn_count, bench.drawings.drawn_count);
    }
}

test "drawings: with one shape more than are remembered, only that one is worked out again" {
    var bench: Bench = try .init(.{}, .{ .shapes_max = 40 });
    defer bench.deinit();
    var starts: [41]f32 = undefined;
    for (&starts, 0..) |*start, index| start.* = @floatFromInt(index * 4);
    const strips = try bench.frame(&starts, false);
    try expect_equal(false, bench.waits);
    try expect_equal(41, bench.drawings.drawn_count);
    try expect_equal(true, bench.drawings.has_too_many());
    for (1..6) |turn| {
        try expect_equal(strips, try bench.frame(&starts, false));
        // The one that had no room, and the one that leaves for it.
        try expect_equal(41 + 2 * turn, bench.drawings.drawn_count);
    }
    // One that is not seen any more gives its room to what comes.
    for (0..2) |_| _ = try bench.frame(starts[1..], false);
    const drawn_count = bench.drawings.drawn_count;
    _ = try bench.frame(starts[1..], false);
    try expect_equal(drawn_count, bench.drawings.drawn_count);
    try expect_equal(false, bench.drawings.has_too_many());
}

test "drawings: with few strips for all of them, those that have room stay" {
    var bench: Bench = try .init(.{}, .{
        .strips_max = 256,
        .raster = .{ .strips_max = 256 },
    });
    defer bench.deinit();
    var starts: [40]f32 = undefined;
    for (&starts, 0..) |*start, index| start.* = @floatFromInt(index * 4);
    const strips = try bench.frame(&starts, false);
    try std.testing.expect(strips > 256);
    const first = bench.drawings.drawn_count;
    try expect_equal(strips, try bench.frame(&starts, false));
    const again = bench.drawings.drawn_count - first;
    // As many as have no room, and not all.
    try std.testing.expect(again > 0 and again < starts.len);
}

test "drawings: two windows that need more than are remembered do not send each other away" {
    var bench: Bench = try .init(.{}, .{ .shapes_max = 40 });
    defer bench.deinit();
    bench.windows_count = 2;
    var starts: [60]f32 = undefined;
    for (&starts, 0..) |*start, index| start.* = @floatFromInt(index * 2);
    for (0..3) |_| for ([_][]const f32{ starts[0..30], starts[30..] }) |window| {
        _ = try bench.frame(window, false);
    };
    const drawn_count = bench.drawings.drawn_count;
    _ = try bench.frame(starts[0..30], false);
    try expect_equal(drawn_count, bench.drawings.drawn_count);
}

test "drawings: one that moves does not make the others be worked out again" {
    var bench: Bench = try .init(.{}, .smallest);
    defer bench.deinit();
    for (0..300) |step| {
        const moving = 60 + @as(f32, @floatFromInt(step)) * 0.25;
        try std.testing.expect(try bench.frame(&.{ 5, 20, 40, moving }, false) > 0);
        try expect_equal(3 + step + 1, bench.drawings.drawn_count);
    }
}

fn count_sheet(refusal: core.FrameRefusal) void {
    if (refusal.cause.full.pool == .drawing_sheet) refused_count += 1;
}

test "drawings: a shape with more pixels than its sheet is left out, and told once" {
    const allocator = std.testing.allocator;
    refused_count = 0;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        // Little room for the pixels, and enough for everything else.
        .drawings = .{ .raster = .{ .sheet_size = 8 * 1_024 } },
        .on_refusal = &count_sheet,
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 300, .height = 300 } });
    defer app.deinit(allocator);
    // It fits, then it does not three times, and the same again.
    for ([_]u32{ 0, 1, 2 }) |told| {
        change(&ui, page, .{});
        try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
        try std.testing.expect(count_strips(app.shown()) > 0);
        try expect_equal(told, refused_count);
        if (told == 2) break;
        for (0..3) |step| {
            const color: scene.Color = .{ .red = @intCast(step + 1), .green = 0, .blue = 0 };
            const dense: @FieldType(Page, "state") = .{
                .points = 40,
                .step = 6,
                .height = 250,
                .color = color,
            };
            change(&ui, page, dense);
            try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
            try expect_equal(0, count_strips(app.shown()));
            try expect_equal(told + 1, refused_count);
        }
    }
}

test "drawings: an app without letters keeps its last scene when the next one is refused" {
    const allocator = std.testing.allocator;
    refused_count = 0;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .limits = .{ .primitives = 48 },
        .on_refusal = &count_refusal,
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
    const strips = count_strips(app.shown());
    try std.testing.expect(strips > 0);
    // The drawing goes, and what comes is more than fits.
    change(&ui, page, .{ .is_shown = false, .boxes = 60 });
    const time_ns = app.queue.time_last_ns + 1;
    const again: platform.Input = .{ .reset = .{} };
    try app.run(ui.view(), &.{.{ .time_ns = time_ns, .event = .{ .input = again } }});
    try std.testing.expect(refused_count > 0);
}

/// One shape in a drawing that starts at `corner`, of which `clip` is seen.
fn paint_one(bench: *Bench, from: [2]f32, to: [2]f32, place: Drawings.Place) !u32 {
    bench.drawings.start_image(1);
    bench.target.clear();
    bench.glyphs.start_frame(0, bench.staging);
    defer {
        bench.glyphs.submitted(0);
        bench.glyphs.rendered(0);
    }
    var writer: scene.drawing.Writer = .{ .words = bench.words };
    try writer.move(from);
    try writer.cubic(.{ from[0] + 40, from[1] }, .{ to[0] - 40, to[1] }, to);
    try writer.paint(.{ .line = .{ .color = .{ .red = 9, .green = 9, .blue = 9 } } });
    const shapes: scene.drawing.Shapes = .{ .words = bench.words[0..writer.count] };
    try bench.drawings.paint(shapes, place, false, &bench.glyphs, &bench.target);
    return bench.target.count;
}

const wide: Drawings.Place = .{
    .corner = .{ 0, 0 },
    .width = 800,
    .height = 600,
    .clip = .from(.{ .x = 0, .y = 0, .width = 800, .height = 600 }),
    .opacity = 1,
    .before = .{},
    .scale = 1,
};

test "drawings: a shape that moves inside of its drawing is not worked out again" {
    var bench: Bench = try .init(.{}, .{});
    defer bench.deinit();
    const strips = try paint_one(&bench, .{ 20.25, 30.5 }, .{ 180.5, 90 }, wide);
    try std.testing.expect(strips > 0);
    const first = bench.target.items()[0].bounds;
    for ([_][2]f32{ .{ 24, 40 }, .{ 311, 0 }, .{ 3, 402 } }) |by| {
        const from = [2]f32{ 20.25 + by[0], 30.5 + by[1] };
        const to = [2]f32{ 180.5 + by[0], 90 + by[1] };
        try expect_equal(strips, try paint_one(&bench, from, to, wide));
        try expect_equal(1, bench.drawings.drawn_count);
        const moved = bench.target.items()[0].bounds;
        try expect_equal(first[0] + by[0], moved[0]);
        try expect_equal(first[1] + by[1], moved[1]);
    }
    // A part of a pixel is another shape.
    _ = try paint_one(&bench, .{ 20.5, 30.5 }, .{ 180.75, 90 }, wide);
    try expect_equal(2, bench.drawings.drawn_count);
}

test "drawings: what is seen of a shape is there, however far it is from where it starts" {
    var bench: Bench = try .init(.{}, .{});
    defer bench.deinit();
    // In a drawing that is wider than what is worked out at once, and scrolled to its middle.
    for ([_]f32{ 0, -6_000, -11_300 }) |x| {
        var place = wide;
        place.corner = .{ x, 0 };
        place.width = 12_000;
        const strips = try paint_one(&bench, .{ 0, 20 }, .{ 12_000, 300 }, place);
        try std.testing.expect(strips > 0);
        var left: f32 = 800;
        var right: f32 = 0;
        for (bench.target.items()) |strip| {
            left = @min(left, strip.bounds[0]);
            right = @max(right, strip.bounds[0] + strip.bounds[2]);
        }
        // From one side of the window to the other.
        try std.testing.expect(left <= 0 and right >= @min(800, x + 12_000));
    }
    // And one that starts far to the left of its own drawing.
    try std.testing.expect(try paint_one(&bench, .{ -9_000, 20 }, .{ 700, 300 }, wide) > 0);
    try expect_equal(0, bench.drawings.refused_count);
}

test "drawings: a shape with a point as far as a number goes is still seen" {
    var bench: Bench = try .init(.{}, .{});
    defer bench.deinit();
    for ([_]f32{ 1e6, 1e12, 1e30, 3e38 }) |far| {
        for ([_]f32{ 1, 2 }) |scale| {
            var place = wide;
            // At twice the size the largest one is no number any more, and nothing may break.
            place.before = .{ .a = scale, .d = scale };
            for ([_][2]f32{ .{ -far, 20 }, .{ 20, -far } }) |from| {
                const strips = try paint_one(&bench, from, .{ 300, 200 }, place);
                if (far * scale <= 1e6) try std.testing.expect(strips > 0);
            }
        }
    }
}

test "drawings: a box goes to whole pixels, inside of its drawing, and brings no pixels" {
    var bench: Bench = try .init(.smallest, .smallest);
    defer bench.deinit();
    const blue: scene.Color = .{ .red = 1, .green = 2, .blue = 200 };
    var writer: scene.drawing.Writer = .{ .words = bench.words };
    try writer.box(.{ 1, 2 }, .{ 3.3, 4 }, .{ .color = blue, .radius = 2 });
    // Thinner than a pixel, without any size, without color, out of the drawing and out of sight.
    try writer.box(.{ 5, 5 }, .{ 0.01, 1 }, .{ .color = blue });
    try writer.box(.{ 5, 5 }, .{ 0, 1 }, .{ .color = blue });
    try writer.box(.{ 5, 5 }, .{ 1, 1 }, .{ .color = .transparent });
    try writer.box(.{ 300, 0 }, .{ 9, 9 }, .{ .color = blue });
    try writer.box(.{ 0, 48 }, .{ 9, 1 }, .{ .color = blue });
    // As large as a number may be.
    const huge = std.math.floatMax(f32);
    try writer.box(.{ -huge, -huge }, .{ huge, huge }, .{ .color = blue, .radius = huge });
    try writer.box(.{ -10, -10 }, .{ huge, huge }, .{ .color = blue, .radius = huge });
    bench.target.clear();
    bench.glyphs.start_frame(0, bench.staging);
    const place: Drawings.Place = .{
        .corner = .{ 100, 50 },
        .width = 200,
        .height = 80,
        .clip = .{ .left = 0, .top = 0, .right = 1_000, .bottom = 120 },
        .opacity = 0.5,
        .before = .{ .a = 2, .e = 1 },
        .scale = 1.5,
    };
    const shapes: scene.drawing.Shapes = .{ .words = bench.words[0..writer.count] };
    // Also when the frame can bring no more pixels.
    try bench.drawings.paint(shapes, place, true, &bench.glyphs, &bench.target);
    try expect_equal(0, bench.glyphs.uploads().len);
    const painted = bench.target.items();
    try expect_equal(3, painted.len);
    const first = painted[0];
    try expect_equal(.rectangle, first.kind);
    // From 4.5 to 14.4, and from 3 to 9.
    try expect_equal([4]f32{ 105, 53, 9, 6 }, first.bounds);
    try expect_equal(3, first.parameters[0]);
    try expect_equal(128, first.color.alpha);
    try expect_equal([4]f32{ 117, 58, 1, 1 }, painted[1].bounds);
    for (painted) |primitive| {
        try expect_equal(100, primitive.clip.left);
        try expect_equal(300, primitive.clip.right);
        try expect_equal(120, primitive.clip.bottom);
    }
    const whole = painted[2].bounds;
    try std.testing.expect(whole[0] <= 100 and whole[0] + whole[2] >= 300);
}

/// Shapes of every kind that depend on the seed, some of them twice.
pub fn draw_many(writer: *scene.drawing.Writer, seed: u64) !void {
    var random: std.Random.DefaultPrng = .init(seed);
    const prng = random.random();
    const color: scene.Color = .{ .red = 200, .green = 9, .blue = 9 };
    for (0..prng.uintLessThan(u32, 60)) |_| {
        const x = prng.float(f32) * 500;
        const y = prng.float(f32) * 300;
        // Now and then more than a helper has room for at once.
        const is_long = prng.uintLessThan(u32, 40) == 0;
        const points = 1 + prng.uintLessThan(u32, if (is_long) 5_000 else 30);
        const times = 1 + prng.uintLessThan(u32, 2);
        const shape = prng.int(u64);
        for (0..times) |_| {
            var own: std.Random.DefaultPrng = .init(shape);
            try writer.move(.{ x, y });
            for (0..points) |_| {
                const step = [2]f32{ own.random().float(f32) * 90, own.random().float(f32) * 90 };
                try writer.line(.{ x + step[0], y + step[1] });
            }
            const what = own.random().uintLessThan(u32, 3);
            try writer.paint(.{
                .fill = if (what == 0) null else .{ .color = color },
                .line = if (what == 1) null else .{ .color = color, .width = 2 },
            });
        }
    }
    writer.finish();
}

test "drawings: with help each image is the same, bit by bit" {
    const allocator = std.testing.allocator;
    const words = try allocator.alloc(u32, 256 * 1_024);
    defer allocator.free(words);
    // Without room for much, some shapes are refused, leave, or wait for another image.
    const tight: gpu.Glyphs.Limits = .{ .letters_side = 256, .upload_bytes = 16 * 1_024 };
    for ([_]gpu.Glyphs.Limits{ .{}, tight }) |limits| {
        var alone: Bench = try .init(limits, .{ .helpers = 0, .shapes_max = 64 });
        defer alone.deinit();
        var helped: Bench = try .init(limits, .{ .helpers = 3, .shapes_max = 64 });
        defer helped.deinit();
        for (0..150) |image| {
            // Every other one repeats what was there.
            var writer: scene.drawing.Writer = .{ .words = words };
            try draw_many(&writer, image / 2);
            const shapes: scene.drawing.Shapes = .{ .words = words[0..writer.count] };
            const place: Drawings.Place = .{
                .corner = .{ 0, 0 },
                .width = 500,
                .height = 300,
                .clip = .everywhere,
                .opacity = 1,
                .before = .{},
                .scale = 1,
            };
            for ([_]*Bench{ &alone, &helped }) |bench| {
                bench.drawings.start_image(1);
                bench.target.clear();
                bench.glyphs.start_frame(0, bench.staging[0..bench.glyphs.staging_wanted]);
                if (bench == &helped) {
                    try std.testing.expect(bench.drawings.look_ahead(shapes, place));
                    bench.drawings.work_ahead(&bench.glyphs);
                }
                bench.waits = if (bench.drawings.paint(
                    shapes,
                    place,
                    false,
                    &bench.glyphs,
                    &bench.target,
                )) false else |failure| failure == error.UploadsFull;
            }
            defer for ([_]*Bench{ &alone, &helped }) |bench| {
                bench.glyphs.submitted(0);
                bench.glyphs.rendered(0);
            };
            try std.testing.expectEqualSlices(
                u8,
                std.mem.sliceAsBytes(alone.target.items()),
                std.mem.sliceAsBytes(helped.target.items()),
            );
            const used = alone.glyphs.staging_used;
            try expect_equal(used, helped.glyphs.staging_used);
            try std.testing.expectEqualSlices(u8, alone.staging[0..used], helped.staging[0..used]);
            try expect_equal(alone.waits, helped.waits);
            try expect_equal(alone.drawings.drawn_count, helped.drawings.drawn_count);
            try expect_equal(alone.drawings.refused_count, helped.drawings.refused_count);
        }
        const crew = helped.drawings.crew.?;
        try std.testing.expect(crew.threads_count > 0 or crew.has_started);
    }
}

test "drawings: an app gets help from its limit of words on, and not before" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = null,
        .drawings = .{ .ahead_words = 100 },
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    const crew = ui.drawings.crew.?;
    // Three points are few words, sixty are more than a hundred, and again.
    for ([_]u32{ 3, 60, 3 }, [_]u32{ 0, 1, 1 }) |points, images| {
        change(&ui, page, .{ .points = points });
        const drawn_before = ui.drawings.drawn_count;
        try app.run(ui.view(), &.{.{ .time_ns = app.queue.time_last_ns + 1 }});
        try expect_equal(images, crew.image);
        try expect_equal(images > 0, crew.has_started);
        try std.testing.expect(count_strips(app.shown()) > 0);
        try std.testing.expect(points == 3 or ui.drawings.drawn_count == drawn_before + 1);
    }
}
