//! The page of `reading_test.zig` as VoiceOver finds it, by asking its objects as AppKit does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const stdx = @import("stdx");
const files = @import("test_fonts");
const Case = @import("reading_test.zig").Case;
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const key = @import("field_test.zig").key;
const Seen = @import("atspi/answers.zig").Seen;
const VoiceOver = @import("voice_over.zig").VoiceOver;
const objc = stdx.objc;
const send = objc.send;
const Id = objc.Id;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;
const expect_text = std.testing.expectEqualStrings;

const Range = extern struct { location: u64, length: u64 };

/// The window and the queue in one.
const Desk = struct {
    case: Case,
    over: VoiceOver,
    asked: ?platform.Asked = null,
    view: Id,

    fn init(desk: *Desk) !void {
        desk.* = .{
            .case = try .init(),
            .over = try .init(std.testing.allocator, .{ .windows = 1, .nodes = 128 }),
            .view = objc.new("NSObject"),
        };
        try desk.case.run(&.{});
        desk.over.start(.{
            .context = desk,
            .see = &see,
            .desktop = desk,
            .ask = &ask,
        });
    }

    fn deinit(desk: *Desk) void {
        desk.over.deinit(std.testing.allocator);
        objc.release(desk.view);
        desk.case.deinit();
    }

    fn see(context: *anyopaque, window: stdx.WindowIndex) ?Seen {
        const desk: *Desk = @ptrCast(@alignCast(context));
        if (window != .main) return null;
        const ui = &desk.case.ui;
        const reading = ui.read(.main) orelse laid_out: {
            if (!ui.lay_out(.main)) return null;
            break :laid_out ui.read(.main) orelse return null;
        };
        return .{ .reading = reading, .title = "Page" };
    }

    fn ask(context: *anyopaque, asked: platform.Asked) void {
        const desk: *Desk = @ptrCast(@alignCast(context));
        desk.asked = asked;
    }

    fn inside(desk: *Desk) Id {
        const hearing = desk.over.hearing();
        return hearing.children(hearing.context, .main, desk.view);
    }

    /// The one with this role and this name, among those of the window.
    fn find(desk: *Desk, role: []const u8, name: []const u8) !Id {
        const list = desk.inside();
        for (0..send(usize, list, "count", .{})) |index| {
            const object = send(Id, list, "objectAtIndex:", .{index});
            if (!std.mem.eql(u8, text_in(object, "accessibilityRole"), role)) continue;
            if (std.mem.eql(u8, text_in(object, "accessibilityLabel"), name)) return object;
        }
        std.debug.print("voice over: no {s} \"{s}\"\n", .{ role, name });
        return error.NotFound;
    }

    /// Where a control of the window is in it.
    fn place_of(desk: *Desk, name: []const u8) !@import("scene").Rect {
        const reading = &(see(desk, .main) orelse return error.NotSeen).reading;
        var children = reading.children(reading.window());
        var room: [64]u8 = undefined;
        while (children.next()) |child| {
            if (std.mem.eql(u8, reading.name(child, &room), name)) return reading.bounds(child);
        }
        return error.NotFound;
    }

    /// What was asked for is done, as the loop does it.
    fn do(desk: *Desk) !void {
        const asked = desk.asked.?;
        desk.asked = null;
        const start_ns = desk.case.app.queue.time_last_ns;
        const script = [_]platform.Moment{
            // The first frame, because a window that is not shown is not read.
            .{ .time_ns = start_ns + std.time.ns_per_s },
            .{ .time_ns = start_ns + 2 * std.time.ns_per_s, .event = .{ .asked = asked } },
            .{ .time_ns = start_ns + 3 * std.time.ns_per_s },
        };
        try desk.case.app.run(desk.case.ui.view(), &script);
    }
};

fn text_in(object: Id, comptime name: [:0]const u8) []const u8 {
    return objc.bytes_of(send(Id, object, name, .{}));
}

fn number_in(object: Id, comptime name: [:0]const u8) f64 {
    return send(f64, send(Id, object, name, .{}), "doubleValue", .{});
}

fn says(object: Id, comptime name: [:0]const u8) bool {
    return objc.is_yes(send(objc.Bool, object, name, .{}));
}

fn is_offered(object: Id, comptime name: [:0]const u8) bool {
    const allowed = "isAccessibilitySelectorAllowed:";
    return objc.is_yes(send(objc.Bool, object, allowed, .{objc.selector(name)}));
}

