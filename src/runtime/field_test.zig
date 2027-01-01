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
const is_mac = @import("builtin").os.tag.isDarwin();
/// These have other keys in each system. On a Mac there is only one to do something again.
const select_word_left = if (is_mac) key("alt+shift+left") else key("ctrl+shift+left");
const redo = if (is_mac) key("super+shift+z") else key("ctrl+y");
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
        refused: u32 = 0,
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

    pub fn refused(page: *Page, _: *Context) void {
        page.state.refused += 1;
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
        ui.frame_of(.main).text_maker = letters.maker();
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

    /// What an input method says, one thing in each turn.
    pub fn hear(case: *Case, events: []const platform.Event) !void {
        var script: [64]platform.Moment = undefined;
        const start_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        for (&script, 1..) |*moment, number| {
            moment.* = .{ .time_ns = start_ns + number * std.time.ns_per_ms };
        }
        script[2].event = .{ .input = .focus_gained };
        for (events, 0..) |event, index| script[4 + 2 * index].event = event;
        try case.app.run(case.ui.view(), script[0 .. 8 + 2 * events.len]);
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
    try case.run(&.{ select_word_left, key("primary+c"), key("home"), key("primary+v") });
    try expect_text("twoone two", case.text());
    try case.run(&.{ key("primary+a"), key("primary+x") });
    try expect_text("", case.text());
    try case.run(&.{key("primary+v")});
    try expect_text("twoone two", case.text());
    // It does not fit, so none of it is pasted.
    try case.run(&.{key("primary+v")});
    try expect_text("twoone two", case.text());
}

test "field: the app hears that something did not fit, each time" {
    var case: Case = try .init(8);
    defer case.deinit();
    {
        var lease = case.ui.store.lease(case.field).?;
        defer lease.release();
        lease.value.state.on_too_long = case.page.on(.refused);
    }
    const state = &case.ui.store.read(case.page).?.state;
    try case.type_text("12345");
    try case.run(&.{ key("primary+a"), key("primary+c"), key("end") });
    try expect_equal(0, state.refused);
    const changed = state.changed;
    try case.run(&.{key("primary+v")});
    try expect_equal(1, state.refused);
    try case.type_text("678");
    try expect_equal(1, state.refused);
    try case.type_text("9");
    try expect_equal(2, state.refused);
    try expect_text("12345678", case.text());
    // Nothing changed when it did not fit.
    try expect_equal(changed + 3, state.changed);
    // The clipboard may have more than the app takes from it. An empty one is another thing.
    for ([_]core.PasteAnswer{ .too_long, .nothing, .failed }) |answer| {
        _ = case.ui.store.dispatch(case.field.on(.pasted).with(answer));
    }
    try expect_equal(3, state.refused);
    try expect_text("12345678", case.text());
}

test "field: what could not be copied is not cut" {
    var case: Case = try .init(16);
    defer case.deinit();
    try case.type_text("one two");
    case.app.clipboard_memory.deinit(std.testing.allocator);
    case.app.clipboard_memory = try .init(std.testing.allocator, .{ .text_bytes_max = 3 });
    try case.run(&.{ key("primary+a"), key("primary+x") });
    try expect_text("one two", case.text());
    try case.run(&.{ key("end"), select_word_left, key("primary+x") });
    try expect_text("one ", case.text());
}

test "field: undo and redo, and the app hears of both" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("one two");
    try case.run(&.{ key("primary+a"), key("primary+c"), key("end") });
    try case.run(&.{ key("primary+v"), key("primary+v") });
    try expect_text("one twoone twoone two", case.text());
    const before = case.ui.store.read(case.page).?.state.changed;
    try case.run(&.{ key("primary+z"), key("primary+z"), key("primary+z") });
    try expect_text("one ", case.text());
    try expect_equal(before + 3, case.ui.store.read(case.page).?.state.changed);
    try case.run(&.{ key("primary+shift+z"), redo });
    try expect_text("one twoone two", case.text());
    // With nothing to undo nobody hears anything.
    try case.run(&.{ key("primary+z"), key("primary+z"), key("primary+z"), key("primary+z") });
    try expect_text("", case.text());
    try expect_equal(before + 8, case.ui.store.read(case.page).?.state.changed);
}

test "field: the mouse puts the cursor, selects, and selects words" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("one two three");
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

test "field: shift that was down before the window had the focus counts for a press too" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("abcdef");
    try case.run(&.{key("home")});
    // The compositor says that it is held, and nobody saw it go down.
    try case.run(&.{
        .{ .modifiers_changed = .{ .shift = true } },
        enter(20),
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    });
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
    case.ui.store.shortcuts = core.shortcuts(Action, .{.{ "home", .home }});
    try case.type_text("ab");
    try case.run(&.{ key("home"), key("backspace") });
    try expect_equal(1, case.ui.store.read(case.page).?.state.went_home);
    // The cursor is still at the end.
    try expect_text("a", case.text());
}

