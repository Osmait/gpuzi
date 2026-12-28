//! The controls in a window, used once with the keyboard and nothing else, and once with the mouse
//! and nothing else. Each letter is 5 wide and 10 tall.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const InputEvent = @import("loop.zig").InputEvent;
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
        select: core.Entity(elements.Select),
        pressed: u32 = 0,
        /// The button is after the check box, and turns itself off as one that sends a form.
        is_once: bool = false,
        changed: u32 = 0,
        /// What the last one that changed said.
        told: struct { is_on: bool = false, index: u32 = 0, value: f32 = 0 } = .{},
    },

    pub fn pressed(page: *Page, context: *Context) void {
        page.state.pressed += 1;
        if (!page.state.is_once) return;
        var button = context.lease(page.state.button) orelse return;
        defer button.release();
        button.value.state.is_enabled = false;
        button.context.notify();
    }

    pub fn turned(page: *Page, _: *Context, is_on: bool) void {
        page.state.changed += 1;
        page.state.told.is_on = is_on;
    }

    pub fn chose(page: *Page, _: *Context, index: u32) void {
        page.state.changed += 1;
        page.state.told.index = index;
    }

    pub fn slid(page: *Page, _: *Context, value: f32) void {
        page.state.told.value = value;
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        const button = page.state.button.view();
        if (!page.state.is_once) try builder.leaf(.{ .view = button });
        try builder.leaf(.{ .view = page.state.check_box.view() });
        if (page.state.is_once) try builder.leaf(.{ .view = button });
        try builder.leaf(.{ .view = page.state.switch_.view() });
        try builder.leaf(.{ .view = page.state.radio.view() });
        try elements.ProgressBar.add(.{ .done = 0.5, .width = 40 }, builder);
        try builder.leaf(.{ .view = page.state.slider.view() });
        try builder.leaf(.{ .view = page.state.select.view() });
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
                .of(elements.Select, 1),
                .of(elements.SelectList, 1),
            },
            .limits = .{ .nodes = 64, .text_size = 256, .glyphs = 1_024, .keys = 8 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        ui.frame_of(.main).text_maker = letters.maker();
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
        const select = try store.create(elements.Select, .{ .data = .{
            .options = &.{ "Red", "Green", "Blue" },
            .width = 80,
            .theme = theme,
        } });
        const page = try store.create(Page, .{ .state = .{
            .button = button,
            .check_box = check_box,
            .switch_ = switch_,
            .radio = radio,
            .slider = slider,
            .select = select,
        } });
        tell(&ui.store, page);
        ui.show(page);
        const size: platform.Size = .{ .width = 120, .height = 260 };
        const app: HeadlessApp = try .init(allocator, .{ .size = size });
        return .{ .ui = ui, .app = app, .page = page, .letters = letters };
    }

    /// Each control tells the page.
    fn tell(store: *core.Store, page: core.Entity(Page)) void {
        const state = store.read(page).?.state;
        inline for (.{
            .{ state.check_box, page.on(.turned) }, .{ state.switch_, page.on(.turned) },
            .{ state.radio, page.on(.chose) },      .{ state.select, page.on(.chose) },
            .{ state.slider, page.on(.slid) },
        }) |pair| {
            var lease = store.lease(pair[0]).?;
            defer lease.release();
            lease.value.state.on_change = pair[1];
        }
        var lease = store.lease(state.button).?;
        defer lease.release();
        lease.value.state.on_press = page.on(.pressed);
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

    /// A key that is not let go between its press and what comes after it.
    fn hold(case: *Case, press: platform.Input, after: []const platform.Input) !void {
        var script: [8]platform.Moment = undefined;
        const start_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        for (&script, 1..) |*moment, number| {
            moment.* = .{ .time_ns = start_ns + number * std.time.ns_per_ms };
        }
        script[1].event = .{ .input = .focus_gained };
        script[2].event = .{ .input = press };
        for (after, script[3..][0..after.len]) |input, *moment| moment.event = .{ .input = input };
        try case.app.run(case.ui.view(), &script);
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
        try expect_equal(expected.check_box, store.read(state.check_box).?.state.is_on);
        try expect_equal(expected.switch_, store.read(state.switch_).?.state.is_on);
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
        lease.value.state.is_enabled = false;
        lease.context.notify();
    }
    try case.run(&.{.{ .pointer_entered = .{ .x = 110, .y = 150 } }});
    try case.click(10, 11);
    try case.run(&.{ key("tab"), key("space") });
    try case.expect(.{ .pressed = 0, .check_box = true, .switch_ = false, .changed = 1 });
}

