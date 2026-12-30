//! What the mouse, a finger or a pen does over what the user is looking at: which element hears a
//! press, a drag or a drop, and which letter is under the pointer. Functions of `Frame`, which has
//! a name for each public one.

const std = @import("std");
const stdx = @import("stdx");
const ElementId = @import("keys.zig").ElementId;
const Handler = @import("handler.zig").Handler;
const Heard = @import("handler.zig").Heard;
const none = @import("tree.zig").none;
const scrolling = @import("frame_scrolling.zig");
const ScrollRef = @import("scroll.zig").Ref;
const assert = stdx.assert;
const Dragged = @import("keys.zig").Dragged;
const Keys = @import("keys.zig").Keys;
const Pinched = @import("keys.zig").Pinched;
const Pressed = @import("keys.zig").Pressed;
const Pushed = @import("keys.zig").Pushed;
const Struck = @import("keys.zig").Struck;
const goes_along = @import("scroll.zig").goes_along;
const Track = @import("scroll.zig").Track;
const Frame = @import("frame.zig").Frame;
const Distance = @import("frame.zig").Distance;
const DropTarget = @import("frame.zig").DropTarget;
const Near = @import("frame.zig").Near;
const PointedAt = @import("frame.zig").PointedAt;

/// The element at this point that wants to know where in its text it is pressed.
pub fn pointed_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
    const area = frame.area_at(x, y) orelse return null;
    const index = frame.stop_shown(area);
    if (index == none) return null;
    const stop = &frame.stops_shown()[index];
    const id = stop.id;
    const node = frame.node_of_stop(stop) orelse return null;
    const keys = frame.tree.keyed_of(node).keys;
    return if (keys.on_point == null) null else id;
}

/// The closest element that wants to hear the pointer while the button is held, from the one
/// under a point outwards. What hears the press by itself keeps it: a text that is pointed at,
/// and what takes the focus.
pub fn dragged_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
    var around = outwards(frame, x, y);
    while (around.next()) |found| {
        if (found.keys.on_drag != null) return found.id;
        if (found.keys.on_point != null or found.keys.takes_focus) return null;
    }
    return null;
}

/// What has keys under a point, from the closest one outwards. One that is gone already, in a
/// frame that is on its way, is passed over.
const Outwards = struct {
    frame: *const Frame,
    index: u32,

    const Found = struct { id: ElementId, node: u32, keys: *const Keys };

    pub fn next(around: *Outwards) ?Found {
        const frame = around.frame;
        const stops = frame.stops_shown();
        while (around.index != none) {
            const stop = &stops[around.index];
            if (stop.is_behind) return null;
            // Those around come before in the list, so this ends.
            assert(stop.outer == none or stop.outer < around.index);
            around.index = stop.outer;
            const node = frame.node_of_stop(stop) orelse continue;
            return .{ .id = stop.id, .node = node, .keys = &frame.tree.keyed_of(node).keys };
        }
        return null;
    }
};

pub fn outwards(frame: *const Frame, x: f32, y: f32) Outwards {
    const area = frame.area_at(x, y);
    return .{ .frame = frame, .index = if (area) |some| frame.stop_shown(some) else none };
}

/// Who wants to hear where the pointer is, with where it is in the element now. The element
/// may be one frame ahead of what is seen, or gone.
pub fn drag(
    frame: *const Frame,
    id: ElementId,
    x: f32,
    y: f32,
    what: Dragged.What,
) ?Heard(Dragged) {
    const node = frame.node_of(id) orelse return null;
    const handler = frame.tree.keyed_of(node).keys.on_drag orelse return null;
    return .{ .handler = handler, .given = .of(frame.bounds_of(node), x, y, what) };
}

/// The closest element, from the one under the point outwards, that takes one of these.
pub fn drop_target(frame: *const Frame, x: f32, y: f32, kinds: stdx.DropKinds) ?DropTarget {
    var around = outwards(frame, x, y);
    while (around.next()) |found| {
        const handler = found.keys.on_drop orelse continue;
        if (!kinds.has(found.keys.drops)) continue;
        return .{
            .id = found.id,
            .kind = found.keys.drops,
            .handler = handler,
            .on_over = found.keys.on_drop_over,
        };
    }
    return null;
}

