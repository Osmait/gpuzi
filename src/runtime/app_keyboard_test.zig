//! What is held when nobody will say how it goes on: it ends once, for who heard it start and in
//! its window, and who hears that may do anything.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const files = @import("test_fonts");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const WindowIndex = stdx.WindowIndex;
const expect_equal = std.testing.expectEqual;
const expect_strings = std.testing.expectEqualStrings;

const Verb = enum { comment, close };

/// A bar that is dragged, over a box that is written in and hears the keys. It writes down what it
/// hears, with a letter for each thing.
const Page = struct {
    const Context = core.Context(Page);
    const bar_key = 1;
    const box_key = 2;
    const page_key = 3;

    state: struct {
        notes: [32]u8 = @splat(0),
        size: u32 = 0,
        /// What it does when it hears that a key goes up, or that nobody drags any more.
        does: enum { nothing, asks, leaves } = .nothing,
        /// It fills the window that opens then, which is this one.
        other: ?core.Entity(Page) = null,
        opens: WindowIndex = .of(2),
    } = .{},

    fn note(page: *Page, letter: u8) void {
        page.state.notes[page.state.size] = letter;
        page.state.size += 1;
    }

    pub fn strike(page: *Page, context: *Context, struck: core.Struck) void {
        page.note(switch (struck.what) {
            .press => 'd',
            .repeat => 'r',
            .release => 'u',
        });
        if (struck.what == .release) page.end(context);
    }

    pub fn write(page: *Page, _: *Context, _: core.Typed) void {
        page.note('t');
    }

    pub fn drag(page: *Page, context: *Context, dragged: core.Dragged) void {
        page.note(switch (dragged.what) {
            .press => 'P',
            .drag => return,
            .release => 'R',
            .cancel => 'C',
        });
        if (dragged.what == .cancel) page.end(context);
    }

    pub fn hold(page: *Page, _: *Context, held: stdx.Modifiers) void {
        page.note(if (held == stdx.Modifiers{}) 'n' else 'm');
    }

    /// A shortcut, which asks something of its window.
    pub fn act(page: *Page, context: *Context, _: Verb) void {
        page.note('a');
        context.ask_window(.{ .maximize = true });
    }

    fn end(page: *Page, context: *Context) void {
        switch (page.state.does) {
            .nothing => {},
            .asks => context.ask_window(.{ .maximize = true }),
            .leaves => page.leave(context),
        }
    }

    pub fn wheel(page: *Page, context: *Context, _: core.Wheeled) void {
        page.leave(context);
    }

    /// Closes the second window, opens one and asks for more, some of it at once.
    fn leave(page: *Page, context: *Context) void {
        const other = page.state.other orelse return;
        page.state.other = null;
        context.close_window(.of(1));
        context.open_window(page.state.opens, other, .{
            .title = "Another one",
            .size = .{ .width = 100, .height = 100 },
        });
        // The bytes are only there now, so all that was asked is done before this returns.
        const pixels: stdx.WindowIcon = .{ .pixels = .{ .side = 1, .bytes = &.{ 1, 2, 3, 255 } } };
        context.ask_window_in(.main, .{ .icon = pixels });
        context.ask_window_in(.main, .{ .full_screen = true });
    }

    pub fn describe(_: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{
            .key = page_key,
            .style = .{ .direction = .column, .grow = 1 },
            // As it turns while all the rest is held.
            .keys = &.{ .on_wheel = context.on(.wheel), .wheel_modifiers = .{ .alt = true } },
        });
        try builder.leaf(.{
            .key = bar_key,
            .style = .{ .height = .{ .points = 20 }, .shrink = 0 },
            .fill = .{ .red = 9, .green = 9, .blue = 9 },
            .keys = &.{ .on_drag = context.on(.drag) },
        });
        try builder.leaf(.{
            .key = box_key,
            .style = .{ .grow = 1 },
            .keys = &.{
                .takes_focus = true,
                .on_text = context.on(.write),
                .on_key = context.on(.strike),
                .answers = context.answers(Verb, &.{ .comment, .close }, .act),
            },
        });
        builder.close();
    }
};