test "controls: who hears a change gets the new value" {
    var case: Case = try .init();
    defer case.deinit();
    const tab = key("tab");
    try case.run(&.{ tab, tab, key("space") });
    try expect_equal(true, case.page_state().told.is_on);
    try case.run(&.{key("space")});
    try expect_equal(false, case.page_state().told.is_on);
    try case.run(&.{ tab, tab, key("end") });
    try expect_equal(2, case.page_state().told.index);
    try case.run(&.{ tab, key("right") });
    try expect_equal(55, case.page_state().told.value);
    try case.run(&.{ tab, key("down") });
    try expect_equal(1, case.page_state().told.index);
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
    // The middle of the knob goes from 9 to 91, so 31 is a bit more than a quarter of its way.
    try expect_equal(25, case.ui.store.read(slider).?.state.value);
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 31, .y = y } },
        .{ .button_pressed = .left },
        .{ .pointer_moved = .{ .x = 300, .y = 2 } },
        .{ .button_released = .left },
        .{ .pointer_moved = .{ .x = 10, .y = y } },
    });
    try expect_equal(100, case.ui.store.read(slider).?.state.value);
}

test "controls: taking the knob of a slider does not move it, and each edge is an end" {
    var case: Case = try .init();
    defer case.deinit();
    const slider = case.page_state().slider;
    const y = 134 + 9;
    try case.run(&.{.{ .pointer_entered = .{ .x = 110, .y = 150 } }});
    // As wide as 82 steps of 1 and its knob of 18.
    for ([_]f32{ 0, 10, 50, 82 }) |value| {
        for ([_]f32{ 1, 9, 17 }) |inside| {
            {
                var lease = case.ui.store.lease(slider).?;
                defer lease.release();
                lease.value.state.max = 82;
                lease.value.state.step = 0;
                lease.value.state.value = value;
                lease.context.notify();
            }
            const x = value + inside;
            try case.click(x, y);
            try expect_equal(value, case.ui.store.read(slider).?.state.value);
            // From there it goes as far as the pointer.
            const towards: f32 = if (value > 40) -20 else 20;
            try case.run(&.{
                .{ .pointer_entered = .{ .x = x, .y = y } },
                .{ .button_pressed = .left },
                .{ .pointer_moved = .{ .x = x + towards, .y = y } },
                .{ .button_released = .left },
            });
            const moved = case.ui.store.read(slider).?.state.value;
            try std.testing.expectApproxEqAbs(value + towards, moved, 0.01);
            // To the edge, wherever it was taken from.
            for ([_]f32{ 0, 100 }, [_]f32{ 0, 82 }) |edge, end| {
                const now = case.ui.store.read(slider).?.state.value;
                try case.run(&.{
                    .{ .pointer_entered = .{ .x = now + inside, .y = y } },
                    .{ .button_pressed = .left },
                    .{ .pointer_moved = .{ .x = edge, .y = y } },
                    .{ .button_released = .left },
                });
                try expect_equal(end, case.ui.store.read(slider).?.state.value);
            }
        }
    }
    // A press at an edge, far from the knob.
    try case.click(0, y);
    try expect_equal(0, case.ui.store.read(slider).?.state.value);
    try case.click(99.99, y);
    try expect_equal(82, case.ui.store.read(slider).?.state.value);
}

test "controls: a key that is held presses once, and goes on moving" {
    var case: Case = try .init();
    defer case.deinit();
    const release: platform.Input = .{ .key_released = key("space").key_pressed.key };
    try case.run(&.{ key("tab"), key("tab") });
    for ([_]platform.Input{ key("space"), key("enter") }, 1..) |press, times| {
        const again: platform.Input = .{ .key_repeated = press.key_pressed };
        try case.hold(press, &.{ again, again, release });
        try case.expect(.{ .pressed = 0, .check_box = times == 1, .changed = @intCast(times) });
    }
    // What moves goes on: from 50, by 5 each time.
    try case.run(&.{ key("tab"), key("tab"), key("tab") });
    const right: platform.Input = .{ .key_repeated = key("right").key_pressed };
    try case.hold(key("right"), &.{ right, right, release });
    const slider = case.page_state().slider;
    try expect_equal(65, case.ui.store.read(slider).?.state.value);
}

/// Where the select and its list are: the select is under the slider, 22 tall, and the list opens
/// under it, with 4 around the options and each one 22 tall.
const select_y = 152 + 11;
fn select_state(case: *const Case) @FieldType(elements.Select, "state") {
    return case.ui.store.read(case.page_state().select).?.state;
}

fn option_y(index: f32) f32 {
    return 152 + 22 + 4 + 22 * index + 11;
}

