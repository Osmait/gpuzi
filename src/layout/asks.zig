//! What a box asks from the ones inside of it, read only from their styles. With this the engine
//! knows who has to hear of a change.

const Grid = @import("grid.zig").Grid;
const style_rules = @import("style.zig");
const Axis = style_rules.Axis;
const Side = style_rules.Side;
const Style = style_rules.Style;
const Tree = @import("tree.zig").Tree;
const none = @import("tree.zig").none;

/// Whether the parent has to know how wide what is inside of a child is, to give it a width.
pub fn needs_range(tree: Tree, child: u32) bool {
    return tree.style_of(child).width != .points or tree.style[child].may_widen();
}

/// Whether an absolute box takes its width from a height that depends on the one of its parent.
/// `place_absolute` gives it then, after the widths of all the others.
pub fn takes_late_width(tree: Tree, node: u32) bool {
    if (tree.style[node].choices.position != .absolute) return false;
    // The size of a root is given from outside.
    if (tree.parent[node] == none) return false;
    const style = &tree.style_of(node);
    const inset = &style.inset;
    if (style.aspect == 0 or style.width != .auto) return false;
    if (inset.left != .auto and inset.right != .auto) return false;
    if (style.height == .percent) return true;
    return style.height == .auto and inset.top != .auto and inset.bottom != .auto;
}

/// Whether the parent reads the range of this child to give it a width. `shrunk` says if the items
/// of the parent did not fit.
pub fn width_uses_content(parent: *const Style, child: *const Style, shrunk: bool) bool {
    if (child.position == .absolute) {
        const fills = child.inset.left != .auto and child.inset.right != .auto;
        return child.width == .auto and !fills;
    }
    if (parent.direction == .row) {
        if (child.basis == .auto and child.width == .auto) return true;
        return child.min_width == .auto and minimum_matters(child, shrunk);
    }
    if (child.width != .auto) return false;
    return parent.wrap or !style_rules.stretches(parent, child);
}

/// The same for the height of the content, both for the height of the parent and for the place of
/// its children.
pub fn height_uses_content(parent: *const Style, child: *const Style, shrunk: bool) bool {
    if (child.position == .absolute) {
        const fills = child.inset.top != .auto and child.inset.bottom != .auto;
        // Its height follows its width then, although it is between two edges.
        return child.height == .auto and (!fills or child.aspect > 0);
    }
    if (parent.direction == .row) return child.height != .points;
    // A percentage may count as `auto`.
    if (child.basis == .percent) return true;
    if (child.basis == .auto and child.height != .points) return true;
    return child.min_height == .auto and minimum_matters(child, shrunk);
}

/// The automatic minimum is never above the base that comes from the size or from the content, so
/// then only shrinking reaches it.
fn minimum_matters(child: *const Style, shrunk: bool) bool {
    return child.basis != .auto or (shrunk and child.shrink > 0);
}

/// Whether all of these columns say how wide they are.
pub fn has_said_columns(grid: *const Grid, first: u32, end: u32) bool {
    if (end > grid.columns_count) return false;
    for (grid.columns[first..end]) |track| if (track != .points) return false;
    return true;
}

pub fn fills_columns(grid: *const Style, item: *const Style) bool {
    const side: Side = .of(item, .horizontal);
    return grid.justify_items == .stretch and side.size == .auto and !side.has_auto_margin();
}

/// Whether an item of a row goes where its letters meet the ones of the others. Almost none does,
/// and every item of a row is asked, so no style is unpacked for it.
pub fn stands_on_line(tree: Tree, row: u32, child: u32) bool {
    const places = tree.style[child].places;
    const mode = if (places.has_align_self)
        places.align_self
    else
        tree.style[row].places.align_items;
    if (mode != .baseline) return false;
    const autos = tree.style[child].choices.margin_auto;
    return !autos.top and !autos.bottom;
}

/// Where an item goes along one axis of a row or a column when it is the only one.
pub fn place_alone(
    parent: *const Style,
    child: *const Style,
    axis: Axis,
) enum { start, center, end } {
    const is_main = axis == Axis.main(parent.direction);
    const mode: style_rules.Align = if (is_main) switch (parent.justify_content) {
        .start, .space_between => .start,
        .end => .end,
        .center, .space_around, .space_evenly => .center,
    } else style_rules.align_of(parent, child);
    const is_turned = if (is_main) parent.reverse else parent.wrap and parent.wrap_reverse;
    return switch (mode) {
        .baseline => .start,
        .start, .stretch => if (is_turned) .end else .start,
        .end => if (is_turned) .start else .end,
        .center => .center,
    };
}
