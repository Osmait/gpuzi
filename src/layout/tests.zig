//! Values worked out by hand, and how much work a change costs.

const std = @import("std");
const Engine = @import("engine.zig").Engine;
const Rect = @import("style.zig").Rect;
const Sample = @import("sample.zig").Sample;
const Size = @import("style.zig").Size;
const Style = @import("style.zig").Style;
const Track = @import("grid.zig").Track;
const extent_max = @import("style.zig").extent_max;
const none = @import("tree.zig").none;

const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const allocator = std.testing.allocator;

fn leaf(width: f32, height: f32) Style {
    return .{ .content = .{ .width = width, .height = height } };
}

/// A box of exactly this size, which neither grows nor shrinks.
fn fixed(width: f32, height: f32) Style {
    return .{ .width = .{ .points = width }, .height = .{ .points = height }, .shrink = 0 };
}

fn restyle(engine: *Engine, sample: anytype, node: u32, style: Style) void {
    const before = sample.style[node];
    sample.style[node] = .from(&style);
    engine.mark_style(sample.tree(), node, &before);
}

fn expect_rects(expected: []const Rect, sample: anytype, available: Size) !void {
    var engine: Engine = try .init(allocator, sample.parent.len);
    defer engine.deinit(allocator);
    engine.compute(sample.tree(), 0, available);
    try expectEqualSlices(Rect, expected, engine.rects[0..expected.len]);
}

test "layout: a column of two rows" {
    var sample: Sample(4) = .{};
    const root = sample.add(none, .{ .padding = .all(2), .gap = 3, .align_items = .start });
    _ = sample.add(root, leaf(10, 5));
    const row = sample.add(root, .{ .direction = .row, .padding = .all(1) });
    var narrow = leaf(9, 4);
    narrow.width = .{ .points = 7 };
    _ = sample.add(row, narrow);
    try expect_rects(&.{
        .{ .x = 0, .y = 0, .width = 100, .height = 50 },
        .{ .x = 2, .y = 2, .width = 10, .height = 5 },
        .{ .x = 2, .y = 10, .width = 9, .height = 6 },
        .{ .x = 1, .y = 1, .width = 7, .height = 4 },
    }, &sample, .{ .width = 100, .height = 50 });
}

test "layout: a box with an aspect and padding may be of any height, however small" {
    var sample: Sample(2) = .{};
    const root = sample.add(none, .{ .align_items = .start });
    var style: Style = .{ .aspect = 1, .padding = .all(8), .shrink = 0 };
    style.height = .{ .points = 100 };
    const box = sample.add(root, style);
    var engine: Engine = try .init(allocator, sample.parent.len);
    defer engine.deinit(allocator);
    var height: f32 = 100;
    while (true) : (height *= 0.5) {
        style.height = .{ .points = height };
        restyle(&engine, &sample, box, style);
        engine.compute(sample.tree(), root, .{ .width = 200, .height = 200 });
        // The padding always has its place.
        const side = @max(16, height);
        const expected: Rect = .{ .width = side, .height = side };
        try expectEqual(expected, engine.rects[box]);
        if (height == 0) break;
    }
}

test "layout: growing shares the free space by factor" {
    var sample: Sample(3) = .{};
    const root = sample.add(none, .{ .direction = .row, .gap = 10 });
    var one = leaf(20, 5);
    one.grow = 1;
    _ = sample.add(root, one);
    one.grow = 2;
    _ = sample.add(root, one);
    // 100 - 10 - 20 - 20 = 50 are free in the first case; here 110, so 20 + 20 and 20 + 40.
    try expect_rects(&.{
        .{ .width = 110, .height = 30 },
        .{ .x = 0, .width = 40, .height = 30 },
        .{ .x = 50, .width = 60, .height = 30 },
    }, &sample, .{ .width = 110, .height = 30 });
}

test "layout: shrinking weighs the factor by the size and stops at the content" {
    var sample: Sample(3) = .{};
    const root = sample.add(none, .{ .direction = .row });
    var wide = leaf(10, 5);
    wide.width = .{ .points = 90 };
    _ = sample.add(root, wide);
    var stubborn = leaf(28, 5);
    stubborn.width = .{ .points = 30 };
    _ = sample.add(root, stubborn);
    // 40 are missing. By size they would be 60 and 20, but the second needs 28, so 52 and 28.
    try expect_rects(&.{
        .{ .width = 80, .height = 30 },
        .{ .x = 0, .width = 52, .height = 30 },
        .{ .x = 52, .width = 28, .height = 30 },
    }, &sample, .{ .width = 80, .height = 30 });
}

