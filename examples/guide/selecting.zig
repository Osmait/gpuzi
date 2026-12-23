//! A conversation whose messages are only read. They are selected with the mouse, and copied with
//! ctrl+c.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const selected_color: gpuzi.Color = .{ .red = 137, .green = 180, .blue = 250, .alpha = 90 };

const messages = [_][]const u8{
    "The first one says little.",
    "The second one says a bit more, so that there is a reason to copy it.",
};

const Conversation = struct {
    const Context = gpuzi.Context(Conversation);

    /// One for all of the messages: only one of them has something selected.
    state: struct { selection: gpuzi.TextSelection = .{} } = .{},

    pub fn point(conversation: *Conversation, context: *Context, pointed: gpuzi.Pointed) void {
        conversation.state.selection.point(pointed, messages[pointed.tag]);
        context.notify();
    }

    pub fn act(conversation: *Conversation, context: *Context, _: gpuzi.TextAction) void {
        const selection = &conversation.state.selection;
        // An empty text changes nothing.
        context.copy(selection.selected(selection.tag, messages[selection.tag]));
    }

    pub fn describe(
        conversation: *const Conversation,
        context: *const Context,
        builder: *gpuzi.Builder,
    ) !void {
        const selection = &conversation.state.selection;
        try builder.open(.{
            .key = 1,
            .style = .{ .padding = .all(24), .gap = 12 },
            // A press on a message gives it the focus, and then it hears ctrl+c.
            .keys = &.{
                .takes_focus = true,
                .answers = context.answers(gpuzi.TextAction, &.{.copy}, .act),
            },
        });
        for (messages, 0..) |message, index| {
            const tag: u28 = @intCast(index);
            const marks = selection.marks(tag, message, selected_color);
            try builder.leaf(.{
                .key = 2 + index,
                .pointer = .text,
                .keys = &.{ .on_point = context.on_point(.point, tag) },
                .text = .{ .bytes = message, .style = theme.text, .marks = &marks },
            });
        }
        builder.close();
    }
};

const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Conversation, 1)} };

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Conversation, .{}));

    var app: gpuzi.App = undefined;
    const app_id = "org.example.selecting";
    try app.init(init.gpa, .{ .title = "Selecting", .app_id = app_id }, ui.view());
    defer app.deinit();
    try app.run();
}

const Person = @import("person.zig").Person;
const expect_text = std.testing.expectEqualStrings;

test "selecting: a drag and a double press in a message, and ctrl+c" {
    const gpa = std.testing.allocator;
    var ui: gpuzi.Ui = try .init(gpa, options);
    defer ui.deinit(gpa);
    const conversation = try ui.create(Conversation, .{});
    ui.show(conversation);
    var person: Person = try .init(gpa, &ui);
    defer person.deinit();

    const second = person.find(messages[1]).?;
    const y = second.y + second.height / 2;
    // From its first letter to far past its last one.
    try person.does(&.{
        .{ .pointer_entered = .{ .x = second.x, .y = y } },
        .{ .button_pressed = .left },
        .{ .pointer_moved = .{ .x = second.x + 2_000, .y = y } },
        .{ .button_released = .left },
    });
    try expect_text(messages[1], selected(&ui, conversation));
    try person.presses("primary+c");
    try expect_text(messages[1], person.app.copied());

    const first = person.find(messages[0]).?;
    try person.does(&.{
        .{ .pointer_entered = .{ .x = first.x + 2, .y = first.y + first.height / 2 } },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
        .{ .button_pressed = .left },
        .{ .button_released = .left },
    });
    try expect_text("The", selected(&ui, conversation));
}

fn selected(ui: *gpuzi.Ui, conversation: gpuzi.Entity(Conversation)) []const u8 {
    const selection = &ui.read(conversation).?.state.selection;
    return selection.selected(selection.tag, messages[selection.tag]);
}
