//! A text area in a window, used with keys as a person would. Each letter is 5 wide and 10 tall,
//! and the area is 50 wide and 30 tall: three rows of ten letters.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const layout = @import("layout");
const platform = @import("platform");
const scene = @import("scene");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const TextArea = elements.TextArea;
const Ui = @import("ui.zig").Ui;
const field_test = @import("field_test.zig");
const key = field_test.key;
const is_mac = @import("builtin").os.tag.isDarwin();
/// Each system goes to the edges of all of a text with other keys.
const text_start = if (is_mac) key("super+up") else key("ctrl+home");
const select_word_left = if (is_mac) key("alt+shift+left") else key("ctrl+shift+left");
const text_end = if (is_mac) key("super+down") else key("ctrl+end");
/// And does again what was undone.
const redo = if (is_mac) "super+shift+z" else "ctrl+y";
const select_text_end = if (is_mac) key("super+shift+down") else key("ctrl+shift+end");
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        area: core.Entity(TextArea),
        submitted: u32 = 0,
    },

    pub fn submitted(page: *Page, _: *Context) void {
        page.state.submitted += 1;
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        // As tall as the window, for an area that grows with it.
        const style: layout.Style = .{ .grow = 1, .min_height = .{ .points = 0 } };
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = page.state.area.view(), .style = style });
        builder.close();
    }
};

fn repeated(comptime count: u32) []const u8 {
    return &@as([count]u8, @splat('y'));
}

/// The letters that are capitals are red.
fn shouted(bytes: []const u8, room: []core.Text.Part) []const core.Text.Part {
    var count: u32 = 0;
    for (bytes, 0..) |byte, index| {
        if (!std.ascii.isUpper(byte) or count == room.len) continue;
        const start: u32 = @intCast(index);
        room[count] = .{ .start = start, .end = start + 1, .color = red };
        count += 1;
    }
    return room[0..count];
}

const red: scene.Color = .{ .red = 255, .green = 0, .blue = 0 };

pub const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    area: core.Entity(TextArea),
    letters: *core.PlainText,

    pub fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{ .of(Page, 1), .of(TextArea, 1) },
            .limits = .{ .nodes = 8, .text_size = 1024, .glyphs = 1024, .keys = 4, .scrolls = 2 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        ui.frame_of(.main).text_maker = letters.maker();
        var made: TextArea = try .init(allocator, .{
            .bytes_max = 256,
            .text = .{ .size = 10, .line_height = 1 },
            .box = .{ .style = .{ .width = .{ .points = 50 }, .height = .{ .points = 30 } } },
            .parts_of = &shouted,
            .parts_max = 2,
        });
        const area = ui.store.create(TextArea, made) catch |failure| {
            made.deinit();
            return failure;
        };
        const page = try ui.store.create(Page, .{ .state = .{ .area = area } });
        {
            var lease = ui.store.lease(area).?;
            defer lease.release();
            lease.value.state.on_submit = page.on(.submitted);
        }
        ui.show(page);
        ui.store.ask_focus(area, TextArea.key);
        const app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 60 } });
        return .{ .ui = ui, .app = app, .page = page, .area = area, .letters = letters };
    }

    pub fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    pub fn run(case: *Case, events: []const platform.Input) !void {
        var script: [256]platform.Moment = undefined;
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
        for (written, 0..) |letter, index| {
            events[index] = if (letter == '\n') key("enter") else .{ .key_pressed = .{
                .key = @fromBackingInt(30),
                .text = platform.KeyText.of(&.{letter}).?,
            } };
        }
        try case.run(events[0..written.len]);
    }

    fn surround(case: *Case, mark: []const u8) !void {
        var lease = case.ui.store.lease(case.area).?;
        defer lease.release();
        try lease.value.surround(&lease.context, mark);
    }

    fn press(case: *Case, offset: u32) void {
        case.press_with(offset, false);
    }

    fn press_with(case: *Case, offset: u32, has_shift: bool) void {
        var lease = case.ui.store.lease(case.area).?;
        defer lease.release();
        const area = lease.value;
        area.point(&lease.context, .{ .offset = offset, .what = .press, .extends = has_shift });
    }

    /// All in one function of the app, which may write in between.
    fn act_and_insert(
        case: *Case,
        actions: []const elements.TextAction,
        written: []const u8,
    ) !void {
        var lease = case.ui.store.lease(case.area).?;
        defer lease.release();
        for (actions) |action| lease.value.act(&lease.context, action);
        try lease.value.insert(&lease.context, written);
    }

    pub fn editor(case: *const Case) *const elements.Editor {
        return &case.ui.store.read(case.area).?.data.editor;
    }

    /// Where it is in the window, only if it is inside of the area.
    fn caret(case: *Case) ![2]f32 {
        for (case.ui.frame_of(.main).scene.items()) |primitive| {
            if (primitive.kind != .rectangle or primitive.bounds[2] != 2) continue;
            const x = primitive.bounds[0];
            const y = primitive.bounds[1];
            if (x < 0 or x > 50 or y < 0 or y > 20) return error.CaretOutside;
            return .{ x, y };
        }
        return error.NoCaret;
    }

    pub fn scrolled(case: *Case) f64 {
        const id: core.ElementId = .{ .view = case.area.handle, .key = TextArea.box_key };
        return case.ui.frame_of(.main).tree.scrolls.find(id).?.down.offset;
    }
};