test "layout: lines, their spacing and what stretches in them" {
    var sample: Sample(4) = .{};
    const root = sample.add(none, .{ .direction = .row, .wrap = true, .gap = 4 });
    _ = sample.add(root, leaf(30, 10));
    _ = sample.add(root, leaf(26, 20));
    _ = sample.add(root, leaf(40, 10));
    // 30 + 4 + 26 fill 60 exactly. The lines are 20 and 10 tall, and share 60 - 34 = 26.
    try expect_rects(&.{
        .{ .width = 60, .height = 60 },
        .{ .x = 0, .y = 0, .width = 30, .height = 33 },
        .{ .x = 34, .y = 0, .width = 26, .height = 33 },
        .{ .x = 0, .y = 37, .width = 40, .height = 23 },
    }, &sample, .{ .width = 60, .height = 60 });
}

test "layout: an absolute box does not push its siblings" {
    var sample: Sample(3) = .{};
    const root = sample.add(none, .{ .padding = .all(10) });
    var floating = leaf(20, 10);
    floating.position = .absolute;
    floating.inset = .{ .right = .{ .points = 5 }, .bottom = .{ .percent = 10 } };
    _ = sample.add(root, floating);
    _ = sample.add(root, leaf(30, 15));
    // The insets count from the edges, not from the padding.
    try expect_rects(&.{
        .{ .width = 100, .height = 100 },
        .{ .x = 75, .y = 80, .width = 20, .height = 10 },
        .{ .x = 10, .y = 10, .width = 80, .height = 15 },
    }, &sample, .{ .width = 100, .height = 100 });
}

test "layout: a taller text moves what is below the box that has it" {
    var sample: Sample(5) = .{};
    const root = sample.add(none, .{ .align_items = .start });
    const row = sample.add(root, .{ .direction = .row, .padding = .all(1) });
    const text = sample.add(row, leaf(10, 10));
    const below = sample.add(root, leaf(5, 5));
    const bar = sample.add(row, .{ .width = .{ .points = 3 } });
    var engine: Engine = try .init(allocator, 5);
    defer engine.deinit(allocator);
    const available: Size = .{ .width = 50, .height = 90 };
    engine.compute(sample.tree(), root, available);
    restyle(&engine, &sample, text, leaf(10, 14));
    engine.compute(sample.tree(), root, available);
    try expectEqual(Rect{ .width = 15, .height = 16 }, engine.rects[row]);
    try expectEqual(16, engine.rects[below].y);
    try expectEqual(14, engine.rects[bar].height);
    try expectEqual(4, engine.changed_count);
}

test "layout: stretching the lines of a column arranges its items again" {
    var sample: Sample(5) = .{};
    const root = sample.add(none, .{ .wrap = true });
    _ = sample.add(root, leaf(20, 40));
    const row = sample.add(root, .{ .direction = .row });
    var growing = leaf(15, 30);
    growing.grow = 1;
    _ = sample.add(row, growing);
    _ = sample.add(row, leaf(5, 10));
    // Two lines, 20 and 20 wide, share the other 60. Inside the second, the first item grows.
    try expect_rects(&.{
        .{ .width = 100, .height = 60 },
        .{ .x = 0, .width = 50, .height = 40 },
        .{ .x = 50, .width = 50, .height = 30 },
        .{ .x = 0, .width = 45, .height = 30 },
        .{ .x = 45, .width = 5, .height = 30 },
    }, &sample, .{ .width = 100, .height = 60 });
}

test "layout: a zero has no sign" {
    var sample: Sample(2) = .{};
    const root = sample.add(none, .{ .align_items = .start });
    var empty = fixed(-0.0, -0.0);
    empty.position = .absolute;
    empty.inset = .{ .right = .{ .points = 10 }, .top = .{ .points = -0.0 } };
    _ = sample.add(root, empty);
    var engine: Engine = try .init(allocator, 2);
    defer engine.deinit(allocator);
    engine.rects[1] = .{ .x = 1, .y = 1, .width = 1, .height = 1 };
    engine.compute(sample.tree(), 0, .{ .width = 10, .height = 10 });
    const zeros = std.mem.zeroes(Rect);
    try expectEqualSlices(u8, std.mem.asBytes(&zeros), std.mem.asBytes(&engine.rects[1]));
}

