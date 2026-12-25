//! What an app is told that will happen, and that is easy to break without anything else going
//! wrong: each of these was a mistake that no other check noticed.

const std = @import("std");
const core = @import("core");
const files = @import("test_fonts");
const platform = @import("platform");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const FieldCase = @import("field_test.zig").Case;
const expect_equal = std.testing.expectEqual;

/// Says no each time that its window is asked to close.
const Stubborn = struct {
    const Context = core.Context(Stubborn);

    state: struct { asked_count: u32 = 0 } = .{},

    pub fn decide(stubborn: *Stubborn, _: *Context) void {
        stubborn.state.asked_count += 1;
    }

    pub fn tick(_: *Stubborn, context: *Context) void {
        context.notify();
    }

    pub fn describe(_: *const Stubborn, _: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{ .style = .{ .grow = 1 } });
    }
};

test "promises: a window whose decider is gone, or that the inspector stopped, can be closed" {
    const allocator = std.testing.allocator;
    const Case = enum { decides, gone, stopped };
    for (std.enums.values(Case)) |case| {
        errdefer std.debug.print("the case was {t}\n", .{case});
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Stubborn, 3)},
            .limits = .{ .nodes = 16, .keys = 4 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            .windows = 2,
            .inspector = .{},
        });
        defer ui.deinit(allocator);
        const first = try ui.store.create(Stubborn, .{});
        ui.show(first);
        // The inspector goes back in time only when something happened.
        _ = try ui.store.timers.every(first.on(.tick), 10);
        ui.show_in(.of(1), try ui.store.create(Stubborn, .{}));
        const decider = try ui.store.create(Stubborn, .{});
        ui.hear_close(.of(1), decider.on(.decide));
        if (case == .gone) try std.testing.expect(ui.store.destroy(decider));
        var app: HeadlessApp = try .init(allocator, .{ .windows = 2 });
        defer app.deinit(allocator);
        const stops = [_]platform.Moment{
            .{ .time_ns = 1, .window = .of(1), .event = .{ .input = .focus_gained } },
            .{ .time_ns = 2, .event = .{ .input = key("ctrl+shift+i") } },
            .{ .time_ns = 3, .event = .{ .input = .{ .key_released = @fromBackingInt(31) } } },
            .{ .time_ns = 4, .event = .{ .input = key("t") } },
            .{ .time_ns = 5, .event = .{ .input = .{ .key_released = @fromBackingInt(31) } } },
        };
        const closes = [_]platform.Moment{
            .{ .time_ns = 60 },
            .{ .time_ns = 71, .window = .of(1), .event = .close_requested },
            .{ .time_ns = 72 },
        };
        const script: []const platform.Moment = &(stops ++ closes);
        try app.run(ui.view(), if (case == .stopped) script else script[stops.len..]);
        // While it is stopped nobody in it is asked.
        const asked_count = if (ui.store.read(decider)) |one| one.state.asked_count else 0;
        try expect_equal(@intFromBool(case == .decides), asked_count);
        try expect_equal(case == .decides, app.others[0].?.is_open);
    }
}

