//! A view that lays out by its own size, as a chart or a treemap does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const Chart = struct {
    const Context = core.Context(Chart);

    state: struct {},
    /// The sizes that it saw, one each time that it was described.
    data: struct { seen: *std.ArrayList(?[2]f32) },

    pub fn deinit(_: *Chart) void {}

    pub fn describe(chart: *const Chart, context: *const Context, builder: *core.Builder) !void {
        chart.data.seen.appendAssumeCapacity(context.size_of(1));
        try builder.open(.{ .style = .{ .padding = .all(10) } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .grow = 1 },
            .keys = &.{ .measures_size = true },
        });
        builder.close();
    }
};

test "measure: a view that measures a box is described again when the box changes size" {
    const allocator = std.testing.allocator;
    var seen: std.ArrayList(?[2]f32) = try .initCapacity(allocator, 16);
    defer seen.deinit(allocator);
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Chart, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Chart, .{ .state = .{}, .data = .{ .seen = &seen } }));
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 60 } });
    defer app.deinit(allocator);
    const wide: platform.Geometry = .{ .size = .{ .width = 200, .height = 60 }, .scale_120 = 120 };
    try app.run(ui.view(), &.{
        .{ .time_ns = 1 },
        .{ .time_ns = 2 },
        .{ .time_ns = 3, .event = .{ .geometry = wide } },
        .{ .time_ns = 4 },
        .{ .time_ns = 5 },
    });
    // First nothing is known; after the first layout it is, and after the window grows too.
    const items = seen.items;
    try expect_equal(null, items[0]);
    try expect_equal([2]f32{ 80, 40 }, items[1].?);
    try expect_equal([2]f32{ 180, 40 }, items[items.len - 1].?);
    try expect_equal(3, items.len);
}

/// A box that may not be there, and a mark above it that is as far up as the box is tall.
const Lift = struct {
    const Context = core.Context(Lift);

    state: struct { has_box: bool = true },
    data: struct { seen: *std.ArrayList(?[2]f32) },

    pub fn deinit(_: *Lift) void {}

    pub fn take_out(lift: *Lift, context: *Context) void {
        lift.state.has_box = false;
        context.notify();
    }

    pub fn describe(lift: *const Lift, context: *const Context, builder: *core.Builder) !void {
        lift.data.seen.appendAssumeCapacity(context.size_of(1));
        try builder.open(.{});
        if (lift.state.has_box) {
            // The one that is measured goes with the one around it.
            try builder.open(.{ .key = 2 });
            try builder.leaf(.{
                .key = 1,
                .style = .{ .height = .{ .points = 30 } },
                .keys = &.{ .measures_size = true },
            });
            builder.close();
        }
        builder.close();
    }
};

test "measure: a view that measured a box is described again without it once the box is gone" {
    const allocator = std.testing.allocator;
    var seen: std.ArrayList(?[2]f32) = try .initCapacity(allocator, 16);
    defer seen.deinit(allocator);
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Lift, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const lift = try ui.store.create(Lift, .{ .state = .{}, .data = .{ .seen = &seen } });
    ui.show(lift);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 60 } });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 }, .{ .time_ns = 3 } });
    try expect_equal([2]f32{ 100, 30 }, seen.getLast().?);
    const before = seen.items.len;
    {
        var lease = ui.store.lease(lift).?;
        defer lease.release();
        lease.value.take_out(&lease.context);
    }
    try app.run(ui.view(), &.{ .{ .time_ns = 4 }, .{ .time_ns = 5 }, .{ .time_ns = 6 } });
    // Once to take it out, as tall as it was, and once more, without it. Then it rests.
    try expect_equal(before + 2, seen.items.len);
    try expect_equal([2]f32{ 100, 30 }, seen.items[before].?);
    try expect_equal(null, seen.getLast());
}