pub fn compose(text: []const u8, start: u32, end: u32) platform.Event {
    return .{ .composed = .{ .text = text, .caret = .{ .start = start, .end = end } } };
}

pub fn commit(comptime text: []const u8) platform.Event {
    return .{ .input = .{ .text_written = platform.KeyText.of(text).? } };
}

/// What an input method writes at once, as it goes through the queue.
fn hear_commit(case: *Case, text: []const u8) !void {
    var events: [16]platform.Event = undefined;
    var count: u32 = 0;
    var pieces: platform.KeyText.Pieces = .{ .rest = text };
    while (pieces.next()) |piece| : (count += 1) {
        events[count] = .{ .input = .{ .text_written = piece } };
    }
    try case.hear(events[0..count]);
}

test "field: what an input method writes at once goes in whole, or not at all" {
    var case: Case = try .init(16);
    defer case.deinit();
    try case.type_text("abcdef");
    try case.run(&.{key("primary+a")});
    try hear_commit(&case, "漢字漢字漢字漢字");
    try expect_text("abcdef", case.text());
    try expect_text("abcdef", case.selected());
    var other: Case = try .init(128);
    defer other.deinit();
    // The caret stays before what was there, and no piece of a flag or of a family joins it.
    for ([_][2][]const u8{ .{ "🇪🇸", "🇩🇴" }, .{ "😀", "👨‍👩‍👧" } }) |pair| {
        try other.run(&.{key("primary+a")});
        try hear_commit(&other, pair[0]);
        try other.run(&.{key("home")});
        try hear_commit(&other, pair[1]);
        var both: [64]u8 = undefined;
        try expect_text(try std.fmt.bufPrint(&both, "{s}{s}", .{ pair[1], pair[0] }), other.text());
    }
    const before = other.ui.store.read(other.page).?.state.changed;
    try hear_commit(&other, "日本語を書いています");
    try expect_equal(before + 1, other.ui.store.read(other.page).?.state.changed);
}

/// The boxes of a frame, without the letters.
fn expect_boxes(case: *const Case, expected: []const [4]f32) !void {
    var count: u32 = 0;
    for (case.app.shown()) |primitive| {
        if (primitive.kind != .rectangle) continue;
        if (count == expected.len) return error.TooManyBoxes;
        try expect_equal(expected[count], primitive.bounds);
        count += 1;
    }
    try expect_equal(expected.len, count);
}

test "field: what is being composed is shown underlined, and only counts once it is written" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("ab");
    try case.run(&.{key("left")});
    const before = case.ui.store.read(case.page).?.state.changed;
    // The second letter is being chosen.
    try case.hear(&.{ compose("xyz", 0, 0), compose("xyz", 1, 2) });
    try expect_text("ab", case.text());
    try expect_equal(before, case.ui.store.read(case.page).?.state.changed);
    try expect_boxes(&case, &.{ .{ 10, 0, 5, 10 }, .{ 5, 9, 15, 1 }, .{ 15, 0, 2, 10 } });
    const place: platform.Writing.Place = .{ .x = 15, .y = 0, .width = 2, .height = 10 };
    try expect_equal(place, case.app.writing.?.place);
    try case.hear(&.{ commit("漢字"), .{ .composed = .{} } });
    try expect_text("a漢字b", case.text());
    try expect_equal(before + 1, case.ui.store.read(case.page).?.state.changed);
    // One of these letters is as wide as its bytes.
    try expect_boxes(&case, &.{.{ 35, 0, 2, 10 }});
}

test "field: what was being composed goes away with the focus, with a press and with a loss" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("ab");
    for ([_]platform.Input{
        .focus_lost,
        .{ .reset = .{ .lost_count = 1, .focused = true } },
        .{ .button_pressed = .left },
        key("tab"),
    }) |input| {
        const session = case.app.writing.?.session;
        const over: platform.Event = .{ .input = enter(10) };
        try case.hear(&.{ over, compose("xyz", 3, 3) });
        try expect_equal(3, case.ui.frame_of(.main).composition.size);
        try case.hear(&.{ over, compose("xyz", 3, 3), .{ .input = input } });
        if (input == .key_pressed) continue;
        try expect_equal(0, case.ui.frame_of(.main).composition.size);
        // So that the input method forgets it too.
        try std.testing.expect(session != case.app.writing.?.session);
    }
    try expect_text("ab", case.text());
}

test "field: nothing is composed where nobody writes, nor when it does not fit" {
    var case: Case = try .init(8);
    defer case.deinit();
    try case.type_text("abcdef");
    try case.hear(&.{compose("xyz", 3, 3)});
    try expect_boxes(&case, &.{.{ 30, 0, 2, 10 }});
    case.ui.frame_of(.main).focus.current = null;
    case.ui.frame_of(.main).composition = .{};
    try case.hear(&.{ compose("xyz", 3, 3), commit("x") });
    try expect_equal(0, case.ui.frame_of(.main).composition.size);
    try expect_equal(null, case.app.writing);
    try expect_text("abcdef", case.text());
}

