//! The program of the README: a number and a button.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Counter = struct {
    const Context = gpuzi.Context(Counter);

    state: struct { count: u32 = 0 } = .{},

    pub fn press(counter: *Counter, context: *Context) void {
        counter.state.count += 1;
        context.notify();
    }

    pub fn describe(
        counter: *const Counter,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        var room: [32]u8 = undefined;
        const said = std.fmt.bufPrint(&room, "Pressed {d} times", .{
            counter.state.count,
        }) catch unreachable;
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 12, .align_items = .start } });
        try builder.leaf(.{ .text = .{ .bytes = said, .style = theme.text } });
        try builder.leaf(.{
            .key = 1,
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .hovered_fill = theme.hovered,
            .radius = theme.radius,
            .on_click = context.on(.press),
            .text = .{ .bytes = "Press me", .style = theme.text },
        });
        builder.close();
    }
};

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, .{ .entities = &.{.of(Counter, 1)} });
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Counter, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Counter", .app_id = "org.example.counter" }, ui.view());
    defer app.deinit();
    try app.run();
}

test "first: the button counts" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{ .entities = &.{.of(Counter, 1)} });
    defer ui.deinit(gpa);
    ui.show(try ui.create(Counter, .{}));
    var person: gpuzi.testing.Person = try .init(gpa, &ui);
    defer person.deinit();

    try std.testing.expect(person.sees("Pressed 0 times"));
    try person.clicks("Press me");
    try std.testing.expect(person.sees("Pressed 1 times"));
}
