//! Shortcuts of two keys in a window (ADR 0109).

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;
const key = @import("field_test.zig").key;

/// A key that also writes.
fn letter(comptime text: []const u8) platform.Input {
    var input = key(text);
    input.key_pressed.text = platform.KeyText.of(text).?;
    return input;
}

const Action = enum { save, comment, close, print };

/// Counts what each action ran, and keeps what was written.
const Page = struct {
    state: struct {
        ran: [4]u32 = @splat(0),
        written: u32 = 0,
        ran_ns: u64 = 0,
        text: [8]core.Typed = undefined,
    } = .{},

    pub fn act(page: *Page, context: *core.Context(Page), action: Action) void {
        page.state.ran[@backingInt(action)] += 1;
        page.state.ran_ns = context.now_ns();
    }

    pub fn write(page: *Page, _: *core.Context(Page), typed: core.Typed) void {
        page.state.text[page.state.written] = typed;
        page.state.written += 1;
    }

    pub fn describe(
        _: *const Page,
        context: *const core.Context(Page),
        builder: *core.Builder,
    ) !void {
        try builder.leaf(.{ .key = 1, .style = .{ .grow = 1 }, .keys = &.{
            .takes_focus = true,
            .on_text = context.on(.write),
            .answers = context.answers(Action, &.{ .save, .comment, .close, .print }, .act),
        } });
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
            .fonts = null,
            .shortcuts = core.shortcuts(Action, .{
                .{ "ctrl+k ctrl+s", .save },
                .{ "g c", .comment },
                .{ "ctrl+k", .close },
                .{ "ctrl+k ctrl+p", .close },
                .{ "ctrl+p", .print },
            }),
        });
        errdefer ui.deinit(allocator);
        const page = try ui.store.create(Page, .{});
        ui.show(page);
        return .{ .ui = ui, .app = try .init(allocator, .{}), .page = page };
    }

    fn deinit(case: *Case) void {
        case.app.deinit(std.testing.allocator);
        case.ui.deinit(std.testing.allocator);
    }

    /// The keys one after the other, and then `wait_ms` go by.
    fn run(case: *Case, inputs: []const platform.Input, wait_ms: u64) !void {
        var script: [20]platform.Moment = undefined;
        var time_ns = case.app.queue.time_last_ns + std.time.ns_per_ms;
        script[0] = .{ .time_ns = time_ns, .event = .{ .input = .focus_gained } };
        var count: usize = 1;
        for (inputs) |input| {
            time_ns += 20 * std.time.ns_per_ms;
            script[count] = .{ .time_ns = time_ns, .event = .{ .input = input } };
            count += 1;
            if (input != .key_pressed) continue;
            const released: platform.Input = .{ .key_released = input.key_pressed.key };
            script[count] = .{ .time_ns = time_ns, .event = .{ .input = released } };
            count += 1;
        }
        script[count] = .{ .time_ns = time_ns + wait_ms * std.time.ns_per_ms };
        try case.app.run(case.ui.view(), script[0 .. count + 1]);
    }

    fn expect(case: *Case, ran: [3]u32, written: u32) !void {
        const state = case.ui.store.read(case.page).?.state;
        try expect_equal(ran, state.ran[0..3].*);
        try expect_equal(written, state.written);
    }
};

test "chords: the second key runs it, and only then" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("ctrl+k") }, 500);
    try case.expect(.{ 0, 0, 0 }, 0);
    try case.run(&.{key("ctrl+s")}, 0);
    try case.expect(.{ 1, 0, 0 }, 0);
    try case.run(&.{ letter("g"), letter("c") }, 0);
    try case.expect(.{ 1, 1, 0 }, 0);
}

test "chords: a first key that waited in vain does what it does alone" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{ key("tab"), key("ctrl+k") }, 1_100);
    try case.expect(.{ 0, 0, 1 }, 0);
    // Another key says that nobody meant it.
    try case.run(&.{ key("ctrl+k"), letter("x") }, 0);
    try case.expect(.{ 0, 0, 2 }, 1);
    // A letter that begins one is still a letter.
    try case.run(&.{ letter("g"), letter("x") }, 0);
    try case.expect(.{ 0, 0, 2 }, 3);
    // It begins again with the one that ended the other.
    try case.run(&.{ letter("g"), key("ctrl+k"), key("ctrl+s") }, 0);
    try case.expect(.{ 1, 0, 2 }, 4);
}

