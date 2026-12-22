//! Does again what somebody did in the search tool, from the file of `search --record FILE`. It
//! needs no desktop, and says where the tool ended.

const std = @import("std");
const gpuzi = @import("gpuzi");
const Tool = @import("search.zig").Tool;

/// Some hours of use.
pub const bytes_max = 4 << 20;

pub fn replay(init: std.process.Init, path: []const u8) !void {
    const arena = init.arena.allocator();
    const limit: std.Io.Limit = .limited(bytes_max + 1);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, limit);
    const loaded: gpuzi.testing.Loaded = try .load(bytes);
    const tool = try arena.create(Tool);
    try tool.init(init.gpa, .{});
    defer tool.deinit(init.gpa);
    var app: gpuzi.testing.HeadlessApp = try .init(init.gpa, .{});
    defer app.deinit(init.gpa);
    try app.replay(tool.ui.view(), loaded);
    const state = &tool.ui.read(tool.search).?.state;
    std.debug.print("{d} frames. Written: \"{s}\". {d} records match, row {d} is chosen", .{
        app.frame_count,
        tool.ui.read(tool.field).?.text(),
        state.matches_count,
        state.selected,
    });
    if (state.opened) |record| std.debug.print(", opened: {s}", .{tool.records.name(record)});
    std.debug.print(".\n", .{});
}
