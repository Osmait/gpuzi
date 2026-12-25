//! The window as a list of what a screen reader would find, one thing in each line.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const platform = @import("platform");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const theme: elements.Theme = .{ .text = .{ .size = 10, .line_height = 1 } };

pub const Page = struct {
    const Context = core.Context(Page);

    state: struct {
        button: core.Entity(elements.Button),
        check_box: core.Entity(elements.CheckBox),
        radio: core.Entity(elements.RadioGroup),
        slider: core.Entity(elements.Slider),
        select: core.Entity(elements.Select),
        field: core.Entity(elements.TextField),
        secret: core.Entity(elements.TextField),
        clicked: u32 = 0,
    },

    pub fn clicked(page: *Page, _: *Context) void {
        page.state.clicked += 1;
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{ .text = .{ .bytes = "Settings" } });
        try builder.say(.{ .role = .heading });
        // A box that says nothing is not there, and what is inside of it is.
        try builder.open(.{ .style = .{ .direction = .row } });
        try builder.leaf(.{ .view = page.state.button.view() });
        try builder.leaf(.{ .view = page.state.check_box.view() });
        builder.close();
        // Clicked and with two texts, so it is a button with both.
        try builder.open(.{ .key = 5, .on_click = context.on(.clicked) });
        try builder.leaf(.{ .text = .{ .bytes = "Two" } });
        try builder.leaf(.{ .text = .{ .bytes = "words" } });
        // It is used by itself, so it is not a part of the name of what it is in.
        const click = context.on(.clicked);
        try builder.leaf(.{ .key = 6, .on_click = click, .text = .{ .bytes = "X" } });
        builder.close();
        try builder.leaf(.{ .view = page.state.radio.view() });
        try builder.leaf(.{ .view = page.state.slider.view() });
        try builder.leaf(.{ .view = page.state.select.view() });
        try builder.leaf(.{ .view = page.state.field.view() });
        try builder.leaf(.{ .view = page.state.secret.view() });
        const rows = try builder.open_rows(
            .{ .key = 9, .style = .{ .height = .{ .points = 20 }, .width = .{ .points = 50 } } },
            .{ .count = 1_000, .row_height = 10 },
        );
        try builder.say(.{ .role = .list, .name = "Files" });
        for (rows.first..rows.end) |row| {
            const file: core.Text = .{ .bytes = "file", .style = theme.text };
            try builder.leaf(.{ .key = 1 + row, .text = file });
            try builder.say(.{
                .role = .list_item,
                .row = .{ .index = @intCast(row), .count = 1_000 },
            });
        }
        builder.close();
        builder.close();
    }
};

