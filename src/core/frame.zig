//! One window's worth of retained content, and the frames made from it.
//!
//! Whoever uses it says what changed with `mark`, `resize` and `set_root`, asks for a frame with
//! `build`, and tells what becomes of it with `submit`, `present` and `discard`. `scene` is what
//! the last frame looks like. `resolve` answers clicks with what the user is looking at, which is
//! the last frame presented and not the last one built.
//!
//! Keys go the same way: to the one that has the focus in the last frame presented (ADR 0020).
//!
//! What can be seen, `scene` and the hit areas, is replaced only by a frame that fits completely.

const std = @import("std");
const layout = @import("layout");
const scene = @import("scene");
const stdx = @import("stdx");
const Action = @import("shortcuts.zig").Action;
const Dragged = @import("keys.zig").Dragged;
const Hovered = @import("keys.zig").Hovered;
const insides_max = @import("keys.zig").insides_max;
const Pinched = @import("keys.zig").Pinched;
const Pushed = @import("keys.zig").Pushed;
const Pressed = @import("keys.zig").Pressed;
const ElementId = @import("keys.zig").ElementId;
const Focus = @import("keys.zig").Focus;
const Keys = @import("keys.zig").Keys;
const Handler = @import("handler.zig").Handler;
const HandlerOf = @import("handler.zig").HandlerOf;
const Pointed = @import("keys.zig").Pointed;
const Fingerprint = @import("texts.zig").Fingerprint;
const HitArea = paint.HitArea;
const Limits = @import("limits.zig").Limits;
const Refusal = @import("limits.zig").Refusal;
const Source = @import("element.zig").Source;
const goes_along = @import("scroll.zig").goes_along;
const Block = @import("measured.zig").Block;
const RowPlace = @import("measured.zig").RowPlace;
const Extent = @import("scroll.zig").Extent;
const RepeatedKeys = @import("repeated_key.zig").RepeatedKeys;
const Rows = @import("scroll.zig").Rows;
const ScrollEntry = @import("scroll.zig").Entry;
const ScrollRef = @import("scroll.zig").Ref;
const Track = @import("scroll.zig").Track;
const ScrollAxis = @import("scroll.zig").Axis;
const Stop = @import("keys.zig").Stop;
const modal_in = @import("keys.zig").modal_in;
const part_from_modal = @import("keys.zig").part_from_modal;
const stops_zig = @import("stops.zig");
const TextMaker = @import("texts.zig").TextMaker;
const Tree = @import("tree.zig").Tree;
const Struck = @import("keys.zig").Struck;
const Typed = @import("keys.zig").Typed;
const Update = @import("tree_update.zig").Update;
const Inspection = @import("inspecting.zig").Inspection;
const UsageWalk = @import("usage.zig").UsageWalk;
const Origin = stdx.Origin;
const Reading = @import("reading.zig").Reading;
const Walk = @import("tree.zig").Walk;
const none = @import("tree.zig").none;
const paint = @import("tree_paint.zig");
const assert = stdx.assert;

/// Frames given to the compositor that are not on screen yet. The same two as in A15.
pub const submitted_max = 2;

/// Above this many changed views, going through all of them once is simpler and not slower.
const alone_max = 8;
/// A view with no more shapes than this is always tried alone.
const alone_least = 64;
/// In the numbers of the views that were painted alone, and in no other.
const alone_mark = 1 << 63;

/// Every frame has its own. A later frame has a greater one.
pub const Number = u64;

pub const State = enum {
    /// Built, and nobody has taken it to draw it yet.
    prepared,
    submitted,
    /// The one the user sees. Its hit areas answer the clicks.
    presented,
    /// Retired or discarded. It holds nothing.
    gone,
};

pub const Result = union(enum) {
    /// Nothing changed, or nothing has changed since the last refusal.
    nothing,
    /// `scene` has what to draw. Give the number to `submit`.
    prepared: Number,
    /// The previous frame stays.
    refused: Refusal,
};

/// A frame on its way to the screen or on it. Its areas are its own, because `scene` and the areas
/// next to it already belong to a later one.
const Shot = struct {
    number: Number = 0,
    /// Where each view that floats is, and who is told of a press outside of all of them.
    floats: [paint.Painter.floats_max]Float = undefined,
    float_count: u32 = 0,
    state: enum { free, submitted, presented } = .free,
    areas: []HitArea,
    area_count: u32 = 0,
    stops: []Stop,
    stop_count: u32 = 0,
    /// Which of them is modal, or `none`.
    modal: u32 = none,
    /// Which list of the frame it has.
    stops_version: u64 = 0,
    /// When what it shows was prepared. The nodes that were made later are not in it.
    epoch: u64 = 0,
};

const shots_count = submitted_max + 1;
/// One for each shot, one for the last frame built and one to write the next one.
const lists_count = shots_count + 2;

/// A view that floats in the scene: where it is, in units of the app, where its primitives start,
/// and who is told of a press outside of it.
pub const Float = struct {
    box: scene.Rect,
    first: u32,
    on_outside: ?Handler,
    /// Whether the pointer has something to do in it. If not, a popup that shows it lets the
    /// pointer through.
    takes_input: bool,
};

/// Who heard last that the pointer is over it.
const HoverTold = struct {
    id: ElementId,
    handler: HandlerOf(Hovered),
    /// It was told that the pointer went away, because of a press.
    is_hushed: bool = false,

    fn gone(told: HoverTold) ?Handler {
        return if (told.is_hushed) null else with_over(told.handler, false);
    }
};

fn with_over(handler: HandlerOf(Hovered), is_over: bool) Handler {
    var hovered: Hovered = @bitCast(handler.argument);
    hovered.is_over = is_over;
    return handler.with(hovered);
}

/// An element that knows that the pointer is inside it.
const Inside = struct { id: ElementId, handler: HandlerOf(Hovered) };

/// Who is told that the pointer left, from the inside out, and then who is told that it came, from
/// the outside in.
pub const InsideNews = struct {
    handlers: [2 * insides_max]Handler = undefined,
    count: u32 = 0,

    pub fn items(news: *const InsideNews) []const Handler {
        return news.handlers[0..news.count];
    }

    fn add(news: *InsideNews, handler: Handler) void {
        assert(news.count < news.handlers.len);
        news.handlers[news.count] = handler;
        news.count += 1;
    }
};

/// Who takes what is dragged from another program.
pub const DropTarget = struct {
    id: ElementId,
    kind: stdx.DropKind,
    handler: Handler,
    on_over: ?HandlerOf(Hovered),

    /// Who has to be told that it is over it, or that it is not any more.
    pub fn told(target: DropTarget, is_over: bool) ?Handler {
        return with_over(target.on_over orelse return null, is_over);
    }
};

/// In the order in which they have to be told.
pub const HoverNews = struct { gone: ?Handler = null, come: ?Handler = null };

/// How far a wheel turned.
pub const Distance = struct { x: f32 = 0, y: f32 = 0 };

/// The bar of something that scrolls, while a button holds it.
pub const GrabbedThumb = struct {
    scroll: ScrollRef,
    axis: ScrollAxis,
    /// Where the pointer was on that axis, and how far the content had moved.
    from: f32,
    offset: f64,
    /// The same as a part of all of it, for a list that does not know how long it is.
    done: f64,
};

/// The views that floated in a frame that a press fell outside of.
pub const Outside = struct {
    handlers: [paint.Painter.floats_max]Handler = undefined,
    count: u32 = 0,
};

/// Where a whole frame is written. It takes the place of what is seen only if all of it fits.
const Next = struct { scene: scene.Scene, areas: []HitArea, stops: []Stop };

/// What a point of a text means: the closest place for the caret, or the letter under it.
pub const Near = enum { caret, letter };
pub const LaidText = struct { size: u32, start: u32 = 0, end: u32 = 0 };
/// Who wants to know where its text is pressed, and where that is, in bytes.
pub const PointedAt = struct { handler: HandlerOf(Pointed), offset: u32 };

/// What an input method is composing in the element with the focus. Nobody has written it yet.
const Composition = struct {
    storage: [stdx.Composed.size_max]u8 = undefined,
    size: u32 = 0,
    caret: ?stdx.Composed.Range = null,
    /// How many times it was put to an end. The input method starts again each time.
    session: u32 = 0,

    pub fn composed(composition: *const Composition) stdx.Composed {
        return .{
            .text = composition.storage[0..composition.size],
            .caret = composition.caret,
        };
    }
};

pub const Pointer = struct { x: f32, y: f32 };

/// What is to be seen of something that scrolls: one of its rows, or what is that far from its
/// start. Or the whole of an element, in everything that scrolls around it.
pub const Reveal = struct {
    list: ElementId,
    row: u32 = 0,
    offset: ?[2]f64 = null,
    is_whole: bool = false,
    /// What shows the list changed in the same turn, so `row` is one of those that it has now.
    /// `Store.take_reveals` says it, because the frame hears of the change after the wish.
    is_of_new_rows: bool = false,
};

/// What somebody asked to see, once for each list.
pub const Reveals = struct {
    all: [reveals_max]Reveal = undefined,
    count: u32 = 0,

    /// The last row asked of a list is the one that counts. When too many lists are asked at once,
    /// the first one is forgotten.
    pub fn add(reveals: *Reveals, wish: Reveal) void {
        for (reveals.all[0..reveals.count]) |*each| if (std.meta.eql(each.list, wish.list)) {
            each.* = wish;
            return;
        };
        if (reveals.count == reveals_max) {
            std.mem.copyForwards(Reveal, reveals.all[0 .. reveals_max - 1], reveals.all[1..]);
            reveals.count -= 1;
        }
        reveals.all[reveals.count] = wish;
        reveals.count += 1;
    }

    pub fn take(reveals: *Reveals) Reveals {
        defer reveals.count = 0;
        return reveals.*;
    }

    pub fn items(reveals: *const Reveals) []const Reveal {
        return reveals.all[0..reveals.count];
    }
};

