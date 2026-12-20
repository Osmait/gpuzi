//! A text field in a window, used as a person would: with keys, with the mouse and with the
//! clipboard. Each letter is 5 wide and 10 tall.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const stdx = @import("stdx");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const TextField = elements.TextField;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const Action = enum { home };

/// Shows the field and counts what it says.
const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        field: core.Entity(TextField),
        changed: u32 = 0,
        submitted: u32 = 0,
        went_home: u32 = 0,
        size_seen: u32 = 0,
    },

    pub fn changed(page: *Page, context: *Context) void {
        page.state.changed += 1;
        page.state.size_seen = @intCast(context.read(page.state.field).?.text().len);
    }

    pub fn submitted(page: *Page, _: *Context) void {
        page.state.submitted += 1;
    }

    pub fn go_home(page: *Page, _: *Context, _: Action) void {
        page.state.went_home += 1;
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .keys = &.{
            .answers = context.answers(Action, &.{.home}, .go_home),
        } });
        try builder.leaf(.{ .view = page.state.field.view() });
        builder.close();
    }
};

pub const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    field: core.Entity(TextField),
    letters: *core.PlainText,

    pub fn init(bytes_max: u32) !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(TextField, 1) },
            .limits = .{ .nodes = 8, .text_size = 256, .glyphs = 256, .keys = 4 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        // The font only draws. Where things are comes from letters that are easy to count.
        ui.frame.text_maker = letters.maker();
        var made: TextField = try .init(allocator, .{
            .bytes_max = bytes_max,
            .text = .{ .size = 10, .line_height = 1 },
            .placeholder = "Search",
        });
        const field = ui.store.create(TextField, made) catch |failure| {
            made.deinit();
            return failure;
        };
        const page = try ui.store.create(Page, .{ .state = .{ .field = field } });
        {
            var lease = ui.store.lease(field).?;
            defer lease.release();
            lease.value.state.on_change = page.on(.changed);
            lease.value.state.on_submit = page.on(.submitted);
        }
        ui.show(page);
        ui.store.ask_focus(field, TextField.key);
        const size: platform.Size = .{ .width = 100, .height = 20 };
        const app: HeadlessApp = try .init(allocator, .{ .size = size });
        return .{ .ui = ui, .app = app, .page = page, .field = field, .letters = letters };
    }

    pub fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    pub fn run(case: *Case, events: []const platform.Input) !void {
        var script: [256]platform.Moment = undefined;
        // Long enough after the last run for its presses to be over.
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

    pub fn type_text(case: *Case, comptime written: []const u8) !void {
        var events: [64]platform.Input = undefined;
        var count: u32 = 0;
        var letters = (std.unicode.Utf8View.init(written) catch unreachable).iterator();
        while (letters.nextCodepointSlice()) |letter| : (count += 1) {
            events[count] = .{ .key_pressed = .{
                .key = @fromBackingInt(30),
                .text = platform.KeyText.of(letter).?,
            } };
        }
        try case.run(events[0..count]);
    }

    /// Before anything is written, and shown in the next frame.
    pub fn set_private(case: *Case, is_private: bool) void {
        var lease = case.ui.store.lease(case.field).?;
        defer lease.release();
        lease.value.data.options.is_private = is_private;
        lease.context.notify();
    }

    pub fn text(case: *const Case) []const u8 {
        return case.ui.store.read(case.field).?.text();
    }

    pub fn selected(case: *const Case) []const u8 {
        return case.ui.store.read(case.field).?.data.editor.selected();
    }
};

pub fn key(comptime stroke: []const u8) platform.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(31),
        .stroke = comptime stdx.Stroke.parse(stroke) catch unreachable,
    } };
}

test "field: what is written is there, and the app hears of it once it is done" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("niño");
    try expect_text("niño", case.text());
    const page = case.ui.store.read(case.page).?;
    try expect_equal(4, page.state.changed);
    try expect_equal(5, page.state.size_seen);
    try case.run(&.{ key("backspace"), key("home"), key("delete"), key("enter") });
    try expect_text("iñ", case.text());
    try expect_equal(1, case.ui.store.read(case.page).?.state.submitted);
    // Nothing was there to delete, so nobody has to know.
    const before = case.ui.store.read(case.page).?.state.changed;
    try case.run(&.{key("backspace")});
    try expect_equal(before, case.ui.store.read(case.page).?.state.changed);
}

