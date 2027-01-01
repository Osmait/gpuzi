//! Texts in a window, with letters that are easy to count.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Builder = @import("element.zig").Builder;
const Element = @import("element.zig").Element;
const ElementId = @import("keys.zig").ElementId;
const Frame = @import("frame.zig").Frame;
const RowTarget = @import("frame.zig").RowTarget;
const Limits = @import("limits.zig").Limits;
const PlainText = @import("plain_text.zig").PlainText;
const Pointed = @import("keys.zig").Pointed;
const Fingerprint = @import("texts.zig").Fingerprint;
const Text = @import("texts.zig").Text;
const expect = std.testing.expect;
const expect_equal = std.testing.expectEqual;

const limits: Limits = .{
    .nodes = 16,
    .views = 4,
    .view_depth = 2,
    .entities = 4,
    .descriptions = 16,
    .text_size = 256,
    .texts = 3,
    .glyphs = 48,
    .keys = 2,
    .scrolls = 1,
    .blocks = 4,
    .primitives = 64,
    .hit_areas = 16,
};

const red: scene.Color = .{ .red = 255, .green = 0, .blue = 0 };

/// A column with some elements.
const Window = struct {
    frame: Frame = undefined,
    plain: PlainText = .{},
    /// Around all of them.
    outer: Element = .{},
    elements: []const Element = &.{},

    fn init(window: *Window, width: f32) !void {
        return window.init_with(width, limits);
    }

    fn init_with(window: *Window, width: f32, room: Limits) !void {
        window.frame = try .init(std.testing.allocator, room, .{ .width = width, .height = 100 });
        window.frame.text_maker = window.plain.maker();
        window.frame.set_root(view);
    }

    fn deinit(window: *Window) void {
        window.frame.deinit(std.testing.allocator);
    }

    const view: stdx.Handle = .{ .index = 0, .generation = 1 };

    fn describe(
        context: *anyopaque,
        _: stdx.Handle,
        builder: *Builder,
    ) error{DescriptionFull}!void {
        const window: *Window = @ptrCast(@alignCast(context));
        try builder.open(window.outer);
        for (window.elements) |element| try builder.leaf(element);
        builder.close();
    }

    fn build(window: *Window, elements: []const Element) @FieldType(Frame, "refusal") {
        window.elements = elements;
        window.frame.mark(view);
        return switch (window.frame.build(.{ .context = window, .describe = &describe })) {
            .prepared => |number| {
                window.frame.submit(number);
                _ = window.frame.present(number);
                return null;
            },
            .nothing => null,
            .refused => |refusal| refusal,
        };
    }

    /// Each letter with its place, in the order in which they are drawn.
    fn expect_letters(window: *const Window, expected: []const Letter) !void {
        const primitives = window.frame.scene.items();
        try expect_equal(expected.len, primitives.len);
        for (expected, primitives) |letter, primitive| {
            try expect_equal(.named_glyph, primitive.kind);
            try expect_equal(letter[0], primitive.name);
            try expect_equal([2]f32{ letter[1], letter[2] }, primitive.bounds[0..2].*);
        }
    }

    fn expect_colors(window: *const Window, expected: []const scene.Color) !void {
        const primitives = window.frame.scene.items();
        try expect_equal(expected.len, primitives.len);
        for (expected, primitives) |color, primitive| try expect_equal(color, primitive.color);
    }

    const Letter = struct { u8, f32, f32 };
};

/// Letters of 10 x 10, each line right below the one before.
fn written(bytes: []const u8) Element {
    return .{
        .text = .{ .bytes = bytes, .style = .{ .size = 10, .line_height = 1, .color = red } },
    };
}

test "texts: letters follow each other, words go to the next line, and what is below moves" {
    var window: Window = .{};
    try window.init(20);
    defer window.deinit();
    try expect_equal(null, window.build(&.{ written("ab cd"), written("e") }));
    // Five wide in all, and four fit. They stand at three quarters of each line.
    try window.expect_letters(&.{
        .{ 'a', 0, 7.5 },  .{ 'b', 5, 7.5 },  .{ 'c', 0, 17.5 },
        .{ 'd', 5, 17.5 }, .{ 'e', 0, 27.5 },
    });
    try expect_equal(red, window.frame.scene.items()[0].color);
}

test "texts: only a text that changed is turned into glyphs again" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    var one = written("one");
    try expect_equal(null, window.build(&.{ one, written("two") }));
    try expect_equal(2, window.plain.count);
    try expect_equal(null, window.build(&.{ one, written("six") }));
    try expect_equal(3, window.plain.count);
    // Another color and another size are the same glyphs.
    one.text.?.style.color.blue = 9;
    one.text.?.style.size = 20;
    try expect_equal(null, window.build(&.{ one, written("six") }));
    try expect_equal(3, window.plain.count);
    try window.expect_letters(&.{
        .{ 'o', 0, 15 },   .{ 'n', 10, 15 },  .{ 'e', 20, 15 },
        .{ 's', 0, 27.5 }, .{ 'i', 5, 27.5 }, .{ 'x', 10, 27.5 },
    });
    // Another family is not.
    one.text.?.style.family = 1;
    try expect_equal(null, window.build(&.{ one, written("six") }));
    try expect_equal(4, window.plain.count);
}

