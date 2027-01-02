//! How what is seen in a window scrolls: with the wheel, by its bar, to show something, and when
//! what is inside changed (ADR 0021). Functions of `Frame`, which has a name for each public one.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Block = @import("measured.zig").Block;
const ElementId = @import("keys.zig").ElementId;
const Extent = @import("scroll.zig").Extent;
const goes_along = @import("scroll.zig").goes_along;
const Handler = @import("handler.zig").Handler;
const none = @import("tree.zig").none;
const RowPlace = @import("measured.zig").RowPlace;
const Rows = @import("scroll.zig").Rows;
const ScrollEntry = @import("scroll.zig").Entry;
const ScrollRef = @import("scroll.zig").Ref;
const mouse = @import("frame_mouse.zig");
const Frame = @import("frame.zig").Frame;
const Distance = @import("frame.zig").Distance;
const GrabbedThumb = @import("frame.zig").GrabbedThumb;
const Reveal = @import("frame.zig").Reveal;

/// The rows of a list as the last layout left them.
fn block_of(frame: *const Frame, entry: *const ScrollEntry, rows: Rows) Block {
    const nodes = frame.tree.nodes;
    return .{
        .first = rows.first,
        .end = rows.end,
        .count = rows.count,
        .child = nodes.items(.first_child)[entry.node],
        .padding_top = nodes.items(.style)[entry.node].padding.top,
        .gap = nodes.items(.style)[entry.node].gap,
        .next_siblings = nodes.items(.next_sibling),
        .rects = frame.engine.rects,
    };
}

/// Where the rows of each list with rows of any height are, now that they have been measured.
pub fn place_rows(frame: *Frame) void {
    const tree = &frame.tree;
    if (tree.scrolls.used_count == 0) return;
    for (tree.scrolls.entries) |*entry| {
        if (!entry.is_live) continue;
        const rows = entry.scroll.rows orelse continue;
        const own = rows.own orelse continue;
        const padding = tree.nodes.items(.style)[entry.node].padding;
        const rect = frame.engine.rects[entry.node];
        const block = block_of(frame, entry, rows);
        entry.measured.learn(&block, own, rows.height, rect.width);
        const viewport = @max(0, rect.height - padding.top - padding.bottom);
        const is_placed = entry.measured.place(&block, own, entry.down.offset, viewport);
        if (rows.first == 0) entry.straighten(frame.pixels_per_unit);
        // What it wants to show was asked for after its rows were described.
        if (!is_placed) frame.mark_again(entry.id.view);
    }
}

/// Whether a list that grows with its rows will stop, because it or something around it says
/// how tall it may be. Inside of something that scrolls nothing else limits it.
fn has_limit(frame: *Frame, entry: *const ScrollEntry) bool {
    const tree = &frame.tree;
    const rects = frame.engine.rects;
    const height = rects[entry.node].height;
    // What nobody has seen was not painted either, so its entry may not know it.
    const outer = tree.scrolled_by(entry.node);
    const styles = tree.nodes.items(.style);
    const parents = tree.nodes.items(.parent);
    var at = entry.node;
    while (at != layout.none and at != outer) : (at = parents[at]) {
        const parent = parents[at];
        const style = styles[at].unpack();
        const most: ?f32 = switch (style.max_height) {
            .auto => null,
            .points => |points| points,
            // Of a parent as tall as what is in it there is nothing to take a part of.
            .percent => |percent| if (parent == layout.none)
                frame.window.height * percent / 100
            else if (styles[parent].unpack().height != .auto)
                rects[parent].height * percent / 100
            else
                null,
        };
        if (most) |limit| if (height <= limit) return true;
        if (style.height != .auto) return false;
    }
    return false;
}

/// What is seen of its content.
fn room_in(frame: *const Frame, entry: *const ScrollEntry) layout.Size {
    const padding = frame.tree.nodes.items(.style)[entry.node].padding;
    const rect = frame.engine.rects[entry.node];
    return .{
        .width = @max(0, rect.width - padding.left - padding.right),
        .height = @max(0, rect.height - padding.top - padding.bottom),
    };
}

