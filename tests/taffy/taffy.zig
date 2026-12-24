//! taffy CASES LEFT_OUT EXACT [--ledger FILE]
//!
//! Lays out the flexbox cases of Taffy and compares the boxes with the ones that Chrome gave.
//! `zig build taffy-cases` writes the first two files. LEFT_OUT has the names of the cases that
//! use something that the engine does not have.
//!
//! Chrome's numbers are rounded to whole pixels. They say all only when every number was whole. For
//! the other cases, EXACT has what Firefox gave without rounding, and both have to agree with us.

const std = @import("std");
const format = @import("taffy_format");
const layout = @import("layout");
const ledger = @import("ledger");

/// How many cases Taffy has, and which ones. If one is neither run nor left out, this notices.
const names_count = 2848;
const names_digest = 0x9a1d4ef13873e191;
/// Only goes up. The list of what is left out is for missing features, never for wrong results.
const run_count = 910;
/// Only goes down. These are the cases where Firefox and Chrome do not agree: see ADR 0011.
const differing_count = 2;

const nodes_max = 32;
const file_size_max = 1 << 20;
/// Stands for the window of the browser. It only has to be larger than every case.
const window: layout.Size = .{ .width = 4096, .height = 4096 };

/// Firefox keeps positions in sixtieths of a pixel and Chrome in 64ths. The difference adds up from
/// box to box.
const precision = 0.05;

const Failures = struct {
    count: u32 = 0,

    fn add(failures: *Failures, comptime text: []const u8, arguments: anytype) void {
        failures.count += 1;
        std.debug.print(text ++ "\n", arguments);
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 4 and arguments.len != 6) return error.WrongArguments;
    const cases = try read([]const format.Case, init, arguments[1]);
    const groups = try read([]const format.Group, init, arguments[2]);
    const exacts = try read([]const format.Exact, init, arguments[3]);

    var failures: Failures = .{};
    try check_names(arena, cases, groups, &failures);
    check_exacts(cases, exacts, &failures);
    for (cases) |case| {
        const before = failures.count;
        var tree = try Tree.init(case);
        try check_rects(arena, case, exact_of(exacts, case), &tree, &failures);
        try check_incremental(arena, case, &tree, &failures);
        if (failures.count > before) std.debug.print("FAIL {s}\n", .{case.name});
    }
    if (failures.count > 0) {
        std.debug.print("{d} differences\n", .{failures.count});
        return error.CasesDiffer;
    }
    if (arguments.len == 4) return;
    if (!std.mem.eql(u8, arguments[4], "--ledger")) return error.WrongArguments;
    try ledger.write(init.io, arguments[5], &.{"layout.taffy"});
}

fn read(comptime Contents: type, init: std.process.Init, path: []const u8) !Contents {
    const arena = init.arena.allocator();
    const limit: std.Io.Limit = .limited(file_size_max);
    const cwd = std.Io.Dir.cwd();
    const text = try cwd.readFileAllocOptions(init.io, path, arena, limit, .of(u8), 0);
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(Contents, .{
        .gpa = arena,
        .arena = arena,
        .source = text,
        .diagnostics = &diagnostics,
    });
}

/// Every case of Taffy is run or left out, once.
fn check_names(
    arena: std.mem.Allocator,
    cases: []const format.Case,
    groups: []const format.Group,
    failures: *Failures,
) !void {
    var names: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (cases) |case| {
        const variants = format.variants_of(case.boxes);
        try add_names(arena, &names, case.name, variants, failures);
    }
    const found = names.count();
    if (found != run_count) failures.add("{d} cases run, not {d}", .{ found, run_count });
    for (groups) |group| {
        for (group.names) |name| try add_names(arena, &names, name, group.variants, failures);
    }
    const count = names.count();
    if (count != names_count) failures.add("{d} cases, not {d}", .{ count, names_count });
    const digest = format.digest_of(names.keys());
    if (digest != names_digest) failures.add("the names changed: 0x{x}", .{digest});
}

