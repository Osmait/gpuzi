//! Cases with a name. The simulator looks for the ones nobody thought of.

const std = @import("std");
const builtin = @import("builtin");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Builder = @import("element.zig").Builder;
const Element = @import("element.zig").Element;
const ElementId = @import("keys.zig").ElementId;
const Frame = @import("frame.zig").Frame;
const Function = @import("handler.zig").Function;
const Handler = @import("handler.zig").Handler;
const HandlerOf = @import("handler.zig").HandlerOf;
const Keys = @import("keys.zig").Keys;
const Limits = @import("limits.zig").Limits;
const Source = @import("element.zig").Source;
const testing = std.testing;
const Typed = @import("keys.zig").Typed;
const tree_zig = @import("tree.zig");

const red: scene.Color = .{ .red = 255, .green = 0, .blue = 0 };
const blue: scene.Color = .{ .red = 0, .green = 0, .blue = 255 };

const small: Limits = .{
    .nodes = 16,
    .views = 8,
    .view_depth = 4,
    .entities = 8,
    .descriptions = 64,
    .blocks = 16,
    .primitives = 16,
    .hit_areas = 16,
};

fn view_of(index: u32) stdx.Handle {
    return .{ .index = index, .generation = 1 };
}

const nobody: HandlerOf(Typed) = .{
    .function = @fromBackingInt(@as(@typeInfo(Function).@"enum".tag_type, 1)),
    .entity = view_of(0),
};

const FunctionTag = @typeInfo(Function).@"enum".tag_type;

fn answer(argument: u64) Handler {
    const function: Function = @fromBackingInt(@as(FunctionTag, 1));
    return .{ .function = function, .entity = view_of(0), .argument = argument };
}

fn box(width: f32, height: f32, fill: scene.Color) Element {
    return .{
        .style = .{ .width = .{ .points = width }, .height = .{ .points = height } },
        .fill = fill,
    };
}

/// As `box`, but nothing makes it smaller than that.
fn solid(width: f32, height: f32, fill: scene.Color) Element {
    return .{ .style = .{ .content = .{ .width = width, .height = height } }, .fill = fill };
}

/// The first element of each view, with the others directly inside it.
const Content = struct {
    views: [8][]const Element = @splat(&.{}),
    asked: u32 = 0,

    fn source(content: *Content) Source {
        return .{ .context = content, .describe = describe };
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const content: *Content = @ptrCast(@alignCast(context));
        content.asked += 1;
        const elements = content.views[view.index];
        try builder.open(elements[0]);
        for (elements[1..]) |element| try builder.leaf(element);
        builder.close();
    }
};

fn show(frame: *Frame, content: *Content) !void {
    const number = frame.build(content.source()).prepared;
    frame.submit(number);
    try testing.expect(frame.present(number));
}

test "frame: nothing to draw without a root, nor without a change" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{box(10, 10, red)};
    try testing.expectEqual(.nothing, frame.build(content.source()));
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(1, frame.scene.items().len);
    frame.mark(view_of(5));
    frame.resize(.{ .width = 100, .height = 100 });
    frame.set_root(view_of(0));
    try testing.expectEqual(.nothing, frame.build(content.source()));
    try testing.expectEqual(1, content.asked);
}

test "frame: a debug build says once which view repeats a key that is looked for" {
    var limits = small;
    limits.keys = 4;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    const plain: Element = .{ .key = 7 };
    const asks: Element = .{ .key = 7, .keys = &.{ .takes_focus = true } };
    const other: Element = .{ .key = 8, .keys = &.{ .takes_focus = true } };
    const nameless: Element = .{ .keys = &.{} };
    var content: Content = .{};
    frame.set_root(view_of(0));
    // Without anything to find, or found first, nobody is in the way. Another view is apart.
    content.views[1] = &.{asks};
    for ([_][]const Element{
        &.{ .{}, plain, plain },
        &.{ .{}, asks, plain, other, nameless, nameless },
        &.{ .{}, asks, .{ .view = view_of(1) } },
    }) |elements| {
        content.views[0] = elements;
        frame.mark(view_of(0));
        try show(&frame, &content);
        try testing.expectEqual(null, frame.take_repeated_key());
    }
    for ([_]Element{ asks, plain }, 2..) |first, index| {
        const view = view_of(@intCast(index));
        content.views[index] = &.{ .{}, other, first, asks };
        content.views[0] = &.{ .{}, .{ .view = view } };
        frame.mark(view_of(0));
        try show(&frame, &content);
        const said: ?ElementId = .{ .view = view, .key = 7 };
        const wanted = if (builtin.mode == .debug) said else null;
        try testing.expectEqual(wanted, frame.take_repeated_key());
        frame.mark(view);
        try show(&frame, &content);
        try testing.expectEqual(null, frame.take_repeated_key());
    }
}