test "voice over: each control is an object with its role, its name and its value" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    _ = try desk.find("AXHeading", "Settings");
    const save = try desk.find("AXButton", "Save");
    try expect(!says(save, "isAccessibilityEnabled"));
    try expect(!is_offered(save, "accessibilityPerformPress"));
    const copies = try desk.find("AXCheckBox", "Copies");
    try expect_equal(1, number_in(copies, "accessibilityValue"));
    try expect(is_offered(copies, "accessibilityPerformPress"));
    try expect(!is_offered(copies, "accessibilitySelectedTextRange"));
    // The same thing is the same object, and its inside is too.
    try expect_equal(copies, try desk.find("AXCheckBox", "Copies"));
    const group = try desk.find("AXRadioGroup", "");
    const options = send(Id, group, "accessibilityChildren", .{});
    try expect_equal(2, send(usize, options, "count", .{}));
    const large = send(Id, options, "objectAtIndex:", .{@as(usize, 1)});
    try expect_text("Large", text_in(large, "accessibilityLabel"));
    try expect_equal(group, send(Id, large, "accessibilityParent", .{}));
    const color = try desk.find("AXPopUpButton", "Color");
    try expect_text("Red", text_in(color, "accessibilityValue"));
    // One of the texts that are only read, and nothing of a secret.
    const secret = try desk.find("AXTextField", "Password");
    try expect_text("AXSecureTextField", text_in(secret, "accessibilitySubrole"));
    try expect_equal(null, send(Id, secret, "accessibilityValue", .{}));
    const search = try desk.find("AXTextField", "Search");
    try expect_text("Search", text_in(search, "accessibilityPlaceholderValue"));
    const list = send(Id, try desk.find("AXList", "Files"), "accessibilityChildren", .{});
    try expect(send(usize, list, "count", .{}) >= 2);
}

test "voice over: what it asks for is done, and only what can be" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const ui = &desk.case.ui;
    const state = ui.store.read(desk.case.page).?.state;
    const save = try desk.find("AXButton", "Save");
    try expect(!says(save, "accessibilityPerformPress"));
    try expect_equal(null, desk.asked);
    const copies = try desk.find("AXCheckBox", "Copies");
    try expect(says(copies, "accessibilityPerformPress"));
    try desk.do();
    try expect(!ui.store.read(state.check_box).?.state.is_on);
    try expect_equal(0, number_in(copies, "accessibilityValue"));

    const volume = try desk.find("AXSlider", "Volume");
    try expect_equal(3, number_in(volume, "accessibilityValue"));
    try expect_equal(10, number_in(volume, "accessibilityMaxValue"));
    const wanted = send(Id, objc.class("NSNumber"), "numberWithDouble:", .{@as(f64, 7)});
    send(void, volume, "setAccessibilityValue:", .{wanted});
    try desk.do();
    try expect_equal(7, ui.store.read(state.slider).?.state.value);
    try expect(says(volume, "accessibilityPerformDecrement"));
    try desk.do();
    try std.testing.expectApproxEqAbs(6.9, number_in(volume, "accessibilityValue"), 0.001);
    const words = objc.string("loud");
    send(void, volume, "setAccessibilityValue:", .{words});
    try expect_equal(null, desk.asked);
}

test "voice over: what is written in a field is counted as the system does" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const field = try desk.find("AXTextField", "Search");
    send(void, field, "setAccessibilityFocused:", .{objc.bool_of(true)});
    try desk.do();
    try expect(says(field, "isAccessibilityFocused"));
    const hearing = desk.over.hearing();
    try expect_equal(field, hearing.focused(hearing.context, .main, desk.view));
    try desk.case.run(&.{ typed("a"), typed("ñ"), typed("b") });
    try expect_text("añb", text_in(field, "accessibilityValue"));
    try expect_equal(3, send(isize, field, "accessibilityNumberOfCharacters", .{}));
    try expect_equal(
        Range{ .location = 3, .length = 0 },
        send(Range, field, "accessibilitySelectedTextRange", .{}),
    );
    const middle: Range = .{ .location = 1, .length = 2 };
    const piece = send(Id, field, "accessibilityStringForRange:", .{middle});
    try expect_text("ñb", objc.bytes_of(piece));
    send(void, field, "setAccessibilitySelectedTextRange:", .{middle});
    try desk.do();
    try expect_text("ñb", text_in(field, "accessibilitySelectedText"));
    // More than there is becomes the end, and nothing goes out of the text.
    const far: Range = .{ .location = 9, .length = std.math.maxInt(i64) };
    try expect_text("", objc.bytes_of(send(Id, field, "accessibilityStringForRange:", .{far})));
    try expect_equal(0, send(isize, field, "accessibilityInsertionPointLineNumber", .{}));
    try expect_equal(
        Range{ .location = 0, .length = 3 },
        send(Range, field, "accessibilityRangeForLine:", .{@as(isize, 0)}),
    );
}

