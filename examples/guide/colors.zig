//! A field that takes the colors that the person prefers in the whole desktop.

const std = @import("std");
const gpuzi = @import("gpuzi");

const dark: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };
const light: gpuzi.Color = .{ .red = 239, .green = 241, .blue = 245 };

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { field: gpuzi.Entity(gpuzi.TextField) },

    pub fn recolor(page: *Page, context: *Context, scheme: gpuzi.ColorScheme) void {
        var field = context.lease(page.state.field) orelse return;
        defer field.release();
        const letters = if (scheme == .light) dark else light;
        field.value.data.options.text.color = letters;
        field.value.data.options.caret_color = letters;
        field.context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        // What only paints with the colors asks here, and needs nothing else.
        const behind = if (context.color_scheme() == .light) light else dark;
        try builder.open(.{ .style = .{ .grow = 1, .padding = .all(24) }, .fill = behind });
        try builder.leaf(.{ .view = page.state.field.view() });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{ .of(Page, 1), .of(gpuzi.TextField, 1) },
    // Without it nobody asks the desktop, and the scheme is always `.unknown`.
    .sources = .{ .desktop = .{ .name = "Colors", .id = "org.example.colors" } },
};

fn show_page(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !gpuzi.Entity(Page) {
    var made: gpuzi.TextField = try .init(gpa, .{
        .placeholder = "Write here",
        .text = .{ .size = 14, .color = light },
        .caret_color = light,
    });
    const field = ui.create(gpuzi.TextField, made) catch |failure| {
        made.deinit();
        return failure;
    };
    const page = try ui.create(Page, .{ .state = .{ .field = field } });
    ui.show(page);
    ui.hear_color_scheme(page.on(.recolor));
    return page;
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    _ = try show_page(init.gpa, &ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Colors", .app_id = "org.example.colors" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;

test "colors: the field takes the colors of the desktop, each time that they change" {
    const gpa = std.testing.allocator;
    var scripted = options;
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    const page = try show_page(gpa, &ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    const field = ui.read(page).?.state.field;
    try person.hears(.{ .desktop = .{ .color_scheme = .light } });
    try std.testing.expectEqual(dark, ui.read(field).?.data.options.text.color);
    try person.hears(.{ .desktop = .{ .color_scheme = .dark } });
    try std.testing.expectEqual(light, ui.read(field).?.data.options.text.color);
}