/// Ten rows of 10 in a list that shows three.
const Rows = struct {
    const Context = core.Context(Rows);

    state: struct { scrolled: ?[2]f64 = null, other: ?[2]f64 = null } = .{},

    pub fn ask(rows: *Rows, context: *Context) void {
        rows.state = .{ .scrolled = context.scroll_of(1), .other = context.scroll_of(2) };
    }

    pub fn describe(_: *const Rows, _: *const Context, builder: *core.Builder) !void {
        const rows = try builder.open_rows(.{
            .key = 1,
            .style = .{ .height = .{ .points = 30 } },
            .scroll = &.{},
        }, .{ .count = 10, .row_height = 10 });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = 2 + row,
            .style = .{ .height = .{ .points = 10 } },
        });
        builder.close();
    }
};

test "measure: a view knows how far its list is scrolled" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Rows, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const rows = try ui.store.create(Rows, .{});
    ui.show(rows);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 30 } });
    defer app.deinit(allocator);
    for ([_]f32{ 0, 24, 1_000 }, [_]f64{ 0, 24, 70 }, 1..) |distance, wanted, turn| {
        const time_ns = turn * std.time.ns_per_s;
        try app.run(ui.view(), &.{
            .{ .time_ns = time_ns, .event = .{ .input = .{
                .pointer_entered = .{ .x = 5, .y = 5 },
            } } },
            .{ .time_ns = time_ns + 1 },
            .{ .time_ns = time_ns + 2, .event = .{ .input = .{
                .scrolled = .{ .x = 0, .y = distance },
            } } },
            .{ .time_ns = time_ns + 3 },
            .{ .time_ns = time_ns + 4 },
        });
        _ = ui.store.dispatch(rows.on(.ask));
        const state = ui.store.read(rows).?.state;
        try expect_equal([2]f64{ 0, wanted }, state.scrolled);
        try expect_equal(null, state.other);
    }
}

/// Two chats of rows that are 10, 20 and 30 tall, one at a time. Each one keeps its place.
const Chats = struct {
    const Context = core.Context(Chats);

    state: struct { chosen: u8 = 0, places: [2]?core.RowPlace = @splat(null) } = .{},

    pub fn change(chats: *Chats, context: *Context) void {
        const state = &chats.state;
        state.places[state.chosen] = context.row_place(1 + state.chosen);
        state.chosen = 1 - state.chosen;
        context.notify();
    }

    pub fn describe(chats: *const Chats, _: *const Context, builder: *core.Builder) !void {
        const state = &chats.state;
        const rows = try builder.open_measured_rows(.{
            .key = 1 + state.chosen,
            .style = .{ .height = .{ .points = 45 } },
            .scroll = &.{},
        }, .{
            .count = 30,
            .least_height = 10,
            .stays = .at_its_end,
            .opens_at = state.places[state.chosen],
        });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = 10 + row,
            .style = .{ .height = .{ .points = @floatFromInt(10 * (1 + row % 3)) } },
        });
        builder.close();
    }
};

test "measure: a list opens where it was left" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Chats, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const chats = try ui.store.create(Chats, .{});
    ui.show(chats);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 45 } });
    defer app.deinit(allocator);
    const lists = [_]core.ElementId{
        .{ .view = chats.handle, .key = 1 },
        .{ .view = chats.handle, .key = 2 },
    };
    try app.run(ui.view(), &.{
        .{ .time_ns = 1, .event = .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } } },
        .{ .time_ns = 2 },
        .{ .time_ns = 3 },
        .{ .time_ns = 4, .event = .{ .input = .{ .scrolled = .{ .x = 0, .y = -72 } } } },
        .{ .time_ns = 5 },
        .{ .time_ns = 6 },
    });
    // The last rows are 10, 20 and 30 tall, so 72 points up from the end it is in the third row
    // from the last three.
    const left = ui.frame_of(.main).row_place(lists[0]).?;
    try expect_equal(24, left.number);
    try expect_equal(3, left.hidden);
    try expect_equal(false, left.is_at_end);
    try change(&ui, &app, chats, 1);
    try expect_equal(true, ui.frame_of(.main).row_place(lists[1]).?.is_at_end);
    try expect_equal(null, ui.frame_of(.main).row_place(lists[0]));
    try change(&ui, &app, chats, 2);
    try expect_equal(left, ui.frame_of(.main).row_place(lists[0]).?);
}