fn add_names(
    arena: std.mem.Allocator,
    names: *std.StringArrayHashMapUnmanaged(void),
    fixture: []const u8,
    variants: format.Variants,
    failures: *Failures,
) !void {
    for (format.suffixes.get(variants)) |suffix| {
        const name = try std.fmt.allocPrint(arena, "{s}__{s}", .{ fixture, suffix });
        const entry = try names.getOrPut(arena, name);
        if (entry.found_existing) failures.add("{s} is twice", .{name});
    }
}

/// Every exact result belongs to one case, and only a few may contradict Chrome.
fn check_exacts(
    cases: []const format.Case,
    exacts: []const format.Exact,
    failures: *Failures,
) void {
    var differing: usize = 0;
    for (exacts, 0..) |exact, index| {
        for (exacts[0..index]) |other| {
            if (other.boxes != exact.boxes or !std.mem.eql(u8, other.name, exact.name)) continue;
            failures.add("{s} has two exact results", .{exact.name});
        }
        const owner = for (cases) |case| {
            if (case.boxes == exact.boxes and std.mem.eql(u8, case.name, exact.name)) break case;
        } else {
            failures.add("{s} has an exact result and no case", .{exact.name});
            continue;
        };
        if (owner.nodes.len != exact.rects.len) failures.add("{s}: boxes missing", .{exact.name});
        if (!exact.differs_from_chrome) continue;
        differing += format.suffixes.get(format.variants_of(exact.boxes)).len;
    }
    if (differing != differing_count) {
        failures.add("{d} cases contradict Chrome, not {d}", .{ differing, differing_count });
    }
}

fn exact_of(exacts: []const format.Exact, case: format.Case) ?format.Exact {
    return for (exacts) |exact| {
        if (exact.boxes == case.boxes and std.mem.eql(u8, exact.name, case.name)) break exact;
    } else null;
}

/// The boxes of a case below one or two that stand for the page.
const Tree = struct {
    parent: [nodes_max]u32 = @splat(layout.none),
    first_child: [nodes_max]u32 = @splat(layout.none),
    next_sibling: [nodes_max]u32 = @splat(layout.none),
    style: [nodes_max]layout.PackedStyle = undefined,
    count: u32 = 0,
    /// The index of the first box of the case.
    first: u32 = 0,

    fn init(case: format.Case) !Tree {
        var tree: Tree = .{};
        try tree.add(null, style_of(.{ .rect = @splat(0) }));
        if (case.viewport_width) |width| {
            try tree.add(0, style_of(.{
                .position = .absolute,
                .width = .{ .points = width },
                .align_items = .start,
                .rect = @splat(0),
            }));
        }
        tree.first = tree.count;
        for (case.nodes, 0..) |node, index| {
            if ((node.parent == null) != (index == 0)) return error.WrongParent;
            const parent = if (node.parent) |parent| tree.first + parent else tree.first - 1;
            var style = style_of(node);
            // The page puts the first box at its corner, as wide as it wants.
            if (index == 0 and case.viewport_width == null) style.position = .absolute;
            try tree.add(parent, style);
        }
        return tree;
    }

    fn add(tree: *Tree, parent: ?u32, style: layout.Style) !void {
        if (tree.count == nodes_max) return error.TooManyBoxes;
        const node = tree.count;
        tree.count += 1;
        tree.style[node] = .from(&style);
        const above = parent orelse return;
        if (above >= node) return error.WrongParent;
        tree.parent[node] = above;
        var link = &tree.first_child[above];
        while (link.* != layout.none) link = &tree.next_sibling[link.*];
        link.* = node;
    }

    fn links(tree: *const Tree) layout.Tree {
        return .{
            .parent = tree.parent[0..tree.count],
            .first_child = tree.first_child[0..tree.count],
            .next_sibling = tree.next_sibling[0..tree.count],
            .style = tree.style[0..tree.count],
            .leaves = .{
                .context = tree,
                .widths = &nothing_known,
                .height = &no_height,
                .baseline = &baseline_of,
            },
        };
    }

    fn nothing_known(_: *const anyopaque, _: u32) ?layout.Range {
        return null;
    }

    fn no_height(_: *const anyopaque, _: u32, _: f32) ?f32 {
        return null;
    }

    /// Only texts have a content, and in their font a letter stands at four fifths of its size.
    fn baseline_of(context: *const anyopaque, node: u32, _: f32) ?f32 {
        const tree: *const Tree = @ptrCast(@alignCast(context));
        const height = tree.style[node].content.height;
        return if (height == 0) null else 0.8 * height;
    }

    fn restyle(
        tree: *Tree,
        engine: *layout.Engine,
        node: u32,
        style: *const layout.PackedStyle,
    ) void {
        const before = tree.style[node];
        tree.style[node] = style.*;
        engine.mark_style(tree.links(), node, &before);
        engine.compute(tree.links(), 0, window);
    }
};