test "controls: a select opens its list with the keyboard, and the arrows move in it" {
    var case: Case = try .init();
    defer case.deinit();
    const tab = key("tab");
    // Closed, the arrows change the choice at once.
    try case.run(&.{ tab, tab, tab, tab, tab, tab, key("down"), key("down"), key("down") });
    try expect_equal(2, select_state(&case).chosen);
    try expect_equal(2, case.page_state().changed);
    try case.run(&.{ key("home"), key("enter") });
    try expect_equal(true, select_state(&case).list != null);
    // Open, they only move what enter would choose, and escape leaves the choice as it was.
    try case.run(&.{ key("down"), key("escape") });
    try expect_equal(null, select_state(&case).list);
    try expect_equal(0, select_state(&case).chosen);
    try case.run(&.{ key("space"), key("end"), key("up"), key("enter") });
    try expect_equal(null, select_state(&case).list);
    try expect_equal(1, select_state(&case).chosen);
    try expect_equal(4, case.page_state().changed);
}

test "controls: a select that is destroyed with its list open takes the list with it" {
    var case: Case = try .init();
    defer case.deinit();
    const tab = key("tab");
    try case.run(&.{ tab, tab, tab, tab, tab, tab, key("enter") });
    const store = &case.ui.store;
    const list = select_state(&case).list.?;
    try std.testing.expect(store.read(list) != null);
    try std.testing.expect(store.destroy(case.page_state().select));
    try expect_equal(null, store.read(list));
    // The only place for one is free again.
    const nobody: core.HandlerOf(u32) = case.page.on(.chose);
    const another = try store.create(elements.SelectList, .{
        .state = .{ .highlighted = 0, .chosen = 0, .pick = nobody },
        .data = .{ .options = &.{}, .width = 80, .theme = theme },
    });
    try std.testing.expect(store.destroy(another));
}

test "controls: tab closes the list of a select, as it was, and moves the focus" {
    var case: Case = try .init();
    defer case.deinit();
    const tab = key("tab");
    const state = case.page_state();
    try case.run(&.{ tab, tab, tab, tab, tab, tab });
    const steps = [_]struct { platform.Input, stdx.Handle, platform.Input }{
        // It is the last one, so the first one is next.
        .{ tab, state.button.handle, key("shift+tab") },
        .{ key("shift+tab"), state.slider.handle, tab },
    };
    for (steps) |step| {
        const leave, const next, const back = step;
        try case.run(&.{ key("enter"), key("down") });
        try expect_equal(true, select_state(&case).list != null);
        try case.run(&.{leave});
        try expect_equal(null, select_state(&case).list);
        try expect_equal(0, select_state(&case).chosen);
        try expect_equal(next, case.ui.frame_of(.main).focus.current.?.view);
        // Both before a frame shows the list.
        try case.run(&.{back});
        const view = case.ui.view();
        const held: platform.InputState = .{ .focused = true };
        for ([_]platform.Input{ key("space"), leave }, 0..) |input, index| {
            const event: InputEvent = .{ .time_ns = 0, .input = input, .state = &held };
            _ = view.input.?(view.context, event);
            try expect_equal(index == 0, select_state(&case).list != null);
        }
        try expect_equal(next, case.ui.frame_of(.main).focus.current.?.view);
        try case.run(&.{back});
    }
}

test "controls: a select shows nothing when its choice left the list, and goes on" {
    var case: Case = try .init();
    defer case.deinit();
    const select = case.page_state().select;
    const lists = [_][]const []const u8{ &.{"Red"}, &.{} };
    for (lists) |options| {
        {
            var lease = case.ui.store.lease(select).?;
            defer lease.release();
            lease.value.data.options = options;
            lease.value.state.chosen = 2;
            lease.context.notify();
        }
        // The focus goes to the select, the last one, and all that it answers is tried.
        try case.run(&.{ key("shift+tab"), key("space"), key("up"), key("escape") });
        try case.run(&.{ key("down"), key("end"), key("space"), key("enter") });
        const state = case.ui.store.read(select).?.state;
        try expect_equal(null, state.list);
        try expect_equal(@as(u32, if (options.len > 0) 0 else 2), state.chosen);
    }
}

test "controls: a select opens its list with the mouse, over the rest, and a click chooses" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{.{ .pointer_entered = .{ .x = 110, .y = 250 } }});
    try case.click(20, select_y);
    try expect_equal(true, select_state(&case).list != null);
    try case.click(20, option_y(2));
    try expect_equal(null, select_state(&case).list);
    try expect_equal(2, select_state(&case).chosen);
    // A click on the select closes it again, as a click anywhere but on the list does.
    try case.click(20, select_y);
    try case.click(20, select_y);
    try expect_equal(null, select_state(&case).list);
    try expect_equal(2, select_state(&case).chosen);
    try expect_equal(1, case.page_state().changed);
    // Closed, there is nothing to click under it.
    try case.click(20, option_y(0));
    try expect_equal(2, select_state(&case).chosen);
    // Open, a click on anything else only closes it.
    try case.click(20, select_y);
    try case.click(10, 11);
    try expect_equal(null, select_state(&case).list);
    try expect_equal(0, case.page_state().pressed);
    try case.click(10, 11);
    try expect_equal(1, case.page_state().pressed);
}

