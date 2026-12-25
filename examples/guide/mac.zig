//! What only a Mac has: the menus at the top of the screen, links, recent files, and a window that
//! says of which document it is. Elsewhere the same app runs without them.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Action = enum { open, save };

const menus: gpuzi.AppMenus = .{
    .bar = &.{
        .{ .title = "Notes", .items = &.{
            .{ .system = .{ .title = "About Notes", .does = .about } },
            .line,
            .{ .system = .{ .title = "Hide Notes", .does = .hide } },
            .{ .system = .{ .title = "Quit Notes", .does = .quit } },
        } },
        .{ .title = "File", .items = &.{
            .of("Open…", Action.open),
            .of("Save", Action.save),
        } },
        .{ .title = "Window", .items = &.{
            .{ .system = .{ .title = "Minimize", .does = .minimize } },
        } },
    },
    .dock = &.{.of("Open…", Action.open)},
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        path: [512]u8 = @splat(0),
        path_size: u32 = 0,
        has_changes: bool = false,
    } = .{},

    pub fn answer(page: *Page, context: *Context, action: Action) void {
        switch (action) {
            .open => context.choose_files(.{ .title = "Open" }, context.on(.opened)),
            .save => page.mark(context, false),
        }
    }

    pub fn opened(page: *Page, context: *Context, answered: gpuzi.FilesAnswer) void {
        if (answered != .chosen) return;
        var paths = context.told_paths();
        page.show(context, paths.next() orelse return);
    }

    /// A link of the app, or a file that was let go over its icon, as `file://`.
    pub fn take_links(page: *Page, context: *Context) void {
        var links = context.told_links();
        while (links.next()) |link| {
            const written = std.mem.cutPrefix(u8, link, "file://") orelse continue;
            // A link writes a space as `%20`, and an ñ as `%C3%B1`.
            var room: [3 * 512]u8 = undefined;
            if (written.len > room.len) continue;
            page.show(context, std.Uri.percentDecodeBackwards(&room, written));
        }
    }

    fn show(page: *Page, context: *Context, path: []const u8) void {
        const state = &page.state;
        if (path.len > state.path.len) return;
        @memcpy(state.path[0..path.len], path);
        state.path_size = @intCast(path.len);
        context.add_recent_file(path);
        // Its icon is in the title bar, and can be dragged from there.
        context.tell_document(path);
        page.mark(context, true);
    }

    fn mark(page: *Page, context: *Context, has_changes: bool) void {
        page.state.has_changes = has_changes;
        // A dot in the button that closes.
        context.ask_window(.{ .edited = has_changes });
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const path = page.state.path[0..page.state.path_size];
        try builder.open(.{
            .style = .{ .grow = 1, .padding = .all(24) },
            .keys = &.{ .answers = context.answers(Action, &.{ .open, .save }, .answer) },
        });
        try builder.leaf(.{ .text = .{
            .bytes = if (path.len > 0) path else "Nothing open",
            .style = theme.text,
        } });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    .sources = .{ .desktop = .{ .name = "Notes" } },
    .shortcuts = gpuzi.shortcuts(Action, .{
        .{ "primary+o", .open },
        .{ "primary+s", .save },
    }),
};

fn start(ui: *gpuzi.Ui) !void {
    const page = try ui.create(Page, .{});
    ui.show(page);
    ui.set_menus(menus);
    ui.hear_links(page.on(.take_links));
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try start(&ui);
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "Notes",
        .app_id = "org.example.notes",
        // Its windows may be tabs of one, as the person says in the settings of the system.
        .mac = .{ .tabs = true },
    }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;

test "a file that the system gives is shown, and saved with the menu" {
    const gpa = std.testing.allocator;
    var scripted = options;
    // There is no desktop here: what one would say is in the script.
    scripted.sources.is_scripted = true;
    var ui: gpuzi.Ui = try .init(gpa, scripted);
    defer ui.deinit(gpa);
    try start(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try std.testing.expect(person.sees("Nothing open"));
    try person.hears(.{ .desktop = .{ .links = "file:///tmp/one\x00" } });
    try std.testing.expect(person.sees("/tmp/one"));
    // As the system writes a space and an accent in a link.
    try person.hears(.{ .desktop = .{ .links = "file:///tmp/my%20notes.txt\x00" } });
    try std.testing.expect(person.sees("/tmp/my notes.txt"));
    try person.hears(.{ .desktop = .{ .links = "file:///tmp/a%C3%B1o.txt\x00" } });
    try std.testing.expect(person.sees("/tmp/año.txt"));
    // A name may have the sign itself.
    try person.hears(.{ .desktop = .{ .links = "file:///tmp/100%25.txt\x00" } });
    try std.testing.expect(person.sees("/tmp/100%.txt"));
    try person.hears(.{ .desktop = .{ .menu = .of(Action.save) } });
}
