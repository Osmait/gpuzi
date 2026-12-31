//! Menus and tooltips in a window, as a person uses them. Each letter is 5 wide and 10 tall, so an
//! entry is 22 tall.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const platform = @import("platform");
const files = @import("test_fonts");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const expect_equal = std.testing.expectEqual;

const theme: elements.Theme = .{ .text = .{ .size = 10, .line_height = 1 } };

/// From the top of the first one: `new` at 4, `open` at 26, the line at 48, `more` at 57 and `quit`
/// at 79. The ones inside `more` are beside it, 4 lower than the top of its menu.
const Choice = enum(u32) { none, new, open, quit, copy, paste };
const entries: []const elements.MenuEntry = &.{
    .{ .item = .{ .label = "New", .choice = @backingInt(Choice.new), .shortcut = "ctrl+n" } },
    .{ .item = .{ .label = "Open", .choice = @backingInt(Choice.open), .is_enabled = false } },
    .separator,
    .{ .submenu = .{ .label = "More", .entries = &.{
        .{ .item = .{ .label = "Copy", .choice = @backingInt(Choice.copy) } },
        .{ .item = .{ .label = "Paste", .choice = @backingInt(Choice.paste) } },
    } } },
    .{ .item = .{ .label = "Quit", .choice = @backingInt(Choice.quit) } },
};

/// Something that takes the focus.
const Pad = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Pad, _: *const core.Context(Pad), builder: *core.Builder) !void {
        try builder.leaf(.{ .key = 1, .style = .{ .grow = 1 }, .keys = &.{ .takes_focus = true } });
    }
};

