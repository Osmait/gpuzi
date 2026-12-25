//! The keys that go down and up, the wheel and each move of the pointer, as an element hears them
//! (ADR 0116).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const files = @import("test_fonts");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

/// A game of 200 by 100 above a map of 200 by 100, which has a list of 100 by 100 inside, and
/// everything in a page that scrolls.
const Page = struct {
    state: struct {
        struck: [16]core.Struck = undefined,
        count: u32 = 0,
        others: u32 = 0,
        wheeled: ?core.Wheeled = null,
        zoomed: ?core.Wheeled = null,
        wheels: u32 = 0,
        moved: ?core.Moved = null,
        moves: u32 = 0,
    } = .{},

    const page_id = 1;
    const game_id = 2;
    const other_id = 3;
    const map_id = 4;
    const list_id = 5;

    pub fn strike(page: *Page, context: *core.Context(Page), struck: core.Struck) void {
        page.state.struck[page.state.count] = struck;
        page.state.count += 1;
        // The focus goes away while the key is held.
        if (struck.what == .press and struck.is("escape")) context.ask_focus(other_id);
    }

    pub fn strike_other(page: *Page, _: *core.Context(Page), _: core.Struck) void {
        page.state.others += 1;
    }

    pub fn wheel(page: *Page, _: *core.Context(Page), wheeled: core.Wheeled) void {
        page.state.wheeled = wheeled;
        page.state.wheels += 1;
    }

    pub fn zoom(page: *Page, _: *core.Context(Page), wheeled: core.Wheeled) void {
        page.state.zoomed = wheeled;
    }

    pub fn move(page: *Page, _: *core.Context(Page), moved: core.Moved) void {
        page.state.moved = moved;
        page.state.moves += 1;
    }

    pub fn describe(
        _: *const Page,
        context: *const core.Context(Page),
        builder: *core.Builder,
    ) !void {
        const wide: @FieldType(core.Element, "style") = .{
            .width = .{ .points = 200 },
            .height = .{ .points = 100 },
            .shrink = 0,
        };
        // The first one is as large as the window.
        try builder.open(.{});
        try builder.open(.{
            .key = page_id,
            .style = .{
                .direction = .column,
                .width = .{ .points = 200 },
                .height = .{ .points = 200 },
            },
            .scroll = &.{},
            .keys = &.{ .on_wheel = context.on(.zoom), .wheel_modifiers = .{ .ctrl = true } },
        });
        try builder.leaf(.{
            .key = game_id,
            .style = wide,
            .fill = .{ .red = 9, .green = 9, .blue = 9 },
            .keys = &.{ .takes_focus = true, .on_key = context.on(.strike) },
        });
        try builder.open(.{
            .key = map_id,
            .style = wide,
            .keys = &.{ .on_wheel = context.on(.wheel), .on_move = context.on(.move) },
        });
        try builder.open(.{
            .key = list_id,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 100 } },
            .scroll = &.{},
        });
        try builder.leaf(.{ .style = .{ .height = .{ .points = 150 }, .shrink = 0 } });
        builder.close();
        builder.close();
        try builder.leaf(.{
            .key = other_id,
            .style = wide,
            .keys = &.{ .takes_focus = true, .on_key = context.on(.strike_other) },
        });
        builder.close();
        builder.close();
    }
};

const Run = struct { state: @FieldType(Page, "state"), page_y: f64, list_y: f64 };

fn run(inputs: []const platform.Input) !Run {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    try play(&ui, inputs);
    var result: Run = .{ .state = ui.store.read(page).?.state, .page_y = 0, .list_y = 0 };
    for (ui.here().tree.scrolls.entries) |*entry| if (entry.is_live) {
        if (entry.id.key == Page.page_id) result.page_y = entry.down.offset;
        if (entry.id.key == Page.list_id) result.list_y = entry.down.offset;
    };
    return result;
}

/// In an app of its own.
fn play(ui: *Ui, inputs: []const platform.Input) !void {
    const allocator = std.testing.allocator;
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    var script: [24]platform.Moment = undefined;
    for (inputs, script[0..inputs.len], 1..) |input, *moment, index| {
        moment.* = .{ .time_ns = index * 20_000_000, .event = .{ .input = input } };
    }
    script[inputs.len] = .{ .time_ns = (inputs.len + 2) * 20_000_000 };
    try app.run(ui.view(), script[0 .. inputs.len + 1]);
}

