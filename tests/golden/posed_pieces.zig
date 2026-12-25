//! Images in pieces, turned and scaled, in the places where the edge between two pieces goes just
//! through the middle of the pixels. All that is well inside of the image has one color, so there
//! is no reference: a pixel of no piece shows what is behind, and one of two pieces is less clear.

const std = @import("std");
const core = @import("core");
const gpu = @import("gpu");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");

/// Of the picture that is painted, in pixels.
const side = 1_000;
const behind: scene.Color = .{ .red = 0, .green = 200, .blue = 0 };
const frames_max = 60;
/// From the edge of the image, which is soft.
const margin = 2;

const Box = struct { width: f32, height: f32, radius: f32 = 0 };

const boxes = [_]Box{
    .{ .width = 300, .height = 200 },
    .{ .width = 301, .height = 200 },
    .{ .width = 48, .height = 48, .radius = 8 },
    .{ .width = 40, .height = 40, .radius = 8 },
};
const quarter = std.math.pi / 2.0;
const poses = [_]scene.Pose{
    .{ .turn = quarter },
    .{ .turn = 2 * quarter },
    .{ .scale = 0.5 },
    .{ .scale = 0.75 },
    .{ .scale = 1.1 },
    .{ .scale = 1.3 },
    .{ .scale = 0.5, .turn = quarter },
    .{ .scale = 1.1, .turn = 3 * quarter },
};
const scales_120 = [_]u32{ 120, 150, 180, 240 };
const random_count = 24;
/// Of one picture, in the poses above. Metal leaves none. The driver in software of Linux was seen
/// to leave a single one in one of many.
const stray_max = if (gpu.has_vulkan) 2 else 0;
/// At any other angle an edge comes as close to the middle of some pixel as the graphics card can
/// tell. A line would have many more.
const stray_turned_max = 8;

const Page = struct {
    const Context = core.Context(Page);

    state: struct { image: core.Image, box: Box, pose: scene.Pose },

    pub fn describe(page: *const Page, _: *const Context, builder: *core.Builder) !void {
        const box = page.state.box;
        try builder.open(.{ .style = .{ .padding = .{ .left = 100, .top = 150 } } });
        try builder.leaf(.{
            .style = .{
                .width = .{ .points = box.width },
                .height = .{ .points = box.height },
                .shrink = 0,
            },
            .image = page.state.image,
            .radius = box.radius,
            .paint = &.{ .pose = page.state.pose },
        });
        builder.close();
    }
};

const Studio = struct {
    offscreen: *gpu.Offscreen,
    content: *scene.Scene,
    has_line: bool = false,

    fn look(studio: *Studio, scale_120: u32, box: Box, pose: scene.Pose, most: u32) !void {
        // Red over green. A clear one shows also what is painted twice.
        const kinds = [_][4]u8{ .{ 255, 0, 0, 255 }, .{ 255, 0, 0, 128 } };
        for (kinds) |color| {
            const pixels = try studio.paint(scale_120, box, pose, color);
            const count = wrong_in(pixels, scale_120, box, pose);
            if (count <= most) continue;
            studio.has_line = true;
            std.debug.print(
                "{d} x {d} at {d} %, turned by {d} and {d} times as large, alpha {d}: {d} wrong\n",
                .{
                    box.width, box.height, scale_120 * 100 / 120, pose.turn, pose.scale, color[3],
                    count,
                },
            );
        }
    }

    fn paint(
        studio: *Studio,
        scale_120: u32,
        box: Box,
        pose: scene.Pose,
        color: [4]u8,
    ) ![]const u8 {
        const gpa = std.heap.page_allocator;
        var ui: runtime.Ui = try .init(gpa, .{
            .entities = &.{.of(Page, 1)},
            .fonts = null,
            .images = .{ .count_max = 1, .pixels_bytes_max = 64 },
        });
        defer ui.deinit(gpa);
        const texels: [4][4]u8 = @splat(color);
        const image = try ui.load_pixels(.{
            .rgba = std.mem.sliceAsBytes(&texels),
            .width = 2,
            .height = 2,
        });
        ui.show(try ui.create(Page, .{ .state = .{ .image = image, .box = box, .pose = pose } }));
        const view = ui.view();
        for (0..frames_max) |index| {
            const slot = studio.offscreen.start();
            // Each one uses the same keys for its own pieces.
            if (index == 0) studio.offscreen.glyphs.atlas_of(.picture).forget_all();
            studio.content.clear();
            const wish = try view.draw(view.context, .{
                .time_ns = index,
                .geometry = .{
                    .size = .{ .width = side, .height = side },
                    .scale_120 = scale_120,
                },
                .glyphs = &studio.offscreen.glyphs,
            }, studio.content);
            try studio.offscreen.submit(slot, behind, studio.content.items());
            const pixels = try studio.offscreen.wait(slot);
            if (wish == .rest) return pixels;
        }
        return error.NeverRests;
    }
};