test "promises: the pointer hides only while somebody writes, and comes back with the mouse" {
    var case: FieldCase = try .init(64);
    defer case.deinit();
    case.ui.hides_pointer = true;
    const over: platform.Input = .{ .pointer_entered = .{ .x = 5, .y = 5 } };
    const moved: platform.Input = .{ .pointer_moved = .{ .x = 6, .y = 5 } };
    const letter = letter_of("a");
    const Script = struct { inputs: []const platform.Input, is_hidden: bool };
    for ([_]Script{
        .{ .inputs = &.{ over, letter }, .is_hidden = true },
        // Nothing is written with these.
        .{ .inputs = &.{ over, key("left") }, .is_hidden = false },
        .{ .inputs = &.{ over, letter, moved }, .is_hidden = false },
        .{ .inputs = &.{ over, letter, .{ .button_pressed = .left } }, .is_hidden = false },
        .{ .inputs = &.{ over, letter, .{ .scrolled = .{ .x = 0, .y = 1 } } }, .is_hidden = false },
        .{ .inputs = &.{ over, letter, .focus_lost }, .is_hidden = false },
    }, 0..) |script, index| {
        errdefer std.debug.print("the script was number {d}\n", .{index});
        case.ui.is_pointer_hidden = false;
        try case.run(script.inputs);
        try expect_equal(script.is_hidden, case.ui.is_pointer_hidden);
        const view = case.ui.view();
        const shape = view.pointer_shape.?(view.context, .main);
        try expect_equal(script.is_hidden, shape == .none);
    }

    // A window where nobody writes.
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Stubborn, 1)},
        .fonts = null,
        .hides_pointer = true,
    });
    defer ui.deinit(allocator);
    ui.show(try ui.store.create(Stubborn, .{}));
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{
        .{ .time_ns = 1, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 2, .event = .{ .input = over } },
        .{ .time_ns = 3, .event = .{ .input = letter } },
        .{ .time_ns = 4 },
    });
    try std.testing.expect(!ui.is_pointer_hidden);
}

fn letter_of(comptime text: []const u8) platform.Input {
    var input = key(text);
    input.key_pressed.text = platform.KeyText.of(text).?;
    return input;
}

/// A dial that a screen reader may set, and a map that wants the wheel whatever is held.
const Dial = struct {
    const Context = core.Context(Dial);
    const map_key = 1;

    state: struct { set_count: u32 = 0, value: f32 = 0, wheels: u32 = 0 } = .{},

    pub fn set(dial: *Dial, _: *Context, value: f32) void {
        dial.state.set_count += 1;
        dial.state.value = value;
    }

    pub fn wheel(dial: *Dial, _: *Context, _: core.Wheeled) void {
        dial.state.wheels += 1;
    }

    pub fn describe(_: *const Dial, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 } });
        try builder.leaf(.{
            .key = map_key,
            .style = .{ .grow = 1 },
            .keys = &.{ .on_wheel = context.on(.wheel), .wheel_modifiers = null },
        });
        try builder.say(.{
            .role = .slider,
            .name = "Dial",
            .value = .{ .now = 0.5, .on_set = context.on(.set) },
        });
        builder.close();
    }
};

test "promises: what is not a number never reaches a control" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Dial, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const dial = try ui.store.create(Dial, .{});
    ui.show(dial);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32), 0.25 }) |value| {
        const reading = ui.read(.main).?;
        var things = reading.things();
        while (things.next()) |thing| {
            if (reading.access(thing).role != .slider) continue;
            const view = ui.view();
            _ = view.asked.?(view.context, .{
                .window = .main,
                .what = .value,
                .node = thing.node,
                .made = thing.made,
                .value = value,
            });
            break;
        } else return error.NoDial;
    }
    try expect_equal(1, ui.store.read(dial).?.state.set_count);
    try expect_equal(0.25, ui.store.read(dial).?.state.value);
}

test "promises: whoever wants the wheel with any modifier gets it with each one" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Dial, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const dial = try ui.store.create(Dial, .{});
    ui.show(dial);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    const turned: platform.Input = .{ .scrolled = .{ .x = 0, .y = 20 } };
    try app.run(ui.view(), &.{
        .{ .time_ns = 1, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 2, .event = .{ .input = .{ .pointer_entered = .{ .x = 5, .y = 5 } } } },
        .{ .time_ns = 3, .event = .{ .input = turned } },
        .{ .time_ns = 4, .event = .{ .input = .{ .modifiers_changed = .{ .ctrl = true } } } },
        .{ .time_ns = 5, .event = .{ .input = turned } },
        .{ .time_ns = 6, .event = .{ .input = .{ .modifiers_changed = .{ .shift = true } } } },
        .{ .time_ns = 7, .event = .{ .input = turned } },
        .{ .time_ns = 8 },
    });
    try expect_equal(3, ui.store.read(dial).?.state.wheels);
}
