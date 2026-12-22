//! The inspector (X1) over a small view: a box with a margin and a padding is chosen, and the panel
//! says the line of this file that made it. So the picture changes when that line moves.

const std = @import("std");
const gpu = @import("gpu");
const gpuzi = @import("gpuzi");
const scene = @import("scene");
const files = @import("test_fonts");

pub const name = "inspector";
pub const width: u32 = 560;
pub const height: u32 = 420;
pub const background: gpuzi.Color = .{ .red = 30, .green = 30, .blue = 46 };

const Card = struct {
    pub const Context = gpuzi.Context(Card);

    state: struct {} = .{},

    pub fn describe(_: *const Card, _: *const Context, builder: *gpuzi.Builder) !void {
        try builder.open(.{ .style = .{ .padding = .all(20), .align_items = .start } });
        try builder.open(.{
            .key = 7,
            .style = .{
                .width = .{ .points = 170 },
                .margin = .{ .left = 10, .top = 14 },
                .padding = .{ .left = 16, .top = 12, .right = 16, .bottom = 12 },
                .gap = 8,
            },
            .fill = .{ .red = 52, .green = 66, .blue = 104 },
            .radius = 8,
        });
        for ([_][]const u8{ "Bread", "Coffee", "Milk" }) |word| try builder.leaf(.{
            .text = .{ .bytes = word, .style = .{ .color = .{
                .red = 205,
                .green = 214,
                .blue = 244,
            } } },
        });
        builder.close();
        builder.close();
    }
};

pub fn build(target: *scene.Scene, glyphs: *gpu.Glyphs) !void {
    const gpa = std.heap.page_allocator;
    var ui: gpuzi.Ui = try .init(gpa, .{
        .entities = &.{.of(Card, 1)},
        .fonts = .{ .families = &.{.{ .name = "sans", .bytes = files.latin }} },
        .inspector = .{},
    });
    defer ui.deinit(gpa);
    ui.show(try ui.create(Card, .{}));
    var app: gpuzi.testing.HeadlessApp = try .init(gpa, .{
        .size = .{ .width = width, .height = height },
    });
    defer app.deinit(gpa);
    // Over the space between two words, which only the box has.
    const at: gpuzi.testing.Point = .{ .x = 150, .y = 72 };
    try app.run(ui.view(), &.{
        .{ .time_ns = 1, .event = .{ .input = .focus_gained } },
        .{ .time_ns = 2, .event = .{ .input = .{ .pointer_entered = at } } },
        .{ .time_ns = 3, .event = .{ .input = .{ .key_pressed = .{
            .key = @fromBackingInt(31),
            .stroke = gpuzi.testing.stroke("ctrl+shift+i"),
        } } } },
        .{ .time_ns = 4, .event = .{ .input = .{ .pointer_moved = at } } },
        .{ .time_ns = 5 },
    });
    const drawn = ui.view();
    const wish = try drawn.draw(drawn.context, .{
        .time_ns = 0,
        .geometry = .{ .size = .{ .width = width, .height = height }, .scale_120 = 120 },
        .glyphs = glyphs,
    }, target);
    if (wish != .rest) return error.LettersMissing;
}
