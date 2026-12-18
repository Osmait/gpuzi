//! Random edits against trees with random, usually too small, limits.
//!
//! After every frame: a published scene equals a rebuild from scratch, a refused frame leaves the
//! previous scene untouched, and the pools hold exactly what is reachable.
//!
//! Usage: simulator [seed_first] [seed_count]

const std = @import("std");
const stdx = @import("stdx.zig");
const model_zig = @import("model.zig");
const tree_zig = @import("tree.zig");
const Model = model_zig.Model;
const Tree = tree_zig.Tree;
const assert = stdx.assert;

const rows_max = 40;
const steps_per_seed = 1_000;

const Counters = struct {
    steps: u64 = 0,
    published: u64 = 0,
    nodes: u64 = 0,
    blocks: u64 = 0,
    frame_arena: u64 = 0,
    atlas: u64 = 0,
    /// Refused for nodes or blocks although a rebuild from scratch would have fit.
    conservative: u64 = 0,
};

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    const seed_first = try argument(arguments, 1, 1);
    const seed_count = try argument(arguments, 2, 1_000);

    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    var counters: Counters = .{};
    for (seed_first..seed_first + seed_count) |seed| {
        _ = arena.reset(.retain_capacity);
        errdefer std.debug.print("seed {d} failed\n", .{seed});
        try run_seed(arena.allocator(), seed, &counters);
    }
    std.debug.print(
        "seeds {d}, steps {d}, published {d}\n" ++
            "refused: nodes {d}, blocks {d}, arena {d}, atlas {d}\n" ++
            "refused although a rebuild fits: {d}\n",
        .{
            seed_count,      counters.steps,       counters.published, counters.nodes,
            counters.blocks, counters.frame_arena, counters.atlas,     counters.conservative,
        },
    );
}

fn argument(arguments: []const [:0]const u8, index: usize, default: u64) !u64 {
    if (index >= arguments.len) return default;
    return std.fmt.parseInt(u64, arguments[index], 10);
}

pub fn run_seed(arena: std.mem.Allocator, seed: u64, counters: *Counters) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var model = try Model.init(arena, rows_max);
    var reference = try Tree.init(arena, .{
        .entities = rows_max,
        .nodes = rows_max * 8,
        .blocks = rows_max * 4,
        .descriptions = rows_max * 16,
        .glyphs_atlas = 256,
    });
    var tree = try Tree.init(arena, .{
        .entities = rows_max,
        .nodes = random.intRangeAtMost(u32, 20, rows_max * 8),
        .blocks = random.intRangeAtMost(u32, 4, rows_max * 4),
        .descriptions = random.intRangeAtMost(u32, 16, rows_max * 16),
        .glyphs_atlas = random.intRangeAtMost(u32, 20, 60),
    });
    if (random.boolean()) model.window = .{ .start = 0, .count = 0 };

    var removed: [rows_max]u32 = undefined;
    var removed_count: u32 = 0;
    for (0..steps_per_seed) |step| {
        errdefer std.debug.print("step {d}\n", .{step});
        for (0..random.intRangeAtMost(u32, 1, 4)) |_| {
            mutate(&model, random, &removed, &removed_count);
        }
        counters.steps += 1;
        const before = tree.scene_hash();
        if (tree.update(&model)) {
            counters.published += 1;
            for (removed[0..removed_count]) |entity| model.slots.release(entity);
            removed_count = 0;
            const expected = try rebuild(&reference, &model);
            model.clear_dirty();
            if (tree.scene_hash() != expected) return error.IncrementalDiffersFromRebuild;
            if (!tree.matches_model(&model)) return error.SceneDiffersFromModel;
        } else |failure| {
            switch (failure) {
                error.NodesExhausted => counters.nodes += 1,
                error.BlocksExhausted => counters.blocks += 1,
                error.FrameArenaExhausted => counters.frame_arena += 1,
                error.AtlasExhausted => counters.atlas += 1,
            }
            if (tree.scene_hash() != before) return error.RefusedFrameChangedScene;
            const list_dirty = model.list_dirty;
            _ = try rebuild(&reference, &model);
            model.list_dirty = list_dirty;
            const nodes_fit = reference.node_slots.used() <= tree.limits.nodes;
            const blocks_fit = reference.block_slots.used() <= tree.limits.blocks;
            const on_capacity = switch (failure) {
                error.NodesExhausted, error.BlocksExhausted => true,
                error.FrameArenaExhausted, error.AtlasExhausted => false,
            };
            if (on_capacity and nodes_fit and blocks_fit) counters.conservative += 1;
        }
        tree.verify();
    }
}

fn mutate(model: *Model, random: std.Random, removed: *[rows_max]u32, removed_count: *u32) void {
    const count = model.order_count;
    switch (random.uintLessThan(u32, 10)) {
        0, 1, 2 => if (model.slots.free_count > 0) {
            model.insert(random.uintAtMost(u32, count), model_zig.random_row(random));
        },
        3, 4 => if (count > 0) {
            removed[removed_count.*] = model.remove(random.uintLessThan(u32, count));
            removed_count.* += 1;
        },
        5 => if (count > 0) model.move(.{
            .from = random.uintLessThan(u32, count),
            .to = random.uintLessThan(u32, count),
        }),
        6, 7 => if (count > 0) {
            const entity = model.order[random.uintLessThan(u32, count)];
            model.rows[entity] = model_zig.random_row(random);
            model.notify(entity);
        },
        8 => if (count > 0) {
            const entity = model.order[random.uintLessThan(u32, count)];
            model.rows[entity].color = random.int(u32);
            model.notify(entity);
        },
        9 => {
            model.column_width = random.intRangeAtMost(i32, 60, 400);
            model.width_dirty = true;
        },
        else => unreachable,
    }
    if (model.window != null) {
        const visible = random.uintAtMost(u32, @min(model.order_count, 12));
        const start = random.uintAtMost(u32, model.order_count - visible);
        model.window = .{ .start = start, .count = visible };
        model.list_dirty = true;
    }
}

fn rebuild(reference: *Tree, model: *Model) !u64 {
    reference.reset();
    model.list_dirty = true;
    // Not `update`: that would clear the marks a refused frame still needs.
    try reference.prepare(model);
    try reference.validate(model);
    reference.commit(model);
    reference.verify();
    return reference.scene_hash();
}

test "simulator: a few seeds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var counters: Counters = .{};
    for (1..20) |seed| {
        _ = arena.reset(.retain_capacity);
        try run_seed(arena.allocator(), seed, &counters);
    }
    try std.testing.expect(counters.published > 0);
}
