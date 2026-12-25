//! An app that is painted into an image, by who only has the interface of an app (ADR 0112).

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const gpu = @import("gpu");
const runtime = @import("runtime");
const samples = @import("photo_samples");
const control_cases = @import("control_cases.zig");

pub const name = "image_app";

pub const Painted = struct { width: u32, height: u32, pixels: []const u8 };

/// More photos than one frame gets ready, so an image that is taken too soon has holes.
const Wall = struct {
    const Context = core.Context(Wall);

    state: struct { photo: core.Image },

    pub fn describe(wall: *const Wall, _: *const Context, builder: *core.Builder) !void {
        try builder.open(.{ .style = .{ .direction = .row, .wrap = true, .gap = 2 } });
        for (0..side * side) |index| {
            const points: f32 = @floatFromInt(40 + index);
            try builder.leaf(.{
                .style = .{
                    .width = .{ .points = points },
                    .height = .{ .points = points },
                    .shrink = 0,
                },
                .image = wall.state.photo,
            });
        }
        builder.close();
    }

    const side = 6;
};

/// An image of an app has all of its photos, also the first time that it is painted.
fn check_photos(arena: std.mem.Allocator, loader: gpu.Loader, in_software: bool) !void {
    var ui: runtime.Ui = try .init(arena, .{
        .entities = &.{.of(Wall, 1)},
        .fonts = null,
        .images = .{
            .count_max = 1,
            .pixels_bytes_max = 64 << 10,
            .file_bytes_max = 16 << 10,
        },
    });
    defer ui.deinit(arena);
    const photo = try ui.load_image(samples.jpeg);
    ui.show(try ui.create(Wall, .{ .state = .{ .photo = photo.image } }));
    var app: runtime.ImageApp = undefined;
    try app.init(arena, .{
        .size = .{ .width = 400, .height = 400 },
        .loader = loader,
        .in_software = in_software,
    }, ui.view());
    defer app.deinit(arena);
    const first = try arena.dupe(u8, (try app.draw(ui.view())).pixels);
    const again = try app.draw(ui.view());
    if (!std.mem.eql(u8, first, again.pixels)) return error.FirstImageHasHoles;
}

/// A button at twice its size. Its letters arrive after the first frame.
pub fn build(arena: std.mem.Allocator, loader: gpu.Loader, in_software: bool) !Painted {
    try check_photos(arena, loader, in_software);
    var nothing: u8 = 0;
    var ui: runtime.Ui = try .init(arena, .{
        .entities = &.{.of(elements.Button, 1)},
        .limits = .{ .nodes = 32, .glyphs = 256 },
        .fonts = .{ .source = .{
            .context = &nothing,
            .find = &control_cases.find,
            .load = &control_cases.load,
        } },
    });
    defer ui.deinit(arena);
    ui.show(try ui.create(elements.Button, .{ .data = .{ .label = "Painted" } }));
    var app: runtime.ImageApp = undefined;
    try app.init(arena, .{
        .size = .{ .width = 90, .height = 30 },
        .scale_120 = 240,
        .loader = loader,
        .in_software = in_software,
    }, ui.view());
    defer app.deinit(arena);
    const image = try app.draw(ui.view());
    // Nothing changed, so it is the same again.
    const first = try arena.dupe(u8, image.pixels);
    const again = try app.draw(ui.view());
    if (!std.mem.eql(u8, first, again.pixels)) return error.SecondImageDiffers;
    return .{ .width = image.width, .height = image.height, .pixels = first };
}