test "frame: exactly full and one too many" {
    var limits = small;
    limits.nodes = 3;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{ .{}, box(10, 10, red), box(10, 10, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(frame.limits.nodes, frame.tree.node_slots.used());

    content.views[0] = &.{ .{}, box(10, 10, blue), box(10, 10, blue), box(10, 10, blue) };
    frame.mark(view_of(0));
    const refusal = frame.build(content.source()).refused;
    try testing.expectEqual(.nodes, refusal.cause.full.pool);
    try testing.expectEqual(3, refusal.cause.full.capacity);
    try testing.expectEqual(4, refusal.cause.full.requested);
    try testing.expectEqual(view_of(0), refusal.view);
    try testing.expectEqual(2, frame.scene.items().len);
    try testing.expectEqual(red, frame.scene.items()[0].color);
    try testing.expectEqual(.nothing, frame.build(content.source()));

    // All of them are other elements, and they fit because the old ones leave first.
    content.views[0] = &.{ .{ .key = 1 }, box(10, 10, blue), box(10, 10, blue) };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(blue, frame.scene.items()[1].color);
}

test "frame: a scene that is too small keeps what it had, and goes on when there is room" {
    var limits = small;
    limits.primitives = 2;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 30 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{ box(0, 0, .transparent), box(10, 10, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    const before = frame.scene.items()[0];

    // The last one is below the window and takes no place.
    content.views[0] = &.{ .{}, solid(9, 15, red), solid(9, 15, red), solid(9, 15, red) };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(2, frame.scene.items().len);
    content.views[0] = &.{ .{}, box(10, 10, red) };
    frame.mark(view_of(0));
    try show(&frame, &content);

    content.views[0] = &.{ .{}, solid(9, 9, blue), solid(9, 9, blue), solid(9, 9, blue) };
    frame.mark(view_of(0));
    const refusal = frame.build(content.source()).refused;
    try testing.expectEqual(.primitives, refusal.cause.full.pool);
    try testing.expectEqual(3, refusal.cause.full.requested);
    try testing.expectEqual(1, frame.scene.items().len);
    try testing.expectEqual(before, frame.scene.items()[0]);
    try testing.expectEqual(.nothing, frame.build(content.source()));

    // Nobody describes it again: the tree already has it, and now the window cuts it.
    const asked = content.asked;
    frame.resize(.{ .width = 100, .height = 18 });
    try show(&frame, &content);
    try testing.expectEqual(2, frame.scene.items().len);
    try testing.expectEqual(asked, content.asked);
}

test "frame: a click belongs to the frame on screen" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var button = box(10, 10, red);
    button.on_click = answer(1);
    content.views[0] = &.{ .{}, button };
    frame.set_root(view_of(0));
    const first = frame.build(content.source()).prepared;
    try testing.expectEqual(null, frame.resolve(5, 5));
    frame.submit(first);
    try testing.expectEqual(null, frame.resolve(5, 5));
    try testing.expect(frame.present(first));
    try testing.expectEqual(1, frame.resolve(5, 5).?.argument);
    try testing.expectEqual(null, frame.resolve(10, 5));

    var other = button;
    other.on_click = answer(2);
    content.views[0] = &.{ .{}, other };
    frame.mark(view_of(0));
    const second = frame.build(content.source()).prepared;
    frame.submit(second);
    try testing.expectEqual(1, frame.resolve(5, 5).?.argument);
    try testing.expectEqual(.submitted, frame.state_of(second));
    try testing.expect(frame.present(second));
    try testing.expectEqual(2, frame.resolve(5, 5).?.argument);
    try testing.expectEqual(.gone, frame.state_of(first));
    try testing.expect(!frame.present(first));
    try testing.expect(!frame.discard(second));
}

test "frame: the last frame discarded is offered again, with another number" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{box(10, 10, red)};
    frame.set_root(view_of(0));
    const first = frame.build(content.source()).prepared;
    try testing.expect(frame.discard(first));
    const second = frame.build(content.source()).prepared;
    try testing.expect(second > first);
    frame.submit(second);
    try testing.expect(frame.discard(second));
    try testing.expectEqual(.gone, frame.state_of(second));
    try show(&frame, &content);
    try testing.expectEqual(1, content.asked);
    try testing.expectEqual(.nothing, frame.build(content.source()));
}

test "frame: what is covered is not clicked, and the content of a button is the button" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var button = box(20, 0, .transparent);
    button.style.height = .{ .points = 10 };
    button.on_click = answer(1);
    button.view = view_of(1);
    content.views[0] = &.{ .{}, button, box(20, 10, red) };
    // Its content is higher than the button, and the next element covers a part of that.
    content.views[1] = &.{ .{}, box(20, 15, blue) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(1, frame.resolve(5, 5).?.argument);
    try testing.expectEqual(null, frame.resolve(5, 12));
    button.clips = true;
    content.views[0] = &.{ .{}, button };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(1, frame.resolve(5, 9).?.argument);
    try testing.expectEqual(null, frame.resolve(5, 12));
}

test "frame: what follows a group knows nothing of one in the view around" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var follower = box(10, 10, red);
    follower.hovered_fill = blue;
    follower.paint = &.{ .follows_group = true };
    content.views[0] = &.{ .{ .paint = &.{ .is_group = true } }, .{ .view = view_of(1) } };
    content.views[1] = &.{ .{}, follower };
    frame.set_root(view_of(0));
    // Before the first frame nothing is there for the mouse.
    try show(&frame, &content);
    // Over the group and not over the box, and then over both.
    for ([_]f32{ 50, 5 }, [_]scene.Color{ red, blue }) |x, color| {
        frame.hover(.{ .x = x, .y = 5 });
        frame.mark(view_of(1));
        try show(&frame, &content);
        try testing.expectEqual(color, frame.scene.items()[0].color);
    }
}

test "frame: only the view that changes is asked and painted" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{ .{}, .{ .view = view_of(1) }, .{ .view = view_of(2) } };
    content.views[1] = &.{ .{}, box(10, 10, red) };
    content.views[2] = &.{ .{}, box(10, 10, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(3, content.asked);
    try testing.expectEqual(.everything, frame.painted);

    content.views[2] = &.{ .{}, box(10, 10, blue) };
    frame.mark(view_of(2));
    try show(&frame, &content);
    try testing.expectEqual(4, content.asked);
    try testing.expectEqual(.some_views, frame.painted);
    try testing.expectEqual(blue, frame.scene.items()[1].color);

    // Two views swap places. Nobody asks them, and their shapes stay as they were.
    content.views[0] = &.{ .{}, .{ .view = view_of(2) }, .{ .view = view_of(1) } };
    frame.mark(view_of(0));
    const slot = frame.tree.find(view_of(2)).?;
    try show(&frame, &content);
    try testing.expectEqual(5, content.asked);
    try testing.expectEqual(slot, frame.tree.find(view_of(2)).?);
    try testing.expectEqual(blue, frame.scene.items()[0].color);
}

test "frame: what did not change nor move is taken from the frame before" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{ .{}, .{ .view = view_of(1) }, .{ .view = view_of(2) } };
    content.views[1] = &.{ .{}, box(10, 10, red) };
    content.views[2] = &.{ .{}, box(10, 10, red), .{ .view = view_of(3) } };
    content.views[3] = &.{ .{}, box(10, 10, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(0, frame.taken_count);

    // One more box at the end, so the window is put together again. The third view goes inside of
    // the second one.
    const views = [_]Element{ .{ .view = view_of(1) }, .{ .view = view_of(2) } };
    content.views[0] = &(.{Element{}} ++ views ++ .{box(10, 10, red)});
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(.everything, frame.painted);
    try testing.expectEqual(2, frame.taken_count);
    try testing.expectEqual(4, frame.scene.items().len);

    // What was taken still knows where it is, also the one inside.
    content.views[3] = &.{ .{}, box(10, 10, blue) };
    frame.mark(view_of(3));
    try show(&frame, &content);
    try testing.expectEqual(.some_views, frame.painted);
    try testing.expectEqual(blue, frame.scene.items()[2].color);

    // It has something new inside, so only the other one is taken.
    content.views[0] = &(.{Element{}} ++ views);
    content.views[3] = &.{ .{}, box(10, 10, red) };
    frame.mark(view_of(0));
    frame.mark(view_of(3));
    try show(&frame, &content);
    try testing.expectEqual(1, frame.taken_count);
    try testing.expectEqual(3, frame.scene.items().len);
    try testing.expectEqual(red, frame.scene.items()[2].color);
}

test "frame: what is taken may start in another place of the list of shapes" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    // One shape more that takes no room, as when a letter is written.
    var shaded = box(10, 10, red);
    shaded.shadow = .{ .color = blue, .blur = 2 };
    content.views[0] = &.{ .{}, .{ .view = view_of(1) }, .{ .view = view_of(2) } };
    content.views[1] = &.{ .{}, box(10, 10, red) };
    content.views[2] = &.{ .{}, box(10, 10, red), .{ .view = view_of(3) } };
    content.views[3] = &.{ .{}, box(10, 10, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try expect_colors(&frame, &.{ red, red, red });

    content.views[1] = &.{ .{}, shaded };
    frame.mark(view_of(1));
    try show(&frame, &content);
    try testing.expectEqual(.everything, frame.painted);
    try testing.expectEqual(1, frame.taken_count);
    try expect_colors(&frame, &.{ blue, red, red, red });

    // The one inside of the view that was taken is painted alone where it is now.
    content.views[3] = &.{ .{}, box(10, 10, blue) };
    frame.mark(view_of(3));
    try show(&frame, &content);
    try testing.expectEqual(.some_views, frame.painted);
    try expect_colors(&frame, &.{ blue, red, red, blue });

    // Also the one around it, and then the one inside of that one.
    content.views[2] = &.{ .{}, box(10, 10, blue), .{ .view = view_of(3) } };
    frame.mark(view_of(2));
    try show(&frame, &content);
    try testing.expectEqual(.some_views, frame.painted);
    content.views[3] = &.{ .{}, box(10, 10, red) };
    frame.mark(view_of(3));
    try show(&frame, &content);
    try testing.expectEqual(.some_views, frame.painted);
    try expect_colors(&frame, &.{ blue, red, blue, red });

    // And it moves back, after it was painted alone in its other place.
    content.views[1] = &.{ .{}, box(10, 10, red) };
    frame.mark(view_of(1));
    try show(&frame, &content);
    try testing.expectEqual(.everything, frame.painted);
    try testing.expectEqual(1, frame.taken_count);
    try expect_colors(&frame, &.{ red, blue, red });
    content.views[3] = &.{ .{}, box(10, 10, blue) };
    frame.mark(view_of(3));
    try show(&frame, &content);
    try testing.expectEqual(.some_views, frame.painted);
    try expect_colors(&frame, &.{ red, blue, blue });
}

test "frame: while something floats, what is outside of it is taken from the frame before" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    const menu: Element = .{
        .view = view_of(3),
        .floats = true,
        .style = .{ .position = .absolute },
    };
    // One view that holds a float and one that does not.
    const views = [_]Element{ .{ .view = view_of(1) }, .{ .view = view_of(2) } };
    content.views[0] = &(.{Element{}} ++ views);
    content.views[1] = &.{ .{}, box(10, 10, red) };
    content.views[2] = &.{ .{}, box(10, 10, blue), menu };
    content.views[3] = &.{ .{}, box(5, 5, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(1, frame.floats_in_scene().len);

    // The window is put together again, with one box more. The view with the float is painted, or
    // the float would be lost.
    content.views[0] = &(.{Element{}} ++ views ++ .{box(10, 10, blue)});
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(.everything, frame.painted);
    try testing.expectEqual(1, frame.taken_count);
    try testing.expectEqual(1, frame.floats_in_scene().len);
    try expect_colors(&frame, &.{ red, blue, blue, red });

    // In the frame after it closes too.
    content.views[2] = &.{ .{}, box(10, 10, blue) };
    frame.mark(view_of(2));
    try show(&frame, &content);
    try testing.expectEqual(.everything, frame.painted);
    try testing.expectEqual(1, frame.taken_count);
    try expect_colors(&frame, &.{ red, blue, blue });

    // And now nothing floats, so the other one is taken as well.
    content.views[0] = &(.{Element{}} ++ views);
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(2, frame.taken_count);
    try expect_colors(&frame, &.{ red, blue });
}

test "frame: a view with something that had no room to float is not taken when there is room" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var menus: [5]Element = undefined;
    for (&menus, 2..) |*menu, index| {
        menu.* = .{
            .view = view_of(@intCast(index)),
            .floats = true,
            .style = .{ .position = .absolute },
        };
        content.views[index] = &.{box(5, 5, red)};
    }
    // The last one is inside of a view that does not change.
    content.views[6] = &.{box(5, 5, blue)};
    content.views[1] = &.{ .{}, menus[4] };
    const last: Element = .{ .view = view_of(1) };
    content.views[0] = &.{ .{}, menus[0], menus[1], menus[2], menus[3], last };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(4, frame.floats_in_scene().len);
    // It is in its place, before all that float.
    try expect_colors(&frame, &.{ blue, red, red, red, red });

    content.views[0] = &.{ .{}, menus[0], menus[1], menus[2], last };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(4, frame.floats_in_scene().len);
    try expect_colors(&frame, &.{ red, red, red, blue });
}

fn expect_colors(frame: *const Frame, colors: []const scene.Color) !void {
    try testing.expectEqual(colors.len, frame.scene.items().len);
    for (colors, frame.scene.items()) |color, shape| try testing.expectEqual(color, shape.color);
}

test "frame: a view that is not taken when who answers for it says something else" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var button: Element = .{ .view = view_of(1), .on_click = answer(1) };
    content.views[0] = &.{ .{}, button };
    content.views[1] = &.{ .{}, box(10, 10, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(answer(1), frame.resolve(5, 5).?);

    button.on_click = answer(2);
    content.views[0] = &.{ .{}, button, box(10, 10, red) };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(.everything, frame.painted);
    try testing.expectEqual(0, frame.taken_count);
    try testing.expectEqual(answer(2), frame.resolve(5, 5).?);
}

test "frame: a view that comes back is only asked if it changed, and the oldest one makes room" {
    var limits = small;
    // The one of the window has two, and each of the others two more.
    limits.nodes = 6;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    for (1..4) |index| content.views[index] = &.{ .{}, box(10, 10, red) };
    frame.set_root(view_of(0));
    const pages = [4][2]Element{
        .{ .{}, .{ .view = view_of(0) } },
        .{ .{}, .{ .view = view_of(1) } },
        .{ .{}, .{ .view = view_of(2) } },
        .{ .{}, .{ .view = view_of(3) } },
    };
    const Step = struct { page: u32, asked: u32 };
    // The third one does not fit with both, so the first one goes. The second one stays.
    const steps = [_]Step{
        .{ .page = 1, .asked = 2 },
        .{ .page = 2, .asked = 2 },
        .{ .page = 1, .asked = 1 },
        .{ .page = 2, .asked = 1 },
        .{ .page = 3, .asked = 2 },
        .{ .page = 2, .asked = 1 },
        .{ .page = 1, .asked = 2 },
    };
    for (steps) |step| {
        content.views[0] = &pages[step.page];
        content.asked = 0;
        frame.mark(view_of(0));
        try show(&frame, &content);
        try testing.expectEqual(step.asked, content.asked);
        try testing.expectEqual(red, frame.scene.items()[0].color);
    }

    // The second one changes while nobody shows it. That asks for nothing until it is back.
    content.views[2] = &.{ .{}, box(10, 10, blue) };
    frame.mark(view_of(2));
    try testing.expect(frame.build(content.source()) == .nothing);
    content.views[0] = &pages[2];
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(blue, frame.scene.items()[0].color);
}

test "frame: clips inside clips have a limit, and passing it is a refusal" {
    var limits = small;
    limits.nodes = 64;
    limits.descriptions = 64;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    const Deep = struct {
        depth: u32,

        fn describe(
            context: *anyopaque,
            _: stdx.Handle,
            builder: *Builder,
        ) error{DescriptionFull}!void {
            const deep: *@This() = @ptrCast(@alignCast(context));
            for (0..deep.depth) |_| try builder.open(.{ .clips = true });
            try builder.leaf(box(10, 10, red));
            for (0..deep.depth) |_| builder.close();
        }
    };
    // The window is the first one.
    var deep: Deep = .{ .depth = scene.clip_depth_max - 1 };
    const source: Source = .{ .context = &deep, .describe = Deep.describe };
    frame.set_root(view_of(0));
    try testing.expect(frame.build(source) == .prepared);
    deep.depth += 1;
    frame.mark(view_of(0));
    try testing.expectEqual(.clips, frame.build(source).refused.cause.full.pool);
}

fn refuse_deep_clips(has_more: bool) !void {
    var limits = small;
    limits.nodes = 128;
    limits.blocks = 32;
    limits.descriptions = 128;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    const Below = struct {
        depth: u32,
        has_more: bool,

        fn describe(
            context: *anyopaque,
            view: stdx.Handle,
            builder: *Builder,
        ) error{DescriptionFull}!void {
            const below: *@This() = @ptrCast(@alignCast(context));
            if (view.index == 0) {
                try builder.open(.{ .style = .{ .direction = .column } });
                try builder.leaf(solid(10, 500, red));
                try builder.leaf(.{ .view = view_of(1) });
                return builder.close();
            }
            for (0..below.depth) |_| {
                try builder.open(.{ .clips = true });
                // Another one that ends before the next one starts.
                if (below.has_more) try builder.leaf(.{ .clips = true });
            }
            try builder.leaf(box(10, 10, blue));
            for (0..below.depth) |_| builder.close();
        }
    };
    // The window is the first one.
    const most = scene.clip_depth_max - 1 - @as(u32, @intFromBool(has_more));
    var below: Below = .{ .depth = most, .has_more = has_more };
    const source: Source = .{ .context = &below, .describe = Below.describe };
    frame.set_root(view_of(0));
    try testing.expect(frame.build(source) == .prepared);
    // Only what is above is seen.
    try testing.expectEqual(1, frame.scene.items().len);
    below.depth += 1;
    frame.mark(view_of(1));
    try testing.expectEqual(.clips, frame.build(source).refused.cause.full.pool);
}

test "frame: clips that are too deep are refused also where nobody sees them" {
    for ([_]bool{ false, true }) |has_more| try refuse_deep_clips(has_more);
}

test "frame: what comes after a clip is seen although what the clip cuts is not" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    const Cut = struct {
        fn describe(_: *anyopaque, _: stdx.Handle, builder: *Builder) error{DescriptionFull}!void {
            try builder.open(.{});
            var clip = box(10, 10, red);
            clip.clips = true;
            try builder.open(clip);
            // The last ones share their block with what is after the clip.
            for (0..tree_zig.shapes_per_block + 1) |_| try builder.leaf(solid(10, 10, red));
            builder.close();
            var after = solid(10, 10, blue);
            after.style.margin.top = 20;
            try builder.leaf(after);
            builder.close();
        }
    };
    var nothing: u8 = 0;
    frame.set_root(view_of(0));
    const source: Source = .{ .context = &nothing, .describe = Cut.describe };
    try testing.expect(frame.build(source) == .prepared);
    const seen = frame.scene.items();
    try testing.expectEqual(blue, seen[seen.len - 1].color);
}

/// Where everything is said, whatever is around it.
fn placed(top: f32, height: f32, fill: scene.Color) Element {
    var element = box(10, height, fill);
    element.style.position = .absolute;
    element.style.inset = .{ .left = .{ .points = 0 }, .top = .{ .points = top } };
    return element;
}

test "frame: a clip that nobody sees cuts what would be seen, wherever it starts" {
    const Clips = struct {
        /// How many shapes go before the clip, and how many are in the one that ends just before.
        before: u32,
        in_first: u32,

        fn describe(
            context: *anyopaque,
            _: stdx.Handle,
            builder: *Builder,
        ) error{DescriptionFull}!void {
            const clips: *const @This() = @ptrCast(@alignCast(context));
            try builder.open(.{});
            for (0..clips.before) |_| try builder.leaf(placed(-500, 10, red));
            for ([_]u32{ clips.in_first, 20 }) |count| {
                var clip = placed(-500, 10, red);
                clip.clips = true;
                try builder.open(clip);
                // The last ones would be in the window.
                for (0..count) |index| {
                    try builder.leaf(placed(if (index < 12) 0 else 500, 10, red));
                }
                builder.close();
            }
            try builder.leaf(placed(20, 10, blue));
            builder.close();
        }
    };
    const limits: Limits = .{ .views = 2, .nodes = 128, .blocks = 16, .descriptions = 128 };
    for (0..2 * tree_zig.shapes_per_block) |before| for (0..20) |in_first| {
        var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
        defer frame.deinit(testing.allocator);
        var clips: Clips = .{ .before = @intCast(before), .in_first = @intCast(in_first) };
        frame.set_root(view_of(0));
        const source: Source = .{ .context = &clips, .describe = Clips.describe };
        try testing.expect(frame.build(source) == .prepared);
        try testing.expectEqual(1, frame.scene.items().len);
        try testing.expectEqual(blue, frame.scene.items()[0].color);
        try testing.expect(frame.unseen_blocks_count > 0);
    };
}

/// Boxes inside of boxes, some of which clip. A box may be far from the one around it.
const Boxes = struct {
    all: [count]Box = undefined,

    const count = 90;
    const Box = struct { depth: u32, top: f32, height: f32, clips: bool };

    fn init(prng: *stdx.Prng) Boxes {
        var boxes: Boxes = .{};
        var depth_max: u32 = 0;
        for (&boxes.all) |*each| {
            // It goes in the one before it, next to it, or next to one of those around it.
            const depth = prng.below(depth_max + 1);
            depth_max = @min(depth + 1, 6);
            each.* = .{
                .depth = depth,
                // Two of them touch in more than a line, or in nothing.
                .top = 20 * (@as(f32, @floatFromInt(prng.below(9))) - 4),
                .height = if (prng.chance(50)) 10 else 50,
                .clips = prng.chance(40),
            };
            // Most of what is on the outside is far away.
            if (depth == 0 and prng.chance(80)) each.top -= 1_000;
        }
        return boxes;
    }

    fn color(index: usize) scene.Color {
        return .{ .red = @intCast(index), .green = 1, .blue = 0 };
    }

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const boxes: *const Boxes = @ptrCast(@alignCast(context));
        try builder.open(.{});
        var open: u32 = 0;
        for (&boxes.all, 0..) |*each, index| {
            while (open > each.depth) : (open -= 1) builder.close();
            var element = placed(each.top, each.height, color(index));
            element.clips = each.clips;
            try builder.open(element);
            open += 1;
        }
        while (open > 0) : (open -= 1) builder.close();
        builder.close();
    }

    /// One after the other, without passing over anything.
    fn check(boxes: *const Boxes, shapes: []const scene.Primitive) !void {
        const Around = struct { top: f32, clip: [2]f32 };
        var around: [8]Around = undefined;
        around[0] = .{ .top = 0, .clip = .{ 0, 100 } };
        var seen: u32 = 0;
        for (&boxes.all, 0..) |*each, index| {
            const outer = around[each.depth];
            const top = outer.top + each.top;
            const cut = [2]f32{ @max(outer.clip[0], top), @min(outer.clip[1], top + each.height) };
            around[each.depth + 1] = .{ .top = top, .clip = if (each.clips) cut else outer.clip };
            if (cut[0] >= cut[1]) continue;
            try testing.expect(seen < shapes.len);
            try testing.expectEqual(color(index), shapes[seen].color);
            seen += 1;
        }
        try testing.expectEqual(seen, shapes.len);
    }
};

test "frame: whatever is passed over, clips inside of clips cut the same" {
    const limits: Limits = .{ .views = 2, .nodes = 128, .blocks = 16, .descriptions = 128 };
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    frame.set_root(view_of(0));
    var unseen_blocks_count: u32 = 0;
    for (0..3_000) |seed| {
        var prng: stdx.Prng = .init(seed);
        var boxes: Boxes = .init(&prng);
        frame.mark(view_of(0));
        const result = frame.build(.{ .context = &boxes, .describe = Boxes.describe });
        try testing.expect(result == .prepared);
        errdefer std.debug.print("seed {}\n", .{seed});
        try boxes.check(frame.scene.items());
        unseen_blocks_count += frame.unseen_blocks_count;
    }
    try testing.expect(unseen_blocks_count > 3_000);
}

/// All the rows of a list, described at once.
const Whole = struct {
    kind: enum { plain, clips, scrolls, hears },
    is_apart: bool,

    const rows = 1000;
    const limits: Limits = .{
        .views = rows + 2,
        .entities = rows + 2,
        .nodes = 4 * rows,
        .descriptions = 4 * rows,
        .blocks = 2 * rows,
        .scrolls = rows + 1,
        .keys = rows,
    };

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const whole: *const Whole = @ptrCast(@alignCast(context));
        if (view.index > 0) return whole.add_row(builder, view.index);
        var list = box(100, 100, blue);
        list.key = 1;
        list.scroll = &.{};
        try builder.open(list);
        for (0..rows) |row| {
            if (!whole.is_apart) {
                try whole.add_row(builder, row + 2);
                continue;
            }
            const element: Element = .{ .key = row + 2, .view = view_of(@intCast(row + 1)) };
            try builder.leaf(element);
        }
        builder.close();
    }

    fn add_row(whole: *const Whole, builder: *Builder, key: u64) error{DescriptionFull}!void {
        var row = box(100, 20, red);
        row.style.shrink = 0;
        switch (whole.kind) {
            .plain => {},
            .clips => row.clips = true,
            .scrolls => {
                row.key = key;
                row.scroll = &.{ .axes = .horizontal };
            },
            .hears => {
                row.key = key;
                row.keys = &.{ .takes_focus = true };
            },
        }
        try builder.open(row);
        try builder.leaf(box(100, 10, blue));
        builder.close();
    }
};

test "frame: rows that clip, scroll or hear keys are passed over when nobody sees them" {
    for ([_]bool{ false, true }) |is_apart| {
        const Kind = @FieldType(Whole, "kind");
        var counts: [4]u32 = undefined;
        for (&counts, std.enums.values(Kind)) |*count, kind| {
            var frame: Frame = try .init(testing.allocator, Whole.limits, .{
                .width = 100,
                .height = 100,
            });
            defer frame.deinit(testing.allocator);
            var whole: Whole = .{ .kind = kind, .is_apart = is_apart };
            frame.set_root(view_of(0));
            const source: Source = .{ .context = &whole, .describe = Whole.describe };
            const first = frame.build(source).prepared;
            frame.submit(first);
            try testing.expect(frame.present(first));
            const stop_count: u32 = if (kind == .hears) Whole.rows else 0;
            try testing.expectEqual(stop_count, frame.stops_copied_count);
            frame.scroll(50, 50, .{ .y = 10_000 });
            const second = frame.build(source).prepared;
            // The tab key finds all of them, and nobody had to look at them again.
            try testing.expectEqual(stop_count, frame.stop_count);
            for (frame.stops[0..stop_count], 2..) |stop, key| {
                try testing.expectEqual(if (is_apart) key - 1 else key, stop.id.key);
            }
            // The list, and five rows with what is in each one.
            try testing.expect(frame.scene.items().len >= 1 + 2 * 5);
            try testing.expect(frame.scene.items().len <= 1 + 2 * 7);
            try testing.expect(frame.unseen_count <= 2 * tree_zig.shapes_per_block);
            count.* = frame.unseen_blocks_count;
            frame.submit(second);
            try testing.expect(frame.present(second));
            for (0..20) |_| {
                frame.scroll(50, 50, .{ .y = 7 });
                const next = frame.build(source).prepared;
                frame.submit(next);
                try testing.expect(frame.present(next));
            }
            // One list for each frame that there may be at the same time, however many come.
            try testing.expect(frame.stops_copied_count <= frame.shots.len * stop_count);
            const shapes: u32 = if (is_apart) Whole.rows else 2 * Whole.rows;
            try testing.expect(count.* > shapes / tree_zig.shapes_per_block - 6);
        }
        try testing.expectEqual(counts[0], counts[1]);
        try testing.expectEqual(counts[0], counts[2]);
        try testing.expectEqual(counts[0], counts[3]);
    }
}

test "frame: a view may gain, lose and move what hears keys among others that nobody sees" {
    var frame: Frame = try .init(testing.allocator, Table.limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    const Buttons = struct {
        /// How many each row has.
        counts: [rows]u32 = @splat(1),
        argument: u64 = 1,

        const rows = 40;

        fn describe(
            context: *anyopaque,
            view: stdx.Handle,
            builder: *Builder,
        ) error{DescriptionFull}!void {
            const buttons: *const @This() = @ptrCast(@alignCast(context));
            try builder.open(.{ .key = 1, .keys = if (view.index == 0) &.{} else null });
            if (view.index > 0) {
                for (0..buttons.counts[view.index - 1]) |index| {
                    var button = solid(100, 20, red);
                    button.key = 2 + index;
                    button.keys = &.{ .takes_focus = true };
                    try builder.leaf(button);
                }
            } else for (1..rows + 1) |row| {
                const element: Element = .{
                    .key = 1 + row,
                    .view = view_of(@intCast(row)),
                    // What nobody inside answers goes to it.
                    .on_click = answer(buttons.argument),
                };
                try builder.leaf(element);
            }
            builder.close();
        }

        fn check(buttons: *const @This(), stops: []const @import("keys.zig").Stop) !void {
            var index: u32 = 1;
            for (buttons.counts, 1..) |count, row| for (0..count) |button| {
                const stop = stops[index];
                const id: ElementId = .{ .view = view_of(@intCast(row)), .key = 2 + button };
                try testing.expectEqual(id, stop.id);
                try testing.expectEqual(0, stop.outer);
                try testing.expectEqual(buttons.argument, stop.on_click.?.argument);
                index += 1;
            };
            try testing.expectEqual(index, stops.len);
        }
    };
    var buttons: Buttons = .{};
    const source: Source = .{ .context = &buttons, .describe = Buttons.describe };
    frame.set_root(view_of(0));
    var prng: stdx.Prng = .init(1);
    for (0..200) |_| {
        const row = prng.below(Buttons.rows);
        const before = buttons.counts[row];
        buttons.counts[row] = prng.below(4);
        frame.mark(view_of(row + 1));
        const is_outer = prng.below(10) == 0;
        if (is_outer) {
            buttons.argument += 1;
            frame.mark(view_of(0));
        }
        const number = frame.build(source).prepared;
        frame.submit(number);
        try testing.expect(frame.present(number));
        try buttons.check(frame.stops[0..frame.stop_count]);
        // And so does what is seen, whatever list it had before.
        for (&frame.shots) |*shot| {
            if (shot.state == .presented) try buttons.check(shot.stops[0..shot.stop_count]);
        }
        const is_alone = frame.painted == .some_views;
        if (is_alone and before != buttons.counts[row]) return error.PaintedAlone;
    }
}

test "frame: the list for the keyboard is made again only when something in it changes" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    frame.set_root(view_of(0));
    var content: Content = .{};
    var field = solid(50, 20, red);
    field.key = 2;
    field.keys = &.{ .takes_focus = true };
    var button = solid(50, 20, red);
    button.key = 3;
    button.on_click = answer(1);
    button.keys = &.{};
    var elements = [_]Element{ box(100, 100, blue), field, button };
    content.views[0] = &elements;
    try show(&frame, &content);
    const version = frame.stops_version;
    for ([_]scene.Color{ blue, red }) |fill| {
        elements[1].fill = fill;
        frame.mark(view_of(0));
        try show(&frame, &content);
        try testing.expectEqual(version, frame.stops_version);
    }
    // What a stop does not say, as who hears the wheel, is not in the list either.
    elements[2].keys = &.{ .moves_window = true };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(version, frame.stops_version);
    elements[2].on_click = answer(2);
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(version + 1, frame.stops_version);
    try testing.expectEqual(2, frame.stops[1].on_click.?.argument);
    elements[1].keys = &.{ .takes_focus = true, .tab_index = 3 };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(version + 2, frame.stops_version);
    try testing.expectEqual(3, frame.stops[0].tab_index);
}

test "frame: a button more before a view does not paint it again, and it is still pressed" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var button = solid(10, 10, red);
    button.key = 2;
    button.on_click = answer(1);
    button.keys = &.{ .takes_focus = true };
    // It takes no room, so what is after it stays where it is.
    var more = button;
    more.key = 3;
    more.style.position = .absolute;
    more.on_click = answer(2);
    const inner: Element = .{ .key = 4, .view = view_of(1) };
    content.views[0] = &.{ box(100, 100, blue), inner };
    content.views[1] = &.{ .{}, .{ .key = 5, .view = view_of(2) } };
    content.views[2] = &.{ .{}, button };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    for ([_][]const Element{
        &.{ box(100, 100, blue), more, inner },
        &.{ box(100, 100, blue), inner },
    }, [_]u32{ 1, 0 }) |elements, first| {
        content.views[0] = elements;
        frame.mark(view_of(0));
        try show(&frame, &content);
        try testing.expectEqual(1, frame.taken_count);
        const id: ElementId = .{ .view = view_of(2), .key = 2 };
        const found = for (frame.areas[0..frame.area_count]) |*area| {
            if (area.keyed_slot == tree_zig.none) continue;
            const index = frame.stop_shown(area);
            if (std.meta.eql(frame.stops[index].id, id)) break index;
        } else return error.NoArea;
        try testing.expectEqual(first, found);
        // What is inside of what was taken is painted alone, in the place that it has now.
        frame.mark(view_of(2));
        try show(&frame, &content);
        try testing.expectEqual(.some_views, frame.painted);
        const areas = frame.areas[0..frame.area_count];
        try testing.expectEqual(1, areas[areas.len - 1].handler.?.argument);
    }
}

test "frame: where somebody writes is looked for once in each version of the tree" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var field = solid(50, 20, red);
    field.key = 2;
    field.keys = &.{ .takes_focus = true, .on_text = nobody };
    content.views[0] = &.{ box(100, 100, blue), field };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(null, frame.writing_place());
    frame.ask_focus(.{ .view = view_of(0), .key = 2 });
    try testing.expectEqual(0, frame.writing_place().?.y);
    try testing.expectEqual(frame.tree_version, frame.writes_at.?.version);
    content.views[0] = &.{ box(100, 100, blue), solid(50, 30, red), field };
    frame.mark(view_of(0));
    try show(&frame, &content);
    const place = frame.writing_place().?;
    try testing.expect(place.x > 0 or place.y > 0);
}