/// Two windows with a page each, and room for one more.
const Case = struct {
    ui: Ui,
    /// The second one is for who shows the same after the first one ended.
    apps: [2]HeadlessApp,
    app: *HeadlessApp,
    pages: [3]core.Entity(Page) = undefined,
    moments: [32]platform.Moment = undefined,
    count: u32 = 0,
    time_ns: u64 = 0,

    const windows = 3;

    fn init(case: *Case) !void {
        const allocator = std.testing.allocator;
        case.* = .{ .ui = undefined, .apps = undefined, .app = &case.apps[0] };
        case.ui = try .init(allocator, .{
            .entities = &.{.of(Page, windows)},
            .limits = .{ .nodes = 16, .keys = 8, .texts = 4, .glyphs = 64 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
            .shortcuts = core.shortcuts(Verb, .{
                .{ "g c", .comment }, .{ "ctrl+k ctrl+s", .comment }, .{ "ctrl+k", .close },
            }),
            .hides_pointer = true,
            .windows = windows,
            .inspector = .{},
        });
        errdefer case.ui.deinit(allocator);
        for (&case.pages) |*page| page.* = try case.ui.store.create(Page, .{});
        case.ui.show(case.pages[0]);
        case.ui.show_in(.of(1), case.pages[1]);
        case.ui.hear_modifiers(case.pages[1].on(.hold));
        case.apps[0] = try .init(allocator, .{ .windows = windows, .open_at_start = 1 });
        errdefer case.apps[0].deinit(allocator);
        case.apps[1] = try .init(allocator, .{ .windows = windows, .open_at_start = 1 });
        case.add(.main, null);
    }

    fn deinit(case: *Case) void {
        for (&case.apps) |*app| app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    fn add(case: *Case, window: WindowIndex, event: ?platform.Event) void {
        case.time_ns += 20 * std.time.ns_per_ms;
        case.moments[case.count] = .{ .time_ns = case.time_ns, .window = window, .event = event };
        case.count += 1;
    }

    fn input(case: *Case, window: WindowIndex, what: platform.Input) void {
        case.add(window, .{ .input = what });
    }

    /// With time at the end for what was asked while it ran, or before.
    fn run(case: *Case) !void {
        for (0..3) |_| case.add(.main, null);
        try case.app.run(case.ui.view(), case.moments[0..case.count]);
        case.count = 0;
    }

    /// One of each thing, all in the second window.
    fn hold_all(case: *Case) void {
        var pieces: platform.KeyText.Pieces = .{ .rest = "a text that comes in several" };
        case.input(.of(1), .focus_gained);
        case.input(.of(1), .{ .pointer_entered = .{ .x = 50, .y = 60 } });
        case.input(.of(1), .{ .finger_pressed = .{ .x = 50, .y = 10 } });
        case.input(.of(1), press_of(15, "tab"));
        case.input(.of(1), .{ .key_released = @fromBackingInt(15) });
        case.input(.of(1), .{ .modifiers_changed = .{ .alt = true } });
        case.input(.of(1), .{ .text_written = pieces.next().? });
        case.input(.of(1), press_of(17, "w"));
        case.input(.of(1), half);
    }

    fn page_of(case: *Case, index: u32) *@FieldType(Page, "state") {
        var lease = case.ui.store.lease(case.pages[index]).?;
        defer lease.release();
        return &lease.value.state;
    }

    fn expect_notes(case: *Case, expected: []const u8) !void {
        const state = case.page_of(1);
        try expect_strings(expected, state.notes[0..state.size]);
    }

    /// What its handlers asked of "the window".
    fn expect_asked(case: *const Case, expected: WindowIndex) !void {
        var count: u32 = 0;
        for (case.app.commands[0..case.app.command_count]) |command| {
            if (command.what != .maximize) continue;
            count += 1;
            try expect_equal(expected, command.window);
        }
        try std.testing.expect(count > 0);
    }

    fn expect_no_keys(case: *const Case) !void {
        const keyboard = &case.ui.keyboard;
        for (keyboard.held_keys.entries) |entry| try expect_equal(null, entry);
        try expect_equal(null, case.ui.chord);
        try expect_equal(false, keyboard.written.is_open);
        try expect_equal(stdx.Modifiers{}, keyboard.modifiers_told);
        try expect_equal(false, case.ui.is_pointer_hidden);
    }
};

fn press_of(place: u32, comptime stroke: []const u8) platform.Input {
    return .{ .key_pressed = .{ .key = @fromBackingInt(place), .stroke = core.stroke(stroke) } };
}

/// The first key of a shortcut of two, which is a letter too.
const half: platform.Input = .{ .key_pressed = .{
    .key = @fromBackingInt(34),
    .stroke = core.stroke("g"),
    .text = platform.KeyText.of("g").?,
} };

const all_held = "Pmdd";
/// The two keys go up, the letter is written, and there are no modifiers.
const keys_over = all_held ++ "uutn";
/// And nobody drags the bar.
const all_over = keys_over ++ "C";

/// The ways in which nobody will say how it goes on.
const End = enum {
    window_closes,
    app_closes_it,
    /// And another one opens in its place at once, which held nothing.
    app_replaces_it,
    another_app,
    inspector,
    focus_lost,
    reset,

    fn happen(end: End, case: *Case) !void {
        if (end == .another_app) {
            try case.run();
            // It has its own clock.
            case.app = &case.apps[1];
            case.time_ns = 0;
        }
        switch (end) {
            .window_closes => case.add(.of(1), .close_requested),
            // In a function of the first window, where the wheel turns.
            .app_closes_it, .app_replaces_it => {
                case.page_of(0).other = case.pages[2];
                if (end == .app_replaces_it) case.page_of(0).opens = .of(1);
                case.input(.main, .{ .pointer_entered = .{ .x = 50, .y = 60 } });
                case.input(.main, .{ .scrolled = .{ .x = 0, .y = 40 } });
            },
            // As any app when it starts. What was asked between the two is done then.
            .another_app => case.input(.main, .focus_gained),
            .inspector => case.input(.of(1), press_of(23, "ctrl+shift+i")),
            .focus_lost => case.input(.of(1), .focus_lost),
            // It is of the whole app, and not of the window where things are held.
            .reset => case.input(.main, .{ .reset = .{} }),
        }
        try case.run();
    }
};

test "app keyboard: all that is held ends once, whatever ends it" {
    for (std.enums.values(End)) |end| {
        errdefer std.debug.print("it ends with {t}\n", .{end});
        var case: Case = undefined;
        try case.init();
        defer case.deinit();
        case.hold_all();
        try end.happen(&case);
        try case.expect_no_keys();
        // Who only loses the focus still has the finger on the screen.
        const finger_stays = end == .focus_lost;
        try expect_equal(finger_stays, case.ui.gesture.is_holding());
        try expect_equal(finger_stays, case.ui.finger.does == .drags);
        try case.expect_notes(if (finger_stays) keys_over else all_over);
        try expect_equal(0, case.page_of(2).size);
    }
}

test "app keyboard: who hears that it ends may ask, close and open windows" {
    for (std.enums.values(End)) |end| for ([_]bool{ false, true }) |leaves| {
        errdefer std.debug.print("it ends with {t}, and it leaves: {}\n", .{ end, leaves });
        var case: Case = undefined;
        try case.init();
        defer case.deinit();
        case.page_of(1).does = if (leaves) .leaves else .asks;
        case.page_of(1).other = case.pages[2];
        case.hold_all();
        try end.happen(&case);
        const finger_stays = end == .focus_lost and !leaves;
        try case.expect_notes(if (finger_stays) keys_over else all_over);
        try case.expect_no_keys();
        try expect_equal(finger_stays, case.ui.gesture.is_holding());
        try std.testing.expect(!case.ui.keyboard.is_lost and !case.ui.gesture.is_lost);
        // Each one is about its own window, or about the first one when that closed.
        const is_gone = end == .window_closes or end == .app_closes_it or end == .app_replaces_it;
        if (!leaves) try case.expect_asked(if (is_gone) .main else .of(1));
        const closes = leaves or end == .window_closes or end == .app_closes_it;
        try expect_equal(!closes, case.app.others[0].?.is_open);
        try expect_equal(leaves or end == .app_closes_it, case.app.others[1].?.is_open);
    };
}

test "app keyboard: what is asked between two apps is done in the next one" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.page_of(0).does = .leaves;
    case.page_of(0).other = case.pages[2];
    case.input(.main, .focus_gained);
    case.input(.main, press_of(15, "tab"));
    case.input(.main, press_of(17, "w"));
    try End.another_app.happen(&case);
    try expect_equal(2, case.page_of(0).size);
    try expect_equal(false, case.app.others[0].?.is_open);
    try expect_equal(true, case.app.others[1].?.is_open);
}

test "app keyboard: a first key that waited in vain asks its own window, wherever the mouse is" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.input(.of(1), .focus_gained);
    case.input(.of(1), press_of(15, "tab"));
    case.input(.of(1), press_of(37, "ctrl+k"));
    case.input(.main, .{ .pointer_entered = .{ .x = 50, .y = 60 } });
    case.time_ns += std.time.ns_per_s;
    try case.run();
    try case.expect_notes("da");
    try case.expect_asked(.of(1));
}

test "app keyboard: all of it is held before it ends" {
    var case: Case = undefined;
    try case.init();
    defer case.deinit();
    case.hold_all();
    try case.run();
    try case.expect_notes(all_held);
    const keyboard = &case.ui.keyboard;
    try std.testing.expect(keyboard.held_keys.is_holding() and keyboard.written.is_open);
    try std.testing.expect(case.ui.chord != null and case.ui.is_pointer_hidden);
    try expect_equal(stdx.Modifiers{ .alt = true }, keyboard.modifiers_told);
    try expect_equal(.drags, case.ui.finger.does);
}