test "layout: a box as wide as its content does not wrap it because of rounding" {
    for (0..64) |step| {
        const part: f32 = 0.37 * @as(f32, @floatFromInt(step));
        var sample: Sample(5) = .{};
        const root = sample.add(none, .{ .align_items = .start });
        const row = sample.add(root, .{
            .direction = .row,
            .wrap = true,
            .gap = 0.3,
            .padding = .all(part + 0.1),
        });
        for (0..3) |_| _ = sample.add(row, leaf(10.1 + part, 5));
        var engine: Engine = try .init(allocator, 5);
        defer engine.deinit(allocator);
        engine.compute(sample.tree(), root, .{ .width = 500, .height = 50 });
        for (engine.rects[2..5]) |rect| {
            try expectEqual(part + 0.1, rect.y);
            try expectEqual(10.1 + part, rect.width);
        }
    }
}

test "layout: an item goes to the last column and to a row after the 16th" {
    var sample: Sample(3) = .{};
    const root = sample.add(none, .{ .align_items = .start });
    sample.set_grid(root, .{ .other_rows = .{ .points = 1 } });
    var far = leaf(3, 1);
    far.column = .{ .at = 15 };
    far.row = .{ .at = 200 };
    _ = sample.add(root, far);
    // Only the row is said, and the first column of it is taken.
    var beside = leaf(2, 1);
    beside.row = .{ .at = 200 };
    _ = sample.add(root, beside);
    try expect_rects(&.{
        .{ .x = 0, .y = 0, .width = 100, .height = 201 },
        .{ .x = 2, .y = 200, .width = 3, .height = 1 },
        .{ .x = 0, .y = 200, .width = 2, .height = 1 },
    }, &sample, .{ .width = 100, .height = 201 });
}

test "layout: enormous requests stay finite" {
    var sample: Sample(4) = .{};
    const huge = std.math.floatMax(f32);
    const root = sample.add(none, .{ .direction = .row, .gap = huge });
    const row = sample.add(root, .{
        .width = .{ .percent = huge },
        .grow = huge,
        .margin = .{ .left = -huge },
        .padding = .all(huge),
    });
    _ = sample.add(row, leaf(huge, huge));
    _ = sample.add(root, .{ .basis = .{ .points = huge }, .shrink = huge });
    var engine: Engine = try .init(allocator, 4);
    defer engine.deinit(allocator);
    engine.compute(sample.tree(), 0, .{ .width = huge, .height = huge });
    for (engine.rects) |rect| {
        try std.testing.expect(std.math.isFinite(rect.x) and std.math.isFinite(rect.y));
        try std.testing.expect(rect.width <= 2 * extent_max and rect.height <= 2 * extent_max);
    }
}

test "layout: nothing marked is no work, and only what moved is reported" {
    var sample: Sample(5) = .{};
    const root = sample.add(none, .{});
    for (0..3) |_| _ = sample.add(root, fixed(10, 10));
    var engine: Engine = try .init(allocator, 5);
    defer engine.deinit(allocator);
    const available: Size = .{ .width = 50, .height = 50 };
    engine.compute(sample.tree(), root, available);
    try expectEqual(4, engine.changed_count);

    engine.compute(sample.tree(), root, available);
    try expectEqual(0, engine.changed_count);
    try expectEqual(0, engine.visited_count);

    restyle(&engine, &sample, 2, fixed(10, 12));
    engine.compute(sample.tree(), root, available);
    try expectEqualSlices(u32, &.{ 2, 3 }, engine.changed[0..engine.changed_count]);
    try expectEqual(22, engine.rects[3].y);
}

test "layout: several changes of one style before computing count together" {
    var sample: Sample(3) = .{};
    const root = sample.add(none, .{ .direction = .row });
    const first = sample.add(root, fixed(10, 10));
    const second = sample.add(root, fixed(10, 10));
    var engine: Engine = try .init(allocator, 3);
    defer engine.deinit(allocator);
    const available: Size = .{ .width = 50, .height = 50 };
    engine.compute(sample.tree(), root, available);
    var wide = fixed(20, 10);
    restyle(&engine, &sample, first, wide);
    // The parent sees nothing of this one, and still has to learn about the one before.
    wide.gap = 3;
    restyle(&engine, &sample, first, wide);
    engine.compute(sample.tree(), root, available);
    try expectEqual(20, engine.rects[second].x);
}

