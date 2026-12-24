//! A stage with somebody who walks while a key is held. The wheel moves it, with ctrl it makes it
//! larger, and a line follows the pointer.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};

const Stage = struct {
    const Context = gpuzi.Context(Stage);
    const key = 1;

    state: struct {
        /// How far the stage was moved, in points.
        x: f32 = 0,
        y: f32 = 0,
        zoom: f32 = 1,
        /// As a part of the width. Null while the pointer is somewhere else.
        line: ?f32 = null,
        is_walking: bool = false,
    } = .{},

    /// Down and up, also when the window loses the focus while the key is held.
    pub fn strike(stage: *Stage, context: *Context, struck: gpuzi.Struck) void {
        if (!struck.is("right") or struck.what == .repeat) return;
        stage.state.is_walking = struck.what == .press;
        context.notify();
    }

    pub fn wheel(stage: *Stage, context: *Context, wheeled: gpuzi.Wheeled) void {
        if (context.modifiers().ctrl) {
            const zoom = stage.state.zoom * @exp(-wheeled.y / 200);
            stage.state.zoom = std.math.clamp(zoom, 0.25, 4);
        } else {
            stage.state.x += wheeled.x;
            stage.state.y += wheeled.y;
        }
        context.notify();
    }

    pub fn move(stage: *Stage, context: *Context, moved: gpuzi.Moved) void {
        stage.state.line = moved.fraction_x();
        context.notify();
    }

    pub fn leave(stage: *Stage, context: *Context, hovered: gpuzi.Hovered) void {
        if (hovered.is_over) return;
        stage.state.line = null;
        context.notify();
    }

    pub fn describe(stage: *const Stage, context: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{
            .key = key,
            .style = .{ .grow = 1, .padding = .all(24) },
            .fill = theme.surface,
            .keys = &.{
                .takes_focus = true,
                .on_key = context.on(.strike),
                .on_wheel = context.on(.wheel),
                // With ctrl and without it.
                .wheel_modifiers = null,
                .on_move = context.on(.move),
                .on_inside = context.on_hover(.leave, 0),
            },
        });
        var room: [64]u8 = undefined;
        const state = &stage.state;
        const place = std.fmt.bufPrint(&room, "{d:.0}, {d:.0}, {d:.1}x", .{
            state.x, state.y, state.zoom,
        }) catch "far away";
        try builder.leaf(.{ .text = .{ .bytes = place, .style = theme.text } });
        const does = if (state.is_walking) "Walking" else "Standing";
        try builder.leaf(.{ .text = .{ .bytes = does, .style = theme.text } });
        if (state.line) |line| try builder.leaf(.{
            .style = .{
                .position = .absolute,
                .width = .{ .points = 1 },
                .inset = .{
                    .left = .{ .percent = line * 100 },
                    .top = .{ .points = 0 },
                    .bottom = .{ .points = 0 },
                },
            },
            .fill = theme.accent,
        });
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Stage, 1)} };

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Stage, .{}));
    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Stage", .app_id = "org.example.stage" }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;

test "it walks while the key is held, and stops when the window loses the focus" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Stage, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try person.clicks("Standing");
    const right: gpuzi.testing.KeyPress = .{ .key = .any, .stroke = gpuzi.testing.stroke("right") };
    try person.does(&.{.{ .key_pressed = right }});
    try std.testing.expect(person.sees("Walking"));
    try person.does(&.{ .{ .key_pressed = right }, .focus_lost });
    try std.testing.expect(person.sees("Standing"));
}

test "the wheel moves the stage, and with ctrl makes it larger" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    ui.show(try ui.create(Stage, .{}));
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();
    try person.does(&.{
        .{ .pointer_entered = .{ .x = 50, .y = 50 } },
        .{ .scrolled = .{ .x = 5, .y = 30 } },
        .{ .modifiers_changed = .{ .ctrl = true } },
        .{ .scrolled = .{ .x = 0, .y = -200 } },
    });
    try std.testing.expect(person.sees("5, 30, 2.7x"));
}