/// Rows that are views, in a window where only the first five are seen.
const Table = struct {
    order: [rows]u32,
    changed: ?u32 = null,
    /// Its shadow falls so far down.
    shaded: ?struct { row: u32, down: f32 } = null,
    /// A box before all of them, as tall as this.
    gap: ?f32 = null,

    const rows = 100;
    const limits: Limits = .{ .views = 128, .nodes = 512, .blocks = 256 };

    fn init() Table {
        var table: Table = .{ .order = undefined };
        for (&table.order, 1..) |*row, number| row.* = @intCast(number);
        return table;
    }

    fn source(table: *Table) Source {
        return .{ .context = table, .describe = describe };
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const table: *const Table = @ptrCast(@alignCast(context));
        const color = if (table.changed == view.index) blue else red;
        if (view.index > 0) {
            var row = solid(100, 20, color);
            if (table.shaded) |shaded| if (shaded.row == view.index) {
                row.shadow = .{ .y = shaded.down, .blur = 0, .color = blue };
            };
            return builder.leaf(row);
        }
        try builder.open(.{ .style = .{ .direction = .column } });
        if (table.gap) |height| try builder.leaf(solid(100, height, blue));
        for (table.order) |row| try builder.leaf(.{ .view = view_of(row) });
        builder.close();
    }
};