test "layout: slots are reused, and removed nodes stay out" {
    var sample: Sample(5) = .{};
    const root = sample.add(none, .{});
    const first = sample.add(root, .{});
    const second = sample.add(root, .{});
    const inner = sample.add(first, fixed(10, 10));
    var engine: Engine = try .init(allocator, 5);
    defer engine.deinit(allocator);
    const available: Size = .{ .width = 50, .height = 50 };
    engine.compute(sample.tree(), root, available);
    try expectEqual(10, engine.rects[second].y);

    // Marked and then removed in the same frame. Its old links still point into the tree.
    restyle(&engine, &sample, inner, fixed(10, 99));
    sample.remove(first);
    engine.mark(sample.tree(), root);
    engine.compute(sample.tree(), root, available);
    try expectEqualSlices(u32, &.{second}, engine.changed[0..engine.changed_count]);

    // The slot of `first` is now a child of `second`.
    sample.first_child[first] = none;
    sample.style[first] = .from(&fixed(7, 8));
    sample.append(second, first);
    engine.reset(first);
    engine.mark(sample.tree(), second);
    engine.compute(sample.tree(), root, available);
    try expectEqual(Rect{ .width = 7, .height = 8 }, engine.rects[first]);
    try expectEqual(8, engine.rects[second].height);
    try expectEqual(2, engine.changed_count);
}

const Measured = struct { recolor: u32, text: u32, taller: u32, all: u32 };

/// A window with a sidebar and a list of `count` rows of fixed height, each one with a text.
fn measure_rows(comptime count: u32) !Measured {
    const nodes_max = 2 * count + 3;
    const sample = try allocator.create(Sample(nodes_max));
    defer allocator.destroy(sample);
    sample.* = .{};
    const root = sample.add(none, .{ .direction = .row });
    _ = sample.add(root, .{ .width = .{ .points = 200 }, .shrink = 0 });
    const list = sample.add(root, .{ .grow = 1 });
    for (0..count) |index| {
        const row = sample.add(list, .{
            .direction = .row,
            .height = .{ .points = 24 },
            .shrink = 0,
        });
        // One text is wider than the rest, so the width of the list does not depend on the others.
        _ = sample.add(row, leaf(if (index == 0) 300 else 100, 14));
    }
    var engine: Engine = try .init(allocator, nodes_max);
    defer engine.deinit(allocator);
    const tree = sample.tree();
    const available: Size = .{ .width = 800, .height = 600 };
    engine.compute(tree, root, available);
    var result: Measured = undefined;
    result.all = engine.visited_count;
    try expectEqual(sample.count, engine.changed_count);
    try expectEqual(24 * (count - 1), engine.rects[sample.count - 2].y);

    // A row in the middle: its leaf has the index after its own.
    const row = 3 + 2 * (count / 2);
    // Marked although nothing that matters here changed.
    engine.mark(tree, row + 1);
    engine.compute(tree, root, available);
    try expectEqual(0, engine.changed_count);
    result.recolor = engine.visited_count;

    restyle(&engine, sample, row + 1, leaf(120, 14));
    engine.compute(tree, root, available);
    try expectEqualSlices(u32, &.{row + 1}, engine.changed[0..engine.changed_count]);
    result.text = engine.visited_count;

    var taller = sample.style[row].unpack();
    taller.height = .{ .points = 30 };
    restyle(&engine, sample, row, taller);
    engine.compute(tree, root, available);
    // The row, its stretched text and every row below it.
    try expectEqual(2 + (count - count / 2 - 1), engine.changed_count);
    result.taller = engine.visited_count;
    return result;
}

test "layout: work follows the change and not the number of siblings" {
    const few = try measure_rows(100);
    const many = try measure_rows(3_000);
    try expectEqual(few.recolor, many.recolor);
    try expectEqual(few.text, many.text);
    try std.testing.expect(many.text <= 40);
    // A taller row moves its siblings, so here the work has to grow.
    try std.testing.expect(many.taller > 3_000);
    try std.testing.expect(many.taller < many.all / 2);
}

