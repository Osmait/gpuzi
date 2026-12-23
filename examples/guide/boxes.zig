//! Boxes: rows, columns, what grows, a grid, something over the rest, and paint.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { chosen: u32 = 0 } = .{},

    pub fn choose(page: *Page, context: *Context, index: u32) void {
        page.state.chosen = index;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .row } });
        try page.add_sidebar(context, builder);
        try builder.open(.{ .style = .{ .grow = 1, .padding = .all(16), .gap = 16 } });
        try add_cards(builder);
        try add_keypad(builder);
        builder.close();
        builder.close();
    }

    /// As wide as it says, and as tall as the window.
    fn add_sidebar(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .style = .{ .width = .{ .points = 180 }, .shrink = 0, .padding = .all(8), .gap = 4 },
            .fill = theme.surface,
        });
        for ([_][]const u8{ "Inbox", "Sent", "Archive" }, 0..) |name, index| {
            try builder.leaf(.{
                .key = 1 + index,
                .style = .{ .padding = theme.padding },
                .fill = if (index == page.state.chosen) theme.border else .transparent,
                .hovered_fill = theme.hovered,
                .paint = &.{ .hovered_color = theme.accent },
                .pointer = .pointer,
                .radius = theme.radius,
                .on_click = context.on_with(.choose, @intCast(index)),
                .text = .{ .bytes = name, .style = theme.text },
            });
        }
        // Takes what is left, so the last one is at the bottom.
        try builder.leaf(.{ .style = .{ .grow = 1 } });
        try builder.leaf(.{ .text = .{ .bytes = "3 folders", .style = theme.text } });
        builder.close();
    }
};

/// Three that share the width, and go on in another line when they would be too narrow.
fn add_cards(builder: *gpuzi.Builder) !void {
    try builder.open(.{ .style = .{ .direction = .row, .wrap = true, .gap = 12 } });
    for ([_][]const u8{ "Today", "This week", "Later" }, 0..) |name, index| {
        try builder.open(.{
            .style = .{
                .grow = 1,
                .basis = .{ .points = 140 },
                .height = .{ .points = 90 },
                .padding = .all(12),
            },
            .fill = theme.surface,
            .paint = &.{ .gradient = .{ .to = theme.hovered } },
            .radius = 10,
            .border_width = 1,
            .border_color = theme.border,
            .shadow = .{ .y = 2, .blur = 8, .color = .{ .red = 0, .green = 0, .blue = 0 } },
        });
        try builder.leaf(.{ .text = .{ .bytes = name, .style = theme.text } });
        if (index == 0) try add_badge(builder);
        builder.close();
    }
    builder.close();
}

/// In a corner of what it is in, over the rest and without moving it.
fn add_badge(builder: *gpuzi.Builder) !void {
    try builder.leaf(.{
        .style = .{
            .position = .absolute,
            .inset = .{ .top = .{ .points = 8 }, .right = .{ .points = 8 } },
            .width = .{ .points = 10 },
            .height = .{ .points = 10 },
        },
        .fill = theme.accent,
        .radius = 5,
    });
}

fn add_keypad(builder: *gpuzi.Builder) !void {
    try builder.open_grid(
        .{ .style = .{ .width = .{ .points = 200 }, .gap = 6 } },
        .{ .columns = &.{ .{ .share = 1 }, .{ .share = 1 }, .{ .share = 1 } } },
    );
    var style = theme.text;
    style.alignment = .center;
    for ("123456789", 0..) |_, index| {
        try builder.leaf(.{
            .style = .{ .padding = .all(8) },
            .fill = theme.surface,
            .radius = theme.radius,
            .text = .{ .bytes = "123456789"[index..][0..1], .style = style },
        });
    }
    builder.close();
}

const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Page, 1)} };

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Boxes", .app_id = "org.example.boxes" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "boxes: a click chooses a folder, and everything is where it should be" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    const page = try ui.create(Page, .{});
    ui.show(page);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("Archive");
    try std.testing.expectEqual(2, ui.read(page).?.state.chosen);
    // The window is 900 by 600, and what is left beside the bar is shared by three.
    const today = person.find("Today").?;
    const later = person.find("Later").?;
    try expect(today.x > 180 and later.x > today.x);
    try std.testing.expectEqual(today.y, later.y);
    try expect(person.find("3 folders").?.y > 550);
    try expect(person.find("9").?.y > person.find("3").?.y);
}