pub const Case = struct {
    ui: Ui,
    app: HeadlessApp,
    page: core.Entity(Page),
    letters: *core.PlainText,

    pub fn init() !Case {
        const allocator = std.testing.allocator;
        var ui: Ui = try .init(allocator, .{
            .entities = &.{
                .of(Page, 1),
                .of(elements.Button, 1),
                .of(elements.CheckBox, 1),
                .of(elements.RadioGroup, 1),
                .of(elements.Slider, 1),
                .of(elements.Select, 1),
                .of(elements.SelectList, 1),
                .of(elements.TextField, 2),
            },
            .limits = .{ .nodes = 128, .text_size = 1024, .glyphs = 1024, .keys = 16 },
            .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        });
        errdefer ui.deinit(allocator);
        const letters = try allocator.create(core.PlainText);
        errdefer allocator.destroy(letters);
        letters.* = .{};
        ui.frame_of(.main).text_maker = letters.maker();
        const store = &ui.store;
        const page = try store.create(Page, .{ .state = .{
            .button = try store.create(elements.Button, .{
                .state = .{ .is_enabled = false },
                .data = .{ .label = "Save", .theme = theme },
            }),
            .check_box = try store.create(elements.CheckBox, .{
                .state = .{ .is_on = true },
                .data = .{ .label = "Copies", .theme = theme },
            }),
            .radio = try store.create(elements.RadioGroup, .{
                .state = .{ .chosen = 1 },
                .data = .{ .options = &.{ "Small", "Large" }, .theme = theme },
            }),
            .slider = try store.create(elements.Slider, .{
                .state = .{ .value = 3, .max = 10 },
                .data = .{ .name = "Volume", .theme = theme },
            }),
            .select = try store.create(elements.Select, .{ .data = .{
                .options = &.{ "Red", "Blue" },
                .name = "Color",
                .theme = theme,
            } }),
            .field = try field_of(store, .{ .placeholder = "Search" }),
            .secret = try field_of(store, .{ .name = "Password", .is_private = true }),
        } });
        ui.show(page);
        const app: HeadlessApp = try .init(allocator, .{
            .size = .{ .width = 200, .height = 400 },
        });
        return .{ .ui = ui, .app = app, .page = page, .letters = letters };
    }

    fn field_of(
        store: *core.Store,
        given: elements.TextField.Options,
    ) !core.Entity(elements.TextField) {
        var options = given;
        options.bytes_max = 64;
        options.text = theme.text;
        options.box = .{ .style = .{
            .width = .{ .points = 60 },
            .height = .{ .points = 10 },
        } };
        return store.create(elements.TextField, try .init(std.testing.allocator, options));
    }

    pub fn deinit(case: *Case) void {
        const allocator = std.testing.allocator;
        case.app.deinit(allocator);
        case.ui.deinit(allocator);
        allocator.destroy(case.letters);
    }

    pub fn run(case: *Case, events: []const platform.Input) !void {
        var script: [64]platform.Moment = undefined;
        const start_ns = case.app.queue.time_last_ns + std.time.ns_per_s;
        for (&script, 1..) |*moment, number| {
            moment.* = .{ .time_ns = start_ns + number * std.time.ns_per_ms };
        }
        script[1].event = .{ .input = .focus_gained };
        for (events, 0..) |input, index| {
            script[2 + 3 * index].event = .{ .input = input };
            if (input != .key_pressed) continue;
            const released: platform.Input = .{ .key_released = input.key_pressed.key };
            script[3 + 3 * index].event = .{ .input = released };
        }
        try case.app.run(case.ui.view(), script[0 .. 5 + 3 * events.len]);
    }

    fn expect_heard(case: *Case, wanted: []const u8) !void {
        const reading = case.ui.read(.main).?;
        try expect(reading.is_whole);
        var buffer: [4096]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        try write_thing(&writer, &reading, reading.window());
        try std.testing.expectEqualStrings(wanted, writer.buffered());
    }
};

const depth_max = 8;

/// The thing, and those inside of it, each one deeper.
pub fn write_thing(
    writer: *std.Io.Writer,
    reading: *const core.Reading,
    first: core.Thing,
) !void {
    var levels: [depth_max]@TypeOf(reading.children(first)) = undefined;
    try write_line(writer, reading, first, 0);
    levels[0] = reading.children(first);
    var depth: usize = 1;
    while (depth > 0) {
        const thing = levels[depth - 1].next() orelse {
            depth -= 1;
            continue;
        };
        // The rows that are ready for the next step of the wheel.
        const access = reading.access(thing);
        if (access.role == .list_item and !access.states.is_seen) continue;
        // Whoever holds it is the one that says so.
        const outer = reading.parent(thing).?;
        try expect_equal(levels[depth - 1].walk.root, outer.node);
        try write_line(writer, reading, thing, depth);
        levels[depth] = reading.children(thing);
        depth += 1;
    }
}

fn write_line(
    writer: *std.Io.Writer,
    reading: *const core.Reading,
    thing: core.Thing,
    depth: usize,
) !void {
    const access = reading.access(thing);
    var room: [32]u8 = undefined;
    try writer.splatByteAll(' ', depth * 2);
    try writer.print("{t} \"{s}\"", .{ access.role, reading.name(thing, &room) });
    const states = .{
        "is_disabled", "is_checked", "is_chosen", "is_open", "is_modal", "has_focus",
    };
    inline for (states) |name| {
        if (@field(access.states, name)) try writer.writeAll(" " ++ name);
    }
    if (!access.states.is_seen) try writer.writeAll(" unseen");
    if (access.value) |value| try writer.print(" {d} of {d}", .{ value.now, value.max });
    if (access.row) |row| try writer.print(" row {d}", .{row.index});
    if (access.role == .combo_box) try writer.print(" [{s}]", .{reading.texts(thing, &room)});
    if (reading.written(thing)) |written| try writer.print(" [{s}]", .{written.bytes});
    try writer.writeAll("\n");
}

