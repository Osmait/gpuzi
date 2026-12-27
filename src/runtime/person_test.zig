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

/// A title and, right below it, a box that cuts a row that went up behind the title.
const Cut = struct {
    const Context = core.Context(Cut);

    state: struct { up: f32, is_covered: bool = false, heard: ?u8 = null },

    pub fn hear(cut: *Cut, _: *Context, which: u64) void {
        cut.state.heard = @intCast(which);
    }

    pub fn describe(cut: *const Cut, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column, .grow = 1 } });
        try add(builder, context, 1, "Title", .{});
        try builder.open(.{ .clips = true, .style = .{ .height = .{ .points = 20 } } });
        try add(builder, context, 2, "Row", .{ .margin = .{ .top = -cut.state.up } });
        builder.close();
        if (cut.state.is_covered) try add(builder, context, 3, "Cover", .{
            .position = .absolute,
            .inset = .{ .top = .{ .points = 20 } },
        });
        builder.close();
    }

    fn add(
        builder: *core.Builder,
        context: *const Context,
        key: u8,
        name: []const u8,
        placed: @FieldType(core.Element, "style"),
    ) !void {
        var style = placed;
        style.shrink = 0;
        style.width = .{ .points = 100 };
        style.height = .{ .points = 20 };
        try builder.leaf(.{ .key = key, .style = style, .on_click = context.on_with(.hear, key) });
        try builder.say(.{ .role = .button, .name = name });
    }
};

test "person: only what is seen of a button is clicked, and nothing else in its place" {
    const allocator = std.testing.allocator;
    const Shown = struct { up: f32, is_covered: bool = false, seen: ?[2]f32 };
    for ([_]Shown{
        .{ .up = 0, .seen = .{ 20, 20 } },
        .{ .up = 12, .seen = .{ 20, 8 } },
        .{ .up = 20, .seen = null },
        .{ .up = 0, .is_covered = true, .seen = .{ 20, 20 } },
    }) |case| {
        var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Cut, 1)}, .fonts = null });
        defer ui.deinit(allocator);
        const cut = try ui.create(Cut, .{
            .state = .{ .up = case.up, .is_covered = case.is_covered },
        });
        ui.show(cut);
        var person: Person = try .init_with(allocator, &ui, .{
            .size = .{ .width = 200, .height = 100 },
        });
        defer person.deinit();
        try person.waits(1);
        const reading = ui.reading(.main).?;
        const row = reading.thing_named("Row").?;
        const part = reading.seen_part(row.node);
        try std.testing.expectEqual(case.seen == null, part == null);
        if (case.seen) |seen| try std.testing.expectEqual(seen, .{ part.?.y, part.?.height });
        // What the row has behind the title is of the title for who points there.
        try std.testing.expectEqual(reading.thing_named("Title"), reading.thing_at(50, 10));
        const can = case.seen != null and !case.is_covered;
        if (can) try person.clicks("Row") else {
            try std.testing.expectError(error.NotSeen, person.clicks("Row"));
        }
        const heard = ui.read(cut).?.state.heard;
        try std.testing.expectEqual(if (can) @as(?u8, 2) else null, heard);
    }
}

/// A list whose chosen row is leaving, and a button with a text that leaves too.
const Fading = struct {
    state: struct {} = .{},

    pub fn describe(
        _: *const Fading,
        context: *const core.Context(Fading),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{});
        try builder.open(.{ .key = 1, .keys = &.{ .takes_focus = true } });
        try builder.say(.{ .role = .list, .name = "Rows" });
        try builder.leaf(.{ .key = 2, .keys = &.{ .is_leaving = true } });
        try builder.say(.{ .role = .list_item, .name = "One", .states = .{ .is_chosen = true } });
        builder.close();
        try builder.open(.{ .key = 3, .on_click = context.on(.press) });
        try builder.leaf(.{ .text = .{ .bytes = "Save", .style = .{ .size = 10 } } });
        try builder.leaf(.{
            .key = 4,
            .keys = &.{ .is_leaving = true },
            .text = .{ .bytes = "all", .style = .{ .size = 10 } },
        });
        builder.close();
        builder.close();
    }

    pub fn press(_: *Fading, _: *core.Context(Fading)) void {}
};