test "layout: a leaf of fixed size among 3,000 leaves" {
    const count = 3_000;
    const sample = try allocator.create(Sample(count + 1));
    defer allocator.destroy(sample);
    sample.* = .{};
    const root = sample.add(none, .{});
    for (0..count) |_| _ = sample.add(root, fixed(100, 20));
    var engine: Engine = try .init(allocator, count + 1);
    defer engine.deinit(allocator);
    const available: Size = .{ .width = 800, .height = 600 };
    engine.compute(sample.tree(), root, available);
    var other = fixed(100, 20);
    other.content = .{ .width = 30, .height = 10 };
    restyle(&engine, sample, 1_500, other);
    engine.compute(sample.tree(), root, available);
    try expectEqual(0, engine.changed_count);
    try std.testing.expect(engine.visited_count <= 20);
}

test "layout: what keeps its start has its letters where they are seen" {
    const cases = [_]Style{
        .{ .direction = .row, .align_items = .end },
        .{ .direction = .row, .wrap = true, .align_content = .end },
        .{ .direction = .row, .wrap = true, .wrap_reverse = true },
        .{ .justify_content = .end },
        .{ .reverse = true },
    };
    for (cases) |case| for ([_]bool{ false, true }) |keeps| {
        var sample: Sample(4) = .{};
        const root = sample.add(none, .{ .direction = .row, .align_items = .baseline });
        var style = case;
        style.width = .{ .points = 10 };
        style.height = .{ .points = 20 };
        style.shrink = 0;
        const box = sample.add(root, style);
        const inside = sample.add(box, fixed(10, 60));
        const beside = sample.add(root, leaf(10, 5));
        var engine: Engine = try .init(allocator, sample.parent.len);
        defer engine.deinit(allocator);
        engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
        // Its end is at the end of the box, 40 are above it, and the other one ends there too.
        try expectEqual(-40, engine.rects[inside].y);
        try expectEqual(15, engine.rects[beside].y);
        // The other axis changes nothing here.
        _ = engine.keep_start(sample.tree(), box, .{ .horizontal = true, .vertical = keeps });
        engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
        try expectEqual(@as(f32, if (keeps) 0 else -40), engine.rects[inside].y);
        try expectEqual(@as(f32, if (keeps) 55 else 15), engine.rects[beside].y);
    };
}

test "layout: an absolute box without insets wraps before the edge of its parent" {
    const Alone = struct { style: Style, x: f32, width: f32 };
    // As Brave 159 places them, which is Chromium. Firefox does the same with what starts at the
    // left. The others go out of their parent there, and the specification asks for these.
    const cases = [_]Alone{
        .{ .style = .{}, .x = 10, .width = 90 },
        .{ .style = .{ .align_items = .center }, .x = 0, .width = 85 },
        .{ .style = .{ .align_items = .end }, .x = 0, .width = 75 },
        .{ .style = .{ .wrap = true, .wrap_reverse = true }, .x = 0, .width = 75 },
        .{ .style = .{ .direction = .row }, .x = 10, .width = 90 },
        .{ .style = .{ .direction = .row, .justify_content = .center }, .x = 0, .width = 85 },
        .{ .style = .{ .direction = .row, .justify_content = .end }, .x = 0, .width = 75 },
        .{ .style = .{ .direction = .row, .reverse = true }, .x = 0, .width = 75 },
    };
    var sample: Sample(7) = .{};
    const parent = sample.add(none, .{});
    const over = sample.add(parent, .{ .position = .absolute, .direction = .row, .wrap = true });
    for (0..5) |_| _ = sample.add(over, fixed(20, 10));
    // The same engine for all of them: where it goes also decides how wide it is.
    var engine: Engine = try .init(allocator, sample.parent.len);
    defer engine.deinit(allocator);
    engine.compute(sample.tree(), parent, .{ .width = 100, .height = 100 });
    for (cases) |case| {
        var style = case.style;
        style.padding = .{ .left = 10, .right = 25 };
        restyle(&engine, &sample, parent, style);
        engine.compute(sample.tree(), parent, .{ .width = 100, .height = 100 });
        try expectEqual(case.x, engine.rects[over].x);
        try expectEqual(case.width, engine.rects[over].width);
        try expectEqual(20, engine.rects[over].height);
    }
}

test "layout: what the engine keeps of each box has a known size" {
    const kept = @sizeOf(std.meta.Child(@FieldType(Engine, "nodes"))) +
        @sizeOf(std.meta.Child(@FieldType(Engine, "items"))) + @sizeOf(Rect) +
        // `changed` and the five queues.
        6 * @sizeOf(u32);
    try expectEqual(112, kept);
}

