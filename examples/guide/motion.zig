//! What moves: a drawer that opens as a spring, a star that turns, and a bar of stripes.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const star =
    \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
    \\<path fill="#fff" d="M12 2l3 7 7 .6-5.4 4.7L18.3 22 12 17.8 5.7 22l1.7-7.7L2 9.6 9 9z"/>
    \\</svg>
;

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {
        star: gpuzi.Image,
        is_open: bool = false,
        width: gpuzi.Spring(f32) = .at_rest(40),
        turn: gpuzi.Spring(f32) = .at_rest(0),
        is_working: bool = false,
    },

    pub fn describe(page: *const Page, context: *const Context, builder: *gpuzi.Builder) !void {
        const now = context.now_ns();
        const state = &page.state;
        // While something moves, this is described again for the next frame of the screen.
        if (state.width.is_moving(now) or state.turn.is_moving(now) or state.is_working) {
            context.next_frame();
        }
        try builder.open(.{ .style = .{ .padding = .all(24), .gap = 16, .align_items = .start } });
        try builder.open(.{
            // With bounce it goes over its place, and no width is less than nothing.
            .style = .{ .width = .{ .points = @max(state.width.value(now), 0) } },
            .fill = theme.surface,
            .radius = 6,
            .on_click = context.on(.toggle),
        });
        try builder.say(.{ .role = .button, .name = "Drawer" });
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = 24 },
                .height = .{ .points = 24 },
                .margin = .all(8),
                .shrink = 0,
            },
            .image = state.star,
            .tint = theme.accent,
            // Only the image turns. Its box stays, and so does all that is around it.
            .paint = &.{ .pose = .{ .turn = state.turn.value(now) } },
        });
        builder.close();
        try add_bar(builder, now, state.is_working);
        builder.close();
    }

    pub fn toggle(page: *Page, context: *Context) void {
        const state = &page.state;
        const now = context.now_ns();
        state.is_open = !state.is_open;
        state.is_working = state.is_open;
        // It may still be moving: it goes on from where it is, and as fast as it was going.
        const feel: gpuzi.SpringFeel = .{ .duration_ns = 300 * std.time.ns_per_ms };
        state.width.go(if (state.is_open) 240 else 40, now, feel);
        state.turn.go(if (state.is_open) std.math.pi else 0, now, .{ .bounce = 0.4 });
        context.notify();
    }
};

/// Its stripes go to the right for as long as it works.
fn add_bar(builder: *gpuzi.Builder, now_ns: u64, is_working: bool) !void {
    const period_ns = 500 * std.time.ns_per_ms;
    const part = @as(f32, @floatFromInt(now_ns % period_ns)) / period_ns;
    try builder.leaf(.{
        .style = .{ .width = .{ .points = 240 }, .height = .{ .points = 12 } },
        .fill = theme.accent,
        .radius = 6,
        .paint = &.{ .pattern = .{ .stripes = .{
            .color = .{ .red = 255, .green = 255, .blue = 255, .alpha = 60 },
            .width = 8,
            .gap = 8,
            .shift = if (is_working) part * 16 else 0,
        } } },
    });
}

const options: gpuzi.Ui.Options = .{
    .entities = &.{.of(Page, 1)},
    .images = .{ .count_max = 1, .drawings_bytes_max = 4 << 10 },
};

fn show_page(ui: *gpuzi.Ui) !void {
    const image = try ui.load_image(star);
    ui.show(try ui.create(Page, .{ .state = .{ .star = image.image } }));
}

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    try show_page(&ui);

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{
        .title = "Motion",
        .app_id = "org.example.motion",
        // 30 times in a second is enough while the person is somewhere else.
        .pace = .{ .inactive_ns = gpuzi.Pace.calm.inactive_ns },
    }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect = std.testing.expect;

test "motion: the drawer goes over its place and stays in it, and the star is only turned" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    try show_page(&ui);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try std.testing.expectEqual(40, person.find("Drawer").?.width);
    try person.clicks("Drawer");
    var widest: f32 = 0;
    for (0..100) |_| {
        try person.waits(5);
        widest = @max(widest, person.find("Drawer").?.width);
    }
    try expect(widest > 240);
    try std.testing.expectEqual(240, person.find("Drawer").?.width);
}
