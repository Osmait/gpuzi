//! What the desktop does for an app: a dialog of files, a link, a notice and the clipboard.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Wish = enum { open, show, link, notice, copy, paste, sign_in };

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        /// What was chosen or pasted, as much as fits.
        kept: [512]u8 = undefined,
        kept_size: u32 = 0,
        answer: ?gpuzi.FilesAnswer = null,
    } = .{},

    pub fn ask(page: *Page, context: *Context, wish: Wish) void {
        switch (wish) {
            .open => context.choose_files(.{
                .kind = .open,
                .title = "Open a picture",
                .filters = &.{.{ .name = "Pictures", .patterns = &.{ "*.png", "*.jpg" } }},
            }, context.on(.answered)),
            .show => context.open_file(page.text()),
            .link => context.open_link("https://example.org/"),
            .notice => _ = context.show_notice(.{ .title = "It is done" }, context.on(.noticed)),
            .copy => context.copy(page.text()),
            .paste => context.ask_paste(context.on(.pasted)),
            .sign_in => context.find_secret("https://example.org/", context.on(.signed_in)),
        }
    }

    pub fn signed_in(page: *Page, context: *Context, answer: gpuzi.SecretAnswer) void {
        // `told_secret().secret` is the password, which is wiped when this returns.
        page.keep(if (answer == .done) context.told_secret().account else "Nobody signed in");
        context.notify();
    }

    pub fn answered(page: *Page, context: *Context, answer: gpuzi.FilesAnswer) void {
        page.state.answer = answer;
        var paths = context.told_paths();
        page.keep(paths.next() orelse "");
        context.notify();
    }

    pub fn pasted(page: *Page, context: *Context, answer: gpuzi.PasteAnswer) void {
        page.keep(if (answer == .pasted) context.told() else "Nothing to paste");
        context.notify();
    }

    /// The bytes that come with a call are gone when the function returns.
    fn keep(page: *Page, bytes: []const u8) void {
        const size = @min(bytes.len, page.state.kept.len);
        @memcpy(page.state.kept[0..size], bytes[0..size]);
        page.state.kept_size = @intCast(size);
    }

    pub fn noticed(_: *Page, _: *Context, news: gpuzi.NoticeNews) void {
        // Somebody pressed it, or it is gone. Here nobody cares.
        _ = news;
    }

    fn text(page: *const Page) []const u8 {
        return page.state.kept[0..page.state.kept_size];
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 12, .align_items = .start } });
        const labels = [_][]const u8{
            "Open a file", "Show it", "Open a link", "Show a notice", "Copy", "Paste", "Sign in",
        };
        for (std.enums.values(Wish), labels) |wish, label| {
            try builder.leaf(.{
                .key = 1 + @as(u64, @backingInt(wish)),
                .style = .{ .padding = theme.padding },
                .fill = theme.surface,
                .hovered_fill = theme.hovered,
                .on_click = context.on_with(.ask, wish),
                .text = .{ .bytes = label, .style = theme.text },
            });
        }
        const said = if (page.state.answer) |answer| switch (answer) {
            .chosen => "a file was chosen",
            .cancelled => "nothing was chosen",
            .failed => "there is no dialog of files here",
        } else "nobody has asked yet";
        try builder.leaf(.{ .text = .{ .bytes = said, .style = theme.text } });
        try builder.leaf(.{ .text = .{ .bytes = page.text(), .style = theme.text } });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    // Without it, asking for files, a link or a notice stops the program.
    .sources = .{ .desktop = .{ .name = "Files", .id = "org.example.files" } },
};

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Files", .app_id = "org.example.files" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "files: the page shows what was chosen, which here a script says" {
    const gpa = std.testing.allocator;
    var scripted = options;
    // Nobody asks the desktop of who runs the test.
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Page, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("Open a file");
    try person.hears(.{
        .desktop = .{
            .files = .{
                .window = .main,
                .answer = .chosen,
                // Each path ends with a zero.
                .paths = "/tmp/a picture.png\x00",
            },
        },
    });
    try expect(person.sees("/tmp/a picture.png"));
    try person.clicks("Copy");

    try person.clicks("Open a file");
    try person.hears(.{ .desktop = .{ .files = .{ .window = .main, .answer = .cancelled } } });
    try expect(person.sees("nothing was chosen"));
    try expect(!person.sees("/tmp/a picture.png"));
    try person.clicks("Paste");
    try expect(person.sees("/tmp/a picture.png"));
}