fn typed(comptime written: []const u8) platform.Input {
    return .{ .key_pressed = .{
        .key = @fromBackingInt(30),
        .text = platform.KeyText.of(written).?,
    } };
}

test "voice over: it is told what changes where the person is, once somebody asked" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const over = &desk.over;
    try desk.case.run(&.{key("tab")});
    over.tell(.main);
    try expect_equal(0, over.told.focus);
    try expect_equal(0, over.objects.count_all());
    const copies = try desk.find("AXCheckBox", "Copies");
    over.tell(.main);
    over.tell(.main);
    try expect_equal(1, over.told.focus);
    _ = says(copies, "accessibilityPerformPress");
    try desk.do();
    over.tell(.main);
    try expect_equal(1, over.told.focus);
    try expect_equal(1, over.told.value);
}

test "voice over: an object whose thing is gone answers nothing" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    const copies = objc.retain(try desk.find("AXCheckBox", "Copies"));
    defer objc.release(copies);
    const count = desk.over.objects.count_all();
    // Every object that can be is asked for again and again, and there are no more of them.
    for (0..50) |_| _ = desk.inside();
    try expect_equal(count, desk.over.objects.count_all());
    desk.deinit();
    try expect_text("AXUnknown", text_in(copies, "accessibilityRole"));
    try expect(!says(copies, "accessibilityPerformPress"));
    try expect_equal(null, send(Id, copies, "accessibilityParent", .{}));
}

test "voice over: a window that opens in the place of another one has nothing of it" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const over = &desk.over;
    const copies = objc.retain(try desk.find("AXCheckBox", "Copies"));
    defer objc.release(copies);
    try desk.case.run(&.{key("tab")});
    over.tell(.main);
    try expect(over.at != null);
    // Both in one turn, so nobody sees that there was no window. The first view is released.
    over.forget_window(.main);
    objc.release(desk.view);
    desk.view = objc.new("NSObject");
    try expect_equal(null, over.views[0]);
    try expect_equal(null, over.at);
    try expect_equal(0, over.objects.count_all());
    over.tell(.main);
    try expect_text("AXUnknown", text_in(copies, "accessibilityRole"));
    try expect_equal(null, send(Id, copies, "accessibilityParent", .{}));
    // Once somebody asks the new one, its objects are others and of its view.
    const again = try desk.find("AXCheckBox", "Copies");
    try expect(again != copies);
    try expect_equal(desk.view, over.views[0]);
    // Of one that nobody asked there is nothing to forget.
    over.forget_window(.of(1));
}

/// Rows of short texts, each of them a thing of its own.
const Cells = struct {
    state: struct {} = .{},

    const rows = 60;
    const columns = 25;
    const text: core.Text = .{ .bytes = "x", .style = .{ .size = 10, .line_height = 1 } };

    pub fn describe(_: *const Cells, _: *const core.Context(Cells), builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column } });
        for (0..rows) |_| {
            try builder.open(.{ .style = .{ .direction = .row } });
            for (0..columns) |_| {
                try builder.leaf(.{ .text = text });
            }
            builder.close();
        }
        builder.close();
    }
};