/// Names every field on purpose: the defaults of `Style` are not the ones of CSS, and a case must
/// not depend on them.
fn style_of(node: format.Node) layout.Style {
    const margins = node.margin;
    return .{
        .direction = same_name(layout.Direction, node.direction),
        .reverse = node.reverse,
        .width = length_of(node.width),
        .height = length_of(node.height),
        .min_width = length_of(node.min_width),
        .min_height = length_of(node.min_height),
        .max_width = length_of(node.max_width),
        .max_height = length_of(node.max_height),
        .aspect = node.aspect,
        .grow = node.grow,
        .shrink = node.shrink,
        .basis = length_of(node.basis),
        .padding = edges_of(node.padding),
        .margin = edges_of(.{
            points_of(margins[0]), points_of(margins[1]),
            points_of(margins[2]), points_of(margins[3]),
        }),
        .margin_auto = .{
            .left = margins[0] == .auto,
            .top = margins[1] == .auto,
            .right = margins[2] == .auto,
            .bottom = margins[3] == .auto,
        },
        .gap = node.gap,
        .row_gap = node.row_gap,
        .wrap = node.wrap,
        .wrap_reverse = node.wrap_reverse,
        .justify_content = same_name(layout.Justify, node.justify_content),
        .align_items = same_name(layout.Align, node.align_items),
        .align_self = if (node.align_self) |mode| same_name(layout.Align, mode) else null,
        .align_content = same_name(layout.AlignContent, node.align_content),
        .position = same_name(layout.Position, node.position),
        .inset = .{
            .left = length_of(node.inset[0]),
            .top = length_of(node.inset[1]),
            .right = length_of(node.inset[2]),
            .bottom = length_of(node.inset[3]),
        },
        .content = .{ .width = node.content[0], .height = node.content[1] },
    };
}

fn same_name(comptime Enum: type, value: anytype) Enum {
    return switch (value) {
        inline else => |tag| @field(Enum, @tagName(tag)),
    };
}

fn length_of(length: format.Length) layout.Length {
    return switch (length) {
        .auto => .auto,
        .points => |points| .{ .points = points },
        .percent => |percent| .{ .percent = percent },
    };
}

/// The number of a margin. An automatic one has none: it goes in `margin_auto`.
fn points_of(length: format.Length) f32 {
    return switch (length) {
        .auto => 0,
        .points => |points| points,
        .percent => unreachable,
    };
}

fn edges_of(edges: [4]f32) layout.Edges {
    return .{ .left = edges[0], .top = edges[1], .right = edges[2], .bottom = edges[3] };
}

/// Left, top, right and bottom.
const Corners = [4]f32;

