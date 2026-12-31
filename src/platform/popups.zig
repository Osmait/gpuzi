//! The popups of a Wayland window (ADR 0038). Each one shows a view that floats in a surface of its
//! own, which may leave the window. The surfaces stay once they are made, so the GPU can keep their
//! images for the next popup: only their role comes and goes.
//!
//! A popup takes no grab. The keyboard stays with the window, and the app closes what floats when
//! the window loses the focus or the user presses somewhere else in it.

const std = @import("std");
const stdx = @import("stdx");
const wayland = @import("wayland");
const EventQueue = @import("event.zig").EventQueue;
const WindowIndex = stdx.WindowIndex;
const Point = @import("input.zig").Point;
const Size = @import("event.zig").Size;
const now_ns = @import("clock.zig").now_ns;
const windows_max = @import("event.zig").windows_max;
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const xdg = wayland.client.xdg;
const zwlr = wayland.client.zwlr;
const assert = stdx.assert;

pub const popups_max = 4;
/// Of the shell: since this version a popup that is open may move, and the compositor may be asked
/// to place it again when the screen ends somewhere else.
const repositions_since = 3;

pub fn State(comptime Surface: type) type {
    return union(enum) {
        /// It may be drawn.
        ready: Surface,
        /// Until the compositor places it, it is drawn nowhere.
        waiting,
        /// There is none, so what it would show is drawn in the window.
        none,
    };
}

/// Where a popup is, in units of the app, from the corner of the window.
pub const Box = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    /// Whether the pointer and the fingers can be in it. If not, they are in what is behind it, as
    /// for a tooltip, which the desktop may move to under the pointer.
    takes_input: bool = true,

    /// Its first corner on whole units, where its surface starts. It is drawn from there.
    pub fn corner(box: Box) [2]i32 {
        return .{ whole(@floor(box.x)), whole(@floor(box.y)) };
    }

    /// Enough whole units from the corner to hold all of it, and at least one.
    pub fn size(box: Box) Size {
        const start = box.corner();
        const right = whole(@ceil(box.x + box.width));
        const bottom = whole(@ceil(box.y + box.height));
        return .{
            .width = @intCast(@max(1, right - start[0])),
            .height = @intCast(@max(1, bottom - start[1])),
        };
    }

    /// Its first corner, or the nearest one from where it still touches the window. The protocol
    /// wants no less, and some desktops close at once a popup that is apart from its window.
    pub fn touching(box: Box, window: Size) [2]i32 {
        const own = box.size();
        const width: i32 = @intCast(own.width);
        const height: i32 = @intCast(own.height);
        const right: i32 = @intCast(window.width);
        const bottom: i32 = @intCast(window.height);
        const start = box.corner();
        const y = std.math.clamp(start[1], -height, bottom);
        // With only a corner in common they are not side by side.
        const is_beside: i32 = @intFromBool(y == -height or y == bottom);
        return .{ std.math.clamp(start[0], is_beside - width, right - is_beside), y };
    }

    fn whole(length: f32) i32 {
        const far: f32 = 1 << 20;
        return @intFromFloat(std.math.clamp(length, -far, far));
    }
};

/// Whether a popup that is open for one box is where the other one wants it.
pub fn is_same_place(box: Box, other: Box) bool {
    if (box.x != other.x or box.y != other.y) return false;
    return box.width == other.width and box.height == other.height;
}

/// How much of its box a popup shows with its next image.
pub const Shown = struct {
    /// In pixels, as large as the image.
    drawn: Size,
    /// The same in units of the app. Less than the box when no image can be so large.
    size: Size,
};

/// What a popup is placed against, which is the window.
pub const Parent = struct {
    index: WindowIndex,
    compositor: *wl.Compositor,
    wm_base: *xdg.WmBase,
    viewporter: ?*wp.Viewporter,
    /// One of the two.
    xdg_surface: ?*xdg.Surface,
    layer_surface: ?*zwlr.LayerSurfaceV1,
    /// In units of the app. The place of a popup has to be inside of it.
    window: Size,
    /// Where the news of the compositor go.
    queue: *EventQueue,
};