const w: platform.Key = @fromBackingInt(17);
const shift: platform.Key = @fromBackingInt(42);
const escape: platform.Key = @fromBackingInt(1);

fn press_of(key: platform.Key, comptime name: ?[]const u8) platform.KeyPress {
    return .{ .key = key, .stroke = if (name) |some| core.stroke(some) else null };
}

/// A click on the game gives it the focus.
const click_game = [_]platform.Input{
    .focus_gained,
    .{ .pointer_entered = .{ .x = 10, .y = 10 } },
    .{ .button_pressed = .left },
    .{ .button_released = .left },
};

test "struck: who has the focus hears a key go down, stay and go up" {
    const heard = (try run(&(click_game ++ [_]platform.Input{
        .{ .key_pressed = press_of(w, "w") },
        .{ .key_repeated = press_of(w, "w") },
        .{ .modifiers_changed = .{ .shift = true } },
        .{ .key_pressed = press_of(shift, null) },
        .{ .key_released = w },
    }))).state;
    try expect_equal(4, heard.count);
    const Expected = struct { core.Struck.What, u16, bool, bool };
    for ([_]Expected{
        .{ .press, 17, true, false },
        .{ .repeat, 17, true, false },
        .{ .press, 42, false, true },
        .{ .release, 17, true, true },
    }, heard.struck[0..4]) |expected, struck| {
        try expect_equal(expected[0], struck.what);
        try expect_equal(expected[1], struck.place);
        try expect_equal(expected[2], struck.is("w"));
        try expect_equal(expected[3], struck.modifiers.shift);
    }
}

test "struck: a key goes up for who heard it go down, wherever the focus is" {
    // The first press takes the focus to the other one.
    const moved = (try run(&(click_game ++ [_]platform.Input{
        .{ .key_pressed = press_of(escape, "escape") },
        .{ .key_pressed = press_of(w, "w") },
        .{ .key_released = escape },
        .{ .key_released = w },
    }))).state;
    try expect_equal(2, moved.count);
    try expect_equal(.release, moved.struck[1].what);
    try expect_equal(2, moved.others);
    // And when the window loses it, all of them do.
    const left = (try run(&(click_game ++ [_]platform.Input{
        .{ .key_pressed = press_of(w, "w") },
        .{ .key_pressed = press_of(shift, null) },
        .focus_lost,
    }))).state;
    try expect_equal(4, left.count);
    for (left.struck[2..4]) |struck| try expect_equal(.release, struck.what);
}

/// Each one that went down goes up once, and nobody holds it any more.
fn expect_all_up(state: *const @FieldType(Page, "state"), count: u32) !void {
    try expect_equal(2 * count, state.count);
    for (state.struck[0..count], state.struck[count..][0..count]) |down, up| {
        try expect_equal(.press, down.what);
        try expect_equal(.release, up.what);
        try expect_equal(down.place, up.place);
        try expect_equal(stdx.Modifiers{}, up.modifiers);
    }
}

test "struck: what is held goes up when the inspector takes the keys" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .inspector = .{},
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    const ctrl: platform.Key = @fromBackingInt(29);
    const letter: platform.Key = @fromBackingInt(23);
    try play(&ui, &(click_game ++ [_]platform.Input{
        .{ .key_pressed = press_of(w, "w") },
        .{ .key_pressed = press_of(ctrl, null) },
        .{ .key_pressed = press_of(shift, null) },
        .{ .key_pressed = press_of(letter, "ctrl+shift+i") },
        .{ .key_released = letter },
        .{ .key_released = shift },
        .{ .key_released = ctrl },
        .{ .key_released = w },
        .{ .key_pressed = press_of(escape, "escape") },
        .{ .key_released = escape },
    }));
    try expect_all_up(&ui.store.read(page).?.state, 3);
}

