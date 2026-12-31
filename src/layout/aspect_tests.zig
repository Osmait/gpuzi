//! Boxes with an `aspect` and something inside (ADR 0151).
//!
//! The numbers of the first test are from Chromium 159 and from Firefox 162, which agree in all of
//! them. Each tree was written as nested `<div style="display: flex">`, as in `browser_cases.zig`,
//! and laid out without a window.

const std = @import("std");
const stdx = @import("stdx");
const Engine = @import("engine.zig").Engine;
const Leaves = @import("tree.zig").Leaves;
const Length = @import("style.zig").Length;
const Range = @import("style.zig").Range;
const Rect = @import("style.zig").Rect;
const Sample = @import("sample.zig").Sample;
const Size = @import("style.zig").Size;
const Style = @import("style.zig").Style;
const Tree = @import("tree.zig").Tree;
const none = @import("tree.zig").none;

const expect_equal = std.testing.expectEqual;
const allocator = std.testing.allocator;

/// A box in a `parent` of this size, with a rigid box inside of it.
const Case = struct {
    parent: Style = .{ .align_items = .start },
    size: Size = .{ .width = 400, .height = 300 },
    box: Style,
    cuts: bool = false,
    inside: Size,
    rect: Rect,
};

const row: Style = .{ .direction = .row, .align_items = .start };
const tall: Size = .{ .width = 100, .height = 160 };
const wide: Size = .{ .width = 160, .height = 20 };
const little: Size = .{ .width = 20, .height = 20 };

fn points(length: f32) Length {
    return .{ .points = length };
}

const cases = [_]Case{
    // The height follows the width.
    .{ .box = .{ .width = points(100) }, .inside = tall, .rect = size_of(100, 160) },
    .{ .parent = row, .box = .{ .width = points(100) }, .inside = tall, .rect = size_of(100, 160) },
    .{ .box = .{ .width = .{ .percent = 25 } }, .inside = tall, .rect = size_of(100, 160) },
    .{
        .parent = .{},
        .size = .{ .width = 100, .height = 300 },
        .box = .{},
        .inside = tall,
        .rect = size_of(100, 160),
    },
    .{
        .box = .{ .width = points(100), .padding = .all(10) },
        .inside = .{ .width = 80, .height = 90 },
        .rect = size_of(100, 110),
    },
    // What it says of its own height counts, and not what is inside.
    .{
        .box = .{ .width = points(100), .min_height = points(0) },
        .inside = tall,
        .rect = size_of(100, 100),
    },
    .{
        .box = .{ .width = points(100), .min_height = points(130) },
        .inside = tall,
        .rect = size_of(100, 130),
    },
    .{
        .box = .{ .width = points(100), .min_height = .{ .percent = 50 } },
        .inside = tall,
        .rect = size_of(100, 150),
    },
    .{
        .box = .{ .width = points(100), .max_height = points(120) },
        .inside = tall,
        .rect = size_of(100, 120),
    },
    .{
        .box = .{ .width = points(100), .max_height = points(50) },
        .inside = tall,
        .rect = size_of(100, 50),
    },
    .{ .box = .{ .width = points(100) }, .cuts = true, .inside = tall, .rect = size_of(100, 100) },
    // Without room it keeps the larger of the two.
    .{
        .size = .{ .width = 200, .height = 50 },
        .box = .{ .width = points(100) },
        .inside = little,
        .rect = size_of(100, 100),
    },
    .{
        .size = .{ .width = 200, .height = 50 },
        .box = .{ .width = points(100) },
        .inside = tall,
        .rect = size_of(100, 160),
    },
    .{
        .box = .{ .width = points(100), .basis = points(30) },
        .inside = tall,
        .rect = size_of(100, 160),
    },
    // The width follows the height.
    .{ .box = .{ .height = points(100) }, .inside = wide, .rect = size_of(160, 100) },
    .{
        .parent = row,
        .box = .{ .height = points(100) },
        .inside = wide,
        .rect = size_of(160, 100),
    },
    .{
        .parent = .{ .direction = .row },
        .size = .{ .width = 400, .height = 100 },
        .box = .{},
        .inside = wide,
        .rect = size_of(160, 100),
    },
    .{
        .parent = .{ .direction = .row },
        .size = .{ .width = 400, .height = 100 },
        .box = .{ .min_height = points(50) },
        .inside = wide,
        .rect = size_of(160, 100),
    },
    .{
        .box = .{ .height = points(100), .min_width = points(0) },
        .inside = wide,
        .rect = size_of(100, 100),
    },
    .{
        .box = .{ .height = points(100), .max_width = points(120) },
        .inside = wide,
        .rect = size_of(120, 100),
    },
    .{ .box = .{ .height = points(100) }, .cuts = true, .inside = wide, .rect = size_of(100, 100) },
    .{
        .parent = row,
        .size = .{ .width = 50, .height = 300 },
        .box = .{ .height = points(100) },
        .inside = little,
        .rect = size_of(100, 100),
    },
    .{
        .parent = row,
        .size = .{ .width = 50, .height = 300 },
        .box = .{ .height = points(100), .min_width = points(0) },
        .inside = little,
        .rect = size_of(50, 100),
    },
    // Out of the flow.
    .{
        .box = .{ .position = .absolute, .width = points(100) },
        .inside = tall,
        .rect = size_of(100, 160),
    },
    .{
        .size = .{ .width = 100, .height = 100 },
        .box = .{
            .position = .absolute,
            .inset = .{
                .left = points(0),
                .top = points(0),
                .right = points(0),
                .bottom = points(0),
            },
        },
        .inside = tall,
        .rect = size_of(100, 160),
    },
    .{
        .size = .{ .width = 400, .height = 200 },
        .box = .{ .position = .absolute, .height = .{ .percent = 50 } },
        .inside = wide,
        .rect = size_of(160, 100),
    },
};

