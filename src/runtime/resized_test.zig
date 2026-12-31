//! Photos whose size on the screen changes: what was whole covers its box until the pieces of the
//! new size are there.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const scene = @import("scene");
const HeadlessApp = @import("headless_app.zig").HeadlessApp;
const Images = @import("images.zig").Images;
const KeptInk = @import("kept_ink.zig").KeptInk;
const Ui = @import("ui.zig").Ui;
const ink = @import("ink.zig");
const expect_equal = std.testing.expectEqual;

/// As wide as its window, and 360 units tall.
const Page = struct {
    state: struct { image: core.Image },

    pub fn describe(page: *const Page, _: *const core.Context(Page), builder: *core.Builder) !void {
        try builder.open(.{});
        try builder.leaf(.{
            .style = .{ .width = .{ .percent = 100 }, .height = .{ .points = 360 }, .shrink = 0 },
            .image = page.state.image,
        });
        builder.close();
    }
};

/// How many pixels of a box, from the corner of the window, the pictures paint. An error when one
/// is painted twice, which shows in a clear photo.
fn covered(shown: []const scene.Primitive, width: u32, height: u32) !u32 {
    const gpa = std.testing.allocator;
    const seen = try gpa.alloc(bool, width * height);
    defer gpa.free(seen);
    @memset(seen, false);
    var count: u32 = 0;
    for (shown) |item| {
        if (item.kind != .picture) continue;
        const box: scene.Clip = .from(.{
            .x = item.bounds[0],
            .y = item.bounds[1],
            .width = item.bounds[2],
            .height = item.bounds[3],
        });
        const part = box.intersect(item.clip).intersect(.{
            .left = 0,
            .top = 0,
            .right = @floatFromInt(width),
            .bottom = @floatFromInt(height),
        });
        if (part.is_empty()) continue;
        const left: u32 = @intFromFloat(part.left);
        const right: u32 = @intFromFloat(part.right);
        for (@intFromFloat(part.top)..@intFromFloat(part.bottom)) |y| {
            for (seen[y * width ..][left..right]) |*pixel| {
                if (pixel.*) return error.PaintedTwice;
                pixel.* = true;
                count += 1;
            }
        }
    }
    return count;
}

/// Whether every texel is a pixel.
fn is_sharp(shown: []const scene.Primitive) bool {
    for (shown) |item| {
        if (item.kind == .picture and item.name != 0) return false;
    }
    return true;
}

test "resized: a photo that was whole covers its box while the window changes size" {
    const gpa = std.testing.allocator;
    for ([_]u32{ 1, 2 }) |scale| for ([_]i32{ 4, -4 }) |step| {
        var ui: Ui = try .init(gpa, .{
            .entities = &.{.of(Page, 1)},
            .fonts = null,
            .images = .{ .count_max = 1, .pixels_bytes_max = 64 },
        });
        defer ui.deinit(gpa);
        const image = try ui.images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
        ui.show(try ui.store.create(Page, .{ .state = .{ .image = image } }));
        var app: HeadlessApp = try .init(gpa, .{
            .size = .{ .width = 480 * scale, .height = 360 * scale },
            .scale_120 = scale * 120,
            .primitives_max = 512,
        });
        defer app.deinit(gpa);
        var time_ns: u64 = 0;
        for (0..30) |_| {
            time_ns += 1;
            try app.run(ui.view(), &.{.{ .time_ns = time_ns }});
        }
        const height = 360 * scale;
        try expect_equal(480 * scale * height, try covered(app.shown(), 480 * scale, height));
        var width: u32 = 480;
        for (0..40) |turn| {
            if (turn < 12) {
                width = @intCast(@as(i32, @intCast(width)) + step);
                app.geometry.size.width = width * scale;
                app.target.resize(.{ .width = width * scale, .height = height });
            }
            time_ns += 1;
            try app.run(ui.view(), &.{.{ .time_ns = time_ns }});
            const whole = width * scale * height;
            try expect_equal(whole, try covered(app.shown(), width * scale, height));
        }
        try std.testing.expect(is_sharp(app.shown()));
        try std.testing.expect(!ui.windows[0].now.was_atlas_full);
    };
}

