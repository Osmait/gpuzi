//! A thousand rectangles and ten shadows that move: the load of phase 1.
//!
//! rectangles [--seconds N] [--validation] [--still] [--report]

const std = @import("std");
const trazo = @import("trazo");

const columns = 40;
const rectangle_count = 1_000;
const shadow_count = 10;
const samples_max = 1 << 15;
const frame_width = 6;

var cpu: Samples = .{};
var gpu: Samples = .{};

const Samples = struct {
    values: [samples_max]u64 = undefined,
    count: u32 = 0,

    fn add(samples: *Samples, value: u64) void {
        if (samples.count == samples_max) return;
        samples.values[samples.count] = value;
        samples.count += 1;
    }

    fn report(samples: *Samples, name: []const u8) void {
        const values = samples.values[0..samples.count];
        if (values.len == 0) return;
        std.mem.sort(u64, values, {}, std.sort.asc(u64));
        std.debug.print("{s} p50 {d} p99 {d} max {d} ns, {d} frames\n", .{
            name,
            values[values.len / 2],
            values[values.len * 99 / 100],
            values[values.len - 1],
            values.len,
        });
    }
};

const Demo = struct {
    still: bool = false,
    end_ns: ?u64 = null,
    seconds: ?u64 = null,
    app: *trazo.App,

    fn draw(
        context: *anyopaque,
        frame: trazo.Frame,
        scene: *trazo.Scene,
    ) error{SceneFull}!trazo.Wish {
        const demo: *Demo = @ptrCast(@alignCast(context));
        if (demo.seconds) |seconds| {
            const end = demo.end_ns orelse frame.time_ns + seconds * std.time.ns_per_s;
            demo.end_ns = end;
            if (frame.time_ns >= end) demo.app.close();
        }
        const phase = if (demo.still) 0 else seconds_of(frame.time_ns);
        const width: f32 = @floatFromInt(frame.geometry.size.width);
        const height: f32 = @floatFromInt(frame.geometry.size.height);
        try draw_cards(scene, width, height, phase);
        try draw_grid(scene, width, height, phase);
        try scene.add_rectangle(.{
            .bounds = .{ .x = 0, .y = 0, .width = width, .height = height },
            .color = .transparent,
            .border_width = frame_width,
            .border_color = .{ .red = 255, .green = 0, .blue = 255 },
        });
        return if (demo.still) .rest else .animate;
    }
};

fn seconds_of(time_ns: u64) f32 {
    const period_ns = 3_600 * std.time.ns_per_s;
    return @floatCast(@as(f64, @floatFromInt(time_ns % period_ns)) / std.time.ns_per_s);
}

fn draw_cards(scene: *trazo.Scene, width: f32, height: f32, phase: f32) error{SceneFull}!void {
    const card_width = width / shadow_count;
    for (0..shadow_count) |index| {
        const step: f32 = @floatFromInt(index);
        const lift = 12 + 8 * @sin(phase + step);
        try scene.add_shadow(.{
            .bounds = .{
                .x = step * card_width + 12,
                .y = height * 0.3 + lift,
                .width = @max(0, card_width - 24),
                .height = height * 0.4,
            },
            .color = .{ .red = 0, .green = 0, .blue = 0, .alpha = 200 },
            .radius = 12,
            .blur = 8 + lift,
        });
    }
}

fn draw_grid(scene: *trazo.Scene, width: f32, height: f32, phase: f32) error{SceneFull}!void {
    const margin = frame_width * 2;
    const inside: trazo.Rect = .{
        .x = margin,
        .y = margin,
        .width = @max(0, width - margin * 2),
        .height = @max(0, height - margin * 2),
    };
    scene.push_clip(inside);
    defer scene.pop_clip();
    const cell_width = inside.width / columns;
    const cell_height = inside.height / (rectangle_count / columns);
    for (0..rectangle_count) |index| {
        const column: f32 = @floatFromInt(index % columns);
        const row: f32 = @floatFromInt(index / columns);
        const wave = 0.5 + 0.5 * @sin(phase * 2 + column * 0.3 + row * 0.2);
        try scene.add_rectangle(.{
            .bounds = .{
                .x = margin + (column + 0.2) * cell_width,
                .y = margin + (row + 0.2) * cell_height,
                .width = cell_width * 0.6,
                .height = cell_height * 0.6,
            },
            .color = .{ .red = 90, .green = @intFromFloat(90 + 120 * wave), .blue = 230 },
            .radius = 4,
            .border_width = 1,
            .border_color = .{ .red = 200, .green = 200, .blue = 230 },
        });
    }
}

fn on_frame(times: trazo.Times) void {
    cpu.add(times.cpu_ns);
    if (times.gpu_ns) |value| gpu.add(value);
}

pub fn main(init: std.process.Init) !void {
    const words = try init.minimal.args.toSlice(init.arena.allocator());
    var options: trazo.Options = .{ .title = "trazo rectangles", .app_id = "dev.trazo.rectangles" };
    var complaints: u32 = 0;
    options.complaints = &complaints;
    var app: trazo.App = undefined;
    var demo: Demo = .{ .app = &app };
    var reports = false;
    var index: u32 = 1;
    while (index < words.len) : (index += 1) {
        const Flag = enum { @"--seconds", @"--validation", @"--still", @"--report" };
        switch (std.meta.stringToEnum(Flag, words[index]) orelse return error.UnknownFlag) {
            .@"--seconds" => {
                index += 1;
                if (index == words.len) return error.MissingValue;
                demo.seconds = try std.fmt.parseInt(u64, words[index], 10);
            },
            .@"--validation" => options.validation = true,
            .@"--still" => demo.still = true,
            .@"--report" => reports = true,
        }
    }
    if (reports) options.on_frame = &on_frame;
    try app.init(init.gpa, options);
    const result = app.run(.{ .context = &demo, .draw = &Demo.draw });
    app.deinit();
    try result;
    cpu.report("cpu");
    gpu.report("gpu");
    if (options.validation) std.debug.print("validation messages {d}\n", .{complaints});
    if (complaints > 0) return error.ValidationComplained;
}
