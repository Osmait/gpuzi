//! Floats that come, go and move, in a window whose compositor places their popups late, or
//! closes them by itself (ADR 0038).
//!
//! The compositor is here, and the model knows what it did. From that it says what each frame
//! must show: every primitive once, in the window or in the popup of its float, never in both.

const std = @import("std");
const gpu = @import("gpu");
const platform = @import("platform");
const runtime = @import("runtime");
const scene = @import("scene");
const stdx = @import("stdx");
const assert = stdx.assert;

const popups_max = platform.popups_max;
const window_primitives_max = 4;
const float_primitives_max = 3;
const primitives_max = window_primitives_max + popups_max * float_primitives_max;
/// The largest image of some devices, in pixels. Many floats are larger.
const small_side_max = 90;
/// Of a float, in halves of a unit, so that corners and sizes are not always whole.
const halves_max = 200;

/// What the app shows, and what the model expects of it.
const Float = struct {
    /// In halves of a unit.
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    count: u32,

    fn box(float: Float) platform.PopupBox {
        return .{
            .x = half(float.x),
            .y = half(float.y),
            .width = half(float.width),
            .height = half(float.height),
        };
    }

    fn half(value: u32) f32 {
        return @as(f32, @floatFromInt(value)) / 2;
    }
};

/// What the compositor did with each popup.
const Slot = struct {
    /// Defined also when closed, because the digest of a run reads it.
    box: platform.PopupBox = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    state: enum(u8) { closed, waiting, placed, dismissed } = .closed,
};

const Compositor = struct {
    queue: *platform.EventQueue,
    slots: [popups_max]Slot = @splat(.{}),
    now_ns: u64 = 0,
    frame_pending: bool = false,
    /// A real window would have stayed asleep here.
    slept: bool = false,
    opened_count: u32 = 0,
    /// What was said of the next image of each popup.
    shown: [popups_max]platform.PopupShown = undefined,

    pub fn wait(window: *Compositor, patience: platform.Patience) !void {
        window.slept = !window.frame_pending and patience.timeout_ms == null;
        if (window.frame_pending) window.queue.push(window.now_ns, .frame_taken);
        window.frame_pending = false;
    }

    /// It is always seen.
    pub fn takes_frames(_: *const Compositor, _: stdx.WindowIndex) bool {
        return true;
    }

    pub fn prepare_commit(window: *Compositor, _: stdx.WindowIndex, _: platform.Size) !void {
        window.frame_pending = true;
    }

    pub fn commit(_: *Compositor, _: stdx.WindowIndex) void {}

    pub fn tell_writing(_: *Compositor, _: ?platform.Writing) void {}

    pub fn tell_pointer(_: *Compositor, _: stdx.PointerShape) void {}

    /// As `Popups.show`: the same box keeps its popup, and also what became of it. One that is
    /// open moves to another box.
    pub fn show_popups(
        window: *Compositor,
        _: stdx.WindowIndex,
        boxes: []const platform.PopupBox,
    ) !void {
        assert(boxes.len <= popups_max);
        show(&window.slots, boxes, &window.opened_count);
    }

    pub fn popup_state(window: *Compositor, _: stdx.WindowIndex, index: u32) platform.PopupState {
        const slot = &window.slots[index];
        return switch (slot.state) {
            .closed, .dismissed => .none,
            .waiting => .waiting,
            .placed => .{ .ready = slot },
        };
    }

    pub fn prepare_popup(
        window: *Compositor,
        _: stdx.WindowIndex,
        index: u32,
        shown: platform.PopupShown,
    ) void {
        assert(window.slots[index].state == .placed);
        window.shown[index] = shown;
    }
};

fn show(slots: *[popups_max]Slot, boxes: []const platform.PopupBox, opened: *u32) void {
    for (slots, 0..) |*slot, index| {
        if (index >= boxes.len) {
            slot.state = .closed;
            continue;
        }
        if (slot.state != .closed and std.meta.eql(slot.box, boxes[index])) continue;
        if (slot.state == .placed or slot.state == .waiting) {
            slot.box = boxes[index];
            continue;
        }
        slot.* = .{ .box = boxes[index], .state = .waiting };
        opened.* += 1;
    }
}

