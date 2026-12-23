//! The counter, written outside of the repository by somebody who only has the package.
//!
//! With `--check` it opens no window: a script presses its button and it looks at what was shown.

const std = @import("std");
const gpuzi = @import("gpuzi");

const Button = @import("controls.zig").Button;

const Counter = struct {
    const Context = gpuzi.Context(Counter);

    state: struct { count: u32 = 0 } = .{},

    pub fn increment(counter: *Counter, context: *Context) void {
        counter.state.count += 1;
        context.notify();
    }

    pub fn describe(
        counter: *const Counter,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        var buffer: [32]u8 = undefined;
        const label = std.fmt.bufPrint(&buffer, "Pressed {d}", .{counter.state.count}) catch
            unreachable;
        try builder.open(.{ .style = .{ .padding = .all(10), .align_items = .start } });
        try builder.leaf(.{
            .text = .{ .bytes = label, .style = .{ .size = 20 } },
            .fill = .{ .red = 200, .green = 200, .blue = 220 },
            .on_click = context.on(.increment),
        });
        builder.close();
    }
};

pub fn main(init: std.process.Init) !void {
    if (gpuzi.version.major != 0) return error.UnexpectedVersion;
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const is_check = words.len > 1 and std.mem.eql(u8, words[1], "--check");

    var ui: gpuzi.Ui = try .init(init.gpa, .{
        .entities = &.{ .of(Counter, 1), .of(Button, 1), .of(gpuzi.Button, 1) },
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = @embedFile("font.ttf") }} },
    });
    defer ui.deinit(init.gpa);
    const counter = try ui.create(Counter, .{});
    ui.show(counter);
    if (is_check) {
        try both_buttons(&ui);
        return check(init.gpa, &ui, counter);
    }

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Counter", .app_id = "org.example.counter" }, ui.view());
    defer app.deinit();
    try app.run();
}

/// They have the same name in files with the same name, and each one is its own.
fn both_buttons(ui: *gpuzi.Ui) !void {
    const mine = try ui.create(Button, .{ .state = .{ .presses = 7 } });
    _ = try ui.create(gpuzi.Button, .{ .data = .{ .label = "" } });
    if (ui.read(mine).?.state.presses != 7) return error.MixedTypes;
}

fn check(gpa: std.mem.Allocator, ui: *gpuzi.Ui, counter: gpuzi.Entity(Counter)) !void {
    var app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
        .size = .{ .width = 300, .height = 100 },
    });
    defer app.deinit(gpa);
    const quiet: gpuzi.testing.Moment = .{ .time_ns = 1 };
    const enter = happens(.{ .pointer_entered = .{ .x = 30, .y = 20 } });
    const press = happens(.{ .button_pressed = .left });
    const release = happens(.{ .button_released = .left });
    try app.run(ui.view(), &.{ quiet, quiet, enter, press, release, press, release, quiet, quiet });
    if (ui.read(counter).?.state.count != 2) return error.ClicksWereLost;
    // The box, and the eight letters of "Pressed 2" that can be seen.
    var letters_count: u32 = 0;
    for (app.shown()) |primitive| letters_count += @intFromBool(primitive.kind == .letter);
    if (letters_count != 8) return error.WrongText;
}

fn happens(input: gpuzi.testing.Input) gpuzi.testing.Moment {
    return .{ .time_ns = 1, .event = .{ .input = input } };
}