/// Paints named images with a graphics card that is one frame behind.
const Stage = struct {
    images: Images,
    glyphs: gpu.Glyphs,
    kept: KeptInk,
    staging: [gpu.frames_in_flight][]u8,
    source: scene.Scene,
    target: scene.Scene,
    turn: u32 = 0,
    image: core.Image,
    /// Pixels of the screen for each unit.
    scale: f32 = 1,
    /// What the window would warn about, in the last frame.
    has_too_many: bool = false,

    fn init(arena: std.mem.Allocator, primitives_max: u32) !Stage {
        var images: Images = try .init(arena, .{ .count_max = 1, .pixels_bytes_max = 64 });
        var staging: [gpu.frames_in_flight][]u8 = undefined;
        const limits: gpu.Glyphs.Limits = .{};
        for (&staging) |*bytes| bytes.* = try arena.alloc(u8, limits.upload_bytes);
        const image = try images.load_rgba(&@as([16]u8, @splat(255)), 2, 2);
        return .{
            .images = images,
            .glyphs = try .init(arena, limits),
            .kept = try .init(arena, 8),
            .staging = staging,
            .source = try .init(arena, 8),
            .target = try .init(arena, primitives_max),
            .image = image,
        };
    }

    fn add(stage: *Stage, x: f32, width: f32, height: f32, look: scene.NamedImage) !void {
        var named = look;
        named.name = @backingInt(stage.image);
        named.bounds = .{ .x = x, .y = 0, .width = width, .height = height };
        if (named.pose.turn != 0) return stage.source.add_named_image(named);
        // Only its box is seen of it.
        stage.source.push_clip(named.bounds);
        defer stage.source.pop_clip();
        try stage.source.add_named_image(named);
    }

    /// Whether it wants another frame.
    fn draw(stage: *Stage) !bool {
        const slot = stage.turn % gpu.frames_in_flight;
        stage.turn += 1;
        if (stage.glyphs.slots[slot] != null) stage.glyphs.rendered(slot);
        for (std.enums.values(gpu.GlyphKind)) |kind| {
            if (stage.glyphs.wanted_height(kind) != null) stage.glyphs.grown(kind);
        }
        stage.glyphs.start_frame(slot, stage.staging[slot]);
        stage.target.clear();
        const items = stage.source.items();
        stage.kept.start(&stage.glyphs, items, stage.scale);
        const wants = try ink.paint(
            .{ .images = &stage.images },
            &stage.glyphs,
            &stage.kept,
            items,
            0,
            &stage.target,
        );
        try stage.glyphs.check_drawn(stage.target.items());
        stage.has_too_many = stage.glyphs.has_too_many_pictures();
        stage.glyphs.submitted(slot);
        stage.source.clear();
        return wants;
    }

    /// The same again until it is enough.
    fn settle(stage: *Stage, width: f32, height: f32, look: scene.NamedImage) !void {
        for (0..200) |_| {
            try stage.add(0, width, height, look);
            if (!try stage.draw()) return;
        }
        return error.NeverRests;
    }
};

/// `Stage` says which image it is, and where.
const plain: scene.NamedImage = .{
    .bounds = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    .name = 0,
};

test "resized: it covers its box with a graphics card that is late, also one that is cut or round" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cut = plain;
    cut.fit = .cover;
    var round = cut;
    round.corners = .all(40);
    for ([_]scene.NamedImage{ plain, cut, round }) |look| for ([_]i32{ 9, -9 }) |step| {
        var stage: Stage = try .init(arena, 512);
        try stage.settle(900, 700, look);
        for (1..15) |turn| {
            const change = step * @as(i32, @intCast(turn));
            const width: u32 = @intCast(900 + change);
            const height: u32 = @intCast(700 - change);
            try stage.add(0, @floatFromInt(width), @floatFromInt(height), look);
            try std.testing.expect(try stage.draw());
            const count = try covered(stage.target.items(), width, height);
            try expect_equal(width * height, count);
            try std.testing.expect(!is_sharp(stage.target.items()));
        }
        // It ends well too.
        try stage.settle(800, 700, look);
        try expect_equal(800 * 700, try covered(stage.target.items(), 800, 700));
        try std.testing.expect(is_sharp(stage.target.items()));
    };
}

