//! An app made of entities, driven by the same loop as a real one, with a window and a screen that
//! exist only in memory.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const Loop = @import("loop.zig").Loop;
const Ui = @import("ui.zig").Ui;
const to_pixels = @import("loop.zig").to_pixels;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const off: scene.Color = .{ .red = 10, .green = 10, .blue = 10 };
const on: scene.Color = .{ .red = 200, .green = 200, .blue = 10 };
const hovered: scene.Color = .{ .red = 60, .green = 60, .blue = 60 };

/// A square of 10 units that changes color when clicked.
const Switch = struct {
    const Context = core.Context(Switch);

    state: struct {
        is_on: bool = false,
        hears: bool = false,
        shape: stdx.PointerShape = .default,
        /// Whether ctrl was held at the last click.
        with_ctrl: bool = false,
    } = .{},

    pub fn flip(it: *Switch, context: *Context) void {
        it.state.is_on = !it.state.is_on;
        it.state.with_ctrl = context.modifiers().ctrl;
        context.notify();
    }

    pub fn describe(it: *const Switch, context: *const Context, builder: *core.Builder) !void {
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 10 }, .height = .{ .points = 10 } },
            .fill = if (it.state.is_on) on else off,
            .hovered_fill = if (it.state.hears) hovered else .transparent,
            .pointer = it.state.shape,
            .on_click = context.on(.flip),
        });
    }
};

/// Two switches side by side. It can be asked for more than fits.
const Panel = struct {
    const Context = core.Context(Panel);

    state: struct { switches: [2]core.Entity(Switch), extra: u32 = 0 },

    pub fn describe(panel: *const Panel, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .row, .align_items = .start } });
        for (panel.state.switches) |each| try builder.leaf(.{ .view = each.view() });
        for (0..panel.state.extra) |_| try builder.leaf(.{});
        builder.close();
    }
};

var refused_count: u32 = 0;

fn count_refusal(_: core.FrameRefusal) void {
    refused_count += 1;
}

const Desk = struct {
    /// Stops the program if the interface asks for memory once it runs.
    memory: *stdx.PhasedAllocator,
    ui: Ui,
    panel: core.Entity(Panel),
    switches: [2]core.Entity(Switch),
    queue: platform.EventQueue,
    content: scene.Scene,
    target: gpu.Recorder,
    window: platform.HeadlessWindow = undefined,
    scale_120: u32 = 120,

    fn init() !Desk {
        const allocator = std.testing.allocator;
        refused_count = 0;
        const memory = try allocator.create(stdx.PhasedAllocator);
        errdefer allocator.destroy(memory);
        memory.* = .{ .parent = allocator };
        var ui: Ui = try .init(memory.allocator(), .{
            .entities = &.{ .of(Switch, 2), .of(Panel, 1) },
            .limits = .{ .nodes = 16 },
            .fonts = null,
            .on_refusal = &count_refusal,
        });
        memory.start_running();
        errdefer close_ui(&ui, memory);
        const switches = [_]core.Entity(Switch){
            try ui.store.create(Switch, .{}), try ui.store.create(Switch, .{}),
        };
        const panel = try ui.store.create(Panel, .{ .state = .{ .switches = switches } });
        ui.show(panel);
        var queue: platform.EventQueue = try .init(allocator, 64);
        errdefer queue.deinit(allocator);
        var content: scene.Scene = try .init(allocator, 16);
        errdefer content.deinit(allocator);
        const target: gpu.Recorder = try .init(
            allocator,
            .{ .width = 60, .height = 30 },
            16,
            .smallest,
        );
        return .{
            .memory = memory,
            .ui = ui,
            .panel = panel,
            .switches = switches,
            .queue = queue,
            .content = content,
            .target = target,
        };
    }

    fn deinit(desk: *Desk) void {
        const allocator = std.testing.allocator;
        desk.target.deinit(allocator);
        desk.content.deinit(allocator);
        desk.queue.deinit(allocator);
        close_ui(&desk.ui, desk.memory);
        allocator.destroy(desk.memory);
    }

    fn close_ui(ui: *Ui, memory: *stdx.PhasedAllocator) void {
        memory.start_deinit();
        ui.deinit(memory.allocator());
    }

    fn run(desk: *Desk, script: []const platform.Moment) !void {
        const geometry: platform.Geometry = .{
            .size = .{ .width = 60, .height = 30 },
            .scale_120 = desk.scale_120,
        };
        try desk.window.init(&desk.queue, .{ .geometry = geometry, .script = script });
        var loop: Loop(platform.HeadlessWindow, gpu.Recorder) = .init(.{
            .window = &desk.window,
            .queue = &desk.queue,
            .target = &desk.target,
            .content = &desk.content,
            .background = .transparent,
            .geometry = geometry,
        });
        try loop.run(desk.ui.view());
    }

    fn expect_lights(desk: *const Desk, expected: [2]bool) !void {
        for (desk.target.items(), expected) |primitive, is_on| {
            try expect_equal(if (is_on) on else off, primitive.color);
        }
    }
};