test "layout: letters inside of a column that wraps are looked for at the first width" {
    var sample: Sample(6) = .{};
    const root = sample.add(none, .{});
    const row = sample.add(root, .{ .direction = .row, .align_items = .baseline });
    const column = sample.add(row, .{ .wrap = true });
    const card = sample.add(column, .{});
    const size: Size = .{ .width = 10, .height = 10 };
    _ = sample.add(card, .{ .aspect = 0.5, .content = size });
    var style: Style = .{ .width = .{ .points = 70 }, .content = size };
    const other = sample.add(column, style);
    var engine: Engine = try .init(allocator, sample.parent.len);
    defer engine.deinit(allocator);
    const available: Size = .{ .width = 200, .height = 200 };
    engine.compute(sample.tree(), root, available);
    for ([_]f32{ 5, 10, 5 }) |height| {
        style.content.height = height;
        restyle(&engine, &sample, other, style);
        engine.compute(sample.tree(), root, available);
        try expect_as_new(&engine, sample.tree(), root, available);
    }
}

test "layout: letters inside of a column that wraps stay when only what is around it changes" {
    var sample: Sample(7) = .{};
    const root = sample.add(none, .{});
    const row = sample.add(root, .{ .direction = .row, .align_items = .baseline });
    const size: Size = .{ .width = 10, .height = 10 };
    const beside = sample.add(row, .{ .content = size });
    const column = sample.add(row, .{ .wrap = true });
    const card = sample.add(column, .{});
    _ = sample.add(card, .{ .aspect = 0.5, .content = size });
    _ = sample.add(column, .{ .width = .{ .points = 70 }, .content = size });
    var engine: Engine = try .init(allocator, sample.parent.len);
    defer engine.deinit(allocator);
    // The window, and then the item beside the column.
    for ([_]f32{ 200, 12, 200, 12 }) |height| {
        const available: Size = .{ .width = 200, .height = height };
        engine.compute(sample.tree(), root, available);
        try expect_as_new(&engine, sample.tree(), root, available);
    }
    const available: Size = .{ .width = 200, .height = 200 };
    for ([_]f32{ 5, 40, 10 }) |height| {
        restyle(&engine, &sample, beside, .{ .content = .{ .width = 10, .height = height } });
        engine.compute(sample.tree(), root, available);
        try expect_as_new(&engine, sample.tree(), root, available);
    }
}

/// What was there before leaves no mark: a new engine puts every box in the same place.
fn expect_as_new(engine: *const Engine, tree: anytype, root: u32, available: Size) !void {
    var fresh: Engine = try .init(allocator, @intCast(engine.rects.len));
    defer fresh.deinit(allocator);
    fresh.compute(tree, root, available);
    for (engine.rects, fresh.rects) |kept, new| try expectEqual(new, kept);
}

test "layout: a row that wraps is no narrower than its widest item, whatever a margin takes away" {
    // The widest item takes 10, and all of them in one line take 7: less than it needs at least.
    var pulled: Style = .{ .shrink = 0 };
    pulled.margin.left = -3;
    // With room for all, with none, and in a parent that is as wide as what is inside.
    for ([_]f32{ 100, 2 }) |width| for ([_]bool{ false, true }) |is_nested| {
        var sample: Sample(5) = .{};
        const root = sample.add(none, .{ .align_items = .start });
        const around = if (is_nested) sample.add(root, .{ .align_items = .start }) else root;
        const row = sample.add(around, .{ .direction = .row, .wrap = true });
        const item = sample.add(row, fixed(10, 16));
        _ = sample.add(row, pulled);
        var engine: Engine = try .init(allocator, sample.parent.len);
        defer engine.deinit(allocator);
        engine.compute(sample.tree(), root, .{ .width = width, .height = 100 });
        try expectEqual(10, engine.rects[row].width);
        if (is_nested) try expectEqual(10, engine.rects[around].width);
        try expectEqual(Rect{ .width = 10, .height = 16 }, engine.rects[item]);
    };
}

test "layout: in a row, one that wraps is no narrower than its widest item either" {
    var sample: Sample(4) = .{};
    const root = sample.add(none, .{ .direction = .row, .align_items = .start });
    const row = sample.add(root, .{ .direction = .row, .wrap = true, .shrink = 0 });
    _ = sample.add(row, fixed(10, 16));
    var pulled: Style = .{ .shrink = 0 };
    pulled.margin.left = -3;
    _ = sample.add(row, pulled);
    var engine: Engine = try .init(allocator, sample.parent.len);
    defer engine.deinit(allocator);
    engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
    try expectEqual(10, engine.rects[row].width);
}