test "field: an input method knows when the text is private" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("a");
    try expect_equal(false, case.app.writing.?.is_private);
    case.set_private(true);
    try case.type_text("b");
    try expect_equal(true, case.app.writing.?.is_private);
}

const press: platform.Input = .{ .button_pressed = .left };
const release: platform.Input = .{ .button_released = .left };

fn enter(x: f32) platform.Input {
    return .{ .pointer_entered = .{ .x = x, .y = 5 } };
}

fn move_to(x: f32) platform.Input {
    return .{ .pointer_moved = .{ .x = x, .y = 5 } };
}

test "field: a double press on any part of a letter selects its word" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("one two three");
    for (0..65) |x| {
        const at: f32 = @floatFromInt(x);
        try case.run(&.{ enter(at + 0.5), press, release, press, release });
        const expected = switch (x / 5) {
            0...2 => "one",
            3, 7 => " ",
            4...6 => "two",
            else => "three",
        };
        try expect_text(expected, case.selected());
    }
    // After everything is its last word.
    try case.run(&.{ enter(90), press, release, press, release });
    try expect_text("three", case.selected());
}

test "field: a drag after a double press goes by words, and after a triple one changes nothing" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("one two three");
    try case.run(&.{ enter(27), press, release, press, move_to(28), move_to(21) });
    try expect_text("two", case.selected());
    for ([_]struct { f32, []const u8 }{
        .{ 47, "two three" }, .{ 28, "two" }, .{ 2, "one two" }, .{ 27, "two" },
    }) |step| {
        const x, const expected = step;
        try case.run(&.{ release, enter(27), press, release, press, move_to(40), move_to(x) });
        try expect_text(expected, case.selected());
    }
    try case.run(&.{release});
    try case.run(&.{ enter(27), press, release, press, release, press, move_to(47), move_to(2) });
    try expect_text("one two three", case.selected());
}

test "field: a press while something is composed is where the person sees it" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("abcdef");
    // After the composed text, inside of it and before it.
    for ([_]struct { f32, u32 }{ .{ 31, 2 }, .{ 13, 1 }, .{ 1, 0 }, .{ 90, 6 } }) |step| {
        const x, const expected = step;
        try case.run(&.{ key("home"), key("right") });
        try case.hear(&.{
            compose("wxyz", 4, 4),
            .{ .input = enter(x) },
            .{ .input = press },
            .{ .input = release },
        });
        try expect_equal(0, case.ui.frame_of(.main).composition.size);
        try expect_equal(expected, case.ui.store.read(case.field).?.data.editor.cursor);
    }
    // What was selected is back.
    try case.run(&.{ key("home"), key("shift+right"), key("shift+right") });
    try case.hear(&.{
        compose("wxyz", 4, 4), .{ .input = enter(26) }, .{ .input = press }, .{ .input = release },
    });
    try expect_equal(3, case.ui.store.read(case.field).?.data.editor.cursor);
}

test "field: each thing that an input method writes is undone alone" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("ab");
    // Also in the middle of a word.
    try case.hear(&.{ commit("c"), commit("d"), commit("漢"), commit("e") });
    try case.type_text("fg");
    for ([_][]const u8{ "abcd漢e", "abcd漢", "abcd", "abc", "ab", "" }) |expected| {
        try case.run(&.{key("primary+z")});
        try expect_text(expected, case.text());
    }
}

test "field: what has nothing that is written changes nothing and tells nobody" {
    var case: Case = try .init(16);
    defer case.deinit();
    try case.type_text("one two");
    try case.run(&.{select_word_left});
    const before = case.ui.store.read(case.page).?.state.changed;
    try case.app.clipboard().write(.clipboard, "\x1b");
    try case.run(&.{key("primary+v")});
    try expect_text("one two", case.text());
    try expect_text("two", case.selected());
    try expect_equal(before, case.ui.store.read(case.page).?.state.changed);
    // What is written of it takes the place of what was selected.
    try case.app.clipboard().write(.clipboard, "a\x1bb");
    try case.run(&.{key("primary+v")});
    try expect_text("one ab", case.text());
    try expect_equal(before + 1, case.ui.store.read(case.page).?.state.changed);
}

/// Where the caret is painted.
fn caret_of(case: *Case) !f32 {
    for (case.ui.frame_of(.main).scene.items()) |primitive| {
        if (primitive.kind == .rectangle and primitive.bounds[2] == 2) return primitive.bounds[0];
    }
    return error.NoCaret;
}

test "field: a letter in the middle of a long text moves the caret, and not the text" {
    var case: Case = try .init(64);
    defer case.deinit();
    try case.type_text("abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz");
    const end = try caret_of(&case);
    try case.run(&(@as([4]platform.Input, @splat(key("left")))));
    const before = try caret_of(&case);
    try std.testing.expect(before < end - 10);
    try case.type_text("x");
    const after = try caret_of(&case);
    try std.testing.expect(after > before and after < end - 5);
}