/// Windows with one of these pages in each.
fn Shown(comptime Page: type, comptime windows: u8) type {
    return struct {
        const Self = @This();

        ui: Ui,
        app: HeadlessApp,
        letters: core.PlainText = .{},
        over: VoiceOver,
        view: Id,

        const nodes = 2_048;

        fn init(shown: *Self, page: Page) !void {
            const allocator = std.testing.allocator;
            shown.* = .{
                .ui = undefined,
                .app = undefined,
                .over = try .init(allocator, .{ .windows = windows, .nodes = nodes }),
                // Of no window, and still one that may be asked for it.
                .view = objc.new("NSView"),
            };
            errdefer objc.release(shown.view);
            errdefer shown.over.deinit(allocator);
            const ui = &shown.ui;
            ui.* = try .init(allocator, .{
                .entities = &.{.of(Page, windows)},
                .limits = .{ .nodes = nodes, .text_size = 4_096, .glyphs = 32_768, .keys = 4 },
                .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
                .windows = windows,
            });
            errdefer ui.deinit(allocator);
            const size: platform.Size = .{ .width = 400, .height = 700 };
            const app = &shown.app;
            app.* = try .init(allocator, .{ .size = size, .other_size = size, .windows = windows });
            errdefer app.deinit(allocator);
            for (0..windows) |window| {
                ui.frame_of(.of(window)).text_maker = shown.letters.maker();
                ui.show_in(.of(window), try ui.store.create(Page, page));
            }
            try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
            shown.over.start(.{ .context = shown, .see = &see, .desktop = shown, .ask = &ask });
        }

        fn deinit(shown: *Self) void {
            const allocator = std.testing.allocator;
            shown.over.deinit(allocator);
            objc.release(shown.view);
            shown.app.deinit(allocator);
            shown.ui.deinit(allocator);
        }

        /// What was asked for or changed is seen.
        fn show_next(shown: *Self) !void {
            const start_ns = shown.app.queue.time_last_ns + std.time.ns_per_s;
            try shown.app.run(shown.ui.view(), &.{
                .{ .time_ns = start_ns },
                .{ .time_ns = start_ns + 1 },
                .{ .time_ns = start_ns + 2 },
            });
        }

        fn inside(shown: *Self, window: stdx.WindowIndex) Id {
            const hearing = shown.over.hearing();
            return hearing.children(hearing.context, window, shown.view);
        }

        fn see(context: *anyopaque, window: stdx.WindowIndex) ?Seen {
            const shown: *Self = @ptrCast(@alignCast(context));
            if (window.index() >= windows) return null;
            return .{ .reading = shown.ui.read(window) orelse return null, .title = "Page" };
        }

        fn ask(_: *anyopaque, _: platform.Asked) void {}
    };
}

test "voice over: every child of a window with a lot in it says something" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const windows = 2;
    var shown: Shown(Cells, windows) = undefined;
    try shown.init(.{});
    defer shown.deinit();
    var lists: [windows]Id = undefined;
    for (&lists, 0..) |*list, window| {
        list.* = shown.inside(.of(window));
        try expect_equal(Cells.rows * Cells.columns, send(usize, list.*, "count", .{}));
    }
    // Also those of the first window, after the second one was asked.
    for (lists, 0..) |list, window| {
        const again = shown.inside(.of(window));
        for (0..send(usize, list, "count", .{})) |index| {
            const child = send(Id, list, "objectAtIndex:", .{index});
            try expect_text("x", text_in(child, "accessibilityValue"));
            try expect_equal(child, send(Id, again, "objectAtIndex:", .{index}));
        }
    }
}

/// A field of 20 letters in each row.
const Note = struct {
    state: struct {} = .{},
    data: struct { bytes: []const u8 },

    /// The bytes are of the test.
    pub fn deinit(note: *Note) void {
        note.* = undefined;
    }

    pub fn describe(note: *const Note, _: *const core.Context(Note), builder: *core.Builder) !void {
        const bytes = note.data.bytes;
        const is_empty = bytes.len == 0;
        try builder.open(.{ .style = .{ .align_items = .start } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .width = .{ .points = 100 } },
            .text = .{
                .bytes = if (is_empty) "Write" else bytes,
                .style = Cells.text.style,
                .marks = &.{ .caret = .{
                    .offset = @intCast(bytes.len),
                    .color = .{ .red = 0, .green = 0, .blue = 0 },
                } },
            },
        });
        try builder.say(.{ .role = .text_area, .states = .{ .is_empty = is_empty } });
        builder.close();
    }
};

fn repeated(comptime words: []const u8, comptime times: usize) []const u8 {
    var all: []const u8 = "";
    for (0..times) |_| all = all ++ words;
    return all;
}