const By = enum { call, field };

/// The options of the select from now on, as an app says them or as it writes them by itself.
fn give_options(case: *Case, options: []const []const u8, by: By) void {
    var lease = case.ui.store.lease(case.page_state().select).?;
    defer lease.release();
    switch (by) {
        .call => lease.value.set_options(&lease.context, options, 1),
        .field => {
            lease.value.data.options = options;
            lease.context.notify();
        },
    }
}

test "controls: the options of an open select change, and a click is what its row says" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{.{ .pointer_entered = .{ .x = 110, .y = 250 } }});
    // What was given first is gone, as when the app frees it.
    var letters = "RedGreenBlue".*;
    var names: [3][]const u8 = .{ letters[0..3], letters[3..8], letters[8..12] };
    give_options(&case, &names, .call);
    try expect_equal(1, select_state(&case).chosen);
    // The last one is lit, and stays so wherever it goes.
    try case.click(20, select_y);
    try case.run(&.{key("end")});
    const select = case.page_state().select;
    give_options(&case, &.{ "Grey", "Red", "Green", "Blue", "White" }, .call);
    @memset(&letters, 'x');
    @memset(&names, "");
    try expect_equal(3, select_state(&case).highlighted);
    try case.run(&.{.{ .pointer_moved = .{ .x = 110, .y = 250 } }});
    const popup = case.ui.frame_of(.main).floats_in_scene()[0].box;
    try expect_equal(4 + 5 * 22 + 4, popup.height);
    try case.click(20, option_y(2));
    try expect_equal(2, select_state(&case).chosen);
    try expect_equal(null, select_state(&case).list);
    // Enter chooses what is lit.
    try case.run(&.{ key("space"), key("up") });
    give_options(&case, &.{ "Blue", "Red" }, .call);
    try case.run(&.{key("enter")});
    try expect_equal(1, select_state(&case).chosen);
    // Without any there is nothing to choose.
    try case.run(&.{key("space")});
    give_options(&case, &.{}, .call);
    try expect_equal(null, select_state(&case).list);
    try expect_equal(0, case.ui.store.read(select).?.data.options.len);
}

test "controls: a click on a row of a select that nobody painted yet chooses nothing" {
    for ([_]By{ .call, .field }) |by| {
        const by_field = by == .field;
        var case: Case = try .init();
        defer case.deinit();
        try case.run(&.{.{ .pointer_entered = .{ .x = 110, .y = 250 } }});
        try case.click(20, select_y);
        try case.run(&.{.{ .pointer_moved = .{ .x = 20, .y = option_y(1) } }});
        // The list on the screen says "Green" there, and the click comes before another frame.
        const view = case.ui.view();
        const input = view.input.?;
        const held: platform.InputState = .{
            .focused = true,
            .pointer = .{ .x = 20, .y = option_y(1) },
        };
        for ([_]platform.Input{
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        }) |each| {
            const options = &.{ "Grey", "Red", "Green" };
            if (each == .button_released) give_options(&case, options, by);
            _ = input(view.context, .{ .time_ns = 0, .input = each, .state = &held });
        }
        // The one that was chosen before, whatever its name is now.
        try expect_equal(@as(u32, if (by_field) 0 else 1), select_state(&case).chosen);
        try expect_equal(0, case.page_state().changed);
        // Who only writes the field finds it closed, also with a key.
        try expect_equal(!by_field, select_state(&case).list != null);
        if (!by_field) continue;
        for ([_]platform.Input{ key("down"), key("enter") }) |press| {
            try case.click(20, select_y);
            give_options(&case, &.{ "Black", "Grey", "Red" }, .field);
            try case.run(&.{press});
            try expect_equal(null, select_state(&case).list);
            try expect_equal(0, select_state(&case).chosen);
            give_options(&case, &.{ "Grey", "Red" }, .field);
        }
    }
}

