//! Lines that the graphics card works out from their cuts (ADR 0161), compared with what the
//! processor makes of the same ones, while frames are on their way and with more of them in a frame
//! than what is marked at once.

const std = @import("std");
const gpu = @import("gpu");
const scene = @import("scene");
const strips = scene.strips;

const side = 400;
const lines_max = 9;
const points = 120;
const size: gpu.Size = .{ .width = side, .height = side };
const white: scene.Color = .{ .red = 255, .green = 255, .blue = 255 };
const black: scene.Color = .{ .red = 0, .green = 0, .blue = 0 };
const limits: gpu.Glyphs.Limits = .{
    .letters_side = 2_048,
    .upload_bytes = 4 * 1_024 * 1_024,
    .uploads_max = lines_max,
};

pub fn check(arena: std.mem.Allocator, device: *gpu.Device) !void {
    if (!gpu.has_vulkan) return;
    if (!device.marks_lines) return error.LinesNotTaken;
    var offscreen: gpu.Offscreen = try .init(arena, device, .{
        .size = size,
        .primitives_max = 40_000,
        .glyphs = limits,
        .lines = &device.lines,
    });
    defer offscreen.deinit(arena);
    // The graphics card has to be done before closing, also after a failure.
    defer device.handle.deviceWaitIdle() catch {};
    // Nobody wants one yet, so nothing is made for them.
    const first = offscreen.start();
    if (offscreen.glyphs.open_room() != null) return error.TakenTooSoon;
    try offscreen.submit(first, black, &.{});
    _ = try offscreen.wait(first);
    offscreen.glyphs.wants_cuts = true;
    // A window goes on without it until the thread ends.
    if (!device.lines.is_ready(device)) if (device.lines.thread) |thread| {
        thread.join();
        device.lines.thread = null;
    };
    if (!device.lines.is_ready(device)) return error.MarkerNotMade;

    var bench: Bench = .{
        .offscreen = &offscreen,
        .raster = try .init(arena, .{ .width_max = side, .height_max = side }),
        .content = try .init(arena, 40_000),
        .cuts = try arena.alloc(scene.cuts.Cut, 40_000),
        .sheet = try arena.alloc(u8, strips.sheet_width * scene.cuts.height_most),
    };
    // All at once want a taller atlas, which the next frame has.
    for (0..4) |attempt| {
        const slot = offscreen.start();
        const painted = bench.paint(@intCast(10 + attempt), lines_max);
        try offscreen.submit(slot, black, &.{});
        _ = try offscreen.wait(slot);
        painted catch |failure| if (failure == error.UploadsFull) continue else return failure;
        break;
    } else return error.StillMissing;
    var slots: [gpu.frames_in_flight]?u32 = @splat(null);
    // Of each number, only the last of its lines is seen. The others are on their way with it.
    for ([_]u32{ 1, 2, lines_max, 3, 1 }, 1..) |count, turn| {
        const slot = offscreen.start();
        if (slots[slot]) |_| return error.SlotNotWaited;
        try bench.paint(@intCast(turn), count);
        try offscreen.submit(slot, black, bench.content.items());
        slots[slot] = @intCast(turn);
        const next = (slot + 1) % gpu.frames_in_flight;
        if (slots[next]) |old| try bench.compare(try offscreen.wait(next), old);
        slots[next] = null;
    }
    for (&slots, 0..) |*slot, index| if (slot.*) |turn| {
        try bench.compare(try offscreen.wait(@intCast(index)), turn);
    };
}

const Bench = struct {
    offscreen: *gpu.Offscreen,
    raster: strips.Raster,
    content: scene.Scene,
    cuts: []scene.cuts.Cut,
    sheet: []u8,
    words: [3 * points]u32 = undefined,

    fn outline(bench: *Bench, seed: u32) strips.Outline {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        for (0..points) |index| {
            // Half of them with short pieces, as a chart, and half with long ones.
            const x = if (seed % 2 == 0)
                @as(f32, @floatFromInt(index)) * side / points
            else
                random.float(f32) * (side + 40) - 20;
            const y = random.float(f32) * (side + 40) - 20;
            bench.words[3 * index ..][0..3].* = .{
                @intFromBool(index > 0), @bitCast(x), @bitCast(y),
            };
        }
        return .{
            .words = &bench.words,
            .line = .{ .width = 1.5, .join = if (seed % 3 == 0) .round else .miter },
            .before = .{},
            .matrix = .{},
        };
    }

    fn paint(bench: *Bench, turn: u32, count: u32) !void {
        const glyphs = &bench.offscreen.glyphs;
        var room = glyphs.open_room() orelse return error.LinesNotTaken;
        const start = glyphs.staging_used;
        var sheets: [lines_max]scene.cuts.Sheet = undefined;
        bench.content.clear();
        for (sheets[0..count], 0..) |*sheet, index| {
            // The last one is the one that is seen, and it was cut the last one too.
            const line = bench.outline(100 * turn + count - 1 - @as(u32, @intCast(index)));
            sheet.* = try scene.cuts.cut(&bench.raster, side, side, &line, &room);
        }
        if (glyphs.close_room(&room) != start) return error.RoomMoved;
        for (sheets[0..count], 0..) |*sheet, index| {
            const entry = try glyphs.add_cuts(100 * turn + index, sheet, start);
            if (index + 1 < count) continue;
            const source = entry.source();
            for (sheet.strips) |strip| try bench.content.add_strip_in(.{
                .bounds = .{
                    .x = @floatFromInt(strip.x),
                    .y = @floatFromInt(strip.y),
                    .width = @floatFromInt(strip.width),
                    .height = @floatFromInt(strip.height),
                },
                .source = .{
                    source.x + @as(f32, @floatFromInt(strip.sheet[0])),
                    source.y + @as(f32, @floatFromInt(strip.sheet[1])),
                },
                .is_even = strip.is_even,
                .color = white,
                .to = white,
            }, .everywhere);
        }
    }

    fn compare(bench: *Bench, pixels: []const u8, turn: u32) !void {
        const line = bench.outline(100 * turn);
        var room: scene.cuts.Room = .{ .cuts = bench.cuts };
        const sheet = try scene.cuts.cut(&bench.raster, side, side, &line, &room);
        const used = bench.sheet[0 .. sheet.height * strips.sheet_width];
        scene.cuts.fill(bench.cuts[0..sheet.count], used);
        var expected: [side * side]u8 = @splat(0);
        for (sheet.strips) |strip| for (0..strip.height) |row| {
            const from = (strip.sheet[1] + row) * strips.sheet_width + strip.sheet[0];
            const to = (strip.y + row) * side + strip.x;
            @memcpy(expected[to..][0..strip.width], used[from..][0..strip.width]);
        };
        var painted: u32 = 0;
        var wrong: u32 = 0;
        for (&expected, 0..) |one, index| {
            const other = pixels[4 * index];
            painted += @intFromBool(one > 0);
            // One sample may be rounded to the other side of an edge.
            wrong += @intFromBool(@max(one, other) - @min(one, other) > 4);
        }
        if (painted < 5_000) return error.NothingPainted;
        if (wrong * 1_000 > painted) {
            std.debug.print("turn {d}: {d} of {d} are wrong\n", .{ turn, wrong, painted });
            return error.LinesDiffer;
        }
    }
};