test "texts: the space between letters counts for the lines, the caret and the mouse" {
    var window: Window = .{};
    try window.init(28);
    defer window.deinit();
    var element = written("ab cd");
    element.text.?.style.letter_spacing = 2;
    try expect_equal(null, window.build(&.{element}));
    // Without it all of them fit in 28.
    try window.expect_letters(&.{
        .{ 'a', 0, 7.5 }, .{ 'b', 7, 7.5 }, .{ 'c', 0, 17.5 }, .{ 'd', 7, 17.5 },
    });
    try expect_equal(1, window.plain.count);
    try expect_equal(null, window.build(&.{element}));
    try expect_equal(1, window.plain.count);
    const texts = &window.frame.tree.texts;
    const slot = window.frame.tree.nodes.items(.text)[
        window.frame.tree.nodes.items(.first_child)[window.frame.tree.views[0].root]
    ];
    const box: scene.Rect = .{ .x = 0, .y = 0, .width = 28, .height = 20 };
    try expect_equal(0, texts.offset_at(slot, box, 3, 5));
    try expect_equal(1, texts.offset_at(slot, box, 4, 5));
    // It changes alone, and with the size, so that it is as long as before.
    for ([_][2]f32{ .{ 10, -1 }, .{ 20, -1 }, .{ 20, 0 } }, 2..) |look, count| {
        element.text.?.style.size, element.text.?.style.letter_spacing = look;
        try expect_equal(null, window.build(&.{element}));
        try expect_equal(count, window.plain.count);
        const second = window.frame.scene.items()[1];
        try expect_equal(look[0] / 2 + look[1], second.bounds[0]);
    }
    var long = field("ab", &caret_at(2));
    long.text.?.style.letter_spacing = 3;
    try expect_equal(null, window.build(&.{long}));
    try expect_equal(16, box_of(&window, blue).?[0]);
}

test "texts: it goes to the middle or to the end, inside its padding" {
    var window: Window = .{};
    try window.init(40);
    defer window.deinit();
    var element = written("ab");
    element.style.padding = .all(3);
    element.text.?.style.alignment = .center;
    try expect_equal(null, window.build(&.{element}));
    try window.expect_letters(&.{ .{ 'a', 15, 10.5 }, .{ 'b', 20, 10.5 } });
    element.text.?.style.alignment = .end;
    try expect_equal(null, window.build(&.{element}));
    try window.expect_letters(&.{ .{ 'a', 27, 10.5 }, .{ 'b', 32, 10.5 } });
}

test "texts: the room of a line that is left over goes half above and half below" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    var element = written("a\nb");
    element.text.?.style.line_height = 2;
    try expect_equal(null, window.build(&.{element}));
    // Letters of 10 in lines of 20, so 5 above them, and they stand 7.5 further down.
    try window.expect_letters(&.{ .{ 'a', 0, 12.5 }, .{ 'b', 0, 32.5 } });
}

test "texts: without wrapping only a line break starts a line" {
    var window: Window = .{};
    try window.init(10);
    defer window.deinit();
    var element = written("a b\nc");
    element.text.?.style.wraps = false;
    try expect_equal(null, window.build(&.{element}));
    // The space is drawn as any other: it is the picture of the glyph what is empty.
    const primitives = window.frame.scene.items();
    try expect_equal(4, primitives.len);
    try expect_equal([2]f32{ 10, 7.5 }, primitives[2].bounds[0..2].*);
    try expect_equal([2]f32{ 0, 17.5 }, primitives[3].bounds[0..2].*);
}

test "texts: only the first lines are seen, and there is only room for them" {
    var window: Window = .{};
    try window.init(12);
    defer window.deinit();
    var element = written("ab cd ef");
    // Exactly the lines that there are is all of them.
    for ([_]u32{ 0, 3, 4 }) |lines_max| {
        element.text.?.marks = &.{ .lines_max = lines_max };
        try expect_equal(null, window.build(&.{ element, written("z") }));
        const primitives = window.frame.scene.items();
        try expect_equal(7, primitives.len);
        try expect_equal([2]f32{ 0, 37.5 }, primitives[6].bounds[0..2].*);
    }
    element.text.?.marks = &.{ .lines_max = 2 };
    try expect_equal(null, window.build(&.{ element, written("z") }));
    try window.expect_letters(&.{
        .{ 'a', 0, 7.5 },  .{ 'b', 5, 7.5 },
        .{ 'c', 0, 17.5 }, .{ 'd', 5, 17.5 },
        .{ 'z', 0, 27.5 },
    });
    // The last one ends in the "…", also when it had room for all of its letters.
    element.text.?.style.has_ellipsis = true;
    try expect_equal(null, window.build(&.{ element, written("z") }));
    const primitives = window.frame.scene.items();
    try expect_equal(5, primitives.len);
    try expect_equal('c', primitives[2].name);
    try expect_equal([2]f32{ 5, 17.5 }, primitives[3].bounds[0..2].*);
    try expect_equal([2]f32{ 0, 27.5 }, primitives[4].bounds[0..2].*);
}