/// Who hears that something is dragged out from this point: the closest element that asks.
pub fn drag_out_at(frame: *const Frame, x: f32, y: f32) ?Handler {
    var around = outwards(frame, x, y);
    while (around.next()) |found| if (found.keys.on_drag_out) |handler| return handler;
    return null;
}

/// Whether the window is pulled from here: the element under the point, or one around it, says
/// so.
pub fn moves_window(frame: *const Frame, x: f32, y: f32) bool {
    var around = outwards(frame, x, y);
    while (around.next()) |found| if (found.keys.moves_window) return true;
    return false;
}

/// Who hears a button that is not the left one: the closest element that asks, from the one
/// under the point outwards.
pub fn press(frame: *const Frame, x: f32, y: f32, button: Pressed.Button) ?Handler {
    var around = outwards(frame, x, y);
    while (around.next()) |found| {
        const handler = found.keys.on_other_press orelse continue;
        if (!found.keys.presses.has(button)) continue;
        return handler.with(.of(frame.bounds_of(found.node), x, y, button));
    }
    return null;
}

/// Who wants to hear of two fingers that open or close here: the closest element that asks
/// when they begin. It hears the rest too, because what it does may take it away from the
/// pointer.
pub fn pinch(frame: *Frame, x: f32, y: f32, what: Pinched.What, scale: f32) ?Handler {
    if (what == .begin) {
        frame.pinching = pinched_at(frame, x, y);
        frame.pinched = null;
    }
    const id = frame.pinching orelse return null;
    const is_over = what == .end or what == .cancel;
    if (is_over) frame.pinching = null;
    // It may be gone, or not hear them any more. It may also come back before they are over.
    const node = frame.node_of(id) orelse return if (is_over) pinch_gone(frame) else null;
    const handler = frame.tree.keyed_of(node).keys.on_pinch orelse {
        return if (is_over) pinch_gone(frame) else null;
    };
    const heard: Heard(Pinched) = .{
        .handler = handler,
        .given = .of(frame.bounds_of(node), x, y, what, scale),
    };
    frame.pinched = heard;
    return heard.ready();
}

/// Who heard two fingers begin and is gone hears that it is over, where it was told last.
fn pinch_gone(frame: *const Frame) ?Handler {
    var heard = frame.pinched orelse return null;
    heard.given.what = .cancel;
    heard.given.scale = 1;
    return heard.ready();
}

/// Who heard two fingers begin, when nobody will say how they went on. It is told in the middle of
/// its element, because the pointer is nowhere.
pub fn cancel_pinch(frame: *Frame) ?Handler {
    const id = frame.pinching orelse return null;
    frame.pinching = null;
    const node = frame.node_of(id) orelse return pinch_gone(frame);
    const handler = frame.tree.keyed_of(node).keys.on_pinch orelse return pinch_gone(frame);
    const box = frame.bounds_of(node);
    const x = box.x + box.width / 2;
    return handler.with(.of(box, x, box.y + box.height / 2, .cancel, 1));
}

fn pinched_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
    var around = outwards(frame, x, y);
    while (around.next()) |found| if (found.keys.on_pinch != null) return found.id;
    return null;
}

/// Who wants to hear how hard the trackpad is pressed here: the closest element that asks. It
/// hears the rest of that press, with `push`.
pub fn pushed_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
    var around = outwards(frame, x, y);
    while (around.next()) |found| if (found.keys.on_push != null) return found.id;
    return null;
}

/// Null when the element is gone, or does not hear it any more.
pub fn push(
    frame: *const Frame,
    id: ElementId,
    at: [2]f32,
    depth: Pushed.Depth,
    amount: f32,
) ?Heard(Pushed) {
    const node = frame.node_of(id) orelse return null;
    const handler = frame.tree.keyed_of(node).keys.on_push orelse return null;
    const given: Pushed = .of(frame.bounds_of(node), at[0], at[1], depth, amount);
    return .{ .handler = handler, .given = given };
}

/// Who hears that the pointer moves here: the closest element that asks.
pub fn move_over(frame: *const Frame, x: f32, y: f32) ?Handler {
    var around = outwards(frame, x, y);
    while (around.next()) |found| {
        const handler = found.keys.on_move orelse continue;
        return handler.with(.of(frame.bounds_of(found.node), x, y));
    }
    return null;
}

