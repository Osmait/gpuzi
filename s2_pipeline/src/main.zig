//! Usage: pipeline [rounds] [paced|unpaced] [host|local] [image.ppm]
//! S1_VALIDATION=1 turns the validation layers on.

const std = @import("std");
const scene = @import("scene.zig");
const gpu = @import("gpu.zig");
const assert = std.debug.assert;

const block = 25;
const samples_max = 1 << 14;
const variants = std.enums.values(gpu.Variant);
const kinds = std.enums.values(scene.Kind);
const frame_ns = 6_060_000;

const Samples = struct {
    values: [samples_max]u64 = undefined,
    count: u32 = 0,

    fn add(samples: *Samples, value: u64) void {
        assert(samples.count < samples_max);
        samples.values[samples.count] = value;
        samples.count += 1;
    }

    fn quantile(samples: *Samples, percent: u32) f64 {
        const values = samples.values[0..samples.count];
        std.mem.sort(u64, values, {}, std.sort.asc(u64));
        return @as(f64, @floatFromInt(values[values.len * percent / 100])) / 1_000;
    }
};

const Case = struct { write: Samples = .{}, record: Samples = .{}, cpu: Samples = .{}, gpu: Samples = .{} };

var primitives: [kinds.len][scene.primitives_max]scene.Primitive = undefined;
var cases: [kinds.len][variants.len]Case = @splat(@splat(.{}));
var renderer: gpu.Renderer = undefined;
var reference: [gpu.image_bytes]u8 = undefined;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    const rounds = if (arguments.len > 1) try std.fmt.parseInt(u32, arguments[1], 10) else 40;
    const paced = arguments.len <= 2 or !std.mem.eql(u8, arguments[2], "unpaced");
    const local = arguments.len > 3 and std.mem.eql(u8, arguments[3], "local");
    var scenes: [kinds.len][]const scene.Primitive = undefined;
    for (&scenes, &primitives, kinds) |*slice, *target, kind| slice.* = scene.build(kind, target);
    try renderer.init(arena, init.environ_map.get("S1_VALIDATION") != null, local);

    for (kinds, scenes) |kind, content| {
        for (variants) |variant| {
            _ = try renderer.draw(variant, content);
            const image = try renderer.read_image();
            if (variant == .single) @memcpy(&reference, image);
            try compare(kind, variant, image);
        }
        if (arguments.len > 4 and kind == .panels) try save(init.io, arguments[4]);
    }

    var deadline = now();
    for (0..rounds) |round| for (kinds, scenes, 0..) |_, content, k| for (0..variants.len) |turn| {
        // Each round starts with a different variant.
        const v = (turn + round) % variants.len;
        for (0..block) |frame| {
            if (paced) {
                deadline += frame_ns;
                sleep_until(deadline);
            }
            const times = try renderer.draw(variants[v], content);
            // The first frames after a change pay for what the previous variant left behind.
            if (frame < 5) continue;
            const case = &cases[k][v];
            case.write.add(times.write_ns);
            case.record.add(times.record_ns);
            case.cpu.add(times.write_ns + times.record_ns);
            case.gpu.add(times.gpu_ns);
        }
    };
    report(paced);
}

fn report(paced: bool) void {
    const pace = if (paced) "165 Hz" else "without rest";
    std.debug.print("{s}, microseconds, {d} samples each\n", .{ pace, cases[0][0].cpu.count });
    std.debug.print("{s:8} {s:8} {s:>14} {s:>14} {s:>16} {s:>16}\n", .{
        "scene", "variant", "write p50", "record p50", "cpu p50/p99", "gpu p50/p99",
    });
    for (kinds, &cases) |kind, *row| for (variants, row) |variant, *case| {
        std.debug.print("{t:8} {t:8} {d:14.1} {d:14.1} {d:8.1}/{d:7.1} {d:8.1}/{d:7.1}\n", .{
            kind,                    variant,
            case.write.quantile(50), case.record.quantile(50),
            case.cpu.quantile(50),   case.cpu.quantile(99),
            case.gpu.quantile(50),   case.gpu.quantile(99),
        });
    };
    std.debug.print("vulkan messages {d}\n", .{gpu.message_count});
}

fn compare(kind: scene.Kind, variant: gpu.Variant, image: []const u8) !void {
    var different: u32 = 0;
    var largest: u8 = 0;
    var painted: u32 = 0;
    for (image, reference) |left, right| {
        const difference = @max(left, right) - @min(left, right);
        largest = @max(largest, difference);
        different += @intFromBool(difference > 0);
        painted += @intFromBool(left > 60);
    }
    std.debug.print("image {t} {t}: {d} bytes differ, by {d} at most; {d} bright bytes\n", .{
        kind, variant, different, largest, painted,
    });
    if (painted < 100_000) return error.NothingDrawn;
    if (largest > 1) return error.ImagesDiffer;
}

fn save(io: std.Io, path: []const u8) !void {
    const header = std.fmt.comptimePrint("P6 {d} {d} 255\n", .{ scene.width, scene.height });
    var bytes: [header.len + scene.width * scene.height * 3]u8 = undefined;
    @memcpy(bytes[0..header.len], header);
    for (0..scene.width * scene.height) |i| {
        for (0..3) |channel| bytes[header.len + i * 3 + channel] = reference[i * 4 + channel];
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = &bytes });
}

fn sleep_until(deadline: u64) void {
    const current = now();
    if (current >= deadline) return;
    const left = deadline - current;
    _ = std.c.nanosleep(&.{
        .sec = @intCast(left / std.time.ns_per_s),
        .nsec = @intCast(left % std.time.ns_per_s),
    }, null);
}

pub fn now() u64 {
    var time: std.c.timespec = undefined;
    if (std.c.clock_gettime(.MONOTONIC, &time) != 0) unreachable;
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}