test "area: enter starts a line, primary+enter submits, and home and end stay in their line" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("ab\ncd");
    try expect_text("ab\ncd", case.ui.store.read(case.area).?.text());
    try expect_equal(0, case.ui.store.read(case.page).?.state.submitted);
    try case.run(&.{ key("home"), key("shift+end") });
    try expect_text("cd", case.editor().selected());
    try case.run(&.{ text_start, select_text_end });
    try expect_text("ab\ncd", case.editor().selected());
    try case.run(&.{key("primary+enter")});
    try expect_equal(1, case.ui.store.read(case.page).?.state.submitted);
}

test "area: up and down keep the column, also many before a frame" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("ab\nabcd\nx");
    try case.run(&.{key("up")});
    try expect_equal(4, case.editor().cursor);
    // Two in one turn, before the text is described again.
    try case.run(&.{ key("end"), key("up"), key("down") });
    try expect_equal(7, case.editor().cursor);
    try case.run(&.{ key("up"), key("shift+down") });
    try expect_text("\nabcd", case.editor().selected());
    // Below the last row is the end, and above the first one the start.
    try case.run(&.{ key("up"), key("up"), key("up") });
    try expect_equal(0, case.editor().cursor);
}

test "area: page up and page down go by what is seen, and with shift they select" {
    var case: Case = try .init();
    defer case.deinit();
    // Two bytes in each line, and three lines are seen.
    try case.type_text("a\nb\nc\nd\ne\nf\ng\nh\ni\nj");
    try case.run(&.{ text_start, key("page_down") });
    try expect_equal(2 * 2, case.editor().cursor);
    // Two in one turn, before the text is described again.
    try case.run(&.{ key("page_down"), key("page_down") });
    try expect_equal(6 * 2, case.editor().cursor);
    try expect_equal(4 * 10, case.scrolled());
    _ = try case.caret();
    try case.run(&.{key("page_up")});
    try expect_equal(4 * 2, case.editor().cursor);
    try case.run(&.{key("shift+page_down")});
    try expect_text("e\nf\n", case.editor().selected());
    try case.run(&.{ key("shift+page_up"), key("shift+page_up") });
    try expect_text("c\nd\n", case.editor().selected());
    // Past the ends they stop there.
    try case.run(&.{ key("page_up"), key("page_up"), key("page_up") });
    try expect_equal(0, case.editor().cursor);
    try case.run(&@as([6]platform.Input, @splat(key("page_down"))));
    try expect_equal(19, case.editor().cursor);
}

