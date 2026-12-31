//! Windows with things that scroll. Each row has the color of its number.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Axes = @import("scroll.zig").Axes;
const Builder = @import("element.zig").Builder;
const Element = @import("element.zig").Element;
const ElementId = @import("keys.zig").ElementId;
const Focus = @import("keys.zig").Focus;
const Frame = @import("frame.zig").Frame;
const Function = @import("handler.zig").Function;
const HandlerOf = @import("handler.zig").HandlerOf;
const PlainText = @import("plain_text.zig").PlainText;
const Reveals = @import("frame.zig").Reveals;
const reveals_max = @import("frame.zig").reveals_max;
const RowPlace = @import("measured.zig").RowPlace;
const Source = @import("element.zig").Source;
const Stays = @import("measured.zig").Stays;
const Typed = @import("keys.zig").Typed;
const group = @import("measured.zig").group;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const view: stdx.Handle = .{ .index = 0, .generation = 1 };
const list_key = 7;
/// It is never run.
const nobody: HandlerOf(Typed) = .{
    .function = @fromBackingInt(@as(@typeInfo(Function).@"enum".tag_type, 1)),
    .entity = view,
};

fn color_of(row: u32) scene.Color {
    return .{
        .red = @truncate(row),
        .green = @truncate(row >> 8),
        .blue = @truncate(row >> 16),
    };
}

/// A list with a header of 20 above it, in a window of 100 x 100.
const Window = struct {
    frame: Frame,
    count: u32,
    described_count: u32 = 0,
    with_stops: bool = false,
    /// A mistake: the list is as tall as its rows.
    is_endless: bool = false,
    height_most: ?layout.Length = null,
    row_height: f32 = 10,
    height: ?f32 = null,
    justify: layout.Justify = .start,
    /// What the view says of its first row that is seen.
    says_place: bool = false,
    said: ?RowPlace = null,

    fn init(count: u32) !Window {
        return init_with(count, 100);
    }

    fn init_with(count: u32, height: f32) !Window {
        var frame: Frame = try .init(std.testing.allocator, .{
            .nodes = 64,
            .views = 1,
            .entities = 1,
            .descriptions = 64,
            .text_size = 0,
            .texts = 1,
            .glyphs = 16,
            .keys = 64,
            .scrolls = 2,
            .blocks = 16,
            .primitives = 64,
            .hit_areas = 64,
        }, .{ .width = 100, .height = height });
        frame.set_root(view);
        return .{ .frame = frame, .count = count };
    }

    fn deinit(window: *Window) void {
        window.frame.deinit(std.testing.allocator);
    }

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const window: *Window = @ptrCast(@alignCast(context));
        window.described_count += 1;
        if (window.says_place) {
            window.said = window.frame.tell_place(.{ .view = view, .key = list_key });
        }
        try builder.open(.{});
        try builder.leaf(.{ .style = .{ .height = .{ .points = 20 }, .shrink = 0 } });
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = if (window.height) |height| .{
                .height = .{ .points = height },
                .shrink = 0,
            } else if (window.height_most) |most| .{
                .max_height = most,
                .shrink = 0,
            } else if (window.is_endless) .{} else .{
                .grow = 1,
                .basis = .{ .points = 0 },
                .min_height = .{ .points = 0 },
                .justify_content = window.justify,
            },
            .scroll = &.{ .thumb = .{ .red = 9, .green = 9, .blue = 9, .alpha = 99 } },
        }, .{ .count = window.count, .row_height = window.row_height });
        for (rows.first..rows.end) |index| {
            const row: u32 = @intCast(index);
            try builder.leaf(.{
                .key = row + 1,
                .style = .{ .height = .{ .points = window.row_height } },
                .fill = color_of(row),
                .keys = if (window.with_stops) &.{
                    .takes_focus = true,
                    // Every other row writes.
                    .on_text = if (row % 2 == 1) nobody else null,
                } else null,
            });
        }
        builder.close();
        builder.close();
    }

    fn show(window: *Window) !void {
        // A wish may need a second one.
        return window.show_within(3);
    }

    fn show_within(window: *Window, frames_max: u32) !void {
        const source: Source = .{ .context = window, .describe = &describe };
        for (0..frames_max) |_| switch (window.frame.build(source)) {
            .prepared => |number| {
                window.frame.submit(number);
                _ = window.frame.present(number);
            },
            .nothing => return,
            .refused => return error.Refused,
        };
        return error.NeverRests;
    }

    /// The rows that are painted, in order and each one right below the one before.
    fn expect_rows(window: *const Window, first: u32, end: u32, top: f32) !void {
        var row = first;
        for (window.frame.scene.items()) |primitive| {
            if (primitive.color.alpha == 99) continue;
            try expect_equal(color_of(row), primitive.color);
            const offset = @as(f32, @floatFromInt(row - first)) * 10;
            try expect_equal(top + offset, primitive.bounds[1]);
            row += 1;
        }
        try expect_equal(end, row);
    }
};

test "scroll: a list of a hundred thousand only has what is seen" {
    var window: Window = try .init(100_000);
    defer window.deinit();
    try window.show();
    try window.expect_rows(0, 8, 20);
    window.frame.scroll(50, 50, .{ .y = 35 });
    try window.show();
    try window.expect_rows(3, 12, 15);
    // To the end, and no further.
    window.frame.scroll(50, 50, .{ .y = 9_999_999 });
    try window.show();
    try window.expect_rows(99_992, 100_000, 20);
    try expect(window.frame.tree.node_slots.used() < 40);
    window.frame.scroll(50, 50, .{ .y = -5 });
    try window.show();
    try window.expect_rows(99_991, 100_000, 15);
}

test "scroll: the thumb goes from one end to the other" {
    var window: Window = try .init(100_000);
    defer window.deinit();
    // Between 22 and 98, and 24 tall, which is the least that it can be.
    for ([_]f32{ 0, 499_960, 9_999_999 }, [_]f32{ 22, 48, 74 }) |wheel, top| {
        try window.show();
        window.frame.scroll(50, 50, .{ .y = wheel });
        try window.show();
        const items = window.frame.scene.items();
        const thumb = items[items.len - 1];
        try expect_equal(99, thumb.color.alpha);
        try expect_equal([4]f32{ 94, top, 4, 24 }, thumb.bounds);
    }
}

test "scroll: a few steps of the wheel describe nothing" {
    var window: Window = try .init(1_000);
    defer window.deinit();
    try window.show();
    try expect_equal(1, window.described_count);
    for (0..5) |_| {
        window.frame.scroll(50, 50, .{ .y = 3 });
        try window.show();
    }
    try window.expect_rows(1, 10, 15);
    try expect_equal(1, window.described_count);
    // The header does not scroll, and neither does what is over nothing.
    window.frame.scroll(50, 10, .{ .y = 3 });
    window.frame.scroll(500, 10, .{ .y = 3 });
    try expect(!window.frame.has_changed);
}

test "scroll: a shorter list comes back, and a taller window shows more" {
    var window: Window = try .init(1_000);
    defer window.deinit();
    try window.show();
    window.frame.scroll(50, 50, .{ .y = 5_000 });
    try window.show();
    window.count = 10;
    window.frame.mark(view);
    try window.show();
    try window.expect_rows(2, 10, 20);
    window.frame.resize(.{ .width = 100, .height = 300 });
    try window.show();
    try window.expect_rows(0, 10, 20);
    window.count = 0;
    window.frame.mark(view);
    try window.show();
    try window.expect_rows(0, 0, 20);
}

