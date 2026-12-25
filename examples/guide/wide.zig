//! The purest colors of sRGB beside those of Display P3. On a screen that has them, the ones on
//! the right are stronger. On the others both look the same.

const std = @import("std");
const gpuzi = @import("gpuzi");

const theme: gpuzi.Theme = .{};
const pure = [_]gpuzi.Color{
    .{ .red = 255, .green = 0, .blue = 0 },
    .{ .red = 0, .green = 255, .blue = 0 },
    .{ .red = 255, .green = 128, .blue = 0 },
};

const Page = struct {
    const Context = gpuzi.Context(Page);

    state: struct {} = .{},

    pub fn describe(_: *const Page, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1, .padding = .all(32), .gap = 16 } });
        for (pure) |color| {
            try builder.open(.{ .style = .{ .grow = 1, .direction = .row } });
            // As sRGB has it, in the numbers of this app.
            try add_half(builder, color.from_srgb(options.colors), "sRGB");
            try add_half(builder, color, "P3");
            builder.close();
        }
        builder.close();
    }
};

fn add_half(builder: *gpuzi.Builder, color: gpuzi.Color, words: []const u8) !void {
    try builder.leaf(.{
        .style = .{ .grow = 1, .basis = .{ .points = 0 }, .padding = .all(12) },
        .fill = color,
        .text = .{ .bytes = words, .style = .{ .color = .{ .red = 0, .green = 0, .blue = 0 } } },
    });
}

const options: gpuzi.Ui.Options = .{ .entities = &.{.of(Page, 1)}, .colors = .display_p3 };

pub fn main(init: std.process.Init) !void {
    var ui: gpuzi.Ui = try .init(init.gpa, options);
    defer ui.deinit(init.gpa);
    ui.show(try ui.create(Page, .{}));

    var app: gpuzi.App = undefined;
    try app.init(init.gpa, .{ .title = "Colors", .app_id = "org.example.wide" }, ui.view());
    defer app.deinit();
    try app.run();
}

test "wide: what sRGB has is written with other numbers, and is not as pure" {
    const red = pure[0].from_srgb(options.colors);
    try std.testing.expectEqual(gpuzi.Color{ .red = 234, .green = 51, .blue = 35 }, red);
}