test "texts: a line that is cut in the middle keeps both of its ends, and they are clicked" {
    var window: Window = .{};
    try window.init(25);
    defer window.deinit();
    var element = written("abcdefgh");
    element.text.?.style.wraps = false;
    element.text.?.style.has_ellipsis = true;
    element.text.?.marks = &.{ .cuts_middle = true };
    try expect_equal(null, window.build(&.{element}));
    // Five letters fit, and one of them is the "…".
    try window.expect_letters(&.{
        .{ 'a', 0, 7.5 },  .{ 'b', 5, 7.5 },  .{ '~', 10, 7.5 },
        .{ 'g', 15, 7.5 }, .{ 'h', 20, 7.5 },
    });
    const box: scene.Rect = .{ .x = 0, .y = 0, .width = 25, .height = 10 };
    const texts = &window.frame.tree.texts;
    try expect_equal(1, texts.offset_at(0, box, 6, 5));
    try expect_equal(7, texts.offset_at(0, box, 20.5, 5));
    try expect_equal(8, texts.offset_at(0, box, 24, 5));
    // One that fits is whole.
    element.text.?.bytes = "abcde";
    try expect_equal(null, window.build(&.{element}));
    try expect_equal(5, window.frame.scene.items().len);
}

test "texts: what follows a group lights up with it, and what does not stays" {
    const size: layout.Style = .{ .width = .{ .points = 10 }, .height = .{ .points = 10 } };
    const alone: Element = .{ .style = size, .fill = red, .hovered_fill = green };
    var along = alone;
    along.paint = &.{ .follows_group = true, .pressed_fill = blue };
    var window: Window = .{ .outer = .{ .paint = &.{ .is_group = true } } };
    try window.init(100);
    defer window.deinit();
    try expect_equal(null, window.build(&.{ alone, along }));
    try window.expect_colors(&.{ red, red });
    // Over the box of both, and over none of them.
    window.frame.hover(.{ .x = 50, .y = 15 });
    try expect_equal(null, window.build(&.{ alone, along }));
    try window.expect_colors(&.{ red, green });
    window.frame.hold(true);
    try expect_equal(null, window.build(&.{ alone, along }));
    try window.expect_colors(&.{ red, blue });
    window.frame.hold(false);
    window.frame.hover(.{ .x = 5, .y = 5 });
    try expect_equal(null, window.build(&.{ alone, along }));
    try window.expect_colors(&.{ green, green });
    window.frame.hover(null);
    try expect_equal(null, window.build(&.{ alone, along }));
    try window.expect_colors(&.{ red, red });
}

test "texts: a line under a part, or through it, is as thick as the part says" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    var element = written("abcd");
    for ([_]f32{ 1, 3 }) |thickness| {
        const line: Text.Line = .{ .thickness = thickness, .color = green };
        element.text.?.parts = &.{
            .{ .start = 0, .end = 2, .is_underlined = true, .under = line },
            .{ .start = 2, .end = 4, .is_struck = true, .through = line },
        };
        try expect_equal(null, window.build(&.{element}));
        var count: u32 = 0;
        for (window.frame.scene.items()) |primitive| {
            if (primitive.kind == .named_glyph) continue;
            try expect_equal(green, primitive.color);
            try expect_equal(thickness, primitive.bounds[3]);
            count += 1;
        }
        try expect_equal(2, count);
    }
}

test "texts: a text with a caret has all its lines" {
    var window: Window = .{};
    try window.init(12);
    defer window.deinit();
    var element = written("ab cd");
    element.text.?.marks = &.{ .caret = .{ .offset = 5, .color = red }, .lines_max = 1 };
    try expect_equal(null, window.build(&.{ element, written("z") }));
    const primitives = window.frame.scene.items();
    try expect_equal([2]f32{ 0, 27.5 }, primitives[primitives.len - 1].bounds[0..2].*);
}

test "texts: exactly full and one too many, of texts, of glyphs and of bytes" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    const block = "0123456789abcdef";
    const full = [_]Element{ written(block), written(block), written(block) };
    try expect_equal(null, window.build(&full));
    const before = window.frame.scene.items().len;

    var refusal = window.build(&(full ++ .{written("")})).?;
    try expect_equal(.texts, refusal.cause.full.pool);
    refusal = window.build(&.{ written(block), written(block), written(block ++ "x") }).?;
    try expect_equal(.glyphs, refusal.cause.full.pool);
    try expect_equal(48, refusal.cause.full.capacity);
    refusal = window.build(&.{written(&@as([257]u8, @splat('y')))}).?;
    try expect_equal(.text_size, refusal.cause.full.pool);
    // The window is as it was, and the next change that fits is shown.
    try expect_equal(before, window.frame.scene.items().len);
    try expect_equal(null, window.build(&.{ written(block ++ block ++ block), written("") }));
    try expect_equal(null, window.build(&.{}));
    try expect_equal(0, window.frame.scene.items().len);
    try expect_equal(0, window.frame.tree.texts.slots.used());
    try expect_equal(0, window.frame.tree.texts.blocks_used());
}

test "texts: lines outside of what is seen are not drawn" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    const lines = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no";
    var element = written(lines);
    element.style.shrink = 0;
    element.style.margin.top = -30;
    try expect_equal(null, window.build(&.{element}));
    // Fifteen lines of 10 in a window of 100, moved 30 up, and one more on each side because
    // letters may leave their line.
    const primitives = window.frame.scene.items();
    try expect(primitives.len >= 10 and primitives.len <= 15);
    // 'm' is the last one inside, and 'n' the one after it.
    try expect_equal('n', primitives[primitives.len - 1].name);
    for (primitives) |primitive| try expect(primitive.bounds[1] > -10);
}