test "area: rows that wrap scroll to show the caret, and the wheel may take it away" {
    var case: Case = try .init();
    defer case.deinit();
    // Ten letters fit in a row, so this is five rows, two more than are seen.
    try case.type_text("aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj");
    try expect_equal(20, case.scrolled());
    try case.run(&.{text_start});
    try expect_equal(0, case.scrolled());
    try case.run(&.{ key("down"), key("down"), key("down") });
    try expect_equal(10, case.scrolled());
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 10, .y = 10 } },
        .{ .scrolled = .{ .x = 0, .y = -40 } },
    });
    try expect_equal(0, case.scrolled());
}

test "area: a word longer than a row is broken, and the caret is always seen" {
    var case: Case = try .init();
    defer case.deinit();
    // Ten letters fit, so these are three rows, and the last one has six.
    try case.type_text("abcdefghijklmnopqrstuvwxyz");
    try expect_equal([2]f32{ 30, 20 }, try case.caret());
    try case.run(&.{key("up")});
    try expect_equal(16, case.editor().cursor);
    try expect_equal([2]f32{ 30, 10 }, try case.caret());
    try case.run(&.{key("down")});
    try expect_equal(26, case.editor().cursor);
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 21, .y = 15 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    });
    try expect_equal(14, case.editor().cursor);
    try expect_equal([2]f32{ 20, 10 }, try case.caret());
}

test "area: it rests after the caret made it scroll" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("a\n\n\n\n");
    try expect_equal(20, case.scrolled());
    const count = case.app.frame_count;
    // The first frame of each run is the one of its window. The focus comes in another.
    try case.run(&@as([40]platform.Input, @splat(.{ .key_released = @fromBackingInt(99) })));
    try expect(case.app.frame_count <= count + 3);
}

test "area: empty lines at the end are rows too, and the caret is seen on the last one" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("a\n\n\n\n");
    // Five rows, the last one with nothing yet.
    try expect_equal(20, case.scrolled());
}

test "area: what looks different follows what is written, as far as there is room for it" {
    var case: Case = try .init();
    defer case.deinit();
    const red_letters = struct {
        fn count(from: *const Case) u32 {
            var found: u32 = 0;
            for (from.app.content.items()) |primitive| {
                found += @intFromBool(std.meta.eql(primitive.color, red));
            }
            return found;
        }
    }.count;
    try case.type_text("aBc");
    try expect_equal(1, red_letters(&case));
    try case.type_text("DE");
    // There is room for two.
    try expect_equal(2, red_letters(&case));
    try case.run(&.{ key("backspace"), key("backspace"), key("backspace"), key("backspace") });
    try expect_equal(0, red_letters(&case));
}

test "area: a mark goes around what is selected, and away when it is there" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("one two");
    try case.run(&.{select_word_left});
    const Step = struct { mark: []const u8, text: []const u8 };
    for ([_]Step{
        .{ .mark = "**", .text = "one **two**" },
        .{ .mark = "_", .text = "one **_two_**" },
        .{ .mark = "_", .text = "one **two**" },
        .{ .mark = "**", .text = "one two" },
    }) |step| {
        try case.surround(step.mark);
        try expect_text(step.text, case.editor().bytes());
        try expect_text("two", case.editor().selected());
    }
    // Each one is undone at once.
    try case.run(&.{ key("primary+z"), key("primary+z") });
    try expect_text("one **_two_**", case.editor().bytes());
    // Without anything selected, the cursor stays between both.
    try case.run(&.{text_end});
    try case.surround("`");
    try case.type_text("x");
    try expect_text("one **_two_**`x`", case.editor().bytes());
    // And what does not fit changes nothing.
    try case.type_text(comptime repeated(63));
    try case.type_text(comptime repeated(63));
    try case.type_text(comptime repeated(63));
    try case.type_text(comptime repeated(50));
    try expect_equal(255, case.editor().size);
    // Nor what is longer than any text of the area.
    for ([_][]const u8{ "`", comptime repeated(1_000) }) |mark| {
        try std.testing.expectError(error.TooLong, case.surround(mark));
    }
    try expect_equal(255, case.editor().size);
}

