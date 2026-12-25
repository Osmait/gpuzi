//! Shares the length of a line among its items: "Resolving Flexible Lengths" of CSS flexbox,
//! section 9.7. It knows neither rows nor columns.

const std = @import("std");
const stdx = @import("stdx");
const Cell = @import("grid.zig").Cell;
const PackedStyle = @import("packed_style.zig").PackedStyle;
const style = @import("style.zig");
const Tree = @import("tree.zig").Tree;
const none = @import("tree.zig").none;
const assert = stdx.assert;

/// Together, because there is one for each node.
const Rest = packed struct(u32) {
    starts_line: bool = false,
    frozen: bool = false,
    /// The minimum comes from the content and is below `base`, so only shrinking needs it. Asking
    /// for it late means that most changes of the content do not matter to the siblings.
    minimum_is_late: bool = false,
    /// Where it is, when its parent is a grid.
    cell: Cell = .{},
};

pub const Item = struct {
    /// Where growing and shrinking start from.
    base: f32 = 0,
    limits: style.Range = .{},
    margins: f32 = 0,
    /// The shrink factor times what there is to shrink, as CSS asks. The factors themselves are in
    /// the style.
    shrink: f32 = 0,
    target: f32 = 0,
    rest: Rest = .{},

    fn hypothetical(item: Item) f32 {
        return style.clamp_to(item.limits, item.base);
    }
};

/// Decides where each line starts.
pub fn break_lines(tree: Tree, items: []Item, first: u32, space: f32, gap: f32, wraps: bool) void {
    var used: f32 = 0;
    var child = first;
    while (child != none) : (child = tree.next_in_flow(child)) {
        const item = &items[child];
        const length = item.hypothetical() + item.margins;
        const with_it = used + gap + length;
        item.rest.starts_line = child == first or (wraps and !style.fits(with_it, space));
        used = if (item.rest.starts_line) length else with_it;
    }
}

pub const Line = struct {
    tree: Tree,
    items: []Item,
    first: u32,
    space: f32,
    gap: f32,

    /// The item after `child`, or `none` at the end of the line.
    pub fn next(line: Line, child: u32) u32 {
        const after = line.tree.next_in_flow(child);
        if (after == none or line.items[after].rest.starts_line) return none;
        return after;
    }

    /// Where the next line starts, or `none`.
    pub fn end(line: Line) u32 {
        var child = line.first;
        while (child != none) {
            child = line.tree.next_in_flow(child);
            if (child == none or line.items[child].rest.starts_line) break;
        }
        return child;
    }

    /// Of all its items before anything grows or shrinks, with the gaps.
    pub fn length(line: Line) f32 {
        var sum: f32 = 0;
        var child = line.first;
        while (child != none) : (child = line.next(child)) {
            if (child != line.first) sum += line.gap;
            sum += line.items[child].hypothetical() + line.items[child].margins;
        }
        return sum;
    }

    fn factor_of(line: Line, child: u32, grows: bool) f32 {
        const kept = &line.tree.style[child];
        return style.bounded(if (grows) kept.grow else kept.shrink);
    }

    /// The length before applying the limits, when `free` is shared by `weights`.
    fn wanted(line: Line, child: u32, grows: bool, free: f32, weights: f32) f32 {
        const item = &line.items[child];
        const weight = if (grows) line.factor_of(child, true) else item.shrink;
        return if (weights > 0) item.base + free * (weight / weights) else item.base;
    }

    /// Writes the `target` of every item. `used` is the `length` of the line, which whoever calls
    /// has just measured. Of one that does not fit, it may be too short.
    pub fn share(line: Line, used: f32) void {
        const grows = used < line.space;
        const still = !grows and style.fits(used, line.space);
        var unfrozen: u32 = 0;
        var child = line.first;
        while (child != none) : (child = line.next(child)) {
            const item = &line.items[child];
            item.target = item.hypothetical();
            item.rest.frozen = still or line.factor_of(child, grows) == 0 or
                (if (grows) item.base > item.target else item.base < item.target);
            if (!item.rest.frozen) unfrozen += 1;
        }
        if (unfrozen == 0) return;
        const free_at_first = line.measure(grows).free;
        while (unfrozen > 0) {
            const frozen = line.share_once(grows, free_at_first);
            // Each round settles somebody, so there are never more rounds than items.
            assert(frozen > 0);
            assert(frozen <= unfrozen);
            unfrozen -= frozen;
        }
    }

    const Measure = struct { free: f32, factors: f32, weights: f32 };

    fn measure(line: Line, grows: bool) Measure {
        var result: Measure = .{ .free = line.space, .factors = 0, .weights = 0 };
        var child = line.first;
        while (child != none) : (child = line.next(child)) {
            const item = line.items[child];
            if (child != line.first) result.free -= line.gap;
            result.free -= item.margins + if (item.rest.frozen) item.target else item.base;
            if (item.rest.frozen) continue;
            const factor = line.factor_of(child, grows);
            result.factors += factor;
            result.weights += if (grows) factor else item.shrink;
        }
        return result;
    }

    /// One round. Returns how many items it settled.
    fn share_once(line: Line, grows: bool, free_at_first: f32) u32 {
        const now = line.measure(grows);
        var free = now.free;
        // Factors that add up to less than one ask for only that part of the space.
        if (now.factors < 1 and @abs(free_at_first * now.factors) < @abs(free)) {
            free = free_at_first * now.factors;
        }
        free = if (grows) @max(free, 0) else @min(free, 0);
        var violation: f32 = 0;
        var child = line.first;
        while (child != none) : (child = line.next(child)) {
            const item = &line.items[child];
            if (item.rest.frozen) continue;
            const wanted_length = line.wanted(child, grows, free, now.weights);
            item.target = style.clamp_to(item.limits, wanted_length);
            violation += item.target - wanted_length;
        }
        var count: u32 = 0;
        child = line.first;
        while (child != none) : (child = line.next(child)) {
            const item = &line.items[child];
            if (item.rest.frozen) continue;
            const wanted_length = line.wanted(child, grows, free, now.weights);
            item.rest.frozen = if (violation > 0)
                item.target > wanted_length
            else if (violation < 0)
                item.target < wanted_length
            else
                true;
            if (item.rest.frozen) count += 1;
        }
        return count;
    }
};

test "layout: a line shares again what a limited item could not take" {
    const tree: Tree = .{
        .parent = &.{ 3, 3, 3, none },
        .first_child = &.{ none, none, none, 0 },
        .next_sibling = &.{ 1, 2, none, none },
        .style = &.{
            .from(&.{ .grow = 1 }), .from(&.{ .grow = 1 }), .from(&.{ .grow = 3 }), .from(&.{}),
        },
    };
    const free: style.Range = .{ .max = 1000 };
    var items = [_]Item{
        .{ .base = 0, .limits = .{ .max = 20 }, .rest = .{ .starts_line = true } },
        .{ .base = 0, .limits = free },
        .{ .base = 0, .limits = free },
    };
    const line: Line = .{ .tree = tree, .items = &items, .first = 0, .space = 220, .gap = 10 };
    line.share(line.length());
    // 200 are free: 40, 40 and 120 at first. The first one takes 20, and the rest share 180.
    try std.testing.expectEqual(20, items[0].target);
    try std.testing.expectEqual(45, items[1].target);
    try std.testing.expectEqual(135, items[2].target);
}