fn check_rects(
    arena: std.mem.Allocator,
    case: format.Case,
    exact: ?format.Exact,
    tree: *const Tree,
    failures: *Failures,
) !void {
    var engine: layout.Engine = try .init(arena, tree.count);
    defer engine.deinit(arena);
    engine.compute(tree.links(), 0, window);
    const rects = engine.rects[tree.first..];
    const in_chrome = try arena.alloc([4]f32, case.nodes.len);
    for (in_chrome, case.nodes) |*rect, node| rect.* = node.rect;
    const firefox = exact orelse {
        // Whole numbers stay as they are, so here rounding explains nothing.
        if (differing_box(case.nodes, in_chrome, rects, precision)) |index| {
            report(case.name, "Chrome", index, in_chrome, rects, failures);
        }
        return;
    };
    if (firefox.rects.len != case.nodes.len) return;
    if (differing_box(case.nodes, firefox.rects, rects, precision)) |index| {
        report(case.name, "Firefox", index, firefox.rects, rects, failures);
    }
    const tolerance: f32 = if (case.rounded) rounding + precision else precision;
    const differing = differing_box(case.nodes, in_chrome, rects, tolerance);
    if (firefox.differs_from_chrome) {
        if (differing == null) failures.add("{s} is like Chrome now", .{case.name});
    } else if (differing) |index| {
        report(case.name, "Chrome", index, in_chrome, rects, failures);
    }
}

fn report(
    name: []const u8,
    browser: []const u8,
    index: usize,
    expected: []const [4]f32,
    found: []const layout.Rect,
    failures: *Failures,
) void {
    const ours = numbers_of(found[index]);
    const theirs = expected[index];
    const text = "{s}, box {d}: {s} gives {any}, and we {any}";
    failures.add(text, .{ name, index, browser, theirs, ours });
}

/// Taffy rounds the distance of each edge to the corner of the page, and gives the differences. So
/// after adding them up again, an edge is at most half a pixel away from where it was. Comparing
/// sizes instead would have to allow a whole pixel.
const rounding = 0.5;

/// The first box with an edge further away than `tolerance` from where it should be in the page.
fn differing_box(
    nodes: []const format.Node,
    expected: []const [4]f32,
    found: []const layout.Rect,
    tolerance: f32,
) ?usize {
    var expected_corners: [nodes_max]Corners = undefined;
    var found_corners: [nodes_max]Corners = undefined;
    for (nodes, expected, found, 0..) |node, theirs, ours, index| {
        const origin: Corners = @splat(0);
        const their_parent = if (node.parent) |parent| expected_corners[parent] else origin;
        const our_parent = if (node.parent) |parent| found_corners[parent] else origin;
        expected_corners[index] = corners_of(their_parent, theirs);
        found_corners[index] = corners_of(our_parent, numbers_of(ours));
        for (expected_corners[index], found_corners[index]) |one, other| {
            if (@abs(one - other) > tolerance) return index;
        }
    }
    return null;
}

fn numbers_of(rect: layout.Rect) [4]f32 {
    return .{ rect.x, rect.y, rect.width, rect.height };
}

fn corners_of(parent: Corners, rect: [4]f32) Corners {
    const left = parent[0] + rect[0];
    const top = parent[1] + rect[1];
    return .{ left, top, left + rect[2], top + rect[3] };
}

/// Changes each box in several ways, and back. After every step, an engine that has seen it all
/// gives the same bits as a new one.
fn check_incremental(
    arena: std.mem.Allocator,
    case: format.Case,
    tree: *Tree,
    failures: *Failures,
) !void {
    var engine: layout.Engine = try .init(arena, tree.count);
    defer engine.deinit(arena);
    engine.compute(tree.links(), 0, window);
    for (0..tree.count) |index| {
        const node: u32 = @intCast(index);
        const before = tree.style[node];
        for (std.enums.values(Change)) |change| {
            const after: layout.PackedStyle = .from(&change.apply(before.unpack()));
            for ([_]*const layout.PackedStyle{ &after, &before }) |style| {
                tree.restyle(&engine, node, style);
                if (try is_like_new(arena, tree, &engine)) continue;
                failures.add("{s}, box {d}: {t} gives another result than starting again", .{
                    case.name, index, change,
                });
            }
        }
    }
}