test "area: a mark leaves the cursor at the end of the selection where it was" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("abc");
    try case.run(&.{ key("shift+left"), key("shift+left") });
    // Once around it, and once away.
    for ([_][]const u8{ "a**bc**", "abc" }) |written| {
        try case.surround("**");
        try expect_text(written, case.editor().bytes());
        try expect_text("bc", case.editor().selected());
        try expect(case.editor().cursor < case.editor().anchor);
    }
    try case.run(&.{ key("primary+z"), key("primary+z"), key(redo) });
    try expect_text("a**bc**", case.editor().bytes());
    try case.run(&.{key("shift+right")});
    try expect_text("c", case.editor().selected());
}

test "area: going on from an earlier moment forgets what was undone after it" {
    var case: Case = try .init();
    defer case.deinit();
    const store = &case.ui.store;
    var history: core.History = try .init(std.testing.allocator, .{}, store);
    defer history.deinit(std.testing.allocator, store);
    store.history = &history;
    defer store.history = null;
    try case.type_text("abc");
    history.remember(store, 1);
    try case.run(&.{key("left")});
    try case.type_text("x");
    history.remember(store, 2);
    try case.run(&.{key("primary+z")});
    history.remember(store, 3);
    // Only looking at the others loses nothing, whatever text they have.
    for ([_]u32{ 0, 1, 2 }) |index| try expect(history.show(store, index));
    history.go_on(store);
    try case.run(&.{key(redo)});
    try expect_text("abxc", case.editor().bytes());
    try case.run(&.{key("primary+z")});
    try expect_text("abc", case.editor().bytes());
    history.remember(store, 4);
    // The first one has the same text, and nothing was undone then.
    try expect(history.show(store, 0));
    history.go_on(store);
    try expect_equal(3, case.editor().cursor);
    try case.run(&.{key(redo)});
    try expect_text("abc", case.editor().bytes());
    try case.type_text("d");
    try case.run(&.{key("primary+z")});
    try expect_text("abc", case.editor().bytes());
    try case.run(&.{key("primary+z")});
    try expect_text("abc", case.editor().bytes());
}

test "area: what another area kept is taken without what this one could undo" {
    var case: Case = try .init();
    defer case.deinit();
    var other: Case = try .init();
    defer other.deinit();
    // The same number of changes in both.
    try case.type_text("abc");
    try other.type_text("xy");
    try other.run(&.{key("backspace")});
    var room: [512]u8 = undefined;
    const size = other.ui.store.read(other.area).?.snapshot(&room).?;
    {
        var lease = case.ui.store.lease(case.area).?;
        defer lease.release();
        lease.value.restore(room[0..size]);
        lease.context.notify();
    }
    try expect_text("x", case.editor().bytes());
    try case.run(&.{key("primary+z")});
    try expect_text("x", case.editor().bytes());
}

fn press_twice(x: f32, y: f32) [5]platform.Input {
    const press: platform.Input = .{ .button_pressed = .left };
    const release: platform.Input = .{ .button_released = .left };
    return .{ .{ .pointer_entered = .{ .x = x, .y = y } }, press, release, press, release };
}

test "area: a double press to the right of a line selects its last word, and never the break" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("ab cd\n\nef");
    try case.run(&press_twice(45, 5));
    try expect_text("cd", case.editor().selected());
    // Nothing is there.
    try case.run(&press_twice(45, 15));
    try expect_text("", case.editor().selected());
    try expect_equal(6, case.editor().cursor);
    try case.run(&press_twice(45, 25));
    try expect_text("ef", case.editor().selected());
}

test "area: a press ends what is composed, also when the rows were others" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("aaaa bbbb");
    try case.run(&.{text_start});
    const before = case.app.queue.time_last_ns + std.time.ns_per_s;
    var script: [16]platform.Moment = undefined;
    for (&script, 1..) |*moment, number| {
        moment.* = .{ .time_ns = before + number * std.time.ns_per_ms };
    }
    script[2].event = .{ .input = .focus_gained };
    // The second word goes to the second row, because of what is composed.
    script[4].event = field_test.compose("wxyz", 4, 4);
    script[8].event = .{ .input = .{ .pointer_entered = .{ .x = 11, .y = 15 } } };
    script[9].event = .{ .input = .{ .button_pressed = .left } };
    script[10].event = .{ .input = .{ .button_released = .left } };
    try case.app.run(case.ui.view(), &script);
    try expect_equal(7, case.editor().cursor);
}