test "scroll: the last row of the longest list that there may be is shown" {
    const last = std.math.maxInt(u32) - 1;
    const list: ElementId = .{ .view = view, .key = list_key };
    var window: Window = try .init(last + 1);
    defer window.deinit();
    try window.show();
    window.frame.reveal_row(.{ .list = list, .row = last });
    try window.show();
    try window.expect_rows(last - 7, last + 1, 20);

    var measured: Window = try .init(0);
    defer measured.deinit();
    var chat: Chat = .{ .frame = measured.frame, .count = last + 1, .height = 10 };
    defer measured.frame = chat.frame;
    // It opens at its end, and that row has a number with a color of its own.
    chat.first = 5_000 - @as(i64, last);
    try chat.show();
    try expect_equal(90, chat.place_of(5_000).?);
    chat.frame.scroll(50, 50, .{ .y = -200 });
    try chat.show();
    chat.frame.reveal_row(.{ .list = list, .row = last });
    try chat.show();
    try expect_equal(90, chat.place_of(5_000).?);
}

test "scroll: a row is shown when it is asked for, also before the list exists" {
    var window: Window = try .init(1_000);
    defer window.deinit();
    const list: ElementId = .{ .view = view, .key = list_key };
    window.frame.reveal_row(.{ .list = list, .row = 500 });
    try window.show();
    try window.expect_rows(493, 501, 20);
    window.frame.reveal_row(.{ .list = list, .row = 495 });
    // It can be seen already.
    try expect(!window.frame.has_changed);
    window.frame.reveal_row(.{ .list = list, .row = 490 });
    try window.show();
    try window.expect_rows(490, 498, 20);
}

test "scroll: it goes to a place, also before the list exists, and never past the end" {
    var window: Window = try .init(1_000);
    defer window.deinit();
    const list: ElementId = .{ .view = view, .key = list_key };
    window.frame.reveal_row(.{ .list = list, .offset = .{ 0, 500 * 10 } });
    try window.show();
    const entry = window.frame.tree.scrolls.find(list).?;
    try expect_equal([2]f64{ 0, 500 * 10 }, entry.distance().?);
    window.frame.reveal_row(.{ .list = list, .offset = .{ 0, 500 * 10 } });
    try expect(!window.frame.has_changed);
    // There are more rows in the same turn, and it goes to one of them.
    window.count = 2_000;
    window.frame.mark(view);
    window.frame.reveal_row(.{ .list = list, .offset = .{ -5, 1_500 * 10 } });
    try window.show();
    try expect_equal([2]f64{ 0, 1_500 * 10 }, entry.distance().?);
    window.frame.reveal_row(.{ .list = list, .offset = .{ 1e300, 1e300 } });
    try window.show();
    try expect_equal([2]f64{ 0, entry.down.last() }, entry.distance().?);
    window.frame.reveal_row(.{ .list = list, .offset = .{ 0, -1 } });
    try window.show();
    try expect_equal([2]f64{ 0, 0 }, entry.distance().?);
}

test "scroll: it goes to the end with the greatest number, also when its view says its place" {
    var window: Window = try .init(1_000);
    defer window.deinit();
    window.says_place = true;
    const list: ElementId = .{ .view = view, .key = list_key };
    try window.show_within(4);
    try expect_equal(0, window.said.?.number);
    const furthest = std.math.floatMax(f64);
    for ([_]f64{ 1e12, furthest, furthest }) |offset| {
        window.frame.reveal_row(.{ .list = list, .offset = .{ 0, offset } });
        // A handler may ask before the next frame.
        try expect_equal(999, window.frame.row_place(list).?.number);
        try window.show_within(4);
        const entry = window.frame.tree.scrolls.find(list).?;
        try expect_equal([2]f64{ 0, 1_000 * 10 - 80 }, entry.distance().?);
        try expect_equal(992, window.said.?.number);
        try expect(window.said.?.is_at_end);
        window.frame.reveal_row(.{ .list = list, .offset = .{ 0, 0 } });
        try window.show_within(4);
        try expect_equal(0, window.said.?.number);
    }
}

test "scroll: an element is brought whole, also if it comes in the same turn" {
    var window: Window = try .init(4);
    defer window.deinit();
    window.height_most = .{ .points = 80 };
    window.row_height = 20;
    try window.show();
    window.count = 40;
    window.frame.mark(view);
    // The keys of the rows start at 1, and none of them hears anything.
    const fifth: ElementId = .{ .view = view, .key = 5 };
    window.frame.reveal_row(.{ .list = fifth, .is_whole = true });
    try window.show();
    const entry = window.frame.tree.scrolls.find(.{ .view = view, .key = list_key }).?;
    try expect_equal(20, entry.down.offset);
    // It is seen already.
    window.frame.reveal_row(.{ .list = fifth, .is_whole = true });
    try window.show();
    try expect_equal(20, entry.down.offset);
    // Nobody has this one.
    window.frame.reveal_row(.{ .list = .{ .view = view, .key = 9_999 }, .is_whole = true });
    try window.show();
    try expect_equal(20, entry.down.offset);
    window.frame.reveal_row(.{ .list = .{ .view = view, .key = 1 }, .is_whole = true });
    try window.show();
    try expect_equal(0, entry.down.offset);
}

test "scroll: the focus brings its element to where it can be seen" {
    var window: Window = try .init(30);
    defer window.deinit();
    window.with_stops = true;
    try window.show();
    for (0..12) |_| {
        window.frame.move_focus(.forward);
        try window.show();
    }
    try expect_equal(12, window.frame.focus.current.?.key);
    try window.expect_rows(4, 12, 20);
}

/// Buttons of 20, in something of 100 that scrolls.
const Form = struct {
    frame: Frame,
    count: u32 = 30,
    /// Above the buttons, such as what is wrong.
    news: f32 = 0,

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const form: *Form = @ptrCast(@alignCast(context));
        try builder.open(.{
            .key = 1_000,
            .style = .{ .height = .{ .points = 100 } },
            .scroll = &.{},
        });
        try builder.leaf(.{ .style = .{ .height = .{ .points = form.news }, .shrink = 0 } });
        for (0..form.count) |index| try builder.leaf(.{
            .key = index + 1,
            .style = .{ .height = .{ .points = 20 }, .shrink = 0 },
            .keys = &.{ .takes_focus = true },
        });
        builder.close();
    }

    fn show(form: *Form) !void {
        for (0..4) |_| switch (form.frame.build(.{ .context = form, .describe = &describe })) {
            .prepared => |number| {
                form.frame.submit(number);
                _ = form.frame.present(number);
            },
            .nothing => return,
            .refused => return error.Refused,
        };
        return error.NeverRests;
    }

    fn ask(form: *Form, button: u64) void {
        form.frame.ask_focus(.{ .view = view, .key = button });
    }

    fn top_of(form: *const Form, button: u64) f32 {
        return form.frame.bounds(.{ .view = view, .key = button }).?.y;
    }
};

test "scroll: what is asked to have the focus is seen, as what tab comes to" {
    var window: Window = try .init(0);
    defer window.deinit();
    var form: Form = .{ .frame = window.frame };
    defer window.frame = form.frame;
    try form.show();
    for (0..20) |_| form.frame.move_focus(.forward);
    try form.show();
    try expect_equal(80, form.top_of(20));
    form.frame.scroll(50, 50, .{ .y = -1_000 });
    try form.show();

    // It is not the one that has it, and then it is.
    for ([_]u64{ 21, 21 }) |button| {
        form.ask(button);
        try form.show();
        try expect_equal(button, form.frame.focus.current.?.key);
        try expect_equal(80, form.top_of(button));
        // Whoever scrolls away from it stays there.
        form.frame.scroll(50, 50, .{ .y = -1_000 });
        try form.show();
        form.frame.mark(view);
        try form.show();
        try expect_equal(0, form.top_of(1));
    }
    // What is seen stays where it is.
    form.frame.scroll(50, 50, .{ .y = 30 });
    try form.show();
    for ([_]u64{ 3, 6 }) |button| {
        form.ask(button);
        try form.show();
        try expect_equal(-30, form.top_of(1));
    }
}