test "controls: a select with a thousand options scrolls, and stays as tall as twelve" {
    var case: Case = try .init();
    defer case.deinit();
    const select = case.page_state().select;
    const options: [1_000][]const u8 = @splat("Option");
    {
        var lease = case.ui.store.lease(select).?;
        defer lease.release();
        lease.value.data.options = &options;
        lease.value.state.chosen = 500;
        lease.context.notify();
    }
    case.app.has_popups = true;
    try case.click(20, select_y);
    try expect_equal([2]f32{ 80, 12 * 22 + 8 }, [2]f32{
        @floatFromInt(case.app.target.popups[0].size.width),
        @floatFromInt(case.app.target.popups[0].size.height),
    });
    const list = select_state(&case).list.?;
    const id: core.ElementId = .{ .view = list.handle, .key = 1 };
    // The chosen one is seen when it opens, and the arrows take the list with them.
    const offset = case.ui.frame_of(.main).tree.scrolls.find(id).?.down.offset;
    try std.testing.expect(offset <= 500 * 22 and offset + 12 * 22 >= 501 * 22);
    try case.run(&.{key("end")});
    try expect_equal(988 * 22, case.ui.frame_of(.main).tree.scrolls.find(id).?.down.offset);
    try case.run(&.{key("enter")});
    try expect_equal(999, select_state(&case).chosen);
}

test "controls: page up and page down go by what the list of a select shows" {
    var case: Case = try .init();
    defer case.deinit();
    const options: [200][]const u8 = @splat("Option");
    give_options(&case, &options, .call);
    {
        var lease = case.ui.store.lease(case.page_state().select).?;
        defer lease.release();
        lease.value.state.chosen = 0;
    }
    const tab = key("tab");
    const down = key("page_down");
    const up = key("page_up");
    try case.run(&.{ tab, tab, tab, tab, tab, tab, down });
    try expect_equal(11, select_state(&case).chosen);
    try case.run(&.{ down, up, up, up });
    try expect_equal(0, select_state(&case).chosen);
    // Open, it is only what is lit.
    try case.run(&.{ key("enter"), down, down });
    try expect_equal(22, select_state(&case).highlighted);
    try case.run(&.{ up, key("enter") });
    try expect_equal(11, select_state(&case).chosen);
    try case.run(&.{ key("end"), down, up });
    try expect_equal(188, select_state(&case).chosen);
}

test "controls: with popups, the list of a select is drawn in one and not in the window" {
    var case: Case = try .init();
    defer case.deinit();
    case.app.has_popups = true;
    try case.run(&.{.{ .pointer_entered = .{ .x = 20, .y = select_y } }});
    const closed = case.app.target.count;
    try case.click(20, select_y);
    try expect_equal(1, case.app.popups_opened);
    try expect_equal(closed, case.app.target.count);
    // Under the select, as wide as it, with 4 around three options of 22.
    const popup = case.app.target.popups[0];
    try expect_equal([2]f32{ 0, 152 + 22 }, popup.offset);
    try expect_equal(gpu.Size{ .width = 80, .height = 4 + 3 * 22 + 4 }, popup.size);
    try std.testing.expect(popup.count > 0);
    // Its input comes in the coordinates of the window.
    try case.click(20, option_y(1));
    try expect_equal(1, select_state(&case).chosen);
    try expect_equal(null, select_state(&case).list);
}

test "controls: what floats closes when the window loses the focus" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{.{ .pointer_entered = .{ .x = 20, .y = select_y } }});
    try case.click(20, select_y);
    try std.testing.expect(select_state(&case).list != null);
    try case.run(&.{.focus_lost});
    try expect_equal(null, select_state(&case).list);
    try expect_equal(0, select_state(&case).chosen);
}

test "controls: a slider without a length is drawn, and nothing moves it" {
    var case: Case = try .init();
    defer case.deinit();
    const slider = case.page_state().slider;
    // Down to the slider, which is after four others.
    for (0..5) |_| try case.run(&.{key("tab")});
    try expect_equal(slider.handle, case.ui.frame_of(.main).focus.current.?.view);
    // The same ends, and the ones of a video whose length is not known.
    const nan = std.math.nan(f32);
    const infinity = std.math.inf(f32);
    const ends = [_][2]f32{
        .{ 0, 0 },
        .{ 0, nan },
        .{ nan, 1 },
        .{ nan, nan },
        .{ 0, infinity },
        .{ -infinity, 1 },
        .{ -std.math.floatMax(f32), std.math.floatMax(f32) },
    };
    for (ends) |each| {
        {
            var lease = case.ui.store.lease(slider).?;
            defer lease.release();
            lease.value.state.value = 0;
            lease.value.state.min = each[0];
            lease.value.state.max = each[1];
            lease.context.notify();
        }
        try case.run(&.{ key("right"), key("page_up"), key("end"), key("home") });
        try expect_equal(0, case.ui.store.read(slider).?.state.value);
        // Refused, it would stay without a frame.
        try expect_equal(null, case.ui.frame_of(.main).refusal);
    }
}

