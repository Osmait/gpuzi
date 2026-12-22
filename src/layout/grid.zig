//! The rows and columns of a grid: which cells each item takes, and how large each track is. The
//! rules are sections 8.5 and 12 of CSS Grid Layout. It knows no rectangles: the engine places the
//! items with what comes out of here.

const std = @import("std");
const stdx = @import("stdx");
const Item = @import("flex.zig").Item;
const style = @import("style.zig");
const Tree = @import("tree.zig").Tree;
const none = @import("tree.zig").none;
const assert = stdx.assert;

/// Columns in one grid, and rows that say their size.
pub const tracks_max = 16;
/// Rows in one grid. What does not fit goes to the last ones, over what is there. A list this long
/// should describe only what is seen.
pub const rows_max = 1_024;
/// The rows that an item can ask for by number, which is all that `Cells` can say.
const rows_named_max = 256;

/// How wide a column is, or how tall a row.
pub const Track = union(enum) {
    /// As large as what is in it.
    auto,
    points: f32,
    /// A share of what the others leave, as `fr` of CSS. No smaller than what is in it, unless that
    /// says a minimum of 0 points.
    share: f32,
};

/// What an app writes. The slices are copied.
pub const Template = struct {
    /// None is one that is `auto`.
    columns: []const Track = &.{},
    rows: []const Track = &.{},
    /// Of the rows after those.
    other_rows: Track = .auto,
};

/// As it is kept between frames.
pub const Grid = struct {
    columns: [tracks_max]Track,
    rows: [tracks_max]Track,
    other_rows: Track,
    columns_count: u8,
    rows_count: u8,

    pub fn from(template: Template) Grid {
        assert(template.columns.len <= tracks_max);
        assert(template.rows.len <= tracks_max);
        var grid: Grid = .{
            .columns = @splat(.auto),
            .rows = @splat(template.other_rows),
            .other_rows = template.other_rows,
            .columns_count = @intCast(template.columns.len),
            .rows_count = @intCast(template.rows.len),
        };
        @memcpy(grid.columns[0..template.columns.len], template.columns);
        @memcpy(grid.rows[0..template.rows.len], template.rows);
        return grid;
    }

    /// Whether every number is one that a size can have.
    pub fn is_right(grid: *const Grid) bool {
        for (grid.columns ++ grid.rows ++ [_]Track{grid.other_rows}) |each| switch (each) {
            .auto => {},
            .points, .share => |number| if (!std.math.isFinite(number) or number < 0) return false,
        };
        return true;
    }

    pub fn track(grid: *const Grid, axis: style.Axis, index: usize) Track {
        if (index >= tracks_max) return grid.other_rows;
        return if (axis == .horizontal) grid.columns[index] else grid.rows[index];
    }
};

/// The part of the grid that an item takes.
pub const Cell = packed struct(u29) {
    column: u5 = 0,
    columns: u5 = 1,
    row: u11 = 0,
    rows: u5 = 1,
    _: u3 = 0,

    pub fn first(cell: Cell, axis: style.Axis) u32 {
        return if (axis == .horizontal) cell.column else cell.row;
    }

    pub fn span(cell: Cell, axis: style.Axis) u32 {
        return if (axis == .horizontal) cell.columns else cell.rows;
    }

    fn mask(cell: Cell) u16 {
        const bits = (@as(u32, 1) << cell.columns) - 1;
        return @intCast(bits << cell.column);
    }
};

pub const Extent = struct { columns: u32, rows: u32 };