test "scroll: what is asked to have the focus is seen where the same turn leaves it" {
    var window: Window = try .init(0);
    defer window.deinit();
    var form: Form = .{ .frame = window.frame, .count = 10 };
    defer window.frame = form.frame;
    try form.show();
    form.ask(4);
    form.news = 60;
    form.frame.mark(view);
    try form.show();
    try expect_equal(80, form.top_of(4));
    // It is not there yet, and it comes later.
    form.ask(20);
    form.count = 30;
    form.frame.mark(view);
    try form.show();
    try expect_equal(20, form.frame.focus.current.?.key);
    try expect_equal(80, form.top_of(20));
    // The frame that had it is shown when it is somewhere else already.
    form.ask(1);
    try form.show();
    form.count = 40;
    form.ask(40);
    form.frame.mark(view);
    const source: Source = .{ .context = &form, .describe = &Form.describe };
    const number = form.frame.build(source).prepared;
    form.frame.submit(number);
    form.news = 200;
    form.frame.mark(view);
    _ = form.frame.present(number);
    try form.show();
    try expect_equal(80, form.top_of(40));
}

test "scroll: what is being composed is of one row, and the input method goes where it is seen" {
    var window: Window = try .init(30);
    defer window.deinit();
    window.with_stops = true;
    try window.show();
    const frame = &window.frame;
    const composed: stdx.Composed = .{ .text = "にほ" };
    // Nobody, and then the first row, which does not write.
    for (0..2) |_| {
        frame.show_composition(composed);
        try expect_equal(0, frame.composition.size);
        try expect_equal(null, frame.writing_place());
        frame.move_focus(.forward);
        try window.show();
    }
    frame.show_composition(composed);
    try std.testing.expectEqualStrings(composed.text, frame.composition.composed().text);
    try std.testing.expect(frame.has_changed);
    try window.show();
    // The same again is nothing new.
    frame.show_composition(composed);
    try std.testing.expect(!frame.has_changed);
    const session = frame.composition.session;
    for (0..10) |_| {
        frame.move_focus(.forward);
        try expect_equal(0, frame.composition.size);
        try window.show();
    }
    try expect_equal(session + 10, frame.composition.session);
    try expect_equal(12, frame.focus.current.?.key);
    // Row 11, where the list has scrolled to.
    try expect_equal(90, frame.writing_place().?.y);
}

test "scroll: the bounds of an element are where it is seen, after what scrolled" {
    var window: Window = try .init(100);
    defer window.deinit();
    try window.show();
    const row: ElementId = .{ .view = view, .key = 4 };
    const expected: scene.Rect = .{ .x = 0, .y = 50, .width = 100, .height = 10 };
    try expect_equal(expected, window.frame.bounds(row).?);
    window.frame.scroll(50, 50, .{ .y = 25 });
    try window.show();
    try expect_equal(25, window.frame.bounds(row).?.y);
    // Scrolled away, it is not there.
    window.frame.scroll(50, 50, .{ .y = 500 });
    try window.show();
    try expect_equal(null, window.frame.bounds(row));
}

/// Messages of 10 to 40, in a window of 100 x 100. The number of each one says how tall it is.
const Chat = struct {
    frame: Frame,
    first: i64 = 0,
    count: u32 = 50,
    justify: layout.Justify = .start,
    /// A mistake, when it is less than zero.
    margin: f32 = 0,
    stays: Stays = .at_its_end,
    /// Of every row. Null when each one has its own.
    height: ?f32 = null,
    opens_at: ?RowPlace = null,
    /// What the view says of its first row that is seen.
    says_place: bool = false,
    said: ?RowPlace = null,

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const chat: *Chat = @ptrCast(@alignCast(context));
        if (chat.says_place) {
            chat.said = chat.frame.tell_place(.{ .view = view, .key = list_key });
        }
        const rows = try builder.open_measured_rows(.{
            .key = list_key,
            .style = .{ .height = .{ .percent = 100 }, .justify_content = chat.justify },
            .scroll = &.{},
        }, .{
            .count = chat.count,
            .least_height = 10,
            .numbered_from = chat.first,
            .stays = chat.stays,
            .opens_at = chat.opens_at,
        });
        for (rows.first..rows.end) |index| {
            const number = chat.first + @as(i64, @intCast(index));
            const tens: f32 = @floatFromInt(@mod(number, 4) + 1);
            try builder.leaf(.{
                .key = @intCast(1_000 + number),
                .style = .{
                    .height = .{ .points = chat.height orelse tens * 10 },
                    .margin = .{ .top = chat.margin },
                },
                .fill = color_of(@intCast(1_000 + number)),
                .keys = &.{ .takes_focus = true },
            });
        }
        builder.close();
    }

    fn show(chat: *Chat) !void {
        for (0..3) |_| if (!try chat.show_one()) return;
        return error.NeverRests;
    }

    /// False when there was nothing to show.
    fn show_one(chat: *Chat) !bool {
        switch (chat.frame.build(.{ .context = chat, .describe = &describe })) {
            .prepared => |number| {
                chat.frame.submit(number);
                _ = chat.frame.present(number);
                return true;
            },
            .nothing => return false,
            .refused => return error.Refused,
        }
    }

    fn described(chat: *const Chat) Builder.Range {
        const id: ElementId = .{ .view = view, .key = list_key };
        const rows = chat.frame.tree.scrolls.find(id).?.scroll.rows.?;
        return .{ .first = rows.first, .end = rows.end };
    }

    /// Where a message is seen, or null.
    fn place_of(chat: *const Chat, number: i64) ?f32 {
        for (chat.frame.scene.items()) |*primitive| {
            if (std.meta.eql(primitive.color, color_of(@intCast(1_000 + number)))) {
                return primitive.bounds[1];
            }
        }
        return null;
    }
};

test "scroll: rows that are lower when the focus moves fill the window at once" {
    var window: Window = try .init(0);
    defer window.deinit();
    var chat: Chat = .{
        .frame = window.frame,
        .count = 400,
        .stays = .at_its_start,
        .height = 40,
        .opens_at = .{ .number = 200 },
    };
    defer window.frame = chat.frame;
    chat.frame.resize(.{ .width = 100, .height = 300 });
    try chat.show();
    for (0..200) |_| {
        chat.frame.scroll(50, 50, .{ .x = 0, .y = 10 });
        try chat.show();
    }
    const before = chat.described();
    chat.height = 10;
    chat.frame.press_focus(50, 50);
    try expect(try chat.show_one());
    try expect(chat.described().end > before.end);
    try expect(!try chat.show_one());
}

test "scroll: a chat opens at its end, and what is read stays when older messages come" {
    var window: Window = try .init(0);
    defer window.deinit();
    var chat: Chat = .{ .frame = window.frame };
    defer window.frame = chat.frame;
    try chat.show();
    // The last one, 49, is 20 tall.
    try expect_equal(80, chat.place_of(49).?);
    chat.count += 1;
    chat.frame.mark(view);
    try chat.show();
    try expect_equal(null, chat.place_of(46));
    try expect_equal(70, chat.place_of(50).?);

    chat.frame.scroll(50, 50, .{ .x = 0, .y = -300 });
    try chat.show();
    const place = chat.place_of(36).?;
    chat.first -= 40;
    chat.count += 41;
    chat.frame.mark(view);
    try chat.show();
    try expect_equal(place, chat.place_of(36).?);
}