fn size_of(width: f32, height: f32) Rect {
    return .{ .width = width, .height = height };
}

test "layout: a box with an aspect is no smaller than what is inside of it" {
    for (cases, 0..) |case, number| {
        errdefer std.debug.print("case {d}\n", .{number});
        var sample: Sample(3) = .{};
        const root = sample.add(none, case.parent);
        var style = case.box;
        style.aspect = 1;
        // Not across, as the text of a card.
        style.align_items = .start;
        const box = sample.add(root, style);
        sample.style[box] = sample.style[box].cutting(case.cuts);
        _ = sample.add(box, .{
            .width = points(case.inside.width),
            .height = points(case.inside.height),
            .shrink = 0,
        });
        var engine: Engine = try .init(allocator, 3);
        defer engine.deinit(allocator);
        engine.compute(sample.tree(), root, case.size);
        try expect_equal(case.rect, engine.rects[box]);
    }
}

test "layout: what is after a box with an aspect goes after what is inside of it" {
    var sample: Sample(4) = .{};
    const root = sample.add(none, .{ .direction = .row, .wrap = true, .align_content = .start });
    const square = sample.add(root, .{ .width = points(80), .aspect = 1, .align_self = .start });
    _ = sample.add(square, .{ .content = .{ .width = 80, .height = 110 } });
    const next = sample.add(root, .{ .content = .{ .width = 80, .height = 10 } });
    var engine: Engine = try .init(allocator, 4);
    defer engine.deinit(allocator);
    engine.compute(sample.tree(), root, .{ .width = 100, .height = 300 });
    try expect_equal(size_of(80, 110), engine.rects[square]);
    const below: Rect = .{ .y = 110, .width = 80, .height = 10 };
    try expect_equal(below, engine.rects[next]);
}

test "layout: an aspect grows in a grid too" {
    var sample: Sample(5) = .{};
    const root = sample.add(none, .{ .align_items = .start, .justify_items = .start });
    sample.set_grid(root, .{ .columns = &.{ .auto, .{ .share = 1 } } });
    const flat = sample.add(root, .{ .height = points(100), .aspect = 1 });
    _ = sample.add(flat, .{ .content = wide });
    const square = sample.add(root, .{ .width = points(100), .aspect = 1 });
    _ = sample.add(square, .{ .content = tall });
    var engine: Engine = try .init(allocator, 5);
    defer engine.deinit(allocator);
    engine.compute(sample.tree(), root, .{ .width = 400, .height = 300 });
    try expect_equal(size_of(160, 100), engine.rects[flat]);
    const beside: Rect = .{ .x = 160, .width = 100, .height = 160 };
    try expect_equal(beside, engine.rects[square]);
}

