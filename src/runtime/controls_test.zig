//! The controls in a window, used once with the keyboard and nothing else, and once with the mouse
//! and nothing else. Each letter is 5 wide and 10 tall.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const expect_equal = std.testing.expectEqual;

const theme: elements.Theme = .{ .text = .{ .size = 10, .line_height = 1 } };

/// One of each, one under the other, and how many times each one said something.
const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        button: core.Entity(elements.Button),
        check_box: core.Entity(elements.CheckBox),
        switch_: core.Entity(elements.Switch),
        radio: core.Entity(elements.RadioGroup),
        slider: core.Entity(elements.Slider),
        pressed: u32 = 0,
        changed: u32 = 0,
    },

    pub fn pressed(page: *Page, _: *Context) void {
        page.state.pressed += 1;
    }

    pub fn changed(page: *Page, _: *Context) void {
        page.state.changed += 1;
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = page.state.button.view() });
        try builder.leaf(.{ .view = page.state.check_box.view() });
        try builder.leaf(.{ .view = page.state.switch_.view() });
        try builder.leaf(.{ .view = page.state.radio.view() });
        try elements.ProgressBar.add(.{ .done = 0.5, .width = 40 }, builder);
        try builder.leaf(.{ .view = page.state.slider.view() });
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    letters: *core.PlainText,
    time_ns: u64 = 0,

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{
                .of(Page, 1),
                .of(elements.Button, 1),
                .of(elements.CheckBox, 1),
                .of(elements.Switch, 1),
                .of(elements.RadioGroup, 1),
                .of(elements.Slider, 1),
            },
            .limits = .{ .nodes = 64, .text_size = 256, .glyphs = 256, .keys = 8 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        ui.frame.text_maker = letters.maker();
        const store = &ui.store;
        const button = try store.create(elements.Button, .{ .data = .{
            .label = "Save",
            .theme = theme,
        } });
        const check_box = try store.create(elements.CheckBox, .{ .data = .{
            .label = "Wifi",
            .theme = theme,
        } });
        const switch_ = try store.create(elements.Switch, .{ .data = .{
            .label = "Dark",
            .theme = theme,
        } });
        const radio = try store.create(elements.RadioGroup, .{ .data = .{
            .options = &.{ "Low", "Mid", "High" },
            .theme = theme,
        } });
        const slider = try store.create(elements.Slider, .{
            .state = .{ .value = 50, .min = 0, .max = 100, .step = 5 },
            .data = .{ .width = 100, .theme = theme },
        });
        const page = try store.create(Page, .{ .state = .{
            .button = button,
            .check_box = check_box,
            .switch_ = switch_,
            .radio = radio,
            .slider = slider,
        } });
        inline for (.{ "check_box", "switch_", "radio" }) |name| {
            var lease = store.lease(@field(store.read(page).?.state, name)).?;
            defer lease.release();
            lease.value.state.on_change = page.on(.changed);
        }
        {
            var lease = store.lease(button).?;
            defer lease.release();
            lease.value.state.on_press = page.on(.pressed);
        }
        ui.show(page);
        const size: platform.Size = .{ .width = 120, .height = 160 };
        const app: HeadlessApp = try .init(allocator, .{ .size = size });
        return .{ .ui = ui, .app = app, .page = page, .letters = letters };
    }

    fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    fn run(case: *Case, events: []const platform.Input) !void {
        var script: [128]platform.Moment = undefined;
        const start_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        for (&script, 1..) |*moment, number| {
            moment.* = .{ .time_ns = start_ns + number * std.time.ns_per_ms };
        }
        script[2].event = .{ .input = .focus_gained };
        for (events, 0..) |input, index| {
            script[3 + 3 * index].event = .{ .input = input };
            if (input != .key_pressed) continue;
            const released: platform.Input = .{ .key_released = input.key_pressed.key };
            script[4 + 3 * index].event = .{ .input = released };
        }
        try case.app.run(case.ui.view(), script[0 .. 6 + 3 * events.len]);
    }

    /// Moves there, presses and lets go.
    fn click(case: *Case, x: f32, y: f32) !void {
        try case.run(&.{
            .{ .pointer_entered = .{ .x = x, .y = y } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        });
    }

    fn page_state(case: *const Case) @FieldType(Page, "state") {
        return case.ui.store.read(case.page).?.state;
    }

    const Expected = struct {
        pressed: u32,
        check_box: bool = false,
        switch_: bool = false,
        chosen: u32 = 0,
        changed: u32,
    };

    fn expect(case: *const Case, expected: Expected) !void {
        const store = &case.ui.store;
        const state = case.page_state();
        try expect_equal(expected.pressed, state.pressed);
        try expect_equal(expected.check_box, store.read(state.check_box).?.state.on);
        try expect_equal(expected.switch_, store.read(state.switch_).?.state.on);
        try expect_equal(expected.chosen, store.read(state.radio).?.state.chosen);
        try expect_equal(expected.changed, state.changed);
    }
};

