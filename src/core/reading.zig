//! The window as somebody hears it who does not see it (ADR 0051).
//!
//! Between frames, the memory where views are described is free. When it is asked for, every open
//! view is described there again, and each node of the tree is paired with what describes it. So
//! an app that nobody listens to pays nothing, and the letters of each text are at hand, which the
//! tree does not keep. It lasts until the next frame is prepared.

const std = @import("std");
const scene = @import("scene");
const stdx = @import("stdx");
const Access = @import("access.zig").Access;
const Builder = @import("element.zig").Builder;
const Element = @import("element.zig").Element;
const Kept = @import("element.zig").Kept;
const ElementId = @import("keys.zig").ElementId;
const Frame = @import("frame.zig").Frame;
const Handler = @import("handler.zig").Handler;
const HandlerOf = @import("handler.zig").HandlerOf;
const Pointed = @import("keys.zig").Pointed;
const Role = @import("access.zig").Role;
const Origin = stdx.Origin;
const Source = @import("element.zig").Source;
const Text = @import("texts.zig").Text;
const Texts = @import("texts.zig").Texts;
const Walk = @import("tree.zig").Walk;
const assert = stdx.assert;
const none = @import("tree.zig").none;

/// Names something in the window also after other frames, while it is there.
pub const Thing = struct {
    node: u32,
    /// The attempt that made the node, because another one may take its place.
    made: u64,
};

/// What is written in a field. Its places are inside of it, whatever the app says.
pub const Written = struct {
    bytes: []const u8,
    /// Where the next letter goes, in bytes.
    caret: ?u32,
    selection: ?struct { start: u32, end: u32 },
};

/// What was found last. A reader asks each row of a list for its state and for its place, and
/// without this every answer goes through the list from its first row. It counts while nobody
/// describes anything else.
pub const Remembered = struct {
    /// Of the builder, which is never zero once something was described.
    clear_count: u64 = 0,
    attention: ?struct { focus: ElementId, thing: ?Thing } = null,
    child: ?struct { outer: Thing, index: u32, thing: Thing } = null,
};

