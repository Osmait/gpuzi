//! An app that is painted into an image, by who only has the interface of an app (ADR 0112).

const std = @import("std");
const elements = @import("elements");
const gpu = @import("gpu");
const runtime = @import("runtime");
const control_cases = @import("control_cases.zig");

pub const name = "image_app";

pub const Painted = struct { width: u32, height: u32, pixels: []const u8 };

/// A button at twice its size. Its letters arrive after the first frame.
pub fn build(arena: std.mem.Allocator, loader: gpu.Loader, in_software: bool) !Painted {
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
