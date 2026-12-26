//! A dialog over a window that has a button, a text that scrolls and a shortcut of its own.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const write_thing = @import("reading_test.zig").write_thing;
const expect_equal = std.testing.expectEqual;

const theme: elements.Theme = .{ .text = .{ .size = 10, .line_height = 1 } };
const Action = enum { save };

/// What a dialog asks: two controls that the arrows move, one with a list, and two buttons.
const Form = struct {
    const Context = core.Context(Form);

    state: struct {
        slider: core.Entity(elements.Slider),
        radio: core.Entity(elements.RadioGroup),
        select: core.Entity(elements.Select),
        more: core.Entity(elements.Button),
    },

    pub fn describe(form: *const Form, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        inline for (.{ "slider", "radio", "select", "more" }) |name| {
            try builder.leaf(.{ .view = @field(form.state, name).view() });
        }
        builder.close();
    }
};

const Page = struct {
    const Context = core.Context(Page);
    const Dialogs = [2]core.Entity(elements.Dialog);

    state: struct {
        button: core.Entity(elements.Button),
        dialogs: Dialogs,
        /// How many of them are open, one over the other.
        open_count: u32 = 0,
        saved: u32 = 0,
        pressed: u32 = 0,
        /// The whole page is taller than the window, and scrolls.
        is_tall: bool = false,
    },

    pub fn open(page: *Page, context: *Context) void {
        page.state.pressed += 1;
        page.state.open_count = 1;
        context.notify();
    }

    pub fn more(page: *Page, context: *Context) void {
        page.state.open_count = 2;
        context.notify();
    }

    pub fn close(page: *Page, context: *Context) void {
        page.state.open_count -= 1;
        context.notify();
    }

    pub fn act(page: *Page, _: *Context, _: Action) void {
        page.state.saved += 1;
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{
            .key = 1,
            .style = .{ .grow = 1, .align_items = .start },
            .keys = &.{ .answers = context.answers(Action, &.{.save}, .act) },
            .scroll = if (page.state.is_tall) &.{ .thumb = theme.border } else null,
        });
        try builder.leaf(.{ .view = page.state.button.view() });
        try builder.open(.{
            .key = 2,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 100 } },
            .scroll = &.{ .thumb = theme.border },
            .keys = &.{ .measures_size = true },
        });
        try builder.leaf(.{
            .key = 3,
            .style = .{ .height = .{ .points = 1_000 } },
            .keys = &.{ .measures_size = true },
        });
        builder.close();
        const more_height: f32 = if (page.state.is_tall) 1_000 else 0;
        try builder.leaf(.{ .style = .{ .height = .{ .points = more_height } } });
        for (page.state.dialogs[0..page.state.open_count]) |dialog| {
            try builder.leaf(.{ .view = dialog.view(), .style = elements.Dialog.over });
        }
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    letters: *core.PlainText,

    fn init() !Case {
        return init_in(.{ .width = 400, .height = 300 });
    }

    fn init_in(size: platform.Size) !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{
                .of(Page, 1),
                .of(Form, 1),
                .of(elements.Dialog, 2),
                .of(elements.Button, 3),
                .of(elements.Slider, 1),
                .of(elements.RadioGroup, 1),
                .of(elements.Select, 1),
                .of(elements.SelectList, 1),
            },
            .shortcuts = core.shortcuts(Action, .{.{ "ctrl+s", .save }}),
            .limits = .{ .nodes = 128, .text_size = 1_024, .glyphs = 1_024, .keys = 32 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        ui.frame_of(.main).text_maker = letters.maker();
        const page = try make_page(&ui.store);
        ui.show(page);
        const app: HeadlessApp = try .init(allocator, .{ .size = size });
        return .{ .ui = ui, .app = app, .page = page, .letters = letters };
    }

    fn make_page(store: *core.Store) !core.Entity(Page) {
        const form = try store.create(Form, .{ .state = .{
            .slider = try store.create(elements.Slider, .{
                .data = .{ .name = "Volume", .theme = theme },
            }),
            .radio = try store.create(elements.RadioGroup, .{
                .data = .{ .options = &.{ "Small", "Large" }, .theme = theme },
            }),
            .select = try store.create(elements.Select, .{ .data = .{
                .options = &.{ "Red", "Blue" },
                .name = "Color",
                .theme = theme,
            } }),
            .more = try button(store, "More"),
        } });
        const sure = try button(store, "Sure");
        const page = try store.create(Page, .{ .state = .{
            .button = try button(store, "Open"),
            .dialogs = .{ try dialog(store, "Settings", form.view()), try dialog(
                store,
                "Really?",
                sure.view(),
            ) },
        } });
        const state = store.read(page).?.state;
        try tell(store, state.button, page.on(.open));
        try tell(store, store.read(form).?.state.more, page.on(.more));
        for (state.dialogs) |each| {
            var lease = store.lease(each).?;
            defer lease.release();
            lease.value.state.on_close = page.on(.close);
        }
        return page;
    }

    fn tell(store: *core.Store, one: core.Entity(elements.Button), handler: core.Handler) !void {
        var lease = store.lease(one).?;
        defer lease.release();
        lease.value.state.on_press = handler;
    }

    fn button(store: *core.Store, label: []const u8) !core.Entity(elements.Button) {
        return store.create(elements.Button, .{ .data = .{ .label = label, .theme = theme } });
    }

    fn dialog(
        store: *core.Store,
        title: []const u8,
        content: stdx.Handle,
    ) !core.Entity(elements.Dialog) {
        return store.create(elements.Dialog, .{ .data = .{
            .title = title,
            .content = content,
            .width = 200,
            .theme = theme,
        } });
    }

    fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    /// Each input with time for a frame after it.
    fn run(case: *Case, events: []const platform.Input) !void {
        var script: [64]platform.Moment = undefined;
        const start_ns = case.app.queue.time_last_ns;
        for (&script, 1..) |*moment, number| {
            moment.* = .{ .time_ns = start_ns + number * 20 * std.time.ns_per_ms };
        }
        script[1].event = .{ .input = .focus_gained };
        for (events, 0..) |input, index| {
            script[2 + 3 * index].event = .{ .input = input };
            if (input != .key_pressed) continue;
            const released: platform.Input = .{ .key_released = input.key_pressed.key };
            script[3 + 3 * index].event = .{ .input = released };
        }
        try case.app.run(case.ui.view(), script[0 .. 5 + 3 * events.len]);
    }

    fn press(case: *Case, x: f32, y: f32) !void {
        try case.run(&.{
            .{ .pointer_entered = .{ .x = x, .y = y } },
            .{ .button_pressed = .left },
            .{ .button_released = .left },
        });
    }

    fn state_of(case: *Case) *const @FieldType(Page, "state") {
        return &case.ui.store.read(case.page).?.state;
    }

    fn form_of(case: *Case) *const @FieldType(Form, "state") {
        const content = case.ui.store.read(case.state_of().dialogs[0]).?.data.content;
        const form: core.Entity(Form) = .{ .handle = content };
        return &case.ui.store.read(form).?.state;
    }

    fn expect_focus(case: *Case, entity: anytype) !void {
        const id = case.ui.frame_of(.main).focus.current orelse return error.NobodyHasTheFocus;
        try expect_equal(entity.handle, id.view);
    }

    fn scrolled(case: *Case) f32 {
        const frame = case.ui.frame_of(.main);
        const view = case.page.view();
        const inside = frame.bounds_of(frame.node_of(.{ .view = view, .key = 3 }).?);
        const box = frame.bounds_of(frame.node_of(.{ .view = view, .key = 2 }).?);
        return box.y - inside.y;
    }

    /// A press on the button, a wheel over what scrolls and the shortcut.
    fn use_page(case: *Case) !void {
        try case.run(&.{
            .{ .pointer_entered = .{ .x = 50, .y = 60 } },
            .{ .scrolled = .{ .x = 0, .y = 30 } },
            key("ctrl+s"),
        });
        try case.press(10, 10);
    }

    fn expect_heard(case: *Case, wanted: []const u8) !void {
        const reading = case.ui.read(.main).?;
        var buffer: [2_048]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        try write_thing(&writer, &reading, reading.window());
        try std.testing.expectEqualStrings(wanted, writer.buffered());
    }
};