test "area: undoing goes line by line" {
    var case: Case = try .init();
    defer case.deinit();
    // Without letters, because a word is a step too.
    try case.type_text("--\n--\n--");
    for ([_][]const u8{ "--\n--\n", "--\n", "" }) |expected| {
        try case.run(&.{key("primary+z")});
        try expect_text(expected, case.editor().bytes());
    }
}

test "area: a press in the space around the text puts the caret, and a selection starts there" {
    var case: Case = try .init();
    defer case.deinit();
    {
        var lease = case.ui.store.lease(case.area).?;
        defer lease.release();
        lease.value.data.options.box.style = .{
            .width = .{ .points = 66 },
            .height = .{ .points = 46 },
            .padding = .all(8),
        };
    }
    try case.type_text("abcd\nef");
    const press: platform.Input = .{ .button_pressed = .left };
    const release: platform.Input = .{ .button_released = .left };
    // To the left of each row, above the first one, to the right of it and below the last one.
    for ([_]struct { f32, f32, u32 }{
        .{ 4, 12, 0 }, .{ 4, 22, 5 }, .{ 19, 3, 2 }, .{ 62, 12, 4 }, .{ 62, 43, 7 },
    }) |place| {
        const x, const y, const offset = place;
        case.ui.frame_of(.main).focus.current = null;
        try case.run(&.{ .{ .pointer_entered = .{ .x = x, .y = y } }, press, release });
        const id: core.ElementId = .{ .view = case.area.handle, .key = TextArea.key };
        try expect_equal(id, case.ui.frame_of(.main).focus.current);
        try expect_equal(offset, case.editor().cursor);
    }
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 3, .y = 12 } },
        press,
        .{ .pointer_moved = .{ .x = 18, .y = 12 } },
        release,
    });
    try expect_text("ab", case.editor().selected());
    // The text is where it was, inside of that space.
    try expect_equal([2]f32{ 18, 8 }, try case.caret());
    // It scrolls as far as it did, with the same space around the caret.
    try case.type_text("\n1\n2\n3\n4\n5\n6");
    try expect_equal(40, case.scrolled());
    try case.run(&.{text_start});
    try expect_equal(0, case.scrolled());
}

test "area: a triple press selects the line under the mouse, and nothing scrolls" {
    var case: Case = try .init();
    defer case.deinit();
    // The second line has two rows, and there is an empty one at the end.
    try case.type_text("ab\ncccc dddd eeee\nf\ng\nh\ni\nj\nk\nl\n");
    try case.run(&.{text_start});
    const press: platform.Input = .{ .button_pressed = .left };
    const release: platform.Input = .{ .button_released = .left };
    for ([_]struct { f32, f32, []const u8 }{
        .{ 6, 5, "ab" },
        .{ 45, 5, "ab" },
        .{ 6, 15, "cccc dddd eeee" },
        .{ 6, 25, "cccc dddd eeee" },
    }) |step| {
        const x, const y, const line = step;
        try case.run(&.{
            .{ .pointer_entered = .{ .x = x, .y = y } },
            press,
            release,
            press,
            release,
            press,
            // What is selected stays while the mouse moves in it.
            .{ .pointer_moved = .{ .x = x + 1, .y = y } },
            release,
        });
        try expect_text(line, case.editor().selected());
        try expect_equal(0, case.scrolled());
    }
    try case.run(&.{text_end});
    const last = case.scrolled();
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 6, .y = 25 } }, press, release, press, release, press,
        release,
    });
    try expect_text("", case.editor().selected());
    try expect_equal(case.editor().size, case.editor().cursor);
    try expect_equal(last, case.scrolled());
}