const Change = enum {
    direction,
    reverse,
    wrap,
    wrap_reverse,
    aspect,
    width,
    height,
    basis,
    grow,
    shrink,
    minimum,
    maximum,
    padding,
    margin,
    gap,
    alignment,
    position,
    content,

    /// Something else than what the box has, whatever that is.
    fn apply(change: Change, before: layout.Style) layout.Style {
        var style = before;
        switch (change) {
            .direction => style.direction = if (before.direction == .row) .column else .row,
            .reverse => style.reverse = !before.reverse,
            .wrap => style.wrap = !before.wrap,
            .wrap_reverse => style.wrap_reverse = !before.wrap_reverse,
            .aspect => style.aspect = if (before.aspect == 0) 2 else 0,
            .width => style.width = other_length(before.width),
            .height => style.height = other_length(before.height),
            .basis => style.basis = other_length(before.basis),
            .grow => style.grow += 1,
            .shrink => style.shrink = if (before.shrink == 0) 1 else 0,
            .minimum => {
                style.min_width = other_length(before.min_width);
                style.min_height = other_length(before.min_height);
            },
            .maximum => {
                style.max_width = other_length(before.max_width);
                style.max_height = other_length(before.max_height);
            },
            .padding => style.padding.left += 3,
            .margin => style.margin.top += 7,
            .gap => style.gap += 5,
            .alignment => style.align_items = switch (before.align_items) {
                .end => .stretch,
                .stretch => .baseline,
                else => .end,
            },
            .position => style.position = if (before.position == .flow) .absolute else .flow,
            .content => style.content = .{
                .width = before.content.width + 13,
                .height = before.content.height + 9,
            },
        }
        return style;
    }
};

fn other_length(length: layout.Length) layout.Length {
    return switch (length) {
        .auto => .{ .points = 37 },
        .points => .auto,
        .percent => |percent| .{ .percent = percent / 2 + 1 },
    };
}

fn is_like_new(arena: std.mem.Allocator, tree: *const Tree, engine: *const layout.Engine) !bool {
    var fresh: layout.Engine = try .init(arena, tree.count);
    defer fresh.deinit(arena);
    fresh.compute(tree.links(), 0, window);
    const expected = std.mem.sliceAsBytes(fresh.rects);
    return std.mem.eql(u8, expected, std.mem.sliceAsBytes(engine.rects));
}

test "taffy: an edge is compared where it is in the page" {
    const nodes = [_]format.Node{
        .{ .rect = .{ 1, 1, 50, 50 } },
        .{ .parent = 0, .rect = .{ 10, 0, 20, 5 } },
    };
    const expected = [_][4]f32{ nodes[0].rect, nodes[1].rect };
    var found = [_]layout.Rect{
        .{ .x = 1, .y = 1, .width = 50, .height = 50 },
        .{ .x = 10, .y = 0, .width = 20, .height = 5 },
    };
    try std.testing.expectEqual(null, differing_box(&nodes, &expected, &found, 0));
    // Moves the box to the left and the one inside to the right: in the page it stays.
    found[0].x -= 0.25;
    found[0].width += 0.25;
    found[1].x += 0.25;
    try std.testing.expectEqual(0, differing_box(&nodes, &expected, &found, 0.125));
    try std.testing.expectEqual(null, differing_box(&nodes, &expected, &found, 0.25));
    found[1].height += 0.5;
    try std.testing.expectEqual(1, differing_box(&nodes, &expected, &found, 0.25));
}

test "taffy: the defaults of a case are the ones of CSS" {
    const style = style_of(.{ .rect = @splat(0) });
    try std.testing.expectEqual(layout.Direction.row, style.direction);
    try std.testing.expectEqual(layout.Style{ .direction = .row }, style);
}

test "taffy: every change changes something" {
    for ([_]layout.Style{ .{}, style_of(.{ .rect = @splat(0) }) }) |before| {
        for (std.enums.values(Change)) |change| {
            try std.testing.expect(!std.meta.eql(before, change.apply(before)));
        }
    }
}