test "dialog: nothing behind it takes input, and then the focus is where it was" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("ctrl+s"), key("tab"), key("enter") });
    try expect_equal(1, case.state_of().open_count);
    const form = case.form_of().*;
    // It goes around inside.
    try case.expect_focus(form.slider);
    try case.run(&.{key("shift+tab")});
    try case.expect_focus(form.more);
    try case.run(&.{key("tab")});
    try case.expect_focus(form.slider);
    try case.use_page();
    try expect_equal(1, case.state_of().pressed);
    try expect_equal(1, case.state_of().saved);
    try expect_equal(0, case.scrolled());
    try case.expect_focus(form.slider);

    try case.run(&.{key("escape")});
    try expect_equal(0, case.state_of().open_count);
    try case.expect_focus(case.state_of().button);
    try case.use_page();
    try expect_equal(2, case.state_of().saved);
    try expect_equal(30, case.scrolled());
    try expect_equal(2, case.state_of().pressed);
}

test "dialog: a wheel over it does not move the page that it is in" {
    var case: Case = try .init();
    defer case.deinit();
    {
        var lease = case.ui.store.lease(case.page).?;
        defer lease.release();
        lease.value.state.is_tall = true;
        lease.context.notify();
    }
    const frame = case.ui.frame_of(.main);
    const button: core.ElementId = .{
        .view = case.state_of().button.handle,
        .key = elements.controls_key,
    };
    const wheel = [_]platform.Input{
        .{ .pointer_entered = .{ .x = 200, .y = 150 } },
        .{ .scrolled = .{ .x = 0, .y = 30 } },
    };
    try case.run(&.{ key("tab"), key("enter") });
    try case.run(&wheel);
    try expect_equal(0, frame.bounds_of(frame.node_of(button).?).y);
    try case.run(&.{key("escape")});
    try case.run(&wheel);
    try expect_equal(-30, frame.bounds_of(frame.node_of(button).?).y);
}

