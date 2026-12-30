//! What is under the mouse in the frame that the user sees, which is looked for once in each one.

const std = @import("std");
const stdx = @import("stdx");
const Builder = @import("element.zig").Builder;
const Frame = @import("frame.zig").Frame;
const Function = @import("handler.zig").Function;
const expect_equal = std.testing.expectEqual;

const root: stdx.Handle = .{ .index = 0, .generation = 1 };

/// A view with one button in its corner, or with none.
const Button = struct {
    /// What a click on it says.
    argument: ?u64,

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const button: *const Button = @ptrCast(@alignCast(context));
        try builder.open(.{});
        const function: Function = @fromBackingInt(@as(@typeInfo(Function).@"enum".tag_type, 1));
        if (button.argument) |argument| try builder.leaf(.{
            .style = .{ .width = .{ .points = 20 }, .height = .{ .points = 10 } },
            .on_click = .{ .function = function, .entity = root, .argument = argument },
        });
        builder.close();
    }

    fn show(button: *Button, frame: *Frame) !void {
        frame.mark(root);
        const number = frame.build(.{ .context = button, .describe = describe }).prepared;
        frame.submit(number);
        try std.testing.expect(frame.present(number));
    }
};

fn clicked(frame: *const Frame, x: f32, y: f32) ?u64 {
    return if (frame.resolve(x, y)) |handler| handler.argument else null;
}

test "frame mouse: what was under it is not there in the next frame, also when it left" {
    const allocator = std.testing.allocator;
    var frame: Frame = try .init(allocator, .{}, .{ .width = 100, .height = 100 });
    defer frame.deinit(allocator);
    frame.set_root(root);
    var button: Button = .{ .argument = 1 };
    // Before the first frame there is nothing.
    frame.hover(.{ .x = 5, .y = 5 });
    try expect_equal(null, clicked(&frame, 5, 5));
    try button.show(&frame);
    try expect_equal(1, clicked(&frame, 5, 5));
    // Beside the mouse there may be something else.
    try expect_equal(null, clicked(&frame, 5, 50));
    try expect_equal(null, clicked(&frame, 50, 5));
    for ([_]?u64{ 2, 3, null }, [_]bool{ false, true, true }) |argument, has_left| {
        if (has_left) frame.hover(null);
        button.argument = argument;
        try button.show(&frame);
        try expect_equal(argument, clicked(&frame, 5, 5));
    }
}