/// The button at 0, the pad at 22 and the one with a tooltip at 62, below what `lower` adds.
const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        file: core.Entity(elements.MenuButton),
        around: core.Entity(elements.ContextMenu),
        tooltip: core.Entity(elements.Tooltip),
        lower: f32 = 0,
        sinks: f32 = 0,
        chosen: Choice = .none,
        count: u32 = 0,
        /// Where the menu was opened by a press.
        pressed_at: ?[2]f32 = null,
        /// How many entries `trim` leaves.
        kept: u32 = 0,
        /// Something modal is over the rest.
        asks: bool = false,
        /// What has the button of the menu is on its way out.
        leaves: bool = false,
        /// Another page is seen, without the button of the menu.
        hides: bool = false,
    },

    /// What may be done depends on what was pressed.
    pub fn trim(page: *Page, context: *Context) void {
        var around = context.lease(page.state.around).?;
        defer around.release();
        around.value.data.menu.entries = entries[0..page.state.kept];
    }

    pub fn pressed(page: *Page, context: *Context) void {
        const around = context.read(page.state.around).?.state;
        page.state.pressed_at = .{ around.x, around.y };
    }

    pub fn choose(page: *Page, _: *Context, choice: Choice) void {
        page.state.chosen = choice;
        page.state.count += 1;
    }

    pub fn sink(page: *Page, context: *Context) void {
        page.state.lower += page.state.sinks;
        context.notify();
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.open(.{ .key = 1, .keys = &.{ .is_leaving = page.state.leaves } });
        if (!page.state.hides) try builder.leaf(.{ .view = page.state.file.view() });
        builder.close();
        try builder.leaf(.{ .view = page.state.around.view() });
        try builder.leaf(.{ .style = .{ .height = .{ .points = page.state.lower } } });
        try builder.leaf(.{ .view = page.state.tooltip.view() });
        if (page.state.asks) try builder.leaf(.{ .key = 2, .keys = &.{
            .is_modal = true,
            .takes_focus = true,
        } });
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    pad: core.Entity(Pad),
    letters: *core.PlainText,

    const step_ns = 20 * std.time.ns_per_ms;

    fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{
                .of(Page, 1),
                .of(Pad, 1),
                .of(elements.Button, 1),
                .of(elements.MenuButton, 1),
                .of(elements.ContextMenu, 1),
                .of(elements.Menu, core.floats_max + 2),
                .of(elements.Tooltip, 1),
                .of(elements.TooltipText, 1),
            },
            .limits = .{ .nodes = 256, .text_size = 2_048, .glyphs = 2_048, .keys = 160 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        ui.frame_of(.main).text_maker = letters.maker();
        const store = &ui.store;
        const file = try store.create(elements.MenuButton, .{ .data = .{
            .label = "File",
            .menu = .{ .entries = entries, .theme = theme },
        } });
        const pad = try store.create(Pad, .{});
        const around = try store.create(elements.ContextMenu, .{ .data = .{
            .content = pad.view(),
            .menu = .{ .entries = entries, .theme = theme },
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 40 } },
        } });
        const go = try store.create(elements.Button, .{ .data = .{
            .label = "Go",
            .theme = theme,
        } });
        const tooltip = try store.create(elements.Tooltip, .{ .data = .{
            .content = go.view(),
            .text = "Goes there",
            .theme = theme,
        } });
        const page = try store.create(Page, .{ .state = .{
            .file = file,
            .around = around,
            .tooltip = tooltip,
        } });
        inline for (.{ file, around }) |opener| {
            var lease = store.lease(opener).?;
            defer lease.release();
            lease.value.state.on_choose = page.on(.choose).by_number();
        }
        ui.show(page);
        const size: platform.Size = .{ .width = 400, .height = 260 };
        const app: HeadlessApp = try .init(allocator, .{ .size = size });
        return .{ .ui = ui, .app = app, .page = page, .pad = pad, .letters = letters };
    }

    fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    /// Each input a little after the one before, with time for a frame. Then `wait_ms` go by.
    fn run(case: *Case, events: []const platform.Input, wait_ms: u64) !void {
        var script: [40]platform.Moment = undefined;
        var time_ns = case.app.queue.time_last_ns + step_ns;
        script[0] = .{ .time_ns = time_ns, .event = .{ .input = .focus_gained } };
        var count: usize = 1;
        for (events) |input| {
            time_ns += step_ns;
            script[count] = .{ .time_ns = time_ns, .event = .{ .input = input } };
            count += 1;
            if (input != .key_pressed) continue;
            const released: platform.Input = .{ .key_released = input.key_pressed.key };
            script[count] = .{ .time_ns = time_ns, .event = .{ .input = released } };
            count += 1;
        }
        time_ns += step_ns + wait_ms * std.time.ns_per_ms;
        script[count] = .{ .time_ns = time_ns };
        try case.app.run(case.ui.view(), script[0 .. count + 1]);
    }

    fn press(case: *Case, button: platform.Button, x: f32, y: f32) !void {
        const point: platform.Point = .{ .x = x, .y = y };
        try case.run(&.{
            .{ .pointer_entered = point },
            .{ .pointer_moved = point },
            .{ .button_pressed = button },
            .{ .button_released = button },
        }, 0);
    }

    fn move(case: *Case, x: f32, y: f32, wait_ms: u64) !void {
        const point: platform.Point = .{ .x = x, .y = y };
        try case.run(&.{ .{ .pointer_entered = point }, .{ .pointer_moved = point } }, wait_ms);
    }

    /// How many menus are open, and what was chosen last and how many times something was.
    fn expect(case: *Case, menus: usize, chosen: Choice, count: u32) !void {
        const state = case.ui.store.read(case.page).?.state;
        try expect_equal(menus, case.ui.frame_of(.main).floats_in_scene().len);
        try expect_equal(chosen, state.chosen);
        try expect_equal(count, state.count);
    }

    fn expect_focus(case: *Case, entity: anytype) !void {
        const id = case.ui.frame_of(.main).focus.current orelse return error.NobodyHasTheFocus;
        try expect_equal(entity.handle, id.view);
    }
};

