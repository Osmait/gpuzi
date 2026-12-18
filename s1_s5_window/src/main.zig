//! Usage: window [seconds] [fifo|mailbox] [self|follow|demand] [quads] [paced|unpaced]
//!
//! `self` changes size on its own every frame, the worst case for the swapchain. `follow` takes the
//! sizes the compositor sends and animates all the time. `demand` draws only when the size changes,
//! as a still interface does. A magenta frame marks the window edge: if a screenshot shows it cut
//! or stretched, the buffer and the window disagreed.

const std = @import("std");
const WaylandWindow = @import("wayland_window.zig").WaylandWindow;
const Size = @import("wayland_window.zig").Size;
const renderer_zig = @import("renderer.zig");
const Renderer = renderer_zig.Renderer;
const Quad = renderer_zig.Quad;

const samples_max = 1 << 16;
var window: WaylandWindow = undefined;
var renderer: Renderer = undefined;
var cpu_samples: Samples = .{};
var gpu_samples: Samples = .{};
var resize_samples: Samples = .{};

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
        if (values.len == 0) return std.debug.print("{s:<18} none\n", .{name});
        std.mem.sort(u64, values, {}, std.sort.asc(u64));
        std.debug.print("{s:<18} p50 {d:>8.1}  p99 {d:>8.1}  max {d:>8.1} us  ({d})\n", .{
            name,
            microseconds(values[values.len / 2]),
            microseconds(values[values.len * 99 / 100]),
            microseconds(values[values.len - 1]),
            values.len,
        });
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    const seconds = if (arguments.len > 1) try std.fmt.parseInt(u64, arguments[1], 10) else 5;
    const mailbox = arguments.len > 2 and std.mem.eql(u8, arguments[2], "mailbox");
    const demand = arguments.len > 3 and std.mem.eql(u8, arguments[3], "demand");
    const follow = demand or (arguments.len > 3 and std.mem.eql(u8, arguments[3], "follow"));
    const quads = if (arguments.len > 4) try std.fmt.parseInt(u32, arguments[4], 10) else 1_000;

    const paced = arguments.len <= 5 or !std.mem.eql(u8, arguments[5], "unpaced");

    try window.init();
    try renderer.init(arena, .{
        .display = window.display,
        .surface = window.surface,
        .present_mode = if (mailbox) .mailbox_khr else .fifo_khr,
        .validation = init.environ_map.get("S1_VALIDATION") != null,
    });

    const start = now();
    var resizable = false;
    const end = start + seconds * std.time.ns_per_s;
    var frames: u64 = 0;
    while (now() < end and !window.closed) {
        // Lifting the limits before the compositor places the window lets it tile instead of float.
        if (!resizable and now() - start > 500 * std.time.ns_per_ms) {
            window.allow_resize();
            resizable = true;
        }
        // Waiting happens in poll, where events arrive, never in the swapchain.
        const idle = demand and frames > 0 and window.ack_serial == null;
        const wait = idle or (paced and !window.frame_ready);
        try window.poll(if (wait) 10 else 0);
        if (paced and !window.frame_ready) continue;
        if (demand and frames > 0 and window.ack_serial == null) continue;
        if (!follow) window.pending = self_size(frames);
        const drawn = draw(quads, frames) catch |failure| {
            std.debug.print("failed at frame {d}, {d} presented, backlog {d}: {s}\n", .{
                frames,
                window.presented_count,
                window.backlog_max,
                @errorName(failure),
            });
            return failure;
        };
        if (drawn) frames += 1;
    }
    renderer.deinit();
    report(frames, seconds);
}