test "scroll: a list opens at the row that a file says, whatever it says is hidden of it" {
    const infinity = std.math.inf(f64);
    const nan = std.math.nan(f64);
    const wrong = [_]f64{ -infinity, infinity, nan, -nan, -1e17, 1e17, -std.math.floatMax(f64) };
    for (wrong ++ [_]f64{ 0, 4, -4 }, 0..) |hidden, index| {
        var window: Window = try .init(0);
        defer window.deinit();
        var chat: Chat = .{
            .frame = window.frame,
            .stays = .at_its_start,
            .height = 20,
            .opens_at = .{ .number = 3, .hidden = hidden },
        };
        defer window.frame = chat.frame;
        try chat.show();
        const place: f32 = if (index < wrong.len) 0 else @floatCast(-hidden);
        try expect_equal(place, chat.place_of(3).?);
    }
}

test "scroll: a view knows its place however many frames in a row move its list" {
    for ([_]enum { row_comes, window_shrinks }{ .row_comes, .window_shrinks }) |step| {
        var window: Window = try .init(0);
        defer window.deinit();
        var chat: Chat = .{ .frame = window.frame, .says_place = true, .height = 10 };
        defer window.frame = chat.frame;
        chat.frame.resize(.{ .width = 100, .height = 250 });
        try chat.show();
        const list: ElementId = .{ .view = view, .key = list_key };
        const before = chat.frame.row_place(list).?.number;
        for (1..21) |turn| {
            switch (step) {
                .row_comes => {
                    chat.count += 1;
                    chat.frame.mark(view);
                },
                .window_shrinks => chat.frame.resize(.{
                    .width = 100,
                    .height = 250 - 10 * @as(f32, @floatFromInt(turn)),
                }),
            }
            // Only one frame each time, so the view is always one behind.
            try expect(try chat.show_one());
        }
        try chat.show();
        const place = chat.frame.row_place(list).?;
        try expect_equal(before + 20, place.number);
        try expect_equal(place.number, chat.said.?.number);
        try expect_equal(place.is_at_end, chat.said.?.is_at_end);
    }
}

test "scroll: a step over tall messages describes a few more, and not as if all were low" {
    for ([_]f32{ 10, -10 }) |step| {
        var window: Window = try .init(0);
        defer window.deinit();
        var chat: Chat = .{
            .frame = window.frame,
            .count = 400,
            .stays = .at_its_start,
            .height = 40,
            .opens_at = .{ .number = 200 },
        };
        defer window.frame = chat.frame;
        // Eight of them, or thirty of the lowest ones.
        chat.frame.resize(.{ .width = 100, .height = 300 });
        try chat.show();
        var before = chat.described();
        for (0..200) |_| {
            chat.frame.scroll(50, 50, .{ .x = 0, .y = step });
            try expect(try chat.show_one());
            // Nothing is missing in the frame that is seen, so nobody asks for another.
            try expect(!try chat.show_one());
            const now = chat.described();
            const more = (before.first -| now.first) + (now.end -| before.end);
            try expect(more <= group);
            before = now;
        }
    }
}

test "scroll: rows that are lower in another window fill it at once, also after a step" {
    var window: Window = try .init(0);
    defer window.deinit();
    var chat: Chat = .{
        .frame = window.frame,
        .count = 400,
        .stays = .at_its_start,
        .height = 40,
        .opens_at = .{ .number = 200 },
    };
    defer window.frame = chat.frame;
    chat.frame.resize(.{ .width = 100, .height = 300 });
    try chat.show();
    // Until no more is here than what it takes.
    for (0..200) |_| {
        chat.frame.scroll(50, 50, .{ .x = 0, .y = 10 });
        try chat.show();
    }
    const before = chat.described();
    // As texts that take fewer lines in a wider one.
    chat.height = 10;
    chat.frame.resize(.{ .width = 400, .height = 300 });
    chat.frame.scroll(50, 50, .{ .x = 0, .y = 280 });
    try expect(try chat.show_one());
    try expect(chat.described().end > before.end);
    try expect(!try chat.show_one());
}

test "scroll: the focus goes over messages of any height, and each one is seen" {
    var window: Window = try .init(0);
    defer window.deinit();
    var chat: Chat = .{ .frame = window.frame };
    defer window.frame = chat.frame;
    chat.frame.reveal_row(.{ .list = .{ .view = view, .key = list_key }, .row = 3 });
    try chat.show();
    try expect_equal(0, chat.place_of(3).?);
    // From the first one that is described.
    for (0..30) |number| {
        chat.frame.move_focus(.forward);
        try chat.show();
        try expect_equal(1_000 + number, chat.frame.focus.current.?.key);
        const top = chat.place_of(@intCast(number)).?;
        const height: f32 = @floatFromInt((number % 4 + 1) * 10);
        try expect(top >= 0 and top + height <= 100);
    }
}

test "scroll: a list that is as tall as its rows is told once, and rests" {
    var window: Window = try .init(100_000);
    defer window.deinit();
    window.is_endless = true;
    try window.show();
    try expect_equal(view, window.frame.take_endless_list());
    try expect(window.described_count <= 3);
    // Also when it is described again.
    window.frame.mark(view);
    try window.show();
    try expect_equal(null, window.frame.take_endless_list());
    try expect(window.described_count <= 4);
}

test "scroll: a list that says how tall it may be grows up to there in any window" {
    for ([_]f32{ 250, 470, 480, 600, 800 }) |height| for ([_]f32{ 720, 800, 1_000 }) |most| {
        var window: Window = try .init_with(1_000, height);
        defer window.deinit();
        window.height_most = .{ .points = most };
        window.row_height = 30;
        // It grows by about a window each time.
        try window.show_within(8);
        try expect_equal(null, window.frame.take_endless_list());
        const list = window.frame.bounds(.{ .view = view, .key = list_key }).?;
        try expect_equal(most, list.height);
    };
}

test "scroll: rows of a height that cannot be refuse the frame" {
    for ([_]f32{ 0, -1, std.math.nan(f32), std.math.inf(f32) }) |height| {
        var window: Window = try .init(100);
        defer window.deinit();
        window.row_height = height;
        const source: Source = .{ .context = &window, .describe = &Window.describe };
        try expect_equal(.wrong_number, window.frame.build(source).refused.cause);
    }
}

test "scroll: rows whose numbers do not fit refuse the frame" {
    const Far = struct {
        first: i64,

        fn describe(
            context: *anyopaque,
            _: stdx.Handle,
            builder: *Builder,
        ) error{DescriptionFull}!void {
            const far: *@This() = @ptrCast(@alignCast(context));
            const rows = try builder.open_measured_rows(.{
                .key = list_key,
                .style = .{ .height = .{ .percent = 100 } },
                .scroll = &.{},
            }, .{ .count = 100, .least_height = 10, .numbered_from = far.first });
            for (rows.first..rows.end) |_| {
                try builder.leaf(.{ .style = .{ .height = .{ .points = 10 } } });
            }
            builder.close();
        }
    };
    const last = std.math.maxInt(i64);
    for ([_]i64{ last - 50, last - 99, last - 100, std.math.minInt(i64) }, 0..) |first, index| {
        var window: Window = try .init(0);
        defer window.deinit();
        var far: Far = .{ .first = first };
        const source: Source = .{ .context = &far, .describe = &Far.describe };
        const built = window.frame.build(source);
        if (index < 2) {
            try expect_equal(.wrong_number, built.refused.cause);
            continue;
        }
        window.frame.submit(built.prepared);
        window.frame.reveal_row(.{ .list = .{ .view = view, .key = list_key }, .row = 99 });
        window.frame.scroll(50, 50, .{ .y = 25 });
        try expect(window.frame.build(source) == .prepared);
    }
}