test "frame: the rows that nobody sees are not even asked, also when they are views" {
    var frame: Frame = try .init(testing.allocator, Table.limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var table: Table = .init();
    frame.set_root(view_of(0));
    try testing.expect(frame.build(table.source()) == .prepared);
    try testing.expectEqual(5, frame.scene.items().len);
    try testing.expect(frame.unseen_count < tree_zig.shapes_per_block);
    try testing.expect(frame.unseen_blocks_count > Table.rows / tree_zig.shapes_per_block - 3);
}

test "frame: a view that changes where nobody sees it is no more work than one that is seen" {
    var frame: Frame = try .init(testing.allocator, Table.limits, .{ .width = 100, .height = 800 });
    defer frame.deinit(testing.allocator);
    var table: Table = .init();
    frame.set_root(view_of(0));
    try testing.expect(frame.build(table.source()) == .prepared);
    // One is seen. Another is not, among others that are, and nobody even looks at the last one.
    for ([_]u32{ 10, 44, 90 }) |row| for ([_]?u32{ row, null }) |changed| {
        const wholes = frame.wholes_count;
        table.changed = changed;
        frame.mark(view_of(row));
        try testing.expect(frame.build(table.source()) == .prepared);
        try testing.expectEqual(40, frame.scene.items().len);
        try testing.expectEqual(wholes, frame.wholes_count);
    };
}

test "frame: a view that nobody saw is painted when its shadow falls where it is seen" {
    var frame: Frame = try .init(testing.allocator, Table.limits, .{ .width = 100, .height = 800 });
    defer frame.deinit(testing.allocator);
    var table: Table = .init();
    frame.set_root(view_of(0));
    try testing.expect(frame.build(table.source()) == .prepared);
    for ([_]u32{ 44, 90 }) |row| {
        const top: f32 = @floatFromInt(20 * (row - 1));
        // Further away, where it is seen, and out of sight again.
        for ([_]f32{ 10, 100 - top, 10 }, [_]usize{ 40, 41, 40 }) |down, count| {
            table.shaded = .{ .row = row, .down = down };
            frame.mark(view_of(row));
            try testing.expect(frame.build(table.source()) == .prepared);
            try testing.expectEqual(count, frame.scene.items().len);
        }
    }
}

/// Three views side by side, up where nobody sees them. The first one paints nothing and shows
/// another one, whose shadow falls where it is seen. The second one gets taller, and with it the
/// other two, of which only the last one has something new to paint.
const Tower = struct {
    is_tall: bool = false,

    fn source(tower: *Tower) Source {
        return .{ .context = tower, .describe = describe };
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const tower: *const Tower = @ptrCast(@alignCast(context));
        switch (view.index) {
            0 => {
                try builder.open(.{});
                try builder.leaf(.{ .view = view_of(1), .style = .{
                    .position = .absolute,
                    .inset = .{ .left = .{ .points = 0 }, .top = .{ .points = -400 } },
                } });
            },
            1 => {
                try builder.open(.{ .style = .{ .direction = .row } });
                for ([_]u32{ 2, 4, 5 }) |index| try builder.leaf(.{ .view = view_of(index) });
            },
            2 => {
                try builder.open(.{ .style = .{ .grow = 1 } });
                try builder.leaf(.{ .view = view_of(3) });
            },
            3 => {
                var top = solid(20, 20, red);
                if (tower.is_tall) top.shadow = .{ .y = 420, .blur = 0, .color = blue };
                return builder.leaf(top);
            },
            4 => return builder.leaf(solid(20, if (tower.is_tall) 40 else 20, red)),
            else => {
                var last = solid(20, 20, red);
                last.style.grow = 1;
                return builder.leaf(last);
            },
        }
        builder.close();
    }
};

test "frame: a shadow that falls far is seen, whatever else gets taller with who has it" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var tower: Tower = .{};
    frame.set_root(view_of(0));
    try testing.expect(frame.build(tower.source()) == .prepared);
    try testing.expectEqual(0, frame.scene.items().len);
    tower.is_tall = true;
    for ([_]u32{ 3, 4 }) |index| frame.mark(view_of(index));
    try testing.expect(frame.build(tower.source()) == .prepared);
    try testing.expectEqual(1, frame.scene.items().len);
}