test "menus: a menu is used with the keyboard alone, and with the mouse alone" {
    var case: Case = try .init();
    defer case.deinit();
    const page = case.ui.store.read(case.page).?.state;
    // What cannot be used is jumped over, and so is the line.
    try case.run(&.{ key("tab"), key("enter"), key("down") }, 0);
    try case.expect(1, .none, 0);
    try case.run(&.{key("right")}, 0);
    try case.expect(2, .none, 0);
    // Each one has what is in it, and the button has neither.
    const reading = case.ui.read(.main) orelse return error.NotRead;
    for (case.ui.frame_of(.main).floats_in_scene(), 0..) |float, index| {
        const box = float.box;
        const thing = reading.thing_at(box.x + box.width / 2, box.y + 10).?;
        try expect_equal(@as(?u32, @intCast(index)), reading.float_of(thing));
    }
    try expect_equal(null, reading.float_of(reading.thing_at(5, 5).?));
    try case.run(&.{ key("down"), key("enter") }, 0);
    try case.expect(0, .paste, 1);
    try case.expect_focus(page.file);
    // Going up from the first one is the last one.
    try case.run(&.{ key("enter"), key("up"), key("enter") }, 0);
    try case.expect(0, .quit, 2);
    // Each escape closes one, and the focus is where it was opened from.
    try case.run(&.{ key("enter"), key("down"), key("right"), key("escape") }, 0);
    try case.expect(1, .quit, 2);
    try case.run(&.{ key("up"), key("enter") }, 0);
    try case.expect(0, .new, 3);
    try case.run(&.{ key("enter"), key("escape") }, 0);
    try case.expect(0, .new, 3);
    // The menu of what has the focus.
    try case.run(&.{ key("tab"), key("menu") }, 0);
    try case.expect(1, .new, 3);
    try case.run(&.{ key("end"), key("enter") }, 0);
    try case.expect(0, .quit, 4);
    try case.expect_focus(case.pad);
    try case.run(&.{ key("shift+f10"), key("escape") }, 0);
    try case.expect(0, .quit, 4);

    // With the mouse. The first menu of the button is at 22, so `more` is at 79.
    try case.press(.left, 20, 10);
    try case.expect(1, .quit, 4);
    try case.press(.left, 60, 59);
    try case.expect(1, .quit, 4);
    // The menu of an entry opens when the pointer rests, also if it crosses others on the way.
    try case.move(60, 90, 0);
    try case.expect(1, .quit, 4);
    try case.move(60, 90, 200);
    try case.expect(2, .quit, 4);
    try case.move(150, 110, 0);
    try case.move(200, 112, 200);
    try case.expect(2, .quit, 4);
    try case.press(.left, 200, 90);
    try case.expect(0, .copy, 5);
    // Resting on another entry closes it.
    try case.press(.left, 20, 10);
    try case.press(.left, 60, 90);
    try case.expect(2, .copy, 5);
    try case.move(60, 110, 200);
    try case.expect(1, .copy, 5);
    // A press outside only closes, whatever is there.
    try case.press(.left, 390, 250);
    try case.expect(0, .copy, 5);
    // Where the right button was pressed, and only that one. The app is told.
    {
        var around = case.ui.store.lease(case.ui.store.read(case.page).?.state.around).?;
        defer around.release();
        around.value.state.on_open = case.page.on(.pressed);
    }
    try case.press(.middle, 30, 40);
    try case.expect(0, .copy, 5);
    try case.press(.right, 30, 40);
    try case.expect(1, .copy, 5);
    const box = case.ui.frame_of(.main).floats_in_scene()[0].box;
    try expect_equal(30, box.x);
    try expect_equal(40, box.y);
    // From the corner of the pad, which is below the button.
    try expect_equal([2]f32{ 30, 18 }, case.ui.store.read(case.page).?.state.pressed_at);
    try case.press(.left, 60, 55);
    try case.expect(0, .new, 6);
}