test "area: a move to a side starts another column, also when the caret is back where it was" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("abcd\nab\nabcd");
    // Past a short line it is the column of before.
    try case.run(&.{ key("up"), key("up") });
    try expect_equal(4, case.editor().cursor);
    try case.run(&.{ key("down"), key("left"), key("right"), key("up") });
    try expect_equal(2, case.editor().cursor);
    // A press on the same place too.
    try case.run(&.{ key("end"), key("down") });
    try expect_equal(7, case.editor().cursor);
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 45, .y = 15 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
        key("up"),
    });
    try expect_equal(2, case.editor().cursor);
    // And so does going to an end of all of the text.
    try case.run(&.{ text_end, key("shift+up"), key("shift+left"), key("backspace") });
    try expect_text("abcd\na", case.editor().bytes());
    try case.run(&.{ key("up"), key("end"), key("down"), text_start, text_end });
    try case.run(&.{key("up")});
    try expect_equal(1, case.editor().cursor);
}

test "area: a mark is written as the text is, and taking it away is undone with what was selected" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("one two");
    try case.run(&.{select_word_left});
    for ([_][]const u8{ "one \ntwo\n", "one two" }) |written| {
        try case.surround("\r\n");
        try expect_text(written, case.editor().bytes());
        try expect_text("two", case.editor().selected());
    }
    // Nothing of this one is written.
    try case.surround("\x1b");
    try expect_text("two", case.editor().selected());
    try case.surround("**");
    try case.surround("**");
    try case.run(&.{key("primary+z")});
    try expect_text("one **two**", case.editor().bytes());
    try expect_text("two", case.editor().selected());
    // From its end to its start, and with nothing between both.
    try case.run(&.{ key("right"), key("shift+left"), key("shift+left"), key("shift+left") });
    const cursor = case.editor().cursor;
    try case.surround("**");
    try case.run(&.{key("primary+z")});
    try expect_equal(cursor, case.editor().cursor);
    try expect_text("two", case.editor().selected());
    try case.run(&.{ key("primary+a"), key("backspace") });
    try case.surround("**");
    try case.surround("**");
    try expect_text("", case.editor().bytes());
    try case.run(&.{key("primary+z")});
    try expect_text("****", case.editor().bytes());
    try expect_equal(2, case.editor().cursor);
}

test "area: a double press on the last line, which is empty, selects nothing" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&press_twice(45, 5));
    try expect_equal(0, case.editor().cursor);
    try case.type_text("ab\n");
    try case.run(&press_twice(45, 15));
    try expect_text("", case.editor().selected());
    try expect_equal(3, case.editor().cursor);
}

test "area: doing a mark again leaves the cursor and what was selected as the mark did" {
    var case: Case = try .init();
    defer case.deinit();
    const again = [_]platform.Input{ key("primary+z"), key("primary+shift+z") };
    try case.surround("`");
    try case.run(&again);
    try expect_text("``", case.editor().bytes());
    try case.type_text("x");
    try expect_text("`x`", case.editor().bytes());
    // Around a word, and away from it.
    try case.run(&.{key("shift+left")});
    for ([_][]const u8{ "`**x**`", "`x`" }) |expected| {
        try case.surround("**");
        for (0..2) |_| {
            try expect_text(expected, case.editor().bytes());
            try expect_text("x", case.editor().selected());
            try case.run(&again);
        }
    }
}

test "area: another text starts another column, also when it is the same one" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("abcd\nab");
    const to_end = [_]platform.Input{ text_start, key("end"), key("down") };
    for ([_]struct { given: []const u8, up: u32 }{
        .{ .given = "abcd\nab", .up = 2 },
        // What does not fit changes nothing.
        .{ .given = comptime repeated(300), .up = 4 },
    }) |each| {
        try case.run(&to_end);
        try expect_equal(7, case.editor().cursor);
        {
            var lease = case.ui.store.lease(case.area).?;
            defer lease.release();
            const is_long = each.given.len > 255;
            const result = lease.value.set_text(&lease.context, each.given);
            if (is_long) try std.testing.expectError(error.TooLong, result) else try result;
        }
        try case.run(&.{key("up")});
        try expect_equal(each.up, case.editor().cursor);
    }
}

