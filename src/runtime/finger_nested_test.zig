//! A finger over a page that scrolls with something in it that scrolls too. It goes on with what it
//! took hold of, whatever comes under the place where it came down.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const Person = @import("person.zig").Person;
const Ui = @import("app_ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const page_key = 1;
const list_key = 2;
const box_key = 3;
const window_height = 200;
const list_top = 100;
const list_height = 60;
const inside_height = 400;
const page_last = list_top + list_height + inside_height - window_height;
const list_last = inside_height - list_height;

/// A page with a list 100 below its start, in a box of the same size that could scroll too.
const Nested = struct {
    state: struct { has_list: bool = true } = .{},

    /// While shift is held neither the list nor its box scrolls.
    pub fn hold(nested: *Nested, context: *core.Context(Nested), held: stdx.Modifiers) void {
        nested.state.has_list = !held.shift;
        context.notify();
    }

    pub fn describe(
        nested: *const Nested,
        _: *const core.Context(Nested),
        b: *core.Builder,
    ) !void {
        try b.open(.{
            .key = page_key,
            .style = .{ .grow = 1, .min_height = .{ .points = 0 } },
            .scroll = &.{},
        });
        try b.leaf(.{ .style = .{ .height = .{ .points = list_top }, .shrink = 0 } });
        try b.open(.{
            .key = box_key,
            .style = .{ .height = .{ .points = list_height }, .shrink = 0 },
            .scroll = if (nested.state.has_list) &.{} else null,
        });
        try b.open(.{
            .key = list_key,
            .style = .{ .height = .{ .points = list_height }, .shrink = 0 },
            .scroll = if (nested.state.has_list) &.{} else null,
        });
        const height: f32 = if (nested.state.has_list) inside_height else list_height;
        try b.leaf(.{ .style = .{ .height = .{ .points = height }, .shrink = 0 } });
        b.close();
        b.close();
        try b.leaf(.{ .style = .{ .height = .{ .points = inside_height }, .shrink = 0 } });
        b.close();
    }
};

const Case = struct {
    ui: Ui,
    person: Person,
    page: core.Entity(Nested),

    /// In place, because the person keeps where the interface is.
    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.ui = try .init(allocator, .{ .entities = &.{.of(Nested, 1)}, .fonts = null });
        errdefer case.ui.deinit(allocator);
        case.page = try case.ui.create(Nested, .{});
        case.ui.show(case.page);
        case.ui.hear_modifiers(case.page.on(.hold));
        case.person = try .init_with(allocator, &case.ui, .{
            .size = .{ .width = 100, .height = window_height },
        });
    }

    fn deinit(case: *Case) void {
        case.person.deinit();
        case.ui.deinit(std.testing.allocator);
    }

    fn offset_of(case: *Case, key: u64) f64 {
        const scrolls = &case.ui.inner.frame_of(.main).tree.scrolls;
        const entry = scrolls.find(.{ .view = case.page.handle, .key = key }) orelse return 0;
        return entry.down.offset;
    }

    fn expect_at(case: *Case, page: f64, list: f64) !void {
        try expect_equal(.{ page, list }, .{ case.offset_of(page_key), case.offset_of(list_key) });
    }

    /// All that one finger does, from where it comes down until it goes up.
    fn swipe(case: *Case, places: []const f32) !void {
        var inputs: [16]platform.Input = undefined;
        for (places, inputs[0..places.len], 0..) |y, *input, index| {
            const at: platform.Point = .{ .x = 50, .y = y };
            input.* = if (index == 0) .{ .finger_pressed = at } else .{ .finger_moved = at };
        }
        inputs[places.len] = .finger_released;
        try case.person.does(inputs[0 .. places.len + 1]);
    }
};

test "touch: a finger goes on with what it scrolls, whatever comes under where it began" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    // Over the page, 10 above the list, which goes up past there.
    try case.swipe(&.{ 90, 80, 70, 60, 50, 40, 30, 20, 10, 0 });
    try case.expect_at(90, 0);
    // Over the list, and then over the page once the list is at its end.
    try case.swipe(&.{ 40, 40 - list_last, 20 - list_last });
    try case.expect_at(110, list_last);
}

test "touch: a finger goes on with the page when the list under it goes away" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.person.does(&.{
        .{ .finger_pressed = .{ .x = 50, .y = 120 } },
        .{ .finger_moved = .{ .x = 50, .y = 100 } },
        .{ .modifiers_changed = .{ .shift = true } },
        .{ .finger_moved = .{ .x = 50, .y = 70 } },
        .finger_released,
    });
    // The 20 before went to the list.
    try case.expect_at(30, 0);
}

test "touch: a finger goes on with the page when the list goes away before it moves" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    try case.person.does(&.{
        .{ .finger_pressed = .{ .x = 50, .y = 120 } },
        .{ .modifiers_changed = .{ .shift = true } },
        .{ .finger_moved = .{ .x = 50, .y = 100 } },
        .{ .finger_moved = .{ .x = 50, .y = 70 } },
        .finger_released,
    });
    try case.expect_at(50, 0);
}

test "touch: only what was under a finger when it came down scrolls with it" {
    for (0..8) |seed| {
        var prng: stdx.Prng = .init(seed);
        errdefer std.debug.print("the seed is {d}\n", .{seed});
        var case: Case = undefined;
        try case.init();
        defer case.deinit();
        var page: f64 = 0;
        var list: f64 = 0;
        for (0..12) |_| {
            // Never on an edge.
            const start = @as(f32, @floatFromInt(prng.below(window_height))) + 0.5;
            const place = start + page - list_top;
            const is_on_list = place > 0 and place < list_height;
            var places: [7]f32 = undefined;
            places[0] = start;
            const count = 2 + prng.below(6);
            var last = start;
            var is_away = false;
            for (places[1..count]) |*y| {
                y.* = last + 60 - @as(f32, @floatFromInt(prng.below(121)));
                // Less than this is no movement.
                is_away = is_away or @abs(y.* - start) > 8;
                if (!is_away) continue;
                const list_next = std.math.clamp(list + last - y.*, 0, list_last);
                if (is_on_list and list_next != list) {
                    list = list_next;
                } else page = std.math.clamp(page + last - y.*, 0, page_last);
                last = y.*;
            }
            try case.swipe(places[0..count]);
            try case.expect_at(page, list);
        }
    }
}
