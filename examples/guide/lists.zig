//! Two lists: a hundred thousand rows of the same height, and messages as tall as their text.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// As tall as what is left where it is, and not as what is inside. A list needs it.
const fills: gpuzi.Style = .{
    .grow = 1,
    .basis = .{ .points = 0 },
    .min_height = .{ .points = 0 },
};

const Files = struct {
    const Context = gpuzi.Context(Files);
    const count = 100_000;
    const row_height = 28;
    const list_key = 1;

    state: struct { chosen: ?u32 = null } = .{},

    pub fn choose(files: *Files, context: *Context, row: u32) void {
        files.state.chosen = row;
        context.notify();
    }

    pub fn show_last(_: *Files, context: *Context) void {
        context.reveal_row(list_key, count - 1);
    }

    pub fn describe(files: *const Files, context: *const Context, builder: *gpuzi.Builder) !void {
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = fills,
            .scroll = &.{ .thumb = theme.border },
        }, .{ .count = count, .row_height = row_height });
        try builder.say(.{ .role = .list, .name = "Files" });
        for (rows.first..rows.end) |index| {
            const row: u32 = @intCast(index);
            var room: [32]u8 = undefined;
            const name = std.fmt.bufPrint(&room, "file {d}", .{row}) catch unreachable;
            try builder.leaf(.{
                // Zero is no key, and one is the list.
                .key = 2 + index,
                .style = .{ .height = .{ .points = row_height }, .padding = .all(4) },
                .fill = if (row == files.state.chosen) theme.border else .transparent,
                .hovered_fill = theme.hovered,
                .on_click = context.on_with(.choose, row),
                .text = .{ .bytes = name, .style = theme.text },
            });
            try builder.say(.{ .role = .list_item, .row = .{ .index = row, .count = count } });
        }
        builder.close();
    }
};

const Messages = struct {
    const Context = gpuzi.Context(Messages);

    state: struct {
        chosen: u8 = 0,
        counts: [2]u32 = .{ 200, 40 },
        places: [2]?gpuzi.RowPlace = @splat(null),
    } = .{},

    pub fn add(messages: *Messages, context: *Context) void {
        messages.state.counts[messages.state.chosen] += 1;
        context.notify();
    }

    pub fn change_chat(messages: *Messages, context: *Context) void {
        const state = &messages.state;
        // Null when that list has no rows or was never shown.
        state.places[state.chosen] = context.row_place(1 + state.chosen);
        state.chosen = 1 - state.chosen;
        context.notify();
    }

    pub fn describe(
        messages: *const Messages,
        _: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        const state = &messages.state;
        var style = fills;
        style.padding = .all(8);
        const rows = try builder.open_measured_rows(.{
            .key = 1 + state.chosen,
            .style = style,
            .scroll = &.{ .thumb = theme.border },
        }, .{
            .count = state.counts[state.chosen],
            // The lowest one: a line and its padding.
            .least_height = 36,
            // A chat starts at its end, and stays there while messages arrive.
            .stays = .at_its_end,
            // And after another chat it is where it was left.
            .opens_at = state.places[state.chosen],
        });
        for (rows.first..rows.end) |row| {
            var room: [256]u8 = undefined;
            const text = message(&room, @intCast(row));
            // A margin is not a part of the row, so the space around the bubble is padding.
            try builder.open(.{ .key = 3 + row, .style = .{ .padding = .all(4) } });
            try builder.leaf(.{
                .style = .{ .padding = theme.padding },
                .fill = theme.surface,
                .radius = theme.radius,
                .text = .{ .bytes = text, .style = theme.text },
            });
            builder.close();
        }
        builder.close();
    }
};

/// Some are short and some take several lines.
fn message(room: []u8, row: u32) []const u8 {
    var writer: std.Io.Writer = .fixed(room);
    writer.print("message {d}", .{row}) catch unreachable;
    for (0..row % 7) |_| writer.writeAll(" and some more to say about it") catch unreachable;
    return writer.buffered();
}

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { files: gpuzi.Entity(Files), messages: gpuzi.Entity(Messages) },

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        const files = page.state.files;
        const messages = page.state.messages;
        try builder.open(.{ .style = .{ .gap = 8 } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 8 } });
        try add_button(builder, 1, "Last file", files.on(.show_last));
        try add_button(builder, 2, "Another message", messages.on(.add));
        try add_button(builder, 3, "Another chat", messages.on(.change_chat));
        builder.close();
        var beside = fills;
        beside.direction = .row;
        try builder.open(.{ .style = beside });
        const half: gpuzi.Style = .{ .grow = 1, .basis = .{ .points = 0 } };
        try builder.leaf(.{ .style = half, .view = files.view() });
        try builder.leaf(.{ .style = half, .view = messages.view() });
        builder.close();
        builder.close();
    }
};

fn add_button(
    builder: *gpuzi.Builder,
    key: u64,
    label: []const u8,
    on_click: gpuzi.Handler,
) !void {
    try builder.leaf(.{
        .key = key,
        .style = .{ .padding = theme.padding },
        .fill = theme.surface,
        .hovered_fill = theme.hovered,
        .on_click = on_click,
        .text = .{ .bytes = label, .style = theme.text },
    });
}

const options: gpuzi.Ui.Options = .{
    .entities = &.{ .of(Page, 1), .of(Files, 1), .of(Messages, 1) },
};

fn show_page(ui: *gpuzi.Ui) !void {
    ui.show(try ui.create(Page, .{ .state = .{
        .files = try ui.create(Files, .{}),
        .messages = try ui.create(Messages, .{}),
    } }));
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_page(&ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Lists", .app_id = "org.example.lists" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "lists: only what is seen is described, and any row can be shown" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try expect(person.sees("file 0"));
    try expect(!person.sees("file 5000"));
    try person.clicks("Last file");
    try expect(person.sees("file 99999"));
    try expect(!person.sees("file 0"));

    // The chat is at its end, and goes on being there.
    try expect(person.sees("message 196"));
    try person.clicks("Another message");
    try person.clicks("Another message");
    var room: [256]u8 = undefined;
    const last = person.find(message(&room, 201)).?;
    try expect(last.y + last.height <= 600);

    // Somebody reads what came before, goes to the other chat and comes back.
    try person.does(&.{
        .{ .pointer_entered = .{ .x = last.x + 1, .y = last.y + 1 } },
        .{ .scrolled = .{ .x = 0, .y = -1_500 } },
    });
    try expect(!person.sees(message(&room, 201)));
    const before = person.find(message(&room, 175)).?;
    try person.clicks("Another chat");
    try expect(person.sees(message(&room, 39)));
    try person.clicks("Another chat");
    try std.testing.expectEqual(before, person.find(message(&room, 175)).?);
}