/// The parts point to each other, so they stay in one place.
const App = struct {
    queue: platform.EventQueue,
    window: Compositor,
    target: gpu.Recorder,
    content: gpu.ShownScene,
    loop: runtime.Loop(Compositor, gpu.Recorder),
    /// What it shows now.
    window_count: u32 = 1,
    floats: [popups_max]Float = undefined,
    float_count: u32 = 0,
    /// Where the floats of the last frame are in it.
    drawn: [popups_max]runtime.Float = undefined,
    drawn_count: u32 = 0,

    fn view(app: *App) runtime.View {
        return .{ .context = app, .draw = draw, .floats = floats_of };
    }

    fn draw(context: *anyopaque, _: runtime.Frame, target: *scene.Scene) !runtime.Wish {
        const app: *App = @ptrCast(@alignCast(context));
        for (0..app.window_count) |index| try add(target, 0, @intCast(index));
        app.drawn_count = app.float_count;
        for (app.floats[0..app.float_count], 0..) |float, number| {
            const first = target.count;
            for (0..float.count) |index| try add(target, @intCast(number + 1), @intCast(index));
            app.drawn[number] = .{ .box = float.box(), .first = first, .count = float.count };
        }
        return .rest;
    }

    /// Told apart by their color: whose it is, and which of them.
    fn add(target: *scene.Scene, owner: u8, index: u8) !void {
        try target.add_rectangle(.{
            .bounds = .{ .x = 0, .y = 0, .width = 1, .height = 1 },
            .color = .{ .red = owner, .green = index, .blue = 0, .alpha = 255 },
        });
    }

    fn floats_of(
        context: *anyopaque,
        _: stdx.WindowIndex,
        written: *[popups_max]runtime.Float,
    ) u32 {
        const app: *const App = @ptrCast(@alignCast(context));
        @memcpy(written[0..app.drawn_count], app.drawn[0..app.drawn_count]);
        return app.drawn_count;
    }
};

