//! How much of each limit of a window a view takes (ADR 0064). It is counted when somebody asks, by
//! going through the elements of the view, and nothing is kept for it.

const std = @import("std");
const stdx = @import("stdx");
const text_zig = @import("text");
const Tree = @import("tree.zig").Tree;
const Node = @import("tree.zig").Node;
const Walk = @import("tree.zig").Walk;
const none = @import("tree.zig").none;

/// Each field has the name of its limit in `Limits`.
pub const Usage = struct {
    views: u32 = 0,
    nodes: u32 = 0,
    /// Of shapes.
    blocks: u32 = 0,
    texts: u32 = 0,
    /// With the places that the last block of each text leaves free.
    glyphs: u32 = 0,
    text_parts: u32 = 0,
    keys: u32 = 0,
    scrolls: u32 = 0,
    paints: u32 = 0,
    grids: u32 = 0,
    drawings: u32 = 0,
    drawing_words: u32 = 0,

    pub const names = @typeInfo(Usage).@"struct".field_names;

    /// What the view at `slot` takes, without the views inside of it.
    pub fn of(tree: *const Tree, slot: u32) Usage {
        const nodes = tree.nodes;
        var usage: Usage = .{ .views = 1, .blocks = tree.views[slot].block_count };
        var walk: Walk = .{ .tree = tree, .root = tree.views[slot].root };
        while (walk.next()) |node| {
            // What is inside belongs to another view.
            walk.skips = nodes.items(.mounted)[node] != none;
            usage.nodes += 1;
            usage.keys += @intFromBool(nodes.items(.keys)[node] != none);
            usage.scrolls += @intFromBool(nodes.items(.scroll)[node] != none);
            usage.paints += @intFromBool(nodes.items(.paint)[node] != none);
            usage.grids += @intFromBool(nodes.items(.grid)[node] != none);
            const drawing = nodes.items(.drawing)[node];
            if (drawing != none) {
                usage.drawings += 1;
                usage.drawing_words += tree.drawings.count_of(drawing);
            }
            const text = nodes.items(.text)[node];
            if (text != none) {
                usage.texts += 1;
                usage.glyphs += tree.texts.blocks_of(text) * text_zig.glyphs_per_block;
                usage.text_parts += tree.texts.parts_of(text);
            }
        }
        return usage;
    }

    pub fn add(usage: *Usage, other: Usage) void {
        inline for (names) |name| @field(usage, name) += @field(other, name);
    }

    /// Of the tree, which is where the limits reserve it. The letters and the pictures in the
    /// graphics card are shared by every view.
    pub fn bytes(usage: Usage) u64 {
        const sizes: [names.len]u64 = comptime .{
            size_of("views"),
            node_size(),
            @import("tree.zig").shapes_per_block * size_of("shapes"),
            @sizeOf(std.meta.Elem(@FieldType(@FieldType(Tree, "texts"), "entries"))),
            @sizeOf(text_zig.Glyph),
            @sizeOf(@import("texts.zig").Text.Part),
            size_of("keyed"),
            @sizeOf(@import("scroll.zig").Entry),
            size_of("paints"),
            size_of("grids"),
            @sizeOf(std.meta.Elem(@FieldType(@FieldType(Tree, "drawings"), "entries"))),
            @sizeOf(u32),
        };
        var total: u64 = 0;
        inline for (names, sizes) |name, size| total += @field(usage, name) * size;
        return total;
    }

    fn size_of(comptime field: []const u8) u64 {
        return @sizeOf(std.meta.Elem(@FieldType(Tree, field)));
    }

    /// Its fields are kept apart, so there is nothing between them.
    fn node_size() u64 {
        var size: u64 = 0;
        for (@typeInfo(Node).@"struct".field_types) |Field| size += @sizeOf(Field);
        return size;
    }
};

pub const ViewUsage = struct {
    view: stdx.Handle,
    /// Nobody shows it now, and it leaves when its room is wanted.
    is_kept: bool,
    usage: Usage,
};

/// Every view that the tree has: the ones of the window, and then the ones that are kept.
pub const UsageWalk = struct {
    tree: *const Tree,
    /// The outermost one of those that are gone through now.
    outermost: u32,
    inside: @TypeOf(@as(*const Tree, undefined).views_inside(0)),

    pub fn of(tree: *const Tree) ?UsageWalk {
        const first = if (tree.root != none) tree.root else tree.kept_oldest;
        if (first == none) return null;
        return .{ .tree = tree, .outermost = first, .inside = tree.views_inside(first) };
    }

    pub fn next(walk: *UsageWalk) ?ViewUsage {
        const tree = walk.tree;
        const slot = walk.inside.next() orelse other: {
            const is_window = walk.outermost == tree.root;
            const after = if (is_window) tree.kept_oldest else tree.views[walk.outermost].newer;
            if (after == none) return null;
            walk.outermost = after;
            walk.inside = tree.views_inside(after);
            break :other walk.inside.next().?;
        };
        const view = &tree.views[slot];
        return .{ .view = view.handle, .is_kept = view.is_kept, .usage = .of(tree, slot) };
    }
};