test "dialog: every control in it lets escape through, and an open list closes first" {
    var case: Case = try .init();
    defer case.deinit();
    for (0..4) |tabs| {
        try case.run(&.{ key("tab"), key("enter") });
        try expect_equal(1, case.state_of().open_count);
        for (0..tabs) |_| try case.run(&.{key("tab")});
        try case.run(&.{key("escape")});
        try expect_equal(0, case.state_of().open_count);
    }
    try case.run(&.{ key("tab"), key("enter"), key("tab"), key("tab"), key("enter") });
    const select = case.form_of().select;
    const frame = case.ui.frame_of(.main);
    try case.expect_focus(select);
    try expect_equal(1, frame.floats_in_scene().len);
    try case.run(&.{key("escape")});
    try expect_equal(0, frame.floats_in_scene().len);
    try expect_equal(1, case.state_of().open_count);
    // A press in the dialog, out of the list.
    try case.run(&.{key("enter")});
    try expect_equal(1, frame.floats_in_scene().len);
    const panel = frame.bounds_of(frame.node_of(.{
        .view = case.state_of().dialogs[0].handle,
        .key = elements.controls_key,
    }).?);
    try expect_equal(200, panel.width);
    try expect_equal(100, panel.x);
    try case.press(panel.x + 5, panel.y + 5);
    try expect_equal(0, frame.floats_in_scene().len);
    // And one of the list.
    try case.run(&.{ key("enter"), key("down"), key("enter") });
    try expect_equal(1, case.ui.store.read(select).?.state.chosen);
    try expect_equal(1, case.state_of().open_count);
}

test "dialog: one over another, each one gives the focus back" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("enter"), key("shift+tab"), key("enter") });
    try expect_equal(2, case.state_of().open_count);
    const second = case.ui.store.read(case.state_of().dialogs[1]).?.data.content;
    try expect_equal(second, case.ui.frame_of(.main).focus.current.?.view);
    try case.run(&.{ key("tab"), key("tab") });
    try expect_equal(second, case.ui.frame_of(.main).focus.current.?.view);
    try case.run(&.{key("escape")});
    try expect_equal(1, case.state_of().open_count);
    try case.expect_focus(case.form_of().more);
    try case.run(&.{key("escape")});
    try case.expect_focus(case.state_of().button);
}

