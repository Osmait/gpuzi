//! Lines whose pixels the graphics card makes (ADR 0161), next to the same ones worked out here.
//! What the card does is done by `scene.cuts.fill`, and both images have to look the same.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const Bench = @import("drawings_test.zig").Bench;
const Drawings = @import("drawings.zig").Drawings;
const draw_many = @import("drawings_test.zig").draw_many;
const expect_equal = std.testing.expectEqual;

const width = 640;
const height = 420;
const place: Drawings.Place = .{
    .corner = .{ 0, 0 },
    .width = width,
    .height = height,
    .clip = .everywhere,
    .opacity = 1,
    .before = .{},
    .scale = 1,
};

/// An atlas that has its pixels, and an image of one color for each window.
const Card = struct {
    atlas: []u8,
    side: u32,
    pixels: []u8,
    cuts_count: u32 = 0,

    fn init(side: u32) !Card {
        const allocator = std.testing.allocator;
        const atlas = try allocator.alloc(u8, side * side);
        errdefer allocator.free(atlas);
        return .{
            .atlas = atlas,
            .side = side,
            .pixels = try allocator.alloc(u8, width * height),
        };
    }

    fn deinit(card: *Card) void {
        std.testing.allocator.free(card.pixels);
        std.testing.allocator.free(card.atlas);
    }

    fn show(card: *Card, bench: *const Bench) !void {
        for (bench.glyphs.uploads()) |*upload| {
            const entry = upload.entry;
            var made: [scene.cuts.height_most * scene.strips.sheet_width]u8 = undefined;
            var from: []const u8 = bench.staging[upload.start..];
            var stride: u32 = entry.width;
            if (upload.cuts_count > 0) {
                const cuts: [*]const scene.cuts.Cut = @ptrCast(@alignCast(from.ptr));
                stride = scene.strips.sheet_width;
                scene.cuts.fill(cuts[0..upload.cuts_count], made[0 .. entry.height * stride]);
                from = &made;
                card.cuts_count += upload.cuts_count;
            }
            for (0..entry.height) |row| {
                const to = card.atlas[(entry.y + row) * card.side + entry.x ..];
                @memcpy(to[0..entry.width], from[row * stride ..][0..entry.width]);
            }
        }
        @memset(card.pixels, 0);
        for (bench.target.items()) |*strip| {
            try expect_equal(.strip, strip.kind);
            const x, const y = whole(i32, strip.bounds[0..2].*);
            const wide, const high = whole(u32, strip.bounds[2..4].*);
            const from_x, const from_y = whole(u32, strip.parameters[0..2].*);
            const is_even = strip.parameters[3] == 0;
            for (0..high) |row| for (0..wide) |column| {
                const from = (from_y + row) * card.side + from_x + if (is_even) 0 else column;
                const at = [2]i32{ x + @as(i32, @intCast(column)), y + @as(i32, @intCast(row)) };
                if (at[0] < 0 or at[1] < 0 or at[0] >= width or at[1] >= height) continue;
                const pixel = &card.pixels[@intCast(at[1] * width + at[0])];
                pixel.* += @intCast(@as(u32, 255 - pixel.*) * card.atlas[from] / 255);
            };
        }
    }

    fn whole(Int: type, values: [2]f32) [2]Int {
        var result: [2]Int = undefined;
        for (&result, values) |*one, value| one.* = @intFromFloat(value);
        return result;
    }
};

fn paint(bench: *Bench, shapes: scene.drawing.Shapes, by: enum { here, there }) !void {
    bench.drawings.start_image(1);
    bench.target.clear();
    bench.glyphs.start_frame(0, bench.staging[0..bench.glyphs.staging_wanted]);
    if (by == .there) {
        // A window that can takes them as soon as somebody wants to give some.
        bench.glyphs.takes_cuts = bench.glyphs.wants_cuts;
        try std.testing.expect(bench.drawings.look_ahead(shapes, place));
        bench.drawings.work_ahead(&bench.glyphs);
    }
    const painted = bench.drawings.paint(shapes, place, false, &bench.glyphs, &bench.target);
    bench.waits = if (painted) false else |failure| failure == error.UploadsFull;
}

test "cut lines: they look as the ones that are worked out here" {
    const allocator = std.testing.allocator;
    const words = try allocator.alloc(u32, 256 * 1_024);
    defer allocator.free(words);
    const plenty: gpu.Glyphs.Limits = .{ .letters_side = 2_048 };
    // Without room for many of them, some wait for another image and others are worked out here.
    const tight: gpu.Glyphs.Limits = .{
        .letters_side = 2_048,
        .upload_bytes = 64 * 1_024,
        .upload_bytes_max = 1_024 * 1_024,
    };
    for ([_]gpu.Glyphs.Limits{ plenty, tight }) |limits| {
        var here: Bench = try .init(.{ .letters_side = 2_048 }, .{ .helpers = 0 });
        defer here.deinit();
        var there: Bench = try .init(limits, .{ .helpers = 3 });
        defer there.deinit();
        var cards: [2]Card = undefined;
        cards[0] = try .init(limits.letters_side);
        defer cards[0].deinit();
        cards[1] = try .init(limits.letters_side);
        defer cards[1].deinit();
        var compared: u32 = 0;
        for (0..60) |image| {
            // Three times each: when nobody takes them yet, when they come, and when they stay.
            var writer: scene.drawing.Writer = .{ .words = words };
            try draw_many(&writer, image / 3);
            const shapes: scene.drawing.Shapes = .{ .words = words[0..writer.count] };
            for ([_]*Bench{ &here, &there }, &cards) |bench, *card| {
                try paint(bench, shapes, if (bench == &here) .here else .there);
                try card.show(bench);
                bench.glyphs.submitted(0);
                bench.glyphs.rendered(0);
            }
            if (here.waits or there.waits) continue;
            compared += 1;
            for (cards[0].pixels, cards[1].pixels) |one, other| {
                try std.testing.expect(@max(one, other) - @min(one, other) <= 48);
            }
        }
        try std.testing.expect(compared > 20);
        try expect_equal(0, cards[0].cuts_count);
        try std.testing.expect(cards[1].cuts_count > 1_000);
    }
}