/// A view that paints nothing, with another one inside of it that goes from under the window to
/// over it, and has then a shadow that falls where it is seen.
const Lift = struct {
    step: enum { below, above, shaded } = .below,

    fn source(lift: *Lift) Source {
        return .{ .context = lift, .describe = describe };
    }

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const lift: *const Lift = @ptrCast(@alignCast(context));
        if (view.index == 2) {
            var cabin = solid(20, 20, red);
            if (lift.step == .shaded) cabin.shadow = .{ .y = 420, .blur = 0, .color = blue };
            return builder.leaf(cabin);
        }
        // Always as large, so that nothing around the one that changes has to look again.
        try builder.open(.{ .style = .{ .height = .{ .points = 40 } } });
        if (view.index == 0) try builder.leaf(.{ .view = view_of(1) }) else {
            // Who paints has to come by, although there is nothing to see.
            var empty = box(20, 20, .transparent);
            empty.clips = true;
            if (lift.step == .below) try builder.leaf(empty);
            const top: f32 = if (lift.step == .below) 500 else -400;
            try builder.leaf(.{ .view = view_of(2), .style = .{
                .position = .absolute,
                .inset = .{ .left = .{ .points = 0 }, .top = .{ .points = top } },
            } });
        }
        builder.close();
    }
};