fn change(ui: *Ui, app: *HeadlessApp, chats: core.Entity(Chats), second: u64) !void {
    _ = ui.store.dispatch(chats.on(.change));
    var script: [5]platform.Moment = undefined;
    for (&script, 0..) |*moment, number| {
        moment.* = .{ .time_ns = second * std.time.ns_per_s + number * std.time.ns_per_ms };
    }
    try app.run(ui.view(), &script);
}

/// Says which row is the first one that is seen, and moves the end when it is there.
const Index = struct {
    const Context = core.Context(Index);

    /// `is_inside`: the list is in another element, so it is made again.
    state: struct { count: u32 = 2, jumps: bool = false, is_inside: bool = false } = .{},
    data: struct { said: *?core.RowPlace, described: *u32 },

    /// Both are of the test.
    pub fn deinit(_: *Index) void {}

    pub fn describe(index: *const Index, context: *const Context, builder: *core.Builder) !void {
        const place = context.row_place(1);
        index.data.said.* = place;
        index.data.described.* += 1;
        const is_at_end = place != null and place.?.is_at_end;
        const more: u32 = @intFromBool(index.state.jumps and is_at_end);
        try builder.open(.{ .style = .{ .direction = .column } });
        defer builder.close();
        if (index.state.is_inside) try builder.open(.{ .style = .{ .direction = .column } });
        defer if (index.state.is_inside) builder.close();
        const rows = try builder.open_measured_rows(.{
            .key = 1,
            .style = .{ .height = .{ .points = 45 } },
            .scroll = &.{},
        }, .{ .count = index.state.count + more, .least_height = 10 });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = 10 + row,
            .style = .{ .height = .{ .points = 20 } },
        });
        builder.close();
    }
};

test "measure: a view that reads the place of its list is described again when it is another" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Index, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    var said: ?core.RowPlace = null;
    var described: u32 = 0;
    const index = try ui.store.create(Index, .{ .data = .{
        .said = &said,
        .described = &described,
    } });
    ui.show(index);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 45 } });
    defer app.deinit(allocator);
    const rests = [_]platform.Moment{ .{ .time_ns = 1 }, .{ .time_ns = 2 }, .{ .time_ns = 3 } };
    try app.run(ui.view(), &rests);
    // Two rows of 20 fit in 45.
    try expect_equal(true, said.?.is_at_end);
    // More rows come, and the end is no longer seen.
    try set_index(&ui, index, .{ .count = 5 });
    try app.run(ui.view(), &moments_at(1));
    try expect_equal(false, said.?.is_at_end);
    // The rows that are described are enough for this, and nobody says `notify`.
    for ([_]f32{ 25, 1_000 }, [_]i64{ 1, 2 }, [_]bool{ false, true }, 2..) |by, row, is_end, at| {
        var moments = moments_at(at);
        moments[0].event = .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } };
        moments[1].event = .{ .input = .{ .scrolled = .{ .x = 0, .y = by } } };
        try app.run(ui.view(), &moments);
        try expect_equal(row, said.?.number);
        try expect_equal(is_end, said.?.is_at_end);
    }
    // Part of a row is not another place.
    described = 0;
    var moments = moments_at(4);
    moments[0].event = .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } };
    moments[1].event = .{ .input = .{ .scrolled = .{ .x = 0, .y = -5 } } };
    moments[2].event = .{ .input = .{ .scrolled = .{ .x = 0, .y = -5 } } };
    try app.run(ui.view(), &moments);
    try expect_equal(1, described);
}