/// Gives each item its cell. First those that say their row, and then the others in order, each one
/// after the one before.
pub const Placer = struct {
    tree: Tree,
    items: []Item,
    /// One bit for each column. Only the first `known` rows have been written.
    occupied: []u16,
    known: u32 = 0,
    extent: Extent = .{ .columns = 1, .rows = 0 },

    pub fn run(placer: *Placer, node: u32, grid: *const Grid) Extent {
        const tree = placer.tree;
        placer.extent = .{ .columns = @max(grid.columns_count, 1), .rows = grid.rows_count };
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            const wanted = tree.style_of(child);
            const cell = &placer.items[child].rest.cell;
            const column: u32 = @min(wanted.column.at orelse 0, tracks_max - 1);
            const row: u32 = wanted.row.at orelse 0;
            cell.* = .{
                .column = @intCast(column),
                .columns = @intCast(std.math.clamp(wanted.column.span, 1, tracks_max - column)),
                .row = @intCast(row),
                .rows = @intCast(std.math.clamp(wanted.row.span, 1, tracks_max)),
            };
            const end = @as(u32, cell.column) + cell.columns;
            placer.extent.columns = @max(placer.extent.columns, end);
            if (wanted.row.at != null and wanted.column.at != null) placer.take(cell.*);
        }
        placer.place_in_rows(node);
        placer.place_the_rest(node);
        return placer.extent;
    }

    fn place_in_rows(placer: *Placer, node: u32) void {
        const tree = placer.tree;
        var after: [rows_named_max]u32 = @splat(0);
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            const wanted = tree.style_of(child);
            if (wanted.row.at == null or wanted.column.at != null) continue;
            const cell = &placer.items[child].rest.cell;
            // It may need columns that nobody said.
            const last = tracks_max - @as(u32, cell.columns);
            var column: u32 = @min(after[cell.row], last);
            while (true) : (column += 1) {
                cell.column = @intCast(column);
                if (column == last or placer.is_free(cell.*)) break;
            }
            after[cell.row] = column + cell.columns;
            const end = column + cell.columns;
            placer.extent.columns = @max(placer.extent.columns, end);
            placer.take(cell.*);
        }
    }

    fn place_the_rest(placer: *Placer, node: u32) void {
        const tree = placer.tree;
        var row: u32 = 0;
        var column: u32 = 0;
        var child = tree.first_in_flow(node);
        while (child != none) : (child = tree.next_in_flow(child)) {
            const wanted = tree.style_of(child);
            if (wanted.row.at != null) continue;
            const cell = &placer.items[child].rest.cell;
            const is_fixed = wanted.column.at != null;
            if (is_fixed) {
                if (cell.column < column) row += 1;
                column = cell.column;
            }
            const last = rows_max - @as(u32, cell.rows);
            while (true) {
                if (column + cell.columns > placer.extent.columns) {
                    column = 0;
                    row += 1;
                }
                row = @min(row, last);
                cell.column = @intCast(column);
                cell.row = @intCast(row);
                if (row == last or placer.is_free(cell.*)) break;
                if (is_fixed) row += 1 else column += 1;
            }
            placer.take(cell.*);
        }
    }

    fn is_free(placer: *Placer, cell: Cell) bool {
        const end = @min(@as(u32, cell.row) + cell.rows, placer.known);
        if (cell.row >= end) return true;
        for (placer.occupied[cell.row..end]) |columns| if (columns & cell.mask() != 0) return false;
        return true;
    }

    fn take(placer: *Placer, cell: Cell) void {
        const end = @as(u32, cell.row) + cell.rows;
        assert(end <= rows_max);
        if (end > placer.known) {
            @memset(placer.occupied[placer.known..end], 0);
            placer.known = end;
        }
        for (placer.occupied[cell.row..end]) |*columns| columns.* |= cell.mask();
        placer.extent.rows = @max(placer.extent.rows, end);
    }
};

/// One column or row while its size is worked out.
pub const Lane = struct {
    kind: enum { points, auto, share } = .auto,
    /// How large it is so far, and how large it wants to be.
    base: f32 = 0,
    limit: f32 = infinite,
    share: f32 = 0,
    /// What the items of one step ask for. Below zero when none of them is here.
    planned: f32 = 0,
    /// For `fill`: how much more it takes, and how much it took.
    room: f32 = 0,
    extra: f32 = 0,
    /// Its limit was nobody's until this step, so it can still go up.
    is_open: bool = false,
    is_frozen: bool = false,
    /// Where it starts, once all of them have their size.
    at: f32 = 0,

    pub fn from(track: Track) Lane {
        return switch (track) {
            .auto => .{ .kind = .auto },
            .points => |points| .{
                .kind = .points,
                .base = style.bounded(points),
                .limit = style.bounded(points),
            },
            .share => |share| .{ .kind = .share, .share = style.bounded(share) },
        };
    }
};

const infinite = std.math.inf(f32);

comptime {
    // With one for each row that a grid can have, and nobody else keeps them.
    assert(@sizeOf(Lane) == 32);
}

/// The room for the tracks: a length, or as little or as much as what is in them asks for.
pub const Room = union(enum) { least, most, points: f32 };

