//! A text area in a window, used with keys as a person would. Each letter is 5 wide and 10 tall,
//! and the area is 50 wide and 30 tall: three rows of ten letters.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const TextArea = elements.TextArea;
const Ui = @import("ui.zig").Ui;
const field_test = @import("field_test.zig");
const key = field_test.key;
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
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .view = page.state.area.view() });
        builder.close();
    }
};

const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    area: core.Entity(TextArea),
    letters: *core.PlainText,

    fn init() !Case {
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
        ui.frame.text_maker = letters.maker();
        var made: TextArea = try .init(allocator, .{
            .bytes_max = 256,
            .text = .{ .size = 10, .line_height = 1 },
            .box = .{ .style = .{ .width = .{ .points = 50 }, .height = .{ .points = 30 } } },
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

    fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    fn run(case: *Case, events: []const platform.Input) !void {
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

    fn type_text(case: *Case, comptime written: []const u8) !void {
        var events: [64]platform.Input = undefined;
        for (written, 0..) |letter, index| {
            events[index] = if (letter == '\n') key("enter") else .{ .key_pressed = .{
                .key = @fromBackingInt(30),
                .text = platform.KeyText.of(&.{letter}).?,
            } };
        }
        try case.run(events[0..written.len]);
    }

    fn editor(case: *const Case) *const elements.Editor {
        return &case.ui.store.read(case.area).?.data.editor;
    }

    fn scrolled(case: *const Case) f64 {
        const id: core.ElementId = .{ .view = case.area.handle, .key = TextArea.box_key };
        return case.ui.frame.tree.scrolls.find(id).?.down.offset;
    }
};

test "area: enter starts a line, ctrl+enter submits, and home and end stay in their line" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("ab\ncd");
    try expect_text("ab\ncd", case.ui.store.read(case.area).?.text());
    try expect_equal(0, case.ui.store.read(case.page).?.state.submitted);
    try case.run(&.{ key("home"), key("shift+end") });
    try expect_text("cd", case.editor().selected());
    try case.run(&.{ key("ctrl+home"), key("ctrl+shift+end") });
    try expect_text("ab\ncd", case.editor().selected());
    try case.run(&.{key("ctrl+enter")});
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

test "area: rows that wrap scroll to show the caret, and the wheel may take it away" {
    var case: Case = try .init();
    defer case.deinit();
    // Ten letters fit in a row, so this is five rows, two more than are seen.
    try case.type_text("aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj");
    try expect_equal(20, case.scrolled());
    try case.run(&.{key("ctrl+home")});
    try expect_equal(0, case.scrolled());
    try case.run(&.{ key("down"), key("down"), key("down") });
    try expect_equal(10, case.scrolled());
    try case.run(&.{
        .{ .pointer_entered = .{ .x = 10, .y = 10 } },
        .{ .scrolled = .{ .x = 0, .y = -40 } },
    });
    try expect_equal(0, case.scrolled());
}

test "area: empty lines at the end are rows too, and the caret is seen on the last one" {
    var case: Case = try .init();
    defer case.deinit();
    try case.type_text("a\n\n\n\n");
    // Five rows, the last one with nothing yet.
    try expect_equal(20, case.scrolled());
}
