//! What has an `aspect`, with a text, an image or a list inside (ADR 0151).

const std = @import("std");
const core = @import("core");
const layout = @import("layout");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Ui = @import("ui.zig").Ui;
const expect_equal = std.testing.expectEqual;

/// Squares of 40 units, one under the other.
const Squares = struct {
    const Context = core.Context(Squares);
    const Kind = enum { text, minimum, clipped, scrolled, image, box };

    state: struct { image: core.Image },

    pub fn describe(page: *const Squares, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .align_items = .start } });
        for (std.enums.values(Kind)) |kind| {
            const square: layout.Style = .{ .width = .{ .points = 40 }, .aspect = 1, .shrink = 0 };
            var element: core.Element = .{ .key = @backingInt(kind) + 1, .style = square };
            switch (kind) {
                .text => element.text = words,
                .minimum => {
                    element.text = words;
                    element.style.min_height = .{ .points = 0 };
                },
                .clipped => {
                    element.text = words;
                    element.clips = true;
                },
                .scrolled => element.scroll = &.{},
                .image => element.image = page.state.image,
                .box => {},
            }
            try builder.open(element);
            if (kind == .scrolled or kind == .box) {
                const tall: layout.Style = .{ .height = .{ .points = 90 }, .shrink = 0 };
                try builder.leaf(.{ .style = tall });
            }
            builder.close();
        }
        builder.close();
    }

    /// Two words fit in each line of 40 units, with letters of 5.
    const words: core.Text = .{
        .bytes = "one two six ten one two six ten one two six ten",
        .style = .{ .size = 10, .line_height = 1 },
    };
};

test "aspect: a text and what is in a box make it taller, and an image or a list do not" {
    const allocator = std.testing.allocator;
    var ui: Ui = try .init(allocator, .{
        .entities = &.{.of(Squares, 1)},
        .fonts = null,
        .images = .{ .count_max = 1, .pixels_bytes_max = 1024, .file_bytes_max = 1024 },
    });
    defer ui.deinit(allocator);
    var plain: core.PlainText = .{};
    ui.frame_of(.main).text_maker = plain.maker();
    const pixels: [2 * 9 * 4]u8 = @splat(255);
    const image = try ui.images.load_rgba(&pixels, 2, 9);
    const page = try ui.store.create(Squares, .{ .state = .{ .image = image } });
    ui.show(page);
    var app: HeadlessApp = try .init(allocator, .{ .size = .{ .width = 200, .height = 200 } });
    defer app.deinit(allocator);
    try app.run(ui.view(), &.{.{ .time_ns = 1 }});
    const frame = ui.frame_of(.main);
    for (std.enums.values(Squares.Kind)) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        const key = @backingInt(kind) + 1;
        const bounds = frame.bounds_of(frame.node_with_key(.{ .view = page.view(), .key = key }).?);
        try expect_equal(40, bounds.width);
        const height: f32 = switch (kind) {
            .text => 60,
            .box => 90,
            .minimum, .clipped, .scrolled, .image => 40,
        };
        try expect_equal(height, bounds.height);
    }
}