test "controls: every one of them is used with the keyboard alone" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("enter"), key("space") });
    try case.expect(.{ .pressed = 2, .changed = 0 });
    try case.run(&.{ key("tab"), key("space"), key("tab"), key("enter") });
    try case.expect(.{ .pressed = 2, .check_box = true, .switch_ = true, .changed = 2 });
    // The arrows go round, and the ends are one key away.
    try case.run(&.{ key("tab"), key("down"), key("down"), key("down"), key("up") });
    try case.expect(.{
        .pressed = 2,
        .check_box = true,
        .switch_ = true,
        .chosen = 2,
        .changed = 6,
    });
    try case.run(&.{ key("home"), key("end"), key("end") });
    try case.expect(.{
        .pressed = 2,
        .check_box = true,
        .switch_ = true,
        .chosen = 2,
        .changed = 8,
    });
    // Back to the switch, which turns off again.
    try case.run(&.{ key("shift+tab"), key("space") });
    try case.expect(.{ .pressed = 2, .check_box = true, .chosen = 2, .changed = 9 });
}

test "controls: every one of them is used with the mouse alone" {
    var case: Case = try .init();
    defer case.deinit();
    // A click is for what is on the screen, so something has to be there first.
    try case.run(&.{.{ .pointer_entered = .{ .x = 110, .y = 150 } }});
    // The button is 22 tall, and each row after it 18, with 8 between the choices.
    try case.click(10, 11);
    try case.expect(.{ .pressed = 1, .changed = 0 });
    // On the label too, not only on the box.
    try case.click(30, 31);
    try case.click(5, 49);
    try case.expect(.{ .pressed = 1, .check_box = true, .switch_ = true, .changed = 2 });
    try case.click(30, 58 + 2 * 26 + 9);
    try case.click(5, 58 + 26 + 9);
    try case.expect(.{
        .pressed = 1,
        .check_box = true,
        .switch_ = true,
        .chosen = 1,
        .changed = 4,
    });
    // Between two choices nothing is chosen.
    try case.click(5, 58 + 18 + 4);
    try case.expect(.{
        .pressed = 1,
        .check_box = true,
        .switch_ = true,
        .chosen = 1,
        .changed = 4,
    });
}

test "controls: what cannot be used now takes neither the focus nor clicks" {
    var case: Case = try .init();
    defer case.deinit();
    {
        var lease = case.ui.store.lease(case.page_state().button).?;
        defer lease.release();
        lease.value.state.enabled = false;
        lease.context.notify();
    }
    try case.run(&.{.{ .pointer_entered = .{ .x = 110, .y = 150 } }});
    try case.click(10, 11);
    try case.run(&.{ key("tab"), key("space") });
    try case.expect(.{ .pressed = 0, .check_box = true, .switch_ = false, .changed = 1 });
}

test "controls: a slider moves by steps with keys, and follows the mouse while it is held" {
    var case: Case = try .init();
    defer case.deinit();
    const slider = case.page_state().slider;
    const tab = key("tab");
    try case.run(&.{ tab, tab, tab, tab, tab, key("right"), key("right"), key("left") });
    try expect_equal(55, case.ui.store.read(slider).?.state.value);
    try case.run(&.{ key("page_down"), key("home") });
    try expect_equal(0, case.ui.store.read(slider).?.state.value);
    try case.run(&.{ key("end"), key("right") });
    try expect_equal(100, case.ui.store.read(slider).?.state.value);
    // Under the bar of progress, which is 6 tall. A press puts the value, and so does each move,
    // also beyond its ends, until the button is let go.
    const y = 134 + 9;
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 31, .y = y } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    });
    try expect_equal(30, case.ui.store.read(slider).?.state.value);
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 31, .y = y } },
        .{ .button_pressed = .left },
        .{ .pointer_moved = .{ .x = 300, .y = 2 } },
        .{ .button_released = .left },
        .{ .pointer_moved = .{ .x = 10, .y = y } },
    });
    try expect_equal(100, case.ui.store.read(slider).?.state.value);
}