test "area: the caret is seen after spaces at the end of a full row" {
    var case: Case = try .init();
    defer case.deinit();
    // Ten letters fit in a row, and the spaces at its end go with it.
    try case.type_text("aaaa bbbb");
    try expect_equal([2]f32{ 45, 0 }, try case.caret());
    try case.type_text(" ");
    for (0..4) |_| {
        try expect_equal([2]f32{ 48, 0 }, try case.caret());
        const place = case.ui.frame_of(.main).writing_place().?;
        try expect_equal(48, place.x);
        try case.type_text(" ");
    }
    // The next letter goes to the next row, and the caret after it.
    try case.type_text("c");
    try expect_equal([2]f32{ 5, 10 }, try case.caret());
}

test "area: home and end go to the ends of the row that is seen" {
    var case: Case = try .init();
    defer case.deinit();
    const Step = struct { from: u32, home: u32, end: u32 };
    // Rows of ten letters: "aaaa bbbb ", "cccc dddd", a broken word and what is after a break.
    const written = "aaaa bbbb cccc dddd\neeeeeeeeeeee\n";
    try case.type_text(written);
    for ([_]Step{
        .{ .from = 0, .home = 0, .end = 9 },
        .{ .from = 9, .home = 0, .end = 9 },
        // Where the first row ends the second one starts, and the caret is in that one.
        .{ .from = 10, .home = 10, .end = 19 },
        .{ .from = 19, .home = 10, .end = 19 },
        // A row that is full of one word ends before its last letter.
        .{ .from = 20, .home = 20, .end = 29 },
        .{ .from = 30, .home = 30, .end = 32 },
        .{ .from = 33, .home = 33, .end = 33 },
    }) |step| {
        errdefer std.debug.print("from {d}\n", .{step.from});
        const keys = [_][2]platform.Input{
            .{ key("home"), key("shift+home") }, .{ key("end"), key("shift+end") },
        };
        for (keys, [_]u32{ step.home, step.end }) |each, wanted| {
            case.press(step.from);
            // Twice is the same as once.
            for (0..2) |_| {
                try case.run(&.{each[0]});
                try expect_equal(wanted, case.editor().cursor);
                try expect_equal(wanted, case.editor().anchor);
            }
            case.press(step.from);
            try case.run(&.{each[1]});
            try expect_equal(wanted, case.editor().cursor);
            try expect_equal(step.from, case.editor().anchor);
        }
    }
}

test "area: up goes on in the column where home and end left the caret" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("aaaa bbbb cccc dddd");
    try case.run(&.{ key("left"), key("up"), key("down"), key("home"), key("up"), key("end") });
    try expect_equal(9, case.editor().cursor);
    try case.run(&.{ key("down"), key("home"), key("up") });
    try expect_equal(0, case.editor().cursor);
    // Before what was written is laid out.
    const letters = platform.KeyText.of("eee").?;
    const written: platform.Input = .{ .key_pressed = .{ .key = .any, .text = letters } };
    try case.run(&.{ text_end, written, key("home") });
    try expect_equal(15, case.editor().cursor);
}