/// Works out how large each lane is. What each item needs is in its `Item`: `base` is what it
/// cannot do without, and `limits` goes from its narrowest content to its widest.
pub const Sizing = struct {
    tree: Tree,
    items: []const Item,
    lanes: []Lane,
    first: u32,
    axis: style.Axis,
    gap: f32,
    room: Room,
    /// What is left goes to the lanes that are `auto`.
    stretches: bool = false,

    pub fn run(sizing: Sizing) void {
        var longest: u32 = 1;
        var child = sizing.first;
        while (child != none) : (child = sizing.tree.next_in_flow(child)) {
            const lanes = sizing.lanes_of(child);
            longest = @max(longest, @as(u32, @intCast(lanes.len)));
            if (lanes.len > 1 or lanes[0].kind != .auto) continue;
            const item = &sizing.items[child];
            lanes[0].base = @max(lanes[0].base, item.base);
            const known = if (lanes[0].limit == infinite) 0 else lanes[0].limit;
            lanes[0].limit = @max(known, item.limits.max);
        }
        sizing.raise_limits();
        var span: u32 = 2;
        while (span <= longest) : (span += 1) sizing.fit_items(span);
        var has_share = false;
        for (sizing.lanes) |lane| has_share = has_share or lane.kind == .share;
        if (has_share) sizing.fit_items(null);
        for (sizing.lanes) |*lane| if (lane.limit == infinite) {
            lane.limit = lane.base;
        };
        sizing.maximize();
        if (has_share) sizing.expand();
        if (sizing.stretches) sizing.stretch();
        for (sizing.lanes) |*lane| lane.base = @min(lane.base, style.extent_max);
    }

    /// With the space between them.
    pub fn length(sizing: Sizing) f32 {
        return @min(sum_of(sizing.lanes) + gaps(sizing.lanes.len, sizing.gap), style.extent_max);
    }

    fn lanes_of(sizing: Sizing, child: u32) []Lane {
        const cell = sizing.items[child].rest.cell;
        return sizing.lanes[cell.first(sizing.axis)..][0..cell.span(sizing.axis)];
    }

    fn raise_limits(sizing: Sizing) void {
        for (sizing.lanes) |*lane| lane.limit = @max(lane.limit, lane.base);
    }

    const Step = enum { least, most, limit_least, limit_most };

    /// Items that take several lanes. `span` is how many, or null for the ones that cross a share,
    /// which are looked at together and only make the shares larger.
    fn fit_items(sizing: Sizing, span: ?u32) void {
        sizing.fit_step(span, .least);
        // The specification asks for this step in more places. Browsers skip it for rows and for
        // the items that cross a share.
        const is_wide = sizing.room == .most and sizing.axis == .horizontal;
        if (is_wide and span != null) sizing.fit_step(span, .most);
        sizing.raise_limits();
        if (span == null) return;
        sizing.fit_step(span, .limit_least);
        sizing.fit_step(span, .limit_most);
        for (sizing.lanes) |*lane| lane.is_open = false;
    }

    fn fit_step(sizing: Sizing, span: ?u32, step: Step) void {
        for (sizing.lanes) |*lane| lane.planned = -1;
        var child = sizing.first;
        while (child != none) : (child = sizing.tree.next_in_flow(child)) {
            const lanes = sizing.lanes_of(child);
            if (span) |wanted| if (lanes.len != wanted) continue;
            if (crosses_share(lanes) != (span == null)) continue;
            const item = &sizing.items[child];
            const needed = switch (step) {
                .least => item.base,
                .limit_least => item.limits.min,
                .most, .limit_most => item.limits.max,
            };
            plan(lanes, needed - gaps(lanes.len, sizing.gap), step);
        }
        for (sizing.lanes) |*lane| {
            if (lane.planned < 0) continue;
            switch (step) {
                .least, .most => lane.base += lane.planned,
                .limit_least, .limit_most => {
                    if (lane.limit == infinite) {
                        lane.limit = lane.base;
                        lane.is_open = step == .limit_least;
                    }
                    lane.limit += lane.planned;
                },
            }
        }
    }

    /// What is left after what is said goes first to those that want more, and then to all.
    fn maximize(sizing: Sizing) void {
        switch (sizing.room) {
            .least => {},
            .most => for (sizing.lanes) |*lane| {
                lane.base = lane.limit;
            },
            .points => |points| {
                const free = points - sizing.length();
                if (free <= 0) return;
                for (sizing.lanes) |*lane| lane.room = lane.limit - lane.base;
                _ = fill(sizing.lanes, free);
                for (sizing.lanes) |*lane| lane.base += lane.extra;
            },
        }
    }

    fn expand(sizing: Sizing) void {
        var share: f32 = 0;
        switch (sizing.room) {
            .least => return,
            .points => |points| {
                share = one_share(sizing.lanes, points - gaps(sizing.lanes.len, sizing.gap));
            },
            .most => {
                for (sizing.lanes) |lane| {
                    if (lane.kind == .share) share = @max(share, lane.base / @max(lane.share, 1));
                }
                var child = sizing.first;
                while (child != none) : (child = sizing.tree.next_in_flow(child)) {
                    const lanes = sizing.lanes_of(child);
                    if (!crosses_share(lanes)) continue;
                    const needed = sizing.items[child].limits.max - gaps(lanes.len, sizing.gap);
                    share = @max(share, one_share(lanes, needed));
                }
            },
        }
        for (sizing.lanes) |*lane| {
            if (lane.kind == .share) lane.base = @max(lane.base, share * lane.share);
        }
    }

    fn stretch(sizing: Sizing) void {
        const points = switch (sizing.room) {
            .least, .most => return,
            .points => |points| points,
        };
        const free = points - sizing.length();
        var count: f32 = 0;
        for (sizing.lanes) |lane| count += @floatFromInt(@intFromBool(lane.kind == .auto));
        if (free <= 0 or count == 0) return;
        for (sizing.lanes) |*lane| {
            if (lane.kind == .auto) lane.base += free / count;
        }
    }
};

