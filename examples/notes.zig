//! An editor of notes with menus, styles and a title bar of its own (`notes_view.zig`). The bar is
//! seen where the desktop draws none, such as GNOME, and with `--own-title-bar` always.
//!
//! notes [--validation] [--own-title-bar]

const std = @import("std");
const gpuzi = @import("gpuzi");

const view = @import("notes_view.zig");

const given: []const []const u8 = &.{
    @embedFile("notes_welcome.md"),
    "# Shopping\n- Bread\n- Coffee, the **dark** one\n- ~~Milk~~\n",
    "# Ideas\nA clock that only shows the hour.\n",
};

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var validation = false;
    var title_bar: gpuzi.TitleBarBy = .desktop;
    for (words[1..]) |word| {
        if (std.mem.eql(u8, word, "--validation")) {
            validation = true;
        } else if (std.mem.eql(u8, word, "--own-title-bar")) {
            title_bar = .app;
        } else return error.UnknownFlag;
    }
    var ui: gpuzi.Ui = try .init(init.gpa, view.options(.{}));
    defer ui.deinit(init.gpa);
    const notes = try view.create_notes(&ui, init.gpa, .{}, given);
    ui.show(notes);
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi notes",
        .app_id = "dev.gpuzi.notes",
        .size = view.size,
        .size_min = .{ .width = 560, .height = 320 },
        .title_bar = title_bar,
        .background = view.background,
        .vulkan = .{ .validation = validation, .complaints = &complaints },
    }, ui.view());
    const result = app.run();
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
