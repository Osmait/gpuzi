//! Keys, from the keyboard to the functions of an app. Nothing here waits: the window is a script.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const Action = enum { save, close };

/// A window that answers to `close`, two fields that answer to `save`, and a button.
const Form = struct {
    const Context = core.Context(Form);
    const first = 1;
    const second = 2;
    const button = 3;

    state: struct {
        written: [2][16]u8 = undefined,
        sizes: [2]u8 = .{ 0, 0 },
        saved: [2]u32 = .{ 0, 0 },
        closed: u32 = 0,
        pressed: u32 = 0,
        focus_seen: u32 = 0,
    } = .{},

    fn text(form: *const Form, field: usize) []const u8 {
        return form.state.written[field][0..form.state.sizes[field]];
    }

    fn write(form: *Form, field: usize, typed: core.Typed) void {
        var storage: [core.Typed.size_max]u8 = undefined;
        const bytes = typed.slice(&storage);
        const size = &form.state.sizes[field];
        @memcpy(form.state.written[field][size.*..][0..bytes.len], bytes);
        size.* += @intCast(bytes.len);
    }

    pub fn write_first(form: *Form, _: *Context, typed: core.Typed) void {
        form.write(0, typed);
    }

    pub fn write_second(form: *Form, _: *Context, typed: core.Typed) void {
        form.write(1, typed);
    }

    pub fn save_first(form: *Form, _: *Context, _: Action) void {
        form.state.saved[0] += 1;
    }

    pub fn save_second(form: *Form, _: *Context, _: Action) void {
        form.state.saved[1] += 1;
    }

    pub fn close(form: *Form, context: *Context, _: Action) void {
        form.state.closed += 1;
        context.ask_focus(second);
    }

    pub fn press(form: *Form, _: *Context) void {
        form.state.pressed += 1;
    }

    pub fn describe(_: *const Form, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .keys = &.{
            .answers = context.answers(Action, &.{.close}, .close),
        } });
        try builder.leaf(.{
            .key = first,
            .style = .{ .height = .{ .points = 10 } },
            .fill = if (builder.has_focus(first)) lit else dark,
            .keys = &.{
                .takes_focus = true,
                .on_text = context.on(.write_first),
                .answers = context.answers(Action, &.{.save}, .save_first),
            },
        });
        try builder.leaf(.{
            .key = second,
            .style = .{ .height = .{ .points = 10 } },
            .fill = if (builder.has_focus(second)) lit else dark,
            .keys = &.{
                .takes_focus = true,
                .on_text = context.on(.write_second),
                .answers = context.answers(Action, &.{.save}, .save_second),
            },
        });
        try builder.leaf(.{
            .key = button,
            .style = .{ .height = .{ .points = 10 } },
            .fill = if (builder.has_focus(button)) lit else dark,
            .on_click = context.on(.press),
            .keys = &.{ .takes_focus = true },
        });
        // Another one that does the same, without a key.
        try builder.leaf(.{
            .style = .{ .height = .{ .points = 10 } },
            .on_click = context.on(.press),
        });
        builder.close();
    }
};

const lit: @import("scene").Color = .{ .red = 255, .green = 255, .blue = 255 };
const dark: @import("scene").Color = .{ .red = 1, .green = 1, .blue = 1 };

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    form: core.Entity(Form),

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Form, 1)},
            .limits = .{ .nodes = 8, .text_size = 16, .glyphs = 16, .keys = 4 },
            .fonts = null,
            .shortcuts = comptime core.shortcuts(Action, .{
                .{ "ctrl+s", .save },
                .{ "escape", .close },
                .{ "q", .close },
            }),
        });
        errdefer ui.deinit(allocator);
        const form = try ui.store.create(Form, .{});
        ui.show(form);
        const size: platform.Size = .{ .width = 50, .height = 40 };
        return .{ .ui = ui, .app = try .init(allocator, .{ .size = size }), .form = form };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn state(case: *Case) *const Form {
        return case.ui.store.read(case.form).?;
    }

    /// Runs with the focus of the window, lets each key go, and leaves time for the last frame.
    fn run(case: *Case, events: []const platform.Input) !void {
        var script: [64]platform.Moment = @splat(.{ .time_ns = 1 });
        script[2].event = .{ .input = .focus_gained };
        for (events, 0..) |input, index| {
            script[3 + 3 * index].event = .{ .input = input };
            if (input != .key_pressed) continue;
            const released: platform.Input = .{ .key_released = input.key_pressed.key };
            script[4 + 3 * index].event = .{ .input = released };
        }
        try case.app.run(case.ui.view(), script[0 .. 6 + 3 * events.len]);
    }

    /// Which of the three elements shows that it has the focus.
    fn lit_one(case: *Case) ?usize {
        return for (case.app.shown(), 0..) |primitive, index| {
            if (primitive.color.red == 255) break index;
        } else null;
    }
};

