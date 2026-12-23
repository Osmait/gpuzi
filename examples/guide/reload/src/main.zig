//! An app that loads its views again each time that they are compiled.

const std = @import("std");
const gpuzi = @import("gpuzi");
const views = @import("views.zig");

/// `.so`, and `.dylib` on a Mac.
const ending = @import("builtin").target.dynamicLibSuffix();

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = views.entities,
        .reload = .{ .path = "zig-out/lib/libviews" ++ ending },
    });
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(views.Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Reload", .app_id = "org.example.reload" }, ui.view());
    defer app.deinit();
    try app.run();
}

test "reload: a view is the same with and without the library" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{ .entities = views.entities });
    defer ui.deinit(gpa);
    const page = try ui.create(views.Page, .{});
    _ = ui.inner.store.dispatch(page.on(.add));
    try std.testing.expectEqual(1, ui.read(page).?.state.count);
}