test "controls: a step that is no number is as if there were none" {
    var case: Case = try .init();
    defer case.deinit();
    const slider = case.page_state().slider;
    for (0..5) |_| try case.run(&.{key("tab")});
    const nan = std.math.nan(f32);
    for ([_]f32{ nan, -1, std.math.inf(f32), std.math.floatMin(f32) }) |step| {
        {
            var lease = case.ui.store.lease(slider).?;
            defer lease.release();
            lease.value.state = .{ .value = 50, .max = 100, .step = step };
            lease.context.notify();
        }
        // A hundredth of the way.
        try case.run(&.{key("right")});
        try expect_equal(51, case.ui.store.read(slider).?.state.value);
    }
}

test "controls: a slider whose first value is out of its ends starts at the closest one" {
    var case: Case = try .init();
    defer case.deinit();
    const slider = case.page_state().slider;
    for ([_]f32{ 0, 30, std.math.nan(f32), 15 }, [_]f32{ 0, 1, 0, 0.5 }) |value, wanted| {
        {
            var lease = case.ui.store.lease(slider).?;
            defer lease.release();
            lease.value.state.min = 10;
            lease.value.state.max = 20;
            lease.value.state.step = 0;
            lease.value.state.value = value;
            lease.context.notify();
        }
        // Refused, it would stop here.
        try case.run(&.{.{ .pointer_moved = .{ .x = 1, .y = 1 } }});
        // The track, what is done of it, which is not there when it is nothing, and the knob.
        var shapes: [3]scene.Primitive = undefined;
        var count: u32 = 0;
        for (case.ui.frame_of(.main).scene.items()) |shape| {
            if (shape.bounds[1] < 134 or shape.bounds[1] + shape.bounds[3] > 134 + 22) continue;
            shapes[count] = shape;
            count += 1;
        }
        try expect_equal(@as(u32, if (wanted == 0) 2 else 3), count);
        const knob = shapes[count - 1].bounds;
        try expect_equal(wanted * (shapes[0].bounds[2] - knob[2]), knob[0]);
    }
}

test "controls: from the last choice of a group the one before is next to it" {
    var case: Case = try .init();
    defer case.deinit();
    const group = case.page_state().radio;
    const tab = key("tab");
    try case.run(&.{ tab, tab, tab, tab, key("end") });
    for ([_]u32{ 1, 0, 2, 1 }) |wanted| {
        try case.run(&.{key("up")});
        try expect_equal(wanted, case.ui.store.read(group).?.state.chosen);
    }
}

test "controls: space and enter keep what a group has chosen" {
    var case: Case = try .init();
    defer case.deinit();
    const group = case.page_state().radio;
    const tab = key("tab");
    try case.run(&.{ tab, tab, tab, tab, key("end") });
    try expect_equal(group.handle, case.ui.frame_of(.main).focus.current.?.view);
    const chosen = case.ui.store.read(group).?.state.chosen;
    try std.testing.expect(chosen > 0);
    try case.run(&.{ key("space"), key("enter") });
    try expect_equal(chosen, case.ui.store.read(group).?.state.chosen);
}

/// The key moves the choice from nothing, with a group and with a closed or open select.
fn chosen_from_nothing(press: platform.Input, control: enum { group, select, open }) !u32 {
    var case: Case = try .init();
    defer case.deinit();
    const page = case.page_state();
    inline for (.{ page.radio, page.select }) |entity| {
        var lease = case.ui.store.lease(entity).?;
        defer lease.release();
        lease.value.state.chosen = @TypeOf(entity).Target.none;
        lease.context.notify();
    }
    const tab = key("tab");
    try case.run(&.{ tab, tab, tab, tab });
    if (control != .group) try case.run(&.{ tab, tab });
    if (control != .open) {
        try case.run(&.{press});
    } else try case.run(&.{ key("enter"), press, key("enter") });
    // The other one is as it was.
    const now = .{ case.ui.store.read(page.radio).?, case.ui.store.read(page.select).? };
    const other = if (control == .group) now[1].state.chosen else now[0].state.chosen;
    try expect_equal(elements.Select.none, other);
    try expect_equal(1, case.page_state().changed);
    return if (control == .group) now[0].state.chosen else now[1].state.chosen;
}

test "controls: with nothing chosen, the arrows start at an end" {
    try expect_equal(elements.RadioGroup.none, elements.Select.none);
    try expect_equal(0, try chosen_from_nothing(key("down"), .group));
    try expect_equal(2, try chosen_from_nothing(key("up"), .group));
    try expect_equal(0, try chosen_from_nothing(key("down"), .select));
    try expect_equal(2, try chosen_from_nothing(key("up"), .select));
    // The list opens with the first one lit.
    try expect_equal(0, try chosen_from_nothing(key("up"), .open));
    try expect_equal(1, try chosen_from_nothing(key("down"), .open));
}

