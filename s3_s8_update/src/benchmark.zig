//! CPU time of one update, with the transaction active. No window, GPU or real text shaping.

const std = @import("std");
const stdx = @import("stdx.zig");
const model_zig = @import("model.zig");
const Model = model_zig.Model;
const Tree = @import("tree.zig").Tree;
const assert = stdx.assert;

const sizes = [_]u32{ 100, 1_000, 3_000, 10_000 };
const warmup = 500;
const samples_max = 20_000;

const Operation = enum {
    idle,
    color,
    text_same_size,
    insert_first,
    remove_first,
    move_last_to_first,
    column_width,
    scroll_virtual,
    all_rows_dirty,
    rebuild_all,

    fn samples(operation: Operation) u32 {
        return switch (operation) {
            .idle, .color, .text_same_size, .scroll_virtual => samples_max,
            else => 1_000,
        };
    }
};

const Result = struct { p50: u64, p99: u64, prepare_p50: u64, blocks: u32 };

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    std.debug.print("{s:<20}", .{"p50 / p99 (ns)"});
    for (sizes) |size| std.debug.print("{d:>22}", .{size});
    std.debug.print("{s:>10}{s:>10}{s:>10}\n", .{ "x p50", "x p99", "prep %" });
    for (std.enums.values(Operation)) |operation| {
        var results: [sizes.len]Result = undefined;
        for (sizes, &results) |size, *result| {
            _ = arena.reset(.free_all);
            result.* = try measure(arena.allocator(), operation, size);
        }
        std.debug.print("{s:<20}", .{@tagName(operation)});
        for (results) |result| std.debug.print("{d:>12} /{d:>8}", .{ result.p50, result.p99 });
        std.debug.print("{d:>10.2}{d:>10.2}{d:>10}\n", .{
            ratio(results[2].p50, results[0].p50),
            ratio(results[2].p99, results[0].p99),
            results[2].prepare_p50 * 100 / @max(results[2].p50, 1),
        });
        std.debug.print("{s:<20}", .{"  blocks written"});
        for (results) |result| std.debug.print("{d:>22}", .{result.blocks});
        std.debug.print("\n", .{});
    }
}

fn ratio(large: u64, small: u64) f64 {
    return @as(f64, @floatFromInt(large)) / @as(f64, @floatFromInt(@max(small, 1)));
}

fn measure(arena: std.mem.Allocator, operation: Operation, size: u32) !Result {
    var prng = std.Random.DefaultPrng.init(42);
    const random = prng.random();
    var model = try Model.init(arena, size + 1);
    for (0..size) |index| model.insert(@intCast(index), model_zig.random_row(random));
    if (operation == .scroll_virtual) model.window = .{ .start = 0, .count = 40 };
    var tree = try Tree.init(arena, .{
        .entities = size + 1,
        .nodes = (size + 1) * 8,
        .blocks = (size + 1) * 4,
        .descriptions = (size + 1) * 8,
        .glyphs_atlas = 256,
    });
    try tree.update(&model);

    const count = operation.samples();
    const totals = try arena.alloc(u64, count);
    const prepares = try arena.alloc(u64, count);
    var blocks: u32 = 0;
    for (0..warmup + count) |iteration| {
        const removed = mutate(&model, &tree, operation, random, @intCast(iteration));
        const start = now();
        try tree.prepare(&model);
        try tree.validate(&model);
        const middle = now();
        tree.commit(&model);
        model.clear_dirty();
        const end = now();
        const blocks_written = tree.blocks_written;
        if (removed) |entity| {
            model.slots.release(entity);
            // Puts a row back outside the measurement so the size stays constant.
            model.insert(model.order_count, model_zig.random_row(random));
            try tree.update(&model);
        }
        if (operation == .insert_first) {
            const last = model.remove(model.order_count - 1);
            try tree.update(&model);
            model.slots.release(last);
        }
        if (iteration < warmup) continue;
        totals[iteration - warmup] = end - start;
        prepares[iteration - warmup] = middle - start;
        blocks = @max(blocks, blocks_written);
    }
    tree.verify();
    std.mem.sort(u64, totals, {}, std.sort.asc(u64));
    std.mem.sort(u64, prepares, {}, std.sort.asc(u64));
    return .{
        .p50 = totals[count / 2],
        .p99 = totals[count * 99 / 100],
        .prepare_p50 = prepares[count / 2],
        .blocks = blocks,
    };
}

/// Returns the removed entity, whose slot is reusable after the update.
fn mutate(
    model: *Model,
    tree: *Tree,
    operation: Operation,
    random: std.Random,
    iteration: u32,
) ?u32 {
    const entity = model.order[random.uintLessThan(u32, model.order_count)];
    switch (operation) {
        .idle => {},
        .color => {
            model.rows[entity].color = random.int(u32);
            model.notify(entity);
        },
        .text_same_size => {
            const row = &model.rows[entity];
            std.mem.reverse(u8, row.label[0..row.label_size]);
            model.notify(entity);
        },
        .insert_first => model.insert(0, model_zig.random_row(random)),
        .remove_first => return model.remove(0),
        .move_last_to_first => model.move(.{ .from = model.order_count - 1, .to = 0 }),
        .column_width => {
            model.column_width = if (iteration % 2 == 0) 400 else 200;
            model.width_dirty = true;
        },
        .scroll_virtual => {
            model.window.?.start = iteration % (model.order_count - 40);
            model.list_dirty = true;
        },
        .all_rows_dirty => for (model.order[0..model.order_count]) |row| model.notify(row),
        .rebuild_all => {
            tree.reset();
            model.list_dirty = true;
        },
    }
    return null;
}

fn now() u64 {
    var time: std.c.timespec = undefined;
    const result = std.c.clock_gettime(.MONOTONIC, &time);
    assert(result == 0);
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}
