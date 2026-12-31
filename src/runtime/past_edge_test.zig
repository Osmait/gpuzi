//! The button goes down in a text that is longer than what is seen of it, and the pointer waits out
//! of its box. Each letter is 5 wide and 10 tall.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const platform = @import("platform");
const AreaCase = @import("area_test.zig").Case;
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const is_mac = @import("builtin").os.tag.isDarwin();
const text_start = if (is_mac) key("super+up") else key("ctrl+home");

/// The button goes down at one place and the pointer goes to another one, and stays there still for
/// so many times 50 ms.
fn hold(
    ui: *Ui,
    app: *HeadlessApp,
    from: platform.Point,
    to: platform.Point,
    turns: u32,
) !void {
    var script: [96]platform.Moment = undefined;
    var time_ns = app.queue.time_last_ns + std.time.ns_per_s;
    const start = [_]platform.Input{
        .focus_gained,
        .{ .pointer_entered = from },
        .{ .button_pressed = .left },
        .{ .pointer_moved = to },
    };
    for (start, script[0..start.len]) |input, *moment| {
        time_ns += std.time.ns_per_ms;
        moment.* = .{ .time_ns = time_ns, .event = .{ .input = input } };
    }
    for (script[start.len..][0..turns]) |*moment| {
        time_ns += 50 * std.time.ns_per_ms;
        moment.* = .{ .time_ns = time_ns };
    }
    try app.run(ui.view(), script[0 .. start.len + turns]);
}

test "past the edge: an area goes on while the pointer waits below or above it" {
    var case: AreaCase = try .init();
    defer case.deinit();
    // 20 lines, and three are seen.
    try case.type_text("a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no\np\nq\nr\ns\nt");
    const top: platform.Point = .{ .x = 0, .y = 5 };
    const below: platform.Point = .{ .x = 45, .y = 50 };
    try case.run(&.{text_start});
    try hold(&case.ui, &case.app, top, below, 1);
    // Nothing yet but what is seen.
    try expect_equal(5, case.editor().cursor);
    try expect(case.scrolled() <= 10);
    try case.run(&.{text_start});
    try hold(&case.ui, &case.app, top, below, 8);
    const some = case.editor().cursor;
    try expect(some > 9 and some < 39);
    try case.run(&.{text_start});
    try hold(&case.ui, &case.app, top, below, 60);
    try expect_equal(39, case.editor().selected().len);
    try expect_equal(170, case.scrolled());
    // Nobody wakes up any more for it.
    try expect_equal(null, case.ui.gesture.turning);

    // From the last line, up to the first one.
    try hold(&case.ui, &case.app, .{ .x = 45, .y = 25 }, .{ .x = 0, .y = -20 }, 60);
    try expect_equal(39, case.editor().selected().len);
    try expect_equal(0, case.scrolled());
}

test "past the edge: the further the pointer is the faster it goes, and letting it go stops it" {
    var cursors: [2]u32 = undefined;
    for ([_]f32{ 34, 58 }, &cursors) |y, *cursor| {
        var case: AreaCase = try .init();
        defer case.deinit();
        try case.type_text("a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no\np\nq\nr\ns\nt");
        try case.run(&.{text_start});
        try hold(&case.ui, &case.app, .{ .x = 0, .y = 5 }, .{ .x = 45, .y = y }, 10);
        cursor.* = case.editor().cursor;
        try expect(case.ui.gesture.turning != null);
        case.ui.gesture.let_go(&case.ui, &.{});
        try expect_equal(null, case.ui.gesture.turning);
    }
    try expect(cursors[1] > cursors[0]);
}

const lines: []const u8 = @ptrCast(&@as([20][4]u8, @splat("one\n".*)));

/// A message that is only read, between two boxes, in a page of 50 by 30 that scrolls.
const Page = struct {
    const Context = core.Context(Page);
    const page_key = 1;

    state: struct { selection: elements.TextSelection = .{} } = .{},

    pub fn point(page: *Page, context: *Context, pointed: core.Pointed) void {
        page.state.selection.point(pointed, lines);
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.open(.{
            .key = page_key,
            .style = .{ .width = .{ .points = 50 }, .height = .{ .points = 30 } },
            .scroll = &.{},
        });
        const box: core.Element = .{ .style = .{ .height = .{ .points = 40 }, .shrink = 0 } };
        try builder.leaf(box);
        const marks = page.state.selection.marks(0, lines, .{ .red = 1, .green = 2, .blue = 3 });
        try builder.leaf(.{
            .key = 2,
            .style = .{ .shrink = 0 },
            .keys = &.{ .on_point = context.on_point(.point, 0) },
            .text = .{
                .bytes = lines,
                .style = .{ .size = 10, .line_height = 1 },
                .marks = &marks,
            },
        });
        try builder.leaf(box);
        builder.close();
        builder.close();
    }
};