test "frame: what moved inside of a view that nobody saw is where it is now" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var lift: Lift = .{};
    frame.set_root(view_of(0));
    for ([_]@FieldType(Lift, "step"){ .below, .above, .shaded }) |step| {
        lift.step = step;
        frame.mark(view_of(if (step == .shaded) 2 else 1));
        try testing.expect(frame.build(lift.source()) == .prepared);
        try testing.expectEqual(@intFromBool(step == .shaded), frame.scene.items().len);
    }
}

test "frame: rows that nobody saw are not taken from the frame before when they are back" {
    // Seven rows are in the first block of shapes. The others are skipped without looking at them.
    var frame: Frame = try .init(testing.allocator, Table.limits, .{ .width = 100, .height = 300 });
    defer frame.deinit(testing.allocator);
    var table: Table = .init();
    frame.set_root(view_of(0));
    for ([_]f32{ 20, 1000, 20, 20 }, [_]u32{ 15, 1, 15, 15 }) |gap, seen| {
        table.gap = gap;
        frame.mark(view_of(0));
        try testing.expect(frame.build(table.source()) == .prepared);
        const shapes = frame.scene.items();
        try testing.expectEqual(seen, shapes.len);
        for (shapes[1..], 1..) |shape, row| {
            try testing.expectEqual(red, shape.color);
            try testing.expectEqual(20 * @as(f32, @floatFromInt(row)), shape.bounds[1]);
        }
    }
}

test "frame: a row that went where nobody sees it paints nothing where it was" {
    var frame: Frame = try .init(testing.allocator, Table.limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var table: Table = .init();
    frame.set_root(view_of(0));
    try testing.expect(frame.build(table.source()) == .prepared);
    std.mem.swap(u32, &table.order[0], &table.order[50]);
    frame.mark(view_of(0));
    try testing.expect(frame.build(table.source()) == .prepared);
    table.changed = 1;
    frame.mark(view_of(1));
    try testing.expect(frame.build(table.source()) == .prepared);
    for (frame.scene.items()) |shape| try testing.expectEqual(red, shape.color);
    table.changed = 51;
    frame.mark(view_of(51));
    try testing.expect(frame.build(table.source()) == .prepared);
    try testing.expectEqual(blue, frame.scene.items()[0].color);
}

/// A list of eight rows that shows two. Each one is a view with its light inside, another view.
const Lamps = struct {
    first: u32 = 0,
    lit: ?usize = null,

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const lamps: *const Lamps = @ptrCast(@alignCast(context));
        if (view.index == 0) {
            try builder.open(.{});
            for (0..8) |index| {
                const row: u32 = (lamps.first + @as(u32, @intCast(index))) % 8;
                try builder.leaf(.{ .key = 1 + row, .view = view_of(1 + row) });
            }
            return builder.close();
        }
        const row = (view.index - 1) % 8;
        const is_light = view.index > 8;
        const green: u8 = if (is_light and lamps.lit == row) 255 else 0;
        var element = solid(20, 20, .{ .red = @intCast(row), .green = green, .blue = 0 });
        element.on_click = answer(row);
        if (is_light) return builder.leaf(element);
        try builder.open(element);
        try builder.leaf(.{ .view = view_of(view.index + 8) });
        builder.close();
    }

    fn expect(lamps: *Lamps, frame: *Frame) !void {
        const built = frame.build(.{ .context = lamps, .describe = &describe });
        try testing.expect(built != .refused);
        const shapes = frame.scene.items();
        try testing.expectEqual(4, shapes.len);
        try testing.expectEqual(4, frame.area_count);
        for (shapes, frame.areas[0..4], 0..) |shape, area, index| {
            const row = (lamps.first + index / 2) % 8;
            try testing.expectEqual(row, shape.color.red);
            const is_lit = index % 2 == 1 and lamps.lit == row;
            try testing.expectEqual(is_lit, shape.color.green == 255);
            try testing.expectEqual(row, area.handler.?.argument);
        }
    }
};

test "frame: what is inside of a row that left is neither painted nor clicked where it was" {
    const limits: Limits = .{
        .nodes = 64,
        .views = 17,
        .view_depth = 3,
        .entities = 17,
        .descriptions = 64,
        .text_size = 1,
        .texts = 1,
        .glyphs = 16,
        .blocks = 32,
        .primitives = 32,
        .hit_areas = 32,
    };
    // The list changes alone, and then with everything.
    for ([_]bool{ false, true }) |is_whole| {
        var frame: Frame = try .init(testing.allocator, limits, .{ .width = 20, .height = 40 });
        defer frame.deinit(testing.allocator);
        frame.set_root(view_of(0));
        var lamps: Lamps = .{};
        try lamps.expect(&frame);
        lamps.first = 3;
        frame.mark(view_of(0));
        try lamps.expect(&frame);
        try testing.expectEqual(.some_views, frame.painted);
        lamps.lit = 0;
        frame.mark(view_of(9));
        try lamps.expect(&frame);
        lamps.first = 0;
        frame.mark(view_of(0));
        if (is_whole) frame.is_composed = false;
        try lamps.expect(&frame);
        // Both at the same time.
        lamps = .{ .first = 4, .lit = 1 };
        frame.mark(view_of(0));
        frame.mark(view_of(9));
        frame.mark(view_of(10));
        try lamps.expect(&frame);
    }
}

test "frame: an element that takes the place of another one is new for the layout too" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var same_size = box(10, 10, red);
    same_size.key = 1;
    content.views[0] = &.{ .{}, same_size };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    same_size.key = 2;
    content.views[0] = &.{ .{}, same_size };
    frame.mark(view_of(0));
    try show(&frame, &content);
    // The rectangle is the one that the old element had, and the new one never had any.
    try testing.expectEqual(1, frame.engine.changed_count);
}

test "frame: two siblings with the same key both stay" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var one = box(10, 10, red);
    var two = box(10, 10, blue);
    one.key = 7;
    two.key = 7;
    content.views[0] = &.{ .{}, one, two };
    frame.set_root(view_of(0));
    for (0..3) |_| {
        frame.mark(view_of(0));
        try show(&frame, &content);
        try testing.expectEqual(2, frame.scene.items().len);
        try testing.expectEqual(3, frame.tree.node_slots.used());
    }
}

