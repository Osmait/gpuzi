//! A form: a field, a check box, a select and a button, with shortcuts and the focus.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const plans = [_][]const u8{ "Free", "Team", "Company" };

const Action = enum { save, clear };

const Form = struct {
    const Context = gpuzi.Context(Form);
    const page_key = 1;

    state: struct {
        name: gpuzi.Entity(gpuzi.TextField),
        news: gpuzi.Entity(gpuzi.CheckBox),
        plan: gpuzi.Entity(gpuzi.Select),
        save: gpuzi.Entity(gpuzi.Button),
        saved_count: u32 = 0,
    },

    /// Also when somebody chooses another plan: what is under the form says all of it.
    pub fn changed(_: *Form, context: *Context) void {
        context.notify();
    }

    pub fn save(form: *Form, context: *Context) void {
        form.state.saved_count += 1;
        context.notify();
    }

    /// What the shortcuts do.
    pub fn act(form: *Form, context: *Context, action: Action) void {
        switch (action) {
            .save => form.save(context),
            .clear => form.clear(context),
        }
    }

    fn clear(form: *Form, context: *Context) void {
        var name = context.lease(form.state.name) orelse return;
        defer name.release();
        // Nothing is always short enough.
        name.value.set_text(&name.context, "") catch unreachable;
        context.ask_focus_of(form.state.name, gpuzi.TextField.key);
        context.notify();
    }

    pub fn describe(form: *const Form, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .key = page_key,
            .style = .{ .padding = .all(24), .gap = 12, .align_items = .start },
            .keys = &.{ .answers = context.answers(Action, std.enums.values(Action), .act) },
        });
        try builder.leaf(.{
            .style = .{ .width = .{ .points = 240 } },
            .view = form.state.name.view(),
        });
        try builder.leaf(.{ .view = form.state.news.view() });
        try builder.leaf(.{ .view = form.state.plan.view() });
        try builder.leaf(.{ .view = form.state.save.view() });
        var room: [256]u8 = undefined;
        try builder.leaf(.{ .text = .{
            .bytes = form.summary(context, &room),
            .style = theme.text,
        } });
        builder.close();
    }

    fn summary(form: *const Form, context: *const Context, room: []u8) []const u8 {
        const name = context.read(form.state.name).?.text();
        const plan = plans[context.read(form.state.plan).?.state.chosen];
        const news = if (context.read(form.state.news).?.state.is_on) "with" else "without";
        // The field takes 64 bytes at most, so it fits.
        return std.fmt.bufPrint(room, "{s}, {s}, {s} news, saved {d}", .{
            name, plan, news, form.state.saved_count,
        }) catch unreachable;
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{
        .of(Form, 1),
        .of(gpuzi.TextField, 1),
        .of(gpuzi.CheckBox, 1),
        .of(gpuzi.Select, 1),
        // What a select opens is an entity too.
        .of(gpuzi.SelectList, 1),
        .of(gpuzi.Button, 1),
    },
    .shortcuts = gpuzi.shortcuts(Action, .{
        .{ "primary+s", .save },
        .{ "primary+l", .clear },
    }),
};

fn create_field(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !gpuzi.Entity(gpuzi.TextField) {
    var field: gpuzi.TextField = try .init(gpa, .{
        .bytes_max = 64,
        .placeholder = "Name",
        .text = theme.text,
        .caret_color = theme.text.color,
        .border_focused = theme.focus,
        .box = .{
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .radius = theme.radius,
            .border_width = 1,
            .border_color = theme.border,
        },
    });
    // It is of the store only once it is there.
    errdefer field.deinit();
    return ui.create(gpuzi.TextField, field);
}

fn show_form(gpa: std.mem.Allocator, ui: *gpuzi.Ui) !void {
    const name = try create_field(gpa, ui);
    const news = try ui.create(gpuzi.CheckBox, .{ .data = .{ .label = "Send me news" } });
    const plan = try ui.create(gpuzi.Select, .{
        .data = .{ .options = &plans, .name = "Plan" },
    });
    const save = try ui.create(gpuzi.Button, .{ .data = .{ .label = "Save" } });
    const form = try ui.create(Form, .{
        .state = .{ .name = name, .news = news, .plan = plan, .save = save },
    });
    connect(ui, form);
    ui.show(form);
    ui.ask_focus(name, gpuzi.TextField.key);
}

/// The controls are made before the form, so each one hears of it here.
fn connect(ui: *gpuzi.Ui, form: gpuzi.Entity(Form)) void {
    const state = ui.read(form).?.state;
    var name = ui.lease(state.name).?;
    defer name.release();
    name.value.state.on_change = form.on(.changed);
    name.value.state.on_submit = form.on(.save);
    var news = ui.lease(state.news).?;
    defer news.release();
    news.value.state.on_change = form.on(.changed).ignoring(bool);
    var plan = ui.lease(state.plan).?;
    defer plan.release();
    plan.value.state.on_change = form.on(.changed).ignoring(u32);
    var save = ui.lease(state.save).?;
    defer save.release();
    save.value.state.on_press = form.on(.save);
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_form(init.gpa, &ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Form", .app_id = "org.example.form" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = gpuzi.testing.Person;
const expect = std.testing.expect;

test "form: it is filled with the keyboard and with the mouse" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_form(gpa, &ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    // The field has the focus from the start.
    try person.writes("Ada");
    try expect(person.sees("Ada, Free, without news, saved 0"));
    try person.presses("tab");
    try person.presses("space");
    try expect(person.sees("Ada, Free, with news, saved 0"));
    try person.presses("tab");
    try person.presses("down");
    try expect(person.sees("Ada, Team, with news, saved 0"));
    try person.clicks("Save");
    try person.presses("primary+s");
    try expect(person.sees("Ada, Team, with news, saved 2"));
    try person.presses("primary+l");
    try person.writes("Bo");
    try person.presses("enter");
    try expect(person.sees("Bo, Team, with news, saved 3"));
}

test "form: the list of the select opens with a click" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_form(gpa, &ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    try person.clicks("Plan");
    try person.clicks("Company");
    try expect(person.sees(", Company, without news, saved 0"));
}

test "form: what a screen reader finds is what the file says" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_form(gpa, &ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try person.writes("Ada");
    try person.clicks("Plan");

    var tree: std.Io.Writer.Allocating = .init(gpa);
    defer tree.deinit();
    try person.write_tree(&tree.writer, .{});
    try std.testing.expectEqualStrings(@embedFile("form.tree"), tree.written());
}
