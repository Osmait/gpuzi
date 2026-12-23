//! Every control of phase 6 in one window (`gallery_view.zig`). The select opens its list in a
//! popup, which leaves the window when the window is short.
//!
//! gallery [--validation]

const std = @import("std");
const gpuzi = @import("gpuzi");

const view = @import("gallery_view.zig");

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const validation = words.len > 1 and std.mem.eql(u8, words[1], "--validation");
    if (words.len > 1 and !validation) return error.UnknownFlag;
    var ui: gpuzi.Ui = try .init(init.gpa, view.options);
    defer ui.deinit(init.gpa);
    const gallery = try view.create_gallery(&ui, init.gpa);
    ui.show(gallery);
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "gpuzi gallery",
        .app_id = "dev.gpuzi.gallery",
        .size = view.size,
        .background = view.background,
        .vulkan = .{ .validation = validation, .complaints = &complaints },
    }, ui.view());
    const result = app.run();
    app.deinit();
    try result;
    if (complaints > 0) return error.ValidationComplained;
}
