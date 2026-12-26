//! A window that lets the desktop through, blurred, with a card that has several shadows. The same
//! app paints itself into a picture: glass --picture FILE. A click in the window makes one of what
//! it shows, in glass.png.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const black: gpuzi.Color = .{ .red = 0, .green = 0, .blue = 0 };
const white: gpuzi.Color = .{ .red = 255, .green = 255, .blue = 255 };
const night: gpuzi.Color = .{ .red = 24, .green = 24, .blue = 37 };

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {} = .{},
    data: struct { gpa: std.mem.Allocator, io: std.Io },

    /// Nothing here is of the page.
    pub fn deinit(_: *Page) void {}

    pub fn ask(_: *Page, context: *Context) void {
        context.paint_window(.main, context.on(.save));
    }

    pub fn save(page: *Page, context: *Context, picture: gpuzi.WindowPicture) void {
        if (!picture.is_painted()) return std.log.warn("there is no picture", .{});
        page.write(picture, context.told()) catch |failure| {
            std.log.warn("the picture was not saved: {t}", .{failure});
        };
    }

    fn write(page: *Page, picture: gpuzi.WindowPicture, pixels: []const u8) !void {
        const image: gpuzi.ImageApp.Image = .{
            .width = picture.width,
            .height = picture.height,
            .pixels = pixels,
            .colors = if (picture.is_display_p3) .display_p3 else .srgb,
        };
        const file = try image.to_png(page.data.gpa);
        defer page.data.gpa.free(file);
        const place = std.Io.Dir.cwd();
        try place.writeFile(page.data.io, .{ .sub_path = "glass.png", .data = file });
    }

    pub fn describe(_: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .style = .{ .grow = 1, .padding = .all(40), .gap = 24 },
            .on_click = context.on(.ask),
        });
        try add_card(builder);
        try add_well(builder);
        builder.close();
    }
};

/// A shadow close to it, one far away, and a line of light on the inside of its edge.
fn add_card(builder: *gpuzi.Builder) !void {
    try builder.leaf(.{
        .style = .{ .grow = 1, .padding = .all(16) },
        .fill = theme.surface,
        .radius = 14,
        .paint = &.{ .shadows = gpuzi.BoxShadow.several(&.{
            .{ .y = 1, .blur = 3, .color = black.faded(0.5) },
            .{ .y = 12, .blur = 24, .spread = -4, .color = black.faded(0.4) },
            .{ .y = 1, .color = white.faded(0.15), .is_inside = true },
        }) },
        .text = .{ .bytes = "Over the desktop", .style = theme.text },
    });
}

/// Something that looks pressed into the window.
fn add_well(builder: *gpuzi.Builder) !void {
    try builder.leaf(.{
        .style = .{ .height = .{ .points = 60 } },
        .fill = black.faded(0.25),
        .radius = 10,
        .paint = &.{ .shadows = gpuzi.BoxShadow.several(&.{
            .{ .y = 2, .blur = 6, .color = black.faded(0.6), .is_inside = true },
        }) },
    });
}

const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Page, 1)} };

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{ .data = .{ .gpa = init.gpa, .io = init.io } }));
    if (words.len == 3 and std.mem.eql(u8, words[1], "--picture")) {
        return paint(init.gpa, init.io, &ui, words[2]);
    }
    try open(init.gpa, &ui);
}

fn open(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !void {
    var app: gpuzi.App = undefined;
    try app.init(gpa, .{
        .title = "Glass",
        .app_id = "org.example.glass",
        .size = .{ .width = 420, .height = 320 },
        // Without some transparency here nothing would be seen through it.
        .background = night.faded(0.6),
        .backdrop = .blurred,
    }, ui.view());
    defer app.deinit();
    try app.run();
}

fn paint(gpa: std.mem.Allocator, io: std.Io, ui: *gpuzi.Ui, path: []const u8) !void {
    var app: gpuzi.ImageApp = undefined;
    try app.init(gpa, .{ .size = .{ .width = 420, .height = 320 }, .scale_120 = 240 }, ui.view());
    defer app.deinit(gpa);
    const image = try app.draw(ui.view());
    const file = try image.to_png(gpa);
    defer gpa.free(file);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = file });
}

const Person = gpuzi.testing.Person;

test "glass: the card is there" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Page, .{ .data = .{ .gpa = gpa, .io = std.testing.io } }));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try std.testing.expect(person.sees("Over the desktop"));
}