test "texts: a size that makes no sense refuses the frame" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    for ([_]Text.Style{
        .{ .size = 0 },
        .{ .size = std.math.nan(f32) },
        .{ .size = 1e9 },
        .{ .letter_spacing = std.math.nan(f32) },
        .{ .letter_spacing = -1e9 },
        .{ .line_height = -1 },
        .{ .line_height = std.math.inf(f32) },
    }) |style| {
        const refusal = window.build(&.{.{ .text = .{ .bytes = "a", .style = style } }}).?;
        try expect_equal(.wrong_number, refusal.cause);
    }
}

/// A field of 40 x 10 whose text may be longer, with a caret and something selected.
fn field(bytes: []const u8, marks: *const Text.Marks) Element {
    var element = written(bytes);
    element.text.?.style.wraps = false;
    element.text.?.marks = marks;
    element.clips = true;
    element.key = 1;
    element.style.height = .{ .points = 10 };
    return element;
}

fn caret_at(offset: u32) Text.Marks {
    return .{ .caret = .{ .offset = offset, .color = blue } };
}

const blue: scene.Color = .{ .red = 0, .green = 0, .blue = 255 };
const green: scene.Color = .{ .red = 0, .green = 255, .blue = 0 };

fn box_of(window: *const Window, color: scene.Color) ?[4]f32 {
    return for (window.frame.scene.items()) |primitive| {
        if (std.meta.eql(primitive.color, color)) break primitive.bounds;
    } else null;
}

test "texts: the caret goes between letters, also in an empty text" {
    var window: Window = .{};
    try window.init(40);
    defer window.deinit();
    for ([_]f32{ 0, 5, 10 }, 0..) |x, offset| {
        try expect_equal(null, window.build(&.{field("ab", &caret_at(@intCast(offset)))}));
        try expect_equal([4]f32{ x, 0, 2, 10 }, box_of(&window, blue).?);
    }
    try expect_equal(null, window.build(&.{field("", &caret_at(0))}));
    try expect_equal([4]f32{ 0, 0, 2, 10 }, box_of(&window, blue).?);
    // After the spaces at the end, which take no room in any other text.
    try expect_equal(null, window.build(&.{field("a  ", &caret_at(3))}));
    try expect_equal(15, box_of(&window, blue).?[0]);
}

test "texts: a long text moves to show the caret, and no more than needed" {
    var window: Window = .{};
    try window.init(40);
    defer window.deinit();
    const long = "0123456789abcdef";
    // Sixteen letters of 5 in a box of 40.
    const cases = [_]struct { offset: u32, caret: f32 }{
        .{ .offset = 0, .caret = 0 },
        .{ .offset = 8, .caret = 38 },
        .{ .offset = 16, .caret = 38 },
        .{ .offset = 12, .caret = 20 },
        .{ .offset = 2, .caret = 0 },
        .{ .offset = 5, .caret = 15 },
    };
    for (cases) |case| {
        try expect_equal(null, window.build(&.{field(long, &caret_at(case.offset))}));
        try expect_equal(case.caret, box_of(&window, blue).?[0]);
    }
    // A shorter one leaves no gap.
    try expect_equal(null, window.build(&.{field("012", &caret_at(3))}));
    try expect_equal(15, box_of(&window, blue).?[0]);
}

test "texts: in a text that wraps the caret stays in its box after the spaces of a row" {
    const Alignment = @import("texts.zig").Alignment;
    const Case = struct { bytes: []const u8, alignment: Alignment, is_back: bool, x: f32 };
    for ([_]Case{
        .{ .bytes = "01234567  ", .alignment = .start, .is_back = false, .x = 38 },
        .{ .bytes = "01  ", .alignment = .end, .is_back = false, .x = 38 },
        .{ .bytes = "01  ", .alignment = .start, .is_back = false, .x = 20 },
        .{ .bytes = "01234567  ", .alignment = .start, .is_back = true, .x = 0 },
        .{ .bytes = "01  ", .alignment = .start, .is_back = true, .x = 20 },
    }) |case| {
        var window: Window = .{ .plain = .{ .is_right_to_left = case.is_back } };
        try window.init(40);
        defer window.deinit();
        var element = field(case.bytes, &caret_at(@intCast(case.bytes.len)));
        element.text.?.style.wraps = true;
        element.text.?.style.alignment = case.alignment;
        try expect_equal(null, window.build(&.{element}));
        const caret: ?[4]f32 = .{ case.x, 0, 2, 10 };
        try expect_equal(caret, box_of(&window, blue));
    }
}