/// The pointer comes to the button at the start, which goes `sink` lower after 700 ms. Where the
/// text is at the end, or null.
fn tooltip_after(wait_ms: u64, sink: f32, presses: bool) !?f32 {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    {
        var lease = store.lease(case.page).?;
        defer lease.release();
        lease.value.state.sinks = sink;
    }
    const sinking = try store.timers.after(case.page.on(.sink), 700 * std.time.ns_per_ms);
    if (presses) try case.run(&.{
        .{ .pointer_entered = .{ .x = 10, .y = 70 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
        .{ .pointer_moved = .{ .x = 11, .y = 70 } },
    }, wait_ms) else try case.move(10, 70, wait_ms);
    const floats = case.ui.frame_of(.main).floats_in_scene();
    const found: ?f32 = if (floats.len > 0) floats[0].box.y else null;
    _ = store.timers.cancel(sinking);
    // Whatever it was, the pointer goes somewhere else.
    try case.move(300, 200, 0);
    try expect_equal(0, case.ui.frame_of(.main).floats_in_scene().len);
    try expect_equal(0, store.timers.count);
    return found;
}

fn count_of(store: *core.Store, comptime T: type) u32 {
    for (store.storages) |*storage| if (std.mem.eql(u8, storage.kind.name, @typeName(T))) {
        return storage.kind.entities_max - storage.slots.free_count;
    };
    unreachable;
}

/// Changes the page from outside, as a message from a server does.
fn change(case: *Case, comptime what: []const u8, is_on: bool) !void {
    {
        var lease = case.ui.store.lease(case.page).?;
        defer lease.release();
        @field(lease.value.state, what) = is_on;
        lease.context.notify();
    }
    try case.run(&.{}, 40);
}

test "menus: one that is open closes when a dialog comes, and its button has the focus after it" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("enter"), key("down") }, 0);
    try case.expect(1, .none, 0);
    try change(&case, "asks", true);
    try case.expect(0, .none, 0);
    try change(&case, "asks", false);
    try case.expect_focus(case.ui.store.read(case.page).?.state.file);
}

test "menus: one whose button leaves closes, and the next press is of what is there" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("enter") }, 0);
    try case.expect(1, .none, 0);
    try change(&case, "leaves", true);
    try case.expect(0, .none, 0);
    try case.press(.right, 30, 40);
    try case.expect(1, .none, 0);
}

test "menus: what a control opened goes with it" {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    const page = store.read(case.page).?.state;
    // With the menu inside of it open too.
    try case.run(&.{ key("tab"), key("enter"), key("up"), key("up"), key("right") }, 0);
    try case.expect(2, .none, 0);
    try expect_equal(2, count_of(store, elements.Menu));
    try std.testing.expect(store.destroy(page.file));
    try expect_equal(0, count_of(store, elements.Menu));
    try case.press(.right, 30, 20);
    try expect_equal(1, count_of(store, elements.Menu));
    try std.testing.expect(store.destroy(page.around));
    try expect_equal(0, count_of(store, elements.Menu));
    try expect_equal(0, store.timers.count);
}

test "menus: a text that is destroyed while it is seen leaves room for the next one" {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    const content = store.read(store.read(case.page).?.state.tooltip).?.data.content;
    for (0..100) |_| {
        try case.move(10, 70, 600);
        try expect_equal(1, case.ui.frame_of(.main).floats_in_scene().len);
        try expect_equal(1, count_of(store, elements.TooltipText));
        var page = store.lease(case.page).?;
        defer page.release();
        try std.testing.expect(store.destroy(page.value.state.tooltip));
        try expect_equal(0, count_of(store, elements.TooltipText));
        try expect_equal(0, store.timers.count);
        page.value.state.tooltip = try store.create(elements.Tooltip, .{ .data = .{
            .content = content,
            .text = "Goes there",
            .theme = theme,
        } });
        page.context.notify();
        try expect_equal(null, store.take_full_kind());
    }
}