test "scroll: a list with a height of its own may be taller than the window" {
    // As tall as what is described before its height is known, and not.
    for ([_]f32{ 160, 170, 400 }) |height| {
        var window: Window = try .init(100_000);
        defer window.deinit();
        window.height = height;
        try window.show();
        try expect_equal(null, window.frame.take_endless_list());
        const rows = window.frame.tree.node_slots.used() - 3;
        try expect(@as(f32, @floatFromInt(rows)) * 10 > height);
    }
}

test "scroll: a row that is asked for while its list opens is shown, also in a low list" {
    for (0..40) |row| for ([_]f32{ 30, 50, 80 }) |height| {
        var window: Window = try .init(100);
        defer window.deinit();
        window.height = height;
        window.frame.reveal_row(.{
            .list = .{ .view = view, .key = list_key },
            .row = @intCast(row),
        });
        try window.show();
        const place = window.frame.bounds(.{ .view = view, .key = row + 1 }).?;
        try expect(place.y >= 20 and place.y + 10 <= 20 + height);
        for (window.frame.scene.items()) |primitive| {
            if (std.meta.eql(primitive.color, color_of(@intCast(row)))) break;
        } else return error.NotPainted;
    };
}

test "scroll: a row that is asked for before the rows came is shown" {
    var window: Window = try .init(0);
    defer window.deinit();
    var chat: Chat = .{ .frame = window.frame, .count = 0 };
    defer window.frame = chat.frame;
    try chat.show();
    chat.frame.reveal_row(.{ .list = .{ .view = view, .key = list_key }, .row = 200 });
    chat.count = 500;
    chat.frame.mark(view);
    try chat.show();
    // Of 10, and the end of the chat is far from it.
    const top = chat.place_of(200).?;
    try expect(top >= 0 and top + 10 <= 100);
}

test "scroll: a row that is asked for in the turn that changes the rows is one of the new ones" {
    const Change = enum { none, older, fewer, taller, last_ones };
    for (std.enums.values(Change)) |change| for ([_]f32{ 0, 1_000 }) |distance| {
        for ([_]u32{ 0, 3, 10, 38, 44, 49, 60, 90, 120 }) |row| {
            var places: [2]f32 = undefined;
            for (&places, [_]bool{ true, false }) |*place, has_frame_between| {
                var window: Window = try .init(0);
                defer window.deinit();
                var chat: Chat = .{
                    .frame = window.frame,
                    .count = 100,
                    .stays = .at_its_start,
                    .height = 25,
                };
                defer window.frame = chat.frame;
                try chat.show();
                chat.frame.scroll(50, 50, .{ .y = distance });
                try chat.show();
                switch (change) {
                    .none => {},
                    .older => {
                        chat.first -= 50;
                        chat.count += 50;
                    },
                    .fewer => {
                        chat.first += 30;
                        chat.count -= 30;
                    },
                    .taller => chat.height = 60,
                    .last_ones => chat.count = 5,
                }
                chat.frame.mark(view);
                if (has_frame_between) try chat.show();
                chat.frame.reveal_row(.{
                    .list = .{ .view = view, .key = list_key },
                    .row = row,
                });
                const number = chat.first + @min(row, chat.count - 1);
                if (!has_frame_between) {
                    // Nobody sees the list somewhere else before.
                    const built = chat.frame.build(.{
                        .context = &chat,
                        .describe = &Chat.describe,
                    });
                    chat.frame.submit(built.prepared);
                    _ = chat.frame.present(built.prepared);
                    place.* = chat.place_of(number) orelse return error.AskedRowUnseen;
                }
                try chat.show();
                const last = chat.place_of(number) orelse return error.AskedRowUnseen;
                if (!has_frame_between) try expect_equal(place.*, last);
                place.* = last;
                // Past the end there is nothing to bring, unless the last one is far.
                if (row < chat.count)
                    try expect(last >= 0 and last + chat.height.? <= 100);
            }
            try expect_equal(places[0], places[1]);
        }
    };
}

test "scroll: a row that is asked for in the turn that opens the list is shown" {
    var window: Window = try .init(0);
    defer window.deinit();
    var chat: Chat = .{ .frame = window.frame, .count = 500 };
    defer window.frame = chat.frame;
    chat.frame.reveal_row(.{
        .list = .{ .view = view, .key = list_key },
        .row = 200,
        .is_of_new_rows = true,
    });
    try chat.show();
    const top = chat.place_of(200).?;
    try expect(top >= 0 and top + 10 <= 100);
}

/// Something with one thing in it, such as a picture, which goes where the style says.
const Viewer = struct {
    frame: Frame,
    style: layout.Style,
    self: ?layout.Align = null,
    position: layout.Position = .flow,
    grid: ?layout.Template = null,
    picture: [2]f32,
    axes: ?Axes = .both,

    const picture_key = 2;

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const viewer: *Viewer = @ptrCast(@alignCast(context));
        const box: Element = .{
            .key = 1,
            .style = viewer.style,
            .scroll = if (viewer.axes) |axes| &.{ .axes = axes } else null,
        };
        if (viewer.grid) |grid| try builder.open_grid(box, grid) else try builder.open(box);
        try builder.leaf(.{ .key = picture_key, .style = .{
            .width = .{ .points = viewer.picture[0] },
            .height = .{ .points = viewer.picture[1] },
            .shrink = 0,
            .align_self = viewer.self,
            .position = viewer.position,
        } });
        builder.close();
    }

    /// Until there is nothing new.
    fn show(viewer: *Viewer) !void {
        for (0..3) |_| {
            switch (viewer.frame.build(.{ .context = viewer, .describe = &describe })) {
                .prepared => |number| {
                    viewer.frame.submit(number);
                    _ = viewer.frame.present(number);
                },
                .nothing => return,
                .refused => return error.Refused,
            }
        }
        return error.NeverRests;
    }

    /// Where the picture is after the wheel went that far.
    fn place_after(viewer: *Viewer, distance: f32) ![2]f32 {
        viewer.frame.mark(view);
        for (0..2) |_| {
            try viewer.show();
            viewer.frame.scroll(50, 50, .{ .x = distance, .y = distance });
        }
        _ = viewer.frame.build(.{ .context = viewer, .describe = &describe });
        const place = viewer.frame.bounds(.{ .view = view, .key = picture_key }).?;
        return .{ place.x, place.y };
    }
};