pub const PopupSystem = struct {
    pub const name = "popup";
    /// What a passing run proves. Each one has a fault in `tests/faults.zon` that breaks it.
    pub const checks = [_][]const u8{
        "each_primitive_once",
        "popups_in_their_place",
        "popups_within_their_image",
        "refused_stays_in_window",
    };
    pub const Event = union(enum) {
        open: Float,
        close: u32,
        move: struct { index: u32, x: u32, y: u32 },
        /// Of the window itself.
        grow: u32,
        /// The compositor places the popup of this index, when it waits.
        configure: u32,
        /// The compositor closes it by itself.
        dismiss: u32,
        turn,
        settle,
    };
    pub const Options = struct { scale_120: u32, events_per_turn: u32 };
    pub const Situation = enum {
        popup_drawn,
        popup_waited,
        popup_refused,
        refusal_ended,
        float_moved,
        float_without_primitives,
        several_popups,
        popup_without_image,
        fractional_scale,
        no_popups_at_all,
        popup_cut,
    };

    app: *App,
    /// What the loop decided at the last frame.
    refused: bool = false,
    situations: *std.EnumArray(Situation, u64),

    pub fn random_options(prng: *stdx.Prng) Options {
        const scales = [_]u32{ 120, 150, 180, 240 };
        return .{
            .scale_120 = scales[prng.below(scales.len)],
            .events_per_turn = prng.between(1, 6),
        };
    }

    pub fn init(
        arena: std.mem.Allocator,
        options: Options,
        situations: *std.EnumArray(Situation, u64),
    ) !PopupSystem {
        const app = try arena.create(App);
        const geometry: platform.Geometry = .{
            .size = .{ .width = 100, .height = 100 },
            .scale_120 = options.scale_120,
        };
        app.* = .{
            .queue = try .init(arena, 64),
            .window = .{ .queue = &app.queue },
            .target = try .init(arena, .{ .width = 4, .height = 4 }, primitives_max, .smallest),
            .content = try .init(arena, primitives_max),
            .loop = .init(.{
                .window = &app.window,
                .queue = &app.queue,
                .target = &app.target,
                .content = &app.content,
                .background = .transparent,
                .geometry = geometry,
                .events_per_turn = options.events_per_turn,
                .pace = .{},
            }),
        };
        app.target.popup_busy_every = 5;
        // Taken from another option, so that the seeds that were kept still say the same.
        app.target.shows_popups = options.events_per_turn != 3;
        if (options.events_per_turn == 5) app.target.side_max = small_side_max;
        app.queue.push(0, .{ .geometry = geometry });
        if (options.scale_120 % 120 != 0) situations.getPtr(.fractional_scale).* += 1;
        return .{ .app = app, .situations = situations };
    }

    pub fn random_event(system: *const PopupSystem, prng: *stdx.Prng) Event {
        const index = prng.below(popups_max);
        _ = system;
        return switch (prng.below(100)) {
            0...14 => .{ .open = .{
                .x = prng.below(halves_max),
                .y = prng.below(halves_max),
                .width = prng.between(1, halves_max),
                .height = prng.between(1, halves_max),
                .count = prng.below(float_primitives_max + 1),
            } },
            15...24 => .{ .close = index },
            25...32 => .{ .move = .{
                .index = index,
                .x = prng.below(halves_max),
                .y = prng.below(halves_max),
            } },
            33...36 => .{ .grow = prng.below(window_primitives_max + 1) },
            37...56 => .{ .configure = index },
            57...60 => .{ .dismiss = index },
            61...97 => .turn,
            else => .settle,
        };
    }

    pub fn simpler(event: Event) ?Event {
        return switch (event) {
            .open => |float| {
                if (float.count > 0) {
                    var fewer = float;
                    fewer.count -= 1;
                    return .{ .open = fewer };
                }
                return null;
            },
            .close => |index| if (index == 0) null else .{ .close = index - 1 },
            .configure => |index| if (index == 0) null else .{ .configure = index - 1 },
            .dismiss => |index| if (index == 0) null else .{ .dismiss = index - 1 },
            .grow => |count| if (count == 0) null else .{ .grow = count - 1 },
            .move, .turn, .settle => null,
        };
    }

    pub fn apply(system: *PopupSystem, _: std.mem.Allocator, event: Event) !u64 {
        const app = system.app;
        switch (event) {
            .open => |float| if (app.float_count < popups_max) {
                app.floats[app.float_count] = float;
                app.float_count += 1;
                system.changed();
            },
            .close => |index| if (index < app.float_count) {
                std.mem.copyForwards(
                    Float,
                    app.floats[index .. app.float_count - 1],
                    app.floats[index + 1 .. app.float_count],
                );
                app.float_count -= 1;
                system.changed();
            },
            .move => |moved| if (moved.index < app.float_count) {
                if (app.window.slots[moved.index].state == .placed) system.note(.float_moved);
                app.floats[moved.index].x = moved.x;
                app.floats[moved.index].y = moved.y;
                system.changed();
            },
            .grow => |count| {
                app.window_count = count;
                system.changed();
            },
            .configure => |index| {
                const slot = &app.window.slots[index];
                if (slot.state != .waiting) return 0;
                slot.state = .placed;
                app.queue.push(app.window.now_ns, .popups_changed);
            },
            .dismiss => |index| {
                const slot = &app.window.slots[index];
                if (slot.state != .waiting and slot.state != .placed) return 0;
                slot.state = .dismissed;
                app.queue.push(app.window.now_ns, .popups_changed);
            },
            .turn => try system.turn(),
            .settle => try system.settle(),
        }
        return digest_of(app.target.frame_count, &app.window.slots);
    }

    /// Field by field: nobody says what is in the bytes between them, and it depends on the build.
    fn digest_of(seed: u64, slots: []const Slot) u64 {
        var hash: std.hash.Wyhash = .init(seed);
        for (slots) |*slot| {
            const box = slot.box;
            const lengths = [_]f32{ box.x, box.y, box.width, box.height };
            hash.update(std.mem.asBytes(&lengths));
            hash.update(&.{ @intFromBool(box.takes_input), @backingInt(slot.state) });
        }
        return hash.final();
    }

    /// As a reaction of the app would say.
    fn changed(system: *PopupSystem) void {
        system.app.loop.first().needs_frame = true;
    }

    fn turn(system: *PopupSystem) !void {
        const app = system.app;
        const before = app.window.slots;
        const frames = app.target.frame_count;
        const popup_draws = app.target.popup_draw_count;
        try app.loop.step(app.view());
        if (app.target.frame_count == frames) {
            if (app.target.popup_draw_count != popup_draws) return error.PopupWithoutFrame;
            return;
        }
        try system.check_frame(before, popup_draws);
    }

    /// Until a real window would go to sleep. Then the last frame shows what the app shows now.
    fn settle(system: *PopupSystem) !void {
        const app = system.app;
        for (0..1_000) |_| {
            try system.turn();
            if (app.window.slept and app.queue.count == 0) break;
        } else return error.NeverSettles;
        if (app.drawn_count != app.float_count) return error.ChangeNeverDrawn;
        for (app.drawn[0..app.drawn_count], app.floats[0..app.float_count]) |drawn, float| {
            if (!std.meta.eql(drawn.box, float.box())) return error.ChangeNeverDrawn;
        }
        if (system.refused or !app.target.shows_popups) return;
        for (app.window.slots[0..app.drawn_count], app.target.popups[0..app.drawn_count]) |
            slot,
            popup,
        | {
            if (slot.state == .placed and popup.is_old) return error.PopupLeftOld;
        }
    }

    /// What the frame that was just drawn must show, from what the compositor had done before it.
    fn check_frame(system: *PopupSystem, before: [popups_max]Slot, popup_draws: u32) !void {
        const app = system.app;
        const count = app.drawn_count;
        var expected = before;
        var opened: u32 = 0;
        if (count == 0 and system.refused) {
            system.refused = false;
            system.note(.refusal_ended);
        }
        if (!app.target.shows_popups) {
            show(&expected, &.{}, &opened);
            if (count > 0) system.note(.no_popups_at_all);
        } else if (!system.refused and count > 0) {
            var boxes: [popups_max]platform.PopupBox = undefined;
            for (app.drawn[0..count], boxes[0..count]) |float, *box| box.* = float.box;
            show(&expected, boxes[0..count], &opened);
            for (expected[0..count]) |slot| {
                if (slot.state != .dismissed) continue;
                system.refused = true;
                system.note(.popup_refused);
                show(&expected, &.{}, &opened);
                break;
            }
        } else if (count == 0) {
            show(&expected, &.{}, &opened);
        }
        if (!std.meta.eql(expected, app.window.slots)) return error.PopupsDiffer;
        const in_popups = count > 0 and !system.refused and app.target.shows_popups;
        if (count > 0 and !in_popups) {
            if (app.target.popup_draw_count != popup_draws) return error.RefusedButShown;
        }
        try system.check_window(in_popups);
        if (in_popups) try system.check_popups(popup_draws);
    }

    fn check_window(system: *PopupSystem, in_popups: bool) !void {
        const app = system.app;
        const items = app.content.items();
        const end = if (in_popups) app.drawn[0].first else items.len;
        if (app.target.count != end) return error.WindowDiffers;
        const drawn = app.target.primitives[0..app.target.count];
        if (!std.mem.eql(u8, std.mem.sliceAsBytes(drawn), std.mem.sliceAsBytes(items[0..end]))) {
            return error.WindowDiffers;
        }
        if (in_popups) {
            for (drawn) |primitive| if (primitive.color.red != 0) return error.WindowDiffers;
        }
    }

    fn check_popups(system: *PopupSystem, popup_draws: u32) !void {
        const app = system.app;
        const scale = @as(f32, @floatFromInt(app.loop.first().geometry.scale_120)) / 120;
        const items = app.content.items();
        var shown: u32 = 0;
        for (app.drawn[0..app.drawn_count], app.window.slots[0..app.drawn_count], 0..) |
            float,
            slot,
            index,
        | {
            if (slot.state == .waiting) {
                system.note(.popup_waited);
                continue;
            }
            assert(slot.state == .placed);
            shown += 1;
            system.note(.popup_drawn);
            if (float.count == 0) system.note(.float_without_primitives);
            const popup = app.target.popups[index];
            const size = system.size_shown(float.box.size());
            const shown_now = app.window.shown[index];
            if (!std.meta.eql(shown_now.size, size.units)) return error.PopupStretched;
            if (!std.meta.eql(shown_now.drawn, size.pixels)) return error.PopupPastItsImage;
            if (popup.is_old) {
                shown -= 1;
                system.note(.popup_without_image);
                continue;
            }
            const primitives = items[float.first..][0..float.count];
            const digest = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(primitives));
            if (popup.count != float.count or popup.digest != digest) {
                return error.PopupDiffers;
            }
            const corner = float.box.corner();
            if (popup.size.width != size.pixels.width or popup.size.height != size.pixels.height) {
                return error.PopupMisplaced;
            }
            const x = @round(@as(f32, @floatFromInt(corner[0])) * scale);
            const y = @round(@as(f32, @floatFromInt(corner[1])) * scale);
            if (popup.offset[0] != x or popup.offset[1] != y) return error.PopupMisplaced;
        }
        if (app.target.popup_draw_count - popup_draws != shown) return error.PopupDiffers;
        if (shown > 1) system.note(.several_popups);
    }

    const SizeShown = struct { units: platform.Size, pixels: platform.Size };

    /// The most units of a float whose pixels are in an image of the device.
    fn size_shown(system: *PopupSystem, size: platform.Size) SizeShown {
        var units = size;
        while (system.pixels_of(units.width) > system.app.target.side_max) units.width -= 1;
        while (system.pixels_of(units.height) > system.app.target.side_max) units.height -= 1;
        if (!std.meta.eql(units, size)) system.note(.popup_cut);
        return .{ .units = units, .pixels = .{
            .width = system.pixels_of(units.width),
            .height = system.pixels_of(units.height),
        } };
    }

    /// Half a pixel or more is one more, as in a window.
    fn pixels_of(system: *const PopupSystem, length: u32) u32 {
        return (length * system.app.loop.first().geometry.scale_120 + 60) / 120;
    }

    fn note(system: *PopupSystem, situation: Situation) void {
        system.situations.getPtr(situation).* += 1;
    }
};