test "menus: a tooltip waits, follows the element and goes away" {
    try expect_equal(null, try tooltip_after(400, 0, false));
    // Under the button, which ends at 84.
    try expect_equal(88, try tooltip_after(600, 0, false));
    try expect_equal(93, try tooltip_after(900, 5, false));
    // The button goes away from a pointer that is still.
    try expect_equal(null, try tooltip_after(900, 50, false));
    // A press counts as going away, until it comes again.
    try expect_equal(null, try tooltip_after(900, 0, true));
}

test "menus: a tooltip that stays waits for the pointer to come to it" {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    {
        var lease = store.lease(store.read(case.page).?.state.tooltip).?;
        defer lease.release();
        lease.value.data.stays = true;
        lease.context.notify();
    }
    const frame = case.ui.frame_of(.main);
    try case.move(10, 70, 600);
    try expect_equal(1, frame.floats_in_scene().len);
    // Between the button, which ends at 84, and the text, which starts at 88.
    try case.move(10, 86, 100);
    try expect_equal(1, frame.floats_in_scene().len);
    try case.move(10, 92, 1_000);
    try expect_equal(1, frame.floats_in_scene().len);
    try case.move(300, 200, 400);
    try expect_equal(0, frame.floats_in_scene().len);
    try expect_equal(0, count_of(store, elements.TooltipText));
    try expect_equal(0, store.timers.count);
}

test "menus: a tooltip that the app hides or shows by itself forgets the pointer that waited" {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    const tooltip = store.read(case.page).?.state.tooltip;
    for ([_]bool{ false, true }) |is_shown_by_app| {
        try case.move(10, 70, 100);
        try expect_equal(1, store.timers.count);
        {
            var lease = store.lease(tooltip).?;
            defer lease.release();
            if (is_shown_by_app) {
                for (0..2) |_| lease.value.show(&lease.context);
            } else lease.value.leave(&lease.context);
        }
        try expect_equal(0, store.timers.count);
        try expect_equal(@intFromBool(is_shown_by_app), count_of(store, elements.TooltipText));
        try case.move(300, 200, 100);
        try case.move(10, 70, 1_000);
        try expect_equal(1, count_of(store, elements.TooltipText));
        try case.move(300, 200, 1_000);
        try expect_equal(0, count_of(store, elements.TooltipText));
    }
}

test "menus: a submenu without entries opens, and its arrows do nothing" {
    var case: Case = try .init();
    defer case.deinit();
    {
        var lease = case.ui.store.lease(case.ui.store.read(case.page).?.state.file).?;
        defer lease.release();
        lease.value.data.menu.entries = &.{
            .{ .submenu = .{ .label = "Recent", .entries = &.{} } },
        };
    }
    try case.run(&.{ key("tab"), key("enter"), key("right") }, 0);
    try case.expect(2, .none, 0);
    try case.run(&.{ key("down"), key("up"), key("home"), key("end"), key("enter") }, 0);
    try case.run(&.{ key("escape"), key("escape") }, 0);
    try case.expect(0, .none, 0);
}

test "menus: a submenu deeper than the popups of a window stays closed" {
    var case: Case = try .init();
    defer case.deinit();
    const nested = comptime made: {
        var inner: []const elements.MenuEntry = &.{.{ .item = .{ .label = "End", .choice = 9 } }};
        for (0..core.floats_max + 2) |_| {
            const outer = inner;
            inner = &.{.{ .submenu = .{ .label = "More", .entries = outer } }};
        }
        break :made inner;
    };
    {
        var lease = case.ui.store.lease(case.ui.store.read(case.page).?.state.file).?;
        defer lease.release();
        lease.value.data.menu.entries = nested;
    }
    try case.run(&.{ key("tab"), key("enter") }, 0);
    for (0..core.floats_max + 2) |_| try case.run(&.{key("right")}, 0);
    try case.expect(core.floats_max, .none, 0);
    try case.run(&.{key("enter")}, 0);
    try case.expect(core.floats_max, .none, 0);
    for (0..core.floats_max) |_| try case.run(&.{key("escape")}, 0);
    try case.expect(0, .none, 0);
}