pub fn crosses_share(lanes: []const Lane) bool {
    for (lanes) |lane| if (lane.kind == .share) return true;
    return false;
}

fn gaps(count: usize, gap: f32) f32 {
    return if (count == 0) 0 else gap * @as(f32, @floatFromInt(count - 1));
}

fn sum_of(lanes: []const Lane) f32 {
    var sum: f32 = 0;
    for (lanes) |lane| sum += lane.base;
    return sum;
}

/// Shares among the lanes of one item what they still lack for it. An item does not add to what
/// others ask for: each lane keeps the largest.
fn plan(lanes: []Lane, needed: f32, step: Sizing.Step) void {
    const is_limit = step == .limit_least or step == .limit_most;
    const kind: @FieldType(Lane, "kind") = if (crosses_share(lanes)) .share else .auto;
    var left = needed;
    var shares: f32 = 0;
    var count: f32 = 0;
    for (lanes) |*lane| {
        left -= if (is_limit and lane.limit != infinite) lane.limit else lane.base;
        lane.extra = 0;
        lane.room = 0;
        if (lane.kind != kind) continue;
        shares += lane.share;
        count += 1;
        if (is_limit) {
            if (lane.limit == infinite or lane.is_open) lane.room = infinite;
        } else lane.room = lane.limit - lane.base;
    }
    if (count == 0) return;
    left = @max(left, 0);
    if (shares == 0) left = fill(lanes, left);
    for (lanes) |*lane| {
        if (lane.kind != kind) continue;
        const more = if (shares > 0) left * (lane.share / shares) else left / count;
        lane.planned = @max(lane.planned, lane.extra + more);
    }
}

/// The same for each lane, until it has no more room. Returns what nobody took.
fn fill(lanes: []Lane, whole: f32) f32 {
    var left = whole;
    for (lanes) |*lane| lane.extra = 0;
    // Each turn but the last one fills some lane.
    for (0..lanes.len + 1) |_| {
        var count: f32 = 0;
        for (lanes) |lane| count += @floatFromInt(@intFromBool(lane.extra < lane.room));
        if (count == 0 or left <= 0) return @max(left, 0);
        const each = left / count;
        var filled = false;
        for (lanes) |*lane| {
            if (lane.extra >= lane.room or lane.room - lane.extra > each) continue;
            left -= lane.room - lane.extra;
            lane.extra = lane.room;
            filled = true;
        }
        if (filled) continue;
        for (lanes) |*lane| {
            if (lane.extra < lane.room) lane.extra += each;
        }
        return 0;
    }
    unreachable;
}

/// How long a share of 1 is when these lanes fill `length`. A lane whose content is larger than its
/// share keeps its size, and the others have what is left.
fn one_share(lanes: []Lane, length: f32) f32 {
    for (lanes) |*lane| lane.is_frozen = lane.kind != .share;
    for (0..lanes.len + 1) |_| {
        var left = length;
        var shares: f32 = 0;
        for (lanes) |lane| {
            if (lane.is_frozen) left -= lane.base else shares += lane.share;
        }
        if (shares == 0) return 0;
        const share = left / @max(shares, 1);
        var froze = false;
        for (lanes) |*lane| {
            if (lane.is_frozen or share * lane.share >= lane.base) continue;
            lane.is_frozen = true;
            froze = true;
        }
        if (!froze) return @max(share, 0);
    }
    unreachable;
}