test "frame: an element is found by its key, also among more than the index holds" {
    var frame: Frame = try .init(testing.allocator, .{}, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var rows: [1_500]Element = undefined;
    // One in three has no key, and two of them have the same one.
    for (&rows, 0..) |*row, index| {
        row.* = box(10, 10, red);
        row.key = if (index % 3 == 0) 0 else index;
    }
    rows[1_400].key = 1_399;
    frame.set_root(view_of(0));
    for ([_]usize{ 12, rows.len, 30 }) |count| {
        content.views[0] = rows[0..count];
        frame.mark(view_of(0));
        try show(&frame, &content);
        const nodes = frame.tree.nodes;
        var node = frame.tree.views[frame.tree.root].root;
        for (rows[0..count], 0..) |row, index| {
            const id: ElementId = .{ .view = view_of(0), .key = row.key };
            const found = frame.node_with_key(id);
            // Of the two, the first one.
            try testing.expectEqual(row.key != 0 and index != 1_400, found == node);
            const link = if (index == 0) nodes.items(.first_child) else nodes.items(.next_sibling);
            node = link[node];
        }
        for ([_]u64{ 1_400, 1_500, 9_001 }) |key| {
            const id: ElementId = .{ .view = view_of(0), .key = key };
            try testing.expectEqual(null, frame.node_with_key(id));
        }
    }
}

test "frame: a view that asks for each of its rows is gone through twice at most" {
    var frame: Frame = try .init(testing.allocator, .{}, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var rows: [700]Element = undefined;
    for (&rows, 1..) |*row, key| {
        row.* = box(10, 10, red);
        row.key = key;
    }
    content.views[0] = &rows;
    frame.set_root(view_of(0));
    for (0..3) |_| {
        frame.mark(view_of(0));
        try show(&frame, &content);
        const before = frame.key_index[0].walks_count;
        // Half of them are not there.
        for (1..2 * rows.len) |key| {
            const id: ElementId = .{ .view = view_of(0), .key = key };
            try testing.expectEqual(key <= rows.len, frame.bounds(id) != null);
        }
        try testing.expectEqual(before + 2, frame.key_index[0].walks_count);
    }
}

test "frame: every failed allocation of init is reported and leaks nothing" {
    const attempt = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var frame: Frame = try .init(allocator, small, .{});
            frame.deinit(allocator);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, attempt.run, .{});
}

test "frame: the default limits stay inside the budget" {
    var frame: Frame = try .init(testing.allocator, .{}, .{});
    defer frame.deinit(testing.allocator);
    // Two scenes: the one that is seen and the one where a whole frame is written (ADR 0035).
    const scenes = std.mem.sliceAsBytes(frame.scene.primitives).len +
        std.mem.sliceAsBytes(frame.next.scene.primitives).len;
    try testing.expect(scenes <= 4 << 20);
    const glyphs = std.mem.sliceAsBytes(frame.tree.texts.glyphs.blocks).len;
    try testing.expect(glyphs <= 2 << 20);
    // A test of the layout says so too.
    const engine_bytes = 112;
    const node_bytes = @sizeOf(@import("tree.zig").Node) + engine_bytes;
    try testing.expect(node_bytes * @as(u64, frame.limits.nodes) <= 6 << 20);
    const described = std.mem.sliceAsBytes(frame.update.builder.described).len +
        std.mem.sliceAsBytes(frame.update.items).len;
    try testing.expect(described <= 6 << 20);
}

test "frame: a wrong number refuses the frame, and correcting it goes on" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{ .{}, box(10, 10, red) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    content.views[0] = &.{ .{}, box(10, -10, blue) };
    frame.mark(view_of(0));
    const refusal = frame.build(content.source()).refused;
    try testing.expectEqual(.wrong_number, refusal.cause);
    try testing.expectEqual(view_of(0), refusal.view);
    try testing.expectEqual(red, frame.scene.items()[0].color);
    try testing.expectEqual(.nothing, frame.build(content.source()));
    content.views[0] = &.{ .{}, box(10, 10, blue) };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(blue, frame.scene.items()[0].color);
}

/// A list whose rows are other views each time.
const Pages = struct {
    const rows = 200;
    number: u32 = 0,

    fn describe(
        context: *anyopaque,
        view: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const pages: *const Pages = @ptrCast(@alignCast(context));
        if (view.index > 0) return builder.leaf(box(10, 1, red));
        try builder.open(.{});
        for (0..rows) |row| {
            const index: u32 = @intCast(1 + pages.number * rows + row);
            try builder.leaf(.{ .view = view_of(index) });
        }
        builder.close();
    }
};

test "frame: making room looks once at each view that is kept, however many have to go" {
    const limits: Limits = .{
        .nodes = 1_024,
        // The window, the rows that are seen and the ones that were seen before.
        .views = 1 + 2 * Pages.rows,
        .view_depth = 2,
        .entities = 1 + 4 * Pages.rows,
        .descriptions = 1_024,
        .blocks = 1_024,
        .primitives = 512,
        .hit_areas = 512,
    };
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var pages: Pages = .{};
    frame.set_root(view_of(0));
    for (0..4) |number| {
        pages.number = @intCast(number);
        frame.mark(view_of(0));
        const built = frame.build(.{ .context = &pages, .describe = &Pages.describe });
        try testing.expect(built == .prepared);
        const wanted: u32 = if (number < 2) 0 else Pages.rows;
        try testing.expectEqual(wanted, frame.update.forgotten_count);
        try testing.expect(frame.update.looked_count <= 2 * Pages.rows);
    }
}

test "frame: a view marked before it is shown asks for no frames, and is not out of date later" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{.{}};
    content.views[1] = &.{box(10, 10, red)};
    frame.set_root(view_of(0));
    try show(&frame, &content);
    // As every entity does when it is created.
    frame.mark(view_of(1));
    for (0..3) |_| try testing.expectEqual(.nothing, frame.build(content.source()));
    content.views[1] = &.{box(10, 10, blue)};
    frame.mark(view_of(1));
    content.views[0] = &.{ .{}, .{ .view = view_of(1) } };
    frame.mark(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(blue, frame.scene.items()[0].color);
    try testing.expectEqual(.nothing, frame.build(content.source()));
}

test "frame: a turned element turns its box and its shadow, and nothing else" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var turned = box(40, 20, red);
    turned.turn = 0.5;
    turned.shadow = .{ .y = 2, .blur = 3, .color = blue };
    var content: Content = .{};
    content.views[0] = &.{ box(100, 100, .transparent), turned, box(10, 10, blue) };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    const items = frame.scene.items();
    try testing.expectEqual(3, items.len);
    try testing.expectEqual(0.5, items[0].parameters[2]);
    try testing.expectEqual(0.5, items[1].parameters[2]);
    try testing.expectEqual(0, items[2].parameters[2]);
}

test "frame: what floats is painted over the rest, is clicked first, and nothing cuts it" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    const menu: Element = .{
        .view = view_of(1),
        .floats = true,
        // Told of a press outside of it.
        .on_click = answer(9),
        .style = .{
            .position = .absolute,
            .inset = .{ .left = .{ .points = 10 }, .top = .{ .points = 10 } },
        },
    };
    // A narrow box that clips holds the menu, and a wide one comes after it.
    var holder = box(30, 30, .transparent);
    holder.clips = true;
    var cover = box(100, 60, blue);
    cover.on_click = answer(2);
    content.views[2] = &.{ holder, menu };
    holder.view = view_of(2);
    content.views[0] = &.{ .{}, holder, cover };
    var item = box(50, 20, red);
    item.on_click = answer(7);
    content.views[1] = &.{ .{}, item };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    const items = frame.scene.items();
    try testing.expectEqual(2, items.len);
    try testing.expectEqual(blue, items[0].color);
    try testing.expectEqual(red, items[1].color);
    // Not even the window cuts it, because a popup may show it past the window.
    try testing.expectEqual(1 << 24, items[1].clip.right);
    try testing.expectEqual(7, frame.resolve(40, 15).?.argument);
    try testing.expectEqual(2, frame.resolve(40, 45).?.argument);
    // A press on it closes nothing, and one anywhere else tells it.
    try testing.expectEqual(0, frame.outside_floats(40, 15).count);
    try testing.expectEqual(0, frame.outside_floats(11, 29).count);
    const outside = frame.outside_floats(40, 45);
    try testing.expectEqual(1, outside.count);
    try testing.expectEqual(9, outside.handlers[0].argument);
    try testing.expectEqual(1, frame.outside_floats(61, 15).count);

    // Alone, it is painted again over its own place.
    item.fill = blue;
    content.views[1] = &.{ .{}, item };
    frame.mark(view_of(1));
    try show(&frame, &content);
    try testing.expectEqual(.some_views, frame.painted);
    try testing.expectEqual(blue, frame.scene.items()[1].color);
    try testing.expectEqual(7, frame.resolve(40, 15).?.argument);
    try testing.expectEqual(1, frame.outside_floats(40, 45).count);
}

/// Whether a view of one element takes the pointer when it floats in `around`.
fn takes_input(around: Element, floating: Element, element: Element) !bool {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    content.views[0] = &.{ .{}, .{ .view = view_of(1) } };
    content.views[1] = &.{ around, floating };
    content.views[2] = &.{element};
    frame.set_root(view_of(0));
    try show(&frame, &content);
    try testing.expectEqual(1, frame.floats_in_scene().len);
    return frame.floats_in_scene()[0].takes_input;
}

test "frame: only what floats with something for the pointer takes it" {
    const floating: Element = .{
        .view = view_of(2),
        .floats = true,
        .style = .{ .position = .absolute },
    };
    const text = box(20, 10, red);
    const function = answer(0).function;
    const hovers: Keys = .{ .on_hover = .{ .function = function, .entity = view_of(1) } };
    const waits: Keys = .{ .on_inside = .{ .function = function, .entity = view_of(1) } };
    try testing.expect(!try takes_input(.{}, floating, text));
    // Something to press, something that looks otherwise under the mouse, and something with keys.
    var pressed = text;
    pressed.on_click = answer(1);
    try testing.expect(try takes_input(.{}, floating, pressed));
    var lit = text;
    lit.hovered_fill = blue;
    try testing.expect(try takes_input(.{}, floating, lit));
    var keyed = text;
    keyed.key = 1;
    keyed.keys = &hovers;
    try testing.expect(try takes_input(.{}, floating, keyed));
    var scrolls = text;
    scrolls.key = 1;
    scrolls.scroll = &.{};
    try testing.expect(try takes_input(.{}, floating, scrolls));
    // A press outside of it closes it, and one on it does not.
    var closes = floating;
    closes.on_click = answer(2);
    try testing.expect(try takes_input(.{}, closes, text));
    // It goes when the pointer leaves what is around it, or it waits for the pointer to come.
    try testing.expect(!try takes_input(.{ .key = 1, .keys = &hovers }, floating, text));
    try testing.expect(try takes_input(.{ .key = 1, .keys = &waits }, floating, text));
}

test "frame: an image fills the box inside the padding, over the fill" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var picture = box(40, 30, red);
    picture.image = @fromBackingInt(@intCast(7));
    picture.style.padding = .all(4);
    // Without a fill it still takes a shape, to be seen at all.
    var bare: Element = .{ .style = .{ .width = .{ .points = 10 }, .height = .{ .points = 10 } } };
    bare.image = @fromBackingInt(@intCast(8));
    // A white mask takes the color of its tint.
    bare.tint = blue;
    content.views[0] = &.{ .{}, picture, bare };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    const items = frame.scene.items();
    try testing.expectEqual(3, items.len);
    try testing.expectEqual(.rectangle, items[0].kind);
    try testing.expectEqual(.named_image, items[1].kind);
    try testing.expectEqual(7, items[1].name);
    try testing.expectEqual([4]f32{ 4, 4, 32, 22 }, items[1].bounds);
    try testing.expectEqual(8, items[2].name);
    try testing.expectEqual([4]f32{ 0, 30, 10, 10 }, items[2].bounds);
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
    try testing.expectEqual(white, items[1].color);
    try testing.expectEqual(blue, items[2].color);
}