test "menus: a menu without entries stays closed" {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    const page = store.read(case.page).?.state;
    inline for (.{ page.file, page.around }) |opener| {
        var lease = store.lease(opener).?;
        defer lease.release();
        lease.value.data.menu.entries = &.{};
    }
    try case.press(.left, 20, 10);
    try case.press(.right, 30, 40);
    try case.expect(0, .none, 0);
    // The click gave the button the focus, which stays there.
    try case.run(&.{ key("enter"), key("menu") }, 0);
    try case.expect(0, .none, 0);
    try case.expect_focus(page.file);
    try case.run(&.{ key("tab"), key("menu"), key("shift+f10") }, 0);
    try case.expect(0, .none, 0);
    try case.expect_focus(case.pad);
    try expect_equal(0, count_of(store, elements.Menu));
}

test "menus: the app says what a press opens, right before it opens" {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    const around = store.read(case.page).?.state.around;
    {
        var lease = store.lease(around).?;
        defer lease.release();
        lease.value.state.on_open = case.page.on(.trim);
    }
    // One more each time, and none is no menu.
    for (0..4) |kept| {
        {
            var page = store.lease(case.page).?;
            defer page.release();
            page.value.state.kept = @intCast(kept);
        }
        try case.press(.right, 30, 40);
        try case.expect(@intFromBool(kept > 0), .none, 0);
        const opened = store.read(around).?.state.opened orelse {
            try expect_equal(0, kept);
            continue;
        };
        try expect_equal(kept, store.read(opened.menu).?.data.entries.len);
        // The arrows work already.
        try case.run(&.{ key("down"), key("escape") }, 0);
        try case.expect(0, .none, 0);
    }
}

/// The menu of the button with so many entries, each one with its place as its choice. The last
/// one opens another.
fn give_many(case: *Case, storage: []elements.MenuEntry) !void {
    for (storage) |*entry| entry.* = .{ .item = .{ .label = "Entry", .choice = 1 } };
    storage[storage.len - 1] = .{ .submenu = .{ .label = "More", .entries = &.{
        .{ .item = .{ .label = "Copy", .choice = @backingInt(Choice.copy) } },
    } } };
    var lease = case.ui.store.lease(case.ui.store.read(case.page).?.state.file).?;
    defer lease.release();
    lease.value.data.menu.entries = storage;
    lease.value.data.menu.height_max = 120;
}

/// The menu that is open, and where it is scrolled to.
fn open_menu(case: *Case) core.Entity(elements.Menu) {
    const page = case.ui.store.read(case.page).?.state;
    return case.ui.store.read(page.file).?.state.opened.?.menu;
}

fn scrolled(case: *Case) f64 {
    const id: core.ElementId = .{ .view = open_menu(case).handle, .key = 1 };
    return case.ui.frame_of(.main).tree.scrolls.find(id).?.down.offset;
}

/// Which entry has the focus.
fn lit(case: *Case) !u64 {
    try case.expect_focus(open_menu(case));
    return case.ui.frame_of(.main).focus.current.?.key - 2;
}