test "field: copy, cut and paste" {
    var case: Case = try .init(16);
    defer case.deinit();
    try case.type_text("one two");
    try case.run(&.{ key("ctrl+shift+left"), key("ctrl+c"), key("home"), key("ctrl+v") });
    try expect_text("twoone two", case.text());
    try case.run(&.{ key("ctrl+a"), key("ctrl+x") });
    try expect_text("", case.text());
    try case.run(&.{key("ctrl+v")});
    try expect_text("twoone two", case.text());
    // It does not fit, so none of it is pasted.
    try case.run(&.{key("ctrl+v")});
    try expect_text("twoone two", case.text());
}

test "field: undo and redo, and the app hears of both" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("one two");
    try case.run(&.{ key("ctrl+a"), key("ctrl+c"), key("end"), key("ctrl+v"), key("ctrl+v") });
    try expect_text("one twoone twoone two", case.text());
    const before = case.ui.store.read(case.page).?.state.changed;
    try case.run(&.{ key("ctrl+z"), key("ctrl+z"), key("ctrl+z") });
    try expect_text("one ", case.text());
    try expect_equal(before + 3, case.ui.store.read(case.page).?.state.changed);
    try case.run(&.{ key("ctrl+shift+z"), key("ctrl+y") });
    try expect_text("one twoone two", case.text());
    // With nothing to undo nobody hears anything.
    try case.run(&.{ key("ctrl+z"), key("ctrl+z"), key("ctrl+z"), key("ctrl+z") });
    try expect_text("", case.text());
    try expect_equal(before + 8, case.ui.store.read(case.page).?.state.changed);
}

test "field: the mouse puts the cursor, selects, and selects words" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("one two three");
    const press: platform.Input = .{ .button_pressed = .left };
    const release: platform.Input = .{ .button_released = .left };
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 21, .y = 5 } }, press,
        .{ .pointer_moved = .{ .x = 34, .y = 5 } },   release,
        // It is not held any more.
        .{ .pointer_moved = .{ .x = 90, .y = 5 } },
    });
    try expect_text("two", case.selected());
    // Out of the window while it is held, up to the start.
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 16, .y = 5 } },  press,
        .{ .pointer_moved = .{ .x = -50, .y = -50 } }, release,
    });
    try expect_text("one", case.selected());
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 50, .y = 5 } }, press, release, press, release,
    });
    try expect_text("three", case.selected());
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 50, .y = 5 } }, press, release, press, release, press,
        release,
    });
    try expect_text("one two three", case.selected());
}

test "field: shift and a press select up to there" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("abcdef");
    try case.run(&.{
        key("home"),
        .{ .pointer_entered = .{ .x = 20, .y = 5 } },
    });
    const shift: platform.Key = @fromBackingInt(42);
    var script: [12]platform.Moment = undefined;
    for (&script, 1..) |*moment, number| {
        moment.* = .{ .time_ns = case.app.queue.time_last_ns + number * std.time.ns_per_s };
    }
    for ([_]platform.Input{
        .focus_gained,
        .{ .pointer_entered = .{ .x = 20, .y = 5 } },
        .{ .key_pressed = .{ .key = shift } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    }, script[2..7]) |input, *moment| moment.event = .{ .input = input };
    try case.app.run(case.ui.view(), &script);
    try expect_text("abcd", case.selected());
}

test "field: a letter shapes one text, and only the field is described" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("ab");
    const before = case.letters.count;
    try case.type_text("c");
    try expect_equal(before + 1, case.letters.count);
    // Moving shapes nothing.
    try case.run(&.{ key("left"), key("shift+left"), key("end") });
    try expect_equal(before + 1, case.letters.count);
}

test "field: the shortcuts of the app go before those of the field" {
    var case: Case = try .init(64);
    defer case.deinit();
    case.ui.shortcuts = core.shortcuts(Action, .{.{ "home", .home }});
    try case.type_text("ab");
    try case.run(&.{ key("home"), key("backspace") });
    try expect_equal(1, case.ui.store.read(case.page).?.state.went_home);
    // The cursor is still at the end.
    try expect_text("a", case.text());
}
