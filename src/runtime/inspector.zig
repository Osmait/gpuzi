//! Points at something in a window and says which line of the code made it, inside of what it is,
//! how large it is and why (ADR 0063). Ctrl+Shift+I turns it on and off, also with the app in the
//! middle of anything: it never changes what the app has.
//!
//! What it shows is painted over the window from a frame of its own, so the tree of the app is the
//! same with it and without it.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const scene = @import("scene");
const stdx = @import("stdx");
const KeptInk = @import("kept_ink.zig").KeptInk;
const Panel = @import("inspector_panel.zig").Panel;
const Report = @import("inspector_report.zig").Report;
const Page = @import("inspector_panel.zig").Page;
const SourceLines = @import("source_lines.zig").SourceLines;
const panel_zig = @import("inspector_panel.zig");
const WindowIndex = stdx.WindowIndex;
const assert = stdx.assert;

const toggle = core.stroke("ctrl+shift+i");

pub const Inspector = struct {
    /// Of the panel, with room for nothing else.
    frame: core.Frame,
    kept_ink: KeptInk,
    panel: core.Entity(Panel),
    report: *Report,
    /// Who opened each element of the window, while it is looked at.
    origins: []stdx.Origin,
    lines: SourceLines,
    on_open: ?*const fn (file: []const u8, line: u32) void,
    folder_bytes: [std.fs.max_path_bytes]u8 = undefined,
    folder_size: u32 = 0,
    /// The window that is looked at. Null while it is off.
    window: ?WindowIndex = null,
    chosen: ?core.Thing = null,
    pointer: ?platform.Point = null,
    /// The moments that the app went through. Null when they are not wanted.
    history: ?*core.History,

    pub const Options = struct {
        /// Opens a file in the editor of who writes the app. Without it the place is only copied.
        on_open: ?*const fn (file: []const u8, line: u32) void = null,
        /// How many moments are kept, to go back to them. Null for none.
        history: ?core.History.Options = .{},
    };

    pub const kind: core.Kind = .of(Panel, 1);

    const limits: core.FrameLimits = .{
        .nodes = 256,
        .views = 4,
        .descriptions = 256,
        .text_size = 16 << 10,
        .texts = 128,
        .glyphs = 8 << 10,
        .text_parts = 4,
        .keys = 4,
        .scrolls = 1,
        .paints = 1,
        .grids = 1,
        .drawings = 1,
        .drawing_words = 16,
        .said = 4,
        .blocks = 128,
        .primitives = 8 << 10,
        .hit_areas = 128,
    };

    /// Apart from the app, which has only a pointer when nobody wants it.
    pub fn make(
        allocator: std.mem.Allocator,
        options: Options,
        store: *core.Store,
        app: core.FrameLimits,
    ) !*Inspector {
        const inspector = try allocator.create(Inspector);
        errdefer allocator.destroy(inspector);
        inspector.* = try .init(allocator, options, store, app);
        return inspector;
    }

    pub fn destroy(
        inspector: *Inspector,
        allocator: std.mem.Allocator,
        store: *core.Store,
    ) void {
        inspector.deinit(allocator, store);
        allocator.destroy(inspector);
    }

    /// `store` was made with `kind` among its own, and `app` are the limits of its windows.
    pub fn init(
        allocator: std.mem.Allocator,
        options: Options,
        store: *core.Store,
        app: core.FrameLimits,
    ) !Inspector {
        var own = limits;
        own.entities = app.entities;
        var frame: core.Frame = try .init(allocator, own, .{ .width = 0, .height = 0 });
        errdefer frame.deinit(allocator);
        var kept_ink: KeptInk = try .init(allocator, own.primitives);
        errdefer kept_ink.deinit(allocator);
        const report = try allocator.create(Report);
        errdefer allocator.destroy(report);
        report.* = .{};
        const origins = try stdx.reserve(allocator, stdx.Origin, app.descriptions);
        errdefer stdx.release(allocator, origins);
        const panel = store.create(Panel, .{ .data = .{ .report = report } }) catch unreachable;
        frame.set_root(panel.view());
        var history: ?*core.History = null;
        if (options.history) |wanted| {
            const made = try allocator.create(core.History);
            errdefer allocator.destroy(made);
            var asked = wanted;
            asked.left_out = kind.id;
            made.* = try .init(allocator, asked, store);
            store.history = made;
            history = made;
        }
        var inspector: Inspector = .{
            .frame = frame,
            .kept_ink = kept_ink,
            .panel = panel,
            .report = report,
            .origins = origins,
            .lines = .init(),
            .on_open = options.on_open,
            .history = history,
        };
        // Without it the paths are whole, and still right.
        const io = std.Options.debug_io;
        const size = std.process.currentPath(io, &inspector.folder_bytes) catch 0;
        inspector.folder_size = @intCast(size);
        return inspector;
    }

    pub fn deinit(
        inspector: *Inspector,
        allocator: std.mem.Allocator,
        store: *core.Store,
    ) void {
        if (inspector.history) |history| {
            history.deinit(allocator, store);
            allocator.destroy(history);
            store.history = null;
        }
        inspector.lines.deinit();
        stdx.release(allocator, inspector.origins);
        allocator.destroy(inspector.report);
        inspector.kept_ink.deinit(allocator);
        inspector.frame.deinit(allocator);
        inspector.* = undefined;
    }

    pub const Heard = enum {
        /// The app gets it.
        not_mine,
        mine,
        /// The place of the chosen element is wanted.
        open,
    };

    /// How much of the input it keeps from the app.
    pub const Keeps = enum {
        nothing,
        /// The keys and the mouse.
        most,
        /// The fingers too, because the app is stopped.
        everything,

        pub fn is_more_than(some: Keeps, other: Keeps) bool {
            return @backingInt(some) > @backingInt(other);
        }
    };

    pub fn keeps(inspector: *const Inspector) Keeps {
        if (inspector.window == null) return .nothing;
        return if (inspector.is_in_the_past()) .everything else .most;
    }

    /// `app` is the frame of the window that the input is for.
    pub fn hear(
        inspector: *Inspector,
        window: WindowIndex,
        input: platform.Input,
        state: *const platform.InputState,
        app: *core.Frame,
        store: *core.Store,
    ) Heard {
        if (input == .key_pressed) if (input.key_pressed.stroke) |stroke| {
            if (std.meta.eql(stroke, toggle)) {
                inspector.leave_the_past(store);
                inspector.turn(if (inspector.window == null) window else null, state, store);
                return .mine;
            }
        };
        // At another moment nothing of now is for the app, in any of its windows.
        if (inspector.window != window) return if (inspector.is_in_the_past()) .mine else .not_mine;
        inspector.pointer = state.pointer;
        switch (input) {
            .pointer_moved, .pointer_entered => inspector.follow(app, store),
            .pointer_left => {},
            .button_pressed => |button| if (button == .left) return inspector.press_at(app, store),
            .button_released => {},
            .key_pressed, .key_repeated => |press| return inspector.press_key(press, app, store),
            .key_released, .text_written => {},
            // The wheel is of the app, to get to what is out of sight.
            .scrolled, .pinched, .slid, .pushed => return .not_mine,
            // At another moment nothing of now is for the app.
            else => if (!inspector.is_in_the_past()) return .not_mine,
        }
        return .mine;
    }

    /// Whether the app is stopped, because another moment of it is seen. It is so from the start,
    /// when the one that is seen is still the last one.
    pub fn is_in_the_past(inspector: *const Inspector) bool {
        const history = inspector.history orelse return false;
        return history.seen != null;
    }

    /// Its number, or null when it is now.
    pub fn moment_seen(inspector: *const Inspector) ?u32 {
        return if (inspector.history) |history| history.seen else null;
    }

    /// After something ran.
    pub fn remember(inspector: *Inspector, store: *core.Store) void {
        if (inspector.history) |history| history.remember(store, store.timers.now_ns);
    }

    /// Back to the app as it is now.
    fn leave_the_past(inspector: *Inspector, store: *core.Store) void {
        if (!inspector.is_in_the_past()) return;
        inspector.go_to(store, std.math.maxInt(i32));
        inspector.history.?.go_on(store);
    }

    /// This many moments after the one that is seen, or as far as there are.
    fn go_to(inspector: *Inspector, store: *core.Store, steps: i32) void {
        const history = inspector.history.?;
        const seen: i64 = history.seen orelse return;
        const wanted = std.math.clamp(seen + steps, 0, history.count - 1);
        // Without room for what is not in that moment, it stays in this one.
        if (wanted != seen) _ = history.show(store, @intCast(wanted));
    }

    fn show_moments(inspector: *Inspector, store: *core.Store) void {
        const history = inspector.history orelse return;
        history.remember(store, store.timers.now_ns);
        if (history.count == 0) return;
        if (!history.show(store, history.count - 1)) return;
        inspector.change(store, .{ .page = .moments });
    }

    fn turn(
        inspector: *Inspector,
        window: ?WindowIndex,
        state: *const platform.InputState,
        store: *core.Store,
    ) void {
        inspector.window = window;
        inspector.chosen = null;
        inspector.pointer = state.pointer;
        inspector.change(store, .{ .is_held = false, .is_left = false, .page = .element });
    }

    const Change = struct {
        is_held: ?bool = null,
        is_left: ?bool = null,
        was_copied: bool = false,
        page: ?Page = null,
    };

    fn change(inspector: *Inspector, store: *core.Store, what: Change) void {
        var lease = store.lease(inspector.panel).?;
        defer lease.release();
        const state = &lease.value.state;
        if (what.is_held) |is_held| state.is_held = is_held;
        if (what.is_left) |is_left| state.is_left = is_left;
        if (what.page) |page| state.page = page;
        state.was_copied = what.was_copied;
    }

    fn holds(inspector: *const Inspector, store: *const core.Store) bool {
        return store.read(inspector.panel).?.state.is_held;
    }

    /// Chooses what is under the pointer, unless one is held.
    fn follow(inspector: *Inspector, app: *core.Frame, store: *core.Store) void {
        const at = inspector.pointer orelse return;
        inspector.frame.hover(.{ .x = at.x, .y = at.y });
        if (inspector.holds(store) or inspector.is_over_panel(at)) return;
        const inspection = app.inspect(store.source(), inspector.origins) orelse return;
        inspector.chosen = inspection.at(at.x, at.y);
        inspector.change(store, .{ .is_left = at.x > app.window.width / 2 });
    }

    fn is_over_panel(inspector: *const Inspector, at: platform.Point) bool {
        return inspector.frame.resolve(at.x, at.y) != null or
            inspector.frame.pointer_shape() == .pointer;
    }

    fn press_at(inspector: *Inspector, app: *core.Frame, store: *core.Store) Heard {
        const at = inspector.pointer orelse return .mine;
        if (inspector.is_over_panel(at)) {
            const handler = inspector.frame.resolve(at.x, at.y) orelse return .mine;
            _ = store.dispatch(handler);
            var lease = store.lease(inspector.panel).?;
            const wish = lease.value.state.wish;
            lease.value.state.wish = null;
            lease.release();
            switch (wish orelse return .mine) {
                .open => return .open,
                .view => |index| inspector.choose_view(index, app, store),
                .moment => |steps| inspector.go_to(store, steps),
                .go_on => inspector.go_on(store),
                .outer => |steps| if (steps <= inspector.report.around_count) {
                    inspector.chosen = inspector.report.around[steps - 1].thing;
                    inspector.change(store, .{ .is_held = true });
                },
            }
            return .mine;
        }
        const held = inspector.holds(store);
        inspector.change(store, .{ .is_held = !held and inspector.chosen != null });
        if (held) inspector.follow(app, store);
        return .mine;
    }

    /// One of the largest ones, as the panel says them. A view that nobody shows has no place.
    fn choose_view(inspector: *Inspector, index: u32, app: *core.Frame, store: *core.Store) void {
        const memory = &inspector.report.memory;
        if (index >= memory.view_count) return;
        const inspection = app.inspect(store.source(), inspector.origins) orelse return;
        const thing = inspection.of_view(memory.views[index].view) orelse return;
        inspector.chosen = thing;
        inspector.change(store, .{ .is_held = true, .page = .element });
    }

    fn page_of(inspector: *const Inspector, store: *const core.Store) Page {
        return store.read(inspector.panel).?.state.page;
    }

    /// It closed. If it was the one that is looked at, the app goes on from now.
    pub fn forget_window(inspector: *Inspector, window: WindowIndex, store: *core.Store) void {
        if (inspector.window != window) return;
        inspector.leave_the_past(store);
        inspector.window = null;
    }

    /// The app runs from the moment that is seen.
    fn go_on(inspector: *Inspector, store: *core.Store) void {
        inspector.history.?.go_on(store);
        inspector.window = null;
    }

    /// Whether the key was one of the moments.
    fn press_in_the_past(
        inspector: *Inspector,
        symbol: stdx.Symbol,
        store: *core.Store,
    ) void {
        switch (symbol) {
            .left => inspector.go_to(store, -1),
            .right => inspector.go_to(store, 1),
            .page_up => inspector.go_to(store, -10),
            .page_down => inspector.go_to(store, 10),
            .home => inspector.go_to(store, std.math.minInt(i32)),
            .end => inspector.go_to(store, std.math.maxInt(i32)),
            .enter => inspector.go_on(store),
            else => if (symbol == stdx.Symbol.of('t')) {
                inspector.leave_the_past(store);
                inspector.change(store, .{ .page = .element });
            },
        }
    }

    fn press_key(
        inspector: *Inspector,
        said: platform.KeyPress,
        app: *core.Frame,
        store: *core.Store,
    ) Heard {
        const stroke = said.stroke orelse return .mine;
        if (!std.meta.eql(stroke.modifiers, .{})) return .mine;
        const symbol = stroke.symbol;
        if (symbol == .escape) {
            inspector.leave_the_past(store);
            inspector.window = null;
            return .mine;
        }
        if (inspector.is_in_the_past()) {
            inspector.press_in_the_past(symbol, store);
            return .mine;
        }
        if (symbol == stdx.Symbol.of('t')) {
            inspector.show_moments(store);
            return .mine;
        }
        if (symbol == stdx.Symbol.of('m')) {
            const is_there = inspector.page_of(store) == .memory;
            inspector.change(store, .{ .page = if (is_there) .element else .memory });
            return .mine;
        }
        if (symbol == .enter) return if (inspector.chosen != null) .open else .mine;
        const inspection = app.inspect(store.source(), inspector.origins) orelse return .mine;
        const chosen = inspector.chosen orelse inspection.root();
        if (!inspection.has(chosen)) return .mine;
        const next = switch (symbol) {
            .up => inspection.outer(chosen),
            .down => if (inspector.chosen == null) chosen else inspection.first_inside(chosen),
            .left => inspection.previous(chosen),
            .right => inspection.next(chosen),
            else => return .mine,
        };
        inspector.chosen = next orelse chosen;
        const box = inspection.bounds(inspector.chosen.?);
        inspector.change(store, .{
            .is_held = true,
            .is_left = box.x + box.width / 2 > app.window.width / 2,
        });
        return .mine;
    }

    /// The place was copied, or opened.
    pub fn say_copied(inspector: *Inspector, store: *core.Store) void {
        inspector.change(store, .{ .was_copied = true });
    }

    /// What the window shows now of the inspector, in its own units. The frame of the app was just
    /// built, so whatever was chosen may be somewhere else, or gone.
    pub fn build(
        inspector: *Inspector,
        app: *core.Frame,
        store: *core.Store,
    ) []const scene.Primitive {
        inspector.report.clear();
        if (app.inspect(store.source(), inspector.origins)) |inspection| {
            if (inspector.chosen) |chosen| if (!inspection.has(chosen)) {
                inspector.chosen = null;
            };
            if (inspector.chosen) |chosen| inspector.report.fill(
                &inspection,
                store,
                &inspector.lines,
                inspector.folder_bytes[0..inspector.folder_size],
                chosen,
            );
        }
        switch (inspector.page_of(store)) {
            .element => {},
            .memory => inspector.report.fill_memory(app, store),
            .moments => if (inspector.history) |history| {
                inspector.report.fill_moments(history, store);
            },
        }
        const frame = &inspector.frame;
        frame.text_maker = app.text_maker;
        frame.set_scale(app.pixels_per_unit);
        frame.resize(app.window);
        frame.mark(inspector.panel.view());
        switch (frame.build(store.source())) {
            // Nobody waits for it: it goes to the screen inside of the frame of the app.
            .prepared => |number| {
                frame.submit(number);
                const is_shown = frame.present(number);
                assert(is_shown);
            },
            // A window too small for it, or words that do not fit. The last one stays.
            .nothing, .refused => {},
        }
        return frame.scene.items();
    }
};