/// Who hears a key that goes down: the closest element that asks, from the focus outwards. It
/// also hears the rest of that key, with `strike`.
pub fn struck_at(frame: *const Frame) ?ElementId {
    const index = frame.focus.start(frame.stops_shown());
    var around: Outwards = .{ .frame = frame, .index = index };
    while (around.next()) |found| if (found.keys.on_key != null) return found.id;
    return null;
}

/// Null when the element is gone, or does not hear the keys any more.
pub fn strike(frame: *const Frame, id: ElementId, struck: Struck) ?Heard(Struck) {
    const node = frame.node_of(id) orelse return null;
    const handler = frame.tree.keyed_of(node).keys.on_key orelse return null;
    return .{ .handler = handler, .given = struck };
}

/// Which place of its text is closest to a point, which may be outside of it, and who wants to
/// know. The text is the one that the app has now: it may be one frame ahead of what is seen.
pub fn point(frame: *Frame, id: ElementId, x: f32, y: f32, near: Near) ?PointedAt {
    const node = frame.node_of(id) orelse return null;
    const nodes = frame.tree.nodes;
    const handler = frame.tree.keyed_of(node).keys.on_point orelse return null;
    const slot = nodes.items(.text)[node];
    if (slot == none) return null;
    const box = frame.text_box_of(node, slot);
    const texts = &frame.tree.texts;
    const offset = switch (near) {
        .caret => texts.offset_at(slot, box, x, y),
        .letter => texts.letter_at(slot, box, x, y),
    };
    return .{ .handler = handler, .offset = offset };
}

/// A point past the edge of what scrolls around a text, where the text goes on.
pub const PastText = struct {
    scroll: ScrollRef,
    /// How far from the edge the point is, and how much of the text is not seen there. Zero for
    /// an axis where it is inside, and below zero for one to the left or above.
    out: Distance,
    hidden: Distance,
};

/// The closest thing that scrolls around the text of an element and leaves some of it out where
/// this point is. Null when moving nothing would show more of that text there.
pub fn past_text(frame: *const Frame, id: ElementId, x: f32, y: f32) ?PastText {
    const nodes = frame.tree.nodes;
    var at = frame.node_of(id) orelse return null;
    if (nodes.items(.text)[at] == none) return null;
    const text = frame.bounds_of(at);
    while (!frame.floats_now(at) and nodes.items(.parent)[at] != none) {
        at = nodes.items(.parent)[at];
        const slot = nodes.items(.scroll)[at];
        if (slot == none) continue;
        const entry = &frame.tree.scrolls.entries[slot];
        const box = frame.bounds_of(at);
        const across: Past = if (goes_along(entry.scroll.axes, .across))
            .of(&entry.across, x, .{ box.x, box.width }, .{ text.x, text.width })
        else
            .{};
        const down: Past = if (goes_along(entry.scroll.axes, .down))
            .of(&entry.down, y, .{ box.y, box.height }, .{ text.y, text.height })
        else
            .{};
        if (across.out == 0 and down.out == 0) continue;
        return .{
            .scroll = frame.tree.scrolls.ref_of(slot),
            .out = .{ .x = across.out, .y = down.out },
            .hidden = .{ .x = across.hidden, .y = down.hidden },
        };
    }
    return null;
}

/// One axis of `past_text`.
const Past = struct {
    out: f32 = 0,
    hidden: f32 = 0,

    /// The box and the text say where they start and how long they are.
    fn of(track: *const Track, at: f32, box: [2]f32, text: [2]f32) Past {
        // It has scrolled since it was laid out.
        const text_start = text[0] - @as(f32, @floatCast(track.offset - track.painted));
        const before = text_start - box[0];
        const after = text_start + text[1] - (box[0] + box[1]);
        // Less than this is what a layout rounds.
        if (at < box[0] and before <= -0.5) return .{ .out = at - box[0], .hidden = before };
        const end = box[0] + box[1];
        if (at > end and after >= 0.5) return .{ .out = at - end, .hidden = after };
        return .{};
    }
};

/// Moves only what `past_text` found. False when it is at its end.
pub fn scroll_text(frame: *Frame, past: *const PastText, distance: Distance) bool {
    const entry = frame.tree.scrolls.get(past.scroll) orelse return false;
    const rest = scrolling.scroll_until(frame, past.scroll, entry.outer, distance);
    return !std.meta.eql(rest, distance);
}