test "scroll: what is centered and does not fit can be seen from its start to its end" {
    const Case = struct {
        style: layout.Style,
        self: ?layout.Align = null,
        position: layout.Position = .flow,
        grid: ?layout.Template = null,
    };
    const cases = [_]Case{
        .{ .style = .{
            .direction = .row,
            .justify_content = .center,
            .align_items = .center,
        } },
        .{ .style = .{ .justify_content = .center, .align_items = .center } },
        .{ .style = .{}, .self = .end },
        .{ .style = .{ .direction = .row, .wrap = true, .align_content = .center } },
        .{ .style = .{ .justify_content = .center, .align_content = .center }, .grid = .{} },
        // The same where the issue did not look.
        .{ .style = .{ .direction = .row, .wrap = true, .wrap_reverse = true } },
        .{ .style = .{ .direction = .row, .reverse = true, .align_items = .end } },
        .{ .style = .{ .wrap = true, .wrap_reverse = true, .align_content = .end } },
        .{
            .style = .{ .justify_items = .center, .align_items = .end },
            .grid = .{ .columns = &.{.{ .points = 60 }}, .rows = &.{.{ .points = 60 }} },
        },
        .{
            .style = .{ .justify_content = .center, .align_items = .center },
            .position = .absolute,
        },
        .{
            .style = .{ .justify_items = .end, .align_items = .center },
            .position = .absolute,
            .grid = .{},
        },
    };
    for (cases, 0..) |case, index| {
        errdefer std.debug.print("case {d}\n", .{index});
        var window: Window = try .init(0);
        defer window.deinit();
        var viewer: Viewer = .{
            .frame = window.frame,
            .style = case.style,
            .self = case.self,
            .position = case.position,
            .grid = case.grid,
            .picture = .{ 300, 260 },
        };
        defer window.frame = viewer.frame;
        viewer.style.width = .{ .percent = 100 };
        viewer.style.height = .{ .percent = 100 };
        try expect_equal([2]f32{ 0, 0 }, try viewer.place_after(-1_000));
        try expect_equal([2]f32{ -200, -160 }, try viewer.place_after(1_000));

        // Of one that only scrolls down, what goes out to the sides is as in one that does not.
        viewer.axes = null;
        const still = try viewer.place_after(-1_000);
        viewer.axes = .vertical;
        try expect_equal([2]f32{ still[0], 0 }, try viewer.place_after(-1_000));
        viewer.axes = .horizontal;
        try expect_equal([2]f32{ 0, still[1] }, try viewer.place_after(-1_000));

        // With room left, it is where the style says.
        viewer.picture = .{ 40, 20 };
        viewer.axes = null;
        const small = try viewer.place_after(-1_000);
        viewer.axes = .both;
        try expect_equal(small, try viewer.place_after(-1_000));
    }
}

/// Boxes in something that scrolls to a side, inside of something that scrolls down, or the other
/// way round.
const Nested = struct {
    frame: Frame,
    is_across_inside: bool,

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const nested: *Nested = @ptrCast(@alignCast(context));
        const outer: layout.Direction = if (nested.is_across_inside) .column else .row;
        const inner: layout.Direction = if (nested.is_across_inside) .row else .column;
        const zero: layout.Length = .{ .points = 0 };
        const whole: layout.Length = .{ .percent = 100 };
        try builder.open(.{
            .key = 1,
            .style = .{ .direction = outer, .width = whole, .height = whole },
            .scroll = &.{ .axes = if (nested.is_across_inside) .vertical else .horizontal },
        });
        const before: layout.Length = .{ .points = 300 };
        try builder.leaf(.{ .style = .{ .width = before, .height = before, .shrink = 0 } });
        try builder.open(.{
            .key = 2,
            .style = .{
                .direction = inner,
                .width = .{ .points = 80 },
                .height = .{ .points = 80 },
                .min_width = zero,
                .min_height = zero,
                .shrink = 0,
            },
            .scroll = &.{ .axes = if (nested.is_across_inside) .horizontal else .vertical },
        });
        for (0..6) |index| try builder.leaf(.{
            .key = 10 + index,
            .style = .{
                .width = .{ .points = 40 },
                .height = .{ .points = 40 },
                .margin = .{ .left = 20, .top = 20 },
                .shrink = 0,
            },
            .keys = &.{ .takes_focus = true },
        });
        builder.close();
        try builder.leaf(.{ .style = .{ .width = before, .height = before, .shrink = 0 } });
        builder.close();
    }
};

test "scroll: the focus is seen through two that scroll on different axes" {
    for ([_]bool{ false, true }) |is_across_inside| {
        var window: Window = try .init(0);
        defer window.deinit();
        var nested: Nested = .{ .frame = window.frame, .is_across_inside = is_across_inside };
        defer window.frame = nested.frame;
        const source: Source = .{ .context = &nested, .describe = &Nested.describe };
        for ([_]Focus.Direction{ .forward, .backward }) |direction| for (0..7) |_| {
            for (0..4) |_| switch (nested.frame.build(source)) {
                .prepared => |number| {
                    nested.frame.submit(number);
                    _ = nested.frame.present(number);
                },
                .nothing => break,
                .refused => return error.Refused,
            } else return error.NeverRests;
            if (nested.frame.focus.current) |focused| {
                const place = nested.frame.bounds(focused).?;
                try expect(place.x >= 0 and place.x + place.width <= 100);
                try expect(place.y >= 0 and place.y + place.height <= 100);
            }
            nested.frame.move_focus(direction);
        };
    }
}

test "scroll: a chat that starts at the bottom rests, and shows its last message" {
    var window: Window = try .init(0);
    defer window.deinit();
    var chat: Chat = .{ .frame = window.frame, .count = 0, .justify = .end };
    defer window.frame = chat.frame;
    for (0..60) |number| {
        chat.count += 1;
        chat.frame.mark(view);
        try chat.show();
        const height: f32 = @floatFromInt((number % 4 + 1) * 10);
        try expect_equal(100 - height, chat.place_of(@intCast(number)).?);
    }
    // Up to the first one, which nothing is before.
    for (0..40) |_| {
        chat.frame.scroll(50, 50, .{ .x = 0, .y = -100 });
        try chat.show();
    }
    try expect_equal(0, chat.place_of(0).?);
}

test "scroll: a list that says to start at the bottom has its first row and its last one" {
    var window: Window = try .init(1_000);
    defer window.deinit();
    window.justify = .end;
    try window.show();
    try expect_equal(20, window.frame.bounds(.{ .view = view, .key = 1 }).?.y);
    window.frame.scroll(50, 50, .{ .x = 0, .y = 1e9 });
    try window.show();
    try expect_equal(90, window.frame.bounds(.{ .view = view, .key = 1_000 }).?.y);
}

test "scroll: a list whose rows are never enough is told once, and rests" {
    var window: Window = try .init(0);
    defer window.deinit();
    // Each message is over the one before.
    var chat: Chat = .{ .frame = window.frame, .margin = -40 };
    defer window.frame = chat.frame;
    const source: Source = .{ .context = &chat, .describe = &Chat.describe };
    var told_count: u32 = 0;
    for (0..2) |_| {
        for (0..30) |_| switch (chat.frame.build(source)) {
            .prepared => |number| {
                chat.frame.submit(number);
                _ = chat.frame.present(number);
                if (chat.frame.take_restless_list() != null) told_count += 1;
            },
            .nothing => break,
            .refused => return error.Refused,
        } else return error.NeverRests;
        chat.frame.scroll(50, 50, .{ .x = 0, .y = -10 });
    }
    try expect_equal(1, told_count);
}

test "scroll: what scrolled is on whole pixels again in a screen with another scale" {
    var window: Window = try .init(100);
    defer window.deinit();
    window.frame.set_scale(2);
    try window.show();
    window.frame.scroll(50, 50, .{ .y = 10.5 });
    try window.show();
    try expect_equal(20 - 10.5 + 10, window.frame.scene.items()[0].bounds[1]);
    const described_count = window.described_count;
    for ([_]f32{ 1, 1.5, 2 }) |scale| {
        window.frame.set_scale(scale);
        try window.show();
        const top = window.frame.scene.items()[0].bounds[1] * scale;
        try std.testing.expectApproxEqAbs(@round(top), top, 1e-4);
    }
    // Back where it was, and nobody described anything for it.
    try expect_equal(20 - 10.5 + 10, window.frame.scene.items()[0].bounds[1]);
    try expect_equal(described_count, window.described_count);
    window.frame.set_scale(2);
    const source: Source = .{ .context = &window, .describe = &Window.describe };
    try expect_equal(.nothing, window.frame.build(source));
}

test "scroll: of too many lists asked at once the first one is forgotten, and each has one row" {
    var reveals: Reveals = .{};
    for (0..reveals_max + 1) |key|
        reveals.add(.{ .list = .{ .view = view, .key = key }, .row = 1 });
    reveals.add(.{ .list = .{ .view = view, .key = 3 }, .row = 2 });
    const taken = reveals.take();
    try expect_equal(0, reveals.count);
    try expect_equal(reveals_max, taken.count);
    for (taken.items(), 1..) |wish, key| {
        try expect_equal(key, wish.list.key);
        try expect_equal(@as(u32, if (key == 3) 2 else 1), wish.row);
    }
}