/// The caret was seen before this layout. If something that scrolls has less room now, as when the
/// window gets shorter, it is shown again.
pub fn keep_caret(frame: *Frame) void {
    for (frame.tree.scrolls.entries) |*entry| {
        if (!entry.is_live) continue;
        const room = room_in(frame, entry);
        const is_smaller = room.height < entry.down.viewport or room.width < entry.across.viewport;
        if (is_smaller and frame.focus_to_show == null) frame.focus_to_show = frame.focus.current;
    }
}

/// Now that everything has its size, brings each thing that scrolls inside its limits. A list
/// may have more rows without any change in those that are described.
pub fn settle_scrolls(frame: *Frame, is_laid_out: bool) void {
    const tree = &frame.tree;
    // Everything up to here is in this frame. What a wish moves below needs another one.
    frame.has_scrolled = false;
    const focus_to_show = frame.focus_to_show;
    frame.focus_to_show = null;
    const placeless = frame.placeless[0..frame.placeless_count];
    frame.placeless_count = 0;
    const is_from_outside = frame.is_moved_from_outside;
    frame.is_moved_from_outside = false;
    if (tree.scrolls.used_count == 0) return;
    for (tree.scrolls.entries) |*entry| {
        if (!entry.is_live) continue;
        const padding = tree.nodes.items(.style)[entry.node].padding;
        const room = room_in(frame, entry);
        var down: Extent = .{
            .viewport = room.height,
            .start = entry.down.start,
            .end = entry.down.end,
        };
        var across: Extent = .{
            .viewport = room.width,
            .end = entry.across.end,
        };
        if (is_laid_out) {
            const corner = content_corner(frame, entry.node);
            down.end = corner.y - padding.top;
            across.end = corner.x - padding.left;
        }
        if (entry.scroll.rows) |rows| down = entry.extent_of(rows, down.viewport);
        var moves = entry.settle(down, across, frame.pixels_per_unit);
        if (show_wished(frame, entry)) {
            moves = entry.settle(down, across, frame.pixels_per_unit) or moves;
        }
        if (hold_rows(frame, entry)) moves = true;
        if (moves) frame.add_repaint(tree.nodes.items(.owner)[entry.node]);
        if (is_laid_out and entry.is_endless() and !has_limit(frame, entry)) {
            if (!entry.is_told) frame.endless_list = entry.id.view;
            entry.is_told = true;
            continue;
        }
        if (is_from_outside) entry.told_count = 0;
        renew_place(frame, entry, .layout);
        // It is taller than anybody expected. The rest of its rows come in the next frame.
        switch (entry.ask(frame.window.height)) {
            .rests => {},
            .asks => frame.mark_again(entry.id.view),
            .never_rests => {
                if (!entry.is_told) frame.restless_list = entry.id.view;
                entry.is_told = true;
            },
        }
    }
    if (focus_to_show) |id| frame.show_focus(id);
    for (placeless) |list| {
        if (row_place(frame, list) != null) frame.mark_again(list.view);
    }
    for (frame.reveals.take().items()) |wish| {
        if (wish.is_whole) {
            if (frame.node_with_key(wish.list)) |node| reveal_node(frame, node);
            continue;
        }
        // If it is not here by now, it does not exist.
        if (tree.scrolls.find(wish.list) != null) reveal_row(frame, wish);
    }
}

/// The row that was asked for before this description, which is here now. True when the list
/// moved.
fn show_wished(frame: *const Frame, entry: *ScrollEntry) bool {
    const rows = entry.scroll.rows orelse return false;
    if (rows.own == null or entry.measured.aim != null) return false;
    const wished = entry.measured.wished(rows.count) orelse return false;
    entry.measured.wish = null;
    const row = block_of(frame, entry, rows).row_at(wished) orelse return false;
    const top = entry.measured.block_top;
    return entry.down.reveal(top + row.top, top + row.bottom);
}

/// True when the bar of a list has to be painted again.
fn hold_rows(frame: *Frame, entry: *ScrollEntry) bool {
    const rows = entry.scroll.rows orelse return false;
    if (rows.own == null or entry.measured.aim != null) return false;
    const block = block_of(frame, entry, rows);
    entry.hold(&block, frame.window.height);
    if (entry.down.is_known()) return false;
    return entry.measured.tell(&block, .{
        .offset = entry.down.offset,
        .height = entry.down.viewport,
    });
}