test "chords: a first key that waits in vain runs at its time, and holding it is not another" {
    var case: Case = try .init();
    defer case.deinit();
    const ms = std.time.ns_per_ms;
    const first = key("ctrl+k").key_pressed;
    try case.app.run(case.ui.view(), &.{
        .{ .time_ns = 10 * ms, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 20 * ms, .event = .{ .input = key("tab") } },
        .{ .time_ns = 30 * ms, .event = .{ .input = .{ .key_released = first.key } } },
        .{ .time_ns = 100 * ms, .event = .{ .input = .{ .key_pressed = first } } },
        .{ .time_ns = 700 * ms, .event = .{ .input = .{ .key_repeated = first } } },
        .{ .time_ns = 740 * ms, .event = .{ .input = .{ .key_repeated = first } } },
        // Nothing comes from outside until much later.
        .{ .time_ns = 9_000 * ms },
    });
    try case.expect(.{ 0, 0, 1 }, 0);
    try expect_equal(1_100 * ms, case.ui.store.read(case.page).?.state.ran_ns);
}

test "chords: a press of the mouse and losing the window forget the first key" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{
        key("tab"),
        key("ctrl+k"),
        .{ .pointer_entered = .{ .x = 5, .y = 5 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
        key("ctrl+s"),
    }, 2_000);
    try case.expect(.{ 0, 0, 0 }, 0);
    try case.run(&.{ key("ctrl+k"), .focus_lost }, 2_000);
    try case.expect(.{ 0, 0, 0 }, 0);
}

/// Another view, which nobody tells that the keys are others.
const Help = struct {
    state: struct {} = .{},
    data: struct { seen: *?stdx.Stroke },

    /// What it points to belongs to the test.
    pub fn deinit(_: *Help) void {}

    pub fn describe(
        help: *const Help,
        context: *const core.Context(Help),
        builder: *core.Builder,
    ) !void {
        help.data.seen.* = context.shortcuts()[0].stroke;
        try builder.leaf(.{});
    }
};

/// Changes its own keys, and shows the ones that it has.
const Settings = struct {
    state: struct { refused: u32 = 0, help: core.Entity(Help) },

    pub fn act(settings: *Settings, context: *core.Context(Settings), action: Action) void {
        var room: [4]core.Shortcut = undefined;
        const text = if (action == .save) "f2 comment\nctrl+s -" else "f2 save\nf3 close";
        const read = core.read_shortcuts(Action, text, usual, &room) catch unreachable;
        context.set_shortcuts(read.list) catch {
            settings.state.refused += 1;
        };
    }

    pub fn describe(
        settings: *const Settings,
        context: *const core.Context(Settings),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{
            .key = context.shortcuts().len,
            .style = .{ .grow = 1 },
            .keys = &.{ .answers = context.answers(Action, &.{ .save, .comment }, .act) },
        });
        try builder.leaf(.{ .view = settings.state.help.view() });
        builder.close();
    }
};

const usual = core.shortcuts(Action, .{ .{ "ctrl+s", .save }, .{ "ctrl+w", .close } });