/// A page that scrolls, and over it a view that floats with more items than the page can show.
const Menu = struct {
    /// How many float. The last ones only show that there may be many.
    floats_count: u32 = 1,
    /// The menu is lower than its items and scrolls. It goes past the bottom of the page.
    has_list: bool = false,
    /// It has one item, a text of 30 lines with its caret at the end.
    has_text: bool = false,
    plain: PlainText = .{},

    const lines: [30][2]u8 = @splat("a\n".*);
    const page: ElementId = .{ .view = view, .key = 1 };
    const list: ElementId = .{ .view = view_of(1), .key = 2 };

    fn view_of(index: u32) stdx.Handle {
        return .{ .index = index, .generation = 1 };
    }

    fn describe(
        context: *anyopaque,
        described: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const menu: *const Menu = @ptrCast(@alignCast(context));
        if (described.index == 0) return menu.describe_page(builder);
        if (menu.has_text) return builder.leaf(.{
            .key = 10,
            .text = .{
                .bytes = @ptrCast(&lines),
                .style = .{ .size = 10, .line_height = 1 },
                .marks = &.{ .caret = .{ .offset = 59, .color = color_of(1) } },
            },
            .keys = &.{ .takes_focus = true, .on_text = nobody },
        });
        const height: layout.Length = .{ .points = 50 };
        try builder.open(.{
            .key = list.key,
            .style = if (menu.has_list) .{ .height = height } else .{},
            .scroll = if (menu.has_list) &.{} else null,
        });
        const items: u32 = if (described.index == 1) 30 else 1;
        for (0..items) |index| try builder.leaf(.{
            .key = 10 + index,
            .style = .{ .height = .{ .points = 10 }, .width = .{ .points = 40 }, .shrink = 0 },
            .keys = &.{ .takes_focus = true },
        });
        builder.close();
    }

    fn describe_page(menu: *const Menu, builder: *Builder) error{DescriptionFull}!void {
        const whole: layout.Length = .{ .percent = 100 };
        try builder.open(.{
            .key = page.key,
            .style = .{ .width = whole, .height = whole },
            .scroll = &.{},
        });
        const height: layout.Length = .{ .points = 500 };
        try builder.leaf(.{ .style = .{ .height = height, .shrink = 0 } });
        const zero: layout.Length = .{ .points = 0 };
        const top: layout.Length = .{ .points = if (menu.has_list) 80 else 0 };
        // The one with many items comes last.
        for (0..menu.floats_count) |index| try builder.leaf(.{
            .view = view_of(@intCast(menu.floats_count - index)),
            .floats = true,
            .style = .{ .position = .absolute, .inset = .{ .left = zero, .top = top } },
        });
        builder.close();
    }

    /// Goes to the item with this number, and gives the frame as it is seen then.
    fn go_to(menu: *Menu, item: u32) !Frame {
        var frame: Frame = try .init(std.testing.allocator, .{
            .nodes = 64,
            .views = 8,
            .entities = 8,
            .descriptions = 64,
            .text_size = 64,
            .texts = 1,
            .glyphs = 64,
            .keys = 64,
            .scrolls = 2,
            .blocks = 32,
            .primitives = 64,
            .hit_areas = 64,
        }, .{ .width = 100, .height = 100 });
        errdefer frame.deinit(std.testing.allocator);
        frame.text_maker = menu.plain.maker();
        frame.set_root(view);
        const source: Source = .{ .context = menu, .describe = &Menu.describe };
        var turns: u32 = 0;
        while (turns < 100) : (turns += 1) {
            switch (frame.build(source)) {
                .prepared => |number| {
                    frame.submit(number);
                    _ = frame.present(number);
                    continue;
                },
                .nothing => {},
                .refused => return error.Refused,
            }
            if (frame.focus.current) |id| {
                if (id.view.index == 1 and id.key == 10 + item) return frame;
            }
            frame.move_focus(.forward);
        }
        return error.NeverThere;
    }

    fn offset_of(frame: *const Frame, id: ElementId) f64 {
        return frame.tree.scrolls.find(id).?.down.offset;
    }
};

test "scroll: the focus in what floats does not move the page behind it" {
    var menu: Menu = .{};
    var frame = try menu.go_to(20);
    defer frame.deinit(std.testing.allocator);
    try expect_equal(0, Menu.offset_of(&frame, Menu.page));
}

test "scroll: a list inside of what floats follows the focus, and the page does not" {
    var menu: Menu = .{ .has_list = true };
    var frame = try menu.go_to(20);
    defer frame.deinit(std.testing.allocator);
    // From 210 to 50 above, which is as little as shows it.
    try expect_equal(160, Menu.offset_of(&frame, Menu.list));
    try expect_equal(0, Menu.offset_of(&frame, Menu.page));
}

test "scroll: a caret in what floats does not move the page behind it" {
    var menu: Menu = .{ .has_text = true };
    var frame = try menu.go_to(0);
    defer frame.deinit(std.testing.allocator);
    try expect(frame.followed != null);
    try expect_equal(0, Menu.offset_of(&frame, Menu.page));
}

test "scroll: what has no room to float is in the page, so the page shows its focus" {
    var menu: Menu = .{ .floats_count = 5 };
    var frame = try menu.go_to(20);
    defer frame.deinit(std.testing.allocator);
    try expect_equal(4, frame.floats_in_scene().len);
    try expect_equal(110, Menu.offset_of(&frame, Menu.page));
}

/// A list with room above its rows and below them.
const Padded = struct {
    is_measured: bool,

    fn describe(context: *anyopaque, _: stdx.Handle, builder: *Builder) !void {
        const list: *const Padded = @ptrCast(@alignCast(context));
        const element: Element = .{
            .key = 1,
            .style = .{
                .height = .{ .points = 100 },
                .padding = .{ .top = 20, .bottom = 20 },
            },
        };
        try builder.open(.{});
        const rows = if (list.is_measured)
            try builder.open_measured_rows(element, .{ .count = 1_000, .least_height = 10 })
        else
            try builder.open_rows(element, .{ .count = 1_000, .row_height = 10 });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = row + 1,
            .style = .{ .height = .{ .points = 10 }, .shrink = 0 },
            .fill = .{ .red = 1, .green = 2, .blue = 3 },
        });
        builder.close();
        builder.close();
    }
};

test "scroll: in a list with padding, some row touches the top of the box from any place" {
    for ([_]bool{ false, true }) |is_measured| {
        var window: Window = try .init(1);
        defer window.deinit();
        var list: Padded = .{ .is_measured = is_measured };
        const source: Source = .{ .context = &list, .describe = &Padded.describe };
        const frame = &window.frame;
        for (0..200) |step| {
            for (0..3) |_| switch (frame.build(source)) {
                .prepared => |number| {
                    frame.submit(number);
                    try expect(frame.present(number));
                },
                .nothing => break,
                .refused => return error.Refused,
            };
            var top: f32 = 100;
            var bottom: f32 = 0;
            for (frame.scene.items()) |*row| {
                top = @min(top, row.bounds[1]);
                bottom = @max(bottom, row.bounds[1] + row.bounds[3]);
            }
            // Only near the start is the padding empty.
            const offset: f32 = @floatFromInt(5 * @min(step, 240 - step));
            try expect(top <= @max(0, 20 - offset));
            try expect(bottom >= 100);
            // Down for a while, and then up.
            const distance: f32 = if (step < 120) 5 else -5;
            frame.scroll(50, 50, .{ .x = 0, .y = distance });
        }
    }
}