test "resized: one that takes all of the atlas is whole again, and one that is too large rests" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var stage: Stage = try .init(arena_state.allocator(), 1_024);
    // All 64 pieces, before and after.
    for ([_]f32{ 1_024, 1_000, 1_020 }) |side| {
        try stage.settle(side, side, plain);
        const pixels: u32 = @intFromFloat(side);
        try expect_equal(pixels * pixels, try covered(stage.target.items(), pixels, pixels));
        try std.testing.expect(is_sharp(stage.target.items()));
    }
    try stage.settle(1_400, 1_400, plain);
    try std.testing.expect(is_sharp(stage.target.items()));
    try expect_equal(64, stage.target.items().len);
}

test "resized: without room for the old pieces, the new ones are there as before" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    // Of 512 by 512, exactly as many as it takes.
    var stage: Stage = try .init(arena_state.allocator(), 16);
    try stage.settle(512, 512, plain);
    try expect_equal(16, stage.target.items().len);
    try stage.add(0, 510, 512, plain);
    try std.testing.expect(try stage.draw());
    try expect_equal(3, stage.target.items().len);
    try expect_equal(0, stage.kept.left_out_count);
    try stage.settle(510, 512, plain);
    try expect_equal(510 * 512, try covered(stage.target.items(), 510, 512));
}

test "resized: a small one beside it does not take the place of what the large one was" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var stage: Stage = try .init(arena_state.allocator(), 512);
    for (0..20) |_| {
        try stage.add(600, 60, 60, plain);
        try stage.add(0, 600, 500, plain);
        _ = try stage.draw();
    }
    for (0..5) |turn| {
        const width = 596 - 4 * @as(u32, @intCast(turn));
        try stage.add(600, 60, 60, plain);
        try stage.add(0, @floatFromInt(width), 500, plain);
        _ = try stage.draw();
        try expect_equal(width * 500, try covered(stage.target.items(), width, 500));
        for (stage.target.items()) |item| {
            // A piece of the small one would have less than this.
            if (item.name != 0) try std.testing.expect(item.parameters[3] > 60);
        }
    }
}

test "resized: a small one beside a large one that finds no room lets the window rest" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    for ([_]bool{ true, false }) |is_small_first| for ([_]f32{ 1_000, 1_400 }) |side| {
        var stage: Stage = try .init(arena_state.allocator(), 1_024);
        // The small ones are whole in each frame. Alone, the one of 1,000 would just fit.
        for (0..40) |turn| {
            if (is_small_first) try stage.add(side, 100, 100, plain);
            try stage.add(0, side, side, plain);
            try stage.add(side, 80, 80, plain);
            if (!is_small_first) try stage.add(side, 100, 100, plain);
            const wants = try stage.draw();
            if (turn < 30) continue;
            try std.testing.expect(!wants);
            try std.testing.expect(stage.has_too_many);
            // Nothing takes the place of what will not come.
            try std.testing.expect(is_sharp(stage.target.items()));
        }
        // Once the large one is gone, a new one that has room starts with the small one stretched.
        for (0..3) |_| {
            try stage.add(side, 100, 100, plain);
            _ = try stage.draw();
        }
        try stage.add(side, 100, 100, plain);
        try stage.add(0, 600, 600, plain);
        try std.testing.expect(try stage.draw());
        try expect_equal(600 * 600, try covered(stage.target.items(), 600, 600));
    };
}

/// That the pieces of a turned image are as large as all of it, and around its middle. They would
/// not be with a hole, or with one painted twice.
fn expect_whole(stage: *const Stage, width: f32, height: f32) !void {
    var area: f64 = 0;
    var middle: [2]f64 = .{ 0, 0 };
    for (stage.target.items()) |item| {
        const part = @as(f64, item.bounds[2]) * item.bounds[3];
        area += part;
        for (&middle, item.bounds[0..2], item.bounds[2..4]) |*sum, start, side| {
            sum.* += part * (start + @as(f64, side) / 2);
        }
    }
    const scale: f64 = stage.scale;
    const whole = @round(width * scale) * @round(height * scale);
    try std.testing.expectApproxEqAbs(1, area / whole, 0.000_1);
    try std.testing.expectApproxEqAbs(width * scale / 2, middle[0] / area, 0.02);
    try std.testing.expectApproxEqAbs(height * scale / 2, middle[1] / area, 0.02);
}