/// Returns false when the frame was dropped because the surface changed under it.
fn draw(quads: u32, frame: u64) !bool {
    const size = window.buffer_size();
    const resize_start = now();
    if (try renderer.resize(size)) resize_samples.add(now() - resize_start);
    const resized = now();
    const target = try renderer.begin();
    if (target.gpu_ns) |gpu_ns| gpu_samples.add(gpu_ns);
    const image = try renderer.acquire() orelse {
        renderer.swapchain.size = .{ .width = 0, .height = 0 };
        return false;
    };
    const acquired = now();
    const count = fill(target.quads, size, quads, frame);
    try renderer.record_and_submit(image, count);
    try window.before_present();
    try renderer.present(image);
    // Waiting for the GPU or the display is not work, so it is left out.
    cpu_samples.add((now() - acquired) + (resized - resize_start));
    return true;
}

fn self_size(frame: u64) Size {
    const phase = @as(f32, @floatFromInt(frame % 400)) / 400 * std.math.tau;
    return .{
        .width = @intFromFloat(800 + 300 * @sin(phase)),
        .height = @intFromFloat(550 + 200 * @cos(phase * 2)),
    };
}

fn fill(target: []Quad, size: Size, quads: u32, frame: u64) u32 {
    const width: f32 = @floatFromInt(size.width);
    const height: f32 = @floatFromInt(size.height);
    const columns = @ceil(@sqrt(@as(f32, @floatFromInt(quads)) * width / height));
    const rows = @ceil(@as(f32, @floatFromInt(quads)) / columns);
    const cell = [2]f32{ (width - 24) / columns, (height - 24) / rows };
    for (target[0..quads], 0..) |*quad, index| {
        const position: f32 = @floatFromInt(index);
        const column = @mod(position, columns);
        const row = @floor(position / columns);
        const hue = @as(f32, @floatFromInt((index + frame) % 256)) / 255;
        quad.* = .{
            .rect = .{
                12 + (column + 0.15) * cell[0],
                12 + (row + 0.15) * cell[1],
                cell[0] * 0.7,
                cell[1] * 0.7,
            },
            .color = .{ 0.2, 0.3 + 0.5 * hue, 0.9 - 0.5 * hue, 1 },
            .border_color = .{ 0.8, 0.8, 0.9, 1 },
            .shape = .{ 4, 1, 3, 0 },
        };
    }
    const edge = 6;
    const magenta = [4]f32{ 1, 0, 1, 1 };
    const edges = [4][4]f32{
        .{ 0, 0, width, edge },
        .{ 0, height - edge, width, edge },
        .{ 0, 0, edge, height },
        .{ width - edge, 0, edge, height },
    };
    for (edges, target[quads..][0..4]) |rect, *quad| quad.* = .{ .rect = rect, .color = magenta };
    return quads + 4;
}

fn report(frames: u64, seconds: u64) void {
    std.debug.print("frames {d} ({d}/s), configures {d}, scale {d}/120\n", .{
        frames,
        frames / seconds,
        window.configure_count,
        window.scale_120,
    });
    cpu_samples.report("cpu per frame");
    gpu_samples.report("gpu per frame");
    resize_samples.report("swapchain recreate");
    std.debug.print("presented {d}, discarded {d}, backlog max {d}, refresh {d:.2} ms\n", .{
        window.presented_count,
        window.discarded_count,
        window.backlog_max,
        microseconds(window.refresh_ns) / 1_000,
    });
    const intervals = window.intervals[0..window.interval_count];
    if (intervals.len > 0) {
        std.mem.sort(u32, intervals, {}, std.sort.asc(u32));
        std.debug.print("present interval   p50 {d:.2}  p99 {d:.2}  max {d:.2} ms\n", .{
            microseconds(intervals[intervals.len / 2]) / 1_000,
            microseconds(intervals[intervals.len * 99 / 100]) / 1_000,
            microseconds(intervals[intervals.len - 1]) / 1_000,
        });
    }
    std.debug.print("vulkan messages {d}\n", .{renderer_zig.message_count});
}

fn microseconds(nanoseconds: u64) f64 {
    return @as(f64, @floatFromInt(nanoseconds)) / 1_000;
}

fn now() u64 {
    var time: std.c.timespec = undefined;
    if (std.c.clock_gettime(.MONOTONIC, &time) != 0) unreachable;
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}