test "texts: from right to left the caret is where the letters are, also after spaces" {
    var window: Window = .{ .plain = .{ .is_right_to_left = true } };
    try window.init(40);
    defer window.deinit();
    // Seen as "ba", with its right edge at 40. The caret goes left from there.
    for ([_]f32{ 35, 30, 25, 20 }, 1..) |x, offset| {
        try expect_equal(null, window.build(&.{field("ab  ", &caret_at(@intCast(offset)))}));
        try expect_equal(x, box_of(&window, blue).?[0]);
        const letters = window.frame.scene.items();
        try expect_equal([2]f32{ 30, 35 }, .{ letters[0].bounds[0], letters[1].bounds[0] });
    }
    // Eight letters fill the box, so the text moves for whoever writes spaces after them.
    try expect_equal(null, window.build(&.{field("01234567  ", &caret_at(10))}));
    try expect_equal(0, box_of(&window, blue).?[0]);
}

test "texts: a word that is too wide goes on in the next line, only if it is asked to" {
    var window: Window = .{};
    try window.init(20);
    defer window.deinit();
    var element = written("abcdefgh");
    try expect_equal(null, window.build(&.{element}));
    // What sticks out is not drawn.
    try expect(window.frame.scene.items().len < 8);
    // The glyphs are the same, and where they go is not.
    const count = window.plain.count;
    element.text.?.marks = &.{ .breaks_words = true };
    try expect_equal(null, window.build(&.{ element, written("z") }));
    const letters = window.frame.scene.items();
    try expect_equal([2]f32{ 0, 7.5 }, letters[0].bounds[0..2].*);
    try expect_equal([2]f32{ 15, 17.5 }, letters[7].bounds[0..2].*);
    try expect_equal([2]f32{ 0, 27.5 }, letters[8].bounds[0..2].*);
    try expect_equal(count + 1, window.plain.count);
    element.text.?.marks = null;
    try expect_equal(null, window.build(&.{element}));
    try expect(window.frame.scene.items().len < 8);
}

test "texts: words may be broken from the frame that also changes the text, in all of it" {
    const texts = [_][]const u8{
        "abcdefgh\nabcdefgh\nabcdefgh",
        "abcdefgh\nabcdefgh\nabcdefghi",
        "abcdefgh\nxabcdefgh\nabcdefgh",
    };
    for (texts) |after| for ([_]bool{ false, true }) |breaks| {
        // One window comes from the other text and the other way to cut, and the other does not.
        var sizes: [2][2]f32 = undefined;
        for (&sizes, [_]bool{ true, false }) |*size, had_another| {
            var window: Window = .{};
            try window.init(20);
            defer window.deinit();
            window.frame.tree.texts.section_size_min = 4;
            var element = written(texts[0]);
            element.key = 1;
            element.style.align_self = .start;
            var marks: Text.Marks = .{ .breaks_words = !breaks };
            element.text.?.marks = &marks;
            if (had_another) try expect_equal(null, window.build(&.{element}));
            element.text.?.bytes = after;
            marks.breaks_words = breaks;
            try expect_equal(null, window.build(&.{element}));
            const entry = &window.frame.tree.texts.entries[0];
            try expect(entry.sections.first != entry.sections.last);
            const box = window.frame.bounds(.{ .view = Window.view, .key = 1 }).?;
            size.* = .{ box.width, box.height };
        }
        try expect_equal(sizes[1], sizes[0]);
    };
}

test "texts: what is selected has a box behind its letters" {
    var window: Window = .{};
    try window.init(40);
    defer window.deinit();
    var marks = caret_at(4);
    marks.selection = .{ .start = 1, .end = 4, .color = green };
    try expect_equal(null, window.build(&.{field("abcdef", &marks)}));
    try expect_equal([4]f32{ 5, 0, 15, 10 }, box_of(&window, green).?);
    const items = window.frame.scene.items();
    try expect_equal(.rectangle, items[0].kind);
    try expect_equal(.named_glyph, items[1].kind);
    marks.selection.?.start = 4;
    try expect_equal(null, window.build(&.{field("abcdef", &marks)}));
    try expect_equal(null, box_of(&window, green));
}

test "texts: only the lines that are seen work out where what is selected goes" {
    const lines = 400;
    var room = limits;
    room.text_size = 3 * lines;
    room.glyphs = 16 * 3 * lines;
    var bytes: [3 * lines]u8 = undefined;
    for (0..lines) |line| bytes[3 * line ..][0..3].* = "ab\n".*;
    const all: Text.Selection = .{ .start = 1, .end = bytes.len - 2, .color = green };
    // One as many times as there are lines, and one with all of them.
    for ([_]u32{ 8, bytes.len + 1 }) |section_size| for ([_]f32{ 0, -1_000, -3_950 }) |top| {
        var window: Window = .{};
        try window.init_with(100, room);
        defer window.deinit();
        const texts = &window.frame.tree.texts;
        texts.section_size_min = section_size;
        const marks: Text.Marks = .{ .selection = all, .underline = all };
        var element = written(&bytes);
        element.text.?.marks = &marks;
        element.style.shrink = 0;
        element.style.margin.top = top;
        try expect_equal(null, window.build(&.{element}));
        // Ten are seen, and some more because letters may leave their line. Each one twice.
        try expect(texts.rows_measured_count <= 2 * 14);
        // The sections above are passed over without looking at their lines.
        if (section_size == 8) try expect(texts.rows_searched_count <= 2 * 20);
        // Of the boxes of all of it, every one that is in the window is painted.
        const nodes = window.frame.tree.nodes;
        const node = nodes.items(.first_child)[window.frame.tree.views[0].root];
        const slot = nodes.items(.text)[node];
        var pieces = texts.pieces_in(slot, window.frame.text_box_of(node, slot), all);
        const items = window.frame.scene.items();
        var seen: u32 = 0;
        while (pieces.next()) |piece| {
            if (piece.y + piece.height <= 0 or piece.y >= 100) continue;
            while (!std.meta.eql(items[seen].bounds[0..2].*, [2]f32{ piece.x, piece.y })) seen += 1;
            try expect_equal(.rectangle, items[seen].kind);
            try expect_equal(piece.width, items[seen].bounds[2]);
        }
        try expect(seen > 0);
    };
}