/// Where the last element inside ends, on each axis.
fn content_corner(frame: *const Frame, node: u32) struct { x: f32, y: f32 } {
    const nodes = frame.tree.nodes;
    var right: f32 = 0;
    var bottom: f32 = 0;
    var child = nodes.items(.first_child)[node];
    while (child != none) : (child = nodes.items(.next_sibling)[child]) {
        const rect = frame.engine.rects[child];
        const margin = nodes.items(.style)[child].margin;
        right = @max(right, rect.x + rect.width + margin.right);
        bottom = @max(bottom, rect.y + rect.height + margin.bottom);
    }
    return .{ .x = right, .y = bottom };
}

/// A wheel that turns at this point, over what the user is looking at. Positive is down and to
/// the right. Each axis moves the closest thing that still can that way.
pub fn scroll(frame: *Frame, x: f32, y: f32, distance: Distance) void {
    const area = frame.area_at(x, y) orelse return;
    _ = scroll_until(frame, area.scroll, scroll_end(frame, area.scroll), distance);
}

/// What scrolls with a finger from where it came down until it goes up, whatever is there later.
pub const Held = struct {
    /// From the inside out, as they were last seen. When some go away, the finger goes on with the
    /// first one that is still there. Of those around more than fit, only the first ones are known.
    around: [8]ScrollRef = @splat(.nobody),

    fn keep(held: *Held, frame: *Frame, innermost: ScrollRef) void {
        var ref = innermost;
        for (&held.around) |*place| {
            place.* = ref;
            ref = if (frame.tree.scrolls.get(ref)) |entry| entry.outer else .nobody;
        }
    }
};

pub fn hold_scroll(frame: *Frame, x: f32, y: f32) Held {
    var held: Held = .{};
    const area = frame.area_at(x, y) orelse return held;
    held.keep(frame, area.scroll);
    return held;
}

/// As a wheel does, over what was held.
pub fn scroll_held(frame: *Frame, held: *Held, distance: Distance) void {
    const from = for (held.around) |ref| {
        if (frame.tree.scrolls.get(ref) != null) break ref;
    } else return;
    held.keep(frame, from);
    _ = scroll_until(frame, from, scroll_end(frame, from), distance);
}

/// Where a wheel stops going outwards: at what is modal, or at the window.
fn scroll_end(frame: *Frame, innermost: ScrollRef) ScrollRef {
    const shot = frame.presented() orelse return .nobody;
    if (shot.modal == none) return .nobody;
    const node = frame.node_of_stop(&shot.stops[shot.modal]) orelse return .nobody;
    return scroll_outside(frame, innermost, node);
}

/// Gives back what nobody took.
pub fn scroll_until(frame: *Frame, from: ScrollRef, end: ScrollRef, distance: Distance) Distance {
    const scrolls = &frame.tree.scrolls;
    var rest = distance;
    if (distance.y != 0) if (scrolls.move(from, end, .down, distance.y)) |entry| {
        scrolled(frame, entry);
        rest.y = 0;
    };
    if (distance.x != 0) if (scrolls.move(from, end, .across, distance.x)) |entry| {
        scrolled(frame, entry);
        rest.x = 0;
    };
    return rest;
}

/// The wheel over a point: what is closest to it of what can scroll and of what hears the wheel
/// takes it. Gives back who hears it, if it is of one of those.
pub fn wheel(
    frame: *Frame,
    x: f32,
    y: f32,
    distance: Distance,
    held: stdx.Modifiers,
) ?Handler {
    const area = frame.area_at(x, y) orelse return null;
    var around = mouse.outwards(frame, x, y);
    const found = while (around.next()) |found| {
        if (found.keys.on_wheel == null) continue;
        if (held == found.keys.wheel_modifiers orelse held) break found;
    } else {
        _ = scroll_until(frame, area.scroll, scroll_end(frame, area.scroll), distance);
        return null;
    };
    const wanted = found.keys.wheel_modifiers orelse stdx.Modifiers{};
    const end = if (wanted != stdx.Modifiers{})
        area.scroll
    else
        scroll_outside(frame, area.scroll, found.node);
    const rest = scroll_until(frame, area.scroll, end, distance);
    if (rest.x == 0 and rest.y == 0) return null;
    const box = frame.bounds_of(found.node);
    return found.keys.on_wheel.?.with(.of(box, x, y, .{ rest.x, rest.y }));
}

