//! A letter that is wider than the place where it is seen, as U+FDFD, with which many texts in
//! Arabic begin.

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const files = @import("test_fonts");
const text = @import("text");
const TextField = elements.TextField;
const Person = @import("person.zig").Person;
const Ui = @import("app_ui.zig").Ui;

/// Letters of half their size, and a `W` of 12 times it.
const Wide = struct {
    plain: core.PlainText = .{},

    fn maker(wide: *Wide) @TypeOf(wide.plain.maker()) {
        var made = wide.plain.maker();
        made.context = wide;
        made.compose = &compose;
        return made;
    }

    fn compose(
        context: *anyopaque,
        written: text.Written,
        storage: []text.Glyph,
    ) error{GlyphsFull}!u32 {
        const wide: *Wide = @ptrCast(@alignCast(context));
        const plain = wide.plain.maker();
        const count = try plain.compose(plain.context, written, storage);
        for (written.bytes, storage[0..count]) |byte, *glyph| {
            if (byte == 'W') glyph.advance = 12;
        }
        return count;
    }
};

test "field: a letter that is wider than the field is seen while the caret is after it" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(TextField, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
    });
    defer ui.deinit(allocator);
    var wide: Wide = .{};
    ui.inner.frame_of(.main).text_maker = wide.maker();
    ui.show(try ui.create(TextField, try .init(allocator, .{
        .bytes_max = 64,
        .text = .{ .size = 14, .line_height = 1.5 },
    })));
    var person: Person = try .init_with(allocator, &ui, .{
        .size = .{ .width = 140, .height = 40 },
    });
    defer person.deinit();
    try person.clicks_at(70, 10);
    // The second one takes the first one out of the field.
    for (0..2) |_| {
        try person.writes("W");
        // It goes from out at the left to the caret, at the right end.
        var count: u32 = 0;
        for (ui.inner.frame_of(.main).scene.items()) |primitive| {
            count += @intFromBool(primitive.kind == .named_glyph);
        }
        try std.testing.expectEqual(1, count);
    }
}
