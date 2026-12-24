//! An app for somebody who does not see it: a control made by hand, a table, and a line that says
//! how things went.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Row = struct { name: [:0]const u8, count: u32 };

const rows = [_]Row{ .{ .name = "Apples", .count = 12 }, .{ .name = "Pears", .count = 7 } };

const Page = struct {
    const Context = gpuzi.Context(Page);
    const stars_max = 5;

    state: struct { stars: u32 = 3, is_saved: bool = false } = .{},

    pub fn put_stars(page: *Page, context: *Context, wanted: f32) void {
        const stars = std.math.clamp(@round(wanted), 0, stars_max);
        page.state = .{ .stars = @intFromFloat(stars) };
        context.notify();
    }

    pub fn save(page: *Page, context: *Context) void {
        page.state.is_saved = true;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const style: gpuzi.Style = .{ .grow = 1, .padding = .all(24), .gap = 12 };
        try builder.open(.{ .style = style });
        try page.add_stars(context, builder);
        try add_table(builder);
        try builder.leaf(.{
            .key = 1,
            .on_click = context.on(.save),
            .text = .{ .bytes = "Save", .style = theme.text },
        });
        try builder.say(.{
            .role = .button,
            .description = "Keeps the stars for the next time",
            .shortcut = "Ctrl+S",
        });
        try page.add_status(builder);
        builder.close();
    }

    /// Only drawn, so without `say` nobody would know that it is there.
    fn add_stars(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const stars = page.state.stars;
        var room: [32]u8 = undefined;
        const words = "{d} of {d} stars";
        const said = std.fmt.bufPrint(&room, words, .{ stars, stars_max }) catch unreachable;
        try builder.open(.{ .style = .{ .direction = .row, .gap = 4 } });
        try builder.say(.{
            .role = .slider,
            .name = "How good it was",
            .value = .{
                .now = @floatFromInt(stars),
                .max = stars_max,
                .step = 1,
                .text = said,
                .on_set = context.on(.put_stars),
            },
        });
        for (0..stars_max) |star| try builder.leaf(.{
            .style = .{ .width = .{ .points = 16 }, .height = .{ .points = 16 } },
            .radius = 8,
            .fill = if (star < stars) theme.accent else theme.surface,
        });
        builder.close();
    }

    fn add_table(builder: *gpuzi.Builder) !void {
        try builder.open(.{});
        try builder.say(.{
            .role = .table,
            .name = "Fruit",
            .cells = .{ .rows = rows.len, .columns = 2 },
        });
        for (rows, 0..) |row, index| {
            const number: u32 = @intCast(index);
            var room: [16]u8 = undefined;
            const count = std.fmt.bufPrint(&room, "{d}", .{row.count}) catch unreachable;
            try builder.open(.{ .style = .{ .direction = .row, .gap = 12 } });
            try builder.say(.{ .role = .table_row });
            try builder.leaf(.{ .text = .{ .bytes = row.name, .style = theme.text } });
            try builder.say(.{ .role = .row_header, .cell = .{ .row = number, .column = 0 } });
            try builder.leaf(.{ .text = .{ .bytes = count, .style = theme.text } });
            try builder.say(.{ .role = .cell, .cell = .{ .row = number, .column = 1 } });
            builder.close();
        }
        builder.close();
    }

    /// It is said when it changes, also while the person is at something else.
    fn add_status(page: *const Page, builder: *gpuzi.Builder) !void {
        const words = if (page.state.is_saved) "Saved" else "Not saved yet";
        try builder.leaf(.{ .text = .{ .bytes = words, .style = theme.text } });
        try builder.say(.{ .role = .status });
    }
};

const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Page, 1)} };

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{}));
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Stars", .app_id = "org.example.stars" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;

test "it says that it was saved" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Page, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try std.testing.expect(person.sees("Not saved yet"));
    try person.clicks("Save");
    try std.testing.expect(!person.sees("Not saved yet"));
}
