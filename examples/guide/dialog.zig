//! A question that has to be answered before anything else in the window.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// What the dialog shows under its title. It is a view, as everything that a dialog shows.
const Question = struct {
    const Context = gpuzi.Context(Question);

    state: struct {
        no: gpuzi.Entity(gpuzi.Button),
        yes: gpuzi.Entity(gpuzi.Button),
    },

    pub fn describe(
        question: *const Question,
        _: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        try builder.open(.{ .style = .{ .gap = 16 } });
        try builder.leaf(.{ .text = .{ .bytes = "It cannot be undone.", .style = theme.text } });
        try builder.open(.{ .style = .{ .direction = .row, .gap = 8, .justify_content = .end } });
        try builder.leaf(.{ .view = question.state.no.view() });
        try builder.leaf(.{ .view = question.state.yes.view() });
        builder.close();
        builder.close();
    }
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        remove: gpuzi.Entity(gpuzi.Button),
        question: gpuzi.Entity(Question),
        dialog: ?gpuzi.Entity(gpuzi.Dialog) = null,
        is_deleted: bool = false,
    },

    pub fn ask(page: *Page, context: *Context) void {
        if (page.state.dialog != null) return;
        // The list has room for one, and there is none now.
        page.state.dialog = context.create(gpuzi.Dialog, .{
            .state = .{ .on_close = context.on(.close) },
            .data = .{ .title = "Delete it?", .content = page.state.question.view() },
        }) catch unreachable;
        context.notify();
    }

    /// Escape, or the button that says no.
    pub fn close(page: *Page, context: *Context) void {
        const dialog = page.state.dialog orelse return;
        page.state.dialog = null;
        _ = context.destroy(dialog);
        context.notify();
    }

    pub fn delete(page: *Page, context: *Context) void {
        page.state.is_deleted = true;
        page.close(context);
    }

    pub fn describe(page: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1, .padding = .all(24), .gap = 16 } });
        const text = if (page.state.is_deleted) "The file is gone" else "report.pdf";
        try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        try builder.leaf(.{ .view = page.state.remove.view() });
        // The last one in the view of the window, so it covers all of it.
        if (page.state.dialog) |dialog| try builder.leaf(.{
            .view = dialog.view(),
            .style = gpuzi.Dialog.over,
        });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{
        .of(Page, 1),
        .of(Question, 1),
        .of(gpuzi.Dialog, 1),
        .of(gpuzi.Button, 3),
    },
};

fn show_page(ui: *gpuzi.Ui) !void {
    const remove = try button(ui, "Delete");
    const no = try button(ui, "Keep it");
    const yes = try button(ui, "Yes, delete it");
    const question = try ui.create(Question, .{ .state = .{ .no = no, .yes = yes } });
    const page = try ui.create(Page, .{ .state = .{ .remove = remove, .question = question } });
    tell(ui, remove, page.on(.ask));
    tell(ui, no, page.on(.close));
    tell(ui, yes, page.on(.delete));
    ui.show(page);
}

fn button(ui: *gpuzi.Ui, label: []const u8) !gpuzi.Entity(gpuzi.Button) {
    return ui.create(gpuzi.Button, .{ .data = .{ .label = label } });
}

fn tell(ui: *gpuzi.Ui, which: gpuzi.Entity(gpuzi.Button), handler: gpuzi.Handler) void {
    var lease = ui.lease(which).?;
    defer lease.release();
    lease.value.state.on_press = handler;
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_page(&ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Dialog", .app_id = "org.example.dialog" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "dialog: the question waits for an answer, with the keyboard alone" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.presses("tab");
    try person.presses("enter");
    try expect(person.sees("Delete it?"));
    // What is behind is not there for a screen reader.
    try expect(!person.sees("report.pdf"));
    try person.presses("escape");
    try expect(!person.sees("Delete it?"));
    try expect(person.sees("report.pdf"));

    // The button has the focus again. Inside, tab goes from one answer to the other.
    try person.presses("enter");
    try person.presses("tab");
    try person.presses("enter");
    try expect(person.sees("The file is gone"));
}