/// Columns side by side, each one a view with a list of 6 rows of 25 in a box of 100, that says
/// where its list is.
const Board = struct {
    frame: Frame,
    said: [count]?RowPlace = @splat(null),

    const count = 12;

    fn column(index: u32) stdx.Handle {
        return .{ .index = 1 + index, .generation = 1 };
    }

    fn describe(
        context: *anyopaque,
        described: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const board: *Board = @ptrCast(@alignCast(context));
        if (described.index == 0) {
            try builder.open(.{ .style = .{ .direction = .row } });
            for (0..count) |index| try builder.leaf(.{
                .style = .{ .width = .{ .points = 10 } },
                .view = column(@intCast(index)),
            });
            return builder.close();
        }
        const id: ElementId = .{ .view = described, .key = list_key };
        board.said[described.index - 1] = board.frame.tell_place(id);
        // It never comes, and nobody waits for it for ever.
        try expect_nothing(board.frame.tell_place(.{ .view = described, .key = 99 }));
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = .{ .height = .{ .points = 100 } },
            .scroll = &.{},
        }, .{ .count = 6, .row_height = 25 });
        for (rows.first..rows.end) |row| try builder.leaf(.{
            .key = 1 + row,
            .style = .{ .height = .{ .points = 25 } },
            .fill = color_of(@intCast(row)),
        });
        builder.close();
    }

    fn expect_nothing(place: ?RowPlace) error{DescriptionFull}!void {
        if (place != null) return error.DescriptionFull;
    }

    fn show(board: *Board) !void {
        for (0..3) |_| switch (board.frame.build(.{ .context = board, .describe = &describe })) {
            .prepared => |number| {
                board.frame.submit(number);
                _ = board.frame.present(number);
            },
            .nothing => return,
            .refused => return error.Refused,
        };
        return error.NeverRests;
    }
};

test "scroll: each view of a window with many lists knows the place of its own" {
    var board: Board = .{ .frame = try .init(std.testing.allocator, .{
        .nodes = 128,
        .views = 1 + Board.count,
        .entities = 1 + Board.count,
        .descriptions = 128,
        .text_size = 0,
        .texts = 1,
        .glyphs = 16,
        .keys = 1,
        .scrolls = 2 * Board.count,
        .blocks = 64,
        .primitives = 128,
        .hit_areas = 128,
    }, .{ .width = 10 * Board.count, .height = 100 }) };
    defer board.frame.deinit(std.testing.allocator);
    board.frame.set_root(view);
    try board.show();
    for (board.said) |said| try expect_equal(false, said.?.is_at_end);
    for (0..Board.count) |index| {
        const x: f32 = @floatFromInt(10 * index + 5);
        board.frame.scroll(x, 50, .{ .y = 1_000 });
        try board.show();
        try expect(board.said[index].?.is_at_end);
    }
}

test "scroll: what starts to scroll, and nothing else, is laid out from its start" {
    const small = 100;
    var viewer: Viewer = .{
        .frame = try .init(std.testing.allocator, .{ .nodes = 8, .keys = 4 }, .{
            .width = small,
            .height = small,
        }),
        .style = .{
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
            .align_items = .center,
            .justify_content = .center,
        },
        .picture = .{ 300, 260 },
        .axes = null,
    };
    defer viewer.frame.deinit(std.testing.allocator);
    viewer.frame.set_root(view);
    const steps = [_]struct { ?Axes, [2]f32 }{
        .{ null, .{ -100, -80 } },
        .{ .both, .{ 0, 0 } },
        .{ .vertical, .{ -100, 0 } },
        .{ .horizontal, .{ 0, -80 } },
        .{ null, .{ -100, -80 } },
    };
    for (steps) |step| {
        viewer.axes = step[0];
        viewer.frame.mark(view);
        try viewer.show();
        const box = viewer.frame.bounds(.{ .view = view, .key = Viewer.picture_key }).?;
        try expect_equal(step[1], .{ box.x, box.y });
    }
}

/// A page of 100 x 100 with a list as tall as its three rows, and something below it.
const Page = struct {
    fn describe(_: *anyopaque, _: stdx.Handle, builder: *Builder) error{DescriptionFull}!void {
        try builder.open(.{
            .key = 1,
            .style = .{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } },
            .scroll = &.{},
        });
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = .{ .max_height = .{ .points = 200 }, .shrink = 0 },
            .scroll = &.{},
        }, .{ .count = 3, .row_height = 33.3 });
        for (rows.first..rows.end) |index| try builder.leaf(.{
            .key = index + 1,
            .style = .{ .height = .{ .points = 33.3 } },
            .fill = color_of(@intCast(index)),
        });
        builder.close();
        try builder.leaf(.{ .style = .{ .height = .{ .points = 300 }, .shrink = 0 } });
        builder.close();
    }
};

test "scroll: a row that is seen already keeps no turn of the wheel from the page" {
    var tops: [2]f32 = undefined;
    for ([_]bool{ false, true }, &tops) |reveals, *top| {
        var window: Window = try .init(0);
        defer window.deinit();
        const frame = &window.frame;
        const source: Source = .{ .context = &window, .describe = &Page.describe };
        const show = struct {
            fn show(one: *Frame, what: Source) !void {
                for (0..4) |_| switch (one.build(what)) {
                    .prepared => |number| {
                        one.submit(number);
                        try expect(one.present(number));
                    },
                    .nothing => return,
                    .refused => return error.Refused,
                };
            }
        }.show;
        try show(frame, source);
        if (reveals) frame.reveal_row(.{ .list = .{ .view = view, .key = list_key }, .row = 2 });
        try expect(!frame.has_changed);
        frame.scroll(50, 50, .{ .y = 40 });
        try show(frame, source);
        top.* = frame.scene.items()[0].bounds[1];
    }
    try std.testing.expectApproxEqAbs(-6.7, tops[0], 0.01);
    try expect_equal(tops[0], tops[1]);
}

fn describe_far(
    context: *anyopaque,
    _: stdx.Handle,
    builder: *Builder,
) error{DescriptionFull}!void {
    const first: *i64 = @ptrCast(@alignCast(context));
    const rows = try builder.open_measured_rows(.{
        .key = list_key,
        .style = .{ .height = .{ .percent = 100 } },
        .scroll = &.{},
    }, .{ .count = 100, .least_height = 10, .numbered_from = first.* });
    for (rows.first..rows.end) |_| try builder.leaf(.{ .style = .{ .height = .{ .points = 10 } } });
    builder.close();
}

test "scroll: a row to be seen waits for rows whose numbers do not fit" {
    var window: Window = try .init(0);
    defer window.deinit();
    var first: i64 = 0;
    const source: Source = .{ .context = &first, .describe = &describe_far };
    window.frame.submit(window.frame.build(source).prepared);
    const list: ElementId = .{ .view = view, .key = list_key };
    window.frame.reveal_row(.{ .list = list, .row = 99, .is_of_new_rows = true });
    first = std.math.maxInt(i64) - 50;
    window.frame.mark(view);
    try expect_equal(.wrong_number, window.frame.build(source).refused.cause);
}

test "scroll: a row after the last one, in rows whose numbers just fit" {
    var window: Window = try .init(0);
    defer window.deinit();
    var first: i64 = std.math.maxInt(i64) - 100;
    const source: Source = .{ .context = &first, .describe = &describe_far };
    window.frame.submit(window.frame.build(source).prepared);
    const list: ElementId = .{ .view = view, .key = list_key };
    window.frame.reveal_row(.{ .list = list, .row = 1_000 });
}