/// Only `Frame.read` makes one.
pub const Reading = struct {
    /// Only its memory for the letters of one line is written, which nobody keeps.
    frame: *Frame,
    /// Every view could be described again as it is seen. Of those that could not, what they show
    /// is left out.
    is_whole: bool,
    /// Of the builder, when this was described. Whoever describes after it takes its memory.
    clear_count: u64,
    /// The node of what is modal, or `none`. What is out of it is not there for who reads.
    modal: u32,
    /// Something in the window is leaving, and is not there for who reads either.
    has_leaving: bool,
    /// What floats is shown in popups, so the window does not cut it. Whoever shows it says so.
    has_popups: bool = false,

    pub const RowRanges = Texts.RowRanges;

    /// What it takes to have the same one again, while nobody described anything after it.
    pub const Known = struct { is_whole: bool, clear_count: u64 };

    pub fn known(reading: *const Reading) Known {
        return .{ .is_whole = reading.is_whole, .clear_count = reading.clear_count };
    }

    /// `origins` gets who opened each element, for `inspecting.zig`.
    pub fn of(frame: *Frame, source: Source, origins: ?[]Origin) Reading {
        const tree = &frame.tree;
        const builder = &frame.update.builder;
        assert(tree.root != none);
        builder.clear();
        builder.is_read = true;
        builder.origins = origins;
        defer {
            builder.is_read = false;
            builder.origins = null;
        }
        @memset(frame.update.element_of(), none);
        var is_whole = true;
        var views = tree.views_inside(tree.root);
        while (views.next()) |slot| {
            builder.first = builder.count;
            builder.view = tree.views[slot].handle;
            source.describe(source.context, builder.view, builder) catch {
                // The room is for what changes in one frame, and this is all of the window. What
                // was described until here is still read.
                builder.depth = 0;
                _ = pair(frame, slot, builder.first, builder.count);
                is_whole = false;
                break;
            };
            assert(builder.depth == 0);
            is_whole = pair(frame, slot, builder.first, builder.count) and is_whole;
        }
        return .{
            .frame = frame,
            .is_whole = is_whole,
            .clear_count = builder.clear_count,
            .modal = frame.modal_node(),
            .has_leaving = frame.has_leaving(),
        };
    }

    /// Both are in the same order, from the outside in. False when they are not the same.
    fn pair(frame: *Frame, slot: u32, first: u32, end: u32) bool {
        const nodes = frame.tree.nodes;
        const element_of = frame.update.element_of();
        const described = frame.update.builder.described;
        var index = first;
        var is_same = true;
        var walk: Walk = .{ .tree = &frame.tree, .root = frame.tree.views[slot].root };
        while (walk.next()) |node| {
            // What is inside belongs to another view.
            walk.skips = nodes.items(.mounted)[node] != none;
            if (index < end and is_same) {
                const what = &described[index].element;
                const has_text = nodes.items(.text)[node] != none;
                is_same = what.key == nodes.items(.key)[node] and
                    (what.text != null) == has_text and
                    (what.view != null) == walk.skips;
                if (is_same) element_of[node] = index;
            } else is_same = false;
            index += 1;
        }
        return is_same and index == end;
    }

    pub fn index_of(reading: *const Reading, node: u32) u32 {
        assert(reading.clear_count == reading.frame.update.builder.clear_count);
        return reading.frame.update.element_of_const()[node];
    }

    pub fn kept(reading: *const Reading, node: u32) ?*const Kept {
        const index = reading.index_of(node);
        return if (index == none) null else &reading.frame.update.builder.described[index].element;
    }

    /// What described it. It stays until the next one is asked for.
    pub fn element(reading: *const Reading, node: u32) ?*const Element {
        const what = reading.kept(node) orelse return null;
        const room = &reading.frame.update.element_read;
        inline for (@typeInfo(Element).@"struct".field_names) |field| {
            const is_style = comptime std.mem.eql(u8, field, "style");
            @field(room, field) = if (is_style) what.style.unpack() else @field(what, field);
        }
        return room;
    }

    fn thing(reading: *const Reading, node: u32) Thing {
        return .{ .node = node, .made = reading.frame.tree.nodes.items(.made)[node] };
    }

    /// All of them, from the outside in, in the order in which they are described.
    pub fn things(reading: *const Reading) Things {
        const root = reading.window().node;
        return .{ .reading = reading, .walk = .{ .tree = &reading.frame.tree, .root = root } };
    }

    /// The window itself. Everything else is inside of it.
    pub fn window(reading: *const Reading) Thing {
        const tree = &reading.frame.tree;
        return reading.thing(tree.views[tree.root].root);
    }

    fn is_window(reading: *const Reading, node: u32) bool {
        const tree = &reading.frame.tree;
        return node == tree.views[tree.root].root;
    }

    /// Whether it is still there.
    pub fn has(reading: *const Reading, named: Thing) bool {
        const made = reading.frame.tree.nodes.items(.made);
        if (named.node >= made.len or named.made == std.math.maxInt(u64)) return false;
        if (made[named.node] != named.made) return false;
        return reading.is_thing(named.node);
    }

    /// What the view said of it, or what can be seen from what it does. Null for what is only a
    /// box, or a place for others.
    fn told(reading: *const Reading, node: u32) ?Access {
        const index = reading.index_of(node);
        if (index == none) return null;
        const builder = &reading.frame.update.builder;
        if (builder.said_of(index)) |told_of| return told_of.*;
        const what = &builder.described[index].element;
        // Its click closes what floats, and what floats says what it is.
        if (what.floats) return null;
        if (what.keys) |keys| if (keys.on_text != null) return .{ .role = .text_field };
        if (what.on_click != null) return .{ .role = .button };
        if (what.keys) |keys| if (keys.takes_focus) return .{ .role = .group };
        const text = what.text orelse return null;
        return if (text.bytes.len == 0) null else .{ .role = .label };
    }

    /// Whether it is one by itself, and not a part of the name of another.
    fn is_thing(reading: *const Reading, node: u32) bool {
        if (reading.is_window(node)) return true;
        if (reading.is_behind(node)) return false;
        const told_of = reading.told(node) orelse return false;
        if (told_of.role != .label) return true;
        // Only a text. In a button or a row it is a part of what that is called.
        var at = node;
        while (true) {
            if (reading.kept(at)) |what| if (what.floats) return true;
            at = reading.frame.tree.nodes.items(.parent)[at];
            if (reading.is_window(at)) return true;
            if (reading.told(at)) |outer| return outer.role.holds();
        }
    }

    fn is_behind(reading: *const Reading, node: u32) bool {
        if (reading.modal == none and !reading.has_leaving) return false;
        const tree = &reading.frame.tree;
        var is_inside = reading.modal == none;
        var at = node;
        while (at != none) : (at = tree.nodes.items(.parent)[at]) {
            if (at == reading.modal) is_inside = true;
            const has_keys = tree.nodes.items(.keys)[at] != none;
            if (has_keys and tree.keyed_of(at).keys.is_leaving) return true;
        }
        return !is_inside;
    }

    /// Its role, its states, its value and its place. The name is in `name`.
    pub fn access(reading: *const Reading, named: Thing) Access {
        assert(reading.has(named));
        const node = named.node;
        var result = reading.told(node) orelse Access{ .role = .window };
        if (reading.is_window(node)) result.role = .window;
        const frame = reading.frame;
        result.states.is_seen = reading.is_seen(node);
        const what = reading.kept(node) orelse return result;
        result.states.takes_focus = if (what.keys) |keys| keys.takes_focus else false;
        result.states.is_modal = if (what.keys) |keys| keys.is_modal else false;
        const focus = frame.focus.current orelse return result;
        const own = reading.id(named) orelse return result;
        result.states.has_focus = std.meta.eql(focus, own);
        return result;
    }

    /// Its name for the rest of the core, or null if its view gave it none.
    pub fn id(reading: *const Reading, named: Thing) ?ElementId {
        const tree = &reading.frame.tree;
        const key = tree.nodes.items(.key)[named.node];
        if (key == 0) return null;
        return .{ .view = tree.views[tree.nodes.items(.owner)[named.node]].handle, .key = key };
    }

    /// What a click on it does.
    pub fn click(reading: *const Reading, named: Thing) ?Handler {
        const what = reading.kept(named.node) orelse return null;
        return what.on_click;
    }

    /// In the window, also what is cut or scrolled away.
    pub fn bounds(reading: *const Reading, named: Thing) scene.Rect {
        return reading.frame.bounds_of(named.node);
    }

    pub fn is_seen(reading: *const Reading, node: u32) bool {
        return reading.seen_part(node) != null;
    }

    /// Where it is seen in the window, without what is cut or scrolled away. Null when nothing is.
    pub fn seen_part(reading: *const Reading, node: u32) ?scene.Rect {
        const frame = reading.frame;
        const nodes = frame.tree.nodes;
        const rects = frame.engine.rects;
        if (reading.has_popups and frame.floats_now(node)) {
            // It is where the view that it floats is.
            const root = frame.tree.views[nodes.items(.mounted)[node]].root;
            return if (root == none) null else reading.part_of_popup(root, .everywhere);
        }
        // From the corner of the one that it is at, outwards.
        var part: scene.Clip = .{
            .left = 0,
            .top = 0,
            .right = rects[node].width,
            .bottom = rects[node].height,
        };
        var floats = false;
        var at = node;
        while (true) {
            // Only the window cuts what floats.
            if (reading.kept(at)) |what| floats = floats or what.floats;
            const outer = nodes.items(.parent)[at];
            if (reading.has_popups and outer != none and frame.floats_now(outer)) {
                return reading.part_of_popup(at, part);
            }
            const shift = if (outer == none) [2]f32{ 0, 0 } else frame.shift_of(outer);
            part = part.moved(rects[at].x - shift[0], rects[at].y - shift[1]);
            const is_cut = outer == none or (!floats and nodes.items(.look)[outer].clips);
            const size = if (outer == none)
                [2]f32{ frame.window.width, frame.window.height }
            else
                [2]f32{ rects[outer].width, rects[outer].height };
            if (is_cut) part = part.intersect(.{
                .left = 0,
                .top = 0,
                .right = size[0],
                .bottom = size[1],
            });
            if (part.is_empty()) return null;
            if (outer == none) break;
            at = outer;
        }
        return .{
            .x = part.left,
            .y = part.top,
            .width = part.right - part.left,
            .height = part.bottom - part.top,
        };
    }

    /// What is seen in the window of a part of the outer element of a popup, which only the edge of
    /// that popup cuts.
    fn part_of_popup(reading: *const Reading, node: u32, part: scene.Clip) ?scene.Rect {
        const box = reading.frame.bounds_of(node);
        const seen = part.intersect(.{
            .left = 0,
            .top = 0,
            .right = box.width,
            .bottom = box.height,
        });
        if (seen.is_empty()) return null;
        return .{
            .x = box.x + seen.left,
            .y = box.y + seen.top,
            .width = seen.right - seen.left,
            .height = seen.bottom - seen.top,
        };
    }

    /// Where somebody who wants this one clicks: the middle of what is seen of it. Null when
    /// nothing is, and when what is over it there would hear the click.
    pub fn click_point(reading: *const Reading, named: Thing) ?[2]f32 {
        assert(reading.has(named));
        const part = reading.seen_part(named.node) orelse return null;
        const point: [2]f32 = .{ part.x + part.width / 2, part.y + part.height / 2 };
        const area = reading.frame.area_at(point[0], point[1]) orelse return point;
        if (reading.click(named)) |own| if (std.meta.eql(area.handler, own)) return point;
        // A button inside of a row is in its middle for who clicks there too.
        const top = reading.thing_at(point[0], point[1]) orelse return null;
        const is_inside = reading.frame.tree.is_inside(top.node, named.node);
        return if (is_inside) point else null;
    }

    /// Where the first thing with exactly this name is, in the order in which they are described.
    pub fn find(reading: *const Reading, wanted: []const u8) ?scene.Rect {
        return reading.bounds(reading.thing_named(wanted) orelse return null);
    }

    pub fn thing_named(reading: *const Reading, wanted: []const u8) ?Thing {
        var all = reading.things();
        while (all.next()) |found| {
            // Not through a piece of memory, which would cut a long one.
            var match: Match = .{ .rest = wanted };
            reading.add_name(found, &match);
            if (match.is_whole()) return found;
        }
        return null;
    }

    /// The closest thing around it, or null for the window.
    pub fn parent(reading: *const Reading, named: Thing) ?Thing {
        const parents = reading.frame.tree.nodes.items(.parent);
        var node = parents[named.node];
        while (node != none) : (node = parents[node]) {
            if (reading.is_thing(node)) return reading.thing(node);
        }
        return null;
    }

    /// The things right inside of it, in the order in which they are described.
    pub fn children(reading: *const Reading, named: Thing) Children {
        assert(reading.has(named));
        var walk: Walk = .{ .tree = &reading.frame.tree, .root = named.node };
        assert(walk.next() == named.node);
        return .{ .reading = reading, .walk = walk };
    }

    /// The child with this number, or null after the last one. Whoever asks for one after another
    /// goes through them once.
    pub fn child_at(reading: *const Reading, outer: Thing, index: u32) ?Thing {
        const last = reading.remembered();
        var at: u32 = 0;
        var inside = reading.children(outer);
        if (last.child) |before| if (std.meta.eql(before.outer, outer) and before.index <= index) {
            if (before.index == index) return before.thing;
            inside = reading.children_after(outer, before.thing);
            at = before.index + 1;
        };
        while (inside.next()) |child| : (at += 1) {
            if (at < index) continue;
            last.child = .{ .outer = outer, .index = at, .thing = child };
            return child;
        }
        return null;
    }

    /// The opposite: which one it is among the children of the thing around it. It is looked for
    /// from the last one that was found on, and then from the first one.
    pub fn index_in(reading: *const Reading, outer: Thing, wanted: Thing) ?u32 {
        const last = reading.remembered();
        if (last.child) |before| if (std.meta.eql(before.outer, outer)) {
            if (std.meta.eql(before.thing, wanted)) return before.index;
            const after = reading.children_after(outer, before.thing);
            if (reading.find_child(outer, after, before.index + 1, wanted)) |index| return index;
        };
        return reading.find_child(outer, reading.children(outer), 0, wanted);
    }

    fn find_child(
        reading: *const Reading,
        outer: Thing,
        from: Children,
        first: u32,
        wanted: Thing,
    ) ?u32 {
        var inside = from;
        var at = first;
        while (inside.next()) |child| : (at += 1) {
            if (!std.meta.eql(child, wanted)) continue;
            reading.remembered().child = .{ .outer = outer, .index = at, .thing = child };
            return at;
        }
        return null;
    }

    fn children_after(reading: *const Reading, outer: Thing, child: Thing) Children {
        assert(reading.has(outer) and reading.has(child));
        return .{
            .reading = reading,
            .walk = .{
                .tree = &reading.frame.tree,
                .root = outer.node,
                .at = child.node,
                // What is in it is not a child of the one around it.
                .skips = true,
            },
        };
    }

    /// What is said of it first: what its view says, or the texts inside, with a space between
    /// them. As much as fits in `room`, in whole letters.
    pub fn name(reading: *const Reading, named: Thing, room: []u8) []const u8 {
        var line: Line = .{ .room = room };
        reading.add_name(named, &line);
        return line.written();
    }

    /// To a `Line` or to a `Match`.
    fn add_name(reading: *const Reading, named: Thing, words: anytype) void {
        const told_of = reading.told(named.node) orelse return;
        if (told_of.name.len > 0) return words.add(told_of.name);
        // The window is one also when its first element is clicked.
        const holds = told_of.role.holds() or reading.is_window(named.node);
        if (!holds) reading.add_texts(named, words);
    }

    /// The texts inside that are not of another thing: the choice that a combo box shows. What is
    /// written in a field is in `written`.
    pub fn texts(reading: *const Reading, named: Thing, room: []u8) []const u8 {
        var line: Line = .{ .room = room };
        reading.add_texts(named, &line);
        return line.written();
    }

    fn add_texts(reading: *const Reading, named: Thing, words: anytype) void {
        const told_of = reading.told(named.node) orelse return;
        if (told_of.role.is_written_in()) return;
        var walk: Walk = .{ .tree = &reading.frame.tree, .root = named.node };
        while (walk.next()) |node| {
            const what = reading.kept(node) orelse continue;
            // What floats from it, such as its open menu, is not part of its name. A button in a
            // row has its own. What is leaving is not there any more.
            walk.skips = node != named.node and
                (what.floats or reading.is_thing(node) or reading.is_behind(node));
            if (walk.skips) continue;
            if (what.text) |text| words.add(text.bytes);
        }
    }

    fn remembered(reading: *const Reading) *Remembered {
        const update = &reading.frame.update;
        assert(reading.clear_count == update.builder.clear_count);
        const last = &update.remembered;
        if (last.clear_count != reading.clear_count) {
            last.* = .{ .clear_count = reading.clear_count };
        }
        return last;
    }

    /// What the person is at: the thing with the focus, or the one that is chosen inside of it when
    /// that is what the keys move. Null when nothing has the focus.
    pub fn attention(reading: *const Reading) ?Thing {
        const focus = reading.frame.focus.current orelse return null;
        const last = reading.remembered();
        if (last.attention) |before| if (std.meta.eql(before.focus, focus)) return before.thing;
        const found = reading.find_attention(focus);
        last.attention = .{ .focus = focus, .thing = found };
        return found;
    }

    fn find_attention(reading: *const Reading, focus: ElementId) ?Thing {
        const node = reading.frame.node_of(focus) orelse return null;
        var focused = reading.thing(node);
        if (!reading.is_thing(node)) focused = reading.parent(focused) orelse return null;
        const role = (reading.told(focused.node) orelse return focused).role;
        const chooses = switch (role) {
            .radio_group, .list, .tree, .table, .menu, .tab_list, .combo_box => true,
            else => false,
        };
        return if (chooses) reading.chosen_in(focused) orelse focused else focused;
    }

    fn chosen_in(reading: *const Reading, named: Thing) ?Thing {
        var walk: Walk = .{ .tree = &reading.frame.tree, .root = named.node };
        assert(walk.next() == named.node);
        while (walk.next()) |node| {
            reading.frame.update.nodes_walked += 1;
            walk.skips = reading.is_behind(node);
            if (walk.skips) continue;
            const told_of = reading.told(node) orelse continue;
            const is_chosen = switch (told_of.role) {
                .radio_button => told_of.states.is_checked,
                .list_item, .tree_item, .table_row, .cell => told_of.states.is_chosen,
                .tab, .menu_item, .menu_item_check => told_of.states.is_chosen,
                else => false,
            };
            if (is_chosen) return reading.thing(node);
        }
        return null;
    }

    /// The one that is seen at a point of the window: the one inside, and what floats first.
    pub fn thing_at(reading: *const Reading, x: f32, y: f32) ?Thing {
        var found: ?u32 = null;
        var found_floats = false;
        var walk: Walk = .{ .tree = &reading.frame.tree, .root = reading.window().node };
        while (walk.next()) |node| {
            if (!reading.is_seen_at(node, x, y) or !reading.is_thing(node)) continue;
            const floats = reading.is_floating(node);
            if (found_floats and !floats) continue;
            found = node;
            found_floats = floats;
        }
        return if (found) |node| reading.thing(node) else null;
    }

    pub fn is_seen_at(reading: *const Reading, node: u32, x: f32, y: f32) bool {
        const part = reading.seen_part(node) orelse return false;
        return x >= part.x and x < part.x + part.width and
            y >= part.y and y < part.y + part.height;
    }

    pub fn is_floating(reading: *const Reading, node: u32) bool {
        var above = node;
        while (above != none) : (above = reading.frame.tree.nodes.items(.parent)[above]) {
            const what = reading.kept(above) orelse continue;
            if (what.floats) return true;
        }
        return false;
    }

    /// Which of the views that float has it, as `Frame.floats_in_scene` counts them, and the inner
    /// one when one floats out of another. Null for what is in the window itself.
    pub fn float_of(reading: *const Reading, named: Thing) ?u32 {
        const frame = reading.frame;
        const parents = frame.tree.nodes.items(.parent);
        var above = named.node;
        while (above != none) : (above = parents[above]) {
            for (frame.floats[0..frame.float_count], 0..) |slot, index| {
                if (frame.tree.views[slot].mount == above) return @intCast(index);
            }
        }
        return null;
    }

    /// The last one that says to be this, among what is seen.
    pub fn last_of(reading: *const Reading, role: Role) ?Thing {
        var found: ?Thing = null;
        var all = reading.with_roles(&.{role});
        while (all.next()) |one| if (one.is_seen) {
            found = one.thing;
        };
        return found;
    }

    /// All that has one of these roles, in the order of the tree, also what nobody sees now.
    pub fn with_roles(reading: *const Reading, roles: []const Role) WithRoles {
        return .{ .reading = reading, .roles = roles };
    }

    pub const WithRoles = struct {
        reading: *const Reading,
        roles: []const Role,
        /// The last node that was looked at.
        last: ?u32 = null,

        /// `is_seen` is false for what is cut, scrolled away, leaving or behind what is modal.
        pub const One = struct { thing: Thing, role: Role, is_seen: bool };

        pub fn next(all: *WithRoles) ?One {
            const reading = all.reading;
            var walk: Walk = .{ .tree = &reading.frame.tree, .root = reading.window().node };
            if (all.last) |node| walk.at = node;
            while (walk.next()) |node| {
                all.last = node;
                const role = (reading.told(node) orelse continue).role;
                if (std.mem.findScalar(Role, all.roles, role) == null) continue;
                return .{
                    .thing = reading.thing(node),
                    .role = role,
                    .is_seen = !reading.is_behind(node) and reading.is_seen(node),
                };
            }
            return null;
        }
    };

    /// Whether what is written in it is a secret.
    pub fn is_private(reading: *const Reading, named: Thing) bool {
        const what = reading.kept(named.node) orelse return false;
        return if (what.keys) |keys| keys.is_private else false;
    }

    /// What an empty field says of what to write there.
    pub fn hint(reading: *const Reading, named: Thing) []const u8 {
        const told_of = reading.told(named.node) orelse return "";
        if (!told_of.role.is_written_in() or !told_of.states.is_empty) return "";
        const text = reading.kept(named.node).?.text orelse return "";
        return text.bytes;
    }

    /// What puts the caret somewhere in a field: a function that takes a `Pointed`.
    pub fn pointed(reading: *const Reading, named: Thing) ?HandlerOf(Pointed) {
        const what = reading.kept(named.node) orelse return null;
        return if (what.keys) |keys| keys.on_point else null;
    }

    const Place = struct { slot: u32, box: scene.Rect };

    fn text_place(reading: *const Reading, named: Thing) Place {
        const slot = reading.frame.tree.nodes.items(.text)[named.node];
        assert(slot != none);
        return .{ .slot = slot, .box = reading.frame.text_box_of(named.node, slot) };
    }

    /// The row of a field that a letter is in, as it is seen, in bytes.
    pub fn row_at(reading: *const Reading, named: Thing, offset: u32) Texts.Range {
        const place = reading.text_place(named);
        return reading.frame.tree.texts.row_at(place.slot, place.box, offset);
    }

    /// All of them from the first one, for who counts them.
    pub fn rows(reading: *const Reading, named: Thing) RowRanges {
        const place = reading.text_place(named);
        return reading.frame.tree.texts.row_ranges(place.slot, place.box);
    }

    /// Where a caret before this byte of a field would be, in the window.
    pub fn caret_box(reading: *const Reading, named: Thing, offset: u32) scene.Rect {
        const place = reading.text_place(named);
        return reading.frame.tree.texts.caret_at(place.slot, place.box, offset);
    }

    /// The byte of a field that is closest to a point of the window.
    pub fn offset_at(reading: *const Reading, named: Thing, x: f32, y: f32) u32 {
        const place = reading.text_place(named);
        return reading.frame.tree.texts.offset_at(place.slot, place.box, x, y);
    }

    /// Null for what is not a field, and for one that keeps a secret.
    pub fn written(reading: *const Reading, named: Thing) ?Written {
        const told_of = reading.told(named.node) orelse return null;
        if (!told_of.role.is_written_in()) return null;
        const what = reading.kept(named.node).?;
        const text = what.text orelse return null;
        if (what.keys) |keys| if (keys.is_private) return null;
        const marks: Text.Marks = if (text.marks) |some| some.* else .{};
        const is_empty = told_of.states.is_empty;
        const bytes = if (is_empty) "" else text.bytes;
        const size: u32 = @intCast(bytes.len);
        return .{
            .bytes = bytes,
            .caret = if (marks.caret) |caret| @min(caret.offset, size) else null,
            .selection = if (marks.selection) |selection|
                .{ .start = @min(selection.start, size), .end = @min(selection.end, size) }
            else
                null,
        };
    }
};