/// Whether something from this point outwards, inside of the element, can move that far across.
pub fn scrolls_across(frame: *Frame, x: f32, y: f32, id: ElementId, distance: f32) bool {
    const area = frame.area_at(x, y) orelse return false;
    const node = frame.node_of(id) orelse return false;
    const end = scroll_outside(frame, area.scroll, node);
    return frame.tree.scrolls.can_move(area.scroll, end, .across, distance);
}

/// The innermost one that is around the element, and is not the element itself.
fn scroll_outside(frame: *Frame, innermost: ScrollRef, node: u32) ScrollRef {
    var ref = innermost;
    while (frame.tree.scrolls.get(ref)) |entry| : (ref = entry.outer) {
        if (!frame.tree.is_within(entry.node, node)) return ref;
    }
    return .nobody;
}

/// The bar that is at this point, if there is one, to move it with `drag_thumb`.
pub fn thumb_at(frame: *Frame, x: f32, y: f32) ?GrabbedThumb {
    const area = frame.area_at(x, y) orelse return null;
    const axis = area.thumb orelse return null;
    const entry = frame.tree.scrolls.get(area.scroll) orelse return null;
    return .{
        .scroll = area.scroll,
        .axis = axis,
        .from = if (axis == .down) y else x,
        .offset = entry.track(axis).offset,
        .done = entry.measured.done,
    };
}

/// The content goes as far as the pointer took the bar since it was grabbed.
pub fn drag_thumb(frame: *Frame, grabbed: GrabbedThumb, x: f32, y: f32) void {
    const entry = frame.tree.scrolls.get(grabbed.scroll) orelse return;
    const track = entry.track(grabbed.axis);
    if (track.travel <= 0) return;
    const moved: f64 = (if (grabbed.axis == .down) y else x) - grabbed.from;
    if (!track.is_known()) {
        const part = std.math.clamp(grabbed.done + moved / track.travel, 0, 1);
        if (entry.measured.aim == null and part == entry.measured.done) return;
        const block = block_of(frame, entry, entry.scroll.rows.?);
        entry.aim(&block, .{ .part = part });
        return scrolled(frame, entry);
    }
    const offset = grabbed.offset + moved / track.travel * (track.last() - track.start);
    if (track.move_to(offset)) scrolled(frame, entry);
}

fn scrolled(frame: *Frame, entry: *ScrollEntry) void {
    frame.has_scrolled = true;
    frame.has_changed = true;
    _ = hold_rows(frame, entry);
    entry.asked_count = 0;
    if (entry.lacks_rows(frame.window.height)) frame.mark_again(entry.id.view);
    renew_place(frame, entry, .move);
}

/// The view that was told which row is seen is described again when it is another one.
fn renew_place(frame: *Frame, entry: *ScrollEntry, cause: enum { layout, move }) void {
    if (entry.told == null) return;
    const place = row_place(frame, entry.id);
    const is_new = switch (cause) {
        .layout => entry.has_new_place(place, .layout),
        .move => entry.has_new_place(place, .move),
    };
    if (is_new) frame.mark_again(entry.id.view);
}

/// As `row_place`, for a view that says something of it.
pub fn tell_place(frame: *Frame, id: ElementId) ?RowPlace {
    const place = row_place(frame, id) orelse {
        wait_for_place(frame, id);
        return null;
    };
    frame.tree.scrolls.find(id).?.tell_place(place);
    return place;
}

fn wait_for_place(frame: *Frame, id: ElementId) void {
    for (frame.placeless[0..frame.placeless_count]) |other| {
        if (std.meta.eql(other, id)) return;
    }
    // Only somebody who asks for lists that never come gets here.
    if (frame.placeless_count == frame.placeless.len) return;
    frame.placeless[frame.placeless_count] = id;
    frame.placeless_count += 1;
}

/// Which row of a list is the first one that is seen.
pub fn row_place(frame: *const Frame, id: ElementId) ?RowPlace {
    const entry = frame.tree.scrolls.find(id) orelse return null;
    const rows = entry.scroll.rows orelse return null;
    return entry.row_place(&block_of(frame, entry, rows));
}