test "texts: a point gives the closest place between two letters" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    const texts = &window.frame.tree.texts;
    try expect_equal(null, window.build(&.{written("ab\ncd")}));
    const slot = window.frame.tree.nodes.items(.text)[
        window.frame.tree.nodes.items(.first_child)[window.frame.tree.views[0].root]
    ];
    const box: scene.Rect = .{ .x = 0, .y = 0, .width = 100, .height = 20 };
    const cases = [_]struct { x: f32, y: f32, offset: u32 }{
        .{ .x = -9, .y = -9, .offset = 0 },
        .{ .x = 2, .y = 5, .offset = 0 },
        .{ .x = 3, .y = 5, .offset = 1 },
        // At the end of the first line, and not at the start of the next one.
        .{ .x = 90, .y = 5, .offset = 2 },
        .{ .x = 0, .y = 15, .offset = 3 },
        .{ .x = 90, .y = 99, .offset = 5 },
    };
    for (cases) |case| {
        try expect_equal(case.offset, texts.offset_at(slot, box, case.x, case.y));
    }
}

test "texts: the mouse finds a letter under what has scrolled and after the padding" {
    var window: Window = .{ .outer = .{ .key = 2, .scroll = &.{} } };
    try window.init(100);
    defer window.deinit();
    var lines = written("0\n1\n2\n3\n4\n5\n6\n7\n8\n9\na\nb\nc\nd");
    lines.key = 1;
    lines.style.padding = .{ .left = 10, .top = 20 };
    lines.keys = &.{ .on_point = .{ .function = @fromBackingInt(1), .entity = Window.view } };
    try expect_equal(null, window.build(&.{lines}));
    const id: ElementId = .{ .view = Window.view, .key = 1 };
    // Each line is 10 tall, and takes a letter and its end.
    try expect_equal(0, window.frame.point(id, 11, 5, .caret).?.offset);
    try expect_equal(4, window.frame.point(id, 11, 45, .caret).?.offset);
    try expect_equal(5, window.frame.point(id, 14, 45, .caret).?.offset);
    window.frame.scroll(50, 50, .{ .y = 30 });
    try expect_equal(null, window.build(&.{lines}));
    try expect_equal(2, window.frame.point(id, 11, 5, .caret).?.offset);
    try expect_equal(10, window.frame.point(id, 11, 45, .caret).?.offset);
}

test "texts: what an input method composes ends where the text does, whatever the app says" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    const id: ElementId = .{ .view = Window.view, .key = 1 };
    const cases = [_][4]u32{ .{ 1, 3, 1, 3 }, .{ 1, 9, 1, 4 }, .{ 6, 9, 4, 4 }, .{ 3, 2, 2, 2 } };
    for (cases) |case| {
        var element = written("abcd");
        element.key = 1;
        element.keys = &.{ .takes_focus = true };
        const composed: Text.Selection = .{ .start = case[0], .end = case[1], .color = red };
        element.text.?.marks = &.{ .underline = composed };
        try expect_equal(null, window.build(&.{element}));
        const laid = window.frame.laid_text(id).?;
        try expect_equal([3]u32{ 4, case[2], case[3] }, .{ laid.size, laid.start, laid.end });
    }
}

/// Where `move_rows` sends the caret, for a text with it at `offset`.
fn moved(window: *Window, base: Element, offset: u32, rows: i32) !u32 {
    var element = base;
    const marks: Text.Marks = .{ .caret = .{ .offset = offset, .color = red } };
    element.text.?.marks = &marks;
    try expect_equal(null, window.build(&.{element}));
    return moved_from(window, element.text.?.bytes, offset, rows);
}

/// From a caret that the frame may not have.
fn moved_from(window: *Window, bytes: []const u8, offset: u32, rows: i32) !u32 {
    const handler = try window.frame.move_rows(.{
        .id = .{ .view = Window.view, .key = 1 },
        .rows = rows,
        .extends = rows > 5,
        .from = offset,
        .text_hash = Fingerprint.hash_of(bytes),
        .text_size = @intCast(bytes.len),
    }) orelse return error.NotMoved;
    const pointed: Pointed = @bitCast(handler.argument);
    try expect_equal(.press, pointed.what);
    try expect_equal(rows > 5, pointed.extends);
    return pointed.offset;
}