test "area: what follows an end of the line in one function counts from there" {
    const Step = struct {
        written: []const u8 = "abc",
        actions: []const elements.TextAction,
        inserted: []const u8 = "",
        after: []const u8 = "abc",
        cursor: u32,
        selected: []const u8 = "",
    };
    for ([_]Step{
        .{ .actions = &.{.start}, .inserted = "# ", .after = "# abc", .cursor = 2 },
        .{ .actions = &.{.delete_start}, .inserted = "x", .after = "x", .cursor = 1 },
        .{ .actions = &.{ .start, .right }, .cursor = 1 },
        .{ .actions = &.{ .start, .end }, .inserted = "x", .after = "abcx", .cursor = 4 },
        .{
            .written = "ab\ncd",
            .actions = &.{ .start, .select_end },
            .after = "ab\ncd",
            .cursor = 5,
            .selected = "cd",
        },
        .{
            .written = "ab\ncd",
            .actions = &.{.select_start},
            .after = "ab\ncd",
            .cursor = 3,
            .selected = "cd",
        },
        // The line, and not the row of ten letters that the caret is in.
        .{
            .written = "aaaa bbbb cccc",
            .actions = &.{.start},
            .after = "aaaa bbbb cccc",
            .cursor = 0,
        },
    }) |step| {
        errdefer std.debug.print("{any} in \"{s}\"\n", .{ step.actions, step.written });
        var case: Case = try .init();
        defer case.deinit();
        {
            var lease = case.ui.store.lease(case.area).?;
            defer lease.release();
            try lease.value.set_text(&lease.context, step.written);
            lease.value.act_area(&lease.context, .text_end);
        }
        try case.run(&.{});
        try case.act_and_insert(step.actions, step.inserted);
        try case.run(&.{});
        try expect_text(step.after, case.editor().bytes());
        try expect_equal(step.cursor, case.editor().cursor);
        try expect_text(step.selected, case.editor().selected());
    }
}

test "area: an end of the line in an area that nobody has shown yet" {
    var case: Case = try .init();
    defer case.deinit();
    var lease = case.ui.store.lease(case.area).?;
    defer lease.release();
    try lease.value.set_text(&lease.context, "abc");
    lease.value.act_area(&lease.context, .text_start);
    lease.value.act(&lease.context, .end);
    try expect_equal(3, case.editor().cursor);
}

test "area: an end of the row is done after the function, and a lost one takes nothing away" {
    var case: Case = try .init();
    defer case.deinit();
    // Rows of ten letters: "aaaa bbbb " and "cccc".
    const written = "aaaa bbbb cccc";
    try case.type_text(written);
    try case.act_and_insert(&.{.delete_row_start}, "");
    try case.run(&.{});
    try expect_text("aaaa bbbb ", case.editor().bytes());
    // Another wish takes its place, of it or of another text, or the text changes before the rows
    // are known.
    for ([_]elements.TextAction{ .row_end, .copy, .left }) |after| {
        {
            var lease = case.ui.store.lease(case.area).?;
            defer lease.release();
            try lease.value.set_text(&lease.context, written);
            lease.value.act(&lease.context, .delete_row_start);
            lease.value.act(&lease.context, after);
            if (after == .left) try lease.value.insert(&lease.context, "x");
            if (after == .copy) lease.context.move_rows(TextArea.box_key, .{
                .extends = false,
                .from = 0,
                .bytes = "",
            });
        }
        try case.run(&.{});
        const size = case.editor().size;
        try expect_equal(written.len + @intFromBool(after == .left), size);
        // With shift, a press only selects.
        case.press_with(4, true);
        try expect_equal(size, case.editor().size);
        try expect_equal(4, case.editor().cursor);
    }
}

test "area: the caret is still seen after the window gets shorter, if it was before" {
    for ([_]bool{ true, false }) |was_seen| {
        var case: Case = try .init();
        defer case.deinit();
        {
            var lease = case.ui.store.lease(case.area).?;
            defer lease.release();
            // All of the window, which is 60 tall.
            const style = &lease.value.data.options.box.style;
            style.height = .auto;
            style.grow = 1;
            style.basis = .{ .points = 0 };
            style.min_height = .{ .points = 0 };
            lease.context.notify();
        }
        try case.type_text("a\nb\nc\nd\ne\nf\ng\nh");
        try expect_equal(20, case.scrolled());
        if (!was_seen) {
            try case.run(&.{
                .{ .pointer_entered = .{ .x = 10, .y = 10 } },
                .{ .scrolled = .{ .x = 0, .y = -40 } },
            });
            try expect_equal(0, case.scrolled());
        }
        case.app.geometry.size.height = 40;
        try case.run(&.{});
        // Four rows are seen now. Who scrolled away from the caret stays there.
        const wanted: f64 = if (was_seen) 40 else 0;
        try expect_equal(wanted, case.scrolled());
    }
}