/// The rows of a field as they were told when each one was looked for from the first.
const RowsAsked = struct {
    rows: [128]Row = undefined,
    count: u32 = 0,

    const Row = struct { start: u32, end: u32 };

    fn init(reading: *const core.Reading, field: core.Thing, size: u32) RowsAsked {
        var asked: RowsAsked = .{};
        var at: u32 = 0;
        while (true) {
            const row = reading.row_at(field, at);
            const is_empty = size == 0;
            asked.rows[asked.count] = .{
                .start = if (is_empty) 0 else row.start,
                .end = if (is_empty) 0 else @min(row.end, size),
            };
            asked.count += 1;
            if (is_empty or row.end <= at or row.end >= size) break;
            at = row.end;
        }
        const below = reading.row_at(field, size);
        if (size == 0 or below.start < size) return asked;
        asked.rows[asked.count] = .{ .start = size, .end = size };
        asked.count += 1;
        return asked;
    }

    fn line_of(asked: *const RowsAsked, offset: u32) isize {
        for (asked.rows[0..asked.count], 0..) |row, number| {
            if (offset < row.end) return @intCast(number);
        }
        return asked.count - 1;
    }
};

test "voice over: the rows of a field are gone through once, and are the ones of before" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const paragraph = comptime repeated("some words of a note ", 48);
    for ([_][]const u8{ "", "a", "ab\n", "a\n\nbc\n\n", paragraph, paragraph ++ "\n" }) |bytes| {
        var shown: Shown(Note, 1) = undefined;
        try shown.init(.{ .data = .{ .bytes = bytes } });
        defer shown.deinit();
        const field = send(Id, shown.inside(.main), "objectAtIndex:", .{@as(usize, 0)});
        const reading = shown.ui.read(.main).?;
        var children = reading.children(reading.window());
        const size: u32 = @intCast(bytes.len);
        const asked: RowsAsked = .init(&reading, children.next().?, size);
        try expect(bytes.len < 900 or asked.count > 40);
        const walked = &shown.ui.frame_of(.main).tree.texts.rows_walked;
        for (0..size + 1) |offset| {
            const before = walked.*;
            const line = send(isize, field, "accessibilityLineForIndex:", .{offset});
            try expect_equal(asked.line_of(@intCast(offset)), line);
            try expect(walked.* - before <= asked.count);
        }
        const last = send(isize, field, "accessibilityInsertionPointLineNumber", .{});
        try expect_equal(asked.line_of(size), last);
        for (asked.rows[0..asked.count], 0..) |row, number| {
            const before = walked.*;
            const range = send(Range, field, "accessibilityRangeForLine:", .{number});
            try expect_equal(Range{ .location = row.start, .length = row.end - row.start }, range);
            try expect(walked.* - before <= asked.count);
        }
        const none: Range = .{ .location = 0, .length = 0 };
        const after = send(Range, field, "accessibilityRangeForLine:", .{asked.count});
        try expect_equal(none, after);
    }
}

test "voice over: the caret below the last break is in a line of its own, with nothing in it" {
    const pool: objc.Pool = .start();
    defer pool.end();
    const Line = struct { []const u8, isize, Range };
    for ([_]Line{
        .{ "ab", 0, .{ .location = 0, .length = 2 } },
        .{ "ab\n", 1, .{ .location = 3, .length = 0 } },
        .{ "a\n\n", 2, .{ .location = 3, .length = 0 } },
        .{ "\n", 1, .{ .location = 1, .length = 0 } },
        .{ "", 0, .{ .location = 0, .length = 0 } },
    }) |case| {
        const bytes, const line, const range = case;
        var shown: Shown(Note, 1) = undefined;
        try shown.init(.{ .data = .{ .bytes = bytes } });
        defer shown.deinit();
        const field = send(Id, shown.inside(.main), "objectAtIndex:", .{@as(usize, 0)});
        try expect_equal(line, send(isize, field, "accessibilityInsertionPointLineNumber", .{}));
        try expect_equal(line, send(isize, field, "accessibilityLineForIndex:", .{bytes.len}));
        try expect_equal(range, send(Range, field, "accessibilityRangeForLine:", .{line}));
        // The one before ends with its break, as always.
        if (line == 0) continue;
        const before = send(Range, field, "accessibilityRangeForLine:", .{line - 1});
        try expect_equal(range.location, before.location + before.length);
    }
}