test "layout: what left a row whose letters meet is no more work for its new parent" {
    // The same tree, where the item was always beside the row or came out of it.
    var visited: [2]u32 = undefined;
    for ([_]bool{ false, true }, &visited) |was_in_row, *count| {
        var sample: Sample(5) = .{};
        const root = sample.add(none, .{});
        for (0..2) |_| _ = sample.add(root, fixed(5, 5));
        const row = sample.add(root, .{ .direction = .row, .align_items = .baseline });
        const item = sample.add(if (was_in_row) row else root, fixed(5, 5));
        var engine: Engine = try .init(allocator, sample.parent.len);
        defer engine.deinit(allocator);
        engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
        if (was_in_row) {
            engine.mark(sample.tree(), row);
            sample.remove(item);
            sample.append(root, item);
            engine.mark(sample.tree(), root);
            engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
        }
        engine.mark(sample.tree(), item);
        engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
        count.* = engine.visited_count;
    }
    try expectEqual(visited[0], visited[1]);
}

test "layout: a row whose letters meet no more is no more work for a change of one item" {
    // Each of them, when it was always so and when its letters met before.
    for ([_]Style{
        .{ .direction = .row, .align_items = .start },
        .{ .direction = .row, .align_items = .start, .wrap = true },
        .{ .align_items = .baseline },
        .{ .align_items = .start },
    }) |style| {
        var visited: [2]u32 = undefined;
        for ([_]Style{ style, .{ .direction = .row, .align_items = .baseline } }, &visited) |
            before,
            *count,
        | {
            var sample: Sample(4) = .{};
            const root = sample.add(none, before);
            for (0..2) |_| _ = sample.add(root, fixed(5, 5));
            const item = sample.add(root, fixed(5, 5));
            var engine: Engine = try .init(allocator, sample.parent.len);
            defer engine.deinit(allocator);
            engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
            sample.style[root] = .from(&style);
            engine.mark(sample.tree(), root);
            engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
            engine.mark(sample.tree(), item);
            engine.compute(sample.tree(), root, .{ .width = 100, .height = 100 });
            count.* = engine.visited_count;
        }
        try expectEqual(visited[0], visited[1]);
    }
}

test "layout: a child that is as wide as its text, or absolute, changes only its own place" {
    const over: Style = .{
        .position = .absolute,
        .width = .{ .points = 5 },
        .height = .{ .points = 5 },
        .inset = .{ .left = .{ .points = 1 }, .top = .{ .points = 1 } },
    };
    var visited: [2][2]u32 = undefined;
    for ([_]u32{ 40, 400 }, &visited) |count, *looked| {
        var sample: Sample(803) = .{};
        const root = sample.add(none, .{});
        const box = sample.add(root, .{ .shrink = 0, .align_items = .start });
        for (0..count) |_| {
            const item = sample.add(box, .{ .shrink = 0 });
            _ = sample.add(item, leaf(30, 14));
        }
        const last = sample.add(box, over);
        var engine: Engine = try .init(allocator, sample.parent.len);
        defer engine.deinit(allocator);
        const window: Size = .{ .width = 800, .height = 600 };
        engine.compute(sample.tree(), root, window);
        restyle(&engine, &sample, 3 + 2 * (count / 2), leaf(35, 14));
        engine.compute(sample.tree(), root, window);
        try expectEqual(2, engine.changed_count);
        looked[0] = engine.visited_count;
        var moved = over;
        moved.inset.left = .{ .points = 2 };
        restyle(&engine, &sample, last, moved);
        engine.compute(sample.tree(), root, window);
        try expectEqual(1, engine.changed_count);
        looked[1] = engine.visited_count;
    }
    try expectEqual(visited[0], visited[1]);
}

