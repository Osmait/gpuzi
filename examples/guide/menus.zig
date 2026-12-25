//! A menu, the menu of the right button, a tooltip, and a small window of one's own over the rest.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Choice = enum(u32) { open, rename, delete, copy_name, copy_path, restore };

const entries = [_]gpuzi.MenuEntry{
    item("Open", .open),
    item("Rename", .rename),
    .{ .submenu = .{ .label = "Copy", .entries = &.{
        item("Its name", .copy_name),
        item("Its path", .copy_path),
    } } },
    .separator,
    item("Delete", .delete),
};

/// Of a file that is gone.
const entries_gone = [_]gpuzi.MenuEntry{item("Restore", .restore)};

fn item(label: []const u8, choice: Choice) gpuzi.MenuEntry {
    return .{ .item = .{ .label = label, .choice = @backingInt(choice) } };
}

/// What the menu of the right button is about.
const File = struct {
    state: struct {} = .{},

    pub fn describe(
        _: *const File,
        _: *const gpuzi.Context(File),
        builder: *gpuzi.Builder,
    ) !void {
        try builder.leaf(.{
            .style = .{ .padding = .all(16) },
            .fill = theme.surface,
            .text = .{ .bytes = "report.pdf", .style = theme.text },
        });
    }
};

/// A question over the window. It is a view, as everything that floats.
const Question = struct {
    const Context = gpuzi.Context(Question);

    state: struct { on_yes: gpuzi.Handler },

    pub fn answer(question: *Question, context: *Context) void {
        context.tell(question.state.on_yes);
    }

    pub fn describe(
        _: *const Question,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{
            .style = .{ .padding = .all(16), .gap = 12, .align_items = .start },
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
        });
        try builder.leaf(.{ .text = .{ .bytes = "Delete it?", .style = theme.text } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .padding = theme.padding },
            .fill = theme.hovered,
            .on_click = context.on(.answer),
            .text = .{ .bytes = "Yes, delete it", .style = theme.text },
        });
        builder.close();
    }
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        menu: gpuzi.Entity(gpuzi.MenuButton),
        file: gpuzi.Entity(gpuzi.ContextMenu),
        question: ?gpuzi.Entity(Question) = null,
        last: ?Choice = null,
        is_deleted: bool = false,
    },

    /// Both menus say here what was chosen.
    pub fn choose(page: *Page, context: *Context, choice: Choice) void {
        page.state.last = choice;
        if (choice == .delete) page.ask(context);
        if (choice == .restore) page.state.is_deleted = false;
        context.notify();
    }

    /// The right button was pressed, and the menu of the file is about to open.
    pub fn choose_entries(page: *Page, context: *Context) void {
        var file = context.lease(page.state.file).?;
        defer file.release();
        file.value.data.menu.entries = if (page.state.is_deleted) &entries_gone else &entries;
    }

    fn ask(page: *Page, context: *Context) void {
        if (page.state.question != null) return;
        // The list has room for one, and there is none now.
        page.state.question = context.create(Question, .{
            .state = .{ .on_yes = context.on(.delete) },
        }) catch unreachable;
    }

    pub fn delete(page: *Page, context: *Context) void {
        page.state.is_deleted = true;
        page.dismiss(context);
    }

    /// A press outside of the question.
    pub fn dismiss(page: *Page, context: *Context) void {
        const question = page.state.question orelse return;
        page.state.question = null;
        _ = context.destroy(question);
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 16, .align_items = .start } });
        try builder.leaf(.{ .view = page.state.menu.view() });
        try builder.leaf(.{ .view = page.state.file.view() });
        const last = if (page.state.last) |choice| @tagName(choice) else "nothing";
        var room: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&room, "chosen: {s}{s}", .{
            last, if (page.state.is_deleted) ", and it is gone" else "",
        }) catch unreachable;
        try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        if (page.state.question) |question| try builder.leaf(.{
            .view = question.view(),
            .floats = true,
            .on_click = context.on(.dismiss),
            .style = .{
                .position = .absolute,
                .inset = .{ .left = .{ .points = 200 }, .top = .{ .points = 120 } },
            },
        });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{
        .of(Page, 1),
        .of(File, 1),
        .of(Question, 1),
        .of(gpuzi.MenuButton, 1),
        .of(gpuzi.ContextMenu, 1),
        // One for the menu and one for its submenu.
        .of(gpuzi.Menu, 2),
        .of(gpuzi.Tooltip, 1),
        .of(gpuzi.TooltipText, 1),
    },
};

fn show_page(ui: *gpuzi.Ui) !void {
    const file = try ui.create(File, .{});
    const tooltip = try ui.create(gpuzi.Tooltip, .{
        .data = .{ .content = file.view(), .text = "Press the right button" },
    });
    const around = try ui.create(gpuzi.ContextMenu, .{
        .data = .{ .content = tooltip.view(), .menu = .{ .entries = &entries } },
    });
    const menu = try ui.create(gpuzi.MenuButton, .{
        .data = .{ .label = "File", .menu = .{ .entries = &entries } },
    });
    const page = try ui.create(Page, .{ .state = .{ .menu = menu, .file = around } });
    // The menu keeps a choice as a number, and the function takes the enum.
    const on_choose = page.on(.choose).by_number();
    var menu_lease = ui.lease(menu).?;
    defer menu_lease.release();
    menu_lease.value.state.on_choose = on_choose;
    var around_lease = ui.lease(around).?;
    defer around_lease.release();
    around_lease.value.state.on_choose = on_choose;
    around_lease.value.state.on_open = page.on(.choose_entries);
    ui.show(page);
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_page(&ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Menus", .app_id = "org.example.menus" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "menus: both menus choose, with the mouse and with the keyboard" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("File");
    try person.clicks("Rename");
    try expect(person.sees("chosen: rename"));
    try expect(!person.sees("Rename"));

    try person.clicks_with(.right, "report.pdf");
    try person.presses("up");
    try person.presses("up");
    try person.presses("right");
    try person.presses("down");
    try person.presses("enter");
    try expect(person.sees("chosen: copy_path"));
}

test "menus: the tooltip comes when the pointer rests there" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    const file = person.find("report.pdf").?;
    try person.does(&.{.{ .pointer_entered = .{ .x = file.x + 4, .y = file.y + 4 } }});
    try expect(!person.sees("Press the right button"));
    try person.waits(600);
    try expect(person.sees("Press the right button"));
}

test "menus: the question closes with a press outside of it, or does what it says" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("File");
    try person.clicks("Delete");
    try expect(person.sees("Delete it?"));
    try person.clicks_at(800, 500);
    try expect(!person.sees("Delete it?"));
    try person.clicks("File");
    try person.clicks("Delete");
    try person.clicks("Yes, delete it");
    try expect(person.sees("chosen: delete, and it is gone"));
}

test "menus: what can be done with the file depends on what became of it" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("File");
    try person.clicks("Delete");
    try person.clicks("Yes, delete it");
    try person.clicks_with(.right, "report.pdf");
    try expect(!person.sees("Rename"));
    try person.clicks("Restore");
    try person.clicks_with(.right, "report.pdf");
    try expect(person.sees("Rename"));
}
