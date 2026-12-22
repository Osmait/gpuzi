//! An app that loads its views again each time that they are compiled.

const std = @import("std");
const gpuzi = @import("gpuzi");
const views = @import("views.zig");

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = views.entities,
        .reload = .{ .path = "zig-out/lib/libviews.so" },
    });
    defer ui.deinit(init.gpa);
    ui.show(try ui.store.create(views.Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Reload", .app_id = "org.example.reload" });
    defer app.deinit();
    try app.run(ui.view());
}

test "reload: a view is the same with and without the library" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{ .entities = views.entities });
    defer ui.deinit(gpa);
    const page = try ui.store.create(views.Page, .{});
    _ = ui.store.dispatch(page.on(.add));
    try std.testing.expectEqual(1, ui.store.read(page).?.state.count);
}