pub const Popups = struct {
    slots: [popups_max]Slot = @splat(.{}),

    pub const Slot = struct {
        surface: ?*wl.Surface = null,
        viewport: ?*wp.Viewport = null,
        /// What the surface is for the compositor, while the popup is open.
        role: ?Role = null,
        box: Box = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
        /// Where it was asked for, which also depends on where the window ends.
        place: [2]i32 = .{ 0, 0 },
        /// The same, of what the compositor was told last.
        told: [2]i32 = .{ 0, 0 },
        /// How far from there the compositor put it, so that the screen has all of it.
        moved: [2]i32 = .{ 0, 0 },
        /// What was said of the surface, which stays from one popup to the next.
        takes_input: bool = true,
        queue: ?*EventQueue = null,
        /// The window that it is of.
        window: WindowIndex = .main,
        /// How many times it was opened.
        opening: u32 = 0,

        pub const Role = struct {
            xdg_surface: *xdg.Surface,
            popup: *xdg.Popup,
            step: enum {
                /// For the compositor, to say where it goes.
                waiting,
                /// It may be drawn.
                ready,
                /// The compositor closed it. It stays so until it is asked for in another place.
                dismissed,
            } = .waiting,
            /// A configuration that the next commit acknowledges.
            serial: ?u32 = null,
            /// Something may be in it, which is still there when it is dismissed.
            has_buffer: bool = false,
            /// Its first image was given to the compositor. Before that nobody may ask it to move.
            is_drawn: bool = false,
            /// The compositor was told another box than the last one of the app.
            is_late: bool = false,
        };

        fn open(slot: *Slot, parent: Parent, box: Box) !void {
            assert(slot.role == null);
            slot.queue = parent.queue;
            slot.window = parent.index;
            if (slot.surface == null) {
                slot.surface = try parent.compositor.createSurface();
                if (parent.viewporter) |viewporter| {
                    slot.viewport = try viewporter.getViewport(slot.surface.?);
                }
            }
            const xdg_surface = try parent.wm_base.getXdgSurface(slot.surface.?);
            xdg_surface.setListener(*Slot, on_xdg_surface, slot);
            const popup = popup_of(xdg_surface, parent, box) catch |failure| {
                xdg_surface.destroy();
                return failure;
            };
            slot.role = .{ .xdg_surface = xdg_surface, .popup = popup };
            slot.opening +%= 1;
            popup.setListener(*Slot, on_popup, slot);
            if (parent.layer_surface) |layer_surface| layer_surface.getPopup(popup);
            slot.box = box;
            slot.place = box.touching(parent.window);
            slot.told = slot.place;
            slot.moved = .{ 0, 0 };
            try slot.tell_input(parent, box.takes_input);
            slot.surface.?.commit();
        }

        fn popup_of(xdg_surface: *xdg.Surface, parent: Parent, box: Box) !*xdg.Popup {
            const positioner = try positioner_of(parent, box);
            defer positioner.destroy();
            return xdg_surface.getPopup(parent.xdg_surface, positioner);
        }

        /// The same popup in another box, so it is seen all the time. Its next image may come at
        /// once. It goes to its new place with the first one after the compositor answered.
        /// Before its first image nobody may ask for that, so it is seen for a moment where it
        /// opened, and goes from there. Opened again in each frame, it would never be seen.
        /// Returns false when it has to be opened again, because the compositor is too old.
        fn move(slot: *Slot, parent: Parent, box: Box) !bool {
            const role = &(slot.role orelse return false);
            if (role.popup.getVersion() < repositions_since) return false;
            role.is_late = !role.is_drawn;
            if (role.is_drawn) {
                const positioner = try positioner_of(parent, box);
                defer positioner.destroy();
                // Nobody asks which one of the answers it is: the last one counts.
                role.popup.reposition(positioner, 0);
                slot.told = box.touching(parent.window);
            }
            slot.box = box;
            slot.place = box.touching(parent.window);
            try slot.tell_input(parent, box.takes_input);
            return true;
        }

        fn positioner_of(parent: Parent, box: Box) !*xdg.Positioner {
            const positioner = try parent.wm_base.createPositioner();
            const size = box.size();
            const corner = box.touching(parent.window);
            positioner.setSize(@intCast(size.width), @intCast(size.height));
            // The anchor has to be inside of the window, and the popup may go beyond it.
            const right: i32 = @intCast(parent.window.width - 1);
            const bottom: i32 = @intCast(parent.window.height - 1);
            const x = std.math.clamp(corner[0], 0, right);
            const y = std.math.clamp(corner[1], 0, bottom);
            positioner.setAnchorRect(x, y, 1, 1);
            // Under a bar, its place is past the last row where the anchor may be. A gap between
            // them gets as short as the protocol wants it.
            positioner.setOffset(corner[0] - x, corner[1] - y);
            positioner.setAnchor(.top_left);
            positioner.setGravity(.bottom_right);
            // Moved, never cut, when the screen ends.
            positioner.setConstraintAdjustment(.{ .slide_x = true, .slide_y = true });
            // Also later, when the window moves or the screen is another.
            if (positioner.getVersion() >= repositions_since) positioner.setReactive();
            return positioner;
        }

        /// It counts from the next commit on.
        fn tell_input(slot: *Slot, parent: Parent, takes_input: bool) !void {
            slot.box.takes_input = takes_input;
            if (slot.takes_input == takes_input) return;
            const surface = slot.surface.?;
            if (takes_input) {
                surface.setInputRegion(null);
            } else {
                // Nothing is added to it, so nothing is inside.
                const region = try parent.compositor.createRegion();
                defer region.destroy();
                surface.setInputRegion(region);
            }
            slot.takes_input = takes_input;
        }

        /// Takes its role away and leaves the surface empty, ready for the next one.
        fn close(slot: *Slot) void {
            const role = slot.role orelse return;
            role.popup.destroy();
            role.xdg_surface.destroy();
            slot.role = null;
            if (role.has_buffer) {
                const surface = slot.surface.?;
                surface.attach(null, 0, 0);
                surface.commit();
            }
        }

        fn deinit(slot: *Slot) void {
            slot.close();
            if (slot.viewport) |viewport| viewport.destroy();
            if (slot.surface) |surface| surface.destroy();
            slot.* = .{};
        }

        fn on_xdg_surface(_: *xdg.Surface, event: xdg.Surface.Event, slot: *Slot) void {
            switch (event) {
                .configure => |configure| {
                    const role = &(slot.role orelse return);
                    role.serial = configure.serial;
                    if (role.step == .waiting) role.step = .ready;
                    slot.queue.?.push_in(now_ns(), slot.window, .popups_changed);
                },
            }
        }

        /// Where the compositor put it matters only to an input method. What is pressed is turned
        /// back into the coordinates of the window from its box, so it is where the frame has it.
        fn on_popup(_: *xdg.Popup, event: xdg.Popup.Event, slot: *Slot) void {
            switch (event) {
                .configure => |given| {
                    slot.moved = .{ given.x -| slot.told[0], given.y -| slot.told[1] };
                },
                .repositioned => {},
                // Its float is drawn in the window again, until it is asked for somewhere else.
                .popup_done => {
                    const role = &(slot.role orelse return);
                    role.step = .dismissed;
                    role.is_late = false;
                    slot.queue.?.push_in(now_ns(), slot.window, .popups_changed);
                },
            }
        }
    };

    pub fn deinit(popups: *Popups) void {
        popups.close_from(0);
        for (&popups.slots) |*slot| slot.deinit();
    }

    /// Opens, moves and closes popups so that there is one in each box, in order. A new one goes
    /// over those that are open, and only the last one may be closed, so those after one that has
    /// to be opened again are too.
    pub fn show(popups: *Popups, parent: Parent, boxes: []const Box) !void {
        assert(boxes.len <= popups_max);
        const same_count = for (boxes, 0..) |box, index| {
            const slot = &popups.slots[index];
            const role = slot.role orelse break index;
            const may_go = role.is_late and role.is_drawn;
            const is_there = std.meta.eql(slot.place, box.touching(parent.window));
            if (is_same_place(slot.box, box) and is_there and !may_go) {
                // A view that floats may change what it answers, and it is drawn again when it
                // does.
                try slot.tell_input(parent, box.takes_input);
            } else if (role.step == .dismissed or !try slot.move(parent, box)) break index;
        } else boxes.len;
        popups.close_from(same_count);
        for (boxes[same_count..], same_count..) |box, index| {
            try popups.slots[index].open(parent, box);
        }
    }

    /// From the last one, which is over the others.
    pub fn close_from(popups: *Popups, first: usize) void {
        var index = popups.slots.len;
        while (index > first) {
            index -= 1;
            popups.slots[index].close();
        }
    }

    /// How far from where the window has it something is seen, because it is in a popup that the
    /// compositor moved. A tooltip over a field does not have what is written in it.
    pub fn moved(popups: *const Popups, at: [2]i32) [2]i32 {
        const point: Point = .{ .x = @floatFromInt(at[0]), .y = @floatFromInt(at[1]) };
        var index = popups.slots.len;
        while (index > 0) {
            index -= 1;
            const slot = &popups.slots[index];
            const role = slot.role orelse continue;
            if (role.step == .dismissed or !slot.box.takes_input) continue;
            const box = slot.box;
            const is_beside = point.x < box.x or point.x >= box.x + box.width;
            const is_over = point.y < box.y or point.y >= box.y + box.height;
            if (!is_beside and !is_over) return slot.moved;
        }
        return .{ 0, 0 };
    }

    /// What may be done with a popup now.
    pub fn state(popups: *const Popups, index: u32) State(*wl.Surface) {
        const slot = &popups.slots[index];
        const role = slot.role orelse return .none;
        return switch (role.step) {
            .waiting => .waiting,
            .ready => .{ .ready = slot.surface.? },
            .dismissed => .none,
        };
    }

    /// What has to reach the screen with its next image.
    pub fn prepare(popups: *Popups, index: u32, shown: Shown) void {
        const slot = &popups.slots[index];
        const role = &slot.role.?;
        assert(role.step == .ready);
        if (role.serial) |serial| role.xdg_surface.ackConfigure(serial);
        role.serial = null;
        if (slot.viewport) |viewport| {
            viewport.setDestination(@intCast(shown.size.width), @intCast(shown.size.height));
            const width: wl.Fixed = .fromInt(@intCast(shown.drawn.width));
            const height: wl.Fixed = .fromInt(@intCast(shown.drawn.height));
            viewport.setSource(.fromInt(0), .fromInt(0), width, height);
        }
        role.has_buffer = true;
    }

    /// Its image is on its way to the screen.
    pub fn drawn(popups: *Popups, index: u32) void {
        const slot = &popups.slots[index];
        const role = &slot.role.?;
        role.is_drawn = true;
        // It may go to its place after this image, and perhaps nothing else asks for a frame.
        if (role.is_late) slot.queue.?.push_in(now_ns(), slot.window, .popups_changed);
    }
};

