//! How long the layout alone takes when a window with a list changes its width, so that a new rule
//! that every box pays for is seen here and not only in the time of a whole app.
//!
//! measure_layout [ROWS] [STEPS]
//!
//! For instructions, which do not depend on what else the computer does, run it with two different
//! numbers of steps under `perf stat -e instructions:u`, and divide the difference.

const std = @import("std");
const layout = @import("layout");

const rows_max = 10_000;
const nodes_max = 2 + 4 * rows_max;
const samples_max = 10_000;

var parent: [nodes_max]u32 = @splat(layout.none);
var first_child: [nodes_max]u32 = @splat(layout.none);
var last_child: [nodes_max]u32 = @splat(layout.none);
var next_sibling: [nodes_max]u32 = @splat(layout.none);
var styles: [nodes_max]layout.PackedStyle = @splat(.from(&.{}));
var samples: [samples_max]u64 = undefined;
var nodes_count: u32 = 0;

fn add(above: u32, style: layout.Style) u32 {
    const node = nodes_count;
    nodes_count += 1;
    styles[node] = .from(&style);
    parent[node] = above;
    if (above == layout.none) return node;
    if (last_child[above] == layout.none) {
        first_child[above] = node;
    } else next_sibling[last_child[above]] = node;
    last_child[above] = node;
    return node;
}

/// Labels of several lengths, which take two lines when they are narrow.
const labels: layout.Leaves = .{
    .context = &styles,
    .widths = &widths_of,
    .height = &height_of,
    .baseline = &baseline_of,
};

fn widths_of(_: *const anyopaque, node: u32) ?layout.Range {
    return .{ .min = 20, .max = @floatFromInt(40 + node % 50) };
}

fn height_of(_: *const anyopaque, _: u32, width: f32) ?f32 {
    return if (width < 60) 32 else 16;
}

fn baseline_of(_: *const anyopaque, _: u32, _: f32) ?f32 {
    return 12;
}

pub fn main(init: std.process.Init) !void {
    var arguments = try init.minimal.args.iterateAllocator(init.gpa);
    defer arguments.deinit();
    _ = arguments.next();
    const rows = try number(arguments.next(), 1_000, rows_max);
    const steps = try number(arguments.next(), 1_000, samples_max);
    const root = add(layout.none, .{});
    const list = add(root, .{ .gap = 4, .padding = .all(8) });
    for (0..rows) |_| {
        const row = add(list, .{
            .direction = .row,
            .gap = 8,
            .padding = .all(4),
            .align_items = .center,
        });
        _ = add(row, .{ .grow = 1 });
        _ = add(row, .{ .width = .{ .points = 80 } });
        _ = add(row, .{});
    }
    var engine: layout.Engine = try .init(init.gpa, nodes_max);
    defer engine.deinit(init.gpa);
    const tree: layout.Tree = .{
        .parent = &parent,
        .first_child = &first_child,
        .next_sibling = &next_sibling,
        .style = &styles,
        .leaves = labels,
    };
    engine.compute(tree, root, .{ .width = 900, .height = 700 });
    for (samples[0..steps], 0..) |*sample, step| {
        const start = std.Io.Clock.awake.now(init.io);
        engine.compute(tree, root, .{ .width = @floatFromInt(500 + step % 300), .height = 700 });
        sample.* = @intCast(start.untilNow(init.io, .awake).nanoseconds);
    }
    std.mem.sort(u64, samples[0..steps], {}, std.sort.asc(u64));
    std.debug.print("{d} rows: p50 {d:.4} p99 {d:.4} ms\n", .{
        rows, in_ms(samples[steps / 2]), in_ms(samples[steps * 99 / 100]),
    });
}

fn number(argument: ?[:0]const u8, usual: u32, most: u32) !u32 {
    const value = try std.fmt.parseInt(u32, argument orelse return usual, 10);
    return if (value == 0 or value > most) error.OutOfRange else value;
}

fn in_ms(time_ns: u64) f64 {
    return @as(f64, @floatFromInt(time_ns)) / std.time.ns_per_ms;
}