fn key(comptime text: []const u8) platform.Input {
    const stroke = stdx.Stroke.parse(text) catch unreachable;
    const letter = if (text.len == 1) text else "";
    // Every key is another one, so none has to be released first.
    const code = comptime std.hash.Crc32.hash(text) % 700;
    return .{ .key_pressed = .{
        .key = @fromBackingInt(code),
        .stroke = stroke,
        .text = platform.KeyText.of(letter).?,
    } };
}

test "keys: tab goes around, and each view shows who has the focus" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{});
    try expect_equal(null, case.lit_one());
    for ([_]usize{ 0, 1, 2, 0 }) |expected| {
        try case.run(&.{key("tab")});
        try expect_equal(expected, case.lit_one());
    }
    try case.run(&.{key("shift+tab")});
    try expect_equal(2, case.lit_one());
}

test "keys: what is written goes to the one with the focus, and nobody else" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("a"), key("tab"), key("b"), key("tab"), key("c"), key("d") });
    try std.testing.expectEqualStrings("b", case.state().text(0));
    try std.testing.expectEqualStrings("cd", case.state().text(1));
    // A long text of one key comes whole, in pieces.
    try case.run(&.{.{ .key_pressed = .{
        .key = @fromBackingInt(5),
        .text = platform.KeyText.of("ngữ điệu").?,
    } }});
    try std.testing.expectEqualStrings("cdngữ điệu", case.state().text(1));
}

test "keys: a shortcut goes outwards from the focus, and writes nothing" {
    var case: Case = try .init();
    defer case.deinit();
    // Nobody has the focus: nobody saves, and the window closes.
    try case.run(&.{ key("ctrl+s"), key("escape") });
    try expect_equal([2]u32{ 0, 0 }, case.state().state.saved);
    try expect_equal(1, case.state().state.closed);
    // Closing asked for the second field.
    try expect_equal(1, case.lit_one());
    try case.run(&.{ key("ctrl+s"), key("q") });
    try expect_equal([2]u32{ 0, 1 }, case.state().state.saved);
    try expect_equal(2, case.state().state.closed);
    try std.testing.expectEqualStrings("", case.state().text(1));
}

test "keys: a button is pressed with enter and with space, and a field writes the space" {
    var case: Case = try .init();
    defer case.deinit();
    const space: platform.Input = .{ .key_pressed = .{
        .key = @fromBackingInt(57),
        .stroke = .{ .symbol = .of(' ') },
        .text = platform.KeyText.of(" ").?,
    } };
    try case.run(&.{ key("shift+tab"), space, key("enter"), key("ctrl+enter") });
    try expect_equal(2, case.state().state.pressed);
    try case.run(&.{ key("tab"), space, key("enter") });
    try expect_equal(2, case.state().state.pressed);
    try std.testing.expectEqualStrings(" ", case.state().text(0));
}

test "keys: a click gives the focus, and a press on nothing leaves it" {
    var case: Case = try .init();
    defer case.deinit();
    const click = [_]platform.Input{
        .{ .pointer_entered = .{ .x = 5, .y = 15 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    };
    try case.run(&click);
    try expect_equal(1, case.lit_one());
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 5, .y = 38 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    });
    try expect_equal(1, case.lit_one());
}

test "keys: a click ends on the element where it started, also when another one does the same" {
    var case: Case = try .init();
    defer case.deinit();
    const above: platform.Point = .{ .x = 5, .y = 25 };
    const below: platform.Point = .{ .x = 5, .y = 35 };
    const down: platform.Input = .{ .button_pressed = .left };
    const up: platform.Input = .{ .button_released = .left };
    for ([_][2]platform.Point{ .{ above, below }, .{ below, above } }) |way| {
        try case.run(&.{
            .{ .pointer_entered = way[0] }, down, .{ .pointer_moved = way[1] }, up,
        });
        try expect_equal(0, case.state().state.pressed);
    }
    var count: u32 = 0;
    for ([_][2]platform.Point{ .{ above, below }, .{ below, above } }) |way| {
        try case.run(&.{
            .{ .pointer_entered = way[0] }, down,
            .{ .pointer_moved = way[1] },   .{ .pointer_moved = way[0] },
            up,
        });
        count += 1;
        try expect_equal(count, case.state().state.pressed);
    }
}