fn input(value: platform.Input) platform.Moment {
    return .{ .time_ns = 5, .event = .{ .input = value } };
}

const quiet: [4]platform.Moment = @splat(.{ .time_ns = 5 });

fn at(x: f32, y: f32) platform.Moment {
    return input(.{ .pointer_moved = .{ .x = x, .y = y } });
}

const enter = input(.{ .pointer_entered = .{ .x = 0, .y = 0 } });
const press = input(.{ .button_pressed = .left });
const release = input(.{ .button_released = .left });

test "ui: a click changes one view, and draws one frame" {
    var desk: Desk = try .init();
    defer desk.deinit();
    try desk.run(&(quiet ++ .{ enter, at(15, 5), press, release } ++ quiet));
    try desk.expect_lights(.{ false, true });
    try expect_equal(2, desk.window.commit_count);
    try expect_equal(0, refused_count);
}

test "ui: a click sees the modifiers held with it, and none after the focus left" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const focus = input(.focus_gained);
    const ctrl = input(.{ .modifiers_changed = .{ .ctrl = true } });
    const ctrl_click = [_]platform.Moment{ focus, ctrl, enter, at(15, 5), press, release };
    try desk.run(&(quiet ++ ctrl_click ++ quiet));
    const switch_state = &desk.ui.store.read(desk.switches[1]).?.state;
    try expect(switch_state.with_ctrl);
    try expect(switch_state.is_on);
    // The window lost the focus while ctrl was held, and never heard it go up.
    const away = [_]platform.Moment{ input(.focus_lost), press, release };
    var desk_again: Desk = try .init();
    defer desk_again.deinit();
    try desk_again.run(&(quiet ++ ctrl_click ++ away ++ quiet));
    const again = &desk_again.ui.store.read(desk_again.switches[1]).?.state;
    try expect(!again.is_on);
    try expect(!again.with_ctrl);
    // Outside of input, nothing is held.
    try expect_equal(stdx.Modifiers{}, desk.ui.store.modifiers);
}

test "ui: letting the button go somewhere else is not a click, and draws nothing" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const away = [_]platform.Moment{ press, at(5, 5), release, at(15, 5), press, at(50, 5) };
    try desk.run(&(quiet ++ .{ enter, at(15, 5) } ++ away ++ .{release} ++ quiet));
    try desk.expect_lights(.{ false, false });
    try expect_equal(1, desk.window.commit_count);
}

test "ui: a click that the window cancels does nothing" {
    const left = input(.pointer_left);
    var desk: Desk = try .init();
    defer desk.deinit();
    const back = [_]platform.Moment{ enter, at(5, 5), release };
    try desk.run(&(quiet ++ .{ enter, at(5, 5), press, left } ++ back ++ quiet));
    try desk.expect_lights(.{ false, false });
    try expect_equal(1, desk.window.commit_count);
}

test "ui: with another scale the shapes grow and the places of the clicks do not" {
    var desk: Desk = try .init();
    defer desk.deinit();
    desk.scale_120 = 180;
    try desk.run(&(quiet ++ .{ enter, at(19, 9), press, release } ++ quiet));
    try desk.expect_lights(.{ false, true });
    try expect_equal([4]f32{ 15, 0, 15, 15 }, desk.target.items()[1].bounds);
}

test "ui: a change that does not fit is told once, and the window stays as it was" {
    var desk: Desk = try .init();
    defer desk.deinit();
    try desk.run(&quiet);
    var panel = desk.ui.store.lease(desk.panel).?;
    panel.value.state.extra = 100;
    panel.context.notify();
    panel.release();
    try desk.run(&quiet);
    try expect_equal(1, refused_count);
    try desk.expect_lights(.{ false, false });
    // It works again as soon as it fits.
    panel = desk.ui.store.lease(desk.panel).?;
    panel.value.state.extra = 0;
    panel.context.notify();
    panel.release();
    try desk.run(&(quiet ++ .{ enter, at(5, 5), press, release } ++ quiet));
    try desk.expect_lights(.{ true, false });
    try expect_equal(1, refused_count);
}