/// The first leaf is a text of 16 words of 20 by 10, and the others are images.
const Words = struct {
    text: u32,
    measured: u32 = 0,

    fn leaves(words: *Words) Leaves {
        return .{
            .context = words,
            .widths = &widths,
            .height = &height,
            .baseline = &baseline,
        };
    }

    fn widths(context: *const anyopaque, node: u32) ?Range {
        const words: *const Words = @ptrCast(@alignCast(context));
        return if (node == words.text) .{ .min = 20, .max = 320 } else null;
    }

    fn height(context: *const anyopaque, node: u32, width: f32) ?f32 {
        const words: *Words = @ptrCast(@alignCast(@constCast(context)));
        if (node != words.text) return null;
        words.measured += 1;
        return 10 * @ceil(16 / @max(1, @floor(width / 20)));
    }

    fn baseline(_: *const anyopaque, _: u32, _: f32) ?f32 {
        return null;
    }
};

test "layout: a text makes its box larger than its aspect, and an image does not" {
    var sample: Sample(4) = .{};
    const root = sample.add(none, .{ .align_items = .start });
    const text = sample.add(root, .{ .width = points(40), .aspect = 1 });
    // A photo, a drawing or a video, of this size by itself.
    const image = sample.add(root, .{ .width = points(40), .aspect = 1, .content = tall });
    const flat = sample.add(root, .{ .height = points(10), .aspect = 1, .content = wide });
    var words: Words = .{ .text = text };
    var tree = sample.tree();
    tree.leaves = words.leaves();
    var engine: Engine = try .init(allocator, 4);
    defer engine.deinit(allocator);
    engine.compute(tree, root, .{ .width = 400, .height = 300 });
    // Two words in each line.
    try expect_equal(size_of(40, 80), engine.rects[text]);
    try expect_equal(Rect{ .y = 80, .width = 40, .height = 40 }, engine.rects[image]);
    try expect_equal(Rect{ .y = 120, .width = 10, .height = 10 }, engine.rects[flat]);
    // The longest word is what a width that follows cannot do without.
    const before = sample.style[text];
    sample.style[text] = .from(&.{ .height = points(10), .aspect = 1 });
    engine.mark_style(tree, text, &before);
    engine.compute(tree, root, .{ .width = 400, .height = 300 });
    try expect_equal(size_of(20, 10), engine.rects[text]);
}

test "layout: a text in a box with an aspect is measured as often as in any other" {
    var counts: [2]u32 = undefined;
    for (&counts, [_]f32{ 0, 1 }) |*count, aspect| {
        var sample: Sample(2) = .{};
        const root = sample.add(none, .{ .align_items = .start });
        const text = sample.add(root, .{ .width = points(40), .aspect = aspect });
        var words: Words = .{ .text = text };
        var tree = sample.tree();
        tree.leaves = words.leaves();
        var engine: Engine = try .init(allocator, 2);
        defer engine.deinit(allocator);
        engine.compute(tree, root, .{ .width = 400, .height = 300 });
        // Another height of the window changes nothing in there.
        engine.compute(tree, root, .{ .width = 400, .height = 200 });
        count.* = words.measured;
    }
    try expect_equal([2]u32{ 1, 1 }, counts);
}