test "measure: a view is told the place of its list when that list is made again" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Index, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    var said: ?core.RowPlace = null;
    var described: u32 = 0;
    const index = try ui.store.create(Index, .{ .state = .{ .count = 9 }, .data = .{
        .said = &said,
        .described = &described,
    } });
    ui.show(index);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 45 } });
    defer app.deinit(allocator);
    var moments = moments_at(1);
    moments[0].event = .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } };
    moments[1].event = .{ .input = .{ .scrolled = .{ .x = 0, .y = 65 } } };
    try app.run(ui.view(), &moments);
    try expect_equal(3, said.?.number);
    // It starts at its first row, as any other list that is new.
    try set_index(&ui, index, .{ .count = 9, .is_inside = true });
    try app.run(ui.view(), &moments_at(2));
    const id: core.ElementId = .{ .view = index.handle, .key = 1 };
    try expect_equal(0, ui.frame_of(.main).row_place(id).?.number);
    try expect_equal(0, said.?.number);
}

test "measure: a view that moves the end because of where it is comes to rest" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Index, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    var said: ?core.RowPlace = null;
    var described: u32 = 0;
    const index = try ui.store.create(Index, .{ .state = .{ .jumps = true }, .data = .{
        .said = &said,
        .described = &described,
    } });
    ui.show(index);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 45 } });
    defer app.deinit(allocator);
    for (1..9) |second| try app.run(ui.view(), &moments_at(second));
    try std.testing.expect(described < 16);
}

fn set_index(ui: *Ui, index: core.Entity(Index), state: @FieldType(Index, "state")) !void {
    var lease = ui.store.lease(index).?;
    defer lease.release();
    lease.value.state = state;
    lease.context.notify();
}

fn moments_at(second: u64) [6]platform.Moment {
    var moments: [6]platform.Moment = undefined;
    for (&moments, 0..) |*moment, number| {
        moment.* = .{ .time_ns = second * std.time.ns_per_s + number * std.time.ns_per_ms };
    }
    return moments;
}

/// A chat whose messages arrive after it opens.
const Late = struct {
    const Context = core.Context(Late);

    state: struct { count: u32, stays: core.Stays } = .{ .count = 0, .stays = .at_its_start },

    pub fn describe(late: *const Late, _: *const Context, builder: *core.Builder) !void {
        const rows = try builder.open_measured_rows(.{
            .key = 1,
            .style = .{ .height = .{ .points = 45 } },
            .scroll = &.{},
        }, .{
            .count = late.state.count,
            .least_height = 10,
            .stays = late.state.stays,
            .opens_at = .{ .number = 300, .hidden = 4 },
        });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = 10 + row,
            .style = .{ .height = .{ .points = @floatFromInt(10 * (1 + row % 3)) } },
        });
        builder.close();
    }
};

test "measure: a list opens where it was left, also when its rows come after it" {
    const allocator = std.testing.allocator;
    for ([_]core.Stays{ .at_its_start, .at_its_end }) |stays| for ([_]u32{ 1_000, 0 }) |count| {
        var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Late, 1)}, .fonts = null });
        defer ui.deinit(allocator);
        const late = try ui.store.create(Late, .{ .state = .{ .count = count, .stays = stays } });
        ui.show(late);
        const size: platform.Size = .{ .width = 100, .height = 45 };
        var app: HeadlessApp = try .init(allocator, .{ .size = size });
        defer app.deinit(allocator);
        // It empties at the end, and then it does not go back there.
        for ([_]u32{ count, 1_000, 0, 1_000 }, 0..) |now, turn| {
            {
                var lease = ui.store.lease(late).?;
                defer lease.release();
                lease.value.state.count = now;
                lease.context.notify();
            }
            const time_ns = (1 + turn) * std.time.ns_per_s;
            try app.run(ui.view(), &.{
                .{ .time_ns = time_ns },
                .{ .time_ns = time_ns + 1 },
                .{ .time_ns = time_ns + 2 },
            });
            const place = ui.frame_of(.main).row_place(.{ .view = late.handle, .key = 1 });
            if (now == 0) {
                try expect_equal(null, place);
            } else if (turn == 1) {
                try expect_equal(300, place.?.number);
                try expect_equal(4, place.?.hidden);
            } else if (turn == 3) try std.testing.expect(place.?.number != 300);
        }
    };
}

