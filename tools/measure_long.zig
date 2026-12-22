//! How long it takes to write in a long text and to draw a line with many points, without a screen
//! (docs/budgets/phase-12.md).
//!
//! measure_long [--ledger FILE]
//!
//! With a ledger it is a check: it fails when the fastest of many tries takes longer than its
//! limit. The fastest one hardly changes when the computer is busy, and the others do.

const std = @import("std");
const ledger = @import("ledger");
const notes = @import("notes");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");
const Desk = @import("desk.zig").Desk;

const lines_count = 2_000;
const points_count = 4_096;
const letter_max_ns = 1 * std.time.ns_per_ms;
const line_max_ns = std.time.ns_per_ms / 2;

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    const letter_ns = try measure_text(init.gpa, init.arena.allocator());
    const line_ns = try measure_line(init.arena.allocator(), 0);
    _ = try measure_line(init.arena.allocator(), 0.5);
    _ = try measure_line(init.arena.allocator(), 20);
    if (words.len == 1) return;
    if (words.len != 3 or !std.mem.eql(u8, words[1], "--ledger")) return error.WrongArguments;
    if (letter_ns > letter_max_ns) return error.LetterTooSlow;
    if (line_ns > line_max_ns) return error.LineTooSlow;
    try ledger.write(init.io, words[2], &.{ "measure.a_long_text", "measure.a_long_line" });
}

/// In the editor of notes: 2,000 lines with a bold word in each one, and some headings. Returns the
/// fastest letter where it is slowest.
fn measure_text(gpa: std.mem.Allocator, arena: std.mem.Allocator) !u64 {
    var text: std.ArrayList(u8) = .empty;
    for (0..lines_count) |line| {
        if (line % 20 == 0) try text.appendSlice(arena, "# ");
        try text.appendSlice(arena, "Some words of a **long** note, ");
        try text.append(arena, "abcdefghij"[line % 10]);
        try text.append(arena, '\n');
    }
    const room: notes.Room = .{ .notes_max = 4, .note_bytes_max = 128 << 10 };
    var ui: runtime.Ui = try .init(gpa, notes.options(room));
    defer ui.deinit(gpa);
    const root = try notes.create(&ui, gpa, room, &.{text.items});
    ui.show(root);
    ui.store.ask_focus(ui.store.read(root).?.state.area, 1);
    var desk: Desk = try .init(gpa, &ui, .{ .width = 1_280, .height = 800 });
    defer desk.app.deinit(gpa);
    _ = try desk.measure(.focus_gained);
    std.debug.print("a text of {d} lines and {d} bytes\n", .{ lines_count, text.items.len });
    var slowest: u64 = 0;
    for ([_][]const u8{ "start", "middle", "end" }, 0..) |where, place| {
        switch (place) {
            0 => _ = try desk.stroke("ctrl+home"),
            1 => for (0..lines_count / 2) |_| {
                _ = try desk.stroke("down");
            },
            else => _ = try desk.stroke("ctrl+end"),
        }
        const samples = desk.samples[0..100];
        for (samples, 0..) |*sample, index| {
            // Adds one and takes it away, so that all of them are as long.
            sample.* = if (index % 2 == 0) try desk.letter("x") else try desk.stroke("backspace");
        }
        slowest = @max(slowest, std.mem.min(u64, samples));
        std.debug.print("{s}, ", .{where});
        desk.report("a letter", samples.len);
        for (samples, 0..) |*sample, index| {
            sample.* = if (index % 2 == 0) try desk.stroke("left") else try desk.stroke("right");
        }
        std.debug.print("{s}, ", .{where});
        desk.report("an arrow", samples.len);
    }
    return slowest;
}

/// As wide as a window, with each point that far from a smooth curve at most.
fn measure_line(arena: std.mem.Allocator, noise: f32) !u64 {
    var raster: scene.strips.Raster = try .init(arena, .{});
    var prng: std.Random.DefaultPrng = .init(7);
    var writer: scene.drawing.Writer = .{ .words = try arena.alloc(u32, 4 * points_count) };
    for (0..points_count) |index| {
        const x = @as(f32, @floatFromInt(index)) / (points_count - 1) * 1_280;
        const away = (prng.random().float(f32) - 0.5) * 2 * noise;
        try writer.line(.{ x, 200 + 60 * @sin(x / 100) + away });
    }
    try writer.paint(.{ .line = .{
        .color = .{ .red = 255, .green = 0, .blue = 0 },
        .width = 2,
        .join = .round,
    } });
    var shapes: scene.drawing.Shapes = .{ .words = writer.words[0..writer.count] };
    const shape = shapes.next().?;
    const outline: scene.strips.Outline = .{
        .words = shape.outline,
        .line = shape.line_of(),
        .before = .{},
        .matrix = .{},
    };
    var samples: [40]u64 = undefined;
    for (&samples) |*sample| {
        const begin_ns = platform.now_ns();
        _ = try raster.draw(1_280, 400, .nonzero, &outline);
        sample.* = platform.now_ns() - begin_ns;
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    std.debug.print("a line of {d} points, {d} px from smooth: ", .{ points_count, noise });
    std.debug.print("p50 {d:.3} ms, fastest {d:.3} ms\n", .{
        @as(f64, @floatFromInt(samples[samples.len / 2])) / 1e6,
        @as(f64, @floatFromInt(samples[0])) / 1e6,
    });
    return samples[0];
}
