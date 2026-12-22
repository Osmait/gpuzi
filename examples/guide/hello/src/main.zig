//! The smallest window: one view with one text.

const std = @import("std");
const gpuzi = @import("gpuzi");

const white: gpuzi.Color = .{ .red = 255, .green = 255, .blue = 255 };

const Hello = struct {
    const Context = gpuzi.Context(Hello);

    state: struct {} = .{},

    pub fn describe(_: *const Hello, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .style = .{ .align_items = .center, .justify_content = .center },
        });
        try builder.leaf(.{ .text = .{
            .bytes = "Hello",
            .style = .{ .size = 32, .color = white },
        } });
        builder.close();
    }
};

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, .{ .entities = &.{.of(Hello, 1)} });
    defer ui.deinit(init.gpa);
    ui.show(try ui.store.create(Hello, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Hello", .app_id = "org.example.hello" });
    defer app.deinit();
    try app.run(ui.view());
}

test "hello: it draws its five letters" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{ .entities = &.{.of(Hello, 1)} });
    defer ui.deinit(gpa);
    ui.show(try ui.store.create(Hello, .{}));

    var app: gpuzi.HeadlessApp = try .init(gpa, .{});
    defer app.deinit(gpa);
    try app.run(ui.view(), &.{ .{ .time_ns = 1 }, .{ .time_ns = 2 } });
    var letters: u32 = 0;
    for (app.shown()) |shape| letters += @intFromBool(shape.kind == .letter);
    try std.testing.expectEqual(5, letters);
}
