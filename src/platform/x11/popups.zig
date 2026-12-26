//! What floats over a window and may leave it (ADR 0038), as windows that the desktop does
//! not manage.

const std = @import("std");
const stdx = @import("stdx");
const wire = @import("wire.zig");
const Box = @import("../popups.zig").Box;
const Geometry = @import("../event.zig").Geometry;
const Point = @import("../input.zig").Point;
const Server = @import("server.zig").Server;
const State = @import("../popups.zig").State(*anyopaque);
const X11Pointer = @import("pointer.zig").X11Pointer;
const is_same_place = @import("../popups.zig").is_same_place;
const known = @import("server.zig").known;
const popups_max = @import("../popups.zig").popups_max;
const assert = stdx.assert;

pub const X11Popups = struct {
    slots: [popups_max]Slot = @splat(.{}),
    /// How the server mixes what is seen through, for all of them.
    colormap: u32 = 0,

    const Slot = struct {
        /// It stays when it closes, because the graphics card may still draw on it.
        id: ?u32 = null,
        is_open: bool = false,
        box: Box = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    };

    pub const Parent = struct {
        server: *const Server,
        pointer: *const X11Pointer,
        window: u32,
        /// Its first corner in the whole screen, in pixels.
        origin: [2]i32,
        scale_120: u32,
        /// The one that the window is in, in pixels. Null when it is out of all of them.
        screen: ?[4]i32,
    };

    /// One in each box, in order, and none after them.
    pub fn show(popups: *X11Popups, parent: Parent, boxes: []const Box) void {
        assert(boxes.len <= popups_max);
        var has_changed = false;
        for (&popups.slots, 0..) |*slot, index| {
            if (index >= boxes.len) {
                close(slot, parent.server);
                continue;
            }
            const box = boxes[index];
            if (slot.is_open and is_same_place(slot.box, box)) {
                if (slot.box.takes_input != box.takes_input) take_input(slot, parent, box);
                slot.box = box;
                continue;
            }
            slot.box = box;
            if (slot.id == null) popups.create(slot, parent);
            has_changed = true;
            place(slot, parent);
            take_input(slot, parent, box);
            const raised = [1]u32{0};
            const stack_mode = 1 << 6;
            configure(slot, parent.server, stack_mode, &raised);
            parent.server.send(&wire.One{ .head = .{ .major = 8 }, .id = slot.id.? }, "");
            slot.is_open = true;
        }
        // The graphics card asks for them through another connection, so they have to be there
        // already, with the size that they have now.
        if (has_changed) parent.server.sync();
    }

    pub fn is_any_open(popups: *const X11Popups) bool {
        return for (popups.slots) |slot| {
            if (slot.is_open) break true;
        } else false;
    }

    /// Nothing draws on them any more. Another window may take its place.
    pub fn deinit(popups: *X11Popups, server: *const Server) void {
        for (popups.slots) |slot| if (slot.id) |id| {
            server.send(&wire.One{ .head = .{ .major = 4 }, .id = id }, "");
        };
        const free_colormap = 79;
        if (popups.colormap != 0) {
            const freed: wire.One = .{ .head = .{ .major = free_colormap }, .id = popups.colormap };
            server.send(&freed, "");
        }
        popups.* = .{};
    }

    /// The window moved, and nobody else takes them along.
    pub fn follow(popups: *X11Popups, parent: Parent) void {
        for (&popups.slots) |*slot| if (slot.is_open) place(slot, parent);
    }

    fn close(slot: *Slot, server: *const Server) void {
        if (!slot.is_open) return;
        slot.is_open = false;
        server.send(&wire.One{ .head = .{ .major = 10 }, .id = slot.id.? }, "");
    }

    fn create(popups: *X11Popups, slot: *Slot, parent: Parent) void {
        const server = parent.server;
        const visual = server.screen.clear_visual.?;
        if (popups.colormap == 0) {
            popups.colormap = server.new_id();
            server.send(&wire.Colormap{
                .head = .{ .major = 78 },
                .id = popups.colormap,
                .window = server.screen.root,
                .visual = visual,
            }, "");
        }
        const id = server.new_id();
        const border = 1 << 3;
        const is_free = 1 << 9;
        const colors = 1 << 13;
        const values = [_]u32{ 0, 1, popups.colormap };
        server.send(&wire.CreateWindow{
            .head = .{ .major = 1, .minor = 32 },
            .window = id,
            .parent = server.screen.root,
            .width = 1,
            .height = 1,
            .visual = visual,
            .mask = border | is_free | colors,
        }, std.mem.asBytes(&values));
        const kind = [1]u32{server.atom(._NET_WM_WINDOW_TYPE_POPUP_MENU)};
        server.set_numbers(id, server.atom(._NET_WM_WINDOW_TYPE), known.atom, &kind);
        server.set_numbers(id, known.wm_transient_for, known.window, &.{parent.window});
        parent.pointer.listen(id);
        slot.id = id;
    }

    fn place(slot: *const Slot, parent: Parent) void {
        const corner = slot.box.corner();
        const size = slot.box.size();
        const scale_120 = parent.scale_120;
        const sides = [2]u32{
            Geometry.pixels_of(size.width, scale_120),
            Geometry.pixels_of(size.height, scale_120),
        };
        var start: [2]i32 = undefined;
        for (&start, parent.origin, corner, sides, 0..) |*to, origin, length, side, axis| {
            to.* = origin + pixels_of(length, scale_120);
            const screen = parent.screen orelse continue;
            // Moved and never cut, as a compositor of Wayland does. Nobody else does it here.
            const end = screen[axis] + screen[axis + 2] - @as(i32, @intCast(side));
            to.* = @max(screen[axis], @min(to.*, end));
        }
        const values = [2]u32{ @bitCast(start[0]), @bitCast(start[1]) } ++ sides;
        configure(slot, parent.server, 1 | 2 | 4 | 8, &values);
    }

    fn configure(slot: *const Slot, server: *const Server, mask: u16, values: []const u32) void {
        server.send(&wire.Configure{
            .head = .{ .major = 12 },
            .window = slot.id.?,
            .mask = mask,
        }, std.mem.sliceAsBytes(values));
    }

    fn take_input(slot: *const Slot, parent: Parent, box: Box) void {
        parent.server.take_input(slot.id.?, box.takes_input);
    }

    pub fn state(popups: *const X11Popups, index: u32) State {
        const slot = &popups.slots[index];
        return if (slot.is_open) .{ .ready = @ptrFromInt(slot.id.?) } else .none;
    }

    /// Where one of them starts in the window, in units of the app. Null when it is not of them.
    pub fn offset_of(popups: *const X11Popups, id: u32) ?Point {
        for (&popups.slots) |*slot| {
            if (slot.id != id) continue;
            const corner = slot.box.corner();
            return .{ .x = @floatFromInt(corner[0]), .y = @floatFromInt(corner[1]) };
        }
        return null;
    }
};

/// It may be to the left of the window, or over it.
fn pixels_of(length: i32, scale_120: u32) i32 {
    const exact = @as(i64, length) * scale_120;
    const far = Geometry.side_max * 2;
    return @intCast(std.math.clamp(@divFloor(exact + 60, 120), -far, far));
}

test "x11: a popup may start before the window, on the closest pixel" {
    try std.testing.expectEqual(-15, pixels_of(-10, 180));
    try std.testing.expectEqual(-13, pixels_of(-9, 180));
    try std.testing.expectEqual(14, pixels_of(9, 180));
    try std.testing.expectEqual(32_768, pixels_of(1 << 20, 240));
}
