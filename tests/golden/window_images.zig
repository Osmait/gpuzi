//! A window of a Mac that only paints what changed, in images that take turns (ADR 0149). What its
//! layer shows has to be the picture that is painted whole.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const stdx = @import("stdx");
const Changing = @import("repainted.zig").Changing;
const shapes_max = @import("repainted.zig").shapes_max;
const first_size = @import("repainted.zig").size;
const objc = stdx.objc;

const frames_count = 400;
/// What a shape painted over the same background may differ in, for what is rounded.
const difference_max = 1;

pub fn check(arena: std.mem.Allocator, device: *gpu.Device) !void {
    const layer = objc.new("CALayer");
    defer objc.release(layer);
    // Less room than there are glyphs, so their places have others all the time.
    const limits: gpu.Glyphs.Limits = .{
        .letters_side = 48,
        .letters_max = 34,
        .pictures_side = 48,
        .pictures_max = 34,
        .upload_bytes = 64 * 1_024,
        .uploads_max = 64,
    };
    var window: gpu.Window = try .init(arena, device, .{
        .surface = @ptrCast(layer.?),
        .size = first_size,
        .primitives_max = shapes_max,
        .glyphs = limits,
    });
    defer window.deinit(arena);
    var shown: gpu.ShownScene = try .init(arena, shapes_max);
    var changing: Changing = .{ .prng = .init(11), .keys_count = 60 };
    const random = changing.prng.random();
    var background: scene.Color = .{ .red = 30, .green = 40, .blue = 50 };
    var emptied_count: u32 = 0;
    const garbage = try arena.alloc(u8, first_size.width * first_size.height * 4);
    @memset(garbage, 171);
    for (0..frames_count) |turn| {
        changing.step();
        if (turn % 50 == 20) background.red +%= 90;
        // One that is seen through, for a while.
        background.alpha = if (turn % 100 > 80) 120 else 255;
        if (turn % 70 == 69) window.resize(.{
            .width = first_size.width - random.uintLessThan(u32, 40),
            .height = first_size.height - random.uintLessThan(u32, 40),
        });
        try finish_all(&window);
        const started = try window.start() orelse return error.NoImage;
        var shapes: [shapes_max]scene.Primitive = undefined;
        const count = try changing.build(&window.glyphs, &shapes);
        if (!try show(&window, &shown, started, background, shapes[0..count])) {
            return error.NotShown;
        }
        try compare(arena, &window, background, shapes[0..count]);
        if (random.uintLessThan(u32, 4) == 0) {
            window.images.rest();
            // As when another program needs the memory.
            const size = window.frame_size();
            const own = garbage[0 .. size.width * size.height * 4];
            if (random.boolean()) emptied_count += window.images.empty_resting(size, own);
        }
    }
    const evicted = window.glyphs.evicted_count();
    if (evicted < 20 or emptied_count < 20) return error.NothingLost;
    try check_same_place(arena, device, layer);
}

/// There is room for one letter, so each one takes the place of the last one. The shape that shows
/// it is the same, and what is seen is not.
fn check_same_place(arena: std.mem.Allocator, device: *gpu.Device, layer: objc.Id) !void {
    var second: gpu.Window = try .attach(device, .{
        .surface = @ptrCast(layer.?),
        .size = first_size,
        .primitives_max = shapes_max,
    }, try .init(arena, .{
        .letters_side = 8,
        .letters_max = 1,
        .pictures_side = 8,
        .pictures_max = 1,
        .upload_bytes = 1_024,
        .uploads_max = 2,
    }));
    defer second.deinit(arena);
    var shown: gpu.ShownScene = try .init(arena, shapes_max);
    var changing: Changing = .{ .prng = .init(3), .keys_count = 1 };
    while (changing.count == 0 or changing.shapes[0].primitive.kind != .letter) {
        changing.count = 0;
        changing.step();
    }
    changing.count = 1;
    changing.shapes[0].primitive.clip = .everywhere;
    changing.shapes[0].primitive.bounds = .{ 10, 10, 8, 8 };
    changing.shapes[0].primitive.color = .{ .red = 255, .green = 255, .blue = 255 };
    var before: scene.Primitive = undefined;
    for (0..8) |key| {
        changing.shapes[0].key = @intCast(key);
        try finish_all(&second);
        const started = try second.start() orelse return error.NoImage;
        var shapes: [1]scene.Primitive = undefined;
        _ = try changing.build(&second.glyphs, &shapes);
        if (key > 0 and !std.meta.eql(before, shapes[0])) return error.AnotherPlace;
        before = shapes[0];
        const background: scene.Color = .{ .red = 30, .green = 40, .blue = 50 };
        if (!try show(&second, &shown, started, background, &shapes)) return error.NotShown;
        try compare(arena, &second, background, &shapes);
    }
}

/// As the loop of an app does it.
fn show(
    window: *gpu.Window,
    shown: *gpu.ShownScene,
    started: gpu.Window.Started,
    background: scene.Color,
    shapes: []const scene.Primitive,
) !bool {
    shown.start();
    const count: u32 = @intCast(shapes.len);
    @memcpy(shown.now().primitives[0..count], shapes);
    shown.now().count = count;
    const change = shown.change(count, background, &window.glyphs);
    if (!try window.finish(started, background, shapes, change)) return false;
    shown.keep(count, background, &window.glyphs);
    window.taken();
    return true;
}

fn finish_all(window: *gpu.Window) !void {
    while (window.schedule.is_rendering()) _ = try window.check();
}

fn compare(
    arena: std.mem.Allocator,
    window: *gpu.Window,
    background: scene.Color,
    shapes: []const scene.Primitive,
) !void {
    try finish_all(window);
    const size = window.frame_size();
    const seen = try arena.alloc(u8, size.width * size.height * 4);
    defer arena.free(seen);
    window.images.read_shown(size, seen);
    var whole = try window.paint(background, shapes);
    defer whole.deinit();
    for (0..size.width * size.height) |index| {
        const one = seen[index * 4 ..][0..4];
        const other = whole.bytes()[index * 4 ..][0..4];
        // The picture has red first, and what is seen has blue first.
        for ([_]u8{ one[2], one[1], one[0], one[3] }, other) |a, b| {
            if (@max(a, b) - @min(a, b) > difference_max) return error.PaintedWrong;
        }
    }
}
