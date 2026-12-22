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
const Panel = @import("inspector_panel.zig").Panel;
const Report = @import("inspector_report.zig").Report;
const SourceLines = @import("source_lines.zig").SourceLines;
const panel_zig = @import("inspector_panel.zig");
const assert = stdx.assert;

const toggle = core.stroke("ctrl+shift+i");

pub const Inspector = struct {
    /// Of the panel, with room for nothing else.
    frame: core.Frame,
    panel: core.Entity(Panel),
    report: *Report,
    /// Who opened each element of the window, while it is looked at.
    origins: []stdx.Origin,
    lines: SourceLines,
    on_open: ?*const fn (file: []const u8, line: u32) void,
    folder_bytes: [std.fs.max_path_bytes]u8 = undefined,
    folder_size: u32 = 0,
    /// The window that is looked at. Null while it is off.
    window: ?u8 = null,
    chosen: ?core.Thing = null,
    pointer: ?platform.Point = null,

    pub const Options = struct {
        /// Opens a file in the editor of who writes the app. Without it the place is only copied.
        on_open: ?*const fn (file: []const u8, line: u32) void = null,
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
        const report = try allocator.create(Report);
        errdefer allocator.destroy(report);
        report.* = .{};
        const origins = try allocator.alloc(stdx.Origin, app.descriptions);
        errdefer allocator.free(origins);
        const panel = store.create(Panel, .{ .data = .{ .report = report } }) catch unreachable;
        frame.set_root(panel.view());
        var inspector: Inspector = .{
            .frame = frame,
            .panel = panel,
            .report = report,
            .origins = origins,
            .lines = .init(),
            .on_open = options.on_open,
        };
        // Without it the paths are whole, and still right.
        const io = std.Options.debug_io;
        const size = std.process.currentPath(io, &inspector.folder_bytes) catch 0;
        inspector.folder_size = @intCast(size);
        return inspector;
    }

    pub fn deinit(inspector: *Inspector, allocator: std.mem.Allocator) void {
        inspector.lines.deinit();
        allocator.free(inspector.origins);
        allocator.destroy(inspector.report);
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

    /// `app` is the frame of the window that the input is for.
    pub fn hear(
        inspector: *Inspector,
        window: u8,
        input: platform.Input,
        state: *const platform.InputState,
        app: *core.Frame,
        store: *core.Store,
    ) Heard {
        if (input == .key_pressed) if (input.key_pressed.stroke) |stroke| {
            if (std.meta.eql(stroke, toggle)) {
                inspector.turn(if (inspector.window == null) window else null, state, store);
                return .mine;
            }
        };
        if (inspector.window != window) return .not_mine;
        inspector.pointer = state.pointer;
        switch (input) {
            .pointer_moved, .pointer_entered => inspector.follow(app, store),
            .pointer_left => {},
            .button_pressed => |button| if (button == .left) return inspector.press_at(app, store),
            .button_released => {},
            .key_pressed, .key_repeated => |press| return inspector.press_key(press, app, store),
            .key_released, .text_written => {},
            // The wheel is of the app, to get to what is out of sight.
            else => return .not_mine,
        }
        return .mine;
    }

    fn turn(
        inspector: *Inspector,
        window: ?u8,
        state: *const platform.InputState,
        store: *core.Store,
    ) void {
        inspector.window = window;
        inspector.chosen = null;
        inspector.pointer = state.pointer;
        inspector.change(store, .{ .is_held = false, .is_left = false });
    }

    const Change = struct {
        is_held: ?bool = null,
        is_left: ?bool = null,
        was_copied: bool = false,
    };

    fn change(inspector: *Inspector, store: *core.Store, what: Change) void {
        var lease = store.lease(inspector.panel).?;
        defer lease.release();
        const state = &lease.value.state;
        if (what.is_held) |is_held| state.is_held = is_held;
        if (what.is_left) |is_left| state.is_left = is_left;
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
            inspector.window = null;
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
        const frame = &inspector.frame;
        frame.text_maker = app.text_maker;
        frame.pixels_per_unit = app.pixels_per_unit;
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