test "shortcuts: an app changes them while it runs, also in the menus" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Settings, 1), .of(Help, 1) },
        .limits = .{ .nodes = 16, .glyphs = 16 },
        .fonts = null,
        .shortcuts = usual,
        .shortcuts_max = 3,
        .sources = .{ .desktop = .{ .name = "Settings" }, .is_scripted = true },
    });
    defer ui.deinit(allocator);
    var seen: ?stdx.Stroke = null;
    const help = try ui.store.create(Help, .{ .data = .{ .seen = &seen } });
    const settings = try ui.store.create(Settings, .{ .state = .{ .help = help } });
    ui.show(settings);
    ui.set_menus(.{ .bar = &.{.{ .title = "File", .items = &.{.of("Save", Action.save)} }} });
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);

    try app.run(ui.view(), &.{.{ .time_ns = 20_000_000 }});
    try expect_equal(2, app.menus.?.shortcuts.len);
    try expect_equal(core.stroke("ctrl+s"), app.menus.?.shortcuts[0].stroke);

    try app.run(ui.view(), &.{
        .{ .time_ns = 40_000_000, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 50_000_000, .event = .{ .input = key("ctrl+s") } },
        .{ .time_ns = 60_000_000 },
    });
    try expect_equal(core.stroke("f2"), app.menus.?.shortcuts[0].stroke);
    try expect_equal(core.stroke("f2"), ui.store.shortcuts[0].stroke);
    try expect_equal(core.stroke("f2"), seen.?);
    // The one that does nothing now has a place too.
    try expect_equal(3, ui.store.shortcuts.len);

    // These are four, and there is room for three: what there was goes on.
    try app.run(ui.view(), &.{
        .{ .time_ns = 70_000_000, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 80_000_000, .event = .{ .input = key("ctrl+s") } },
        .{ .time_ns = 85_000_000, .event = .{ .input = .{ .key_released = @fromBackingInt(31) } } },
        .{ .time_ns = 90_000_000, .event = .{ .input = key("f2") } },
        .{ .time_ns = 100_000_000 },
    });
    try expect_equal(1, ui.store.read(settings).?.state.refused);
    try expect_equal(3, ui.store.shortcuts.len);
    try expect_equal(core.stroke("ctrl+s"), ui.store.shortcuts[1].stroke);
}

test "shortcuts: a key without anything to do neither moves the focus nor presses" {
    var case: Case = try .init();
    defer case.deinit();
    var room: [8]core.Shortcut = undefined;
    const read = try core.read_shortcuts(Action, "tab -\nctrl+k -", case.ui.store.shortcuts, &room);
    case.ui.store.shortcuts = read.list;
    try case.run(&.{ key("tab"), key("ctrl+k") }, 0);
    try expect_equal(null, case.ui.frame_of(.main).focus.current);
    try case.expect(.{ 0, 0, 0 }, 0);
    // The other way round is another key.
    try case.run(&.{key("shift+tab")}, 0);
    try std.testing.expect(case.ui.frame_of(.main).focus.current != null);
}

test "shortcuts: a key alone that the person writes does not wait for the usual ones of two" {
    var case: Case = try .init();
    defer case.deinit();
    var room: [8]core.Shortcut = undefined;
    const usual_ones = case.ui.store.shortcuts;
    for ([_]struct { []const u8, [3]u32 }{
        .{ "ctrl+k comment", .{ 0, 1, 0 } },
        .{ "ctrl+k comment\nctrl+k ctrl+s -", .{ 0, 2, 0 } },
        // Whoever wants both writes both, and then it waits.
        .{ "ctrl+k comment\nctrl+k ctrl+s save", .{ 0, 2, 0 } },
    }) |line| {
        const read = try core.read_shortcuts(Action, line[0], usual_ones, &room);
        case.ui.store.shortcuts = read.list;
        try case.run(&.{ key("tab"), key("ctrl+k") }, 100);
        try case.expect(line[1], 0);
        case.ui.chord = null;
    }
}

