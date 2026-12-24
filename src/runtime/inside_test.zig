//! A row whose button is there only while the pointer is inside of it.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;

fn moment(step: u64, input: ?platform.Input) platform.Moment {
    const event: ?platform.Event = if (input) |some| .{ .input = some } else null;
    return .{ .time_ns = step * 20 * std.time.ns_per_ms, .event = event };
}

const Page = struct {
    const Context = core.Context(Page);

    state: struct { is_inside: bool = false, clicks: u32 = 0, tips: u32 = 0 } = .{},

    pub fn point(page: *Page, context: *Context, hovered: core.Hovered) void {
        page.state.is_inside = hovered.is_over;
        context.notify();
    }

    pub fn tip(page: *Page, _: *Context, hovered: core.Hovered) void {
        page.state.tips += @intFromBool(hovered.is_over);
    }

    pub fn click(page: *Page, _: *Context) void {
        page.state.clicks += 1;
    }

    pub fn describe(page: *const Page, context: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .column, .align_items = .start } });
        try builder.open(.{
            .key = 1,
            .style = .{
                .width = .{ .points = 100 },
                .height = .{ .points = 40 },
                .justify_content = .end,
                .direction = .row,
            },
            .keys = &.{ .on_inside = context.on_hover(.point, 1) },
        });
        if (page.state.is_inside) try builder.leaf(.{
            .key = 2,
            .style = .{ .width = .{ .points = 40 }, .height = .{ .points = 40 } },
            .on_click = context.on(.click),
            .keys = &.{ .on_hover = context.on_hover(.tip, 2) },
        });
        builder.close();
        builder.close();
    }
};

test "inside: a button that is only there under the pointer is pressed" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Page, 1)},
        .limits = .{ .nodes = 8, .keys = 4 },
        .fonts = null,
    });
    defer ui.deinit(allocator);
    const page = try ui.store.create(Page, .{});
    ui.show(page);
    const size: platform.Size = .{ .width = 100, .height = 120 };
    var app: HeadlessApp = try .init(allocator, .{ .size = size });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{
        moment(1, null),
        moment(2, .{ .pointer_entered = .{ .x = 5, .y = 5 } }),
        moment(3, null),
        // Over the button, which hears the pointer too, for what it says of itself.
        moment(4, .{ .pointer_moved = .{ .x = 80, .y = 5 } }),
        moment(5, .{ .button_pressed = .left }),
        moment(6, null),
        moment(7, .{ .button_released = .left }),
        moment(8, null),
        moment(9, .{ .pointer_moved = .{ .x = 5, .y = 90 } }),
        moment(10, null),
    });
    const state = ui.store.read(page).?.state;
    // The button was there when it was let go, or there would be no click.
    try std.testing.expectEqual(1, state.clicks);
    try std.testing.expectEqual(1, state.tips);
    try std.testing.expect(!state.is_inside);
}
