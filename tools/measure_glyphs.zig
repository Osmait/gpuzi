//! How long glyphs take with the load of docs/budgets/phase-3.md: a window of 1920 x 1080 full of
//! small text, 240 columns and 60 lines. The glyphs are noise, so no font is needed, and they are
//! drawn to memory, so no window is needed either.
//!
//! measure-glyphs [software|fastest]. It only prints. What it says about one computer goes to the
//! budget by hand.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const scene = @import("scene");

extern fn vkGetInstanceProcAddr() callconv(.c) void;

const columns = 240;
const lines = 60;
const glyphs_count = columns * lines;
const size: gpu.Size = .{ .width = 1_920, .height = 1_080 };
/// A letter of 14 pixels in its cell of 8 x 18.
const letter_width = 8;
const letter_height = 13;
/// Two sizes of two fonts, with the printable characters of English.
const letters_few = 380;
/// Chinese text, where most glyphs of the window are different.
const letters_many = 6_000;
/// New in a frame, says the budget.
const letters_new = 100;
const samples_count = 1_000;
const white: scene.Color = .{ .red = 230, .green = 230, .blue = 240 };
const black: scene.Color = .{ .red = 20, .green = 20, .blue = 30 };

const Samples = struct {
    values: [samples_count]u64 = undefined,
    count: u32 = 0,

    fn add(samples: *Samples, value: u64) void {
        samples.values[samples.count] = value;
        samples.count += 1;
    }

    fn print(samples: *Samples, comptime name: []const u8, values: anytype) void {
        const sorted = samples.values[0..samples.count];
        std.mem.sort(u64, sorted, {}, std.sort.asc(u64));
        std.debug.print(name ++ ": p50 {d} p99 {d} max {d} us\n", values ++ .{
            sorted[sorted.len / 2] / 1_000,
            sorted[sorted.len * 99 / 100] / 1_000,
            sorted[sorted.len - 1] / 1_000,
        });
    }
};

/// Spread over both halves, as a font, a size and a glyph would be.
fn key_of(number: u32) u128 {
    return @as(u128, number % 4 + 1) << 64 | number;
}

/// The order of a text, where a letter comes back after a few others.
fn letter_at(index: usize, letters: u32) u32 {
    return @intCast(index * 7_919 % letters);
}

const noise: [letter_width * letter_height]u8 = fill: {
    var pixels: [letter_width * letter_height]u8 = undefined;
    for (&pixels, 0..) |*pixel, index| pixel.* = index * 97 % 256;
    break :fill pixels;
};
const small: gpu.Bitmap = .{
    .width = letter_width,
    .height = letter_height,
    .pixels = &noise,
    .stride = letter_width,
};
/// Two tiles by three. The atlas runs out of room before it runs out of entries.
const large: gpu.Bitmap = .{
    .width = 14,
    .height = 18,
    .pixels = &@as([14 * 18]u8, @splat(1)),
    .stride = 14,
};

const Books = struct {
    glyphs: gpu.Glyphs,
    staging: []u8,
    turn: u32 = 0,
    bitmap: gpu.Bitmap = small,

    fn start(books: *Books) void {
        const slot = books.turn % gpu.frames_in_flight;
        if (books.turn >= gpu.frames_in_flight) books.glyphs.rendered(slot);
        books.glyphs.start_frame(slot, books.staging);
    }

    fn end(books: *Books) void {
        books.glyphs.submitted(books.turn % gpu.frames_in_flight);
        books.turn += 1;
    }

    fn fill(books: *Books, first: u32, count: u32) !void {
        for (first..first + count) |number| {
            if (books.glyphs.find(.letter, key_of(@intCast(number))) != null) continue;
            const key = key_of(@intCast(number));
            _ = books.glyphs.add(.letter, key, books.bitmap) catch |failure| {
                if (failure == error.AtlasFull) return failure;
                books.end();
                books.start();
                _ = try books.glyphs.add(.letter, key, books.bitmap);
            };
        }
    }
};