test "chords: a letter that waited is written, whatever comes after it" {
    const click = [_]platform.Input{
        .{ .pointer_entered = .{ .x = 5, .y = 5 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    };
    const composed: platform.Input = .{ .text_written = platform.KeyText.of("é").? };
    for ([_]struct { []const platform.Input, []const []const u8 }{
        .{ &(.{ key("tab"), letter("g") } ++ click), &.{"g"} },
        .{ &.{ key("tab"), letter("g"), .focus_lost }, &.{"g"} },
        .{ &.{ key("tab"), letter("g"), .{ .reset = .{} } }, &.{"g"} },
        .{ &.{ key("tab"), letter("g"), composed }, &.{ "g", "é" } },
        // This one writes nothing.
        .{ &.{ key("tab"), key("ctrl+k"), .focus_lost }, &.{} },
    }) |each| {
        var case: Case = try .init();
        defer case.deinit();
        try case.run(each[0], 1_500);
        try case.expect(.{ 0, 0, 0 }, @intCast(each[1].len));
        for (each[1], case.ui.store.read(case.page).?.state.text[0..each[1].len]) |text, typed| {
            var room: [core.Typed.size_max]u8 = undefined;
            try std.testing.expectEqualStrings(text, typed.slice(&room));
        }
    }
}

test "chords: holding the second key does not run what it does alone" {
    var case: Case = try .init();
    defer case.deinit();
    const ms = std.time.ns_per_ms;
    const first = key("ctrl+k").key_pressed;
    const second = key("ctrl+p").key_pressed;
    try case.app.run(case.ui.view(), &.{
        .{ .time_ns = 10 * ms, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 20 * ms, .event = .{ .input = key("tab") } },
        .{ .time_ns = 30 * ms, .event = .{ .input = .{ .key_released = first.key } } },
        .{ .time_ns = 100 * ms, .event = .{ .input = .{ .key_pressed = first } } },
        .{ .time_ns = 150 * ms, .event = .{ .input = .{ .key_released = first.key } } },
        .{ .time_ns = 200 * ms, .event = .{ .input = .{ .key_pressed = second } } },
        .{ .time_ns = 700 * ms, .event = .{ .input = .{ .key_repeated = second } } },
        .{ .time_ns = 740 * ms, .event = .{ .input = .{ .key_repeated = second } } },
    });
    try expect_equal([4]u32{ 0, 0, 1, 0 }, case.ui.store.read(case.page).?.state.ran);
    // Pressed again, it is itself, and holding it goes on.
    try case.app.run(case.ui.view(), &.{
        .{ .time_ns = 800 * ms, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 900 * ms, .event = .{ .input = .{ .key_pressed = second } } },
        .{ .time_ns = 1_400 * ms, .event = .{ .input = .{ .key_repeated = second } } },
    });
    try expect_equal([4]u32{ 0, 0, 1, 2 }, case.ui.store.read(case.page).?.state.ran);
}

test "chords: a first key that the mouse forgot does nothing while it is still held" {
    var case: Case = try .init();
    defer case.deinit();
    const ms = std.time.ns_per_ms;
    const first = key("ctrl+k").key_pressed;
    const over: platform.Input = .{ .pointer_entered = .{ .x = 5, .y = 5 } };
    try case.app.run(case.ui.view(), &.{
        .{ .time_ns = 10 * ms, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 20 * ms, .event = .{ .input = key("tab") } },
        .{ .time_ns = 30 * ms, .event = .{ .input = .{ .key_released = first.key } } },
        .{ .time_ns = 100 * ms, .event = .{ .input = .{ .key_pressed = first } } },
        .{ .time_ns = 200 * ms, .event = .{ .input = over } },
        .{ .time_ns = 300 * ms, .event = .{ .input = .{ .button_pressed = .left } } },
        .{ .time_ns = 600 * ms, .event = .{ .input = .{ .key_repeated = first } } },
        .{ .time_ns = 640 * ms, .event = .{ .input = .{ .key_repeated = first } } },
    });
    try case.expect(.{ 0, 0, 0 }, 0);
}

test "chords: a first key with nothing to do alone waits, and takes whatever comes after it" {
    var case: Case = try .init();
    defer case.deinit();
    var room: [8]core.Shortcut = undefined;
    const own = "ctrl+k -\nctrl+k ctrl+s save\nctrl+k c comment";
    const read = try core.read_shortcuts(Action, own, case.ui.store.shortcuts, &room);
    case.ui.store.shortcuts = read.list;
    try case.run(&.{ key("tab"), key("ctrl+k") }, 60_000);
    try expect_equal(stdx.Stroke.parse("ctrl+k") catch unreachable, case.ui.store.first_key.?);
    try case.run(&.{letter("c")}, 0);
    try case.expect(.{ 0, 1, 0 }, 0);
    try expect_equal(null, case.ui.store.first_key);
    // It goes with none, and it is no letter of a text. The one after it is.
    try case.run(&.{ key("ctrl+k"), letter("x"), letter("y") }, 0);
    try case.expect(.{ 0, 1, 0 }, 1);
    // Nor is a letter that a dead key made.
    var made = letter("x");
    made.key_pressed.stroke = null;
    try case.run(&.{ key("ctrl+k"), made, letter("y") }, 0);
    try case.expect(.{ 0, 1, 0 }, 2);
    // A press of the mouse ends the wait too.
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 5, .y = 5 } },
        key("ctrl+k"),
        .{ .button_pressed = .left },
        .{ .button_released = .left },
        letter("c"),
    }, 0);
    try case.expect(.{ 0, 1, 0 }, 3);
    try expect_equal(null, case.ui.store.first_key);
}
