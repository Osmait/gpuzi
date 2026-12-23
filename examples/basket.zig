//! A basket and the shelf that fills it: a counter, and a list that scrolls. Boxes with corners,
//! borders and shadows, letters, the mouse, the wheel and keys, with the same source on Linux and
//! on a Mac.

const std = @import("std");
const basket_view = @import("basket_view.zig");
const gpuzi = @import("gpuzi");

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, basket_view.options);
    defer ui.deinit(init.gpa);
    _ = try basket_view.prepare(&ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi basket",
        .app_id = "dev.gpuzi.basket",
        .size = .{ .width = 480, .height = 560 },
        .size_min = .{ .width = 320, .height = 360 },
        .background = basket_view.background,
    }, ui.view());
    defer app.deinit();
    try app.run();
}