fn measure_books(arena: std.mem.Allocator) !void {
    for ([_]u32{ letters_few, letters_many }) |letters| {
        const staging = try arena.alloc(u8, 256 * 1_024);
        var books: Books = .{ .glyphs = try .init(arena, .{}), .staging = staging };
        books.start();
        try books.fill(0, letters);
        books.end();
        var samples: Samples = .{};
        var found_count: u64 = 0;
        for (0..samples_count) |_| {
            books.start();
            const begin_ns = platform.now_ns();
            for (0..glyphs_count) |index| {
                const glyph = books.glyphs.find(.letter, key_of(letter_at(index, letters)));
                found_count += @intFromBool(glyph != null);
            }
            samples.add(platform.now_ns() - begin_ns);
            books.end();
        }
        if (found_count != samples_count * glyphs_count) return error.GlyphsMissing;
        samples.print("find 14,400 glyphs, {d} different", .{letters});
    }
    try measure_adding(arena, small, "small");
    try measure_adding(arena, large, "large");
}

fn measure_adding(arena: std.mem.Allocator, bitmap: gpu.Bitmap, comptime name: []const u8) !void {
    const staging = try arena.alloc(u8, 256 * 1_024);
    var books: Books = .{
        .glyphs = try .init(arena, .{}),
        .staging = staging,
        .bitmap = bitmap,
    };
    books.start();
    // More than fit, so each new one throws an old one away.
    try books.fill(0, books.glyphs.limits.letters_max + 1);
    books.end();
    var samples: Samples = .{};
    for (0..samples_count) |turn| {
        books.start();
        const begin_ns = platform.now_ns();
        const first: u32 = @intCast(books.glyphs.limits.letters_max + 1 + turn * letters_new);
        try books.fill(first, letters_new);
        samples.add(platform.now_ns() - begin_ns);
        books.end();
    }
    const evicted_count = books.glyphs.atlas_of(.letter).evicted_count;
    if (evicted_count < samples_count * letters_new) return error.AtlasNotFull;
    samples.print("add {d} " ++ name ++ " glyphs to a full atlas", .{letters_new});
}

const Load = enum { nothing, text, text_new };

/// The time of the GPU includes copying the picture to the memory of the machine, which a window
/// does not do. The load `nothing` says how much that is.
fn measure_drawing(arena: std.mem.Allocator, offscreen: *gpu.Offscreen, load: Load) !void {
    var content: scene.Scene = try .init(arena, glyphs_count);
    var cpu: Samples = .{};
    var graphics: Samples = .{};
    const warm_up = 200;
    for (0..warm_up + samples_count) |turn| {
        const begin_ns = platform.now_ns();
        const slot = offscreen.start();
        content.clear();
        if (load != .nothing) try write(&content, &offscreen.glyphs, load, @intCast(turn));
        try offscreen.submit(slot, black, content.items());
        const cpu_ns = platform.now_ns() - begin_ns;
        _ = try offscreen.wait(slot);
        if (turn < warm_up) continue;
        cpu.add(cpu_ns);
        graphics.add(try offscreen.duration_ns(slot) orelse 0);
    }
    cpu.print("{t}, CPU from start to submit", .{load});
    graphics.print("{t}, GPU with the copy back", .{load});
}

fn write(content: *scene.Scene, glyphs: *gpu.Glyphs, load: Load, turn: u32) !void {
    for (0..glyphs_count) |index| {
        // In `text_new` the first ones are different in each frame.
        const is_new = load == .text_new and index < letters_new;
        const number = if (is_new)
            letters_few + turn * letters_new + @as(u32, @intCast(index))
        else
            letter_at(index, letters_few);
        const glyph = glyphs.find(.letter, key_of(number)) orelse
            try glyphs.add(.letter, key_of(number), small);
        try content.add_glyph(.{
            .bounds = .{
                .x = @floatFromInt(index % columns * 8),
                .y = @floatFromInt(index / columns * 18),
                .width = letter_width,
                .height = letter_height,
            },
            .source = glyph.source(),
            .color = white,
        });
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const words = try init.minimal.args.toSlice(arena);
    const Choice = @FieldType(gpu.Device.Options, "prefer");
    const choice = if (words.len < 2) .fastest else std.meta.stringToEnum(Choice, words[1]);
    try measure_books(arena);
    var device: gpu.Device = undefined;
    try device.init(.{
        .loader = @ptrCast(&vkGetInstanceProcAddr),
        .prefer = choice orelse return error.UnknownDevice,
    });
    defer device.deinit();
    std.debug.print("{s}\n", .{std.mem.sliceTo(&device.name, 0)});
    var offscreen: gpu.Offscreen = try .init(arena, &device, .{
        .size = size,
        .primitives_max = glyphs_count,
        .times_frames = true,
    });
    defer offscreen.deinit(arena);
    for (std.enums.values(Load)) |load| try measure_drawing(arena, &offscreen, load);
}