test "texts: up and down keep the column of the caret, past a short line" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    var lines = written("abcd\nab\nabcdef");
    lines.key = 1;
    lines.keys = &.{ .on_point = .{ .function = @fromBackingInt(1), .entity = Window.view } };
    // After `c`, 15 from the left. The short line has nothing there, so its end.
    try expect_equal(7, try moved(&window, lines, 3, 1));
    // From there the column is still the one of `c`.
    try expect_equal(11, try moved(&window, lines, 7, 1));
    try expect_equal(7, try moved(&window, lines, 11, -1));
    try expect_equal(3, try moved(&window, lines, 7, -1));
    // Above the first line is its start, and below the last one is the end of all.
    try expect_equal(0, try moved(&window, lines, 3, -1));
    try expect_equal(14, try moved(&window, lines, 0, 9));
    // A caret that moved by other means starts its own column.
    try expect_equal(9, try moved(&window, lines, 6, 1));
    // Moves before a frame shows the caret go from where the app has it.
    try expect_equal(7, try moved(&window, lines, 3, 1));
    try expect_equal(11, try moved_from(&window, lines.text.?.bytes, 7, 1));
    try expect_equal(3, try moved_from(&window, lines.text.?.bytes, 0, 9) - 11);
    // For a text that was not laid out, nobody knows where its rows are.
    const other = moved_from(&window, "abcd\nab", 3, 1);
    try std.testing.expectError(error.NotLaidOut, other);
}

test "texts: up and down go by the rows that are seen, also inside a line that wraps" {
    var window: Window = .{};
    try window.init(20);
    defer window.deinit();
    var words = written("ab cd ef");
    words.key = 1;
    words.keys = &.{ .on_point = .{ .function = @fromBackingInt(1), .entity = Window.view } };
    try expect_equal(4, try moved(&window, words, 1, 1));
    try expect_equal(7, try moved(&window, words, 4, 1));
    try expect_equal(1, try moved(&window, words, 7, -2));
    // Where a row wraps, its last place is before the space: after it is the next row.
    const id: ElementId = .{ .view = Window.view, .key = 1 };
    try expect_equal(2, window.frame.point(id, 19, 5, .caret).?.offset);
    try expect_equal(5, window.frame.point(id, 19, 15, .caret).?.offset);
    try expect_equal(8, window.frame.point(id, 19, 25, .caret).?.offset);
}

test "texts: the end of a row is where the caret is still in it" {
    // Rows of four letters: "ab ", "cd ", a word that goes out, an empty one, one with a break and
    // what is after it.
    const bytes = "ab cd efghi\n\n01\n";
    const Step = struct { from: u32, start: u32, end: u32 };
    // Which side a row is read from does not change which bytes are in it.
    for ([_]bool{ false, true }) |is_back| {
        var window: Window = .{ .plain = .{ .is_right_to_left = is_back } };
        try window.init(20);
        defer window.deinit();
        var words = written(bytes);
        words.key = 1;
        words.keys = &.{ .on_point = .{ .function = @fromBackingInt(1), .entity = Window.view } };
        try expect_equal(null, window.build(&.{words}));
        for ([_]Step{
            .{ .from = 0, .start = 0, .end = 2 },
            .{ .from = 2, .start = 0, .end = 2 },
            // After the space the caret is at the start of the next row.
            .{ .from = 3, .start = 3, .end = 5 },
            .{ .from = 7, .start = 6, .end = 11 },
            .{ .from = 11, .start = 6, .end = 11 },
            .{ .from = 12, .start = 12, .end = 12 },
            .{ .from = 13, .start = 13, .end = 15 },
            .{ .from = 16, .start = 16, .end = 16 },
        }) |step| for ([_]RowTarget{ .start, .end }, [_]u32{ step.start, step.end }) |to, at| {
            errdefer std.debug.print("{t} from {d}\n", .{ to, step.from });
            const handler = try window.frame.move_rows(.{
                .id = .{ .view = Window.view, .key = 1 },
                .to = to,
                .extends = true,
                .from = step.from,
                .text_hash = Fingerprint.hash_of(bytes),
                .text_size = bytes.len,
            }) orelse return error.NotMoved;
            const pointed: Pointed = @bitCast(handler.argument);
            try expect_equal(.press, pointed.what);
            try expect_equal(true, pointed.extends);
            try expect_equal(at, pointed.offset);
        };
    }
}

test "texts: below a line break at the end is the end, where a new line starts" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    var lines = written("ab\n");
    lines.key = 1;
    lines.keys = &.{ .on_point = .{ .function = @fromBackingInt(1), .entity = Window.view } };
    try expect_equal(null, window.build(&.{lines}));
    const id: ElementId = .{ .view = Window.view, .key = 1 };
    try expect_equal(2, window.frame.point(id, 90, 5, .caret).?.offset);
    try expect_equal(3, window.frame.point(id, 0, 15, .caret).?.offset);
    try expect_equal(3, window.frame.point(id, 90, 95, .caret).?.offset);
    try expect_equal(0, try moved(&window, lines, 3, -1));
    try expect_equal(3, try moved(&window, lines, 2, 1));
}