test "ui: a lost frame and a lost device show the last change anyway" {
    for (std.enums.values(gpu.Recorder.Trouble)) |trouble| {
        var desk: Desk = try .init();
        defer desk.deinit();
        desk.target.trouble = trouble;
        desk.target.trouble_count = 1;
        try desk.run(&(quiet ++ .{ enter, at(15, 5), press, release } ++ quiet ++ quiet));
        try desk.expect_lights(.{ false, true });
    }
}

test "ui: a click is for what the user sees, not for what comes next" {
    var desk: Desk = try .init();
    defer desk.deinit();
    const view = desk.ui.view();
    const hear = view.outcome.?;
    var state: platform.InputState = .{};
    _ = try draw_once(&desk);
    _ = hear(view.context, 0, .taken);
    var panel = desk.ui.store.lease(desk.panel).?;
    panel.value.state.switches = .{ desk.switches[1], desk.switches[0] };
    panel.context.notify();
    panel.release();
    _ = try draw_once(&desk);
    // The other order was drawn and nobody has seen it yet.
    for ([_]platform.Input{
        .{ .pointer_entered = .{ .x = 5, .y = 5 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    }) |value| {
        state.apply(value);
        _ = view.input.?(view.context, .{ .time_ns = 0, .input = value, .state = &state });
    }
    try expect(desk.ui.store.read(desk.switches[0]).?.state.is_on);
    try expect(!desk.ui.store.read(desk.switches[1]).?.state.is_on);
    _ = hear(view.context, 0, .taken);
}

fn draw_once(desk: *Desk) !void {
    const view = desk.ui.view();
    desk.content.clear();
    _ = try view.draw(view.context, .{
        .time_ns = 0,
        .geometry = .{ .size = .{ .width = 60, .height = 30 }, .scale_120 = 120 },
        .glyphs = &desk.target.glyphs,
    }, &desk.content);
}

test "ui: what is under the mouse has another fill, until the mouse goes away" {
    const Case = struct { last: [2]platform.Moment, colors: [2]scene.Color, frames: u32 };
    const cases = [_]Case{
        // The second move stays over the same one.
        .{ .last = .{ at(5, 5), at(6, 5) }, .colors = .{ hovered, off }, .frames = 2 },
        .{ .last = .{ at(15, 5), at(15, 6) }, .colors = .{ off, hovered }, .frames = 2 },
        .{ .last = .{ at(15, 5), input(.pointer_left) }, .colors = .{ off, off }, .frames = 3 },
    };
    for (cases) |case| {
        var desk: Desk = try .init();
        defer desk.deinit();
        for (desk.switches) |each| {
            var lease = desk.ui.store.lease(each).?;
            defer lease.release();
            lease.value.state.hears = true;
        }
        // The mouse enters where there is nothing.
        const far = input(.{ .pointer_entered = .{ .x = 50, .y = 25 } });
        try desk.run(&(quiet ++ .{far} ++ quiet ++ case.last ++ quiet));
        for (desk.target.items(), case.colors) |primitive, color| {
            try expect_equal(color, primitive.color);
        }
        try expect_equal(case.frames, desk.window.commit_count);
    }
}

test "ui: the pointer takes the shape of what is under it, and nothing is drawn for it" {
    const Case = struct { last: [2]platform.Moment, shape: stdx.PointerShape, changes: u32 };
    const cases = [_]Case{
        // The second move stays over the same one, so the shape is asked for once.
        .{ .last = .{ at(5, 5), at(6, 5) }, .shape = .pointer, .changes = 1 },
        .{ .last = .{ at(5, 5), at(15, 5) }, .shape = .text, .changes = 2 },
        .{ .last = .{ at(15, 5), at(50, 25) }, .shape = .default, .changes = 2 },
        .{ .last = .{ at(5, 5), input(.pointer_left) }, .shape = .default, .changes = 2 },
    };
    for (cases) |case| {
        var desk: Desk = try .init();
        defer desk.deinit();
        const shapes = [_]stdx.PointerShape{ .pointer, .text };
        for (desk.switches, shapes) |each, shape| {
            var lease = desk.ui.store.lease(each).?;
            defer lease.release();
            lease.value.state.shape = shape;
        }
        const far = input(.{ .pointer_entered = .{ .x = 50, .y = 25 } });
        try desk.run(&(quiet ++ .{far} ++ quiet ++ case.last ++ quiet));
        try expect_equal(case.shape, desk.window.pointer_shape);
        try expect_equal(case.changes, desk.window.pointer_changes);
        // A shape is not a fill: only the first frame was drawn.
        try expect_equal(1, desk.window.commit_count);
    }
}
