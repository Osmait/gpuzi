//! The person of a test: what they do, what they find, and the window as text.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const ImageApp = @import("image_app.zig").ImageApp;
const Person = @import("person.zig").Person;
const TreeOptions = @import("reading_text.zig").TreeOptions;
const Ui = @import("app_ui.zig").Ui;

/// Something of each kind that is told.
const Page = struct {
    const Context = core.Context(Page);

    state: struct { pressed_count: u32 = 0 } = .{},

    /// What the app says when it is painted from here, which is a mistake.
    var painted: ?anyerror = null;

    pub fn press(page: *Page, context: *Context) void {
        page.state.pressed_count += 1;
        context.notify();
    }

    pub fn paint(_: *Page, context: *Context) void {
        _ = context;
        // It answers before it looks at what it needs to paint.
        var app: ImageApp = undefined;
        _ = app.draw(shown.view()) catch |failure| {
            painted = failure;
        };
    }

    var shown: *Ui = undefined;

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column, .grow = 1 } });
        try add(builder, 1, "Press \"me\"", context.on(.press));
        try add(builder, 2, "Paint", context.on(.paint));
        try builder.leaf(.{ .key = 3, .style = .{ .height = .{ .points = 10 } } });
        try builder.say(.{ .role = .slider, .name = "Sound", .value = .{ .now = 0.5 } });
        try builder.leaf(.{ .key = 4, .style = .{ .height = .{ .points = 10 } } });
        try builder.say(.{
            .role = .check_box,
            .name = "Two\nlines",
            .states = .{ .is_checked = true, .is_disabled = true },
        });
        try builder.open(.{ .key = 5 });
        try builder.say(.{ .role = .list, .name = "Things" });
        try builder.leaf(.{ .key = 6, .style = .{ .height = .{ .points = 10 } } });
        try builder.say(.{
            .role = .list_item,
            .name = "One",
            .row = .{ .index = page.state.pressed_count, .count = 9 },
        });
        builder.close();
        builder.close();
    }

    fn add(builder: *core.Builder, key: u64, name: []const u8, handler: core.Handler) !void {
        try builder.leaf(.{
            .key = key,
            .style = .{ .width = .{ .points = 100 }, .height = .{ .points = 20 } },
            .on_click = handler,
        });
        try builder.say(.{ .role = .button, .name = name });
    }
};

fn expect_tree(person: *Person, options: TreeOptions, expected: []const u8) !void {
    var tree: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer tree.deinit();
    try person.write_tree(&tree.writer, options);
    try std.testing.expectEqualStrings(expected, tree.written());
}

test "person: what is in a window is written as text, in the same way each time" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    ui.show(try ui.create(Page, .{}));
    var person: Person = try .init_with(allocator, &ui, .{
        .size = .{ .width = 200, .height = 100 },
    });
    defer person.deinit();
    try std.testing.expect(!person.sees("Nothing"));
    try std.testing.expectError(error.NotSeen, person.clicks("Nothing"));
    try person.clicks("Press \"me\"");
    const expected =
        \\window
        \\  button "Press \"me\""
        \\  button "Paint"
        \\  slider "Sound" value 0.5 of 0 to 1
        \\  check_box "Two\nlines" disabled checked
        \\  list "Things"
        \\    list_item "One" row 2 of 9
        \\
    ;
    for (0..2) |_| try expect_tree(&person, .{}, expected);
    try expect_tree(&person, .{ .has_places = true },
        \\window at 0,0 200x100
        \\  button "Press \"me\"" at 0,0 100x20
        \\  button "Paint" at 0,20 100x20
        \\  slider "Sound" at 0,40 200x10 value 0.5 of 0 to 1
        \\  check_box "Two\nlines" at 0,50 200x10 disabled checked
        \\  list "Things" at 0,60 200x10
        \\    list_item "One" at 0,60 200x10 row 2 of 9
        \\
    );
}

test "person: what an open window shows is not painted into an image" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Page, 1)}, .fonts = null });
    defer ui.deinit(allocator);
    ui.show(try ui.create(Page, .{}));
    Page.shown = &ui;
    Page.painted = null;
    var person: Person = try .init(allocator, &ui);
    defer person.deinit();
    try person.clicks("Paint");
    try std.testing.expectEqual(error.InWindow, Page.painted.?);
    // It can be once the app ended.
    const view = ui.view();
    try std.testing.expect(!view.is_in_window.?(view.context));
}

/// A field that takes the focus from the start.
const Written = struct {
    state: struct { field: core.Entity(elements.TextField) },

    pub fn describe(
        written: *const Written,
        _: *const core.Context(Written),
        builder: *core.Builder,
    ) !void {
        try builder.leaf(.{ .view = written.state.field.view(), .style = .{ .grow = 1 } });
    }
};

test "person: letters of more than one byte are written whole, and there may be many inputs" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{ .of(Written, 1), .of(elements.TextField, 1) },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    const made: elements.TextField = try .init(allocator, .{ .bytes_max = 32, .text = .{} });
    const field = try ui.create(elements.TextField, made);
    ui.show(try ui.create(Written, .{ .state = .{ .field = field } }));
    var person: Person = try .init(allocator, &ui);
    defer person.deinit();
    try person.presses("tab");
    try person.writes("Pe\u{f1}a \u{1f600}");
    var tree: std.Io.Writer.Allocating = .init(allocator);
    defer tree.deinit();
    try person.write_tree(&tree.writer, .{});
    try std.testing.expect(std.mem.find(u8, tree.written(), "Pe\u{f1}a \u{1f600}") != null);
    var moved: [60]platform.Input = undefined;
    for (&moved, 0..) |*input, x| {
        input.* = .{ .pointer_moved = .{ .x = @floatFromInt(x), .y = 1 } };
    }
    moved[0] = .{ .pointer_entered = .{ .x = 0, .y = 1 } };
    try person.does(&moved);
}