/// Two lists side by side are usual, and more are rare.
pub const reveals_max = 8;

/// The caret of a text goes up or down by rows as they are seen, also where a line wraps.
pub const RowMove = struct {
    id: ElementId,
    /// Down when more than zero.
    rows: i32,
    /// What is selected grows up to there.
    extends: bool,
    /// The caret of the app, which the frame may not have seen yet.
    from: u32,
    /// The text of the app: `Fingerprint.hash` and size. When the frame has another one, it has to
    /// be laid out first.
    text_hash: u64,
    text_size: u32,
};

fn middle_of(rect: scene.Rect) f32 {
    return rect.y + rect.height / 2;
}

/// Where the last move of rows left a caret, and the column it keeps.
const RowGoal = struct { id: ElementId, text: Fingerprint, x: f32, offset: u32 };

const Followed = struct { id: ElementId, offset: u32, text: Fingerprint };

pub const Frame = struct {
    limits: Limits,
    /// Goes ahead of what is seen when a frame fits here and then not in the scene.
    tree: Tree,
    update: Update,
    engine: layout.Engine,
    /// What the last frame built looks like.
    scene: scene.Scene,
    areas: []HitArea,
    area_count: u32 = 0,
    stops: []Stop,
    stop_count: u32 = 0,
    /// Grows each time that the list is written.
    stops_version: u64 = 1,
    /// Some view was described since then.
    stops_are_due: bool = true,
    /// What each view says about its stops is about that list, and not about one that was refused.
    stops_are_known: bool = false,
    next: Next,
    /// Where all the lists of areas and stops are.
    areas_all: []HitArea,
    stops_all: []Stop,
    shots: [shots_count]Shot,
    /// Views whose shapes may have changed in the frame being built.
    repaints: []u32,
    repaints_count: u32 = 0,
    root: ?stdx.Handle = null,
    window: layout.Size,
    window_laid_out: layout.Size = .{ .width = -1, .height = -1 },
    /// The scene shows what the tree holds, so a view may be painted again alone.
    is_composed: bool = false,
    /// Something happened since the last attempt. Without it, nothing is tried again.
    has_changed: bool = false,
    /// The last attempt, if it was refused.
    refusal: ?Refusal = null,
    newest: Number = 0,
    prepared: ?Number = null,
    /// What `scene` holds will not reach the screen unless it gets another frame.
    is_owed: bool = false,
    /// Needed as soon as some element has a text.
    text_maker: ?TextMaker = null,
    focus: Focus = .{},
    composition: Composition = .{},
    /// The last frame that was built when somebody asked for the focus.
    focus_asked: Number = 0,
    /// Something has scrolled since the last attempt.
    has_scrolled: bool = false,
    /// Where the mouse is, or null when it is somewhere else.
    pointer: ?Pointer = null,
    /// Something else is under the mouse since the last attempt.
    has_hovered: bool = false,
    hover_told: ?HoverTold = null,
    /// Who heard two fingers begin, until they end.
    pinching: ?ElementId = null,
    /// Who knows that the pointer is inside, from the inside out.
    insides: [insides_max]Inside = undefined,
    insides_count: u32 = 0,
    /// The views that the last whole frame left out, because nobody sees them.
    unseen_count: u32 = 0,
    /// And the blocks of shapes that it left out in the others.
    unseen_blocks_count: u32 = 0,
    /// The views that it took from the frame before as they were, each with all that is inside.
    taken_count: u32 = 0,
    /// How many times the whole window was put together.
    wholes_count: u64 = 0,
    /// How many times a view was painted alone.
    alones_count: u64 = 0,
    /// The views that floated in the last whole frame. Their primitives are after all the others.
    floats: [paint.Painter.floats_max]u32 = undefined,
    float_count: u32 = 0,
    /// And where they were then.
    float_places: [paint.Painter.floats_max]Float = undefined,
    /// The views where something looks as if the mouse was over it.
    lit: []stdx.Handle,
    lit_count: u32 = 0,
    /// When what `scene` shows was prepared.
    epoch_seen: u64 = 0,
    /// Rows of lists that were not in any frame yet.
    reveals: Reveals = .{},
    /// It has the focus because somebody asked, and the next layout brings it to where it is seen.
    focus_to_show: ?ElementId = null,
    /// Lists that a view asked the place of when they had none.
    placeless: []ElementId,
    placeless_count: u32 = 0,
    /// The app or the window changed something since the last layout. A list that is at another
    /// place then is not there because of what its view said of the one before.
    is_moved_from_outside: bool = false,
    /// Where a caret that goes up and down wants to be, so that after a short line it comes back
    /// to its column. It counts while the caret is where the last move left it.
    row_goal: ?RowGoal = null,
    /// The caret of the focus when it was last shown, so that it is followed only when it moves.
    followed: ?Followed = null,
    /// Of the screen, for what may only move in whole ones.
    pixels_per_unit: f32 = 1,
    /// The view of a list that is as tall as its rows, until somebody takes it.
    endless_list: ?stdx.Handle = null,
    /// The same for one that never has enough rows.
    restless_list: ?stdx.Handle = null,
    /// Elements of a view that are taken for each other, for a debug build to say it.
    repeated_keys: RepeatedKeys,
    /// How many stops were given to the frames that were submitted, for tests.
    stops_copied_count: u64 = 0,
    /// How the last frame was painted, for tests and measurements.
    painted: enum { nothing, some_views, everything } = .nothing,

    pub fn init(
        allocator: std.mem.Allocator,
        limits: Limits,
        window: layout.Size,
    ) std.mem.Allocator.Error!Frame {
        check_size(window);
        var tree: Tree = try .init(allocator, limits);
        errdefer tree.deinit(allocator);
        var update: Update = try .init(allocator, limits);
        errdefer update.deinit(allocator);
        var engine: layout.Engine = try .init_unwritten(allocator, limits.nodes);
        errdefer engine.deinit(allocator);
        var target: scene.Scene = try .init(allocator, limits.primitives);
        errdefer target.deinit(allocator);
        var target_next: scene.Scene = try .init(allocator, limits.primitives);
        errdefer target_next.deinit(allocator);
        const repaints = try allocator.alloc(u32, limits.views);
        errdefer allocator.free(repaints);
        // One inside the other, so there is at most one for each depth.
        const lit = try allocator.alloc(stdx.Handle, limits.view_depth);
        errdefer allocator.free(lit);
        // Each list that may come has room, so none of those that wait for one is forgotten.
        const placeless = try allocator.alloc(ElementId, limits.scrolls);
        errdefer allocator.free(placeless);
        var repeated_keys: RepeatedKeys = try .init(allocator, limits);
        errdefer repeated_keys.deinit(allocator);
        const areas = try allocator.alloc(HitArea, lists_count * limits.hit_areas);
        errdefer allocator.free(areas);
        const stops = try allocator.alloc(Stop, lists_count * limits.keys);
        var shots: [shots_count]Shot = undefined;
        for (&shots, 2..) |*shot, position| {
            shot.* = .{
                .areas = areas[position * limits.hit_areas ..][0..limits.hit_areas],
                .stops = stops[position * limits.keys ..][0..limits.keys],
            };
        }
        return .{
            .limits = limits,
            .tree = tree,
            .update = update,
            .engine = engine,
            .scene = target,
            .areas = areas[0..limits.hit_areas],
            .stops = stops[0..limits.keys],
            .next = .{
                .scene = target_next,
                .areas = areas[limits.hit_areas..][0..limits.hit_areas],
                .stops = stops[limits.keys..][0..limits.keys],
            },
            .areas_all = areas,
            .stops_all = stops,
            .shots = shots,
            .repaints = repaints,
            .lit = lit,
            .placeless = placeless,
            .repeated_keys = repeated_keys,
            .window = window,
        };
    }

    pub fn deinit(frame: *Frame, allocator: std.mem.Allocator) void {
        frame.tree.deinit(allocator);
        frame.update.deinit(allocator);
        frame.engine.deinit(allocator);
        frame.scene.deinit(allocator);
        frame.next.scene.deinit(allocator);
        allocator.free(frame.areas_all);
        allocator.free(frame.stops_all);
        allocator.free(frame.repaints);
        allocator.free(frame.lit);
        allocator.free(frame.placeless);
        frame.repeated_keys.deinit(allocator);
        frame.* = undefined;
    }

    // What changed.

    /// The view that fills the window.
    pub fn set_root(frame: *Frame, view: stdx.Handle) void {
        if (frame.root != null and std.meta.eql(frame.root.?, view)) return;
        frame.root = view;
        frame.has_changed = true;
    }

    pub fn resize(frame: *Frame, window: layout.Size) void {
        check_size(window);
        if (std.meta.eql(frame.window, window)) return;
        frame.window = window;
        frame.has_changed = true;
        frame.is_moved_from_outside = true;
        for (frame.tree.scrolls.entries) |*entry| {
            if (entry.is_live and entry.lacks_rows(window.height)) frame.mark_again(entry.id.view);
        }
    }

    /// The view of a list that would need all of its rows, because nothing says how tall it is. It
    /// is told once for each list, which shows only its first rows.
    pub fn take_endless_list(frame: *Frame) ?stdx.Handle {
        defer frame.endless_list = null;
        return frame.endless_list;
    }

    /// The view of a list that asked for more rows frame after frame, and still lacks some. It is
    /// told once for each list, which waits for something to happen before it asks again.
    pub fn take_restless_list(frame: *Frame) ?stdx.Handle {
        defer frame.restless_list = null;
        return frame.restless_list;
    }

    /// A key that two elements of a view have, although one of them is looked for by it. Each one
    /// is told once, and only in a debug build.
    pub fn take_repeated_key(frame: *Frame) ?ElementId {
        defer frame.repeated_keys.found = null;
        return frame.repeated_keys.found;
    }

    /// The content of `view` changed. A view that is not open needs no frame.
    pub fn mark(frame: *Frame, view: stdx.Handle) void {
        frame.is_moved_from_outside = true;
        frame.mark_again(view);
    }

    /// The same because of where things are now, and not of something that the app changed.
    fn mark_again(frame: *Frame, view: stdx.Handle) void {
        const is_open = frame.tree.mark(view);
        // It may be a view that did not fit and now does.
        if (is_open or frame.refusal != null) frame.has_changed = true;
    }

    // Building.

    pub fn build(frame: *Frame, source: Source) Result {
        const root = frame.root orelse return .nothing;
        const has_changed = frame.has_changed;
        // Also when it changed back before anybody drew it.
        frame.has_changed = false;
        if (has_changed and frame.is_behind(root)) {
            frame.refusal = frame.attempt(source, root);
            if (frame.refusal) |refusal| return .{ .refused = refusal };
            // What scrolled to show the caret is already in this one. Only views that were marked
            // meanwhile, such as a list that needs other rows, want another.
            frame.has_changed = frame.is_behind(root);
            return frame.publish();
        }
        return if (frame.is_owed) frame.publish() else .nothing;
    }

    /// The window for who does not see it, as it was laid out last. Null while something in it is
    /// about to change: after the next frame it can be read. It lasts until then.
    pub fn read(frame: *Frame, source: Source) ?Reading {
        const root = frame.root orelse return null;
        if (frame.tree.root == none or frame.is_behind(root)) return null;
        return .of(frame, source, null);
    }

    /// The same as `read` gave before, without asking any view. Null when somebody described
    /// something meanwhile. Whoever asks knows that no code of the app ran: what is described may
    /// point into what it changes.
    pub fn read_again(frame: *Frame, known: Reading.Known) ?Reading {
        if (known.clear_count != frame.update.builder.clear_count) return null;
        const root = frame.root orelse return null;
        if (frame.is_behind(root)) return null;
        return .{
            .frame = frame,
            .is_whole = known.is_whole,
            .clear_count = known.clear_count,
            .modal = frame.modal_node(),
            .has_leaving = frame.has_leaving(),
        };
    }

    /// How much each view takes, for who writes the app. Null before the first frame.
    pub fn usages(frame: *const Frame) ?UsageWalk {
        return .of(&frame.tree);
    }

    /// The same for who looks at the elements themselves, and at the code that made them. `origins`
    /// has as many as the limit of descriptions.
    pub fn inspect(frame: *Frame, source: Source, origins: []Origin) ?Inspection {
        const root = frame.root orelse return null;
        if (frame.tree.root == none or frame.is_behind(root)) return null;
        assert(origins.len >= frame.limits.descriptions);
        return .{ .reading = .of(frame, source, origins), .origins = origins };
    }

    fn is_behind(frame: *const Frame, root: stdx.Handle) bool {
        if (frame.tree.marked_count > 0 or !frame.is_composed) return true;
        if (frame.has_scrolled or frame.has_hovered) return true;
        if (!std.meta.eql(frame.window, frame.window_laid_out)) return true;
        return !std.meta.eql(frame.tree.views[frame.tree.root].handle, root);
    }

    /// A frame that was prepared and not submitted is replaced by this one.
    fn publish(frame: *Frame) Result {
        frame.newest += 1;
        frame.prepared = frame.newest;
        frame.is_owed = false;
        return .{ .prepared = frame.newest };
    }

    /// Null when everything fitted and `scene` is the new one.
    fn attempt(frame: *Frame, source: Source, root: stdx.Handle) ?Refusal {
        const tree = &frame.tree;
        const update = &frame.update;
        const root_changes = tree.root == none or
            !std.meta.eql(tree.views[tree.root].handle, root);
        update.prepare(tree, source, .{
            .root = root,
            .view_depth = frame.limits.view_depth,
            .text_maker = frame.text_maker,
            .focus = frame.focus.current,
            .composed = frame.composition.composed(),
            .window_height = frame.window.height,
        }) catch |failure| switch (failure) {
            error.Refused => return update.refusal,
        };
        update.validate(tree) catch |failure| switch (failure) {
            error.Refused => return update.refusal,
        };

        // From here on only painting may refuse. The tree keeps the change, `is_composed` says
        // that nobody has seen it, and the next attempt paints it.
        var needs_layout = update.commit(tree, &frame.engine);
        const is_resized = !std.meta.eql(frame.window, frame.window_laid_out);
        if (root_changes or is_resized) frame.is_composed = false;
        if (root_changes or update.described().len > 0) frame.stops_are_due = true;
        if (is_resized) needs_layout = true;
        frame.window_laid_out = frame.window;

        frame.repaints_count = 0;
        for (update.described()) |view| {
            frame.add_repaint(view.slot);
            frame.repeated_keys.look(tree, view.slot);
        }
        frame.light();
        const described_count = frame.repaints_count;
        if (needs_layout) {
            const root_node = tree.views[tree.root].root;
            frame.engine.compute(tree.links(), root_node, frame.window);
            for (frame.engine.changed[0..frame.engine.changed_count]) |node| {
                frame.add_repaint(tree.nodes.items(.owner)[node]);
                frame.mark_measured(node);
            }
        }
        frame.place_rows();
        frame.follow_caret();
        frame.settle_scrolls(needs_layout);
        frame.repaint(described_count);
        if (frame.compose()) |refusal| return refusal;
        tree.drawings.publish();
        return null;
    }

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
    fn place_rows(frame: *Frame) void {
        const tree = &frame.tree;
        if (tree.scrolls.used_count == 0) return;
        for (tree.scrolls.entries) |*entry| {
            if (!entry.is_live) continue;
            const rows = entry.scroll.rows orelse continue;
            const own = rows.own orelse continue;
            const padding = tree.nodes.items(.style)[entry.node].padding;
            const rect = frame.engine.rects[entry.node];
            const block = frame.block_of(entry, rows);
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

    /// Now that everything has its size, brings each thing that scrolls inside its limits. A list
    /// may have more rows without any change in those that are described.
    fn settle_scrolls(frame: *Frame, is_laid_out: bool) void {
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
            const rect = frame.engine.rects[entry.node];
            var down: Extent = .{
                .viewport = @max(0, rect.height - padding.top - padding.bottom),
                .start = entry.down.start,
                .end = entry.down.end,
            };
            var across: Extent = .{
                .viewport = @max(0, rect.width - padding.left - padding.right),
                .end = entry.across.end,
            };
            if (is_laid_out) {
                const corner = frame.content_corner(entry.node);
                down.end = corner.y - padding.top;
                across.end = corner.x - padding.left;
            }
            if (entry.scroll.rows) |rows| down = entry.extent_of(rows, down.viewport);
            var moves = entry.settle(down, across, frame.pixels_per_unit);
            if (frame.show_wished(entry)) {
                moves = entry.settle(down, across, frame.pixels_per_unit) or moves;
            }
            if (frame.hold_rows(entry)) moves = true;
            if (moves) frame.add_repaint(tree.nodes.items(.owner)[entry.node]);
            if (is_laid_out and entry.is_endless() and !frame.has_limit(entry)) {
                if (!entry.is_told) frame.endless_list = entry.id.view;
                entry.is_told = true;
                continue;
            }
            if (is_from_outside) entry.told_count = 0;
            frame.renew_place(entry, .layout);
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
            if (frame.row_place(list) != null) frame.mark_again(list.view);
        }
        for (frame.reveals.take().items()) |wish| {
            if (wish.is_whole) {
                if (frame.node_with_key(wish.list)) |node| frame.reveal_node(node);
                continue;
            }
            // If it is not here by now, it does not exist.
            if (tree.scrolls.find(wish.list) != null) frame.reveal_row(wish);
        }
    }

    /// The row that was asked for before this description, which is here now. True when the list
    /// moved.
    fn show_wished(frame: *const Frame, entry: *ScrollEntry) bool {
        const rows = entry.scroll.rows orelse return false;
        if (rows.own == null or entry.measured.aim != null) return false;
        const wished = entry.measured.wished(rows.count) orelse return false;
        entry.measured.wish = null;
        const row = frame.block_of(entry, rows).row_at(wished) orelse return false;
        const top = entry.measured.block_top;
        return entry.down.reveal(top + row.top, top + row.bottom);
    }

    /// True when the bar of a list has to be painted again.
    fn hold_rows(frame: *Frame, entry: *ScrollEntry) bool {
        const rows = entry.scroll.rows orelse return false;
        if (rows.own == null or entry.measured.aim != null) return false;
        const block = frame.block_of(entry, rows);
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

    /// The views that no longer have anything under the mouse, and the ones that have it now. The
    /// shapes stay where they were, so they are painted again as if they had been described.
    fn light(frame: *Frame) void {
        const tree = &frame.tree;
        if (frame.has_hovered) {
            for (frame.lit[0..frame.lit_count]) |view| {
                if (tree.find_shown(view)) |slot| frame.add_repaint(slot);
            }
        }
        frame.lit_count = 0;
        var at = tree.hovered;
        while (at != none) : (at = tree.nodes.items(.parent)[at]) {
            if (!tree.nodes.items(.look)[at].is_lit()) continue;
            const slot = tree.nodes.items(.owner)[at];
            if (frame.has_hovered) frame.add_repaint(slot);
            const view = tree.views[slot].handle;
            const count = frame.lit_count;
            if (count > 0 and std.meta.eql(frame.lit[count - 1], view)) continue;
            frame.lit[count] = view;
            frame.lit_count += 1;
        }
        frame.has_hovered = false;
    }

    fn add_repaint(frame: *Frame, slot: u32) void {
        const view = &frame.tree.views[slot];
        if (view.repainted == frame.update.epoch) return;
        view.repainted = frame.update.epoch;
        frame.repaints[frame.repaints_count] = slot;
        frame.repaints_count += 1;
    }

    /// Writes the shapes of the views in the list, and forgets the ones that were already right.
    /// The first ones were described, so how they look may have changed and not their shapes.
    fn repaint(frame: *Frame, described_count: u32) void {
        var kept: u32 = 0;
        for (frame.repaints[0..frame.repaints_count], 0..) |slot, position| {
            const changed = paint.repaint(&frame.tree, frame.engine.rects, slot);
            if (!changed and position >= described_count) continue;
            frame.repaints[kept] = slot;
            kept += 1;
        }
        for (frame.repaints[0..frame.repaints_count]) |slot| paint.spread_reach(&frame.tree, slot);
        frame.repaints_count = kept;
    }

    /// The only step after `commit` that may refuse. What is seen stays as it was then.
    fn compose(frame: *Frame) ?Refusal {
        if (frame.is_composed and frame.compose_alone()) {
            frame.epoch_seen = frame.update.epoch;
            frame.painted = .some_views;
            frame.place_floats();
            return null;
        }
        const last = frame.last_painted();
        frame.is_composed = false;
        frame.wholes_count += 1;
        frame.touch();
        const root = frame.tree.root;
        const window: scene.Rect = .{
            .x = 0,
            .y = 0,
            .width = frame.window.width,
            .height = frame.window.height,
        };
        const next = &frame.next;
        next.scene.clip_count = 0;
        next.scene.clear();
        next.scene.push_clip(window);
        const place = &frame.tree.views[root].place;
        const since_last = if (last == null) 0 else place.since;
        place.* = .{
            .clip = paint.clip_of(&next.scene),
            .clip_depth = 1,
            .whole = frame.wholes_count,
            .since = frame.wholes_count,
            .since_last = since_last,
        };
        var writer = frame.painter(&next.scene, .write);
        writer.last = last;
        writer.areas = next.areas;
        const has_new_stops = frame.stops_are_due;
        const stop_count = if (has_new_stops) frame.gather_stops() else frame.stop_count;
        if (writer.compose(&frame.tree, root)) |refusal| return refusal;
        if (writer.compose_floats(&frame.tree)) |refusal| return refusal;
        assert(writer.primitive_count == next.scene.count);
        next.scene.pop_clip();
        std.mem.swap(scene.Scene, &frame.scene, &next.scene);
        std.mem.swap([]HitArea, &frame.areas, &next.areas);
        if (has_new_stops) std.mem.swap([]Stop, &frame.stops, &next.stops);
        frame.area_count = writer.area_count;
        frame.stop_count = stop_count;
        if (has_new_stops) frame.settle_stops();
        frame.float_count = writer.float_count;
        for (writer.floats[0..writer.float_count], 0..) |float, index| {
            frame.floats[index] = float.slot;
        }
        frame.unseen_count = writer.unseen_count;
        frame.unseen_blocks_count = writer.unseen_blocks_count;
        frame.taken_count = writer.taken_count;
        frame.is_composed = true;
        frame.epoch_seen = frame.update.epoch;
        frame.painted = .everything;
        frame.place_floats();
        return null;
    }

    /// Null when it is not complete. What floated in it is after everything else, so the rest has
    /// the places that it would have without it (`Place.holds_float`).
    fn last_painted(frame: *const Frame) ?paint.Painter.Last {
        if (!frame.is_composed) return null;
        return .{
            .primitives = frame.scene.items(),
            .areas = frame.areas[0..frame.area_count],
        };
    }

    /// The stops of the whole window, for the next frame. Returns how many there are.
    fn gather_stops(frame: *Frame) u32 {
        var gathering: stops_zig.Gathering = .{
            .tree = &frame.tree,
            .list = frame.next.stops,
            .last = if (frame.stops_are_known) frame.stops else null,
            .touched = frame.wholes_count,
        };
        // Until what is painted with them fits.
        frame.stops_are_known = false;
        gathering.everything();
        return gathering.count;
    }

    /// Writes the ones of some views where they were.
    fn renew_stops(frame: *Frame, slots: []const u32) void {
        assert(frame.stops_are_known);
        for (slots) |slot| {
            const place = frame.tree.views[slot].stops;
            var gathering: stops_zig.Gathering = .{
                .tree = &frame.tree,
                .list = frame.stops,
                .count = place.first,
                .last = frame.stops,
                // The ones inside that changed are in `slots` too, and later.
                .touched = std.math.maxInt(u64),
            };
            gathering.inside(slot);
            assert(gathering.count == place.first + place.count);
        }
        frame.settle_stops();
    }

    fn settle_stops(frame: *Frame) void {
        frame.stops_version += 1;
        frame.stops_are_due = false;
        frame.stops_are_known = true;
    }

    /// Marks the views that changed and the ones around them.
    fn touch(frame: *Frame) void {
        const tree = &frame.tree;
        for (frame.repaints[0..frame.repaints_count]) |slot| {
            var at = slot;
            while (tree.views[at].touched != frame.wholes_count) {
                tree.views[at].touched = frame.wholes_count;
                const mount = tree.views[at].mount;
                if (mount == none) break;
                at = tree.nodes.items(.owner)[mount];
            }
        }
    }

    /// How many places this view moved in the list of shapes since it was painted, with the ones
    /// around it.
    fn shift_around(frame: *const Frame, slot: u32) i32 {
        const tree = &frame.tree;
        var shift: i32 = 0;
        var at = slot;
        while (tree.views[at].mount != none) {
            at = tree.nodes.items(.owner)[tree.views[at].mount];
            shift += tree.views[at].place.shift;
        }
        return shift;
    }

    /// Whether the place of a view is where it is in `scene`. It is not when it was skipped
    /// together with others.
    fn has_place(frame: *const Frame, slot: u32) bool {
        const tree = &frame.tree;
        var at = slot;
        while (tree.views[at].mount != none) {
            const outer = tree.nodes.items(.owner)[tree.views[at].mount];
            if (tree.views[at].place.whole != tree.views[outer].place.since) return false;
            at = outer;
        }
        return tree.views[at].place.whole == frame.wholes_count;
    }

    const Pass = enum { count, write };

    fn painter(frame: *const Frame, target: *scene.Scene, pass: Pass) paint.Painter {
        return .{
            .target = target,
            .areas = if (pass == .write) frame.areas else null,
            .clip_scrolls = @splat(.nobody),
            .whole = frame.wholes_count,
        };
    }

    /// Paints the changed views over what they had, when each one takes the same room as before.
    /// This is what keeps a change in one row of a long list from costing the whole list. False
    /// when that is not possible, and then nothing was written.
    fn compose_alone(frame: *Frame) bool {
        const slots = frame.repaints[0..frame.repaints_count];
        if (slots.len > alone_max) return false;
        // The outer ones first, because they say where the inner ones are.
        std.sort.insertion(u32, slots, &frame.tree, is_less_deep);
        for (slots) |slot| {
            var storage: [2]scene.Primitive = undefined;
            if (!frame.has_place(slot)) return false;
            // It is counted and then written, so with most of the window in it that takes longer
            // than writing the window.
            const count = frame.tree.views[slot].place.primitive_count;
            if (count > alone_least and count > frame.scene.count / 2) return false;
            var counter = frame.painter(undefined, .count);
            if (frame.compose_view(&counter, slot, &storage) != null) return false;
            // The views in those blocks would go on believing that they are where they were.
            const skips_views = counter.unseen_blocks_count > 0;
            if (skips_views and frame.tree.views[slot].inner_count > 0) return false;
            // What floats inside may have moved with it, or be gone, and its primitives are after
            // everything else. With one float, only what is inside of it is painted alone. With
            // more, one may be inside another, and nothing is.
            if (counter.float_count > 0 or frame.float_count > 1) return false;
            if (frame.float_count == 1 and !frame.is_inside_float(slot)) return false;
            const place = frame.tree.views[slot].place;
            if (counter.primitive_count != place.primitive_count) return false;
            if (counter.area_count != place.area_count) return false;
            if (frame.stops_are_due and !stops_zig.has_as_many(&frame.tree, slot)) return false;
        }
        if (frame.stops_are_due) frame.renew_stops(slots);
        for (slots) |slot| {
            // The one around it was just painted, and it is not seen any more.
            if (!frame.has_place(slot)) continue;
            const place = frame.tree.views[slot].place;
            const shift = frame.shift_around(slot);
            const first = paint.moved(place.primitive_first, shift);
            const room = frame.scene.primitives[first..][0..place.primitive_count];
            var writer = frame.painter(undefined, .write);
            // What is inside of it now has to be found from it, and what is left out must not. So
            // each time has a number of its own, which is none of those of the whole window.
            frame.alones_count += 1;
            writer.whole = alone_mark | frame.alones_count;
            writer.primitive_first = first;
            writer.area_first = place.area_first;
            // While it is painted, its place is where it is now, and not where it was then.
            const painted = &frame.tree.views[slot].place;
            painted.primitive_first = first;
            const refusal = frame.compose_view(&writer, slot, room);
            assert(refusal == null);
            painted.primitive_first = place.primitive_first;
            painted.since = writer.whole;
            // What is inside says now where it is.
            painted.shift = -shift;
            assert(writer.primitive_count == place.primitive_count);
            assert(writer.area_count == place.area_count);
        }
        return true;
    }

    fn compose_view(
        frame: *Frame,
        view_painter: *paint.Painter,
        slot: u32,
        room: []scene.Primitive,
    ) ?Refusal {
        const place = frame.tree.views[slot].place;
        assert(place.clip_depth > 0);
        // As if the clips around the view had just been pushed. Only the last one is ever read.
        var part: scene.Scene = .{ .primitives = room, .clip_count = place.clip_depth };
        part.clips[place.clip_depth - 1] = place.clip;
        view_painter.target = &part;
        view_painter.clip_scrolls[place.clip_depth - 1] = place.scroll;
        return view_painter.compose(&frame.tree, slot);
    }

    fn is_inside_float(frame: *const Frame, slot: u32) bool {
        const tree = &frame.tree;
        var at = slot;
        while (true) {
            for (frame.floats[0..frame.float_count]) |float| if (float == at) return true;
            const mount = tree.views[at].mount;
            if (mount == none) return false;
            at = tree.nodes.items(.owner)[mount];
        }
    }

    fn is_less_deep(tree: *Tree, left: u32, right: u32) bool {
        return tree.views[left].depth < tree.views[right].depth;
    }

    // What becomes of a frame.

    /// The frame is on its way to the screen. At most `submitted_max` may be at the same time.
    pub fn submit(frame: *Frame, number: Number) void {
        assert(frame.prepared != null);
        assert(frame.prepared.? == number);
        assert(frame.can_submit());
        const shot = for (&frame.shots) |*shot| {
            if (shot.state == .free) break shot;
        } else @panic("no room for the areas of a frame");
        shot.number = number;
        shot.state = .submitted;
        shot.epoch = frame.epoch_seen;
        shot.float_count = frame.float_count;
        @memcpy(shot.floats[0..shot.float_count], frame.float_places[0..frame.float_count]);
        shot.area_count = frame.area_count;
        @memcpy(shot.areas[0..shot.area_count], frame.areas[0..frame.area_count]);
        if (shot.stops_version != frame.stops_version) {
            shot.stops_version = frame.stops_version;
            shot.stop_count = frame.stop_count;
            @memcpy(shot.stops[0..shot.stop_count], frame.stops[0..frame.stop_count]);
            part_from_modal(shot.stops[0..shot.stop_count]);
            shot.modal = modal_in(shot.stops[0..shot.stop_count]);
            frame.stops_copied_count += shot.stop_count;
        }
        frame.prepared = null;
    }

    pub fn can_submit(frame: *const Frame) bool {
        var count: u32 = 0;
        for (frame.shots) |shot| count += @intFromBool(shot.state == .submitted);
        return count < submitted_max;
    }

    /// The user sees this frame from now on. The ones before it are retired, also the ones that
    /// were never shown. False when the news is late and a newer one is already there.
    pub fn present(frame: *Frame, number: Number) bool {
        const shown = frame.find_shot(number) orelse return false;
        if (shown.state == .presented) return false;
        for (&frame.shots) |*shot| {
            if (shot.number < number) shot.state = .free;
        }
        shown.state = .presented;
        const before = frame.focus.current;
        const wanted = frame.focus.wanted;
        frame.focus.settle(shown.stops[0..shown.stop_count], number > frame.focus_asked);
        frame.mark_focus(before);
        frame.show_wanted(wanted);
        // Something else may have come under a mouse that is still.
        frame.settle_hover();
        return true;
    }

    /// The frame will never be shown, for example because the window has another size. If it was
    /// the last one, the next `build` offers its content again. False when there is nothing to
    /// discard, because it was shown or is gone.
    pub fn discard(frame: *Frame, number: Number) bool {
        assert(number <= frame.newest);
        if (frame.prepared != null and frame.prepared.? == number) {
            frame.prepared = null;
        } else {
            const shot = frame.find_shot(number) orelse return false;
            if (shot.state == .presented) return false;
            shot.state = .free;
        }
        if (number == frame.newest) frame.is_owed = true;
        return true;
    }

    pub fn state_of(frame: *Frame, number: Number) State {
        assert(number > 0);
        assert(number <= frame.newest);
        if (frame.prepared != null and frame.prepared.? == number) return .prepared;
        const shot = frame.find_shot(number) orelse return .gone;
        return if (shot.state == .presented) .presented else .submitted;
    }

    fn find_shot(frame: *Frame, number: Number) ?*Shot {
        for (&frame.shots) |*shot| {
            if (shot.state != .free and shot.number == number) return shot;
        }
        return null;
    }

    /// What the user is looking at, or null before the first frame.
    fn presented(frame: *const Frame) ?*const Shot {
        return for (&frame.shots) |*shot| {
            if (shot.state == .presented) break shot;
        } else null;
    }

    /// Whether something is leaving in the last frame that was put together.
    pub fn has_leaving(frame: *const Frame) bool {
        for (frame.stops[0..frame.stop_count]) |*stop| if (stop.is_leaving) return true;
        return false;
    }

    /// What is modal in the last frame that was put together, or `none`.
    pub fn modal_node(frame: *const Frame) u32 {
        const index = modal_in(frame.stops[0..frame.stop_count]);
        if (index == none) return none;
        return frame.node_of_stop(&frame.stops[index]) orelse none;
    }

    /// Null over what is out of what is modal. What is leaving is passed over.
    fn area_at(frame: *const Frame, x: f32, y: f32) ?*const HitArea {
        const shot = frame.presented() orelse return null;
        // The last one drawn is on top.
        var index = shot.area_count;
        while (index > 0) {
            index -= 1;
            const area = &shot.areas[index];
            if (!area.contains(x, y)) continue;
            if (area.stop != none and shot.stops[area.stop].is_gone) continue;
            if (shot.modal == none) return area;
            return if (area.stop == none or shot.stops[area.stop].is_behind) null else area;
        }
        return null;
    }

    /// The views that float in `scene`, in the order of their primitives, which are after all the
    /// others. One ends where the next one starts.
    pub fn floats_in_scene(frame: *const Frame) []const Float {
        return frame.float_places[0..frame.float_count];
    }

    /// Who is told of a press anywhere, when the window loses the focus.
    pub fn every_float(frame: *const Frame) Outside {
        var outside: Outside = .{};
        const shot = frame.presented() orelse return outside;
        for (shot.floats[0..shot.float_count]) |float| {
            outside.handlers[outside.count] = float.on_outside orelse continue;
            outside.count += 1;
        }
        return outside;
    }

    /// Who is told of a press at this point, in what the user is looking at: when there are views
    /// that float, and it is outside of all of them, the elements that float them.
    pub fn outside_floats(frame: *const Frame, x: f32, y: f32) Outside {
        const shot = frame.presented() orelse return .{};
        for (shot.floats[0..shot.float_count]) |float| {
            const box = float.box;
            const inside = x >= box.x and x < box.x + box.width and
                y >= box.y and y < box.y + box.height;
            if (inside) return .{};
        }
        return frame.every_float();
    }

    /// Who is told that the focus left this element: those that float something from inside of it,
    /// unless the focus went into that.
    pub fn left_floats(frame: *const Frame, before: ElementId) Outside {
        var outside: Outside = .{};
        const now = frame.focus.current orelse return outside;
        const from = frame.node_of(before) orelse return outside;
        const to = frame.node_of(now);
        for (frame.floats[0..frame.float_count]) |slot| {
            const mount = frame.tree.views[slot].mount;
            if (mount == none or !frame.is_around(from, mount)) continue;
            if (to) |some| if (frame.is_around(mount, some)) continue;
            outside.handlers[outside.count] = frame.tree.nodes.items(.on_click)[mount] orelse
                continue;
            outside.count += 1;
        }
        return outside;
    }

    /// Whether a node is inside of another one, or is that one, through the views too.
    fn is_around(frame: *const Frame, outer: u32, inner: u32) bool {
        var at = inner;
        while (at != none) : (at = frame.tree.nodes.items(.parent)[at]) {
            if (at == outer) return true;
        }
        return false;
    }

    fn place_floats(frame: *Frame) void {
        const tree = &frame.tree;
        for (frame.floats[0..frame.float_count], 0..) |slot, index| {
            const view = &tree.views[slot];
            assert(view.mount != none);
            var box: scene.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 };
            if (view.root != none) {
                // From where it was painted, as the painter did.
                const rect = frame.engine.rects[view.root];
                box = .{
                    .x = view.place.origin.x + rect.x,
                    .y = view.place.origin.y + rect.y,
                    .width = rect.width,
                    .height = rect.height,
                };
            }
            frame.float_places[index] = .{
                .box = box,
                .first = paint.moved(view.place.primitive_first, frame.shift_around(slot)),
                .on_outside = tree.nodes.items(.on_click)[view.mount],
                .takes_input = frame.takes_input(slot),
            };
        }
    }

    /// Whether something in a view that floats answers the pointer, or somebody waits for the
    /// pointer to come to it.
    fn takes_input(frame: *const Frame, slot: u32) bool {
        const tree = &frame.tree;
        const view = &tree.views[slot];
        // A press inside does not close it, so it must not go to what is behind either.
        if (tree.nodes.items(.on_click)[view.mount] != null) return true;
        if (view.stops.count > 0) return true;
        const areas = frame.areas[view.place.area_first..][0..view.place.area_count];
        for (areas) |*area| {
            if (area.handler != null or area.hovered != none) return true;
            if (area.scroll != ScrollRef.nobody) return true;
        }
        // With `on_hover` it goes as soon as the pointer leaves what is around it, and `on_inside`
        // is for what stays while the pointer is in it. The closest one says which.
        var at = view.mount;
        while (at != none) : (at = tree.nodes.items(.parent)[at]) {
            if (tree.nodes.items(.keys)[at] == none) continue;
            const keys = tree.keyed_of(at).keys;
            if (keys.on_inside != null) return true;
            if (keys.on_hover != null) return false;
        }
        return false;
    }

    /// Who answers a click at this point of the window, in what the user is looking at.
    pub fn resolve(frame: *const Frame, x: f32, y: f32) ?Handler {
        const area = frame.area_at(x, y) orelse {
            const shot = frame.presented() orelse return null;
            if (shot.modal == none) return null;
            const node = frame.node_of_stop(&shot.stops[shot.modal]) orelse return null;
            return frame.tree.keyed_of(node).keys.on_click_outside;
        };
        return area.handler;
    }

    // The mouse over something (ADR 0029).

    /// Where the mouse is now, or null when it left.
    pub fn hover(frame: *Frame, pointer: ?Pointer) void {
        frame.pointer = pointer;
        frame.settle_hover();
    }

    /// Its window closed. What it has stays, for when it opens again.
    pub fn leave(frame: *Frame) void {
        frame.end_composition();
        frame.pinching = null;
        frame.hold(false);
        frame.hover(null);
    }

    /// The left button went down where the mouse is, or up anywhere.
    pub fn hold(frame: *Frame, is_down: bool) void {
        const tree = &frame.tree;
        const before = tree.pressed;
        tree.pressed = if (is_down) tree.hovered else none;
        if (tree.pressed == before) return;
        // Only what is under the mouse looks pressed, and that is painted again when the mouse
        // goes.
        var at = tree.hovered;
        while (at != none) : (at = tree.nodes.items(.parent)[at]) {
            if (!tree.nodes.items(.look)[at].marks.has_lit_paint) continue;
            frame.has_hovered = true;
            frame.has_changed = true;
            return;
        }
    }

    /// What is under the mouse in what the user is looking at. The tree may be ahead of it: then
    /// what is already gone does not count, nor what took its place.
    fn settle_hover(frame: *Frame) void {
        const before = frame.tree.hovered;
        const now = frame.find_hovered();
        frame.tree.hovered = now;
        // Over something else that looks the same, such as a button that does not answer anymore.
        if (frame.tree.find_lit(now) == frame.tree.find_lit(before)) return;
        frame.has_hovered = true;
        frame.has_changed = true;
    }

    /// Who has to be told that the pointer went away, and who that it came. To ask after each
    /// input and each frame shown.
    pub fn take_hover_news(frame: *Frame) HoverNews {
        const told = frame.hover_told;
        frame.hover_told = frame.find_hearing();
        const now = &(frame.hover_told orelse {
            return .{ .gone = if (told) |before| before.gone() else null };
        });
        if (told) |before| if (std.meta.eql(before.id, now.id)) {
            now.is_hushed = before.is_hushed;
            return .{};
        };
        return .{
            .gone = if (told) |before| before.gone() else null,
            .come = with_over(now.handler, true),
        };
    }

    /// It is asked at the same time as `take_hover_news`.
    pub fn take_inside_news(frame: *Frame) InsideNews {
        var news: InsideNews = .{};
        var now: [insides_max]Inside = undefined;
        const count = frame.find_insides(&now);
        for (frame.insides[0..frame.insides_count]) |*before| {
            if (!has_inside(now[0..count], before.id)) news.add(with_over(before.handler, false));
        }
        var at = count;
        while (at > 0) {
            at -= 1;
            if (has_inside(frame.insides[0..frame.insides_count], now[at].id)) continue;
            news.add(with_over(now[at].handler, true));
        }
        frame.insides = now;
        frame.insides_count = count;
        return news;
    }

    fn has_inside(insides: []const Inside, id: ElementId) bool {
        for (insides) |*inside| if (std.meta.eql(inside.id, id)) return true;
        return false;
    }

    fn find_insides(frame: *const Frame, room: *[insides_max]Inside) u32 {
        const pointer = frame.pointer orelse return 0;
        var count: u32 = 0;
        var around = frame.outwards(pointer.x, pointer.y);
        while (around.next()) |found| {
            const handler = found.keys.on_inside orelse continue;
            if (count == room.len) break;
            room[count] = .{ .id = found.id, .handler = handler };
            count += 1;
        }
        return count;
    }

    /// A press counts as going away, until the pointer comes over something else. Gives who has to
    /// be told.
    pub fn hush_hover(frame: *Frame) ?Handler {
        const told = &(frame.hover_told orelse return null);
        const handler = told.gone();
        told.is_hushed = true;
        return handler;
    }

    fn find_hearing(frame: *const Frame) ?HoverTold {
        const pointer = frame.pointer orelse return null;
        var around = frame.outwards(pointer.x, pointer.y);
        while (around.next()) |found| {
            // It may not hear any more, in a frame that is on its way.
            return .{ .id = found.id, .handler = found.keys.on_hover orelse continue };
        }
        return null;
    }

    /// The shape of the pointer over what the user is looking at: the one of the closest node that
    /// says one.
    pub fn pointer_shape(frame: *const Frame) stdx.PointerShape {
        if (frame.pointer) |pointer| if (frame.area_at(pointer.x, pointer.y)) |area| {
            if (area.is_link) return .pointer;
            if (area.thumb != null) return .default;
        };
        const nodes = frame.tree.nodes;
        var at = frame.tree.hovered;
        while (at != none) : (at = nodes.items(.parent)[at]) {
            const shape = nodes.items(.look)[at].pointer;
            if (shape != .default) return shape;
        }
        return .default;
    }

    fn find_hovered(frame: *const Frame) u32 {
        const pointer = frame.pointer orelse return none;
        const shot = frame.presented() orelse return none;
        const area = frame.area_at(pointer.x, pointer.y) orelse return none;
        if (area.hovered == none) return none;
        const nodes = frame.tree.nodes;
        // Also when nobody shows it any more.
        if (frame.tree.views[nodes.items(.owner)[area.hovered]].is_kept) return none;
        const made = nodes.items(.made)[area.hovered];
        return if (made <= shot.epoch) area.hovered else none;
    }

    // Scrolling (ADR 0021).

    /// A wheel that turns at this point, over what the user is looking at. Positive is down and to
    /// the right. Each axis moves the closest thing that still can that way.
    pub fn scroll(frame: *Frame, x: f32, y: f32, distance: Distance) void {
        const area = frame.area_at(x, y) orelse return;
        _ = frame.scroll_until(area.scroll, frame.scroll_end(area.scroll), distance);
    }

    /// Where a wheel stops going outwards: at what is modal, or at the window.
    fn scroll_end(frame: *Frame, innermost: ScrollRef) ScrollRef {
        const shot = frame.presented() orelse return .nobody;
        if (shot.modal == none) return .nobody;
        const node = frame.node_of_stop(&shot.stops[shot.modal]) orelse return .nobody;
        return frame.scroll_outside(innermost, node);
    }

    /// Gives back what nobody took.
    fn scroll_until(frame: *Frame, from: ScrollRef, end: ScrollRef, distance: Distance) Distance {
        const scrolls = &frame.tree.scrolls;
        var rest = distance;
        if (distance.y != 0) if (scrolls.move(from, end, .down, distance.y)) |entry| {
            frame.scrolled(entry);
            rest.y = 0;
        };
        if (distance.x != 0) if (scrolls.move(from, end, .across, distance.x)) |entry| {
            frame.scrolled(entry);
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
        var around = frame.outwards(x, y);
        const found = while (around.next()) |found| {
            if (found.keys.on_wheel == null) continue;
            if (held == found.keys.wheel_modifiers orelse held) break found;
        } else {
            _ = frame.scroll_until(area.scroll, frame.scroll_end(area.scroll), distance);
            return null;
        };
        const wanted = found.keys.wheel_modifiers orelse stdx.Modifiers{};
        const end = if (wanted != stdx.Modifiers{})
            area.scroll
        else
            frame.scroll_outside(area.scroll, found.node);
        const rest = frame.scroll_until(area.scroll, end, distance);
        if (rest.x == 0 and rest.y == 0) return null;
        const box = frame.bounds_of(found.node);
        return found.keys.on_wheel.?.with(.of(box, x, y, .{ rest.x, rest.y }));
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
            const block = frame.block_of(entry, entry.scroll.rows.?);
            entry.aim(&block, .{ .part = part });
            return frame.scrolled(entry);
        }
        const offset = grabbed.offset + moved / track.travel * (track.last() - track.start);
        if (track.move_to(offset)) frame.scrolled(entry);
    }

    /// How many pixels of its screen there are in a unit. With another number, what scrolled goes
    /// to whole pixels again.
    pub fn set_scale(frame: *Frame, pixels_per_unit: f32) void {
        assert(pixels_per_unit > 0);
        if (frame.pixels_per_unit == pixels_per_unit) return;
        frame.pixels_per_unit = pixels_per_unit;
        for (frame.tree.scrolls.entries) |*entry| if (entry.is_live) {
            frame.has_scrolled = true;
            frame.has_changed = true;
        };
    }

    fn scrolled(frame: *Frame, entry: *ScrollEntry) void {
        frame.has_scrolled = true;
        frame.has_changed = true;
        _ = frame.hold_rows(entry);
        entry.asked_count = 0;
        if (entry.lacks_rows(frame.window.height)) frame.mark_again(entry.id.view);
        frame.renew_place(entry, .move);
    }

    /// The view that was told which row is seen is described again when it is another one.
    fn renew_place(frame: *Frame, entry: *ScrollEntry, cause: enum { layout, move }) void {
        if (entry.told == null) return;
        const place = frame.row_place(entry.id);
        const is_new = switch (cause) {
            .layout => entry.has_new_place(place, .layout),
            .move => entry.has_new_place(place, .move),
        };
        if (is_new) frame.mark_again(entry.id.view);
    }

    /// As `row_place`, for a view that says something of it.
    pub fn tell_place(frame: *Frame, id: ElementId) ?RowPlace {
        const place = frame.row_place(id) orelse {
            frame.wait_for_place(id);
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
        return entry.row_place(&frame.block_of(entry, rows));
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
        if (wish.offset) |offset| return frame.scroll_to(entry, offset);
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
            const block = frame.block_of(entry, rows);
            const row = block.row_at(wish.row) orelse {
                const number = own.numbered_from + wish.row;
                const is_before = wish.row < rows.first;
                entry.aim(&block, if (is_before) .{ .first = number } else .{ .last = number });
                return frame.scrolled(entry);
            };
            entry.measured.aim = null;
            const top = entry.measured.block_top;
            if (entry.down.reveal(top + row.top, top + row.bottom)) frame.scrolled(entry);
            return;
        }
        const top = rows.top_of(wish.row);
        if (entry.down.reveal(top, top + rows.height)) frame.scrolled(entry);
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
        frame.scrolled(entry);
    }

    /// The same for an element, in everything that scrolls around it.
    fn reveal_node(frame: *Frame, node: u32) void {
        const rect = frame.engine.rects[node];
        const whole: scene.Rect = .{ .x = 0, .y = 0, .width = rect.width, .height = rect.height };
        frame.reveal_part(node, whole);
    }

    /// The same for a part of it, from its corner. What is around a view that floats does not
    /// scroll it.
    fn reveal_part(frame: *Frame, node: u32, part: scene.Rect) void {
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
                const has_down = goes_along(axes, .down) and
                    entry.down.reveal(start, start + part.height);
                const has_across = goes_along(axes, .across) and
                    entry.across.reveal(side, side + part.width);
                if (has_down or has_across) frame.scrolled(entry);
                top -= entry.down.offset;
                left -= entry.across.offset;
            }
            if (frame.floats_now(parent)) return;
            at = parent;
        }
    }

    /// Whether what this node shows is over the rest. One more than fit there is in its place.
    fn floats_now(frame: *const Frame, node: u32) bool {
        if (!frame.tree.floats(node)) return false;
        if (frame.float_count < frame.floats.len) return true;
        const slot = frame.tree.nodes.items(.mounted)[node];
        return std.mem.indexOfScalar(u32, &frame.floats, slot) != null;
    }

    pub fn node_of(frame: *const Frame, id: ElementId) ?u32 {
        const node = frame.node_with_key(id) orelse return null;
        return if (frame.tree.nodes.items(.keys)[node] != none) node else null;
    }

    /// The same for one that may hear nothing.
    fn node_with_key(frame: *const Frame, id: ElementId) ?u32 {
        // The key of an element without one.
        if (id.key == 0) return null;
        const slot = frame.tree.find_shown(id.view) orelse return null;
        const nodes = frame.tree.nodes;
        var walk: Walk = .{ .tree = &frame.tree, .root = frame.tree.views[slot].root };
        while (walk.next()) |node| {
            // What another view shows is never of this one.
            walk.skips = nodes.items(.mounted)[node] != none;
            assert(nodes.items(.owner)[node] == slot);
            if (nodes.items(.key)[node] == id.key) return node;
        }
        return null;
    }

    /// As `node_of`, without going through the view while the element is where it was painted.
    fn node_of_stop(frame: *const Frame, stop: *const Stop) ?u32 {
        const slot = frame.tree.find_shown(stop.id.view) orelse return null;
        const nodes = frame.tree.nodes;
        const is_there = nodes.items(.made)[stop.node] != std.math.maxInt(u64) and
            nodes.items(.owner)[stop.node] == slot and
            nodes.items(.key)[stop.node] == stop.id.key and
            nodes.items(.keys)[stop.node] != none;
        return if (is_there) stop.node else frame.node_of(stop.id);
    }

    // The mouse inside of a text.

    /// The handler that puts the caret one or more rows above or below, at the same column.
    /// Null when the element is not there. Where the rows are is known only for the text that was
    /// laid out last: for another one it refuses, and a frame has to be built.
    pub fn move_rows(frame: *Frame, wish: RowMove) error{NotLaidOut}!?Handler {
        const node = frame.node_of(wish.id) orelse return null;
        const nodes = frame.tree.nodes;
        const handler = frame.tree.keyed_of(node).keys.on_point orelse return null;
        const slot = nodes.items(.text)[node];
        if (slot == none) return error.NotLaidOut;
        const texts = &frame.tree.texts;
        const entry = &texts.entries[slot];
        const is_same = entry.fingerprint.hash == wish.text_hash and
            entry.fingerprint.size == wish.text_size;
        if (!is_same) return error.NotLaidOut;
        assert(wish.from <= wish.text_size);
        const box = frame.text_box_of(node, slot);
        const caret = texts.caret_at(slot, box, wish.from);
        var x = caret.x;
        if (frame.row_goal) |goal| {
            const is_kept = std.meta.eql(goal.id, wish.id) and
                std.meta.eql(goal.text, entry.fingerprint) and goal.offset == wish.from;
            if (is_kept) x = goal.x;
        }
        const y = texts.y_after(slot, box, middle_of(caret), wish.rows);
        const offset = if (y < box.y)
            0
        else if (y >= box.y + texts.height_of(slot, box))
            entry.fingerprint.size
        else
            texts.offset_at(slot, box, x, y);
        frame.row_goal = .{ .id = wish.id, .text = entry.fingerprint, .x = x, .offset = offset };
        const pointed: Pointed = .{ .offset = offset, .what = .press, .extends = wish.extends };
        return pointed.told_to(handler);
    }

    /// Scrolls whatever is around the focus to show the row of its caret, when the caret or the
    /// text changed. Scrolled away by other means, it stays away until then.
    fn follow_caret(frame: *Frame) void {
        const id = frame.focus.current orelse return;
        const node = frame.node_of(id) orelse return;
        const slot = frame.tree.nodes.items(.text)[node];
        if (slot == none) return;
        const texts = &frame.tree.texts;
        const entry = &texts.entries[slot];
        const at = entry.marks.caret orelse return;
        const seen: Followed = .{ .id = id, .offset = at.offset, .text = entry.fingerprint };
        if (std.meta.eql(frame.followed, seen)) return;
        frame.followed = seen;
        const box = frame.text_box_of(node, slot);
        const caret = texts.caret_in(slot, box).?;
        const row_height = @max(caret.height, entry.style.line_height * entry.style.size);
        const row_top = caret.y - (row_height - caret.height) / 2;
        const outer = frame.bounds_of(node);
        frame.reveal_part(node, .{
            .x = caret.x - outer.x,
            .y = row_top - outer.y,
            .width = caret.width,
            .height = row_height,
        });
    }

    /// The element at this point that wants to know where in its text it is pressed.
    pub fn pointed_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
        const area = frame.area_at(x, y) orelse return null;
        if (area.stop == none) return null;
        const stop = &frame.stops_shown()[area.stop];
        const id = stop.id;
        const node = frame.node_of_stop(stop) orelse return null;
        const keys = frame.tree.keyed_of(node).keys;
        return if (keys.on_point == null) null else id;
    }

    /// The closest element that wants to hear the pointer while the button is held, from the one
    /// under a point outwards. What hears the press by itself keeps it: a text that is pointed at,
    /// and what takes the focus.
    pub fn dragged_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
        var around = frame.outwards(x, y);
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

        fn next(around: *Outwards) ?Found {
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

    fn outwards(frame: *const Frame, x: f32, y: f32) Outwards {
        const area = frame.area_at(x, y);
        return .{ .frame = frame, .index = if (area) |some| some.stop else none };
    }

    /// Who wants to hear where the pointer is, with where it is in the element now. The element
    /// may be one frame ahead of what is seen, or gone.
    pub fn drag(frame: *const Frame, id: ElementId, x: f32, y: f32, what: Dragged.What) ?Handler {
        const node = frame.node_of(id) orelse return null;
        const keys = frame.tree.keyed_of(node).keys;
        const handler = keys.on_drag orelse return null;
        return handler.with(.of(frame.bounds_of(node), x, y, what));
    }

    /// The closest element, from the one under the point outwards, that takes one of these.
    pub fn drop_target(frame: *const Frame, x: f32, y: f32, kinds: stdx.DropKinds) ?DropTarget {
        var around = frame.outwards(x, y);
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
        var around = frame.outwards(x, y);
        while (around.next()) |found| if (found.keys.on_drag_out) |handler| return handler;
        return null;
    }

    /// Whether the window is pulled from here: the element under the point, or one around it, says
    /// so.
    pub fn moves_window(frame: *const Frame, x: f32, y: f32) bool {
        var around = frame.outwards(x, y);
        while (around.next()) |found| if (found.keys.moves_window) return true;
        return false;
    }

    /// Who hears a button that is not the left one: the closest element that asks, from the one
    /// under the point outwards.
    pub fn press(frame: *const Frame, x: f32, y: f32, button: Pressed.Button) ?Handler {
        var around = frame.outwards(x, y);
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
        if (what == .begin) frame.pinching = frame.pinched_at(x, y);
        const id = frame.pinching orelse return null;
        if (what == .end or what == .cancel) frame.pinching = null;
        // It may be gone, or not hear them any more.
        const node = frame.node_of(id) orelse return null;
        const handler = frame.tree.keyed_of(node).keys.on_pinch orelse return null;
        return handler.with(.of(frame.bounds_of(node), x, y, what, scale));
    }

    fn pinched_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
        var around = frame.outwards(x, y);
        while (around.next()) |found| if (found.keys.on_pinch != null) return found.id;
        return null;
    }

    /// Who wants to hear how hard the trackpad is pressed here: the closest element that asks. It
    /// hears the rest of that press, with `push`.
    pub fn pushed_at(frame: *const Frame, x: f32, y: f32) ?ElementId {
        var around = frame.outwards(x, y);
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
    ) ?Handler {
        const node = frame.node_of(id) orelse return null;
        const handler = frame.tree.keyed_of(node).keys.on_push orelse return null;
        return handler.with(.of(frame.bounds_of(node), at[0], at[1], depth, amount));
    }

    /// Who hears that the pointer moves here: the closest element that asks.
    pub fn move_over(frame: *const Frame, x: f32, y: f32) ?Handler {
        var around = frame.outwards(x, y);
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
    pub fn strike(frame: *const Frame, id: ElementId, struck: Struck) ?Handler {
        const node = frame.node_of(id) orelse return null;
        const handler = frame.tree.keyed_of(node).keys.on_key orelse return null;
        return handler.with(struck);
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
        const rest = frame.scroll_until(past.scroll, entry.outer, distance);
        return !std.meta.eql(rest, distance);
    }

    /// The text of an element as it was laid out last: how long it is, and which part of it an
    /// input method is composing.
    pub fn laid_text(frame: *const Frame, id: ElementId) ?LaidText {
        const node = frame.node_of(id) orelse return null;
        const slot = frame.tree.nodes.items(.text)[node];
        if (slot == none) return null;
        const entry = &frame.tree.texts.entries[slot];
        const composed = entry.marks.underline orelse return .{ .size = entry.fingerprint.size };
        return .{
            .size = entry.fingerprint.size,
            .start = composed.start,
            .end = composed.end,
        };
    }

    /// In the window, where its text is painted.
    pub fn text_box_of(frame: *const Frame, node: u32, slot: u32) scene.Rect {
        const padding = frame.tree.nodes.items(.style)[node].padding;
        const outer = frame.bounds_of(node);
        return .{
            .x = outer.x + padding.left - frame.tree.texts.entries[slot].shift,
            .y = outer.y + padding.top,
            .width = @max(0, outer.width - padding.left - padding.right),
            .height = @max(0, outer.height - padding.top - padding.bottom),
        };
    }

    /// A view that measures this element lays itself out by its size, which changed.
    fn mark_measured(frame: *Frame, node: u32) void {
        const tree = &frame.tree;
        const keyed = tree.nodes.items(.keys)[node];
        if (keyed == none) return;
        if (!tree.few.keys.items[keyed].keys.measures_size) return;
        const owner = tree.nodes.items(.owner)[node];
        frame.mark_again(tree.views[owner].handle);
    }

    /// Where an element is in the window as it was laid out last, with everything that scrolled
    /// around it: the first one of its view with that key. Null when it is not there. For what
    /// goes next to it, and for checks that click.
    pub fn bounds(frame: *const Frame, id: ElementId) ?scene.Rect {
        assert(id.key != 0);
        const slot = frame.tree.find_shown(id.view) orelse return null;
        const nodes = frame.tree.nodes;
        var walk: Walk = .{ .tree = &frame.tree, .root = frame.tree.views[slot].root };
        while (walk.next()) |node| {
            walk.skips = nodes.items(.mounted)[node] != none;
            assert(nodes.items(.owner)[node] == slot);
            if (nodes.items(.key)[node] == id.key) return frame.bounds_of(node);
        }
        return null;
    }

    /// In the window, with everything that has scrolled around it.
    pub fn bounds_of(frame: *const Frame, node: u32) scene.Rect {
        const nodes = frame.tree.nodes;
        const rects = frame.engine.rects;
        var result: scene.Rect = .{
            .x = 0,
            .y = 0,
            .width = rects[node].width,
            .height = rects[node].height,
        };
        var at = node;
        while (at != none) : (at = nodes.items(.parent)[at]) {
            result.x += rects[at].x;
            result.y += rects[at].y;
            const outer = nodes.items(.parent)[at];
            if (outer == none) break;
            const scroll_slot = nodes.items(.scroll)[outer];
            if (scroll_slot == none) continue;
            const entry = &frame.tree.scrolls.entries[scroll_slot];
            result.x -= entry.across.shift;
            result.y -= entry.down.shift;
        }
        return result;
    }

    // The focus, always in what the user is looking at.

    fn stops_shown(frame: *const Frame) []const Stop {
        const shot = frame.presented() orelse return &.{};
        return shot.stops[0..shot.stop_count];
    }

    /// Both views are described again, because they may show who has it.
    fn mark_focus(frame: *Frame, before: ?ElementId) void {
        if (std.meta.eql(before, frame.focus.current)) return;
        // It was about the other one.
        frame.composition.size = 0;
        frame.composition.session +%= 1;
        if (before) |id| frame.mark_again(id.view);
        if (frame.focus.current) |id| frame.mark_again(id.view);
    }

    pub fn move_focus(frame: *Frame, direction: Focus.Direction) void {
        const before = frame.focus.current;
        frame.focus.move(frame.stops_shown(), direction);
        frame.mark_focus(before);
        const id = frame.focus.current orelse return;
        // It may be gone already, in a frame that is on its way.
        if (frame.node_of(id)) |node| frame.reveal_node(node);
    }

    /// A press at this point gives the focus to what is there, if it takes it.
    pub fn press_focus(frame: *Frame, x: f32, y: f32) void {
        const area = frame.area_at(x, y) orelse return;
        const before = frame.focus.current;
        frame.focus.press(frame.stops_shown(), area.stop);
        frame.mark_focus(before);
    }

    /// For an element that may not be on the screen yet. It gets the focus in the first frame that
    /// shows it.
    pub fn ask_focus(frame: *Frame, id: ElementId) void {
        const before = frame.focus.current;
        frame.focus.ask(id);
        frame.focus_asked = frame.newest;
        // It may be there already, and then it does not wait for a frame.
        frame.focus.settle(frame.stops_shown(), false);
        frame.mark_focus(before);
        frame.show_wanted(id);
    }

    /// If what was asked for has the focus now, it has to be seen. The app may change what is
    /// around it in this same turn, as when it says what is wrong in a form, so it waits for the
    /// next layout.
    fn show_wanted(frame: *Frame, wanted: ?ElementId) void {
        const id = wanted orelse return;
        if (frame.focus.wanted != null or !std.meta.eql(frame.focus.current, id)) return;
        frame.focus_to_show = id;
        if (frame.tree.scrolls.used_count == 0) return;
        frame.has_scrolled = true;
        frame.has_changed = true;
    }

    /// In a text that somebody writes, what has to be seen is the caret. It may be taller than
    /// what is around it, and then its start says nothing.
    fn show_focus(frame: *Frame, id: ElementId) void {
        if (!std.meta.eql(frame.focus.current, id)) return;
        const node = frame.node_of(id) orelse return;
        const slot = frame.tree.nodes.items(.text)[node];
        const has_caret = slot != none and frame.tree.texts.entries[slot].marks.caret != null;
        if (!has_caret) return frame.reveal_node(node);
        frame.followed = null;
        frame.follow_caret();
    }

    pub fn answer(frame: *const Frame, action: Action) ?Handler {
        return frame.focus.answer(frame.stops_shown(), action);
    }

    pub fn write(frame: *const Frame, typed: Typed) ?Handler {
        return frame.focus.write(frame.stops_shown(), typed);
    }

    pub fn takes_whole(frame: *const Frame) bool {
        return frame.focus.takes_whole(frame.stops_shown());
    }

    /// Whether the element with the focus takes what is written.
    pub fn is_writing(frame: *const Frame) bool {
        const stops = frame.stops_shown();
        const index = frame.focus.index_in(stops) orelse return false;
        return stops[index].on_text != null;
    }

    /// What an input method shows now. Without anybody who writes there is no place for it.
    pub fn show_composition(frame: *Frame, composed: stdx.Composed) void {
        if (!frame.is_writing()) return;
        const composition = &frame.composition;
        const is_same = std.mem.eql(u8, composed.text, composition.composed().text) and
            std.meta.eql(composed.caret, composition.caret);
        if (is_same) return;
        composition.size = @intCast(composed.text.len);
        @memcpy(composition.storage[0..composition.size], composed.text);
        composition.caret = composed.caret;
        frame.mark(frame.focus.current.?.view);
    }

    /// For when the text goes on somewhere else. What was being composed is not written.
    pub fn end_composition(frame: *Frame) void {
        if (frame.composition.size == 0) return;
        frame.composition.size = 0;
        frame.composition.session +%= 1;
        frame.mark(frame.focus.current.?.view);
    }

    /// Where somebody writes, in the window: around the caret if there is one. Null when nobody
    /// does.
    pub fn writing_place(frame: *Frame) ?scene.Rect {
        if (!frame.is_writing()) return null;
        // It may be gone already, in a frame that is on its way.
        const node = frame.node_of(frame.focus.current.?) orelse return null;
        const slot = frame.tree.nodes.items(.text)[node];
        if (slot == none) return frame.bounds_of(node);
        const box = frame.text_box_of(node, slot);
        return frame.tree.texts.caret_in(slot, box) orelse frame.bounds_of(node);
    }

    /// Whether the element with the focus asked that nobody records what is written in it.
    pub fn is_focus_private(frame: *const Frame) bool {
        const stops = frame.stops_shown();
        const index = frame.focus.index_in(stops) orelse return false;
        return stops[index].is_private;
    }

    /// What a click on the element with the focus would run, for who presses it with a key.
    pub fn click_focus(frame: *const Frame) ?Handler {
        const shot = frame.presented() orelse return null;
        const index = frame.focus.index_in(shot.stops[0..shot.stop_count]) orelse return null;
        return shot.stops[index].on_click;
    }
};

fn check_size(window: layout.Size) void {
    assert(std.math.isFinite(window.width));
    assert(std.math.isFinite(window.height));
    assert(window.width >= 0);
    assert(window.height >= 0);
}