test "menus: a menu taller than it may be scrolls, with the keys and with the wheel" {
    var case: Case = try .init();
    defer case.deinit();
    var many: [elements.menu_entries_max]elements.MenuEntry = undefined;
    try give_many(&case, &many);
    const height = 64 * 22 + 2 * 4;
    try case.run(&.{ key("tab"), key("enter") }, 0);
    const box = case.ui.frame_of(.main).floats_in_scene()[0].box;
    try expect_equal(120, box.height);
    try expect_equal(0, scrolled(&case));
    // The pointer is over the second one, and what the keys bring under it does not count.
    const point: platform.Point = .{ .x = 60, .y = 22 + 35 };
    const keys = .{ key("end"), key("up"), key("up"), key("up"), key("up"), key("up") };
    try case.run(&(.{platform.Input{ .pointer_entered = point }} ++ keys), 0);
    try expect_equal(58, try lit(&case));
    try expect_equal(58 * 22, scrolled(&case));
    // Until it moves.
    const moved: platform.Input = .{ .pointer_moved = .{ .x = 61, .y = 22 + 35 } };
    try case.run(&(.{platform.Input{ .pointer_entered = point }} ++ keys ++ .{moved}), 0);
    try expect_equal(59, try lit(&case));
    // The wheel gets to both ends, a bit at a time.
    for ([_]f32{ -9, 9 }, [_]f64{ 0, height - 120 }) |distance, end| {
        for (0..8) |_| {
            var steps: [31]platform.Input = @splat(.{ .scrolled = .{ .x = 0, .y = distance } });
            steps[0] = .{ .pointer_entered = point };
            try case.run(&steps, 0);
        }
        try expect_equal(end, scrolled(&case));
    }
    // The menu of the last one is seen and used.
    try case.move(60, 22 + 120 - 4 - 11, 200);
    try case.expect(2, .none, 0);
    const child = case.ui.frame_of(.main).floats_in_scene()[1].box;
    try expect_equal(22 + 120 - 4 - 22 - 4, child.y);
    try case.press(.left, child.x + 20, child.y + 15);
    try case.expect(0, .copy, 1);
}

test "menus: one entry too many is left out, and the menu goes on" {
    var case: Case = try .init();
    defer case.deinit();
    var many: [elements.menu_entries_max + 1]elements.MenuEntry = undefined;
    try give_many(&case, &many);
    try case.run(&.{ key("tab"), key("enter"), key("end") }, 0);
    try expect_equal(63, try lit(&case));
    try case.run(&.{key("enter")}, 0);
    try case.expect(0, .new, 1);
}

test "menus: a submenu does not open once the pointer left its entry for a place without one" {
    var case: Case = try .init();
    defer case.deinit();
    try case.press(.left, 20, 10);
    // Over `more`, and then over the line above it before it opens.
    try case.move(60, 90, 0);
    try case.move(60, 73, 400);
    try case.expect(1, .none, 0);
    try case.move(60, 90, 400);
    try case.expect(2, .none, 0);
}

test "menus: escape closes one whose only entry that can be used was left out" {
    var case: Case = try .init();
    defer case.deinit();
    var many: [elements.menu_entries_max + 1]elements.MenuEntry = undefined;
    try give_many(&case, &many);
    for (many[0..elements.menu_entries_max]) |*entry| entry.item.is_enabled = false;
    try case.run(&.{ key("tab"), key("enter") }, 0);
    try case.expect(1, .none, 0);
    try case.run(&.{key("escape")}, 0);
    try case.expect(0, .none, 0);
}

test "menus: one whose button cannot be used any more closes, and does not come back" {
    var case: Case = try .init();
    defer case.deinit();
    const file = case.ui.store.read(case.page).?.state.file;
    try case.run(&.{ key("tab"), key("enter") }, 0);
    try case.expect(1, .none, 0);
    for ([_]bool{ false, true }) |is_enabled| {
        {
            var lease = case.ui.store.lease(file).?;
            defer lease.release();
            lease.value.state.is_enabled = is_enabled;
            lease.context.notify();
        }
        try case.run(&.{}, 40);
        try case.expect(0, .none, 0);
        try expect_equal(null, case.ui.store.read(file).?.state.opened);
    }
}

test "menus: one whose button is not shown any more closes, and does not come back" {
    var case: Case = try .init();
    defer case.deinit();
    const file = case.ui.store.read(case.page).?.state.file;
    try case.run(&.{ key("tab"), key("enter") }, 0);
    try case.expect(1, .none, 0);
    try change(&case, "hides", true);
    try case.expect(0, .none, 0);
    try expect_equal(null, case.ui.store.read(file).?.state.opened);
    try expect_equal(0, count_of(&case.ui.store, elements.Menu));
    try change(&case, "hides", false);
    try case.expect(0, .none, 0);
}