/// How many pixels well inside of the image are not as the one in the middle of a piece.
fn wrong_in(pixels: []const u8, scale_120: u32, box: Box, pose: scene.Pose) u32 {
    const scale = @as(f32, @floatFromInt(scale_120)) / 120;
    const middle = [2]f32{ (100 + box.width / 2) * scale, (150 + box.height / 2) * scale };
    const larger = scale * pose.scale;
    const half = [2]f32{ box.width / 2 * larger - margin, box.height / 2 * larger - margin };
    const reach = @sqrt(half[0] * half[0] + half[1] * half[1]);
    // Away from the four corners and from every edge between two pieces of the same image.
    const expected = pixels[at_place(middle, .{ half[0] / 3, half[1] / 5 }, pose.turn)..][0..4];
    const cosine = @cos(pose.turn);
    const sine = @sin(pose.turn);
    const top: u32 = @intFromFloat(@max(0, middle[1] - reach));
    const bottom: u32 = @intFromFloat(@min(side, middle[1] + reach));
    const left: u32 = @intFromFloat(@max(0, middle[0] - reach));
    const right: u32 = @intFromFloat(@min(side, middle[0] + reach));
    var count: u32 = 0;
    for (top..bottom) |y| for (left..right) |x| {
        const across = @as(f32, @floatFromInt(x)) + 0.5 - middle[0];
        const down = @as(f32, @floatFromInt(y)) + 0.5 - middle[1];
        const place = [2]f32{
            @abs(cosine * across + sine * down),
            @abs(cosine * down - sine * across),
        };
        if (place[0] > half[0] or place[1] > half[1]) continue;
        const radius = box.radius * larger;
        if (place[0] > half[0] - radius and place[1] > half[1] - radius) continue;
        const pixel = pixels[(y * side + x) * 4 ..][0..4];
        // The colors between two texels are rounded.
        for (pixel, expected) |shown, wanted| if (@max(shown, wanted) - @min(shown, wanted) > 2) {
            count += 1;
            break;
        };
    };
    return count;
}

/// Where the pixel is that has a place of the image, from its middle.
fn at_place(middle: [2]f32, place: [2]f32, turn: f32) usize {
    const x: usize = @intFromFloat(middle[0] + @cos(turn) * place[0] - @sin(turn) * place[1]);
    const y: usize = @intFromFloat(middle[1] + @sin(turn) * place[0] + @cos(turn) * place[1]);
    return (y * side + x) * 4;
}

pub fn check(arena: std.mem.Allocator, device: *const gpu.Device) !void {
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = .{ .width = side, .height = side },
        .primitives_max = 512,
    });
    defer offscreen.deinit(arena);
    var content: scene.Scene = try .init(arena, 512);
    var studio: Studio = .{ .offscreen = &offscreen, .content = &content };
    for (scales_120) |scale_120| for (boxes) |box| for (poses) |pose| {
        try studio.look(scale_120, box, pose, stray_max);
    };
    var prng: stdx.Prng = .init(236);
    for (0..random_count) |_| {
        const turn = @as(f32, @floatFromInt(prng.below(6_283))) / 1_000;
        const pose: scene.Pose = .{
            .turn = turn,
            .scale = 0.5 + @as(f32, @floatFromInt(prng.below(100))) / 100,
        };
        const box = boxes[prng.below(boxes.len)];
        try studio.look(scales_120[prng.below(2)], box, pose, stray_turned_max);
    }
    if (studio.has_line) return error.PiecesDoNotMeet;
}