test "controls: without options there is nothing to choose, whoever asks for it" {
    var case: Case = try .init();
    defer case.deinit();
    const page = case.page_state();
    inline for (.{ page.radio, page.select }) |entity| {
        const before = case.ui.store.read(entity).?.state.chosen;
        {
            var lease = case.ui.store.lease(entity).?;
            defer lease.release();
            lease.value.data.options = &.{};
            lease.value.choose(&lease.context, 0);
            for (std.enums.values(elements.ControlAction)) |action| {
                lease.value.act(&lease.context, action);
            }
            lease.context.notify();
        }
        try case.run(&.{ key("tab"), key("down"), key("up"), key("home"), key("end") });
        try expect_equal(before, case.ui.store.read(entity).?.state.chosen);
    }
    // Its keys, once it has the focus.
    for (0..6) |_| {
        const focus = case.ui.frame_of(.main).focus.current;
        if (focus != null and std.meta.eql(focus.?.view, page.select.handle)) break;
        try case.run(&.{key("tab")});
    } else return error.SelectWithoutFocus;
    try case.run(&.{ key("down"), key("enter"), key("enter"), key("escape") });
    try expect_equal(page.changed, case.page_state().changed);
}

/// A box that takes the focus, shows nothing and has a button inside, and far below it another
/// button with the focus.
const Tall = struct {
    const Context = core.Context(Tall);

    state: struct { inner: u32 = 0, button: u32 = 0 } = .{},

    pub fn press_inner(tall: *Tall, _: *Context) void {
        tall.state.inner += 1;
    }

    pub fn press_button(tall: *Tall, _: *Context) void {
        tall.state.button += 1;
    }

    pub fn describe(_: *const Tall, context: *const Context, builder: *core.Builder) !void {
        const focus: core.Keys = .{ .takes_focus = true };
        const height: core.Element = .{ .style = .{
            .height = .{ .points = 20 },
            .shrink = 0,
        } };
        try builder.open(.{
            .key = 1,
            .style = .{ .height = .{ .points = 40 } },
            .scroll = &.{},
        });
        var box = height;
        box.key = 2;
        box.keys = &focus;
        try builder.open(box);
        var inner = height;
        inner.on_click = context.on(.press_inner);
        try builder.leaf(inner);
        builder.close();
        for (0..10) |_| try builder.leaf(height);
        var button = height;
        button.key = 3;
        button.keys = &focus;
        button.on_click = context.on(.press_button);
        try builder.leaf(button);
        builder.close();
    }
};

test "controls: enter runs what the focused element says, seen or not, and nothing inside of it" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Tall, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    const tall = try ui.store.create(Tall, .{});
    ui.show(tall);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 50, .height = 40 } });
    defer app.deinit(allocator);
    const Step = struct { platform.Input, u32 };
    for ([_]Step{
        .{ key("tab"), 0 },
        .{ key("enter"), 0 },
        .{ key("tab"), 0 },
        .{ key("enter"), 1 },
        // Back to the start, where the button is not seen.
        .{ .{ .pointer_entered = .{ .x = 5, .y = 5 } }, 1 },
        .{ .{ .scrolled = .{ .x = 0, .y = -900 } }, 1 },
        .{ key("enter"), 2 },
        .{ key("space"), 3 },
    }) |step| {
        var script: [8]platform.Moment = undefined;
        const start_ns = app.queue.time_last_ns + std.time.ns_per_s;
        for (&script, 1..) |*moment, number| {
            moment.* = .{ .time_ns = start_ns + number * std.time.ns_per_ms };
        }
        script[2].event = .{ .input = .focus_gained };
        script[4].event = .{ .input = step[0] };
        try app.run(ui.view(), &script);
        const state = ui.store.read(tall).?.state;
        try expect_equal(step[1], state.button);
        try expect_equal(0, state.inner);
    }
    try std.testing.expect(ui.frame_of(.main).focus.current != null);
    for (app.shown()) |_| return error.SomethingIsPainted;
}

test "controls: a select that cannot be used any more closes its list, and keeps its choice" {
    var case: Case = try .init();
    defer case.deinit();
    try case.click(20, select_y);
    const before = select_state(&case);
    try std.testing.expect(before.list != null);
    for ([_]bool{ false, true }) |is_enabled| {
        {
            var lease = case.ui.store.lease(case.page_state().select).?;
            defer lease.release();
            lease.value.state.is_enabled = is_enabled;
            lease.context.notify();
        }
        try case.run(&.{key("escape")});
        try expect_equal(null, select_state(&case).list);
        try expect_equal(0, case.ui.frame_of(.main).floats_in_scene().len);
        try expect_equal(before.chosen, select_state(&case).chosen);
    }
    try case.expect(.{ .pressed = 0, .check_box = false, .switch_ = false, .changed = 0 });
}

