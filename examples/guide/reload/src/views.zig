//! All that may change while the window is open.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

/// The app and the library have to agree on this list.
pub const entities: []const gpuzi.Kind = &.{.of(Page, 1)};

pub const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct { count: u32 = 0 } = .{},

    pub fn add(page: *Page, context: *Context) void {
        page.state.count += 1;
        context.notify();
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .center, .justify_content = .center } });
        var room: [32]u8 = undefined;
        const count = page.state.count;
        const label = std.fmt.bufPrint(&room, "Pressed {d}", .{count}) catch unreachable;
        try builder.leaf(.{
            .key = 1,
            .style = .{ .padding = theme.padding },
            .fill = theme.surface,
            .hovered_fill = theme.hovered,
            .on_click = context.on(.add),
            .text = .{ .bytes = label, .style = theme.text },
        });
        builder.close();
    }
};