/// How many texels of the atlas it is painted with. It says whether it has its own size.
fn texels_of(shown: []const scene.Primitive) f32 {
    var count: f32 = 0;
    for (shown) |item| count += item.parameters[2] * item.parameters[3];
    return count;
}

test "resized: a photo that was whole is whole when it starts to turn, and when it stops" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var round = plain;
    round.fit = .cover;
    round.corners = .all(40);
    for ([_]scene.NamedImage{ plain, round }) |still| for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| {
        var stage: Stage = try .init(arena_state.allocator(), 512);
        stage.scale = scale;
        // With 1.5 it has 601 pixels from edge to edge, and 602 when they are not on whole ones.
        const at: scene.Rect = .{ .x = 1, .y = 0, .width = 401, .height = 301 };
        for (0..40) |_| {
            try stage.add(at.x, at.width, at.height, still);
            _ = try stage.draw();
        }
        var posed = still;
        for (1..30) |turn| {
            posed.pose = .{ .x = -1, .turn = @as(f32, @floatFromInt(turn)) / 20 };
            try stage.add(at.x, at.width, at.height, posed);
            const wants = try stage.draw();
            try expect_whole(&stage, at.width, at.height);
            const texels = @round(at.width * scale) * @round(at.height * scale);
            if (turn > 20) try std.testing.expect(!wants);
            if (turn > 20) try expect_equal(texels, texels_of(stage.target.items()));
        }
        for (0..20) |_| {
            try stage.add(at.x, at.width, at.height, still);
            _ = try stage.draw();
            const right: u32 = @intFromFloat(@round((at.x + at.width) * scale));
            const width = right - @as(u32, @intFromFloat(@round(at.x * scale)));
            const height: u32 = @intFromFloat(@round(at.height * scale));
            try expect_equal(width * height, try covered(stage.target.items(), right, height));
        }
    };
}

test "resized: a photo that was whole is whole while its box changes size and it is turned" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var turned = plain;
    turned.pose = .{ .turn = 0.3 };
    var cut = turned;
    cut.fit = .cover;
    const Growth = struct { width: u32, height: u32, frames: u32, scale: f32 };
    // Once, and in some frames in a row. There is room for what it was and what it will be.
    const growths = [_]Growth{
        .{ .width = 401, .height = 301, .frames = 1, .scale = 1 },
        .{ .width = 401, .height = 301, .frames = 1, .scale = 1.5 },
        .{ .width = 301, .height = 201, .frames = 8, .scale = 1 },
        .{ .width = 301, .height = 201, .frames = 8, .scale = 2 },
    };
    for ([_]scene.NamedImage{ turned, cut }) |look| {
        for (growths) |growth| {
            var stage: Stage = try .init(arena_state.allocator(), 512);
            stage.scale = growth.scale;
            const height: f32 = @floatFromInt(growth.height);
            try stage.settle(@floatFromInt(growth.width), height, look);
            for (1..40) |turn| {
                const steps: u32 = @intCast(@min(turn, growth.frames));
                const width: f32 = @floatFromInt(growth.width + 4 * steps);
                try stage.add(0, width, height, look);
                const wants = try stage.draw();
                try expect_whole(&stage, width, height);
                if (turn < 30) continue;
                try std.testing.expect(!wants);
                const texels = @round(width * growth.scale) * @round(height * growth.scale);
                try expect_equal(texels, texels_of(stage.target.items()));
            }
        }
    }
}

test "resized: without room for the old pieces of a turned one, the new ones are there" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var turned = plain;
    turned.pose = .{ .turn = 0.3 };
    // As many shapes as it takes, and then one less.
    var stage: Stage = try .init(arena_state.allocator(), 9);
    try stage.settle(300, 300, turned);
    try expect_equal(9, stage.target.items().len);
    try stage.add(0, 290, 300, turned);
    try std.testing.expect(try stage.draw());
    try expect_whole(&stage, 290, 300);
    stage.target.primitives = stage.target.primitives[0..8];
    try stage.add(0, 280, 300, turned);
    try std.testing.expect(try stage.draw());
    try expect_equal(3, stage.target.items().len);
    try expect_equal(0, stage.kept.left_out_count);
}
