//! Shortcuts that the person writes, in a text of the app or in a file of theirs.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Action = enum { more, less };
const shortcuts_max = 32;

/// What the keys do for who writes nothing.
const usual = gpuzi.shortcuts(Action, .{
    .{ "primary+up", .more },
    .{ "primary+down", .less },
});

const Counter = struct {
    const Context = gpuzi.Context(Counter);

    state: struct {
        count: i32 = 0,
        wrong_line: ?u32 = null,
        field: gpuzi.Entity(gpuzi.TextArea),
    },

    pub fn act(counter: *Counter, context: *Context, action: Action) void {
        counter.state.count += if (action == .more) 1 else -1;
        context.notify();
    }

    /// Each time that the text changes. A line that is half written is only left out.
    pub fn read_keys(counter: *Counter, context: *Context) void {
        const text = context.read(counter.state.field).?.text();
        var room: [shortcuts_max]gpuzi.Shortcut = undefined;
        const read = gpuzi.read_shortcuts(Action, text, usual, &room) catch return;
        // There is as much room in the app as here.
        context.set_shortcuts(read.list) catch unreachable;
        counter.state.wrong_line = if (read.wrong) |wrong| wrong.line else null;
        context.notify();
    }

    pub fn describe(
        counter: *const Counter,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{
            .style = .{ .padding = .all(24), .gap = 12 },
            .keys = &.{ .answers = context.answers(Action, &.{ .more, .less }, .act) },
        });
        try builder.leaf(.{ .view = counter.state.field.view() });
        var room: [64]u8 = undefined;
        const text = if (counter.state.wrong_line) |line|
            std.fmt.bufPrint(&room, "{d}, and line {d} is wrong", .{ counter.state.count, line })
        else
            std.fmt.bufPrint(&room, "{d}", .{counter.state.count});
        // Two numbers and a few words always fit.
        try builder.leaf(.{ .text = .{ .bytes = text catch unreachable, .style = theme.text } });
        try counter.list_keys(context, builder);
        builder.close();
    }

    /// The keys as they are now, for example for a page of help.
    fn list_keys(_: *const Counter, context: *const Context, builder: *gpuzi.Builder) !void {
        for (context.shortcuts()) |shortcut| {
            const action = shortcut.action.as(Action) orelse continue;
            var name: [gpuzi.Shortcut.text_max]u8 = undefined;
            var room: [gpuzi.Shortcut.text_max + 16]u8 = undefined;
            // Both keys, when it has two.
            const keys = shortcut.write(&name) orelse continue;
            const text = std.fmt.bufPrint(&room, "{s}: {t}", .{ keys, action }) catch unreachable;
            try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        }
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{ .of(Counter, 1), .of(gpuzi.TextArea, 1) },
    .shortcuts = usual,
    .shortcuts_max = shortcuts_max,
};

fn create_field(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !gpuzi.Entity(gpuzi.TextArea) {
    var area: gpuzi.TextArea = try .init(gpa, .{
        .bytes_max = 1024,
        .placeholder = "f2 more",
        .text = theme.text,
        .caret_color = theme.text.color,
        .border_focused = theme.focus,
        .box = .{
            .style = .{ .padding = theme.padding, .height = .{ .points = 120 } },
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
        },
    });
    // It is of the store only once it is there.
    errdefer area.deinit();
    return ui.create(gpuzi.TextArea, area);
}

fn show_counter(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !void {
    const field = try create_field(gpa, ui);
    const counter = try ui.create(Counter, .{ .state = .{ .field = field } });
    var lease = ui.lease(field).?;
    defer lease.release();
    lease.value.state.on_change = counter.on(.read_keys);
    ui.show(counter);
    ui.ask_focus(field, gpuzi.TextArea.key);
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_counter(init.gpa, &ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Keys", .app_id = "org.example.keys" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = gpuzi.testing.Person;
const expect = std.testing.expect;

test "keys: the ones that the person writes are the ones of the app" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_counter(gpa, &ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.presses("primary+up");
    try expect(person.sees("1"));
    try person.writes("f2 mor");
    try expect(person.sees("1, and line 1 is wrong"));
    try person.writes("e");
    try expect(person.sees("f2: more"));
    try person.presses("f2");
    try expect(person.sees("2"));
}

test "keys: the page shows both keys of a shortcut of two" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_counter(gpa, &ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.writes("ctrl+k ctrl+m more");
    try expect(person.sees("ctrl+k ctrl+m: more"));
    try expect(!person.sees("ctrl+k: more"));
    try person.presses("ctrl+k");
    try person.presses("ctrl+m");
    try expect(person.sees("1"));
}

test "keys: the text is freed once, also when there is no room for the counter" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    _ = try ui.create(Counter, .{ .state = .{ .field = undefined } });
    try std.testing.expectError(error.EntitiesFull, show_counter(gpa, &ui));
}