/// Rows with a color each, as many as the window shows, in a view that wants another frame when the
/// window grows.
const Crowd = struct {
    const Context = core.Context(Crowd);

    state: struct { why: Why },

    const Why = enum { measures_box, wants_rows };

    pub fn describe(crowd: *const Crowd, context: *const Context, builder: *core.Builder) !void {
        const measures = crowd.state.why == .measures_box;
        if (measures) _ = context.size_of(9);
        try builder.open(.{ .style = .{ .direction = .column, .grow = 1 } });
        try builder.leaf(.{
            .key = 9,
            .style = .{ .height = .{ .points = 1 } },
            .keys = &.{ .measures_size = measures },
        });
        const rows = try builder.open_rows(.{
            .key = 1,
            // Only the layout says how tall it is now, and then it lacks rows.
            .style = .{ .shrink = 0, .height = .{ .percent = if (measures) 100 else 300 } },
            .scroll = &.{},
        }, .{ .count = 500, .row_height = 10 });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = 10 + row,
            .style = .{ .height = .{ .points = 10 } },
            .fill = .{ .red = 200, .green = 0, .blue = 0 },
        });
        builder.close();
        builder.close();
    }
};

var refused_count: u32 = 0;

fn count_refusal(refusal: core.FrameRefusal) void {
    stdx.assert(refusal.cause.full.pool == .primitives);
    refused_count += 1;
}

test "measure: a window that grows too much for its limits goes on, whoever wants another frame" {
    const allocator = std.testing.allocator;
    const small: platform.Size = .{ .width = 100, .height = 60 };
    const tall: platform.Size = .{ .width = 200, .height = 400 };
    for (std.enums.values(Crowd.Why)) |why| {
        refused_count = 0;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Crowd, 1)},
            .fonts = null,
            .limits = .{ .primitives = 20 },
            .on_refusal = &count_refusal,
        });
        defer ui.deinit(allocator);
        ui.show(try ui.store.create(Crowd, .{ .state = .{ .why = why } }));
        var app: HeadlessApp = try .init(allocator, .{ .size = small });
        defer app.deinit(allocator);
        try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
        const before = app.shown().len;
        try std.testing.expect(before > 0);
        try expect_equal(0, refused_count);
        // One that fits is lost just before.
        app.target.trouble_count = 1;
        try resize(&ui, &app, 10, .{ .width = 200, .height = 60 }, tall);
        try std.testing.expect(refused_count > 0);
        try expect_equal(before, app.shown().len);
        try expect_equal(false, ui.frame_of(.main).is_owed);
        // It does not try for ever.
        const told = refused_count;
        try resize(&ui, &app, 20, tall, tall);
        try expect_equal(told, refused_count);
        // As soon as it fits, it is right again.
        try resize(&ui, &app, 30, small, small);
        try expect_equal(told, refused_count);
        try expect_equal(before, app.shown().len);
        try expect_equal(100, app.shown()[0].bounds[2]);
    }
}

fn resize(
    ui: *Ui,
    app: *HeadlessApp,
    time_ns: u64,
    first: platform.Size,
    then: platform.Size,
) !void {
    var script: [9]platform.Moment = undefined;
    for (&script, time_ns..) |*moment, at| moment.* = .{ .time_ns = at };
    script[0].event = .{ .geometry = .{ .size = first, .scale_120 = 120 } };
    script[1].event = .{ .geometry = .{ .size = then, .scale_120 = 120 } };
    try app.run(ui.view(), &script);
}