test "past the edge: a text that is only read goes on up to its end, and no further" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .limits = .{ .nodes = 8, .text_size = 256, .glyphs = 256, .keys = 4, .scrolls = 2 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = @import("test_fonts").latin }} },
    });
    defer ui.deinit(allocator);
    var letters: core.PlainText = .{};
    ui.frame_of(.main).text_maker = letters.maker();
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    ui.store.scroll_to(page, Page.page_key, .{ 0, 40 });
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 60 } });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{ .{ .time_ns = 20_000_000 }, .{ .time_ns = 40_000_000 } });

    try hold(&ui, &app, .{ .x = 0, .y = 5 }, .{ .x = 45, .y = 50 }, 60);
    const selection = &ui.store.read(page).?.state.selection;
    try expect_equal(0, selection.anchor);
    try expect_equal(lines.len, selection.cursor);
    // Its last line is at the bottom. The box below it is not seen.
    const id: core.ElementId = .{ .view = page.handle, .key = Page.page_key };
    const entry = ui.frame_of(.main).tree.scrolls.find(id).?;
    try expect(entry.down.offset >= 40 + 170 and entry.down.offset <= 40 + 210 - 30);
    try expect_equal(null, ui.gesture.turning);
}

/// A line that an app writes in by itself, with the marks that it says.
const Marked = struct {
    const Context = core.Context(Marked);

    state: struct { marks: core.Text.Marks = .{}, told: ?u32 = null } = .{},

    pub fn point(page: *Marked, _: *Context, pointed: core.Pointed) void {
        page.state.told = pointed.offset;
    }

    pub fn describe(page: *const Marked, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .key = 1, .style = .{ .align_self = .start }, .keys = &.{
            .on_point = context.on_point(.point, 0),
        }, .text = .{
            .bytes = marked_text,
            .style = .{ .size = 10, .line_height = 1 },
            .marks = &page.state.marks,
        } });
        try builder.say(.{ .role = .text_field });
        builder.close();
    }
};
const marked_text = "abcdefgh";

test "marks of an app: a press and a reader get a place of the text, whatever they say" {
    const allocator = std.testing.allocator;
    const most = std.math.maxInt(u32);
    const color: @FieldType(core.Text.Caret, "color") = .{ .red = 1, .green = 2, .blue = 3 };
    for ([_][2]u32{
        .{ 2, 4 }, .{ 4, 2 }, .{ 8, 0 }, .{ 0, 99 }, .{ 99, 0 }, .{ 99, 98 }, .{ 1, most },
    }) |range| {
        var ui: Ui = try .init(allocator, .{
            .entities = &.{.of(Marked, 1)},
            .fonts = .{ .families = &.{
                .{ .name = "sans", .bytes = @import("test_fonts").latin },
            } },
        });
        defer ui.deinit(allocator);
        var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 200, .height = 100 } });
        defer app.deinit(allocator);
        const said: core.Text.Selection = .{ .start = range[0], .end = range[1], .color = color };
        const page = try ui.store.create(Marked, .{ .state = .{ .marks = .{
            .caret = .{ .offset = range[1], .color = color },
            .selection = said,
            .underline = said,
        } } });
        ui.show(page);
        try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
        const reading = ui.read(.main).?;
        var things = reading.things();
        const written = while (things.next()) |thing| {
            if (reading.written(thing)) |written| break written;
        } else return error.NoField;
        try expect_equal(@min(range[1], marked_text.len), written.caret);
        try expect_equal(@min(range[0], marked_text.len), written.selection.?.start);
        try expect_equal(@min(range[1], marked_text.len), written.selection.?.end);
        try app.run(ui.view(), &.{
            .{ .time_ns = 3, .event = .{ .input = .{ .pointer_entered = .{ .x = 30, .y = 5 } } } },
            .{ .time_ns = 4, .event = .{ .input = .{ .button_pressed = .left } } },
            .{ .time_ns = 5 },
        });
        try expect(ui.store.read(page).?.state.told.? <= marked_text.len);
    }
}

test "asked by an app: no number is no place to scroll to, and rows are counted from inside" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Page, 1), .of(Marked, 1) },
        .limits = .{ .nodes = 8, .text_size = 256, .glyphs = 256, .keys = 4, .scrolls = 2 },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = @import("test_fonts").latin }} },
    });
    defer ui.deinit(allocator);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 100, .height = 60 } });
    defer app.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    const id: core.ElementId = .{ .view = page.handle, .key = Page.page_key };
    // As the center of a canvas that has no size yet.
    const nothing = std.math.nan(f64);
    for ([_][2]f64{
        .{ 0, 40 }, .{ 0, nothing }, .{ nothing, 7 }, .{ 0, std.math.inf(f64) },
    }, 0..) |place, turn| {
        ui.store.scroll_to(page, Page.page_key, place);
        try app.run(ui.view(), &.{ .{ .time_ns = 10 * turn + 1 }, .{ .time_ns = 10 * turn + 2 } });
        try expect_equal(40, ui.frame_of(.main).tree.scrolls.find(id).?.distance().?[1]);
    }

    const marked = try ui.store.create(Marked, .{});
    ui.show(marked);
    try app.run(ui.view(), &.{ .{ .time_ns = 100 }, .{ .time_ns = 101 } });
    ui.store.move_rows(marked, 1, .{
        .to = .end,
        .extends = false,
        .from = 99,
        .bytes = marked_text,
    });
    _ = ui.look();
    try expect_equal(marked_text.len, ui.store.read(marked).?.state.told.?);
}