/// The window of the system for a `Desk`. It is never on the screen.
const Window = struct {
    queue: platform.EventQueue,
    window: platform.Window,

    fn init(own: *Window, desk: *Desk) !void {
        const allocator = std.testing.allocator;
        own.queue = try .init(allocator, platform.EventQueue.events_min);
        errdefer own.queue.deinit(allocator);
        own.window = .{
            .application = send(Id, objc.class("NSApplication"), "sharedApplication", .{}),
            .queue = &own.queue,
            .input_method = .{ .queue = &own.queue },
        };
        const size: stdx.Size = .{ .width = 200, .height = 400 };
        try own.window.open(.main, .{ .title = "test", .app_id = "test", .size = size });
        own.window.hearing = desk.over.hearing();
        objc.release(desk.view);
        desk.view = objc.retain(own.window.surfaces[0].?.view);
    }

    fn deinit(own: *Window) void {
        own.window.surfaces[0].?.deinit();
        own.queue.deinit(std.testing.allocator);
    }

    /// As the loop does it after each frame. Returns the box of the only one.
    fn show_popup(own: *Window, desk: *Desk) !platform.PopupBox {
        const view = desk.case.ui.view();
        var floats: [platform.popups_max]@import("loop.zig").Float = undefined;
        try expect_equal(1, view.floats.?(view.context, .main, &floats));
        try own.window.show_popups(.main, &.{floats[0].box});
        return floats[0].box;
    }
};

test "voice over: what is in a popup is found there, and is where the popup went" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    try expect(says(try desk.find("AXPopUpButton", "Color"), "accessibilityPerformPress"));
    try desk.do();
    var own: Window = undefined;
    try own.init(&desk);
    defer own.deinit();
    const surface = &own.window.surfaces[0].?;
    const screens = send(Id, objc.class("NSScreen"), "screens", .{});
    if (send(usize, screens, "count", .{}) == 0) return error.SkipZigTest;
    const first = send(Id, screens, "firstObject", .{});
    const free = send(objc.Rect, first, "visibleFrame", .{});
    const high = free.origin.y + free.size.height;
    // Where the list has its room, and so low that it would end below the screen.
    for ([_]f64{ high, free.origin.y + 60 }, [_]bool{ false, true }) |top, is_moved| {
        const corner: objc.Point = .{ .x = free.origin.x + 100, .y = top };
        send(void, surface.object, "setFrameTopLeftPoint:", .{corner});
        send(void, surface.view, "windowDidMove:", .{@as(Id, null)});
        const box = try own.show_popup(&desk);
        // The last one of its two options.
        const reading = &(Desk.see(&desk, .main) orelse return error.NotSeen).reading;
        const x = box.x + box.width / 2;
        const thing = reading.thing_at(x, box.y + 0.75 * box.height).?;
        const bounds = reading.bounds(thing);
        const popup = surface.popups.slots[0].window;
        const frame = send(objc.Rect, popup, "frame", .{});
        const start = box.corner();
        const seen: objc.Rect = .{
            .origin = .{
                .x = frame.origin.x + bounds.x - @as(f64, @floatFromInt(start[0])),
                .y = frame.origin.y + frame.size.height - bounds.height -
                    (bounds.y - @as(f64, @floatFromInt(start[1]))),
            },
            .size = .{ .width = bounds.width, .height = bounds.height },
        };
        const content = send(objc.Rect, surface.object, "contentRectForFrameRect:", .{
            send(objc.Rect, surface.object, "frame", .{}),
        });
        const in_window = content.origin.y + content.size.height - bounds.y - bounds.height;
        try expect_equal(is_moved, @abs(in_window - seen.origin.y) > 1);
        const middle: objc.Point = .{
            .x = seen.origin.x + seen.size.width / 2,
            .y = seen.origin.y + seen.size.height / 2,
        };
        const found = send(Id, popup, "accessibilityHitTest:", .{middle});
        try expect_text("Blue", text_in(found, "accessibilityLabel"));
        const told = send(objc.Rect, found, "accessibilityFrame", .{});
        try std.testing.expectApproxEqAbs(seen.origin.x, told.origin.x, 0.01);
        try std.testing.expectApproxEqAbs(seen.origin.y, told.origin.y, 0.01);
        try expect_equal(seen.size, told.size);
        // And back, for who asks which letter is at a point.
        const in_popup = "gpuziInWindow:ofPopup:";
        const back = send(objc.Point, desk.view, in_popup, .{ middle, @as(isize, 0) });
        try std.testing.expectApproxEqAbs(bounds.x + bounds.width / 2, back.x, 0.01);
        try std.testing.expectApproxEqAbs(bounds.y + bounds.height / 2, back.y, 0.01);
        // What does not float is of the window, also with a popup open.
        const button = try desk.find("AXPopUpButton", "Color");
        const place = send(objc.Rect, button, "accessibilityFrame", .{});
        const right_there = try desk.place_of("Color");
        const below = content.origin.y + content.size.height - right_there.y - right_there.height;
        try std.testing.expectApproxEqAbs(below, place.origin.y, 0.01);
    }
}

