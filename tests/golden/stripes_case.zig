//! Letters with a coverage for each stripe of a pixel, over a dark and a light ground (ADR 0115).

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const Painted = @import("image_app_case.zig").Painted;
const control_cases = @import("control_cases.zig");

pub const name = "striped_letters";

const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };

const Page = struct {
    state: struct {} = .{},

    pub fn describe(_: *const Page, _: *const core.Context(Page), builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .grow = 1 } });
        try half(builder, black, white);
        try half(builder, white, black);
        builder.close();
    }

    /// The last line can be seen through, so what is under it is mixed in too.
    fn half(builder: *core.Builder, ground: scene.Color, ink: scene.Color) !void {
        try builder.open(.{
            .style = .{ .grow = 1, .padding = .all(6), .gap = 2 },
            .fill = ground,
        });
        const red: scene.Color = .{ .red = 230, .green = 40, .blue = 60 };
        var faint = ink;
        faint.alpha = 110;
        for ([_]scene.Color{ ink, red, faint }) |color| try builder.leaf(.{ .text = .{
            .bytes = "Illuminated, William",
            .style = .{ .size = 13, .color = color },
        } });
        builder.close();
    }
};

pub fn build(arena: std.mem.Allocator, loader: gpu.Loader, in_software: bool) !Painted {
    var nothing: u8 = 0;
    var ui: runtime.Ui = try .init(arena, .{
        .entities = &.{.of(Page, 1)},
        .limits = .{ .nodes = 32, .glyphs = 256 },
        .fonts = .{ .source = .{
            .context = &nothing,
            .find = &control_cases.find,
            .load = &control_cases.load,
        } },
    });
    defer ui.deinit(arena);
    ui.show(try ui.create(Page, .{}));
    var app: runtime.ImageApp = undefined;
    try app.init(arena, .{
        .size = .{ .width = 160, .height = 140 },
        .loader = loader,
        .in_software = in_software,
        .smoothing = .stripes,
    }, ui.view());
    defer app.deinit(arena);
    const first = try app.draw(ui.view());
    const striped = try arena.dupe(u8, first.pixels);
    // Under it, the same on a device that cannot mix each color in its own way: grays.
    app.target.deinit(arena);
    app.device.mixes_each_color = false;
    app.target = try .init(arena, &app.device, .{
        .size = .{ .width = first.width, .height = first.height },
        .primitives_max = ui.view().primitives_max,
        .smoothing = .stripes,
    });
    const second = try app.draw(ui.view());
    const both = try std.mem.concat(arena, u8, &.{ striped, second.pixels });
    return .{ .width = first.width, .height = 2 * first.height, .pixels = both };
}
