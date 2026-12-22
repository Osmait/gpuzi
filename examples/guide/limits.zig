//! Limits: how an app asks for more or less, and what it does when its own ones are used up.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const notes_max = 3;

const Note = struct {
    state: struct { number: u32 },

    pub fn describe(
        note: *const Note,
        _: *const gpuzi.Context(Note),
        builder: *gpuzi.Builder,
    ) !void {
        var room: [32]u8 = undefined;
        const number = note.state.number;
        const text = std.fmt.bufPrint(&room, "note {d}", .{number}) catch unreachable;
        try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
    }
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        notes: [notes_max]?gpuzi.Entity(Note) = @splat(null),
        count: u32 = 0,
        is_full: bool = false,
    } = .{},

    pub fn add(page: *Page, context: *Context) void {
        const state = &page.state;
        context.notify();
        const number = state.count + 1;
        const note = context.create(Note, .{ .state = .{ .number = number } }) catch {
            state.is_full = true;
            return;
        };
        state.notes[state.count] = note;
        state.count += 1;
    }

    pub fn remove(page: *Page, context: *Context) void {
        const state = &page.state;
        if (state.count == 0) return;
        state.count -= 1;
        // Its place is free again only after this.
        _ = context.destroy(state.notes[state.count].?);
        state.notes[state.count] = null;
        state.is_full = false;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 8, .align_items = .start } });
        for ([_][]const u8{ "Add", "Remove" }, 1.., [_]gpuzi.Handler{
            context.on(.add), context.on(.remove),
        }) |label, key, on_click| try builder.leaf(.{
            .key = key,
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .on_click = on_click,
            .text = .{ .bytes = label, .style = theme.text },
        });
        for (page.state.notes[0..page.state.count]) |note| {
            try builder.leaf(.{ .view = note.?.view() });
        }
        if (page.state.is_full) {
            const text = "There is room for three notes";
            try builder.leaf(.{ .text = .{ .bytes = text, .style = theme.text } });
        }
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{
    .entities = &.{ .of(Page, 1), .of(Note, notes_max) },
    // What one window may have at once. The rest stays as it is by default.
    .limits = .{ .nodes = 1_024, .texts = 256, .glyphs = 16_384 },
};

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.store.create(Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "Limits",
        .app_id = "org.example.limits",
        // Of what is drawn, which is of the app and not of the interface.
        .limits = .{ .primitives_max = 8_192 },
    });
    defer app.deinit();
    try app.run(ui.view());
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "limits: the app says that it is full, and has room again" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.store.create(Page, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    for (0..notes_max) |_| try person.clicks("Add");
    try expect(!person.sees("There is room for three notes"));
    try person.clicks("Add");
    try expect(person.sees("note 3") and person.sees("There is room for three notes"));
    try person.clicks("Remove");
    try person.clicks("Add");
    try expect(person.sees("note 3") and !person.sees("There is room for three notes"));
}