/// Everything but the list of files.
fn controls_heard(comptime check_box: []const u8, comptime combo_box: []const u8) []const u8 {
    return "window \"\"\n" ++
        "  heading \"Settings\"\n" ++
        "  button \"Save\" is_disabled\n" ++
        "  check_box \"Copies\"" ++ check_box ++ "\n" ++
        "  button \"Two words\"\n" ++
        "    button \"X\"\n" ++
        "  radio_group \"\"\n" ++
        "    radio_button \"Small\"\n" ++
        "    radio_button \"Large\" is_checked\n" ++
        "  slider \"Volume\" 3 of 10\n" ++
        "  combo_box \"Color\"" ++ combo_box ++ "\n" ++
        "  text_field \"Search\" []\n" ++
        "  text_field \"Password\"\n";
}

test "reading: every control says its role, its name and its state" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{key("tab")});
    const files_heard =
        \\  list "Files"
        \\    list_item "file" row 0
        \\    list_item "file" row 1
        \\
    ;
    const closed = comptime controls_heard(" is_checked has_focus", " [Red]");
    try case.expect_heard(closed ++ files_heard);
    // Turned over, and then the list of the select open with its second option.
    try case.run(&.{ key("space"), key("tab"), key("tab"), key("tab"), key("enter"), key("down") });
    const opened = " is_open has_focus [Red]\n" ++
        "    list \"\"\n" ++
        "      list_item \"Red\" row 0\n" ++
        "      list_item \"Blue\" is_chosen row 1";
    try case.expect_heard(comptime controls_heard("", opened) ++ files_heard);
}

/// The first one inside, however deep, with this role and this name.
fn find(reading: *const core.Reading, role: core.Role, name: []const u8) ?core.Thing {
    var levels: [depth_max]@TypeOf(reading.children(reading.window())) = undefined;
    levels[0] = reading.children(reading.window());
    var depth: usize = 1;
    while (depth > 0) {
        const thing = levels[depth - 1].next() orelse {
            depth -= 1;
            continue;
        };
        var room: [32]u8 = undefined;
        const is_named = std.mem.eql(u8, name, reading.name(thing, &room));
        if (is_named and reading.access(thing).role == role) return thing;
        levels[depth] = reading.children(thing);
        depth += 1;
    }
    return null;
}

test "reading: a thing is clicked, and keeps its identity in the next frames" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{});
    var reading = case.ui.read(.main).?;
    const words = find(&reading, .button, "Two words").?;
    const large = find(&reading, .radio_button, "Large").?;
    const small = find(&reading, .radio_button, "Small").?;
    try expect_equal(null, reading.click(find(&reading, .button, "Save").?));
    _ = case.ui.store.dispatch(reading.click(words).?);
    try expect_equal(1, case.ui.store.read(case.page).?.state.clicked);
    _ = case.ui.store.dispatch(reading.click(small).?);
    // What is about to change is not read by halves.
    try expect_equal(null, case.ui.read(.main));
    try case.run(&.{});
    reading = case.ui.read(.main).?;
    try expect(reading.has(words));
    try expect(reading.access(small).states.is_checked);
    try expect(!reading.access(large).states.is_checked);
    try expect(!reading.has(.{ .node = small.node, .made = small.made + 1 }));
    try expect(!reading.has(.{ .node = std.math.maxInt(u32), .made = 1 }));
}

fn letter(comptime written: []const u8) platform.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(30),
        .text = platform.KeyText.of(written).?,
    } };
}