/// A page that takes the focus itself, with a button and what is new.
const Bell = struct {
    state: struct { news: enum { quiet, rings, stops } = .quiet } = .{},

    const page = 1;
    const button = 2;

    pub fn next(bell: *Bell, _: *core.Context(Bell)) void {
        bell.state.news = if (bell.state.news == .quiet) .rings else .stops;
    }

    pub fn describe(bell: *const Bell, _: *const core.Context(Bell), builder: *core.Builder) !void {
        const keys: core.Keys = .{ .takes_focus = true };
        try builder.open(.{ .key = page, .keys = &keys });
        const style: @import("layout").Style = .{ .height = .{ .points = 10 } };
        try builder.leaf(.{ .key = button, .style = style, .keys = &keys });
        try builder.say(.{ .role = .button, .name = "Ring" });
        try builder.leaf(.{ .style = style });
        try builder.say(.{ .role = .alert, .name = @tagName(bell.state.news) });
        builder.close();
    }
};

test "voice over: what is new in a window that nobody asked yet is told once somebody does" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var shown: Shown(Bell, 2) = undefined;
    try shown.init(.{});
    defer shown.deinit();
    const over = &shown.over;
    _ = shown.inside(.main);
    over.tell(.of(1));
    const bell: core.Entity(Bell) = .{ .handle = shown.ui.frame_of(.of(1)).root.? };
    _ = shown.ui.store.dispatch(bell.on(.next));
    try shown.show_next();
    over.tell(.of(1));
    try expect_equal(0, over.told.alerts);
    _ = shown.inside(.of(1));
    over.tell(.of(1));
    over.tell(.of(1));
    try expect_equal(1, over.told.alerts);
    // What the next window there shows when it opens is no news.
    over.forget_window(.of(1));
    _ = shown.ui.store.dispatch(bell.on(.next));
    try shown.show_next();
    _ = shown.inside(.of(1));
    over.tell(.of(1));
    try expect_equal(1, over.told.alerts);
}

test "voice over: what gets the focus back from the page itself is told again" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var shown: Shown(Bell, 1) = undefined;
    try shown.init(.{});
    defer shown.deinit();
    _ = shown.inside(.main);
    const frame = shown.ui.frame_of(.main);
    const view = frame.root.?;
    for ([_]u64{ Bell.button, Bell.page, Bell.button }, [_]u32{ 1, 1, 2 }) |key_next, count| {
        frame.ask_focus(.{ .view = view, .key = key_next });
        try shown.show_next();
        shown.over.tell(.main);
        try expect_equal(count, shown.over.told.focus);
    }
}

/// Two messages of a chat: one is only a text, and the other one a row with two.
const Messages = struct {
    state: struct {} = .{},

    const words = repeated("Some words. ", 100);
    const style = Cells.text.style;

    pub fn describe(
        _: *const Messages,
        _: *const core.Context(Messages),
        builder: *core.Builder,
    ) !void {
        try builder.open(.{});
        try builder.leaf(.{ .text = .{ .bytes = words ++ "THE END", .style = style } });
        try builder.open(.{});
        try builder.say(.{ .role = .list_item });
        for ([_][]const u8{ words, "THE LAST" }) |bytes| {
            try builder.leaf(.{ .text = .{ .bytes = bytes, .style = style } });
        }
        builder.close();
        builder.close();
    }
};

test "voice over: a long text, and a row with long texts, are heard to their end" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var shown: Shown(Messages, 1) = undefined;
    try shown.init(.{});
    defer shown.deinit();
    const list = shown.inside(.main);
    try expect_equal(2, send(usize, list, "count", .{}));
    const text = send(Id, list, "objectAtIndex:", .{@as(usize, 0)});
    const row = send(Id, list, "objectAtIndex:", .{@as(usize, 1)});
    try expect_text(Messages.words ++ "THE END", text_in(text, "accessibilityValue"));
    try expect_text(Messages.words ++ " THE LAST", text_in(row, "accessibilityLabel"));
}