test "struck: what was held when an app ended goes up when the next one starts" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    // More than there is room to hold at once, each one in another app.
    for (0..20) |index| {
        const key: platform.Key = @fromBackingInt(@intCast(30 + index));
        try play(&ui, &(click_game ++ [_]platform.Input{
            .{ .key_pressed = press_of(key, "w") },
        }));
        const state = &ui.store.read(page).?.state;
        try expect_equal(@min(index + 1, 2), state.count);
        const last = state.struck[state.count - 1];
        try expect_equal(.press, last.what);
        try expect_equal(30 + index, last.place);
        if (index > 0) {
            try expect_equal(.release, state.struck[0].what);
            try expect_equal(30 + index - 1, state.struck[0].place);
        }
        var lease = ui.store.lease(page).?;
        defer lease.release();
        lease.value.state.count = 0;
    }
}

test "wheel: what scrolls inside goes first, and nothing around moves" {
    // Over the list, which can go 50 further.
    const over_list = [_]platform.Input{
        .{ .pointer_entered = .{ .x = 50, .y = 150 } },
        .{ .scrolled = .{ .x = 0, .y = 40 } },
    };
    const first = try run(&over_list);
    try expect_equal(40, first.list_y);
    try expect_equal(0, first.state.wheels);
    const last = try run(&(over_list ++ over_list[1..].* ++ over_list[1..].*));
    try expect_equal(50, last.list_y);
    try expect_equal(1, last.state.wheels);
    try expect_equal(0, last.page_y);
    try expect_equal(40, last.state.wheeled.?.y);
    try std.testing.expectApproxEqAbs(0.25, last.state.wheeled.?.fraction_x(), 0.001);
    try std.testing.expectApproxEqAbs(0.5, last.state.wheeled.?.fraction_y(), 0.001);
    // Beside the list there is only the map.
    const beside = try run(&.{
        .{ .pointer_entered = .{ .x = 150, .y = 150 } },
        .{ .scrolled = .{ .x = -3, .y = 0.25 } },
    });
    try expect_equal(1, beside.state.wheels);
    try expect_equal(-3, beside.state.wheeled.?.x);
    try expect_equal(0.25, beside.state.wheeled.?.y);
    // And over the game, only the page.
    const page = try run(&.{
        .{ .pointer_entered = .{ .x = 50, .y = 50 } },
        .{ .scrolled = .{ .x = 0, .y = 40 } },
    });
    try expect_equal(40, page.page_y);
    try expect_equal(0, page.state.wheels);
}

test "wheel: with its key held nothing scrolls" {
    const zoomed = try run(&.{
        .focus_gained,
        .{ .modifiers_changed = .{ .ctrl = true } },
        .{ .pointer_entered = .{ .x = 50, .y = 150 } },
        .{ .scrolled = .{ .x = 0, .y = 40 } },
    });
    try expect_equal(40, zoomed.state.zoomed.?.y);
    try std.testing.expectApproxEqAbs(0.75, zoomed.state.zoomed.?.fraction_y(), 0.001);
    try expect_equal(0, zoomed.state.wheels);
    try expect_equal(0, zoomed.list_y);
    try expect_equal(0, zoomed.page_y);
}

test "wheel: a key that nobody asked for scrolls as always" {
    const scrolled = try run(&.{
        .focus_gained,
        .{ .modifiers_changed = .{ .alt = true } },
        .{ .pointer_entered = .{ .x = 150, .y = 150 } },
        .{ .scrolled = .{ .x = 0, .y = 40 } },
    });
    try expect_equal(0, scrolled.state.wheels);
    try expect_equal(null, scrolled.state.zoomed);
    try expect_equal(40, scrolled.page_y);
}

test "move: the closest one hears where the pointer is" {
    const moved = try run(&.{
        .{ .pointer_entered = .{ .x = 50, .y = 50 } },
        .{ .pointer_moved = .{ .x = 50, .y = 125 } },
        .{ .pointer_moved = .{ .x = 150, .y = 175 } },
    });
    try expect_equal(2, moved.state.moves);
    try std.testing.expectApproxEqAbs(0.75, moved.state.moved.?.fraction_x(), 0.001);
    try std.testing.expectApproxEqAbs(0.75, moved.state.moved.?.fraction_y(), 0.001);
}