/// Scrolls a list as little as possible to show one of its rows, now or in the first frame that
/// has the list. When the list is about to be described again, `row` is one of those that it
/// will have then.
pub fn reveal_row(frame: *Frame, wish: Reveal) void {
    if (wish.is_whole) {
        // It may come or change its size in this same turn, so it waits for the next layout.
        frame.reveals.add(wish);
        frame.has_scrolled = true;
        frame.has_changed = true;
        return;
    }
    const entry = frame.tree.scrolls.find(wish.list) orelse {
        // It waits for the list, and then these are its rows.
        var waiting = wish;
        waiting.is_of_new_rows = false;
        return frame.reveals.add(waiting);
    };
    if (wish.offset) |offset| return scroll_to(frame, entry, offset);
    const rows = entry.scroll.rows orelse return;
    if (rows.own) |own| {
        const slot = frame.tree.find(wish.list.view).?;
        const is_marked = frame.tree.views[slot].is_marked;
        // They may come in the same turn, after this. And if they are about to be described,
        // it is one of those, which may have other numbers and other heights.
        if (rows.count == 0 or is_marked or wish.is_of_new_rows) {
            entry.measured.wish = wish.row;
            if (is_marked) frame.has_changed = true;
            return;
        }
        const block = block_of(frame, entry, rows);
        const row = block.row_at(wish.row) orelse {
            // The one that is asked for may be long after the last one.
            const number = own.numbered_from +| wish.row;
            const is_before = wish.row < rows.first;
            entry.aim(&block, if (is_before) .{ .first = number } else .{ .last = number });
            return scrolled(frame, entry);
        };
        entry.measured.aim = null;
        const top = entry.measured.block_top;
        if (entry.down.reveal(top + row.top, top + row.bottom)) scrolled(frame, entry);
        return;
    }
    const top = rows.top_of(wish.row);
    if (entry.down.reveal(top, top + rows.height)) scrolled(frame, entry);
}

/// What is there may get larger in this same turn, so the next frame brings it inside of the
/// limits, and not this.
fn scroll_to(frame: *Frame, entry: *ScrollEntry, offset: [2]f64) void {
    // Nobody knows how far a row of any height is from the first one.
    if (entry.distance() == null) return;
    const across = @max(0, offset[0]);
    const down = @max(0, offset[1]);
    if (entry.across.offset == across and entry.down.offset == down) return;
    entry.across.offset = across;
    entry.down.offset = down;
    scrolled(frame, entry);
}

/// The same for an element, in everything that scrolls around it.
pub fn reveal_node(frame: *Frame, node: u32) void {
    const rect = frame.engine.rects[node];
    const whole: scene.Rect = .{ .x = 0, .y = 0, .width = rect.width, .height = rect.height };
    reveal_part(frame, node, whole);
}

/// The same for a part of it, from its corner. What is around a view that floats does not
/// scroll it.
pub fn reveal_part(frame: *Frame, node: u32, part: scene.Rect) void {
    _ = look_at(frame, node, part, .show);
}

/// Whether nothing around it has to scroll to show that part of it.
pub fn sees_part(frame: *Frame, node: u32, part: scene.Rect) bool {
    return look_at(frame, node, part, .leave);
}

fn look_at(frame: *Frame, node: u32, part: scene.Rect, what: enum { show, leave }) bool {
    const nodes = frame.tree.nodes;
    var top: f64 = part.y;
    var left: f64 = part.x;
    var at = node;
    while (nodes.items(.parent)[at] != none) {
        const parent = nodes.items(.parent)[at];
        top += frame.engine.rects[at].y;
        left += frame.engine.rects[at].x;
        const slot = nodes.items(.scroll)[parent];
        if (slot != none) {
            const entry = &frame.tree.scrolls.entries[slot];
            top += entry.block_top();
            const padding = nodes.items(.style)[parent].padding;
            const start = top - padding.top;
            const side = left - padding.left;
            // Of an axis that does not scroll nobody knows how much is seen.
            const axes = entry.scroll.axes;
            var down = entry.down;
            var across = entry.across;
            const has_down = goes_along(axes, .down) and down.reveal(start, start + part.height);
            const has_across = goes_along(axes, .across) and across.reveal(side, side + part.width);
            if (has_down or has_across) {
                if (what == .leave) return false;
                entry.down = down;
                entry.across = across;
                scrolled(frame, entry);
            }
            top -= entry.down.offset;
            left -= entry.across.offset;
        }
        if (frame.floats_now(parent)) return true;
        at = parent;
    }
    return true;
}