test "reading: what is written, with its caret, and nothing of a secret" {
    var case: Case = try .init();
    defer case.deinit();
    const field = case.ui.store.read(case.page).?.state.field;
    const secret = case.ui.store.read(case.page).?.state.secret;
    case.ui.frame_of(.main).ask_focus(.{ .view = field.view(), .key = 1 });
    try case.run(&.{ letter("a"), letter("b"), key("left") });
    var reading = case.ui.read(.main).?;
    const written = reading.written(find(&reading, .text_field, "Search").?).?;
    try std.testing.expectEqualStrings("ab", written.bytes);
    try expect_equal(1, written.caret);
    try expect(reading.access(find(&reading, .text_field, "Search").?).states.has_focus);
    case.ui.frame_of(.main).ask_focus(.{ .view = secret.view(), .key = 1 });
    try case.run(&.{letter("c")});
    reading = case.ui.read(.main).?;
    const hidden = find(&reading, .text_field, "Password").?;
    try expect_equal(null, reading.written(hidden));
    var room: [32]u8 = undefined;
    try expect_equal(0, reading.texts(hidden, &room).len);
}

test "reading: the rows are the ones that are seen, also after a small step of the wheel" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{});
    const id: core.ElementId = .{ .view = case.page.view(), .key = 9 };
    for ([_]f32{ 5, 90, 3_000, 40_000 }) |step| {
        const list = case.ui.frame_of(.main).bounds(id).?;
        try case.run(&.{
            .{ .pointer_entered = .{ .x = list.x + 5, .y = list.y + 5 } },
            .{ .scrolled = .{ .x = 0, .y = step } },
        });
        const reading = case.ui.read(.main).?;
        try expect(reading.is_whole);
        const offset = case.ui.frame_of(.main).tree.scrolls.find(id).?.down.offset;
        const first: u32 = @intFromFloat(offset / 10);
        var rows = reading.children(find(&reading, .list, "Files").?);
        const seen = while (rows.next()) |row| {
            if (reading.access(row).states.is_seen) break reading.access(row).row.?.index;
        } else return error.NoRowSeen;
        try expect_equal(first, seen);
    }
}

test "reading: without room for all that is said, it reads what fits, and the window goes on" {
    var case: Case = try .init();
    defer case.deinit();
    try case.run(&.{});
    const builder = &case.ui.frame_of(.main).update.builder;
    const said = builder.said;
    defer builder.said = said;
    builder.said = said[0..3];
    const reading = case.ui.read(.main).?;
    try expect(!reading.is_whole);
    try expect(find(&reading, .heading, "Settings") != null);
    try expect(find(&reading, .list, "Files") != null);
    try expect_equal(null, find(&reading, .slider, "Volume"));
    try case.run(&.{key("tab")});
    try expect(case.app.shown().len > 0);
}

/// Counts how many times it is described.
const Counted = struct {
    const Context = core.Context(Counted);

    state: struct {} = .{},
    data: struct { described: *u32 },

    pub fn describe(it: *const Counted, _: *const Context, builder: *core.Builder) !void {
        it.data.described.* += 1;
        try builder.leaf(.{ .text = .{ .bytes = "one" } });
    }

    /// The number is of the test.
    pub fn deinit(_: *Counted) void {}
};

test "reading: a window is described once for all that is asked until something may change" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Counted, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    var count: u32 = 0;
    const view = try ui.store.create(Counted, .{ .data = .{ .described = &count } });
    ui.show(view);
    var app: HeadlessApp = try .init(allocator, .{});
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = 1 }});
    count = 0;
    for (0..3) |_| {
        const reading = ui.read(.main).?;
        try expect(reading.element(reading.window().node) != null);
    }
    try expect_equal(1, count);
    // What it said may be gone, also when nobody was told that it changed.
    ui.store.lease(view).?.release();
    _ = ui.read(.main).?;
    try expect_equal(2, count);
    // After the next frame it is another one.
    ui.store.notify(view);
    try expect_equal(null, ui.read(.main));
    try expect(ui.lay_out(.main));
    count = 0;
    _ = ui.read(.main).?;
    _ = ui.read(.main).?;
    try expect_equal(1, count);
}