pub const Things = struct {
    reading: *const Reading,
    walk: Walk,

    pub fn next(things: *Things) ?Thing {
        while (things.walk.next()) |node| {
            if (things.reading.is_thing(node)) return things.reading.thing(node);
        }
        return null;
    }
};

pub const Children = struct {
    reading: *const Reading,
    walk: Walk,

    pub fn next(children: *Children) ?Thing {
        while (children.walk.next()) |node| {
            children.reading.frame.update.nodes_walked += 1;
            if (!children.reading.is_thing(node)) continue;
            children.walk.skips = true;
            return children.reading.thing(node);
        }
        return null;
    }
};

/// Compares words with a text that has a space between each two, whatever their size.
const Match = struct {
    rest: []const u8,
    is_first: bool = true,
    is_other: bool = false,

    fn add(match: *Match, bytes: []const u8) void {
        if (bytes.len == 0 or match.is_other) return;
        if (!match.is_first) match.take(" ");
        match.take(bytes);
        match.is_first = false;
    }

    fn take(match: *Match, bytes: []const u8) void {
        if (!std.mem.startsWith(u8, match.rest, bytes)) {
            match.is_other = true;
        } else match.rest = match.rest[bytes.len..];
    }

    fn is_whole(match: *const Match) bool {
        return !match.is_other and match.rest.len == 0;
    }
};

/// Words, one after the other.
const Line = struct {
    room: []u8,
    size: u32 = 0,
    is_full: bool = false,

    fn add(line: *Line, bytes: []const u8) void {
        if (bytes.len == 0 or line.is_full) return;
        const space = @intFromBool(line.size > 0);
        const left = line.room.len - line.size;
        if (left <= space) return;
        var count = @min(bytes.len, left - space);
        // Not in the middle of a letter.
        while (count > 0 and count < bytes.len and bytes[count] & 0xc0 == 0x80) count -= 1;
        line.is_full = count < bytes.len;
        if (count == 0) return;
        if (space > 0) line.room[line.size] = ' ';
        @memcpy(line.room[line.size + space ..][0..count], bytes[0..count]);
        line.size += @intCast(space + count);
    }

    fn written(line: *const Line) []const u8 {
        return line.room[0..line.size];
    }
};
