//! Something that scrolls both ways in a window, with the wheel and with its bars.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const files = @import("test_fonts");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

const list_key = 1;

/// A square of 400 in a window of 100, which counts its clicks and takes the focus.
const Page = struct {
    const Context = core.Context(Page);

    state: struct { clicks: u32 = 0 } = .{},

    pub fn click(page: *Page, _: *Context) void {
        page.state.clicks += 1;
    }

    pub fn describe(_: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{
            .key = list_key,
            .style = .{ .height = .{ .percent = 100 }, .align_items = .start },
            .scroll = &.{ .axes = .both, .thumb = .{ .red = 90, .green = 90, .blue = 90 } },
        });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .width = .{ .points = 400 }, .height = .{ .points = 400 } },
            .keys = &.{ .takes_focus = true },
            .on_click = context.on(.click),
        });
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Page, 1)},
            .limits = .{ .nodes = 8, .keys = 1, .scrolls = 1 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const page = try ui.store.create(Page, .{});
        ui.show(page);
        const size: platform.Size = .{ .width = 100, .height = 100 };
        return .{ .ui = ui, .app = try .init(allocator, .{ .size = size }), .page = page };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn run(case: *Case, inputs: []const platform.Input) !void {
        var script: [16]platform.Moment = undefined;
        var time_ns = case.app.queue.time_last_ns;
        for (inputs, script[0..inputs.len]) |input, *moment| {
            time_ns += 20 * std.time.ns_per_ms;
            moment.* = .{ .time_ns = time_ns, .event = .{ .input = input } };
        }
        script[inputs.len] = .{ .time_ns = time_ns + 20 * std.time.ns_per_ms };
        try case.app.run(case.ui.view(), script[0 .. inputs.len + 1]);
    }

    /// How far it went to the right and down, in whole numbers.
    fn expect(case: *Case, across: f64, down: f64) !void {
        const id: core.ElementId = .{ .view = case.page.handle, .key = list_key };
        const entry = case.ui.frame_of(.main).tree.scrolls.find(id).?;
        try expect_equal(across, @round(entry.across.offset));
        try expect_equal(down, @round(entry.down.offset));
    }
};

fn at(x: f32, y: f32) platform.Point {
    return .{ .x = x, .y = y };
}

test "bars: a wheel with shift goes sideways, and a bar is dragged without a click" {
    var case: Case = try .init();
    defer case.deinit();
    const enter: platform.Input = .{ .pointer_entered = at(50, 50) };
    try case.run(&.{ enter, .{ .scrolled = at(0, 30) } });
    try case.expect(0, 30);
    try case.run(&.{ enter, .{ .scrolled = at(20, 10) } });
    try case.expect(20, 40);
    const shift: stdx.Modifiers = .{ .shift = true };
    try case.run(&.{
        enter,
        // The keyboard only talks to who has the focus.
        .focus_gained,
        .{ .modifiers_changed = shift },
        .{ .scrolled = at(0, 30) },
    });
    try case.expect(50, 40);
    // Back to the corner. Each bar is 24 long in the 88 that the other one leaves, so it goes 64.
    try case.run(&.{ enter, .{ .scrolled = at(-500, -500) } });
    try case.expect(0, 0);
    try case.run(&.{
        .{ .pointer_entered = at(96, 10) },
        .{ .button_pressed = .left },
        // Far from it, it is still held.
        .{ .pointer_moved = at(20, 42) },
        .{ .button_released = .left },
        .{ .pointer_moved = at(20, 90) },
    });
    try case.expect(0, 150);
    try case.run(&.{
        .{ .pointer_entered = at(10, 96) },
        .{ .button_pressed = .left },
        .{ .pointer_moved = at(500, 96) },
        .{ .button_released = .left },
    });
    try case.expect(300, 150);
    try expect_equal(0, case.ui.store.read(case.page).?.state.clicks);
    try expect_equal(null, case.ui.frame_of(.main).focus.current);
    // Beside the bars it is what is inside.
    const inside: platform.Input = .{ .pointer_entered = at(50, 50) };
    try case.run(&.{ inside, .{ .button_pressed = .left }, .{ .button_released = .left } });
    try expect_equal(1, case.ui.store.read(case.page).?.state.clicks);
}
