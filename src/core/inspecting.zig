//! The window as who writes the app wants to see it (ADR 0063): every element, also the ones that
//! are only a place for others, with what the view said of it and the code that made it.
//!
//! As with a reading, nothing of this is kept between frames. Every view is described again when it
//! is asked for, and it lasts until the next frame is prepared or somebody else reads the window.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Element = @import("element.zig").Element;
const Origin = stdx.Origin;
const Reading = @import("reading.zig").Reading;
const Thing = @import("reading.zig").Thing;
const Walk = @import("tree.zig").Walk;
const none = @import("tree.zig").none;

/// Only `Frame.inspect` makes one.
pub const Inspection = struct {
    reading: Reading,
    origins: []const Origin,

    /// Whether it is still in the window.
    pub fn has(inspection: *const Inspection, named: Thing) bool {
        const made = inspection.reading.frame.tree.nodes.items(.made);
        if (named.node >= made.len or named.made == std.math.maxInt(u64)) return false;
        return made[named.node] == named.made;
    }

    fn thing(inspection: *const Inspection, node: u32) ?Thing {
        if (node == none) return null;
        const made = inspection.reading.frame.tree.nodes.items(.made);
        return .{ .node = node, .made = made[node] };
    }

    /// The outermost one of a view, or null when the window does not show it.
    pub fn of_view(inspection: *const Inspection, handle: stdx.Handle) ?Thing {
        const tree = &inspection.reading.frame.tree;
        const slot = tree.find(handle) orelse return null;
        if (tree.views[slot].is_kept) return null;
        return inspection.thing(tree.views[slot].root);
    }

    /// Around everything else.
    pub fn root(inspection: *const Inspection) Thing {
        return inspection.reading.window();
    }

    /// The innermost one that is seen at a point of the window, and what floats before the rest.
    pub fn at(inspection: *const Inspection, x: f32, y: f32) ?Thing {
        const reading = &inspection.reading;
        var found: ?u32 = null;
        var found_floats = false;
        var walk: Walk = .{ .tree = &reading.frame.tree, .root = reading.window().node };
        while (walk.next()) |node| {
            const box = reading.frame.bounds_of(node);
            const is_in = x >= box.x and x < box.x + box.width and
                y >= box.y and y < box.y + box.height;
            if (!is_in or !reading.is_seen(node)) continue;
            const floats = reading.is_floating(node);
            if (found_floats and !floats) continue;
            found = node;
            found_floats = floats;
        }
        return if (found) |node| inspection.thing(node) else null;
    }

    /// The one around it, also when it is of another view.
    pub fn outer(inspection: *const Inspection, named: Thing) ?Thing {
        return inspection.thing(inspection.reading.frame.tree.nodes.items(.parent)[named.node]);
    }

    pub fn first_inside(inspection: *const Inspection, named: Thing) ?Thing {
        const nodes = inspection.reading.frame.tree.nodes;
        return inspection.thing(nodes.items(.first_child)[named.node]);
    }

    pub fn next(inspection: *const Inspection, named: Thing) ?Thing {
        const nodes = inspection.reading.frame.tree.nodes;
        // Of the first one of a view, the others are not beside it but around it.
        if (inspection.is_first_of_view(named)) return null;
        return inspection.thing(nodes.items(.next_sibling)[named.node]);
    }

    pub fn previous(inspection: *const Inspection, named: Thing) ?Thing {
        const around = inspection.outer(named) orelse return null;
        var before: ?Thing = null;
        var beside = inspection.first_inside(around);
        while (beside) |one| : (beside = inspection.next(one)) {
            if (one.node == named.node) return before;
            before = one;
        }
        return null;
    }

    /// Whether everything that its view describes is inside of it.
    pub fn is_first_of_view(inspection: *const Inspection, named: Thing) bool {
        const tree = &inspection.reading.frame.tree;
        const owner = tree.nodes.items(.owner)[named.node];
        return tree.views[owner].root == named.node;
    }

    /// The view that describes it.
    pub fn view(inspection: *const Inspection, named: Thing) stdx.Handle {
        const tree = &inspection.reading.frame.tree;
        return tree.views[tree.nodes.items(.owner)[named.node]].handle;
    }

    /// In the window, also what is cut or scrolled away.
    pub fn bounds(inspection: *const Inspection, named: Thing) scene.Rect {
        return inspection.reading.frame.bounds_of(named.node);
    }

    /// As its view said it, after what its place changed. Null when the view said something else
    /// this time, which only one that looks at the clock or the like does.
    pub fn element(inspection: *const Inspection, named: Thing) ?*const Element {
        return inspection.reading.element(named.node);
    }

    pub fn origin(inspection: *const Inspection, named: Thing) Origin {
        const index = inspection.reading.index_of(named.node);
        return if (index == none) .unknown else inspection.origins[index];
    }
};
