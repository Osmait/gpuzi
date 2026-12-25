//! Shows a screen or a window of another program, which the person chooses in a dialog.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { what: gpuzi.ScreenNews.What = .ended, size: [2]u16 = .{ 0, 0 } } = .{},

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .style = .{ .direction = .column, .padding = .all(24), .gap = 12 },
        });
        try builder.leaf(.{
            .style = .{ .grow = 1 },
            .image = .video(0),
            .paint = &.{ .fit = .contain },
        });
        const is_seen = page.state.what == .shown;
        try builder.leaf(.{
            .style = .{ .padding = .all(8), .align_self = .start },
            .text = .{ .bytes = if (is_seen) "Stop" else "Show a screen", .style = theme.text },
            .fill = theme.surface,
            .radius = 8,
            .on_click = if (is_seen) context.on(.stop) else context.on(.choose),
        });
        const size = page.state.size;
        var room: [32]u8 = undefined;
        const said = switch (page.state.what) {
            .shown => std.fmt.bufPrint(&room, "{d} by {d}", .{
                size[0],
                size[1],
            }) catch unreachable,
            .cancelled => "nothing was chosen",
            .too_large => "it is larger than what this app shows",
            .failed => "this desktop does not show its screens to apps",
            .ended => "no screen",
        };
        try builder.leaf(.{ .text = .{ .bytes = said, .style = theme.text } });
        builder.close();
    }

    pub fn choose(_: *Page, context: *Context) void {
        context.show_screen(.{ .video = 0 }, context.on(.heard));
    }

    /// The first time that it is seen, when its size changes, and when it ends.
    pub fn heard(page: *Page, context: *Context, news: gpuzi.ScreenNews) void {
        page.state.what = news.what;
        page.state.size = .{ news.width, news.height };
        context.notify();
    }

    pub fn stop(page: *Page, context: *Context) void {
        context.stop_screen(0);
        page.state.what = .ended;
        context.notify();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    // A screen of 4K. A Mac needs no room.
    .videos = .{ .{ .width_max = 3840, .height_max = 2160, .kind = .pixels }, null, null, null },
    .sources = .{ .desktop = .{ .name = "Screen", .id = "org.example.screen" } },
};

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Screen", .app_id = "org.example.screen" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "screen: the page says what became of it, which here a script says" {
    const gpa = std.testing.allocator;
    var scripted = options;
    // Nobody asks the desktop of who runs the test.
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Page, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("Show a screen");
    const shown: gpuzi.ScreenNews = .{ .what = .shown, .video = 0, .width = 1920, .height = 1080 };
    try person.hears(.{ .desktop = .{ .screen = shown } });
    try expect(person.sees("1920 by 1080"));
    try person.clicks("Stop");
    try expect(person.sees("no screen"));

    try person.clicks("Show a screen");
    try person.hears(.{ .desktop = .{ .screen = .{ .what = .cancelled, .video = 0 } } });
    try expect(person.sees("nothing was chosen"));
}
