//! An app that is painted into an image, by who only has the interface of an app (ADR 0112).

const std = @import("std");
const core = @import("core");
const elements = @import("elements");
const gpu = @import("gpu");
const runtime = @import("runtime");
const stdx = @import("stdx");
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

/// A box that grows over all of the image, and has another color after a while.
const Late = struct {
    const Context = core.Context(Late);
    const side = 8;

    state: struct {
        width: core.Transition(f32) = .at_rest(1),
        is_red: bool = false,
    } = .{},

    pub fn go(late: *Late, context: *Context) void {
        const ms = std.time.ns_per_ms;
        late.state.width.go(side, context.now_ns(), 200 * ms);
        _ = context.timers().after(context.on(.redden), 100 * ms) catch unreachable;
        context.notify();
    }

    pub fn redden(late: *Late, context: *Context) void {
        late.state.is_red = true;
        context.notify();
    }

    pub fn describe(late: *const Late, context: *const Context, builder: *core.Builder) !void {
        const now = context.now_ns();
        if (late.state.width.is_moving(now)) context.next_frame();
        // The root always has the size of the window, so what grows is in it.
        try builder.open(.{ .style = .{ .direction = .row } });
        defer builder.close();
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = late.state.width.value(now) },
                .height = .{ .points = side },
            },
            .fill = if (late.state.is_red)
                .{ .red = 255, .green = 0, .blue = 0 }
            else
                .{ .red = 0, .green = 0, .blue = 255 },
        });
    }
};

/// What moves is at its end in the image, a timer that comes meanwhile was heard, and the file says
/// what its colors are.
fn check_time_and_colors(
    arena: std.mem.Allocator,
    loader: gpu.Loader,
    in_software: bool,
    colors: stdx.Colors,
) !void {
    var ui: runtime.Ui = try .init(arena, .{
        .entities = &.{.of(Late, 1)},
        .fonts = null,
        .colors = colors,
    });
    defer ui.deinit(arena);
    const late = try ui.create(Late, .{});
    ui.show(late);
    var app: runtime.ImageApp = undefined;
    try app.init(arena, .{
        .size = .{ .width = Late.side, .height = Late.side },
        .loader = loader,
        .in_software = in_software,
    }, ui.view());
    defer app.deinit(arena);
    _ = try app.draw(ui.view());
    if (ui.inner.store.dispatch(late.on(.go)) != .ran) return error.NotStarted;
    const image = try app.draw(ui.view());
    const last = image.pixels[image.pixels.len - 4 ..][0..4];
    if (last[3] != 255) return error.MovementNotFinished;
    if (last[2] != 0) return error.TimerNotHeard;
    if (image.colors != colors) return error.WrongColors;
    const file = try image.to_png(arena);
    // The piece of the file that says it, which is only there for the wide ones.
    const says_so = std.mem.find(u8, file, "cICP") != null;
    if (says_so != (colors == .display_p3)) return error.WrongColorsInFile;
}

/// As the `paint` of the guide, which makes one for each image.
fn check_many_images(arena: std.mem.Allocator, loader: gpu.Loader, in_software: bool) !void {
    var ui: runtime.Ui = try .init(arena, .{ .entities = &.{.of(Late, 1)}, .fonts = null });
    defer ui.deinit(arena);
    const late = try ui.create(Late, .{});
    ui.show(late);
    for (0..12) |index| {
        var lease = ui.lease(late).?;
        lease.value.state.width = .at_rest(1);
        lease.release();
        if (ui.inner.store.dispatch(late.on(.go)) != .ran) return error.NotStarted;
        var app: runtime.ImageApp = undefined;
        try app.init(arena, .{
            .size = .{ .width = Late.side, .height = Late.side },
            .loader = loader,
            .in_software = in_software,
        }, ui.view());
        defer app.deinit(arena);
        const image = try app.draw(ui.view());
        const last = image.pixels[image.pixels.len - 4 ..][0..4];
        if (last[3] != 255) {
            std.log.err("image {d} is not finished", .{index + 1});
            return error.MovementNotFinished;
        }
    }
}

/// A button at twice its size. Its letters arrive after the first frame.
pub fn build(arena: std.mem.Allocator, loader: gpu.Loader, in_software: bool) !Painted {
    try check_photos(arena, loader, in_software);
    for ([_]stdx.Colors{ .srgb, .display_p3 }) |colors| {
        try check_time_and_colors(arena, loader, in_software, colors);
    }
    try check_many_images(arena, loader, in_software);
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