test "frame: opacity fades what an element paints and what is inside it, but not another view" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var content: Content = .{};
    var outer = box(60, 60, red);
    outer.opacity = 0.5;
    var inner = box(10, 10, red);
    inner.opacity = 0.5;
    inner.border_width = 1;
    inner.border_color = red;
    inner.shadow = .{ .color = red, .blur = 2 };
    var shown = box(10, 10, .transparent);
    shown.view = view_of(1);
    content.views[0] = &.{ outer, inner, shown };
    content.views[1] = &.{box(10, 10, red)};
    frame.set_root(view_of(0));
    try show(&frame, &content);
    const items = frame.scene.items();
    try testing.expectEqual(4, items.len);
    try testing.expectEqual(128, items[0].color.alpha);
    // The shadow, the box and its border of a half inside a half.
    try testing.expectEqual(.shadow, items[1].kind);
    try testing.expectEqual(64, items[1].color.alpha);
    try testing.expectEqual(64, items[2].color.alpha);
    try testing.expectEqual(64, items[2].border_color.alpha);
    try testing.expectEqual(255, items[3].color.alpha);
    // Seen through it or not, the same things are clicked.
    try testing.expectEqual(3, frame.area_count);
}

test "frame: a grid changes its columns, refuses a wrong number, and goes" {
    var limits = small;
    limits.grids = 1;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    const Cells = struct {
        first: ?f32 = 30,
        opacity: f32 = 1,
        has_another: bool = false,

        fn describe(
            context: *anyopaque,
            _: stdx.Handle,
            builder: *Builder,
        ) error{DescriptionFull}!void {
            const table: *@This() = @ptrCast(@alignCast(context));
            const element: Element = .{
                .style = .{ .direction = .row },
                .opacity = table.opacity,
            };
            if (table.first) |first| {
                // The builder copies it, so it may be a temporary.
                const columns = [_]layout.Track{ .{ .points = first }, .{ .share = 1 } };
                try builder.open_grid(element, .{ .columns = &columns });
            } else try builder.open(element);
            try builder.leaf(box(10, 10, red));
            try builder.leaf(box(10, 10, blue));
            if (table.has_another) {
                try builder.open_grid(.{}, .{});
                builder.close();
            }
            builder.close();
        }
    };
    var table: Cells = .{};
    const source: Source = .{ .context = &table, .describe = Cells.describe };
    frame.set_root(view_of(0));
    try testing.expect(frame.build(source) == .prepared);
    try testing.expectEqual(30, frame.scene.items()[1].bounds[0]);

    table.first = 45;
    frame.mark(view_of(0));
    try testing.expect(frame.build(source) == .prepared);
    try testing.expectEqual(45, frame.scene.items()[1].bounds[0]);

    table.first = std.math.nan(f32);
    frame.mark(view_of(0));
    try testing.expectEqual(.wrong_number, frame.build(source).refused.cause);
    table.first = 45;
    // One that would be as solid as any other, were it only put between its ends.
    for ([_]f32{ std.math.inf(f32), -std.math.inf(f32) }) |opacity| {
        table.opacity = opacity;
        frame.mark(view_of(0));
        try testing.expectEqual(.wrong_number, frame.build(source).refused.cause);
    }
    table.opacity = 1;
    table.has_another = true;
    frame.mark(view_of(0));
    try testing.expectEqual(.grids, frame.build(source).refused.cause.full.pool);

    table = .{ .first = null };
    frame.mark(view_of(0));
    try testing.expect(frame.build(source) == .prepared);
    try testing.expectEqual(10, frame.scene.items()[1].bounds[0]);
    try testing.expectEqual(0, frame.tree.few.used(.grids));
}

test "frame: who left a view that floated is told nothing in the name of what took its place" {
    var limits = small;
    limits.keys = 4;
    limits.primitives = 4;
    var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    const field: Element = .{ .key = 1, .keys = &.{ .takes_focus = true } };
    const other: Element = .{ .key = 2, .keys = &.{ .takes_focus = true } };
    var menu: Element = .{ .view = view_of(2), .floats = true, .on_click = answer(5) };
    menu.style.position = .absolute;
    var content: Content = .{};
    content.views[0] = &.{ .{}, .{ .view = view_of(1) }, other };
    content.views[1] = &.{ field, menu };
    content.views[2] = &.{box(5, 5, red)};
    frame.set_root(view_of(0));
    try show(&frame, &content);
    const before: ElementId = .{ .view = view_of(1), .key = 1 };
    frame.focus.current = .{ .view = view_of(0), .key = 2 };
    try testing.expectEqual(1, frame.left_floats(before).count);
    // It closes, and then something that is clicked takes its place, in frames that do not fit.
    const shape = solid(5, 5, blue);
    const tall: Element = .{ .view = view_of(3) };
    content.views[3] = &.{ .{}, shape, shape, shape, shape, shape };
    for ([_][]const Element{
        &.{ field, tall },
        &.{ field, tall, .{ .view = view_of(2), .on_click = answer(9) } },
    }) |elements| {
        content.views[1] = elements;
        frame.mark(view_of(1));
        const refused = frame.build(content.source()).refused;
        try testing.expectEqual(.primitives, refused.cause.full.pool);
        try testing.expectEqual(0, frame.left_floats(before).count);
    }
}

test "frame: what floats and is modal itself is not told that something modal covers it" {
    var limits = small;
    limits.keys = 4;
    var popup: Element = .{ .view = view_of(1), .floats = true, .on_click = answer(5) };
    popup.style.position = .absolute;
    var asks = box(20, 20, blue);
    asks.key = 1;
    asks.keys = &.{ .is_modal = true };
    const button: Element = .{ .key = 2, .keys = &.{ .takes_focus = true } };
    const Case = struct { page: []const Element, popup: []const Element, told: u32 };
    for ([_]Case{
        .{ .page = &.{ .{}, button, popup }, .popup = &.{asks}, .told = 0 },
        // Something modal that is deeper in it.
        .{ .page = &.{ .{}, button, popup }, .popup = &.{ .{}, box(5, 5, red), asks }, .told = 0 },
        // What #298 asks for: it is beside what is modal.
        .{ .page = &.{ .{}, button, popup, asks }, .popup = &.{box(5, 5, red)}, .told = 1 },
    }) |case| {
        var frame: Frame = try .init(testing.allocator, limits, .{ .width = 100, .height = 100 });
        defer frame.deinit(testing.allocator);
        var content: Content = .{};
        content.views[0] = &.{ .{}, button };
        content.views[1] = case.popup;
        frame.set_root(view_of(0));
        try show(&frame, &content);
        content.views[0] = case.page;
        frame.mark(view_of(0));
        try show(&frame, &content);
        try testing.expectEqual(case.told, frame.cut_off.count);
    }
}

test "frame: what floats is told once that it went, also when who hears it is not a view" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var hears = answer(5);
    // A model that nobody shows, as the one of a menu may be.
    hears.entity = view_of(6);
    var popup: Element = .{ .view = view_of(1), .floats = true, .on_click = hears };
    popup.style.position = .absolute;
    var content: Content = .{};
    content.views[0] = &.{ .{}, popup };
    content.views[1] = &.{box(5, 5, red)};
    frame.set_root(view_of(0));
    for ([_]struct { []const Element, u32 }{
        .{ &.{ .{}, popup }, 0 },
        // It is still there.
        .{ &.{ .{}, popup }, 0 },
        .{ &.{.{}}, 1 },
        .{ &.{.{}}, 0 },
    }) |step| {
        content.views[0] = step[0];
        frame.mark(view_of(0));
        try show(&frame, &content);
        try testing.expectEqual(step[1], frame.cut_off.count);
    }
}

test "frame: a click ends on its button also when the frame that comes made it again" {
    var frame: Frame = try .init(testing.allocator, small, .{ .width = 100, .height = 100 });
    defer frame.deinit(testing.allocator);
    var button = box(10, 10, red);
    button.key = 1;
    button.on_click = answer(7);
    var content: Content = .{};
    // With another key, what is around it is another element, and all that is in it is new.
    content.views[0] = &.{ .{ .key = 5 }, button };
    frame.set_root(view_of(0));
    try show(&frame, &content);
    const pressed = frame.clicked_at(5, 5).?;
    content.views[0] = &.{ .{ .key = 6 }, button };
    frame.mark(view_of(0));
    const number = frame.build(content.source()).prepared;
    frame.submit(number);
    // Nobody has seen it yet.
    var released = frame.clicked_at(5, 5).?;
    try testing.expectEqual(pressed.handler, released.handler);
    try testing.expect(frame.is_same_click(&pressed, &released));
    try testing.expect(frame.present(number));
    released = frame.clicked_at(5, 5).?;
    try testing.expect(frame.is_same_click(&pressed, &released));
}