test "texts: what scrolls around the focus shows its caret when it moves, and only then" {
    var window: Window = .{ .outer = .{ .key = 2, .scroll = &.{} } };
    try window.init(100);
    defer window.deinit();
    var lines = written("0\n1\n2\n3\n4\n5\n6\n7\n8\n9\na\nb\nc\nd");
    lines.key = 1;
    lines.keys = &.{ .takes_focus = true };
    var marks: Text.Marks = .{ .caret = .{ .offset = 27, .color = red } };
    lines.text.?.marks = &marks;
    try expect_equal(null, window.build(&.{lines}));
    const id: ElementId = .{ .view = Window.view, .key = 1 };
    window.frame.ask_focus(id);
    try expect_equal(null, window.build(&.{lines}));
    const list = window.frame.tree.scrolls.find(.{ .view = Window.view, .key = 2 }).?;
    // Fourteen lines of 10 in 100: the last one is seen.
    try expect_equal(40, list.down.offset);
    // Scrolled away by the mouse, it stays there while the caret stays.
    window.frame.scroll(50, 50, .{ .y = -30 });
    try expect_equal(null, window.build(&.{lines}));
    try expect_equal(10, list.down.offset);
    // Unless somebody asks for the focus again. It is taller than what is seen, and what matters of
    // it is the caret and not the start.
    window.frame.ask_focus(id);
    for (0..2) |_| try expect_equal(null, window.build(&.{lines}));
    try expect_equal(40, list.down.offset);
    window.frame.ask_focus(id);
    for (0..2) |_| try expect_equal(null, window.build(&.{lines}));
    try expect_equal(40, list.down.offset);
    marks.caret.?.offset = 1;
    try expect_equal(null, window.build(&.{lines}));
    try expect_equal(0, list.down.offset);
}

test "texts: what clips also cuts its own text, and not its box" {
    var window: Window = .{};
    try window.init(100);
    defer window.deinit();
    var narrow = written("abcdefgh");
    narrow.text.?.style.wraps = false;
    narrow.style.width = .{ .points = 20 };
    narrow.fill = red;
    try expect_equal(null, window.build(&.{narrow}));
    // Its box and eight letters, five wide each: those past 20 stick out.
    try expect_equal(9, window.frame.scene.items().len);
    narrow.clips = true;
    try expect_equal(null, window.build(&.{narrow}));
    const seen = window.frame.scene.items();
    try expect_equal(true, seen.len < 9);
    try expect_equal([4]f32{ 0, 0, 20, 10 }, seen[0].bounds);
    for (seen[1..]) |letter| try expect_equal(20, letter.clip.right);
}

test "texts: letters and icons take the color of what the mouse is over" {
    const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
    var window: Window = .{ .outer = .{ .paint = &.{ .hovered_color = blue } } };
    try window.init(100);
    defer window.deinit();
    var parts = written("abc");
    // The second letter has a color of its own.
    parts.text.?.parts = &.{.{ .start = 1, .end = 2, .color = green }};
    const size: layout.Style = .{ .width = .{ .points = 10 }, .height = .{ .points = 10 } };
    const icon: Element = .{ .image = @fromBackingInt(1), .tint = red, .style = size };
    const photo: Element = .{ .image = @fromBackingInt(2), .style = size };
    var own = photo;
    own.paint = &.{ .hovered_color = green };
    const elements = [_]Element{ parts, icon, photo, own };
    const usual = [_]scene.Color{ red, green, red, red, white, white };
    try expect_equal(null, window.build(&elements));
    try window.expect_colors(&usual);
    // Over the letters: everything in the box takes its color, except what has its own.
    window.frame.hover(.{ .x = 5, .y = 5 });
    try expect_equal(null, window.build(&elements));
    // The last one says a color, so it is an icon and not a photo.
    try window.expect_colors(&.{ blue, green, blue, blue, white, blue });
    // Over that one, its own color is closer.
    window.frame.hover(.{ .x = 5, .y = 35 });
    try expect_equal(null, window.build(&elements));
    try window.expect_colors(&.{ blue, green, blue, blue, white, green });
    window.frame.hover(null);
    try expect_equal(null, window.build(&elements));
    try window.expect_colors(&usual);
}

test "texts: a point is looked for only in the line where it is" {
    var window: Window = .{};
    var room = limits;
    room.text_size = 4_096;
    room.glyphs = 4_096;
    room.primitives = 1_024;
    try window.init_with(100, room);
    defer window.deinit();
    const bytes: [4_096]u8 = @splat('a');
    var element = written(&bytes);
    element.text.?.marks = &.{ .breaks_words = true };
    try expect_equal(null, window.build(&.{element}));
    const texts = &window.frame.tree.texts;
    const box: scene.Rect = .{ .x = 0, .y = 0, .width = 100, .height = 10_000 };
    var before: u32 = 0;
    // Above all of them, in the first one, further down, and below them all.
    for ([_]f32{ -50, 5, 300, 9_000 }) |y| {
        texts.rows_measured_count = 0;
        const found = texts.offset_at(0, box, 1, y);
        try expect_equal(1, texts.rows_measured_count);
        try expect(found >= before);
        before = found;
    }
    try expect(before > 4_000);
}

test "texts: a field that is new starts where its text does, whatever was there before" {
    var window: Window = .{};
    try window.init(40);
    defer window.deinit();
    const long = "0123456789abcdef";
    try expect_equal(null, window.build(&.{field(long, &caret_at(16))}));
    try expect_equal(38, box_of(&window, blue).?[0]);
    var other = field(long, &caret_at(5));
    other.key = 2;
    try expect_equal(null, window.build(&.{other}));
    try expect_equal(25, box_of(&window, blue).?[0]);
}