test "dialog: a click out of it is only told when the app wants it" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("enter") });
    const first = case.state_of().dialogs[0];
    const panel_id: core.ElementId = .{ .view = first.handle, .key = elements.controls_key };
    const frame = case.ui.frame_of(.main);
    const panel = frame.bounds_of(frame.node_of(panel_id).?);
    for ([_]bool{ false, true }) |closes| {
        {
            var lease = case.ui.store.lease(first).?;
            defer lease.release();
            lease.value.state.closes_outside = closes;
            lease.context.notify();
        }
        // The panel itself is not out of it.
        try case.press(panel.x + 5, panel.y + 5);
        try expect_equal(1, case.state_of().open_count);
        // Over the button and over nothing.
        for ([_][2]f32{ .{ 10, 10 }, .{ 390, 290 } }) |point| {
            try case.press(point[0], point[1]);
            try expect_equal(@intFromBool(!closes), case.state_of().open_count);
            try expect_equal(1, case.state_of().pressed);
            if (closes) break;
        }
    }
}

/// Where the button "More" of the form is in the window.
fn place_of_more(case: *Case) scene.Rect {
    const frame = case.ui.frame_of(.main);
    const more = case.form_of().more;
    return frame.bounds_of(frame.node_of(.{ .view = more.view(), .key = 1 }).?);
}

test "dialog: in a window lower than it, the wheel and tab bring its last button into sight" {
    const height = 130;
    var case: Case = try .init_in(.{ .width = 400, .height = height });
    defer case.deinit();
    try case.press(10, 10);
    const before = place_of_more(&case);
    try std.testing.expect(before.y > height);

    const over: platform.Input = .{ .pointer_entered = .{ .x = 200, .y = 90 } };
    try case.run(&.{ over, .{ .scrolled = .{ .x = 0, .y = 400 } } });
    const wheeled = place_of_more(&case);
    try std.testing.expect(wheeled.y + wheeled.height < height);
    try case.run(&.{ over, .{ .scrolled = .{ .x = 0, .y = -400 } } });
    try expect_equal(before.y, place_of_more(&case).y);

    // From the first one back to the last one.
    try case.run(&.{key("shift+Tab")});
    try case.expect_focus(case.form_of().more);
    const reached = place_of_more(&case);
    try std.testing.expect(reached.y >= 0 and reached.y + reached.height <= height);
}

test "dialog: in a window narrower than it, both of its sides are inside" {
    const width = 200;
    var case: Case = try .init_in(.{ .width = width, .height = 400 });
    defer case.deinit();
    try case.press(10, 10);
    const frame = case.ui.frame_of(.main);
    const dialog = case.state_of().dialogs[0];
    const node = frame.node_of(.{ .view = dialog.view(), .key = 1 }).?;
    const panel = frame.bounds_of(node);
    // The room that the shade keeps around it.
    try expect_equal(16, panel.x);
    try expect_equal(width - 32, panel.width);
}

test "dialog: without who hears it, escape does nothing" {
    var case: Case = try .init();
    defer case.deinit();
    {
        var lease = case.ui.store.lease(case.state_of().dialogs[0]).?;
        defer lease.release();
        lease.value.state.on_close = null;
    }
    try case.run(&.{ key("tab"), key("enter"), key("escape") });
    try expect_equal(1, case.state_of().open_count);
}

test "dialog: a screen reader finds only what is in it" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("enter"), key("shift+tab"), key("enter") });
    try case.expect_heard(
        \\window ""
        \\  dialog "Really?" is_modal
        \\    heading "Really?"
        \\    button "Sure" has_focus
        \\
    );
    // The button that is behind.
    const reading = case.ui.read(.main).?;
    try expect_equal(reading.window(), reading.thing_at(10, 10).?);
    try case.run(&.{ key("escape"), key("escape") });
    try case.expect_heard(
        \\window ""
        \\  button "Open" has_focus
        \\
    );
}