/// A field that an app writes by itself, and says that more is chosen than it has.
const Own = struct {
    state: struct {} = .{},

    const marks: core.Text.Marks = .{
        .caret = .{ .offset = 99, .color = Cells.text.style.color },
        .selection = .{ .start = 99, .end = 2, .color = Cells.text.style.color },
    };

    pub fn describe(_: *const Own, _: *const core.Context(Own), builder: *core.Builder) !void {
        const text: core.Text = .{ .bytes = "abcd", .style = Cells.text.style, .marks = &marks };
        try builder.open(.{});
        try builder.open(.{ .text = text });
        try builder.say(.{ .role = .text_field });
        builder.close();
        builder.close();
    }
};

test "voice over: what is chosen ends with the text, also in a field that says more" {
    const pool: objc.Pool = .start();
    defer pool.end();
    var shown: Shown(Own, 1) = undefined;
    try shown.init(.{});
    defer shown.deinit();
    const inside = shown.inside(.main);
    const field = send(Id, inside, "objectAtIndex:", .{@as(usize, 0)});
    try expect_text("cd", text_in(field, "accessibilitySelectedText"));
    try expect_equal(
        Range{ .location = 2, .length = 2 },
        send(Range, field, "accessibilitySelectedTextRange", .{}),
    );
}

test "voice over: the letter at a place is all that is seen as one" {
    const pool: objc.Pool = .start();
    defer pool.end();
    // Each one with where its letters start, in the units of the system.
    const cases = .{
        .{ "ab", [_]u64{ 0, 1, 2 } },
        .{ "e\u{301}x", [_]u64{ 0, 2, 3 } },
        .{ "\u{1F44D}x", [_]u64{ 0, 2, 3 } },
        .{ "\u{1F469}\u{200D}\u{1F467}x", [_]u64{ 0, 5, 6 } },
        .{ "\u{915}\u{94D}\u{937}x", [_]u64{ 0, 3, 4 } },
        .{ "\u{1F1EA}\u{1F1F8}\u{1F1EB}\u{1F1F7}", [_]u64{ 0, 4, 8 } },
    };
    inline for (cases) |case| {
        const bytes, const starts = case;
        var shown: Shown(Note, 1) = undefined;
        try shown.init(.{ .data = .{ .bytes = bytes } });
        defer shown.deinit();
        const field = send(Id, shown.inside(.main), "objectAtIndex:", .{@as(usize, 0)});
        for (starts[0 .. starts.len - 1], starts[1..]) |start, end| for (start..end) |index| {
            const range = send(Range, field, "accessibilityRangeForIndex:", .{index});
            errdefer std.debug.print("{s}: {d} of {any}\n", .{ bytes, index, range });
            try expect_equal(Range{ .location = start, .length = end - start }, range);
        };
    }
}

test "voice over: the letter under a point is the one that is seen there" {
    const pool: objc.Pool = .start();
    defer pool.end();
    for ([_][]const u8{ "mimic", "e\u{301}m\u{1F44D}x", "\u{5D0}\u{5D1}\u{5D2}" }) |bytes| {
        var shown: Shown(Note, 1) = undefined;
        try shown.init(.{ .data = .{ .bytes = bytes } });
        defer shown.deinit();
        const field = send(Id, shown.inside(.main), "objectAtIndex:", .{@as(usize, 0)});
        const size: u64 = @intCast(send(isize, field, "accessibilityNumberOfCharacters", .{}));
        var at: u64 = 0;
        while (at < size) {
            const letter = send(Range, field, "accessibilityRangeForIndex:", .{at});
            const box = send(objc.Rect, field, "accessibilityFrameForRange:", .{letter});
            for ([_]f64{ 0.1, 0.4, 0.6, 0.9 }) |part| {
                const found = send(Range, field, "accessibilityRangeForPosition:", .{objc.Point{
                    .x = box.origin.x + part * box.size.width,
                    .y = box.origin.y + box.size.height / 2,
                }});
                errdefer std.debug.print("{s}: at {d} of {any} there is {any}\n", .{
                    bytes, part, letter, found,
                });
                try expect_equal(letter, found);
            }
            at += letter.length;
        }
    }
}