test "person: what is leaving is neither what the person is at nor part of a name" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Fading, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    ui.show(try ui.create(Fading, .{}));
    var person: Person = try .init(allocator, &ui);
    defer person.deinit();
    try person.presses("tab");
    const reading = ui.reading(.main).?;
    const at = reading.attention().?;
    try std.testing.expectEqual(core.Role.list, reading.access(at).role);
    try std.testing.expect(reading.thing_named("Save") != null);
}

/// One button with a name that is longer than what is shown of it anywhere, and one whose name is
/// what is written in it.
const Named = struct {
    const Context = core.Context(Named);

    state: struct {} = .{},

    const long = @as([1023]u8, @splat('a')) ++ "\u{f1}" ++ "b";

    pub fn describe(_: *const Named, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column, .grow = 1 } });
        try builder.leaf(.{ .key = 1, .style = .{ .height = .{ .points = 20 } } });
        try builder.say(.{ .role = .button, .name = long });
        try builder.open(.{ .key = 2 });
        try builder.say(.{ .role = .button });
        for ([_][]const u8{ "Save", "", "it all" }) |bytes| {
            try builder.leaf(.{ .text = .{ .bytes = bytes, .style = .{} } });
        }
        builder.close();
        builder.close();
    }
};

test "person: a thing is found by its whole name, however long, and by no part of it" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Named, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    ui.show(try ui.create(Named, .{}));
    var person: Person = try .init(allocator, &ui);
    defer person.deinit();
    for ([_][]const u8{ Named.long, "Save it all" }) |name| {
        try std.testing.expect(person.sees(name));
    }
    const others = [_][]const u8{
        Named.long[0..1023], Named.long[0..1025], Named.long ++ "b",
        "Save",              "Save it",           "Save it all ",
        "Saveit all",        "Save  it all",
    };
    for (others) |name| try std.testing.expect(!person.sees(name));
}

/// A text, and a button over it.
const Under = struct {
    const Context = core.Context(Under);

    state: struct { is_covered: bool, is_pressed: bool = false },

    pub fn press(under: *Under, _: *Context) void {
        under.state.is_pressed = true;
    }

    pub fn describe(under: *const Under, context: *const Context, builder: *core.Builder) !void {
        const width = 100;
        const height = 20;
        try builder.open(.{ .style = .{ .direction = .column, .align_items = .start } });
        try builder.leaf(.{ .style = .{
            .width = .{ .points = width },
            .height = .{ .points = height },
        } });
        try builder.say(.{ .role = .label, .name = "Total" });
        if (under.state.is_covered) {
            try builder.leaf(.{
                .style = .{
                    .position = .absolute,
                    .inset = .{ .left = .{ .points = 0 }, .top = .{ .points = 0 } },
                    .width = .{ .points = width },
                    .height = .{ .points = height },
                },
                .on_click = context.on(.press),
            });
            try builder.say(.{ .role = .button, .name = "Delete" });
        }
        builder.close();
    }
};

test "person: what does not hear clicks is not clicked either when something covers it" {
    const allocator = std.testing.allocator;
    for ([_]bool{ false, true }) |is_covered| {
        var ui: Ui = try .init(allocator, .{ .entities = &.{.of(Under, 1)}, .fonts = null });
        defer ui.deinit(allocator);
        const under = try ui.create(Under, .{ .state = .{ .is_covered = is_covered } });
        ui.show(under);
        var person: Person = try .init(allocator, &ui);
        defer person.deinit();
        try person.waits(1);
        if (is_covered) {
            try std.testing.expectError(error.NotSeen, person.clicks("Total"));
        } else try person.clicks("Total");
        try std.testing.expect(!ui.read(under).?.state.is_pressed);
    }
}
