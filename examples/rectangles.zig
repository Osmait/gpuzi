//! A thousand rectangles and ten shadows that move: the load of phase 1.
//!
//! rectangles [--seconds N] [--warmup N] [--samples PREFIX] [--validation] [--still] [--report]
//!
//! `--samples` writes PREFIX-cpu.txt and PREFIX-gpu.txt, with one integer of nanoseconds per line.

const std = @import("std");
const gpuzi = @import("gpuzi");

const columns = 40;
const rectangle_count = 1_000;
const no_desktop =
    "No Wayland desktop answers. Is WAYLAND_DISPLAY set in this terminal? " ++
    "`systemctl --user show-environment` may list its value.";
const shadow_count = 10;
const samples_max = 1 << 15;
const frame_width = 6;

var cpu: Samples = .{};
var gpu: Samples = .{};
var warm = false;

const Samples = struct {
    values: [samples_max]u64 = undefined,
    count: u32 = 0,

    fn add(samples: *Samples, value: u64) void {
        if (samples.count == samples_max) return;
        samples.values[samples.count] = value;
        samples.count += 1;
    }

    fn write(samples: *const Samples, io: std.Io, path: []const u8) !void {
        const file = try std.Io.Dir.cwd().createFile(io, path, .{});
        defer file.close(io);
        var buffer: [4096]u8 = undefined;
        var writer = file.writer(io, &buffer);
        for (samples.values[0..samples.count]) |value| {
            try writer.interface.print("{d}\n", .{value});
        }
        try writer.interface.flush();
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
    start_ns: ?u64 = null,
    warmup: u64 = 0,
    seconds: ?u64 = null,
    size: ?gpuzi.Size = null,
    resized: bool = false,
    app: *gpuzi.App,

    fn draw(
        context: *anyopaque,
        frame: gpuzi.low.Frame,
        scene: *gpuzi.low.Scene,
    ) error{SceneFull}!gpuzi.low.Wish {
        const demo: *Demo = @ptrCast(@alignCast(context));
        demo.follow_clock(frame);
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

    /// Only frames after the warm-up count, and they must all have the same size.
    fn follow_clock(demo: *Demo, frame: gpuzi.low.Frame) void {
        const start = demo.start_ns orelse frame.time_ns;
        demo.start_ns = start;
        const elapsed = frame.time_ns - start;
        warm = elapsed >= demo.warmup * std.time.ns_per_s;
        if (warm) {
            const size = demo.size orelse frame.geometry.size;
            demo.size = size;
            if (!std.meta.eql(size, frame.geometry.size)) demo.resized = true;
        }
        const seconds = demo.seconds orelse return;
        if (elapsed >= (demo.warmup + seconds) * std.time.ns_per_s) demo.app.close();
    }
};

fn seconds_of(time_ns: u64) f32 {
    const period_ns = 3_600 * std.time.ns_per_s;
    return @floatCast(@as(f64, @floatFromInt(time_ns % period_ns)) / std.time.ns_per_s);
}

fn draw_cards(scene: *gpuzi.low.Scene, width: f32, height: f32, phase: f32) error{SceneFull}!void {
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

fn draw_grid(scene: *gpuzi.low.Scene, width: f32, height: f32, phase: f32) error{SceneFull}!void {
    const margin = frame_width * 2;
    const inside: gpuzi.Rect = .{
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

fn on_frame(times: gpuzi.Times) void {
    if (!warm) return;
    cpu.add(times.cpu_ns);
    if (times.gpu_ns) |value| gpu.add(value);
}

const Arguments = struct {
    seconds: ?u64 = null,
    warmup: u64 = 0,
    samples: ?[]const u8 = null,
    validation: bool = false,
    still: bool = false,
    report: bool = false,
};

fn parse(words: []const [:0]const u8) !Arguments {
    var arguments: Arguments = .{};
    var index: u32 = 1;
    while (index < words.len) : (index += 1) {
        const Flag = std.meta.FieldEnum(Arguments);
        if (!std.mem.startsWith(u8, words[index], "--")) return error.UnknownFlag;
        const flag = std.meta.stringToEnum(Flag, words[index][2..]) orelse return error.UnknownFlag;
        switch (flag) {
            .validation => arguments.validation = true,
            .still => arguments.still = true,
            .report => arguments.report = true,
            .seconds, .warmup, .samples => {
                index += 1;
                if (index == words.len) return error.MissingValue;
                const value = words[index];
                switch (flag) {
                    .seconds => arguments.seconds = try std.fmt.parseInt(u64, value, 10),
                    .warmup => arguments.warmup = try std.fmt.parseInt(u64, value, 10),
                    else => arguments.samples = value,
                }
            },
        }
    }
    return arguments;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try parse(try init.minimal.args.toSlice(arena));
    const measures = arguments.report or arguments.samples != null;
    var complaints: u32 = 0;
    var app: gpuzi.App = undefined;
    var demo: Demo = .{
        .app = &app,
        .still = arguments.still,
        .warmup = arguments.warmup,
        .seconds = arguments.seconds,
    };
    app.init(init.gpa, .{
        .title = "gpuzi rectangles",
        .app_id = "dev.gpuzi.rectangles",
        .vulkan = .{ .validation = arguments.validation, .complaints = &complaints },
        .on_frame = if (measures) &on_frame else null,
    }, .{ .context = &demo, .draw = &Demo.draw }) catch |failure| {
        if (failure == error.ConnectFailed) std.debug.print("{s}\n", .{no_desktop});
        return failure;
    };
    const result = app.run();
    app.deinit();
    try result;
    if (arguments.samples) |prefix| {
        if (demo.resized) return error.SizeChangedWhileMeasuring;
        try cpu.write(init.io, try std.fmt.allocPrint(arena, "{s}-cpu.txt", .{prefix}));
        try gpu.write(init.io, try std.fmt.allocPrint(arena, "{s}-gpu.txt", .{prefix}));
    }
    if (demo.size) |size| std.debug.print("size {d} x {d}\n", .{ size.width, size.height });
    cpu.report("cpu");
    gpu.report("gpu");
    if (arguments.validation) std.debug.print("validation messages {d}\n", .{complaints});
    if (complaints > 0) return error.ValidationComplained;
}