test "controls: the end of a slider is a step too, when the last one does not fit whole" {
    var case: Case = try .init();
    defer case.deinit();
    const slider = case.page_state().slider;
    const tab = key("tab");
    try case.run(&.{ tab, tab, tab, tab, tab });
    const Step = struct { press: platform.Input, value: f32 };
    const Range = struct { max: f32, step: f32, steps: []const Step };
    for ([_]Range{
        .{ .max = 10, .step = 3, .steps = &.{
            .{ .press = key("end"), .value = 10 },
            .{ .press = key("right"), .value = 10 },
            .{ .press = key("left"), .value = 9 },
            .{ .press = key("left"), .value = 6 },
            .{ .press = key("right"), .value = 9 },
            .{ .press = key("right"), .value = 10 },
            .{ .press = key("page_up"), .value = 0 },
            .{ .press = key("page_down"), .value = 10 },
        } },
        .{ .max = 10, .step = 30, .steps = &.{
            .{ .press = key("right"), .value = 10 },
            .{ .press = key("left"), .value = 0 },
        } },
        .{ .max = 0.3, .step = 0.1, .steps = &.{
            .{ .press = key("right"), .value = 0.1 },
            .{ .press = key("right"), .value = 0.2 },
            .{ .press = key("right"), .value = 0.3 },
            .{ .press = key("left"), .value = 0.2 },
        } },
    }) |range| {
        {
            var lease = case.ui.store.lease(slider).?;
            defer lease.release();
            const state = &lease.value.state;
            state.min = 0;
            state.max = range.max;
            state.step = range.step;
            state.value = 0;
            // It is asked from outside too, where nobody runs.
            state.on_change = null;
            lease.context.notify();
        }
        for (range.steps) |step| {
            try case.run(&.{step.press});
            const value = case.ui.store.read(slider).?.state.value;
            try std.testing.expectApproxEqAbs(step.value, value, 1e-5);
        }
        // By voice, and as the pointer says it.
        var lease = case.ui.store.lease(slider).?;
        defer lease.release();
        lease.value.set(&lease.context, range.max * 0.99);
        try expect_equal(range.max, lease.value.state.value);
    }
}

test "controls: from the end of a slider the step before is the next one, however close it is" {
    var case: Case = try .init();
    defer case.deinit();
    var lease = case.ui.store.lease(case.page_state().slider).?;
    defer lease.release();
    const state = &lease.value.state;
    state.on_change = null;
    const Way = struct { min: f32, max: f32, step: f32, before: f32, page: f32 };
    for ([_]Way{
        .{ .min = 0, .max = 10_001, .step = 2_000, .before = 10_000, .page = 0 },
        .{ .min = -5, .max = 40_001, .step = 2_000, .before = 39_995, .page = 21_995 },
        // The last one is nearly whole, or whole.
        .{ .min = 0, .max = 9_999, .step = 2_000, .before = 8_000, .page = 0 },
        .{ .min = 0, .max = 10_000, .step = 2_000, .before = 8_000, .page = 0 },
        // None of these can be written exactly.
        .{ .min = 0, .max = 1, .step = 0.1, .before = 0.9, .page = 0 },
        .{ .min = -0.3, .max = 1.2, .step = 0.1, .before = 1.1, .page = 0.2 },
        .{ .min = 0, .max = 0.7, .step = 0.01, .before = 0.69, .page = 0.6 },
        .{ .min = 100, .max = 101, .step = 0.1, .before = 100.9, .page = 100 },
    }) |way| {
        state.min = way.min;
        state.max = way.max;
        state.step = way.step;
        const rounding = 1e-6 * @max(@abs(way.min), @abs(way.max));
        for ([_]elements.ControlAction{ .previous, .page_previous }) |action| {
            state.value = way.max;
            lease.value.act(&lease.context, action);
            const wanted = if (action == .previous) way.before else way.page;
            try std.testing.expectApproxEqAbs(wanted, state.value, rounding);
            if (action == .page_previous) continue;
            lease.value.act(&lease.context, .next);
            try expect_equal(way.max, state.value);
        }
    }
}

test "controls: after a button that turns itself off, tab goes on to what is after it" {
    var case: Case = try .init();
    defer case.deinit();
    {
        var lease = case.ui.store.lease(case.page).?;
        defer lease.release();
        lease.value.state.is_once = true;
        lease.context.notify();
    }
    try case.run(&.{ key("tab"), key("tab"), key("enter"), key("tab"), key("space") });
    // The switch, and not the check box again.
    try case.expect(.{ .pressed = 1, .switch_ = true, .changed = 1 });
}