test "layout: an absolute child with a taller text is no work for the others, in any parent" {
    const Parent = enum { column, row, grid };
    for (std.enums.values(Parent)) |kind| {
        var visited: [2]u32 = undefined;
        for ([_]u32{ 40, 400 }, &visited) |count, *looked| {
            var sample: Sample(404) = .{};
            const root = sample.add(none, .{});
            const box = sample.add(root, .{
                .direction = if (kind == .row) .row else .column,
                .shrink = 0,
            });
            if (kind == .grid) sample.set_grid(box, .{ .columns = &.{ .auto, .auto } });
            for (0..count) |_| _ = sample.add(box, fixed(1, 1));
            const over = sample.add(box, .{ .position = .absolute });
            const words = sample.add(over, leaf(30, 14));
            var engine: Engine = try .init(allocator, sample.parent.len);
            defer engine.deinit(allocator);
            const window: Size = .{ .width = 800, .height = 600 };
            engine.compute(sample.tree(), root, window);
            restyle(&engine, &sample, words, leaf(35, 28));
            engine.compute(sample.tree(), root, window);
            try expectEqual(2, engine.changed_count);
            try expectEqual(28, engine.rects[over].height);
            looked.* = engine.visited_count;
        }
        try expectEqual(visited[0], visited[1]);
    }
}

test "layout: a text in a cell of a grid that gets wider is no work for the other cells" {
    var visited: [2][2]u32 = undefined;
    for ([_]bool{ false, true }, &visited) |is_grid, *each| {
        for ([_]u32{ 40, 400 }, each) |count, *looked| {
            var sample: Sample(802) = .{};
            const root = sample.add(none, .{});
            const box = sample.add(root, .{ .shrink = 0 });
            // Nothing in a cell can change these columns.
            const columns: [4]Track = @splat(.{ .points = 90 });
            if (is_grid) sample.set_grid(box, .{ .columns = &columns });
            for (0..count) |_| {
                const cell = sample.add(box, .{ .shrink = 0 });
                _ = sample.add(cell, leaf(30, 14));
            }
            var engine: Engine = try .init(allocator, sample.parent.len);
            defer engine.deinit(allocator);
            const window: Size = .{ .width = 800, .height = 600 };
            engine.compute(sample.tree(), root, window);
            restyle(&engine, &sample, 3 + 2 * (count / 2), leaf(35, 14));
            engine.compute(sample.tree(), root, window);
            try expectEqual(0, engine.changed_count);
            looked.* = engine.visited_count;
        }
    }
    try expectEqual([2]u32{ 20, 20 }, visited[0]);
    try expectEqual(visited[1][0], visited[1][1]);
}

const Widened = struct { looks: u32, changed: u32 };

/// A text in the middle of a grid of `count` cells gets wider.
fn widen_in_grid(comptime count: u32, columns: []const Track, style: Style) !Widened {
    const sample = try allocator.create(Sample(2 * count + 2));
    defer allocator.destroy(sample);
    sample.* = .{};
    const root = sample.add(none, .{});
    const box = sample.add(root, style);
    sample.set_grid(box, .{ .columns = columns });
    for (0..count) |index| {
        const cell = sample.add(box, .{ .shrink = 0 });
        // Those of the first row say how wide the columns are that ask what is in them.
        _ = sample.add(cell, leaf(if (index < columns.len) 60 else 30, 14));
    }
    var engine: Engine = try .init(allocator, sample.parent.len);
    defer engine.deinit(allocator);
    const window: Size = .{ .width = 800, .height = 600 };
    engine.compute(sample.tree(), root, window);
    restyle(&engine, sample, 3 + 2 * (count / 2), leaf(35, 14));
    engine.compute(sample.tree(), root, window);
    return .{ .looks = engine.visited_count, .changed = engine.changed_count };
}

test "layout: a cell as wide as its text changes only its own place in columns of points" {
    const columns: [4]Track = @splat(.{ .points = 90 });
    for ([_]@FieldType(Style, "justify_items"){ .start, .center, .end }) |mode| {
        const style: Style = .{ .shrink = 0, .justify_items = mode };
        const few = try widen_in_grid(40, &columns, style);
        const many = try widen_in_grid(400, &columns, style);
        try expectEqual(2, few.changed);
        try expectEqual(few, many);
    }
}

test "layout: columns that come out as they were are no work for the cells" {
    const kinds = [_][4]Track{
        @splat(.auto),
        @splat(.{ .share = 1 }),
        .{ .auto, .{ .points = 90 }, .{ .share = 1 }, .auto },
    };
    for (&kinds) |*columns| for ([_]@FieldType(Style, "justify_items"){ .stretch, .start }) |mode| {
        const style: Style = .{ .shrink = 0, .justify_items = mode };
        const many = try widen_in_grid(400, columns, style);
        try expectEqual(@as(u32, if (mode == .stretch) 0 else 2), many.changed);
        // Each cell twice, to ask what is in it and how wide it is, and the way down to the text.
        try std.testing.expect(many.looks <= 2 * 400 + 30);
    };
}