/// The surfaces of an app, to tell which one somebody points at (ADR 0041). Null for each window
/// that is not open.
pub const Shows = struct {
    windows: [windows_max]?*wl.Surface = @splat(null),
    popups: [windows_max]?*const Popups = @splat(null),
};

/// The surface that somebody points at. The one of a popup starts somewhere else than in the
/// corner of its window, and it may move meanwhile.
pub const Over = struct {
    /// One that is gone counts as the first window.
    window: WindowIndex = .main,
    /// Where it starts in the window.
    start: Point = .{ .x = 0, .y = 0 },
    /// Which one, and which of the popups that it was. When that one closes, what is still on the
    /// way counts from where it was.
    popup: ?struct { index: u32, opening: u32 } = null,

    /// `shows` is null while the app has not said what it shows, and `surface` when it is gone.
    pub fn of(shows: ?*const Shows, surface: ?*wl.Surface) Over {
        const all = shows orelse return .{};
        const wanted = surface orelse return .{};
        for (all.windows, all.popups, 0..) |window, popups, number| {
            if (window == wanted) return .{ .window = .of(number) };
            for (&(popups orelse continue).slots, 0..) |*slot, index| {
                if (slot.surface != wanted or slot.role == null) continue;
                var over: Over = .{
                    .window = .of(number),
                    .popup = .{ .index = @intCast(index), .opening = slot.opening },
                };
                over.follow(shows);
                return over;
            }
        }
        return .{};
    }

    /// Before each thing that is told from there.
    pub fn follow(over: *Over, shows: ?*const Shows) void {
        const all = shows orelse return;
        const some = all.popups[over.window.index()] orelse return;
        const popup = over.popup orelse return;
        const slot = &some.slots[popup.index];
        if (slot.role == null or slot.opening != popup.opening) return;
        const corner = slot.box.corner();
        over.start = .{ .x = @floatFromInt(corner[0]), .y = @floatFromInt(corner[1]) };
    }
};

test "popups: a box starts on whole units and holds all of what it shows" {
    const box: Box = .{ .x = 10.5, .y = 3, .width = 20.25, .height = 0 };
    try std.testing.expectEqual([2]i32{ 10, 3 }, box.corner());
    try std.testing.expectEqual(Size{ .width = 21, .height = 1 }, box.size());
    const far: Box = .{ .x = -1e30, .y = 1e30, .width = 5, .height = 5 };
    try std.testing.expect(far.size().width >= 1);
}