test "layout: a box with an aspect follows what is inside when it changes, and when it is cut" {
    var sample: Sample(4) = .{};
    const root = sample.add(none, .{ .align_items = .start });
    const square = sample.add(root, .{ .width = points(100), .aspect = 1 });
    const flat = sample.add(root, .{ .height = points(100), .aspect = 1 });
    _ = sample.add(square, .{ .content = tall });
    var engine: Engine = try .init(allocator, 4);
    defer engine.deinit(allocator);
    var prng: stdx.Prng = .init(5);
    for (0..200) |_| {
        // Either box has it inside, and it may be cut there or not.
        const box = if (prng.chance(50)) square else flat;
        const before = sample.style[box];
        sample.style[box] = before.cutting(prng.chance(30));
        engine.mark_style(sample.tree(), box, &before);
        const outer = sample.parent[3];
        const content: Size = .{
            .width = @floatFromInt(prng.below(200)),
            .height = @floatFromInt(prng.below(200)),
        };
        const kept = sample.style[3];
        sample.style[3] = .from(&.{ .content = content });
        engine.mark_style(sample.tree(), 3, &kept);
        if (box != outer) {
            sample.remove(3);
            sample.append(box, 3);
            engine.mark(sample.tree(), outer);
            engine.mark(sample.tree(), box);
        }
        engine.compute(sample.tree(), root, .{ .width = 400, .height = 1000 });
        const cuts = sample.style[box].cell.cuts;
        const other = engine.rects[if (box == square) flat else square];
        try expect_equal([2]f32{ 100, 100 }, .{ other.width, other.height });
        const rect = engine.rects[box];
        const needed = if (box == square) content.height else content.width;
        const side = if (cuts) 100 else @max(100, needed);
        try expect_equal(side, if (box == square) rect.height else rect.width);
        try expect_equal(100, if (box == square) rect.width else rect.height);
    }
}

test "layout: what cuts keeps its shape in a row, also when there is no room for all" {
    // The picture of a person, with a long name inside, beside a text that fills the row.
    for ([_]f32{ 0, 1 }) |shrink| for ([_]f32{ 10, 52, 60, 300 }) |beside| {
        var sample: Sample(4) = .{};
        const root = sample.add(none, .{ .direction = .row, .height = points(48) });
        const box = sample.add(root, .{ .direction = .row, .aspect = 1, .shrink = shrink });
        const inside = sample.add(box, .{ .content = wide, .shrink = 0 });
        _ = sample.add(root, .{ .content = .{ .width = beside, .height = 20 }, .shrink = 0 });
        sample.style[box] = sample.style[box].cutting(true);
        var engine: Engine = try .init(allocator, 4);
        defer engine.deinit(allocator);
        engine.mark(sample.tree(), root);
        engine.compute(sample.tree(), root, .{ .width = 100, .height = 48 });
        errdefer std.debug.print("shrink {d}, beside {d}\n", .{ shrink, beside });
        try expect_equal(size_of(48, 48), engine.rects[box]);
        // One with less inside gives way as far as that, when it may.
        sample.style[inside] = .from(&.{ .content = little, .shrink = 0 });
        engine.mark(sample.tree(), inside);
        engine.compute(sample.tree(), root, .{ .width = 100, .height = 48 });
        const narrow = @min(@max(100 - beside, 20), 48);
        try expect_equal(size_of(if (shrink == 0) 48 else narrow, 48), engine.rects[box]);
    };
}

test "layout: a box with an aspect that says the least width that it had already is as narrow" {
    // `aspect` had written this width from `min_height`, and then what is inside counts. Said by
    // the app, it does not.
    var sample: Sample(2) = .{};
    const root = sample.add(none, .{});
    const box = sample.add(root, .{
        .position = .absolute,
        .aspect = 1,
        .inset = .{ .top = points(6), .bottom = points(9) },
        .min_height = points(5),
    });
    var words: Words = .{ .text = box };
    var tree = sample.tree();
    tree.leaves = words.leaves();
    var engine: Engine = try .init(allocator, 2);
    defer engine.deinit(allocator);
    for ([_]Length{ .auto, points(5), .auto, points(5) }) |least| {
        const before = sample.style[box];
        var style = before.unpack();
        style.min_width = least;
        sample.style[box] = .from(&style);
        engine.mark_style(tree, box, &before);
        engine.compute(tree, root, .{ .width = 6, .height = 1 });
        const width: f32 = if (least == .auto) 20 else 5;
        try expect_equal(width, engine.rects[box].width);
    }
}
