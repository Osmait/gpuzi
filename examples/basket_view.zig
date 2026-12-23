//! What `basket.zig` shows. It is apart so that a check can use it in a window of its own.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const shade: gpuzi.Color = .{ .red = 0, .green = 0, .blue = 0, .alpha = 150 };
pub const background: gpuzi.Color = .{ .red = 24, .green = 24, .blue = 37 };

const things = [_][]const u8{ "Bread", "Apples", "Rice", "Ñame", "Café", "Eggs", "Lemons" };

const Action = enum { more, less, empty };

pub const Basket = struct {
    const Context = gpuzi.Context(Basket);
    const page_key = 1;
    const list_key = 2;
    const row_first_key = 16;
    const row_height = 36;
    pub const rows_count = 500;

    state: struct {
        count: u32 = 0,
        /// The row that was taken last.
        last: ?u32 = null,
    } = .{},

    pub fn act(basket: *Basket, context: *Context, action: Action) void {
        const state = &basket.state;
        switch (action) {
            .more => state.count +|= 1,
            .less => state.count -|= 1,
            .empty => basket.state = .{},
        }
        context.notify();
    }

    pub fn take(basket: *Basket, context: *Context, row: u32) void {
        basket.state.count +|= 1;
        basket.state.last = row;
        context.notify();
    }

    pub fn describe(basket: *const Basket, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .key = page_key,
            .style = .{ .grow = 1, .padding = .all(20), .gap = 20 },
            .keys = &.{
                .takes_focus = true,
                .answers = context.answers(Action, std.enums.values(Action), .act),
            },
        });
        try basket.describe_counter(context, builder);
        try basket.describe_shelf(context, builder);
        builder.close();
    }

    fn describe_counter(
        basket: *const Basket,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{
            .style = .{ .padding = .all(20), .gap = 12, .align_items = .center },
            .fill = theme.surface,
            .radius = 16,
            .border_width = 1,
            .border_color = theme.border,
            .shadow = .{ .y = 6, .blur = 18, .color = shade },
        });
        var room: [64]u8 = undefined;
        const number = std.fmt.bufPrint(&room, "{d}", .{basket.state.count}) catch unreachable;
        try builder.leaf(.{ .text = .{
            .bytes = number,
            .style = .{ .size = 56, .color = theme.accent, .alignment = .center },
        } });
        var said_room: [64]u8 = undefined;
        const said = if (basket.state.last) |row|
            std.fmt.bufPrint(&said_room, "The last one: {s} {d}", .{ name_of(row), row }) catch
                unreachable
        else
            "Take something from the shelf";
        try builder.leaf(.{ .text = .{ .bytes = said, .style = theme.text } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 12 } });
        try add_button(builder, 3, "One less", context.on_with(.act, .less));
        try add_button(builder, 4, "Empty", context.on_with(.act, .empty));
        try add_button(builder, 5, "One more", context.on_with(.act, .more));
        builder.close();
        builder.close();
    }

    fn describe_shelf(
        basket: *const Basket,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        const fills: gpuzi.Style = .{
            .grow = 1,
            .basis = .{ .points = 0 },
            .min_height = .{ .points = 0 },
        };
        // The rows are square, so they stay away from the round corners.
        var around = fills;
        around.padding = .all(6);
        try builder.open(.{
            .style = around,
            .radius = 10,
            .border_width = 1,
            .border_color = theme.border,
        });
        const rows = try builder.open_rows(.{
            .key = list_key,
            .style = fills,
            .scroll = &.{ .thumb = theme.border },
        }, .{ .count = rows_count, .row_height = row_height });
        try builder.say(.{ .role = .list, .name = "Shelf" });
        for (rows.first..rows.end) |index| {
            const row: u32 = @intCast(index);
            var room: [32]u8 = undefined;
            const name = std.fmt.bufPrint(&room, "{s} {d}", .{ name_of(row), row }) catch
                unreachable;
            try builder.leaf(.{
                .key = row_first_key + index,
                .style = .{
                    .height = .{ .points = row_height },
                    .padding = .{ .left = 14, .top = 8, .right = 14, .bottom = 8 },
                },
                .fill = if (row == basket.state.last) theme.border else .transparent,
                .hovered_fill = theme.hovered,
                .pointer = .pointer,
                .on_click = context.on_with(.take, row),
                .text = .{ .bytes = name, .style = theme.text },
            });
            try builder.say(.{ .role = .list_item, .row = .{ .index = row, .count = rows_count } });
        }
        builder.close();
        builder.close();
    }
};

fn name_of(row: u32) []const u8 {
    return things[row % things.len];
}

fn add_button(
    builder: *gpuzi.Builder,
    key: u64,
    label: []const u8,
    on_click: gpuzi.Handler,
) !void {
    try builder.leaf(.{
        .key = key,
        .style = .{ .padding = .{ .left = 16, .top = 8, .right = 16, .bottom = 8 } },
        .fill = theme.hovered,
        .hovered_fill = theme.border,
        .radius = 8,
        .border_width = 1,
        .border_color = theme.border,
        .pointer = .pointer,
        .on_click = on_click,
        .text = .{ .bytes = label, .style = theme.text },
    });
}

pub const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Basket, 1)},
    .shortcuts = gpuzi.shortcuts(Action, .{
        .{ "up", .more },
        .{ "down", .less },
        .{ "primary+backspace", .empty },
    }),
};

pub fn prepare(ui: *gpuzi.Ui) !gpuzi.Entity(Basket) {
    const basket = try ui.create(Basket, .{});
    ui.show(basket);
    ui.ask_focus(basket, Basket.page_key);
    return basket;
}

const Person = @import("guide/person.zig").Person;
const expect = std.testing.expect;

test "basket: it counts with the mouse and with keys, and the shelf scrolls" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    _ = try prepare(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.presses("up");
    try person.presses("up");
    try person.presses("down");
    try expect(person.sees("1"));
    try person.clicks("One more");
    try expect(person.sees("2"));
    try person.clicks("Rice 2");
    try expect(person.sees("The last one: Rice 2"));

    const row = person.find("Bread 0").?;
    try person.does(&.{
        .{ .pointer_entered = .{ .x = row.x + 1, .y = row.y + 1 } },
        .{ .scrolled = .{ .x = 0, .y = 36 * 100 } },
    });
    try expect(!person.sees("Bread 0"));
    try person.clicks("Rice 100");
    try expect(person.sees("4"));
    try person.presses("primary+backspace");
    try expect(person.sees("Take something from the shelf"));
}
